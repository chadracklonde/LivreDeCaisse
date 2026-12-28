import 'permission.dart';
import 'role.dart';

enum MemberStatus { active, revoked }

/// Délai par défaut, après la fin d'un intérim, pendant lequel le serveur
/// accepte encore ce qui a été saisi pendant la période : celui d'une fiche ou
/// d'une invitation sans `interimGraceDays` (`wroteInInterim` des règles).
const interimSyncGrace = Duration(days: 7);

/// Plus long délai que le Directeur peut choisir (`isGraceDays` des règles).
const maxInterimGraceDays = 30;

/// Jusqu'à quand envoyer les saisies d'un intérim, pour un délai de [days].
String graceText(int days) => switch (days) {
  0 => "jusqu'à la fin de la période",
  1 => "jusqu'à 1 jour après la fin",
  _ => "jusqu'à $days jours après la fin",
};

/// ArgumentError si [days] n'est pas un délai permis.
void checkGraceDays(int days) =>
    RangeError.checkValueInInterval(days, 0, maxInterimGraceDays, 'graceDays');

DateTime? dateFromMs(Object? ms) => ms == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(ms as int, isUtc: true);

int? dateToMs(DateTime? d) => d?.toUtc().millisecondsSinceEpoch;

class Member {
  const Member({
    required this.uid,
    required this.displayName,
    required this.email,
    this.phone,
    required this.role,
    this.status = MemberStatus.active,
    this.interimFrom,
    this.interimUntil,
    this.interimGraceDays,
    this.bookIds = const [],
  });

  final String uid, displayName, email;
  final String? phone;
  final Role role;
  final MemberStatus status;
  final DateTime? interimFrom, interimUntil;

  /// Délai d'envoi choisi par le Directeur, en jours ; `null` s'il n'en a pas
  /// choisi. Pour s'en servir : [graceDays].
  final int? interimGraceDays;
  final List<String> bookIds;

  Map<String, Object?> toMap() => {
    'displayName': displayName,
    'email': email,
    'phone': phone,
    'role': role.name,
    'status': status.name,
    'interimFrom': dateToMs(interimFrom),
    'interimUntil': dateToMs(interimUntil),
    // Jamais nul en base : les règles attendent un entier ou aucun champ.
    'interimGraceDays': ?interimGraceDays,
    'bookIds': bookIds,
  };

  factory Member.fromMap(String uid, Map<String, Object?> map) => Member(
    uid: uid,
    displayName: map['displayName'] as String,
    email: map['email'] as String,
    phone: map['phone'] as String?,
    role: Role.fromName(map['role'] as String),
    status: MemberStatus.values.byName(map['status'] as String),
    interimFrom: dateFromMs(map['interimFrom']),
    interimUntil: dateFromMs(map['interimUntil']),
    interimGraceDays: map['interimGraceDays'] as int?,
    bookIds: List<String>.from(map['bookIds'] as List? ?? const []),
  );

  /// Début inclus, fin exclue. Toujours vrai hors rôle d'intérim.
  bool interimActiveAt(DateTime now) {
    if (role != Role.caissierInterim) return true;
    final n = now.toUtc();
    final from = interimFrom, until = interimUntil;
    if (from == null || until == null) return false;
    return !n.isBefore(from.toUtc()) && n.isBefore(until.toUtc());
  }

  /// Fin du délai d'envoi des saisies faites pendant l'intérim ; `null` sans
  /// fin d'intérim. N'ouvre aucun droit : voir [interimActiveAt].
  DateTime? get interimSyncDeadline =>
      interimUntil?.add(Duration(days: graceDays));

  /// Délai d'envoi en jours après la fin de l'intérim, 7 par défaut.
  int get graceDays => interimGraceDays ?? interimSyncGrace.inDays;

  /// Vrai si au moins un livre est ouvert à ce membre, archivé compris ;
  /// toujours vrai pour le Directeur. Sans livre, aucun montant ne se lit
  /// (`hasAnyBook` des règles). N'ouvre aucun droit : voir [can].
  bool get hasAnyBook => role == Role.directeur || bookIds.isNotEmpty;

  bool can(Permission p, DateTime now) {
    if (status == MemberStatus.revoked) return false;
    return roleCan(role, p, interimActive: interimActiveAt(now));
  }
}

/// Vrai si « Dettes et créances » s'ouvre à [me].
bool maySeeDebts(Member me, DateTime now) =>
    me.hasAnyBook &&
    (me.can(Permission.payDebts, now) || me.can(Permission.manageDebts, now));

/// Vrai si « Récurrences » s'ouvre à [me].
bool maySeeRecurrences(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.manageBudgets, now);
