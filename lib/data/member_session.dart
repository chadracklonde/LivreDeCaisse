import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../domain/member.dart';
import '../domain/link_state.dart';

/// Suit la fiche du membre connecté dans l'espace de travail.
abstract class MemberSession {
  /// Émet la fiche du membre, ou `null` si elle n'existe pas (encore).
  Stream<Member?> watchMember(String workspaceId, String uid);
}

/// Efface les données conservées sur l'appareil.
abstract class LocalWipe {
  Future<void> wipe();
}

class FirestoreMemberSession implements MemberSession {
  FirestoreMemberSession(this._db);

  final FirebaseFirestore _db;

  @override
  Stream<Member?> watchMember(String workspaceId, String uid) {
    return _db
        .collection('workspaces')
        .doc(workspaceId)
        .collection('members')
        .doc(uid)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snap) => decideMemberEvent(
            uid: uid,
            exists: snap.exists,
            isFromCache: snap.metadata.isFromCache,
            data: snap.data() == null
                ? null
                : Map<String, Object?>.from(snap.data()!),
          ),
        )
        .where((d) => d != null)
        .map((d) => d!.member)
        .distinct(_sameMember);
  }
}

/// Résultat à émettre : `member` peut être null (absence confirmée).
class MemberEvent {
  const MemberEvent(this.member);
  final Member? member;
}

/// Décide quoi émettre pour un instantané. Renvoie null (rien à émettre) pour
/// une absence vue seulement dans le cache : elle n'est pas confirmée.
MemberEvent? decideMemberEvent({
  required String uid,
  required bool exists,
  required bool isFromCache,
  required Map<String, Object?>? data,
}) {
  if (!exists || data == null) {
    return isFromCache ? null : const MemberEvent(null);
  }
  return MemberEvent(Member.fromMap(uid, data));
}

bool _sameMember(Member? a, Member? b) {
  if (a == null || b == null) return a == b;
  return jsonEncode(a.toMap()) == jsonEncode(b.toMap());
}

/// Arrête la base locale puis efface son cache. Sur le web, l'effacement peut
/// ne pas être pris en charge : l'erreur est absorbée par `SessionGuard`.
class FirestoreLocalWipe implements LocalWipe {
  FirestoreLocalWipe(this._db, {required this.onWiped});

  final FirebaseFirestore _db;

  /// Appelé après un effacement réussi seulement : sinon, les écritures en
  /// attente sont encore là et peuvent partir.
  final void Function() onWiped;

  @override
  Future<void> wipe() async {
    await _db.terminate();
    await _db.clearPersistence();
    onWiped();
  }
}

/// Colle fine autour de connectivity_plus (non testée) : tout résultat autre
/// que « aucune connexion » vaut « en ligne ».
Stream<LinkState> linkStateStream() async* {
  final connectivity = Connectivity();
  yield _toLinkState(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(_toLinkState);
}

LinkState _toLinkState(List<ConnectivityResult> results) =>
    results.any((r) => r != ConnectivityResult.none)
    ? LinkState.online
    : LinkState.offline;
