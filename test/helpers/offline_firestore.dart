import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

/// Sans réseau : une transaction échoue, et un lot attend en file sans jamais
/// être confirmé.
class OfflineFirestore extends FakeFirebaseFirestore {
  bool offline = false;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) => offline
      ? Future.error(
          FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
        )
      : super.runTransaction(
          transactionHandler,
          timeout: timeout,
          maxAttempts: maxAttempts,
        );

  @override
  WriteBatch batch() => offline ? _QueuedBatch(super.batch()) : super.batch();
}

class _QueuedBatch implements WriteBatch {
  _QueuedBatch(this._inner);

  final WriteBatch _inner;

  @override
  Future<void> commit() => Completer<void>().future;

  @override
  void delete(DocumentReference document) => _inner.delete(document);

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      _inner.set<T>(document, data, options);

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      _inner.update<T>(document, data);
}
