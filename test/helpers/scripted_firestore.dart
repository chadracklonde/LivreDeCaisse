// ignore_for_file: subtype_of_sealed_class, must_be_immutable
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

typedef JsonMap = Map<String, dynamic>;

/// Base dont le test dicte les instantanés, provenance (`fromCache`)
/// comprise. Les filtres et les tris sont ignorés ; un abonnement sans
/// `includeMetadataChanges` échoue, car il ne verrait pas la confirmation du
/// serveur.
class ScriptedFirestore implements FirebaseFirestore {
  final _streams = <String, StreamController<Object>>{};

  /// Lectures simples demandées, avec leur provenance. Elles rendent toutes
  /// [getData], en attente d'envoi si [getPending].
  final gets = <(String path, Source? source)>[];
  JsonMap? getData;
  bool getPending = false;

  /// Erreur levée par la lecture simple d'un document, au lieu de [getData].
  Object? getError;

  /// Les lectures simples ne répondent jamais (réseau qui traîne).
  bool getHangs = false;

  /// Provenances dont les lectures simples ne répondent jamais.
  final hangingSources = <Source>{};

  /// Dicte chaque lecture simple, à la place de [getData], [getError] et
  /// [queryDocs] : rend le contenu d'un document (`JsonMap?`) ou les documents
  /// d'une collection (`Map<String, JsonMap>`), ou lève une erreur.
  FutureOr<Object?> Function(String path, Source? source)? onGet;

  /// Les lectures simples de collection comptent une écriture en attente.
  bool queryPending = false;

  /// Documents rendus par les lectures simples de collection.
  Map<String, JsonMap> queryDocs = {};

  /// Même chose pour le cache seul ; [queryDocs] s'il est nul.
  Map<String, JsonMap>? cacheDocs;

  /// Filtres d'égalité demandés, dans l'ordre, jamais appliqués.
  final filters = <(Object field, Object? value)>[];

  /// Listes demandées par `whereIn`, dans l'ordre, jamais appliquées.
  final whereIns = <List<Object?>>[];

  /// Vrai : chaque `whereIn` a ses propres instantanés, à émettre au chemin
  /// [queryPath]. Une requête abandonnée peut alors être écoutée de nouveau.
  bool keyedQueries = false;
  final _opened = <String>{};

  StreamController<Object> _open(String path) {
    if (!_opened.add(path) && keyedQueries && !_at(path).hasListener) {
      _streams[path] = StreamController<Object>();
    }
    return _at(path);
  }

  /// Abonnements ouverts, par chemin.
  List<String> get listening => [
    for (final e in _streams.entries)
      if (e.value.hasListener) e.key,
  ];

  /// Comme sous Windows : suivre le cache seul lève une [UnimplementedError].
  bool cacheListenUnsupported = false;

  /// Appelé quand un lot est remis, une fois noté dans [commits].
  void Function()? onCommit;

  /// Lots remis, sans réponse du serveur : chemins écrits par chacun.
  final commits = <List<String>>[];
  int _ids = 0;

  @override
  WriteBatch batch() => _Batch(this);

  StreamController<Object> _at(String path) =>
      _streams.putIfAbsent(path, StreamController<Object>.new);

  /// [pending] : une écriture de cet appareil attend encore la réponse du
  /// serveur. Sur un abonnement déjà synchronisé, Firestore donne alors
  /// [cache] à faux.
  void emitQuery(
    String path,
    Map<String, JsonMap> docs, {
    bool cache = false,
    bool pending = false,
  }) => _at(path).add(
    _QuerySnap([
      for (final e in docs.entries)
        _QueryDoc(e.key, e.value, cache, pending: pending),
    ], _Meta(cache, hasPendingWrites: pending)),
  );

  void emitDoc(
    String path,
    JsonMap? data, {
    bool cache = false,
    bool pending = false,
  }) =>
      _at(path)
          .add(_DocSnap(path.split('/').last, data, cache, pending: pending));

