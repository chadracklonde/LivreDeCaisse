import 'permission.dart';
import 'role.dart';

enum MemberStatus { active, revoked }

/// Délai, après la fin d'un intérim, pendant lequel le serveur accepte encore
/// ce qui a été saisi pendant la période (`interimGraceMs` des règles).
const interimSyncGrace = Duration(days: 7);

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
    this.bookIds = const [],
  });

  final String uid, displayName, email;
  final String? phone;
  final Role role;
  final MemberStatus status;
  final DateTime? interimFrom, interimUntil;
  final List<String> bookIds;

  Map<String, Object?> toMap() => {
    'displayName': displayName,
    'email': email,
    'phone': phone,
    'role': role.name,
    'status': status.name,
    'interimFrom': dateToMs(interimFrom),
    'interimUntil': dateToMs(interimUntil),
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
  DateTime? get interimSyncDeadline => interimUntil?.add(interimSyncGrace);

  bool can(Permission p, DateTime now) {
    if (status == MemberStatus.revoked) return false;
    return roleCan(role, p, interimActive: interimActiveAt(now));
  }
}
