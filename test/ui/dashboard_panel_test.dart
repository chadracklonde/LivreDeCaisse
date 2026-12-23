import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/invoices_source.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/seen_rate_gaps.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/dashboard_panel.dart';
import 'package:livre_de_caisse/ui/receivables_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/flaky_prefs.dart';

const _ws = 'w1';
final _noon = DateTime(2026, 12, 22, 12);

Member _m(
  String uid,
  Role role, {
  List<String> books = const ['b1'],
  DateTime? from,
  DateTime? until,
}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  bookIds: books,
  interimFrom: from,
  interimUntil: until,
);

final _dir = _m('dir', Role.directeur, books: const []);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);
final _ended = _m(
  'int',
  Role.caissierInterim,
  from: DateTime(2026, 12, 1),
  until: DateTime(2026, 12, 20),
);

class _Docs implements DocumentRepository {
  final ctrl = StreamController<Loaded<List<Document>>>.broadcast();

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) =>
      ctrl.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Payments implements PaymentRepository {
  final ctrl = StreamController<Loaded<List<Payment>>>.broadcast();

  /// Un flux par groupe de factures, dans l'ordre des demandes.
  bool byGroup = false;
  final ctrls = <StreamController<Loaded<List<Payment>>>>[];

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    if (!byGroup) return ctrl.stream;
    ctrls.add(StreamController.broadcast());
    return ctrls.last.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Books extends BookRepository {
  _Books(super.db, super.audit);
  int watches = 0;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) {
    watches++;
    return super.watchBooksLoaded(ws, me);
  }
}

class _Closures extends ClosureRepository {
  _Closures(super.db, super.audit, super.pending);
  final asked = <String>[];
  Stream<Loaded<List<Closure>>>? answer;

