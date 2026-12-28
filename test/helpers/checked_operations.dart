import 'package:livre_de_caisse/data/operation_repository.dart';

/// Dépôt dont le test dicte la vérification auprès du serveur.
class CheckedOperations extends OperationRepository {
  CheckedOperations(super.db, super.audit, {super.pending, super.outbox});

  /// Réponse imposée, au lieu de la base.
  Future<bool> Function(String bookId, String opId)? check;

  @override
  Future<bool> existsOnServer(String ws, String bookId, String opId) =>
      check?.call(bookId, opId) ?? super.existsOnServer(ws, bookId, opId);
}
