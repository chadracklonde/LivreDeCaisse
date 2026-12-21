import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';

/// Dépôt aux échecs programmables, partagé par les tests d'adhésion et
/// d'installation. Sans échec programmé, il se comporte comme le vrai.
class FlakyWorkspaceRepository extends WorkspaceRepository {
  FlakyWorkspaceRepository(
    super.db, {
    this.readFails = false,
    this.claimThrows,
    this.createThrows,
  });

  final bool readFails;
  final Object? claimThrows;
  final Object? createThrows;

  @override
  Future<String?> currentWorkspaceId() => readFails
      ? throw FirebaseException(plugin: 'x', code: 'unavailable')
      : super.currentWorkspaceId();

  @override
  Future<Member> claimInvite({
    required String workspaceId,
    required AuthUser user,
    required String code,
    required String displayName,
  }) async {
    final e = claimThrows;
    if (e != null) throw e;
    return super.claimInvite(
      workspaceId: workspaceId,
      user: user,
      code: code,
      displayName: displayName,
    );
  }

  @override
  Future<String> createWorkspace({
    required AuthUser director,
    required String name,
    required String displayName,
  }) async {
    final e = createThrows;
    if (e != null) throw e;
    return super.createWorkspace(
      director: director,
      name: name,
      displayName: displayName,
    );
  }
}
