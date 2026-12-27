import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/planning_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/goal.dart';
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

/// « Émetteur », 500,00 $ à mettre de côté dans le livre b1.
Goal goal({
  String id = 'g1',
  String bookId = 'b1',
  String name = 'Émetteur',
  Currency currency = Currency.usd,
  int targetCents = 50000,
  int? dueMs,
  bool archived = false,
}) => Goal(
  id: id,
  bookId: bookId,
  name: name,
  currency: currency,
  targetCents: targetCents,
  dueMs: dueMs,
  archived: archived,
  updatedByUid: 'dir',
  updatedByName: 'Bola',
  updatedAt: DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch,
);

/// Apport à [goalId], ou retrait si [cents] est négatif.
GoalMove goalMove(String id, int cents, {String goalId = 'g1'}) => GoalMove(
  id: id,
  goalId: goalId,
  amountCents: cents,
  byUid: 'dir',
  byName: 'Bola',
  at: DateTime.utc(2026, 12, 4, 12).millisecondsSinceEpoch,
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

/// Les livres réels, dont le test peut couper la lecture.
class ScreenBooks extends BookRepository {
  ScreenBooks(super.db, super.audit);

  final cut = Cut();

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) =>
      cut.on(super.watchBooksLoaded(ws, me));
}

/// Le dépôt réel, dont le test peut couper la lecture des budgets et des
/// objectifs.
class ScreenPlanning extends PlanningRepository {
  ScreenPlanning(super.db, super.pending) : super(now: () => receiptNow);

  final cut = Cut(), goalsCut = Cut();

  /// Appels à [saveBudget] et à [copyPreviousMonth].
  int saves = 0, copies = 0;

  /// Appels à [saveGoal] et à [moveGoal].
  int goalSaves = 0, goalMoves = 0;

  /// Les mouvements des objectifs ne sont pas encore arrivés.
  bool movesMissing = false;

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
  Stream<Loaded<List<GoalView>>> watchGoals(String ws, String bookId) =>
      goalsCut.on(
        super
            .watchGoals(ws, bookId)
            .map(
              (l) => !movesMissing
                  ? l
                  : Loaded([
                      for (final v in l.value)
                        (
                          goal: v.goal,
                          state: goalStateOf(v.goal, const [], complete: false),
                        ),
                    ], fromCache: l.fromCache),
            ),
      );

  @override
  Future<String> saveGoal(
    String ws,
    Member by,
    Goal g, {
    Goal? before,
    void Function()? onSent,
  }) {
    goalSaves++;
    return super.saveGoal(ws, by, g, before: before, onSent: onSent);
  }

  @override
  Future<void> moveGoal(
    String ws,
    Member by,
    Goal g,
    int amountCents, {
    void Function()? onSent,
  }) {
    goalMoves++;
    return super.moveGoal(ws, by, g, amountCents, onSent: onSent);
  }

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

/// Les dépôts des écrans de budgets et d'objectifs, tous sur la même base.
class PlanningWorld {
  PlanningWorld(this.db) {
    final real = CashServices.fromFirestore(db);
    books = ScreenBooks(db, AuditLog(db));
    operations = ScreenOperations(db, AuditLog(db));
    planning = ScreenPlanning(db, PendingWrites());
    cash = CashServices(
      books: books,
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
  late final ScreenBooks books;
  late final ScreenOperations operations;
  late final ScreenPlanning planning;
  late final CashServices cash;

  Future<void> putBook(Book b) =>
      db.doc('$root/books/${b.id}').set(b.toCreateMap(lastAuditId: 'x'));

  Future<void> putBudget(Budget b) =>
      db.doc('$root/books/${b.bookId}/budgets/${b.id}').set(b.toMap());

  Future<void> putGoal(Goal g) =>
      db.doc('$root/books/${g.bookId}/goals/${g.id}').set(g.toMap());

  Future<void> putMove(GoalMove m, [String bookId = 'b1']) =>
      db.doc('$root/books/$bookId/goalMoves/${m.id}').set(m.toMap());

  Future<List<Map<String, dynamic>>> docs(String name) async => [
    for (final d in (await db.collection('$root/books/b1/$name').get()).docs)
      d.data(),
  ];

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