  @override
  Stream<Loaded<List<Closure>>> watchSubmitted(
    String ws,
    String bookId, {
    int limit = 20,
  }) {
    asked.add(bookId);
    return answer ?? super.watchSubmitted(ws, bookId, limit: limit);
  }
}

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late FirebaseFirestore db;
  late _Docs docs;
  late _Payments payments;
  late _Books books;
  late _Closures closures;
  late CashServices cash;
  late InvoicesSource source;
  late List<String> actions;

  setUp(() {
    db = FakeFirebaseFirestore();
    docs = _Docs();
    payments = _Payments();
    final real = CashServices.fromFirestore(db);
    books = _Books(db, real.audit);
    closures = _Closures(db, real.audit, PendingWrites());
    cash = CashServices(
      books: books,
      operations: real.operations,
      transfers: real.transfers,
      payments: payments,
      closures: closures,
      rates: real.rates,
      directory: real.directory,
      documents: docs,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
    );
    source = InvoicesSource(
      documents: docs,
      payments: payments,
      workspaceId: _ws,
    )..start();
    actions = [];
  });

  tearDown(() => source.dispose());

  Widget panel(
    Member me, {
    int unseen = 0,
    bool unavailable = false,
    bool capped = false,
    SeenRateGaps? gaps,
  }) => DashboardPanel(
    invoices: source,
    me: me,
    workspaceId: _ws,
    cash: cash,
    unseenCancellations: unseen,
    cancellationsUnavailable: unavailable,
    cancellationsCapped: capped,
    seenRateGaps: gaps,
    onOpenCancellations: () => actions.add('annulations'),
    onOpenReceivables: () => actions.add('encaisser'),
    onOpenDocuments: () => actions.add('documents'),
    onOpenInvoice: (d) => actions.add('facture ${d.id}'),
    onOpenBook: (b) => actions.add('livre ${b.id}'),
    now: () => _noon,
  );

  Future<void> pump(
    WidgetTester tester, {
    Member? me,
    int unseen = 0,
    bool unavailable = false,
    bool capped = false,
    SeenRateGaps? gaps,
    Size size = const Size(400, 2400),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: ListView(
            children: [
              panel(
                me ?? _dir,
                unseen: unseen,
                unavailable: unavailable,
                capped: capped,
                gaps: gaps,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> emit(
    WidgetTester tester,
    List<Document> d, {
    List<Payment>? paid = const [],
    bool cache = false,
    bool paidFromCache = false,
  }) async {
    docs.ctrl.add(Loaded(d, fromCache: cache));
    await tester.pump();
    if (paid != null) payments.ctrl.add(Loaded(paid, fromCache: paidFromCache));
    await tester.pumpAndSettle();
  }

  Future<void> putBook(String id, String name, {bool archived = false}) => db
      .doc('workspaces/$_ws/books/$id')
      .set(
        Book(
          id: id,
          name: name,
          type: BookType.caisseEspeces,
          color: 1,
          archived: archived,
          openingUsdCents: 0,
          openingCdfCents: 0,
          balanceUsdCents: 0,
          balanceCdfCents: 0,
          createdAt: DateTime.utc(2026),
        ).toCreateMap(lastAuditId: 'a')..['archived'] = archived,
      );

  Future<void> putClosure(String book, String id, {String by = 'cai'}) => db
      .doc('workspaces/$_ws/books/$book/closures/$id')
      .set(
        Closure(
          id: id,
          bookId: book,
          expectedUsdCents: 0,
          expectedCdfCents: 0,
          countedUsdCents: 0,
          countedCdfCents: 0,
          billsUsd: const {},
          billsCdf: const {},
          note: '',
          status: ClosureStatus.submitted,
          submittedByUid: by,
          submittedByName: 'Nom',
          submittedAsInterim: false,
          submittedAtMs: 1,
          rev: 1,
        ).toMap(),
      );

  Finder key(String k) => find.byKey(Key(k));

  /// Le texte d'une note.
  Finder inKey(String k) =>
      find.descendant(of: key(k), matching: find.byType(Text));
  String figure(WidgetTester tester, String k) =>
      _plain(tester.widget<Text>(key(k)).data!);

  /// Tout le texte d'une alerte.
  String alert(WidgetTester tester, String k) => _plain(
    [
      for (final t in tester.widgetList<Text>(
        find.descendant(of: key(k), matching: find.byType(Text)),
      ))
        t.data!,
    ].join(' | '),
  );

  Future<void> tap(WidgetTester tester, String k) async {
    await tester.tap(key(k));
    await tester.pumpAndSettle();
  }

  final old = day(2026, 11, 1);

  group('chiffres', () {
    testWidgets('une carte par devise ; à encaisser égale la somme des lignes '
        'et le total de la page', (tester) async {
      final list = [
        doc(id: 'a', lines: [line(100, 12345)]),
        doc(id: 'b', lines: [line(100, 6789)], dateMs: old),
        doc(id: 'c', lines: [line(100, 1000)]),
        doc(id: 'x', status: DocStatus.cancelled),
        doc(id: 'q', type: DocType.proforma),
        doc(id: 'f', currency: Currency.cdf, lines: [line(100, 500000)]),
      ];
      final paid = [
        pay(id: '1', docId: 'a', amountCents: 2345),
        pay(id: '2', docId: 'c', amountCents: 1500),
        // Francs encaissés pour une facture en dollars : imputés en dollars.
        pay(
          id: '3',
          docId: 'b',
          currency: Currency.cdf,
          amountCents: 284550,
          creditCents: 89,
        ),
        pay(id: '4', docId: 'a', amountCents: 999, cancelled: true),
      ];
      await pump(tester);
      await emit(tester, list, paid: paid);
      expect(figure(tester, 'dash-collected-USD'), '39,34 \$');
      expect(figure(tester, 'dash-tocollect-USD'), '167,00 \$');
      expect(figure(tester, 'dash-turnover-USD'), '133,45 \$');
      expect(figure(tester, 'dash-collected-CDF'), '0 FC');
      expect(figure(tester, 'dash-tocollect-CDF'), '5 000 FC');
      expect(find.textContaining('total partiel'), findsNothing);
      expect(find.text('Encaissé'), findsNWidgets(2));
      expect(find.text('À encaisser'), findsNWidgets(2));
      expect(find.text("Chiffre d'affaires du mois"), findsNWidgets(2));

      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: ReceivablesPage(
            invoices: source,
            onOpen: (_) {},
            now: () => _noon,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(figure(tester, 'receivables-total-USD'), '167,00 \$');
      expect(figure(tester, 'receivables-total-CDF'), '5 000 FC');
      expect(_plain(alert(tester, 'receivable-a')), contains('100,00 \$'));
      expect(_plain(alert(tester, 'receivable-b')), contains('67,00 \$'));
      expect(key('receivable-c'), findsNothing);
    });

    testWidgets('une devise sans facture n\'a pas de carte', (tester) async {
      await pump(tester);
      await emit(tester, [doc(id: 'a')]);
      expect(key('dash-tocollect-USD'), findsOneWidget);
      expect(key('dash-tocollect-CDF'), findsNothing);
    });

    testWidgets('150 documents : total partiel, et la limite est dite', (
      tester,
    ) async {
      await pump(tester);
      await emit(tester, [
        doc(id: 'a'),
        for (var i = 0; i < 149; i++) doc(id: 'p$i', type: DocType.proforma),
      ]);
      expect(find.textContaining('total partiel'), findsOneWidget);
      expect(
        find.text(
          'Ces chiffres ne portent que sur les 150 documents les plus récents.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('lecture impossible ou cache vide : non chargées, jamais 0', (
      tester,
    ) async {
      await pump(tester);
      expect(find.textContaining('0,00'), findsNothing);
      await emit(tester, const [], cache: true);
      expect(find.text('Factures non chargées'), findsOneWidget);
      expect(find.textContaining('0,00'), findsNothing);
      expect(key('open-receivables'), findsNothing);
      await emit(tester, const []);
      expect(find.text('Factures non chargées'), findsNothing);
      expect(find.text('Aucune facture pour le moment.'), findsOneWidget);
    });

    testWidgets('première lecture en erreur : non chargées', (tester) async {
      await pump(tester);
      docs.ctrl.addError(StateError('refusé'));
      await tester.pumpAndSettle();
      expect(find.text('Factures non chargées'), findsOneWidget);
    });

    testWidgets('lecture en erreur : « Réessayer » relit', (tester) async {
      await pump(tester);
      docs.ctrl.addError(StateError('refusé'));
      await tester.pumpAndSettle();
      await tap(tester, 'invoices-retry');
      expect(key('invoices-retry'), findsNothing);
      await emit(tester, [doc(id: 'a')], paid: null);
      payments.ctrl.addError(StateError('refusé'));
      await tester.pumpAndSettle();
      await tap(tester, 'invoices-retry');
      payments.ctrl.add(const Loaded([]));
      await tester.pumpAndSettle();
      expect(key('invoices-retry'), findsNothing);
      expect(figure(tester, 'dash-collected-USD'), '0,00 \$');
    });

    testWidgets('devis du cache, sans facture : non chargées', (tester) async {
      await pump(tester);
      await emit(tester, [doc(type: DocType.quote)], cache: true, paid: null);
      expect(find.text('Factures non chargées'), findsOneWidget);
    });

    testWidgets('paiements non reçus : aucun zéro certain', (tester) async {
      await pump(tester);
      await emit(tester, [doc(id: 'a', dateMs: old)], paid: null);
      expect(find.textContaining('total partiel'), findsOneWidget);
      expect(figure(tester, 'dash-collected-USD'), 'Non connu');
      expect(figure(tester, 'dash-tocollect-USD'), '100,00 \$');
      // Les documents sont confirmés : ce zéro-là est vrai.
      expect(figure(tester, 'dash-turnover-USD'), '0,00 \$');
      expect(
        find.text('Des paiements récents peuvent manquer.'),
        findsOneWidget,
      );
    });

    testWidgets('« À encaisser » s\'ouvre depuis les chiffres', (tester) async {
      await pump(tester, me: _cai);
      await emit(tester, [doc(id: 'a')]);
      await tap(tester, 'open-receivables');
      expect(actions, ['encaisser']);
    });
  });

  group('alertes', () {
    testWidgets('rien à signaler : aucune alerte', (tester) async {
      await putBook('b1', 'Studio');
      await pump(tester);
      await emit(tester, [
        doc(id: 'a'),
        doc(id: 'q', type: DocType.quote, validUntilMs: day(2026, 12, 22)),
      ]);
      for (final k in [
        'cancelled-payments',
        'overpaid',
        'overdue',
        'cancelled-paid',
        'expired-quotes',
        'closures',
      ]) {
        expect(key('alert-$k'), findsNothing, reason: k);
      }
      expect(find.text('Alertes'), findsNothing);
    });

    testWidgets('paiements annulés : nombre et action', (tester) async {
      await pump(tester, unseen: 2);
      expect(
        alert(tester, 'alert-cancelled-payments'),
        '2 paiements annulés à voir',
      );
      await tap(tester, 'alert-cancelled-payments');
      expect(actions, ['annulations']);
      await pump(tester, unseen: 1);
      expect(
        alert(tester, 'alert-cancelled-payments'),
        '1 paiement annulé à voir',
      );
    });

    testWidgets('liste d\'annulations pleine : « Au moins »', (tester) async {
      await pump(tester, unseen: 300, capped: true);
      expect(
        alert(tester, 'alert-cancelled-payments'),
        'Au moins 300 paiements annulés à voir',
      );
      await pump(tester, unseen: 1, capped: true);
      expect(
        alert(tester, 'alert-cancelled-payments'),
        'Au moins 1 paiement annulé à voir',
      );
    });

    for (final (label, me) in [('Directeur', _dir), ('Chargé', _fin)]) {
      testWidgets('$label : paiements annulés ouverts à tout moment, sans '
          'alerte ni facture reçue', (tester) async {
        await pump(tester, me: me);
        final button = key('open-cancelled-payments');
        expect(key('alert-cancelled-payments'), findsNothing);
        expect(
          find.descendant(
            of: button,
            matching: find.text('Voir les paiements annulés'),
          ),
          findsOneWidget,
        );
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        await tap(tester, 'open-cancelled-payments');
        expect(actions, ['annulations']);
        await emit(tester, [doc(id: 'a')]);
        expect(button, findsOneWidget);
        await pump(tester, me: me, unavailable: true);
        expect(button, findsOneWidget);
      });
    }

    testWidgets('Caissier et intérimaire : pas d\'accès aux annulations', (
      tester,
    ) async {
      for (final me in [_cai, _ended]) {
        await pump(tester, me: me);
        await emit(tester, [doc(id: 'a')]);
        expect(key('dash-tocollect-USD'), findsOneWidget);
        expect(key('open-cancelled-payments'), findsNothing);
      }
    });

    testWidgets('annulations illisibles : dit, pas tu', (tester) async {
      await pump(tester, unavailable: true);
      expect(key('alert-cancelled-unavailable'), findsOneWidget);
    });

    testWidgets('trop payée : une seule ouvre la facture, plusieurs les '
        'documents, un excédent accepté se tait', (tester) async {
      await pump(tester);
      final list = [doc(id: 'a'), doc(id: 'b'), doc(id: 'c')];
      final accepted = pay(
        id: '3',
        docId: 'c',
        amountCents: 12000,
        excessAcceptedCents: 2000,
      );
      await emit(
        tester,
        list,
        paid: [
          pay(id: '1', docId: 'a', amountCents: 12000),
          accepted,
        ],
      );
      expect(
        alert(tester, 'alert-overpaid'),
        '1 facture payée en trop à examiner',
      );
      await tap(tester, 'alert-overpaid');
      await emit(
        tester,
        list,
        paid: [
          pay(id: '1', docId: 'a', amountCents: 12000),
          pay(id: '2', docId: 'b', amountCents: 12000),
          accepted,
        ],
      );
      expect(
        alert(tester, 'alert-overpaid'),
        '2 factures payées en trop à examiner',
      );
      await tap(tester, 'alert-overpaid');
      expect(actions, ['facture a', 'documents']);
      await emit(tester, list, paid: [accepted]);
      expect(key('alert-overpaid'), findsNothing);
    });

    testWidgets('paiement à écart de taux : comptée une fois par facture, '
        'annulés exclus', (tester) async {
      Payment odd(String id, String docId, {bool cancelled = false}) => pay(
        id: id,
        docId: docId,
        currency: Currency.cdf,
        amountCents: 100000,
        creditCents: 5000,
        cancelled: cancelled,
      );
      await pump(tester);
      final list = [
        doc(id: 'a', number: '1/X'),
        doc(id: 'b', number: '2/X'),
        doc(id: 'c', number: '3/X'),
        doc(id: 'x', number: '4/X', status: DocStatus.cancelled),
      ];
      final quiet = [
        odd('3', 'c', cancelled: true),
        odd('4', 'x'),
        // Au taux du jour.
        pay(id: '5', docId: 'c', currency: Currency.cdf, amountCents: 28455000),
      ];
      await emit(tester, list, paid: quiet);
      expect(key('alert-rate-gap'), findsNothing);
      await emit(tester, list, paid: [...quiet, odd('1', 'a'), odd('2', 'a')]);
      expect(
        alert(tester, 'alert-rate-gap'),
        '1 facture avec un paiement à écart de taux | n° 1/X',
      );
      // Soldée : ni trop payée, ni en retard, et pourtant à examiner.
      expect(key('alert-overpaid'), findsNothing);
      await tap(tester, 'alert-rate-gap');
      await emit(tester, list, paid: [...quiet, odd('1', 'a'), odd('2', 'b')]);
      expect(
        alert(tester, 'alert-rate-gap'),
        '2 factures avec un paiement à écart de taux | n° 1/X, n° 2/X',
      );
      await tap(tester, 'alert-rate-gap');
      expect(actions, ['facture a', 'documents']);
    });

    testWidgets('écarts de taux vus : l\'alerte part quand tous le sont, et '
        'revient', (tester) async {
      final prefs = FlakyPrefs();
      final gaps = SeenRateGaps(
        uid: 'dir',
        workspaceId: _ws,
        prefs: () async => prefs,
      );
      Payment odd(String id, String docId) => pay(
        id: id,
        docId: docId,
        currency: Currency.cdf,
        amountCents: 100000,
        creditCents: 5000,
      );
      await pump(tester, gaps: gaps);
      await emit(
        tester,
        [doc(id: 'a', number: '1/X'), doc(id: 'b', number: '2/X')],
        paid: [odd('1', 'a'), odd('2', 'a'), odd('3', 'b')],
      );
      expect(
        key('alert-rate-gap'),
        findsNothing,
        reason: 'mémoire pas encore lue',
      );
      await gaps.load();
      await tester.pumpAndSettle();
      expect(alert(tester, 'alert-rate-gap'), endsWith('n° 1/X, n° 2/X'));
      await gaps.mark('1', _noon);
      await tester.pumpAndSettle();
      expect(alert(tester, 'alert-rate-gap'), endsWith('n° 1/X, n° 2/X'));
      await gaps.mark('2', _noon);
      await tester.pumpAndSettle();
      expect(
        alert(tester, 'alert-rate-gap'),
        '1 facture avec un paiement à écart de taux | n° 2/X',
      );
      await gaps.mark('3', _noon);
      await tester.pumpAndSettle();
      expect(key('alert-rate-gap'), findsNothing);
      expect(find.text('Alertes'), findsNothing);
      await gaps.unmark('2');
      await tester.pumpAndSettle();
      expect(alert(tester, 'alert-rate-gap'), endsWith('n° 1/X'));
    });

    testWidgets('plus de cinq factures à écart de taux : les autres comptées', (
      tester,
    ) async {
      await pump(tester);
      await emit(
        tester,
        [for (var i = 1; i <= 7; i++) doc(id: 'd$i', number: '$i/X')],
        paid: [
          for (var i = 1; i <= 7; i++)
            pay(
              id: 'p$i',
              docId: 'd$i',
              currency: Currency.cdf,
              amountCents: 100000,
              creditCents: 5000,
            ),
        ],
      );
      expect(
        alert(tester, 'alert-rate-gap'),
        '7 factures avec un paiement à écart de taux | '
        'n° 1/X, n° 2/X, n° 3/X, n° 4/X, n° 5/X et 2 autres',
      );
    });

    testWidgets('payée dans une autre devise : à examiner, jamais en retard', (
      tester,
    ) async {
      await pump(tester);
      final mismatch = pay(
        id: '1',
        docId: 'a',
        amountCents: 12000,
        creditCurrency: Currency.cdf,
      );
      await emit(
        tester,
        [doc(id: 'a', dateMs: old)],
        paid: [mismatch],
      );
      expect(key('alert-overdue'), findsNothing);
      expect(
        alert(tester, 'alert-overpaid'),
        '1 facture à examiner : paiement imputé dans une autre devise que la '
        'facture',
      );
      await tap(tester, 'alert-overpaid');
      expect(actions, ['facture a']);
      await emit(
        tester,
        [doc(id: 'a', dateMs: old), doc(id: 'b')],
        paid: [
          mismatch,
          pay(id: '2', docId: 'b', amountCents: 12000),
        ],
      );
      expect(
        alert(tester, 'alert-overpaid'),
        '2 factures à examiner : payées en trop, ou paiement imputé dans une '
        'autre devise que la facture',
      );
    });

    testWidgets(
      'en retard : nombre et somme par devise, vers « À encaisser »',
      (tester) async {
        await pump(tester, me: _cai);
        await emit(
          tester,
          [
            doc(id: 'a', dateMs: old),
            doc(id: 'b', dateMs: old, lines: [line(100, 20000)]),
            doc(id: 'c'),
            doc(id: 'x', dateMs: old, status: DocStatus.cancelled),
          ],
          paid: [pay(docId: 'a', amountCents: 6000)],
        );
        expect(
          alert(tester, 'alert-overdue'),
          '2 factures en retard : 240,00 \$',
        );
        await tap(tester, 'alert-overdue');
        expect(actions, ['encaisser']);
        await emit(tester, [
          doc(id: 'a', dateMs: old),
          doc(id: 'f', dateMs: old, currency: Currency.cdf),
        ]);
        expect(
          alert(tester, 'alert-overdue'),
          '2 factures en retard : 100,00 \$ et 100 FC',
        );
      },
    );

    testWidgets('paiements non confirmés : pas de retard annoncé', (
      tester,
    ) async {
      await pump(tester);
      await emit(tester, [doc(id: 'a', dateMs: old)], paid: null);
      expect(key('alert-overdue'), findsNothing);
      await emit(tester, [doc(id: 'a', dateMs: old)], paidFromCache: true);
      expect(key('alert-overdue'), findsNothing);
    });

    testWidgets('en retard, 150 documents lus : « Au moins »', (tester) async {
      await pump(tester, me: _cai);
      await emit(tester, [
        doc(id: 'a', dateMs: old),
        for (var i = 0; i < 149; i++) doc(id: 'p$i', type: DocType.proforma),
      ]);
      expect(
        alert(tester, 'alert-overdue'),
        'Au moins 1 facture en retard : 100,00 \$',
      );
      expect(key('overdue-unknown'), findsNothing);
    });

    testWidgets(
      'en retard, un groupe de paiements non confirmé : « Au moins », '
      'et les factures en doute sont comptées',
      (tester) async {
        await pump(tester, me: _cai);
        payments.byGroup = true;
        docs.ctrl.add(
          Loaded([
            for (var i = 0; i < 30; i++) doc(id: 'n$i'),
            doc(id: 'x', dateMs: old),
            doc(id: 'y', dateMs: old),
          ]),
        );
        await tester.pump();
        payments.ctrls[0].add(const Loaded([], fromCache: true));
        payments.ctrls[1].add(const Loaded([]));
        await tester.pumpAndSettle();
        expect(
          alert(tester, 'alert-overdue'),
          'Au moins 2 factures en retard : 200,00 \$',
        );
        expect(key('overdue-unknown'), findsNothing);

        docs.ctrl.add(
          Loaded([
            for (var i = 0; i < 30; i++)
              doc(id: 'n$i', dateMs: i < 3 ? old : null),
            doc(id: 'x', dateMs: old),
            doc(id: 'y', dateMs: old),
          ]),
        );
        await tester.pumpAndSettle();
        expect(
          alert(tester, 'alert-overdue'),
          startsWith('Au moins 2 factures'),
        );
        expect(
          tester.widget<Text>(inKey('overdue-unknown')).data,
          "3 factures à l'échéance passée, aux paiements non confirmés : elles "
          'sont peut-être en retard.',
        );
      },
    );

    testWidgets(
      '« peut-être en retard » attend la première réponse, ou l\'échec, '
      'de chaque groupe',
      (tester) async {
        await pump(tester, me: _cai);
        payments.byGroup = true;
        docs.ctrl.add(
          Loaded([for (var i = 0; i < 31; i++) doc(id: 'n$i', dateMs: old)]),
        );
        await tester.pumpAndSettle();
        expect(key('overdue-unknown'), findsNothing);
        payments.ctrls[0].add(const Loaded([], fromCache: true));
        await tester.pumpAndSettle();
        expect(key('overdue-unknown'), findsNothing);
        payments.ctrls[1].addError(StateError('refusé'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(inKey('overdue-unknown')).data,
          startsWith('31 factures'),
        );
      },
    );

    testWidgets('tous les paiements non confirmés : pas de retard annoncé, mais '
        'le doute est dit', (tester) async {
      await pump(tester, me: _cai);
      final list = [
        doc(id: 'a', dateMs: old),
        doc(id: 'm', dateMs: old),
        doc(id: 'b'),
        doc(id: 'x', dateMs: old, status: DocStatus.cancelled),
      ];
      await emit(
        tester,
        list,
        paid: [pay(docId: 'm', creditCurrency: Currency.cdf)],
        paidFromCache: true,
      );
      expect(key('alert-overdue'), findsNothing);
      expect(
        tester.widget<Text>(inKey('overdue-unknown')).data,
        "1 facture à l'échéance passée, aux paiements non confirmés : elle est "
        'peut-être en retard.',
      );
      await pump(tester, me: _ended);
      expect(key('overdue-unknown'), findsNothing);
    });

    testWidgets('Caissier : les factures à vérifier comptées en entier sont '
        'dites', (tester) async {
      await pump(tester, me: _cai);
      Payment wrong(String id) => pay(
        id: 'p$id',
        docId: id,
        amountCents: 10000,
        creditCurrency: Currency.cdf,
      );
      final list = [doc(id: 'a'), doc(id: 'b'), doc(id: 'c')];
      await emit(tester, list, paid: [wrong('a')]);
      expect(figure(tester, 'dash-tocollect-USD'), '300,00 \$');
      expect(key('alert-overpaid'), findsNothing);
      expect(
        find.text(
          '1 facture à vérifier est comptée pour tout son reste : un paiement '
          "n'y est pas imputé.",
        ),
        findsOneWidget,
      );
      await emit(tester, list, paid: [wrong('a'), wrong('b')]);
      expect(
        find.text(
          '2 factures à vérifier sont comptées pour tout leur reste : un '
          "paiement n'y est pas imputé.",
        ),
        findsOneWidget,
      );
      // Soldée par ailleurs, ou annulée : elle n'est dans aucun total.
      await emit(
        tester,
        [doc(id: 'a'), doc(id: 'b', status: DocStatus.cancelled)],
        paid: [
          wrong('a'),
          wrong('b'),
          pay(id: 'z', docId: 'a', amountCents: 10000),
        ],
      );
      expect(find.textContaining('à vérifier'), findsNothing);
    });

    testWidgets('facture annulée avec un paiement : ouvre la facture', (
      tester,
    ) async {
      await pump(tester);
      await emit(
        tester,
        [
          doc(id: 'a', number: '9/X', status: DocStatus.cancelled),
          doc(id: 'b', status: DocStatus.cancelled),
        ],
        paid: [
          pay(id: '1', docId: 'a', amountCents: 90000),
          pay(id: '2', docId: 'b', cancelled: true),
        ],
      );
      expect(find.text('Facture annulée avec un paiement'), findsOneWidget);
      expect(alert(tester, 'alert-cancelled-paid'), contains('9/X'));
      expect(key('alert-overpaid'), findsNothing);
      await tap(tester, 'alert-cancelled-paid');
      expect(actions, ['facture a']);
    });

    testWidgets('devis expirés : les envoyés seulement', (tester) async {
      await pump(tester);
      Document quote(String id, DocStatus s, int until) =>
          doc(id: id, type: DocType.quote, status: s, validUntilMs: until);
      await emit(tester, [
        quote('a', DocStatus.sent, day(2026, 12, 21)),
        quote('b', DocStatus.accepted, day(2026, 12, 21)),
        quote('c', DocStatus.sent, day(2026, 12, 22)),
      ], paid: null);
      expect(alert(tester, 'alert-expired-quotes'), '1 devis expiré');
      await tap(tester, 'alert-expired-quotes');
      expect(actions, ['documents']);
    });

    testWidgets('clôtures à valider, par livre ouvert ; archivé exclu', (
      tester,
    ) async {
      await putBook('b1', 'Studio');
      await putBook('b2', 'Vieux', archived: true);
      await putClosure('b1', 'c1');
      await putClosure('b2', 'c2');
      await pump(tester);
      expect(closures.asked, ['b1']);
      expect(
        alert(tester, 'alert-closures'),
        '1 clôture à valider dans « Studio »',
      );
      await tap(tester, 'alert-closures');
      expect(actions, ['livre b1']);
      await db.doc('workspaces/$_ws/books/b1/closures/c1').update({
        'status': 'validated',
      });
      await tester.pumpAndSettle();
      expect(key('alert-closures'), findsNothing);
    });

    testWidgets('livre archivé pendant l\'affichage : l\'alerte part', (
      tester,
    ) async {
      await putBook('b1', 'Studio');
      await putClosure('b1', 'c1');
      await pump(tester);
      expect(key('alert-closures'), findsOneWidget);
      await db.doc('workspaces/$_ws/books/b1').update({'archived': true});
      await tester.pumpAndSettle();
      expect(key('alert-closures'), findsNothing);
    });

    testWidgets('Chargé : ses livres, sans ce qu\'il a soumis lui-même', (
      tester,
    ) async {
      await putBook('b1', 'Studio');
      await putBook('b2', 'Réserve');
      await putClosure('b1', 'c1', by: 'fin');
      await putClosure('b2', 'c2');
      await pump(tester, me: _fin);
      expect(closures.asked, ['b1']);
      expect(key('alert-closures'), findsNothing);
      await putClosure('b1', 'c3');
      await tester.pumpAndSettle();
      expect(alert(tester, 'alert-closures'), startsWith('1 clôture'));
    });

    testWidgets('sorti de l\'écran puis revenu : rien n\'est relu', (
      tester,
    ) async {
      await putBook('b1', 'Studio');
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: Scaffold(
            body: ListView(
              children: [panel(_dir), const SizedBox(height: 5000)],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(find.byType(DashboardPanel), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, 3000));
      await tester.pumpAndSettle();
      expect(find.byType(DashboardPanel), findsOneWidget);
      expect(closures.asked, ['b1']);
    });

    testWidgets('clôtures illisibles : dit, pas tu', (tester) async {
      await putBook('b1', 'Studio');
      closures.answer = Stream.error(StateError('refusé'));
      await pump(tester);
      expect(key('closures-unavailable'), findsOneWidget);
    });
  });

  group('droits', () {
    final all = [
      doc(id: 'a', dateMs: old),
      doc(id: 'b'),
      doc(id: 'x', status: DocStatus.cancelled),
    ];
    final paid = [
      pay(id: '1', docId: 'b', amountCents: 12000),
      pay(id: '2', docId: 'x'),
      pay(
        id: '3',
        docId: 'a',
        currency: Currency.cdf,
        amountCents: 100000,
        creditCents: 5000,
      ),
    ];

    for (final (label, me) in [('Directeur', _dir), ('Chargé', _fin)]) {
      testWidgets('$label : trop payées et retards', (tester) async {
        await pump(tester, me: me);
        await emit(tester, all, paid: paid);
        expect(key('alert-overpaid'), findsOneWidget);
        expect(key('alert-rate-gap'), findsOneWidget);
        expect(key('alert-overdue'), findsOneWidget);
        expect(key('alert-cancelled-paid'), findsOneWidget);
      });
    }

    testWidgets('Caissier : retards, ni trop payées, ni annulations, ni '
        'requête de livre ou de clôture', (tester) async {
      await putBook('b1', 'Studio');
      await putClosure('b1', 'c1');
      await pump(tester, me: _cai, unseen: 3, unavailable: true);
      await emit(tester, all, paid: paid);
      expect(key('dash-tocollect-USD'), findsOneWidget);
      expect(key('alert-overdue'), findsOneWidget);
      expect(key('alert-overpaid'), findsNothing);
      expect(key('alert-rate-gap'), findsNothing);
      expect(key('alert-cancelled-payments'), findsNothing);
      expect(key('alert-cancelled-unavailable'), findsNothing);
      expect(key('alert-closures'), findsNothing);
      expect(books.watches, 0);
      expect(closures.asked, isEmpty);
    });

    testWidgets('intérimaire hors période : chiffres visibles, pas de '
        'retard à encaisser', (tester) async {
      await pump(tester, me: _ended);
      await emit(tester, all, paid: paid);
      expect(key('dash-tocollect-USD'), findsOneWidget);
      expect(key('alert-overdue'), findsNothing);
      expect(key('alert-overpaid'), findsNothing);
      expect(key('alert-rate-gap'), findsNothing);
    });

    testWidgets('rôle retiré : les clôtures ne sont plus suivies', (
      tester,
    ) async {
      await putBook('b1', 'Studio');
      await putClosure('b1', 'c1');
      await pump(tester, me: _fin);
      expect(key('alert-closures'), findsOneWidget);
      await pump(tester, me: _m('fin', Role.caissier));
      expect(key('alert-closures'), findsNothing);
      expect(books.watches, 1);
    });
  });

  testWidgets('400 px, texte à 160 % : les boutons tiennent', (tester) async {
    await pump(tester, scale: 1.6);
    await emit(tester, [doc(id: 'a')]);
    for (final k in ['open-receivables', 'open-cancelled-payments']) {
      final size = tester.getSize(key(k));
      expect(size.height, greaterThanOrEqualTo(48), reason: k);
      expect(size.width, lessThanOrEqualTo(400), reason: k);
    }
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 1000.0]) {
    testWidgets('texte à 200 %, $width px : aucun débordement', (tester) async {
      await putBook('b1', 'Caisse principale de la radio de Kindu');
      await putClosure('b1', 'c1');
      await pump(tester, unseen: 12, size: Size(width, 6000), scale: 2);
      await emit(
        tester,
        [
          doc(id: 'a', dateMs: old, lines: [line(100, 99999999999)]),
          doc(id: 'f', dateMs: old, currency: Currency.cdf),
          doc(
            id: 'x',
            number: '145/DR-RTCMALI-KINDU-MANIEMA/2026',
            status: DocStatus.cancelled,
          ),
          doc(id: 'b'),
        ],
        paid: [
          pay(id: '1', docId: 'x'),
          pay(id: '2', docId: 'b', amountCents: 99999999),
        ],
      );
      expect(key('alert-overpaid'), findsOneWidget);
      expect(tester.takeException(), isNull);
      for (final t in ['alert-overpaid', 'open-receivables']) {
        expect(tester.getSize(key(t)).height, greaterThanOrEqualTo(48));
      }
    });
  }
}
