import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';

/// Base factice dont le test dicte le sort de chaque transaction, et qui les
/// compte.
class ImportFirestore extends FakeFirebaseFirestore {
  int transactions = 0;

  /// Appelé avant l'envoi : une erreur refuse la transaction, rien n'est écrit.
  Future<void> Function()? beforeCommit;

  /// Appelé une fois tout écrit : une erreur imite une réponse perdue.
  Future<void> Function()? afterCommit;

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    transactions++;
    await beforeCommit?.call();
    final result = await super.runTransaction(transactionHandler);
    await afterCommit?.call();
    return result;
  }
}
