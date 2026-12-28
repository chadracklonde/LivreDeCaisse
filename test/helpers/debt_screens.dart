import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';

import '../domain/doc_fixtures.dart' show day;
import 'receipt_screens.dart';

/// Dette de 80,00 $ à encaisser, datée du 1er décembre 2026.
Debt debt({
  String id = 'd1',
  String bookId = 'b1',
  DebtSide side = DebtSide.receivable,
  String party = 'Jean Fictif',
  String? clientId,
  String phone = '',
  String description = 'Avance sur salaire',
  Currency currency = Currency.usd,
  int amountCents = 8000,
  int? dueMs,
  DebtStatus status = DebtStatus.open,
}) => Debt(
  id: id,
  bookId: bookId,
  side: side,
  party: party,
  clientId: clientId,
  phone: phone,
  description: description,
  currency: currency,
  amountCents: amountCents,
  dateMs: day(2026, 12, 1),
  dueMs: dueMs,
  status: status,
  createdByUid: 'dir',
  createdByName: 'Awa',
  createdAt: 1700000000000,
  lastAuditId: null,
  rev: 1,
);

Operation repayment(
  String id,
  int cents, {
  OpKind kind = OpKind.entree,
  Currency currency = Currency.usd,
  OpStatus status = OpStatus.active,
  String by = 'Bola',
  int dayOfMonth = 20,
}) => Operation(
  id: id,
  bookId: 'b1',
  kind: kind,
  title: 'Remboursement — Jean Fictif',
  currency: currency,
  amountCents: cents,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, dayOfMonth),
  categoryId: 'autre',
  note: '',
  status: status,
  createdByUid: 'cai',
  createdByName: by,
  createdAt: DateTime.utc(2026, 12, dayOfMonth, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

/// Le dépôt réel, dont le test peut couper le réseau en lecture.
class ScreenDebts extends DebtRepository {
  ScreenDebts(super.db, super.audit, super.pending, {required super.operations})
    : super(now: () => receiptNow);

  /// Tout vient du cache, sans confirmation du serveur.
  bool offline = false;

  /// Une correction de la dette attend le serveur ; ses remboursements, eux,
  /// sont confirmés.
  bool editPending = false;

  /// La liste des dettes ne se lit pas.
  bool failing = false;

  /// Retient la réponse de [readForClient], tant qu'il n'est pas terminé.
  Completer<void>? holding;

  /// Livres demandés par chaque [readForClient].
  final askedForClient = <List<String>>[];

  /// Listes demandées : livre, et vrai pour les classées.
  final asked = <(String, bool)>[];

  /// Appels à [pay] et à [create].
  int pays = 0, creates = 0;

  DebtView _seen(DebtView v) => DebtView(
    v.debt,
    offline
        ? DebtState(
            paidCents: v.state.paidCents,
            dueCents: v.state.dueCents,
            excessCents: v.state.excessCents,
            settled: false,
            complete: false,
            payments: v.state.payments,
            otherCurrency: v.state.otherCurrency,
            wrongSide: v.state.wrongSide,
          )
        : v.state,
  );

  @override
  Stream<Loaded<List<DebtView>>> watch(
    String ws,
    String bookId, {
    bool closed = false,
  }) {
    asked.add((bookId, closed));
    if (failing) return Stream.error(StateError('refusé'));
    return super
        .watch(ws, bookId, closed: closed)
        .map(
          (l) => Loaded(
            [for (final v in l.value) _seen(v)],
            fromCache: l.fromCache || offline || editPending,
            skipped: l.skipped,
          ),
        );
  }

  @override
  Future<Loaded<List<DebtView>>> readForClient(
    String ws,
    List<String> bookIds,
    String clientId,
  ) async {
    askedForClient.add(bookIds);
    final hold = holding;
    if (failing) throw StateError('refusé');
    final l = await super.readForClient(ws, bookIds, clientId);
    await hold?.future;
    return Loaded(
      [for (final v in l.value) _seen(v)],
      fromCache: l.fromCache || offline,
      skipped: l.skipped,
    );
  }

  @override
  Stream<Loaded<DebtView?>> watchOne(String ws, String bookId, String id) =>
      super
          .watchOne(ws, bookId, id)
          .map(
            (l) => Loaded(
              l.value == null ? null : _seen(l.value!),
              fromCache: l.fromCache || offline || editPending,
              incomplete: l.incomplete,
            ),
          );

  @override
  Future<String> pay(
    String ws,
    Member by,
    DebtView v, {
    required Book book,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    required String categoryId,
    String note = '',
    void Function()? onSent,
  }) {
    pays++;
    return super.pay(
      ws,
      by,
      v,
      book: book,
      amountCents: amountCents,
      rateX100: rateX100,
      date: date,
      categoryId: categoryId,
      note: note,
      onSent: onSent,
    );
  }

  @override
  Future<String> create(
    String ws,
    Member by,
    Debt draft, {
    void Function()? onSent,
  }) {
    creates++;
    return super.create(ws, by, draft, onSent: onSent);
  }
}

/// Livres dont la liste peut ne jamais répondre.
class ScreenBooks extends BookRepository {
  ScreenBooks(super.db, super.audit);

  bool silent = false;

  /// La lecture de chaque livre du membre échoue.
  bool failing = false;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) => silent
      ? StreamController<Loaded<List<Book>>>().stream
      : failing
      ? Stream.value(Loaded(const [], failed: me.bookIds.toSet()))
      : super.watchBooksLoaded(ws, me);
}