  void emitDocError(String path, Object error) => _at(path).addError(error);

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(this, collectionPath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Chemin à donner à `emitQuery` pour les abonnements au cache seul.
String cacheOnly(String path) => '$path@cache';

/// Chemin à donner à `emitQuery` pour la requête `whereIn` [ids], avec
/// [ScriptedFirestore.keyedQueries].
String queryPath(String path, Iterable<Object?> ids) =>
    '$path?${ids.join(',')}';

class _Col implements CollectionReference<JsonMap> {
  _Col(this._db, this._path);

  final ScriptedFirestore _db;
  final String _path;

  @override
  DocumentReference<JsonMap> doc([String? path]) =>
      _Doc(_db, '$_path/${path ?? 'auto${_db._ids++}'}');

  @override
  Stream<QuerySnapshot<JsonMap>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource? source,
  }) {
    if (!includeMetadataChanges) throw StateError('includeMetadataChanges');
    if (source == ListenSource.cache && _db.cacheListenUnsupported) {
      throw UnimplementedError('Listening from cache is not supported');
    }
    final path = source == ListenSource.cache ? cacheOnly(_path) : _path;
    return _db._open(path).stream.cast<QuerySnapshot<JsonMap>>();
  }

  @override
  Future<QuerySnapshot<JsonMap>> get([GetOptions? options]) async {
    final source = options?.source;
    _db.gets.add((_path, source));
    if (_db.getHangs || _db.hangingSources.contains(source)) {
      await Completer<void>().future;
    }
    final cache = source == Source.cache;
    final docs = switch (_db.onGet) {
      final onGet? => await onGet(_path, source) as Map<String, JsonMap>,
      null => cache ? _db.cacheDocs ?? _db.queryDocs : _db.queryDocs,
    };
    return _QuerySnap([
      for (final e in docs.entries) _QueryDoc(e.key, e.value, cache),
    ], _Meta(cache, hasPendingWrites: _db.queryPending));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #where) {
      final value = invocation.namedArguments[#isEqualTo];
      if (value != null) {
        _db.filters.add((
          invocation.positionalArguments.first as Object,
          value,
        ));
      }
      if (invocation.namedArguments[#whereIn]
          case final Iterable<Object?> ids) {
        _db.whereIns.add([...ids]);
        if (_db.keyedQueries) return _Col(_db, queryPath(_path, ids));
      }
    }
    return const {#where, #orderBy, #limit}.contains(invocation.memberName)
        ? this
        : super.noSuchMethod(invocation);
  }
}

class _Doc implements DocumentReference<JsonMap> {
  _Doc(this._db, this._path);

  final ScriptedFirestore _db;
  final String _path;

  @override
  String get path => _path;

  @override
  String get id => _path.split('/').last;

  @override
  CollectionReference<JsonMap> collection(String collectionPath) =>
      _Col(_db, '$_path/$collectionPath');

  @override
  Future<DocumentSnapshot<JsonMap>> get([GetOptions? options]) async {
    _db.gets.add((_path, options?.source));
    if (_db.getHangs) await Completer<void>().future;
    if (_db.getError case final error?) throw error;
    return _DocSnap(
      _path.split('/').last,
      switch (_db.onGet) {
        final onGet? => await onGet(_path, options?.source) as JsonMap?,
        null => _db.getData,
      },
      false,
      pending: _db.getPending,
    );
  }

  @override
  Stream<DocumentSnapshot<JsonMap>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource? source,
  }) {
    if (!includeMetadataChanges) throw StateError('includeMetadataChanges');
    return _db._at(_path).stream.cast<DocumentSnapshot<JsonMap>>();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Batch implements WriteBatch {
  _Batch(this._db);

  final ScriptedFirestore _db;
  final _paths = <String>[];

  @override
  Future<void> commit() {
    _db.commits.add(_paths);
    _db.onCommit?.call();
    return Completer<void>().future;
  }

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      _paths.add((document as _Doc)._path);

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      _paths.add((document as _Doc)._path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Meta implements SnapshotMetadata {
  _Meta(this.isFromCache, {this.hasPendingWrites = false});

  @override
  final bool isFromCache;

  @override
  final bool hasPendingWrites;
}

class _QuerySnap implements QuerySnapshot<JsonMap> {
  _QuerySnap(this.docs, this.metadata);

  @override
  final List<QueryDocumentSnapshot<JsonMap>> docs;

  @override
  final SnapshotMetadata metadata;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DocSnap implements DocumentSnapshot<JsonMap> {
  _DocSnap(this.id, this._data, bool cache, {bool pending = false})
    : metadata = _Meta(cache, hasPendingWrites: pending);

  @override
  final String id;
  final JsonMap? _data;

  @override
  final SnapshotMetadata metadata;

  @override
  bool get exists => _data != null;

  @override
  JsonMap? data() => _data;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QueryDoc extends _DocSnap implements QueryDocumentSnapshot<JsonMap> {
  _QueryDoc(super.id, super.data, super.cache, {super.pending});

  @override
  JsonMap data() => super.data()!;
}
