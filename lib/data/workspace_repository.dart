import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/invite.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import 'auth_service.dart';
import 'team_repository.dart' show pendingInvitesTo;

/// L'espace de travail de la radio existe déjà (il n'y en a qu'un).
class WorkspaceAlreadyExists implements Exception {
  const WorkspaceAlreadyExists();

  @override
  String toString() => 'WorkspaceAlreadyExists';
}

enum InviteProblem { notFound, alreadyUsed, wrongEmail }

/// Invitation refusée ; `problem` dit pourquoi.
class InviteInvalid implements Exception {
  const InviteInvalid(this.problem);

  final InviteProblem problem;

  @override
  String toString() => 'InviteInvalid(${problem.name})';
}

const _codeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const _codeLength = 10;

String _normalizeEmail(String email) => email.trim().toLowerCase();

class WorkspaceRepository {
  WorkspaceRepository(this._db, {Random? random})
    : _random = random ?? Random.secure();

  final FirebaseFirestore _db;
  final Random _random;

  DocumentReference<Map<String, dynamic>> get _config =>
      _db.collection('config').doc('app');

  /// Identifiant de l'espace de travail, ou null s'il n'a pas été créé.
  Future<String?> currentWorkspaceId() async {
    final snap = await _config.get();
    return snap.data()?['workspaceId'] as String?;
  }

  Future<String> createWorkspace({
    required AuthUser director,
    required String name,
    required String displayName,
  }) async {
    if (await currentWorkspaceId() != null) {
      throw const WorkspaceAlreadyExists();
    }
    final ws = _db.collection('workspaces').doc();
    final member = Member(
      uid: director.uid,
      displayName: displayName,
      email: _normalizeEmail(director.email),
      role: Role.directeur,
    );
    final batch = _db.batch()
      ..set(ws, {'name': name, 'ownerId': director.uid})
      ..set(ws.collection('members').doc(director.uid), member.toMap())
      ..set(_config, {'workspaceId': ws.id});
    await batch.commit();
    return ws.id;
  }

  String _newCode() => String.fromCharCodes(
    List.generate(
      _codeLength,
      (_) => _codeAlphabet.codeUnitAt(_random.nextInt(_codeAlphabet.length)),
    ),
  );

  /// Invite [email] ; ses invitations encore en attente sont supprimées dans le
  /// même lot. Oubliée, une ancienne ferait revenir la personne plus tard.
  Future<Invite> createInvite({
    required String workspaceId,
    required String createdByUid,
    required String email,
    required Role role,
    List<String> bookIds = const [],
    DateTime? interimFrom,
    DateTime? interimUntil,
    int graceDays = 7,
  }) async {
    if (role == Role.directeur) {
      throw ArgumentError.value(role, 'role', 'Le Directeur ne s\'invite pas');
    }
    DateTime? from, until;
    int? grace;
    if (role == Role.caissierInterim) {
      if (interimFrom == null || interimUntil == null) {
        throw ArgumentError('L\'intérim exige un début et une fin');
      }
      if (!interimUntil.isAfter(interimFrom)) {
        throw ArgumentError.value(
          interimUntil,
          'interimUntil',
          'La fin doit suivre le début',
        );
      }
      checkGraceDays(graceDays);
      from = interimFrom;
      until = interimUntil;
      grace = graceDays;
    }
    final invites = _db
        .collection('workspaces')
        .doc(workspaceId)
        .collection('invites');
    // Évite d'écraser une invitation existante (collision très improbable).
    var code = _newCode();
    while ((await invites.doc(code).get()).exists) {
      code = _newCode();
    }
    final invite = Invite(
      code: code,
      email: _normalizeEmail(email),
      createdByUid: createdByUid,
      role: role,
      bookIds: List.of(bookIds),
      interimFrom: from,
      interimUntil: until,
      interimGraceDays: grace,
    );
    final batch = _db.batch();
    for (final old in await pendingInvitesTo(_db, workspaceId, invite.email)) {
      batch.delete(old);
    }
    batch.set(invites.doc(code), invite.toMap());
    await batch.commit();
    return invite;
  }

  /// Invitations pas encore utilisées (lecture réservée au Directeur).
  Stream<List<Invite>> watchPendingInvites(String workspaceId) => _db
      .collection('workspaces')
      .doc(workspaceId)
      .collection('invites')
      .where('status', isEqualTo: InviteStatus.pending.name)
      .snapshots()
      .map((snap) {
        final list = [
          for (final d in snap.docs)
            Invite.fromMap(d.id, Map<String, Object?>.from(d.data())),
        ]..sort((a, b) => a.email.compareTo(b.email));
        return list;
      });

  /// Annule une invitation : le code ne pourra plus servir.
  Future<void> cancelInvite(String workspaceId, String code) => _db
      .collection('workspaces')
      .doc(workspaceId)
      .collection('invites')
      .doc(code)
      .delete();

  Future<Member> claimInvite({
    required String workspaceId,
    required AuthUser user,
    required String code,
    required String displayName,
  }) async {
    final ws = _db.collection('workspaces').doc(workspaceId);
    final inviteRef = ws.collection('invites').doc(code);
    final snap = await inviteRef.get();
    final data = snap.data();
    if (!snap.exists || data == null) {
      throw const InviteInvalid(InviteProblem.notFound);
    }
    final invite = Invite.fromMap(code, data);
    if (invite.status != InviteStatus.pending) {
      throw const InviteInvalid(InviteProblem.alreadyUsed);
    }
    if (_normalizeEmail(invite.email) != _normalizeEmail(user.email)) {
      throw const InviteInvalid(InviteProblem.wrongEmail);
    }
    final member = Member(
      uid: user.uid,
      displayName: displayName,
      email: _normalizeEmail(user.email),
      role: invite.role,
      bookIds: invite.bookIds,
      interimFrom: invite.interimFrom,
      interimUntil: invite.interimUntil,
      interimGraceDays: invite.interimGraceDays,
    );
    // `inviteCode` permet aux règles de sécurité de retrouver l'invitation et
    // de vérifier que la fiche lui est identique (firestore.rules).
    final batch = _db.batch()
      ..set(ws.collection('members').doc(user.uid), {
        ...member.toMap(),
        'inviteCode': code,
      })
      ..update(inviteRef, {
        'status': InviteStatus.used.name,
        'claimedByUid': user.uid,
      });
    await batch.commit();
    return member;
  }
}
