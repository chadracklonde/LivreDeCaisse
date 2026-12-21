import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../domain/member.dart';
import '../ui/connection_banner.dart' show LinkState;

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
        .snapshots(includeMetadataChanges: false)
        .map((snap) {
          final data = snap.data();
          if (!snap.exists || data == null) return null;
          return Member.fromMap(uid, Map<String, Object?>.from(data));
        });
  }
}

/// Arrête la base locale puis efface son cache. Sur le web, l'effacement peut
/// ne pas être pris en charge : l'erreur est absorbée par `SessionGuard`.
class FirestoreLocalWipe implements LocalWipe {
  FirestoreLocalWipe(this._db);

  final FirebaseFirestore _db;

  @override
  Future<void> wipe() async {
    await _db.terminate();
    await _db.clearPersistence();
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
