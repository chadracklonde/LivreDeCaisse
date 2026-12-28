// ignore_for_file: subtype_of_sealed_class, must_be_immutable
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

typedef JsonMap = Map<String, dynamic>;

/// Une page demandée : collection, provenance et taille au plus.
typedef PageRead = ({String path, Source? source, int? limit});

/// La base [_inner], dont le test observe et trouble les lectures simples de
/// collections et les comptes. Le reste échoue.
class ServerCopyFirestore implements FirebaseFirestore {
  ServerCopyFirestore(this._inner);

  final FirebaseFirestore _inner;
  final pages = <PageRead>[];

  /// Collections comptées, dans l'ordre.
  final counts = <String>[];

  /// Appelé avant chaque page ; peut lever une erreur ou changer la base.
  FutureOr<void> Function(PageRead page)? onPage;

  /// Appelé avant chaque compte.
  FutureOr<void> Function(String path)? onCount;

  /// Collections où une écriture de cet appareil attend le serveur.
  final pending = <String>{};

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(this, _inner.collection(collectionPath));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Query implements Query<JsonMap> {
  _Query(this._db, this._path, this._query, [this._limit]);

  final ServerCopyFirestore _db;
  final String _path;
  final Query<JsonMap> _query;
  final int? _limit;

  @override
  Query<JsonMap> orderBy(Object field, {bool descending = false}) =>
      _Query(_db, _path, _query.orderBy(field, descending: descending), _limit);

  @override
  Query<JsonMap> limit(int limit) =>
      _Query(_db, _path, _query.limit(limit), limit);

  @override
  Query<JsonMap> startAfterDocument(DocumentSnapshot documentSnapshot) =>
      _Query(_db, _path, _query.startAfterDocument(documentSnapshot), _limit);

  @override
  Future<QuerySnapshot<JsonMap>> get([GetOptions? options]) async {
    final page = (path: _path, source: options?.source, limit: _limit);
    _db.pages.add(page);
    await _db.onPage?.call(page);
    return _Snap(await _query.get(options), _db.pending.contains(_path));
  }

  @override
  AggregateQuery count() => _Count(_db, _path, _query.count());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Col extends _Query implements CollectionReference<JsonMap> {
  _Col(ServerCopyFirestore db, this._col) : super(db, _col.path, _col);

  final CollectionReference<JsonMap> _col;

  @override
  DocumentReference<JsonMap> doc([String? path]) => _Doc(_db, _col.doc(path));
}

class _Doc implements DocumentReference<JsonMap> {
  _Doc(this._db, this._doc);

  final ServerCopyFirestore _db;
  final DocumentReference<JsonMap> _doc;

  @override
  String get path => _doc.path;

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(_db, _doc.collection(collectionPath));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Count implements AggregateQuery {
  _Count(this._db, this._path, this._count);

  final ServerCopyFirestore _db;
  final String _path;
  final AggregateQuery _count;

  @override
  Future<AggregateQuerySnapshot> get({
    AggregateSource source = AggregateSource.server,
  }) async {
    _db.counts.add(_path);
    await _db.onCount?.call(_path);
    return _count.get(source: source);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Snap implements QuerySnapshot<JsonMap> {
  _Snap(this._snap, this._pending);

  final QuerySnapshot<JsonMap> _snap;
  final bool _pending;

  @override
  List<QueryDocumentSnapshot<JsonMap>> get docs => _snap.docs;

  @override
  SnapshotMetadata get metadata => _Meta(_snap.metadata, _pending);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Meta implements SnapshotMetadata {
  _Meta(this._meta, this.hasPendingWrites);

  final SnapshotMetadata _meta;

  @override
  final bool hasPendingWrites;

  @override
  bool get isFromCache => _meta.isFromCache;
}
