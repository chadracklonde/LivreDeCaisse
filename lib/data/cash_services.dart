import 'package:cloud_firestore/cloud_firestore.dart';

import 'alert_settings_repository.dart';
import 'audit_log.dart';
import 'backup_repository.dart';
import 'book_repository.dart';
import 'closure_repository.dart';
import 'debt_repository.dart';
import 'directory_repository.dart';
import 'document_outbox.dart';
import 'document_repository.dart';
import 'operation_repository.dart';
import 'organization_repository.dart';
import 'outbox.dart';
import 'payment_repository.dart';
import 'pending_writes.dart';
import 'planning_repository.dart';
import 'public_profile_repository.dart';
import 'rate_repository.dart';
import 'receipt_repository.dart';
import 'recurrence_repository.dart';
import 'report_source.dart';
import 'transfer_repository.dart';
import 'verification_repository.dart';

/// Les dépôts de la caisse, partageant le même journal d'audit et le
/// même compteur d'écritures en attente.
class CashServices {
  CashServices({
    required this.books,
    required this.operations,
    required this.transfers,
    required this.payments,
    required this.receipts,
    required this.closures,
    required this.debts,
    required this.planning,
    required this.recurrences,
    required this.alertSettings,
    required this.backups,
    required this.rates,
    required this.directory,
    required this.documents,
    required this.verifications,
    required this.publicProfiles,
    required this.audit,
    required this.pendingWrites,
    this.outbox,
    ReportSource? reports,
  }) : reports =
           reports ??
           ReportSource(
             operations,
             books,
             documents: documents,
             payments: payments,
             receipts: receipts,
           );

  factory CashServices.fromFirestore(
    FirebaseFirestore db, {
    Outbox? outbox,
    DocumentOutbox? documentOutbox,
  }) {
    final audit = AuditLog(db);
    final pending = PendingWrites();
    final operations = OperationRepository(
      db,
      audit,
      pending: pending,
      outbox: outbox,
    );
    final directory = DirectoryRepository(db, pending: pending);
    final verifications = VerificationRepository(db, audit, pending);
    final organizations = OrganizationRepository(db);
    final books = BookRepository(db, audit, pending: pending);
    return CashServices(
      books: books,
      operations: operations,
      transfers: TransferRepository(
        db,
        audit,
        pending,
        outbox,
        operations: operations,
      ),
      payments: PaymentRepository(
        db,
        pending,
        operations: operations,
        verifications: verifications,
      ),
      receipts: ReceiptRepository(
        db,
        audit,
        pending,
        outbox,
        directory: directory,
        verifications: verifications,
        organizations: organizations,
      ),
      closures: ClosureRepository(db, audit, pending, outbox),
      debts: DebtRepository(
        db,
        audit,
        pending,
        operations: operations,
        outbox: outbox,
      ),
      planning: PlanningRepository(db, pending),
      recurrences: RecurrenceRepository(db, pending, operations: operations),
      alertSettings: AlertSettingsRepository(db, pending),
      backups: BackupRepository(db, books: books, operations: operations),
      rates: RateRepository(db, audit, pending: pending),
      directory: directory,
      documents: DocumentRepository(
        db,
        audit,
        directory,
        pending: pending,
        outbox: documentOutbox,
        verifications: verifications,
        organizations: organizations,
      ),
      verifications: verifications,
      publicProfiles: PublicProfileRepository(db, pending: pending),
      audit: audit,
      pendingWrites: pending,
      outbox: outbox,
    );
  }

  final BookRepository books;
  final OperationRepository operations;
  final TransferRepository transfers;
  final PaymentRepository payments;
  final ReceiptRepository receipts;
  final ClosureRepository closures;

  /// Dettes et créances sans facture, et leurs remboursements.
  final DebtRepository debts;

  /// Ce qui est prévu dans un livre, sans effet sur son solde : budgets et
  /// objectifs d'épargne.
  final PlanningRepository planning;

  /// Entrées et sorties régulières ; valider une échéance crée une opération.
  final RecurrenceRepository recurrences;

  /// Seuils de solde bas de chaque livre.
  final AlertSettingsRepository alertSettings;

  /// Copie de tout l'espace, pour le Directeur.
  final BackupRepository backups;
  final RateRepository rates;
  final DirectoryRepository directory;
  final DocumentRepository documents;

  /// Fiches publiques, ouvertes par le code QR.
  final VerificationRepository verifications;

  /// Contacts de la radio montrés avec ces fiches.
  final PublicProfileRepository publicProfiles;
  final AuditLog audit;

  /// Lectures ponctuelles des rapports ; par défaut, dans les mêmes dépôts.
  final ReportSource reports;
  final PendingWrites pendingWrites;

  /// Saisies en attente ou refusées (celles des documents sont dans
  /// `documents.outbox`) ; `null` si l'appareil ne peut rien
  /// mémoriser (l'application reste utilisable).
  final Outbox? outbox;

  /// Le compte de [uid] n'existe plus : ses saisies et documents gardés sur
  /// l'appareil sont effacés, ceux des autres restent. Faux s'il en reste.
  Future<bool> eraseEntriesOf(String uid) async {
    final entries = await outbox?.eraseFor(uid) ?? true;
    final written = await documents.outbox.eraseFor(uid);
    return entries && written;
  }

  /// Les données locales viennent d'être effacées : ce qui attendait encore ne
  /// partira plus.
  void onWiped() {
    payments.forgetCancellations();
    recurrences.forgetSending();
    outbox?.releaseAll();
    documents.outbox.releaseAll();
  }
}
