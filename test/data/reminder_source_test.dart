import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/invoices_source.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/reminder_source.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/reminders.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/debt_screens.dart' show debt, repayment;
import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';

class _Documents extends DocumentRepository {
  _Documents(super.db, super.audit, super.directory);

  final cut = Cut();
  int reads = 0;

  /// Écoutes encore ouvertes.
  int open = 0;

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) {
    reads++;
    expect(limit, InvoicesSource.pageSize);
    return Stream.multi((out) {
      open++;
      final sub = cut
          .on(super.watch(ws, limit: limit))
          .listen(out.add, onError: out.addError);
      out.onCancel = () {
        open--;
        return sub.cancel();
      };
    });
  }
}

class _Payments extends PaymentRepository {
  _Payments(
    super.db,
    super.pending, {
    required super.operations,
    required super.verifications,
  });

  final cut = Cut();

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) =>
      cut.on(super.watchForDocs(ws, docIds));
}

class _Debts extends DebtRepository {
  _Debts(super.db, super.audit, super.pending, {required super.operations});

  bool offline = false, failing = false;
  int skipped = 0;

  /// Livres demandés.
  final asked = <String>[];

  @override
  Future<Loaded<List<DebtView>>> readDue(
    String ws,
    List<String> bookIds, {
    required int fromMs,
    required int toMs,
  }) async {
    asked.addAll(bookIds);
    if (failing) throw StateError('refusé');
    final l = await super.readDue(ws, bookIds, fromMs: fromMs, toMs: toMs);
    return Loaded(
      l.value,
      fromCache: l.fromCache || offline,
      skipped: l.skipped + skipped,
    );
  }
}

