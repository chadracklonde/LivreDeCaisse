import 'package:cloud_firestore/cloud_firestore.dart';

import 'audit_log.dart';
import 'book_repository.dart';
import 'operation_repository.dart';
import 'rate_repository.dart';

/// Les quatre dépôts de la caisse, partageant le même journal d'audit.
class CashServices {
  const CashServices({
    required this.books,
    required this.operations,
    required this.rates,
    required this.audit,
  });

  factory CashServices.fromFirestore(FirebaseFirestore db) {
    final audit = AuditLog(db);
    return CashServices(
      books: BookRepository(db, audit),
      operations: OperationRepository(db, audit),
      rates: RateRepository(db, audit),
      audit: audit,
    );
  }

  final BookRepository books;
  final OperationRepository operations;
  final RateRepository rates;
  final AuditLog audit;
}
