import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:livre_de_caisse/data/alert_settings_repository.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/planning_repository.dart';
import 'package:livre_de_caisse/data/recurrence_repository.dart';
import 'package:livre_de_caisse/data/report_source.dart';
import 'package:livre_de_caisse/domain/alert_settings.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/goal.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';

import 'receipt_screens.dart';
import 'refused_reads.dart';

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

int dayMs(int year, int month, int day) =>
    DateTime.utc(year, month, day).millisecondsSinceEpoch;

/// « Loyer du studio », sortie de 120,00 $ chaque mois depuis le 30 septembre
/// 2026 : trois échéances dues à l'heure des écrans.
Recurrence recurrence({
  String id = 'r1',
  String bookId = 'b1',
  String title = 'Loyer du studio',
  OpKind kind = OpKind.sortie,
  Currency currency = Currency.usd,
  int amountCents = 12000,
  String note = '',
  Frequency frequency = Frequency.monthly,
  int? startMs,
  int nextIndex = 0,
  bool active = true,
  int rev = 1,
  String updatedByUid = 'dir',
}) => Recurrence(
  id: id,
  bookId: bookId,
  title: title,
  kind: kind,
  categoryId: 'loyerLocaux',
  currency: currency,
  amountCents: amountCents,
  note: note,
  frequency: frequency,
  startMs: startMs ?? dayMs(2026, 9, 30),
  nextIndex: nextIndex,
  active: active,
  updatedByUid: updatedByUid,
  updatedByName: 'Bola',
  updatedAt: DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch,
  rev: rev,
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
          incomplete: l.incomplete,
          skipped: l.skipped + skipped,
          failed: l.failed,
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
  ScreenOperations(super.db, super.audit, {super.outbox});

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

  /// Appels à [readBudgets], refus de la lecture, et réponse du cache seul.
  int budgetReads = 0;
  Object? budgetError;
  bool unconfirmedBudgets = false;

  @override
  Future<Loaded<List<Budget>>> readBudgets(
    String ws,
    String bookId,
    int year,
    int month,
  ) async {
    budgetReads++;
    if (budgetError case final e?) throw e;
    final read = await super.readBudgets(ws, bookId, year, month);
    return Loaded(
      read.value,
      fromCache: read.fromCache || unconfirmedBudgets,
      skipped: read.skipped,
    );
  }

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

/// Le dépôt réel, dont le test peut couper la lecture.
class ScreenRecurrences extends RecurrenceRepository {
  ScreenRecurrences(super.db, super.pending, {required super.operations})
    : super(now: () => receiptNow);

  final cut = Cut();

  /// Comme après un redémarrage : une correction de cet appareil attend encore.
  bool waiting = false;

  @override
  bool awaitsServer(String ws, Recurrence r) =>
      waiting || super.awaitsServer(ws, r);

  /// Rang de l'appel à [skip] que le serveur refuse, et refus d'une reprise.
  int refusedSkip = 0;
  bool refuseResume = false;

  @override
  Future<void> setActive(
    String ws,
    Member by,
    Recurrence r,
    bool active, {
    void Function()? onSent,
  }) {
    if (active && refuseResume) {
      onSent?.call();
      return Future.error(const OperationException('Reprise refusée.'));
    }
    return super.setActive(ws, by, r, active, onSent: onSent);
  }

  /// Appels à chaque écriture.
  int saves = 0, validations = 0, skips = 0;

  /// Livres demandés, dans l'ordre.
  final asked = <String>[];

  @override
  Stream<Loaded<List<Recurrence>>> watch(String ws, String bookId) {
    asked.add(bookId);
    return cut.on(super.watch(ws, bookId));
  }

  @override
  Future<String> save(
    String ws,
    Member by,
    Recurrence r, {
    Recurrence? before,
    void Function()? onSent,
  }) {
    saves++;
    return super.save(ws, by, r, before: before, onSent: onSent);
  }

  @override
  Future<OccurrenceOutcome> validate(
    String ws,
    Member by,
    Recurrence r, {
    required Book book,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) {
    validations++;
    return super.validate(
      ws,
      by,
      r,
      book: book,
      amountCents: amountCents,
      rateX100: rateX100,
      date: date,
      onSent: onSent,
    );
  }

  @override
  Future<void> skip(
    String ws,
    Member by,
    Recurrence r, {
    void Function()? onSent,
  }) {
    skips++;
    if (skips == refusedSkip) {
      onSent?.call();
      return Future.error(const OperationException('Passage refusé.'));
    }
    return super.skip(ws, by, r, onSent: onSent);
  }
}

/// Les seuils réels, dont le test peut couper la lecture.
class ScreenAlertSettings extends AlertSettingsRepository {
  ScreenAlertSettings(super.db, super.pending) : super(now: () => receiptNow);

  final cut = Cut();

  /// Livres demandés, dans l'ordre, et ceux dont la lecture est refusée.
  final asked = <String>[], refused = <String>{};

  @override
  Stream<Loaded<Map<String, BookThresholds>>> watch(
    String ws,
    List<String> bookIds,
  ) {
    asked.addAll(bookIds);
    return bookIds.any(refused.contains)
        ? Stream.error(StateError('refusé'))
        : cut.on(super.watch(ws, bookIds));
  }
}

/// Les dépôts des écrans de budgets, d'objectifs et de récurrences, tous sur la même base.
class PlanningWorld {
  PlanningWorld(
    this.db, {
    Outbox? outbox,
    ReportSource Function(OperationRepository, BookRepository)? reports,
  }) {
    final real = CashServices.fromFirestore(db);
    bookReads = RefusedReads(db);
    books = ScreenBooks(bookReads, AuditLog(db));
    operations = ScreenOperations(db, AuditLog(db), outbox: outbox);
    planning = ScreenPlanning(db, PendingWrites());
    recurrences = ScreenRecurrences(
      db,
      PendingWrites(),
      operations: operations,
    );
    alertSettings = ScreenAlertSettings(db, PendingWrites());
    cash = CashServices(
      books: books,
      operations: operations,
      transfers: real.transfers,
      payments: real.payments,
      receipts: real.receipts,
      closures: real.closures,
      debts: real.debts,
      planning: planning,
      recurrences: recurrences,
      alertSettings: alertSettings,
      backups: real.backups,
      rates: real.rates,
      directory: real.directory,
      documents: real.documents,
      verifications: real.verifications,
      publicProfiles: real.publicProfiles,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
      reports: reports?.call(operations, books),
    );
  }

  final FirebaseFirestore db;
  late final ScreenBooks books;

  /// Ce que le serveur refuse au dépôt des livres.
  late final RefusedReads bookReads;
  late final ScreenOperations operations;
  late final ScreenPlanning planning;
  late final ScreenRecurrences recurrences;
  late final ScreenAlertSettings alertSettings;
  late final CashServices cash;

  Future<void> putBook(Book b) =>
      db.doc('$root/books/${b.id}').set(b.toCreateMap(lastAuditId: 'x'));

  Future<void> putBudget(Budget b) =>
      db.doc('$root/books/${b.bookId}/budgets/${b.id}').set(b.toMap());

  Future<void> putGoal(Goal g) =>
      db.doc('$root/books/${g.bookId}/goals/${g.id}').set(g.toMap());

  Future<void> putMove(GoalMove m, [String bookId = 'b1']) =>
      db.doc('$root/books/$bookId/goalMoves/${m.id}').set(m.toMap());

  Future<void> putRecurrence(Recurrence r) =>
      db.doc('$root/books/${r.bookId}/recurrences/${r.id}').set(r.toMap());

  Future<void> putThresholds(String bookId, {int? usd, int? cdf}) => db
      .doc('$root/alertSettings/$bookId')
      .set(
        BookThresholds(
          bookId: bookId,
          lowUsdCents: usd,
          lowCdfCents: cdf,
        ).toMap(updatedByUid: 'dir', updatedByName: 'Bola', updatedAt: 1),
      );

  Future<void> putRate() => db.collection('$root/rates').add({
    'at': DateTime.utc(2026, 12, 20),
    'rateX100': 284550,
    'setByUid': 'dir',
    'setByName': 'Awa',
    'note': '',
    'lastAuditId': 'a',
  });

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
