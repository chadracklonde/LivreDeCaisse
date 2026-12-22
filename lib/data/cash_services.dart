import 'package:cloud_firestore/cloud_firestore.dart';

import 'audit_log.dart';
import 'book_repository.dart';
import 'operation_repository.dart';
import 'outbox.dart';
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
    this.outbox,
  });

  factory CashServices.fromFirestore(FirebaseFirestore db, {Outbox? outbox}) {
    final audit = AuditLog(db);
    final pending = PendingWrites();
    return CashServices(
      books: BookRepository(db, audit, pending: pending),
      operations: OperationRepository(
        db,
        audit,
        pending: pending,
        outbox: outbox,
      ),
      rates: RateRepository(db, audit, pending: pending),
      audit: audit,
      pendingWrites: pending,
      outbox: outbox,
    );
  }

  final BookRepository books;
  final OperationRepository operations;
  final RateRepository rates;
  final AuditLog audit;
  final PendingWrites pendingWrites;

  /// Saisies en attente ou refusées ; `null` si l'appareil ne peut rien
  /// mémoriser (l'application reste utilisable).
  final Outbox? outbox;
}