void main() {
  late GatedFirestore db;
  late PlanningWorld world;
  late _Documents documents;
  late _Payments payments;
  late _Debts debts;
  late ReminderSource source;

  /// Jour d'une échéance proche : le 24 décembre.
  final soon = day(2026, 12, 24);
  final chief = member(Role.chargeFinances, books: const ['b1', 'b2', 'b3']);

  Future<void> putDoc(Document d) =>
      db.doc('$root/documents/${d.id}').set(d.toMap());

  Future<void> putDebt(Debt d) =>
      db.doc('$root/books/${d.bookId}/debts/${d.id}').set(d.toMap());

  Future<List<Reminder>?> read(Member me, [DateTime? now]) =>
      source.read(ws, me, now ?? receiptNow);

  Future<Set<ReminderKind>?> kinds(Member me) async {
    final l = await read(me);
    return l == null ? null : {for (final r in l) r.kind};
  }

  ReminderSource newSource({Duration limit = serverReadLimit}) =>
      ReminderSource(
        books: world.books,
        documents: documents,
        payments: payments,
        debts: debts,
        recurrences: world.recurrences,
        alertSettings: world.alertSettings,
        limit: limit,
      );

  setUp(() async {
    db = GatedFirestore();
    world = PlanningWorld(db);
    documents = _Documents(db, AuditLog(db), world.cash.directory);
    payments = _Payments(
      db,
      PendingWrites(),
      operations: world.operations,
      verifications: world.cash.verifications,
    );
    debts = _Debts(
      db,
      AuditLog(db),
      PendingWrites(),
      operations: world.operations,
    );
    source = newSource();
    for (final id in ['b1', 'b2']) {
      await world.putBook(book(id, 'Livre $id'));
    }
    await world.putBook(book('b3', 'Ancien', archived: true));
    await putDoc(doc(id: 'f1', dueMs: soon));
    await putDebt(debt(dueMs: soon));
    await world.putRecurrence(recurrence(startMs: soon));
    await world.putThresholds('b1', usd: 100);
  });

  test('tous les genres, comptés sur tous les livres ouverts', () async {
    await putDebt(debt(id: 'd2', bookId: 'b2', dueMs: soon));
    await world.putRecurrence(recurrence(bookId: 'b2', startMs: soon));
    await world.putThresholds('b2', cdf: 100);
    final l = (await read(chief))!;
    expect(
      [for (final r in l.take(5)) (r.at.day, r.text)],
      [
        (23, '2 livres ont un solde bas.'),
        (24, "1 facture arrive à échéance aujourd'hui."),
        (24, "2 dettes ou créances arrivent à échéance aujourd'hui."),
        (24, "2 récurrences arrivent à échéance aujourd'hui."),
        (25, '1 facture est en retard.'),
      ],
    );
  });

  test('livre archivé : ni dette, ni récurrence, ni solde', () async {
    for (final id in ['b1', 'b2']) {
      await world.putBook(book(id, 'Livre $id', archived: true));
    }
    expect(await kinds(chief), {
      ReminderKind.invoiceDue,
      ReminderKind.invoiceOverdue,
    });
    expect(debts.asked, isEmpty);
    expect(world.recurrences.asked, isEmpty);
    expect(world.alertSettings.asked, isEmpty);
  });

  test('facture payée, dette remboursée : plus rien à rappeler', () async {
    await db
        .doc('$root/payments/p1')
        .set(pay(docId: 'f1', amountCents: 10000).toMap());
    final o = repayment('o1', 8000);
    await world.putOp(o);
    await db.doc('$root/books/b1/debtPayments/o1').set({
      'debtId': 'd1',
      'createdByUid': 'cai',
      'createdAt': o.createdAt.millisecondsSinceEpoch,
    });
    expect(await kinds(chief), {
      ReminderKind.recurrenceDue,
      ReminderKind.lowBalance,
    });
  });

  group('droits', () {
    test('sans livre : liste vide, rien n’est lu', () async {
      expect(await read(member(Role.chargeFinances, books: const [])), isEmpty);
      expect(documents.reads, 0);
      expect(debts.asked, isEmpty);
      expect(world.recurrences.asked, isEmpty);
      expect(world.alertSettings.asked, isEmpty);
    });

    test('révoqué : liste vide, rien n’est lu', () async {
      final me = Member(
        uid: 'x',
        displayName: 'Awa',
        email: 'awa@radio.cd',
        role: Role.directeur,
        status: MemberStatus.revoked,
      );
      expect(await read(me), isEmpty);
      expect(documents.reads, 0);
    });

    test('Caissier : les récurrences ne sont ni lues ni rappelées', () async {
      expect(await kinds(member(Role.caissier)), {
        ReminderKind.invoiceDue,
        ReminderKind.invoiceOverdue,
        ReminderKind.debtDue,
        ReminderKind.lowBalance,
      });
      expect(world.recurrences.asked, isEmpty);
      expect(debts.asked, ['b1'], reason: 'ses seuls livres');
    });

    test('intérim terminé : pas les dettes non plus', () async {
      expect(await kinds(member(Role.caissierInterim, over: true)), {
        ReminderKind.invoiceDue,
        ReminderKind.invoiceOverdue,
        ReminderKind.lowBalance,
      });
      expect(debts.asked, isEmpty);
    });

    test('dette due après la fin de l’intérim : pas rappelée', () async {
      await putDebt(debt(id: 'd2', dueMs: day(2027, 1, 5)));
      final l = (await read(member(Role.caissierInterim)))!;
      expect(
        [
          for (final r in l)
            if (r.kind == ReminderKind.debtDue) r.at,
        ],
        [DateTime(2026, 12, 24, 8)],
      );
    });
  });

  group('lecture partielle : null', () {
    setUp(() => source = newSource(limit: const Duration(milliseconds: 60)));

    final cases = <String, void Function()>{
      'livres du cache': () => world.books.cut.offline = true,
      'solde en attente d’envoi': () => world.books.cut.sending = true,
      'livre illisible': () => world.books.cut.skipped = 1,
      'livres refusés': () => world.books.cut.failing = true,
      'livres muets': () => world.books.cut.silent = true,
      'un livre refusé': () => world.bookReads.refuse('$root/books/b2'),
      'documents du cache': () => documents.cut.offline = true,
      'document en attente d’envoi': () => documents.cut.sending = true,
      'document illisible': () => documents.cut.skipped = 1,
      'documents refusés': () => documents.cut.failing = true,
      'paiements du cache': () => payments.cut.offline = true,
      'paiement illisible': () => payments.cut.skipped = 1,
      'paiements refusés': () => payments.cut.failing = true,
      'dettes du cache': () => debts.offline = true,
      'dette illisible': () => debts.skipped = 1,
      'dettes refusées': () => debts.failing = true,
      'récurrences du cache': () => world.recurrences.cut.offline = true,
      'récurrence illisible': () => world.recurrences.cut.skipped = 1,
      'récurrences refusées': () => world.recurrences.cut.failing = true,
      'seuils du cache': () => world.alertSettings.cut.offline = true,
      'seuils illisibles': () => world.alertSettings.cut.skipped = 1,
      'seuils refusés': () => world.alertSettings.refused.add('b2'),
    };
    for (final MapEntry(key: name, value: spoil) in cases.entries) {
      test(name, () async {
        spoil();
        expect(await read(chief), isNull);
        expect(documents.open, 0);
      });
    }

    test('remboursement pas arrivé', () async {
      await db.doc('$root/books/b1/debtPayments/o1').set({
        'debtId': 'd1',
        'createdByUid': 'cai',
        'createdAt': 1,
      });
      expect(await read(chief), isNull);
    });
  });

  test('150 documents lus : il peut y en avoir d’autres, « Au '
      'moins »', () async {
    for (var i = 1; i < InvoicesSource.pageSize; i++) {
      await putDoc(doc(id: 'q$i', type: DocType.proforma));
    }
    final l = (await read(chief))!;
    expect(
      l.firstWhere((r) => r.kind == ReminderKind.invoiceDue).text,
      "Au moins 1 facture arrive à échéance aujourd'hui.",
    );
  });

  test('plus aucune écoute après la lecture', () async {
    expect(await read(chief), isNotNull);
    expect(documents.open, 0);
  });
}
