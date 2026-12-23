import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show FieldValuePlatform;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

/// Garde le contenu exact de chaque lot, puis l'applique.
class RecordingFirestore extends FakeFirebaseFirestore {
  final batches = <List<Map<String, Object?>>>[];

  @override
  WriteBatch batch() => _RecordingBatch(super.batch(), batches);

  /// Les lots en JSON. Une valeur calculée par le serveur devient
  /// `"@serverTimestamp"` ou `{"@increment": centimes}`.
  String batchesJson() => jsonEncode(batches, toEncodable: _encodable);

  static Object _encodable(Object? value) {
    if (value is! FieldValue) throw ArgumentError(value);
    if (value == FieldValue.serverTimestamp()) return '@serverTimestamp';
    // Valeur rangée par la base factice : `FieldValueIncrement.value`.
    final dynamic delegate = FieldValuePlatform.getDelegate(value);
    return {'@increment': delegate.value.value as int};
  }
}

class _RecordingBatch implements WriteBatch {
  _RecordingBatch(this._inner, this._batches);

  final WriteBatch _inner;
  final List<List<Map<String, Object?>>> _batches;
  final _writes = <Map<String, Object?>>[];

  @override
  Future<void> commit() {
    _batches.add(_writes);
    return _inner.commit();
  }

  @override
  void delete(DocumentReference document) => throw UnimplementedError();

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    _writes.add({'op': 'set', 'path': document.path, 'data': data});
    _inner.set<T>(document, data, options);
  }

  @override
  void update<T>(DocumentReference<T> document, T data) {
    _writes.add({'op': 'update', 'path': document.path, 'data': data});
    _inner.update<T>(document, data);
  }
}
