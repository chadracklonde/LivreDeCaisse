// ignore_for_file: subtype_of_sealed_class, must_be_immutable
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

typedef JsonMap = Map<String, dynamic>;

/// La base [_inner], dont le serveur refuse de suivre certains documents. Ne
/// sait que suivre un document ou une collection : le reste échoue.
class RefusedReads implements FirebaseFirestore {
  RefusedReads(this._inner);

  final FirebaseFirestore _inner;
  final _refused = <String>{};
  final _now = StreamController<String>.broadcast();

  /// Coupe la lecture en cours du document [path], et refuse les suivantes.
  void refuse(String path) {
    _refused.add(path);
    _now.add(path);
  }

  /// Les prochaines lectures de [path] répondent ; celles qui ont échoué, non.
  void allow(String path) => _refused.remove(path);

  Stream<DocumentSnapshot<JsonMap>> _follow(
    DocumentReference<JsonMap> doc, {
    required bool metadata,
  }) => Stream.multi((out) {
    final denied = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    if (_refused.contains(doc.path)) return out.addError(denied);
    final sub = doc
        .snapshots(includeMetadataChanges: metadata)
        .listen(out.add, onError: out.addError);
    final cut = _now.stream.where((p) => p == doc.path).listen((_) {
      unawaited(sub.cancel());
      out.addError(denied);
    });
    out.onCancel = () async {
      await sub.cancel();
      await cut.cancel();
    };
  });

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(this, _inner.collection(collectionPath));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Col implements CollectionReference<JsonMap> {
  _Col(this._db, this._inner);

  final RefusedReads _db;
  final CollectionReference<JsonMap> _inner;

  @override
  DocumentReference<JsonMap> doc([String? path]) => _Doc(_db, _inner.doc(path));

  @override
  Stream<QuerySnapshot<JsonMap>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) => _inner.snapshots(includeMetadataChanges: includeMetadataChanges);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Doc implements DocumentReference<JsonMap> {
  _Doc(this._db, this._inner);

  final RefusedReads _db;
  final DocumentReference<JsonMap> _inner;

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(_db, _inner.collection(collectionPath));

  @override
  Stream<DocumentSnapshot<JsonMap>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) => _db._follow(_inner, metadata: includeMetadataChanges);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
