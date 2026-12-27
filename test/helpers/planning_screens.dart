import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/planning_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';

import 'receipt_screens.dart';

/// Budget de 100,00 $ en fournitures, décembre 2026.
Budget budget({
  String bookId = 'b1',
  int year = 2026,
  int month = 12,
  String categoryId = 'fournitures',
  Currency currency = Currency.usd,
  int amountCents = 10000,
}) => Budget(
  bookId: bookId,
  year: year,
  month: month,
  categoryId: categoryId,
  currency: currency,
  amountCents: amountCents,
  updatedByUid: 'dir',
  updatedByName: 'Bola',
  updatedAt: DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch,
);

/// Sortie en fournitures, le 20 décembre 2026 sauf [month].
Operation spending(
  String id,
  int cents, {
  String bookId = 'b1',
  OpKind kind = OpKind.sortie,
  String categoryId = 'fournitures',
  Currency currency = Currency.usd,
  OpStatus status = OpStatus.active,
  String? transferId,
  String? paymentId,
  int month = 12,
}) => Operation(
  id: id,
  bookId: bookId,
  kind: kind,
  title: 'Dépense $id',
  currency: currency,
  amountCents: cents,
  rateX100: 284550,
  date: DateTime.utc(2026, month, 20),
  categoryId: categoryId,
  note: '',
  status: status,
  createdByUid: 'cai',
  createdByName: 'Bola',
  createdAt: DateTime.utc(2026, month, 20, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: transferId,
  paymentId: paymentId,
  toCurrency: kind == OpKind.change ? Currency.cdf : null,
  toAmountCents: kind == OpKind.change ? 100000 : null,
);

/// Ce qu'un test peut faire subir à une lecture suivie.
class Cut {
  final _errors = StreamController<void>.broadcast();

  /// Tout vient du cache, sans confirmation du serveur.
  bool offline = false;

  /// Une écriture de cet appareil attend encore le serveur.
  bool sending = false;

  /// La lecture ne répond jamais, ou est refusée.
  bool silent = false, failing = false;

  /// Documents illisibles ajoutés au compte.
  int skipped = 0;

  /// La lecture en cours est coupée par une erreur.
  void fail() => _errors.add(null);

  Stream<Loaded<T>> on<T>(Stream<Loaded<T>> source) => Stream.multi((out) {
    if (silent) return;
    if (failing) return out.addError(StateError('refusé'));
    final sub = source.listen(
      (l) => out.add(
        Loaded(
          l.value,
          fromCache: l.fromCache || offline,
          pending: l.pending || sending,
          skipped: l.skipped + skipped,
        ),
      ),
      onError: out.addError,
    );
    final cut = _errors.stream.listen((_) => out.addError(StateError('coupé')));
    out.onCancel = () async {
      await sub.cancel();
      await cut.cancel();
    };
  });
}

/// Les opérations réelles, dont le test peut couper la lecture du mois.
class ScreenOperations extends OperationRepository {
  ScreenOperations(super.db, super.audit);

  final cut = Cut();

  /// Mois demandés : livre, année, mois.
  final asked = <(String, int, int)>[];

  @override
  Stream<Loaded<List<Operation>>> watchMonthLoaded(
    String ws,
    String bookId,
    int year,
    int month,
  ) {
    asked.add((bookId, year, month));
    return cut.on(super.watchMonthLoaded(ws, bookId, year, month));
  }
}

/// Le dépôt réel, dont le test peut couper la lecture des budgets.
class ScreenPlanning extends PlanningRepository {
  ScreenPlanning(super.db, super.pending) : super(now: () => receiptNow);

  final cut = Cut();

  /// Appels à [saveBudget] et à [copyPreviousMonth].
  int saves = 0, copies = 0;

  /// Retient la copie, tant qu'il n'est pas terminé.
  Completer<void>? holdingCopy;

  @override
  Stream<Loaded<List<Budget>>> watchBudgets(
    String ws,
    String bookId,
    int year,
    int month,
  ) => cut.on(super.watchBudgets(ws, bookId, year, month));

  @override
  Future<void> saveBudget(
    String ws,
    Member by,
    Budget b, {
    void Function()? onSent,
  }) {
    saves++;
    return super.saveBudget(ws, by, b, onSent: onSent);
  }

  @override
  Future<int> copyPreviousMonth(
    String ws,
    Member by,
    String bookId,
    int year,
    int month,
  ) async {
    copies++;
    await holdingCopy?.future;
    return super.copyPreviousMonth(ws, by, bookId, year, month);
  }
}

/// Les dépôts des écrans de budgets, tous sur la même base.
class PlanningWorld {
  PlanningWorld(this.db) {
    final real = CashServices.fromFirestore(db);
    operations = ScreenOperations(db, AuditLog(db));
    planning = ScreenPlanning(db, PendingWrites());
    cash = CashServices(
      books: real.books,
      operations: operations,
      transfers: real.transfers,
      payments: real.payments,
      receipts: real.receipts,
      closures: real.closures,
      debts: real.debts,
      planning: planning,
      rates: real.rates,
      directory: real.directory,
      documents: real.documents,
      verifications: real.verifications,
      publicProfiles: real.publicProfiles,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
    );
  }

  final FirebaseFirestore db;
  late final ScreenOperations operations;
  late final ScreenPlanning planning;
  late final CashServices cash;

  Future<void> putBook(Book b) =>
      db.doc('$root/books/${b.id}').set(b.toCreateMap(lastAuditId: 'x'));

  Future<void> putBudget(Budget b) =>
      db.doc('$root/books/${b.bookId}/budgets/${b.id}').set(b.toMap());

  Future<void> putOp(Operation o) =>
      db.doc('$root/books/${o.bookId}/operations/${o.id}').set(o.toMap());

  Future<Map<String, Map<String, dynamic>>> budgets([
    String bookId = 'b1',
  ]) async => {
    for (final d
        in (await db.collection('$root/books/$bookId/budgets').get()).docs)
      d.id: d.data(),
  };
}
