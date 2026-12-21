import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

/// Base factice dont les lots attendent le serveur tant que [gate] est
/// renseigné : `complete()` les laisse partir, `completeError()` les refuse.
/// (Contrairement au vrai cache, le lot n'est pas visible avant.)
class GatedFirestore extends FakeFirebaseFirestore {
  Completer<void>? gate;

  @override
  WriteBatch batch() => _GatedBatch(super.batch(), () => gate?.future);
}

class _GatedBatch implements WriteBatch {
  _GatedBatch(this._inner, this._gate);

  final WriteBatch _inner;
  final Future<void>? Function() _gate;

  @override
  Future<void> commit() async {
    await _gate();
    await _inner.commit();
  }

  @override
  void delete(DocumentReference document) => _inner.delete(document);

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      _inner.set<T>(document, data, options);

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      _inner.update<T>(document, data);
}