/// Documents dont le test peut couper la lecture d'un tiers.
class ScreenDocuments extends DocumentRepository {
  ScreenDocuments(super.db, super.audit, super.directory);

  bool offline = false, failing = false;
  int reads = 0;

  @override
  Future<Loaded<List<Document>>> readForClient(
    String ws,
    String clientId, {
    int limit = 100,
  }) async {
    reads++;
    if (failing) throw StateError('refusé');
    final l = await super.readForClient(ws, clientId, limit: limit);
    return Loaded(
      l.value,
      fromCache: l.fromCache || offline,
      skipped: l.skipped,
    );
  }
}

/// Paiements dont le test peut couper la lecture.
class ScreenPayments extends PaymentRepository {
  ScreenPayments(
    super.db,
    super.pending, {
    required super.operations,
    required super.verifications,
  });

  bool offline = false, failing = false;

  @override
  Future<Loaded<List<Payment>>> readForDocs(
    String ws,
    List<String> docIds,
  ) async {
    if (failing) throw StateError('refusé');
    final l = await super.readForDocs(ws, docIds);
    return Loaded(
      l.value,
      fromCache: l.fromCache || offline,
      skipped: l.skipped,
    );
  }
}

/// Les dépôts des écrans de dettes, tous sur la même base.
class DebtWorld {
  DebtWorld(this.db, {Outbox? outbox}) {
    final real = CashServices.fromFirestore(db, outbox: outbox);
    final repos = ReceiptRepos(db, outbox: outbox);
    debts = ScreenDebts(
      db,
      AuditLog(db),
      PendingWrites(),
      operations: real.operations,
    );
    books = ScreenBooks(db, AuditLog(db));
    documents = ScreenDocuments(db, AuditLog(db), real.directory);
    payments = ScreenPayments(
      db,
      PendingWrites(),
      operations: real.operations,
      verifications: real.verifications,
    );
    cash = CashServices(
      books: books,
      operations: real.operations,
      transfers: real.transfers,
      payments: payments,
      receipts: repos.receipts,
      closures: real.closures,
      debts: debts,
      planning: real.planning,
      recurrences: real.recurrences,
      alertSettings: real.alertSettings,
      backups: real.backups,
      rates: real.rates,
      directory: real.directory,
      documents: documents,
      verifications: real.verifications,
      publicProfiles: real.publicProfiles,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
      outbox: outbox,
    );
  }

  final FirebaseFirestore db;
  late final ScreenBooks books;
  late final ScreenDebts debts;
  late final ScreenDocuments documents;
  late final ScreenPayments payments;
  late final CashServices cash;

  Future<void> putBook(Book b) =>
      db.doc('$root/books/${b.id}').set(b.toCreateMap(lastAuditId: 'x'));

  Future<void> putRate() => db.collection('$root/rates').add({
    'at': DateTime.utc(2026, 12, 20),
    'rateX100': 284550,
    'setByUid': 'dir',
    'setByName': 'Awa',
    'note': '',
    'lastAuditId': 'a',
  });

  Future<void> put(Debt d) =>
      db.doc('$root/books/${d.bookId}/debts/${d.id}').set(d.toMap());

  /// Remboursement [o] de la dette [debtId], déjà enregistré.
  Future<void> putPaid(String debtId, Operation o) async {
    await db.doc('$root/books/b1/operations/${o.id}').set(o.toMap());
    await db.doc('$root/books/b1/debtPayments/${o.id}').set({
      'debtId': debtId,
      'createdByUid': 'cai',
      'createdAt': o.createdAt.millisecondsSinceEpoch,
    });
  }

  Future<List<Map<String, dynamic>>> all(String collection) async => [
    for (final d
        in (await db.collection('$root/books/b1/$collection').get()).docs)
      d.data(),
  ];
}
