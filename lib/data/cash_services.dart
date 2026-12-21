import 'package:cloud_firestore/cloud_firestore.dart';

import 'audit_log.dart';
import 'book_repository.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';
import 'rate_repository.dart';

/// Les quatre dépôts de la caisse, partageant le même journal d'audit et le
/// même compteur d'écritures en attente.
class CashServices {
  const CashServices({
    required this.books,
    required this.operations,
    required this.rates,
    required this.audit,
    required this.pendingWrites,
  });

  factory CashServices.fromFirestore(FirebaseFirestore db) {
    final audit = AuditLog(db);
    final pending = PendingWrites();
    return CashServices(
      books: BookRepository(db, audit, pending: pending),
      operations: OperationRepository(db, audit, pending: pending),
      rates: RateRepository(db, audit, pending: pending),
      audit: audit,
      pendingWrites: pending,
    );
  }

  final BookRepository books;
  final OperationRepository operations;
  final RateRepository rates;
  final AuditLog audit;
  final PendingWrites pendingWrites;
}
