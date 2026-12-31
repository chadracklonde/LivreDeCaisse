import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/crash_report.dart' show crashReportSlots;
import '../domain/invite.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import 'loaded.dart';

/// Le Directeur ne peut être ni révoqué, ni rétabli, ni changé de rôle, ni
/// recevoir une période d'intérim : l'espace resterait sans responsable.
class CannotModifyDirector implements Exception {
  const CannotModifyDirector();

  @override
  String toString() => 'CannotModifyDirector';
}

/// Invitations de l'espace [ws] encore en attente à l'adresse [email] (lecture
/// réservée au Directeur).
Future<List<DocumentReference<Map<String, dynamic>>>> pendingInvitesTo(
  FirebaseFirestore db,
  String ws,
  String email,
) async {
  final found = await db
      .collection('workspaces')
      .doc(ws)
      .collection('invites')
      .where('email', isEqualTo: email.trim().toLowerCase())
      .where('status', isEqualTo: InviteStatus.pending.name)
      .get();
  return [for (final d in found.docs) d.reference];
}

/// Gestion de l'équipe par le Directeur. Chaque écriture ne touche que les
/// champs que les règles de sécurité lui permettent de changer sur la fiche
/// d'un autre membre : role, status, interimFrom, interimUntil,
/// interimGraceDays (et bookIds, géré au plan 2).
class TeamRepository {
  TeamRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _members(String ws) =>
      _db.collection('workspaces').doc(ws).collection('members');

  /// Membre lisible, ou `null` si la fiche est illisible (donnée corrompue ou
  /// d'une version future) : elle est ignorée au lieu de faire échouer le flux.
  Member? _readable(String id, Map<String, dynamic> data) {
    try {
      return Member.fromMap(id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Membre illisible ignoré : $id');
    } on StateError catch (_) {
      debugPrint('Membre illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('Membre illisible ignoré : $id');
    } on FormatException catch (_) {
      debugPrint('Membre illisible ignoré : $id');
    }
    return null;
  }

  /// Membres de l'espace : le Directeur d'abord, puis par nom.
  Stream<List<Member>> watchMembers(String ws) =>
      watchMembersLoaded(ws).map((l) => l.value);

  /// Comme [watchMembers], en comptant les fiches illisibles ignorées
  /// (`skipped`) : la liste est alors partielle.
  Stream<Loaded<List<Member>>> watchMembersLoaded(String ws) => _members(ws)
      .snapshots()
      .map((snap) {
        final list = [for (final d in snap.docs) ?_readable(d.id, d.data())];
        list.sort((a, b) {
          final da = a.role == Role.directeur ? 0 : 1;
          final dbb = b.role == Role.directeur ? 0 : 1;
          if (da != dbb) return da - dbb;
          return a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          );
        });
        return Loaded(list, skipped: snap.docs.length - list.length);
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

  /// Écrit [data] sur la fiche de [member] et supprime, dans le même lot, les
  /// invitations encore en attente à son adresse : elles lui rendraient un
  /// ancien rôle après un départ, une révocation ou la fin d'un intérim.
  ///
  /// Une transaction, comme [leave] : un retrait d'accès qui attendrait en file
  /// n'aurait aucun effet sans que personne le sache.
  Future<void> _change(
    String ws,
    Member member,
    Map<String, Object?> data,
  ) async {
    final forgotten = await pendingInvitesTo(_db, ws, member.email);
    await _db.runTransaction<void>((tx) async {
      tx.update(_members(ws).doc(member.uid), data);
      for (final invite in forgotten) {
        tx.delete(invite);
      }
    });
  }

  /// Change le rôle (jamais vers Directeur). Quitter l'intérim efface la
  /// période et le délai ; pour passer en intérim avec sa période, voir
  /// [setInterim].
  Future<void> setRole(String ws, String uid, Role role) async {
    if (role == Role.directeur) {
      throw ArgumentError.value(role, 'role', 'On ne nomme pas de Directeur');
    }
    await _change(ws, await _editable(ws, uid), {
      'role': role.name,
      if (role != Role.caissierInterim) ...{
        'interimFrom': null,
        'interimUntil': null,
        'interimGraceDays': FieldValue.delete(),
      },
    });
  }

  /// Période d'intérim : début inclus, fin exclue, en millisecondes UTC.
  /// Réservée aux membres « Caissier par intérim » (ArgumentError sinon).
  /// [graceDays] : délai d'envoi après la fin, de 0 à [maxInterimGraceDays].
  Future<void> setInterimWindow(
    String ws,
    String uid,
    DateTime from,
    DateTime until, {
    int graceDays = 7,
  }) async {
    if (!until.isAfter(from)) {
      throw ArgumentError.value(until, 'until', 'La fin doit suivre le début');
    }
    checkGraceDays(graceDays);
    final member = await _editable(ws, uid);
    if (member.role != Role.caissierInterim) {
      throw ArgumentError.value(
        member.role,
        'role',
        "Seul un Caissier par intérim a une période d'intérim",
      );
    }
    await _change(ws, member, {
      'interimFrom': dateToMs(from),
      'interimUntil': dateToMs(until),
      'interimGraceDays': graceDays,
    });
  }

  /// Passe un membre en « Caissier par intérim » avec sa période et son délai
  /// d'envoi, en une seule écriture.
  Future<void> setInterim(
    String ws,
    String uid,
    DateTime from,
    DateTime until, {
    int graceDays = 7,
  }) async {
    if (!until.isAfter(from)) {
      throw ArgumentError.value(until, 'until', 'La fin doit suivre le début');
    }
    checkGraceDays(graceDays);
    await _change(ws, await _editable(ws, uid), {
      'role': Role.caissierInterim.name,
      'interimFrom': dateToMs(from),
      'interimUntil': dateToMs(until),
      'interimGraceDays': graceDays,
    });
  }

  /// Supprime la fiche de [uid] et ses rapports de plantage, par lui-même. Fiche
  /// déjà supprimée : ses rapports partent quand même.
  /// Lève [CannotModifyDirector] pour le Directeur. Les règles le refusent à une
  /// personne révoquée.
  ///
  /// Une transaction : hors ligne elle échoue, au lieu d'attendre en file et de
  /// supprimer plus tard une personne qui a renoncé.
  Future<void> leave(String ws, String uid) async {
    final ref = _members(ws).doc(uid);
    final isDirector = await _db.runTransaction<bool>((tx) async {
      final snap = await tx.get(ref);
      if (snap.data()?['role'] == Role.directeur.name) return true;
      // Sans les lire : il n'en a pas le droit. Une absente se supprime aussi.
      final reports = _db
          .collection('workspaces')
          .doc(ws)
          .collection('crashReports');
      for (var i = 0; i < crashReportSlots; i++) {
        tx.delete(reports.doc('${uid}_$i'));
      }
      if (snap.exists) tx.delete(ref);
      return false;
    });
    if (isDirector) throw const CannotModifyDirector();
  }

  /// Retire l'accès, et les invitations en attente à la même adresse.
  Future<void> revoke(String ws, String uid) async {
    await _change(ws, await _editable(ws, uid), {
      'status': MemberStatus.revoked.name,
    });
  }

  Future<void> restore(String ws, String uid) async {
    await _editable(ws, uid);
    await _db.runTransaction<void>((tx) async {
      tx.update(_members(ws).doc(uid), {'status': MemberStatus.active.name});
    });
  }
}
