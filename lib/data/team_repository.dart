import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/member.dart';
import '../domain/role.dart';

/// Le Directeur ne peut être ni révoqué, ni rétabli, ni changé de rôle, ni
/// recevoir une période d'intérim : l'espace resterait sans responsable.
class CannotModifyDirector implements Exception {
  const CannotModifyDirector();

  @override
  String toString() => 'CannotModifyDirector';
}

/// Gestion de l'équipe par le Directeur. Chaque écriture ne touche que les
/// champs que les règles de sécurité lui permettent de changer sur la fiche
/// d'un autre membre : role, status, interimFrom, interimUntil (et bookIds,
/// géré au plan 2).
class TeamRepository {
  TeamRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _members(String ws) =>
      _db.collection('workspaces').doc(ws).collection('members');

  /// Membres de l'espace : le Directeur d'abord, puis par nom.
  Stream<List<Member>> watchMembers(String ws) => _members(ws).snapshots().map((
    snap,
  ) {
    final list = [
      for (final doc in snap.docs)
        Member.fromMap(doc.id, Map<String, Object?>.from(doc.data())),
    ];
    list.sort((a, b) {
      final da = a.role == Role.directeur ? 0 : 1;
      final dbb = b.role == Role.directeur ? 0 : 1;
      if (da != dbb) return da - dbb;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return list;
  });

  /// Lit la fiche actuelle et refuse toute modification du Directeur.
  Future<Member> _editable(String ws, String uid) async {
    final snap = await _members(ws).doc(uid).get();
    final data = snap.data();
    if (!snap.exists || data == null) {
      throw StateError('Membre introuvable : $uid');
    }
    final member = Member.fromMap(uid, Map<String, Object?>.from(data));
    if (member.role == Role.directeur) throw const CannotModifyDirector();
    return member;
  }

  /// Change le rôle (jamais vers Directeur). Quitter l'intérim efface la
  /// période ; pour passer en intérim avec sa période, voir [setInterim].
  Future<void> setRole(String ws, String uid, Role role) async {
    if (role == Role.directeur) {
      throw ArgumentError.value(role, 'role', 'On ne nomme pas de Directeur');
    }
    await _editable(ws, uid);
    await _members(ws).doc(uid).update({
      'role': role.name,
      if (role != Role.caissierInterim) ...{
        'interimFrom': null,
        'interimUntil': null,
      },
    });
  }

  /// Période d'intérim : début inclus, fin exclue, en millisecondes UTC.
  /// Réservée aux membres « Caissier par intérim » (ArgumentError sinon).
  Future<void> setInterimWindow(
    String ws,
    String uid,
    DateTime from,
    DateTime until,
  ) async {
    if (!until.isAfter(from)) {
      throw ArgumentError.value(until, 'until', 'La fin doit suivre le début');
    }
    final member = await _editable(ws, uid);
    if (member.role != Role.caissierInterim) {
      throw ArgumentError.value(
        member.role,
        'role',
        "Seul un Caissier par intérim a une période d'intérim",
      );
    }
    await _members(ws).doc(uid).update({
      'interimFrom': dateToMs(from),
      'interimUntil': dateToMs(until),
    });
  }

  /// Passe un membre en « Caissier par intérim » avec sa période, en une
  /// seule écriture (rôle et bornes ensemble).
  Future<void> setInterim(
    String ws,
    String uid,
    DateTime from,
    DateTime until,
  ) async {
    if (!until.isAfter(from)) {
      throw ArgumentError.value(until, 'until', 'La fin doit suivre le début');
    }
    await _editable(ws, uid);
    await _members(ws).doc(uid).update({
      'role': Role.caissierInterim.name,
      'interimFrom': dateToMs(from),
      'interimUntil': dateToMs(until),
    });
  }

  Future<void> revoke(String ws, String uid) async {
    await _editable(ws, uid);
    await _members(ws).doc(uid).update({'status': MemberStatus.revoked.name});
  }

  Future<void> restore(String ws, String uid) async {
    await _editable(ws, uid);
    await _members(ws).doc(uid).update({'status': MemberStatus.active.name});
  }
}
