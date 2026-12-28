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
import 'package:livre_de_caisse/ui/invoice_review_tile.dart';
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
      receipts: real.receipts,
      closures: closures,
      debts: real.debts,
      planning: real.planning,
      recurrences: real.recurrences,
      alertSettings: real.alertSettings,
      backups: real.backups,
      rates: real.rates,
      directory: real.directory,
      documents: docs,
      verifications: real.verifications,
      publicProfiles: real.publicProfiles,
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
    onOpenReview: ({showSeen = false}) =>
        actions.add(showSeen ? 'examiner les vus' : 'examiner'),
    onOpenInvoice: (d) => actions.add('facture ${d.id}'),
    onOpenBook: (b) => actions.add('livre ${b.id}'),
    onOpenRecurrences: (b) => actions.add('récurrences ${b.id}'),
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
        'review',
        'overdue',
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

    /// 1 000 FC reçus, 50,00 \$ retirés : loin du taux du jour.
    Payment odd(String id, String docId, {bool cancelled = false}) => pay(
      id: id,
      docId: docId,
      currency: Currency.cdf,
      amountCents: 100000,
      creditCents: 5000,
      cancelled: cancelled,
    );

    testWidgets('trop payées : une ligne chacune, qui ouvre SA facture ; un '
        'excédent accepté se tait', (tester) async {
      await pump(tester);
      final list = [
        doc(id: 'a', number: '1/X/2026', clientName: 'WCS'),
        doc(
          id: 'b',
          number: '2/X/2026',
          clientName: '',
          currency: Currency.cdf,
          lines: [line(100, 500000)],
        ),
        doc(id: 'c'),
      ];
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
          pay(
            id: '2',
            docId: 'b',
            currency: Currency.cdf,
            amountCents: 600000,
            creditCurrency: Currency.cdf,
          ),
          accepted,
        ],
      );
      expect(find.byType(InvoiceReviewTile), findsNWidgets(2));
      expect(
        alert(tester, 'alert-review-a'),
        'n° 1/X/2026 · 100,00 \$ | WCS | '
        'Payée en trop de 20,00 \$ — à examiner',
      );
      expect(
        alert(tester, 'alert-review-b'),
        'n° 2/X/2026 · 5 000 FC | Payée en trop de 1 000 FC — à examiner',
      );
      await tap(tester, 'alert-review-b');
      await tap(tester, 'alert-review-a');
      expect(actions, ['facture b', 'facture a']);
      await emit(tester, list, paid: [accepted]);
      expect(key('alert-review'), findsNothing);
      expect(find.text('Alertes'), findsNothing);
    });

    testWidgets('paiements à écart de taux : une seule ligne par facture, '
        'annulés exclus', (tester) async {
      await pump(tester);
      final list = [
        doc(id: 'a', number: '1/X'),
        doc(id: 'b', number: '2/X'),
        doc(id: 'c', number: '3/X'),
      ];
      final quiet = [
        odd('3', 'c', cancelled: true),
        // Au taux du jour.
        pay(id: '5', docId: 'c', currency: Currency.cdf, amountCents: 28455000),
      ];
      await emit(tester, list, paid: quiet);
      expect(key('alert-review'), findsNothing);
      await emit(tester, list, paid: [...quiet, odd('1', 'a'), odd('2', 'a')]);
      // Soldée : ni trop payée, ni en retard, et pourtant à examiner.
      expect(find.byType(InvoiceReviewTile), findsOneWidget);
      expect(
        alert(tester, 'alert-review-a'),
        'n° 1/X · 100,00 \$ | Client | Paiement à écart de taux — à examiner',
      );
      await tap(tester, 'alert-review-a');
      expect(actions, ['facture a']);
    });

    testWidgets('paiements non confirmés : chaque ligne le dit, par le '
        'règlement ou par le motif ; confirmés, rien de plus', (tester) async {
      await pump(tester, scale: 1.6);
      final list = [
        doc(id: 'a'),
        doc(id: 'b'),
        doc(id: 'm'),
        doc(id: 'x', status: DocStatus.cancelled),
      ];
      final other = pay(id: '3', docId: 'b', creditCurrency: Currency.cdf);
      final paid = [
        pay(id: '1', docId: 'a', amountCents: 12000),
        pay(id: '2', docId: 'b'),
        other,
        pay(id: '4', docId: 'm', creditCurrency: Currency.cdf),
        pay(id: '5', docId: 'x', amountCents: 10000),
      ];
      const full = '| Payée (non confirmé) |';
      const part = '| Partiellement payée (non confirmé) |';
      const unsure = ' (non confirmé)';
      await emit(tester, list, paid: paid, paidFromCache: true);
      expect(alert(tester, 'alert-review-a'), contains(full));
      expect(alert(tester, 'alert-review-b'), contains(part));
      const mismatch =
          '| À vérifier : paiement imputé dans une autre devise que la facture';
      const cancelled = '| Facture annulée avec un paiement';
      expect(alert(tester, 'alert-review-b'), endsWith('$mismatch$unsure'));
      expect(alert(tester, 'alert-review-m'), endsWith('$mismatch$unsure'));
      expect(alert(tester, 'alert-review-x'), endsWith('$cancelled$unsure'));
      double top(String id) => tester.getTopLeft(key('alert-review-$id')).dy;
      for (final id in ['a', 'b', 'm']) {
        expect(top('x'), lessThan(top(id)), reason: id);
      }
      expect(tester.view.physicalSize.width, 400);
      expect(tester.takeException(), isNull);
      await emit(tester, list, paid: paid);
      expect(find.byType(InvoiceReviewTile), findsNWidgets(4));
      expect(find.textContaining('non confirmé'), findsNothing);
      expect(find.textContaining('Partiellement'), findsNothing);
      expect(alert(tester, 'alert-review-m'), endsWith(mismatch));
      expect(alert(tester, 'alert-review-x'), endsWith(cancelled));
    });

    testWidgets('écarts de taux vus : la ligne part quand tous le sont, un '
        'lien les rouvre, et elle revient', (tester) async {
      final prefs = FlakyPrefs();
      final gaps = SeenRateGaps(
        uid: 'dir',
        workspaceId: _ws,
        prefs: () async => prefs,
      );
      final a = key('alert-review-a'), b = key('alert-review-b');
      final link = key('rate-gap-seen');
      await pump(tester, gaps: gaps, scale: 1.6);
      await emit(
        tester,
        [doc(id: 'a', number: '1/X'), doc(id: 'b', number: '2/X')],
        paid: [odd('1', 'a'), odd('2', 'a'), odd('3', 'b')],
      );
      expect(a, findsNothing, reason: 'mémoire pas encore lue');
      expect(link, findsNothing, reason: 'mémoire pas encore lue');
      await gaps.load();
      await tester.pumpAndSettle();
      expect(a, findsOneWidget);
      await gaps.mark('1', _noon);
      await tester.pumpAndSettle();
      expect(a, findsOneWidget, reason: 'un autre écart reste à voir');
      expect(link, findsNothing);
      await gaps.mark('2', _noon);
      await tester.pumpAndSettle();
      expect(a, findsNothing);
      expect(b, findsOneWidget);
      expect(
        alert(tester, 'rate-gap-seen'),
        '1 facture à écart de taux déjà vu',
      );
      await gaps.mark('3', _noon);
      await tester.pumpAndSettle();
      expect(key('alert-review'), findsNothing);
      expect(find.text('Alertes'), findsNothing);
      expect(
        alert(tester, 'rate-gap-seen'),
        '2 factures à écart de taux déjà vus',
      );
      expect(tester.getSize(link).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      await tap(tester, 'rate-gap-seen');
      expect(actions, ['examiner les vus']);
      await gaps.unmark('2');
      await tester.pumpAndSettle();
      expect(a, findsOneWidget);
    });

    testWidgets('écart vu sur une facture trop payée : la ligne reste, sans ce '
        'motif', (tester) async {
      final prefs = FlakyPrefs();
      final gaps = SeenRateGaps(
        uid: 'dir',
        workspaceId: _ws,
        prefs: () async => prefs,
      );
      await gaps.load();
      await pump(tester, gaps: gaps);
      await emit(
        tester,
        [doc(id: 'a')],
        paid: [
          odd('1', 'a'),
          pay(id: '2', docId: 'a', amountCents: 9000),
        ],
      );
      expect(
        alert(tester, 'alert-review-a'),
        endsWith(
          'Payée en trop de 40,00 \$ — à examiner | '
          'Paiement à écart de taux — à examiner',
        ),
      );
      await gaps.mark('1', _noon);
      await tester.pumpAndSettle();
      expect(
        alert(tester, 'alert-review-a'),
        endsWith('Payée en trop de 40,00 \$ — à examiner'),
      );
      expect(key('rate-gap-seen'), findsOneWidget);
    });

    List<Document> many(int n) => [for (var i = 1; i <= n; i++) doc(id: 'd$i')];
    List<Payment> tooMuch(int n) => [
      for (var i = 1; i <= n; i++)
        pay(id: 'p$i', docId: 'd$i', amountCents: 12000),
    ];

    testWidgets('cinq factures à examiner : cinq lignes ; à la sixième, « Voir '
        'tout »', (tester) async {
      await pump(tester);
      await emit(tester, many(5), paid: tooMuch(5));
      expect(find.byType(InvoiceReviewTile), findsNWidgets(5));
      expect(key('review-see-all'), findsNothing);
      await emit(tester, many(6), paid: tooMuch(6));
      expect(find.byType(InvoiceReviewTile), findsNWidgets(maxReviewRows));
      expect(find.text('Voir tout (6)'), findsOneWidget);
    });

    testWidgets('facture annulée avec un paiement, reçue après six trop '
        'payées : la première des cinq lignes', (tester) async {
      await pump(tester);
      await emit(
        tester,
        [...many(6), doc(id: 'x', status: DocStatus.cancelled)],
        paid: [
          ...tooMuch(6),
          pay(id: 'px', docId: 'x'),
        ],
      );
      expect(find.byType(InvoiceReviewTile), findsNWidgets(5));
      expect(
        tester
            .widget<InvoiceReviewTile>(find.byType(InvoiceReviewTile).first)
            .review
            .invoice
            .id,
        'x',
      );
      expect(find.text('Voir tout (7)'), findsOneWidget);
    });

    testWidgets('écarts déjà vus, liste partielle : « Au moins »', (
      tester,
    ) async {
      final prefs = FlakyPrefs();
      final gaps = SeenRateGaps(
        uid: 'dir',
        workspaceId: _ws,
        prefs: () async => prefs,
      );
      await gaps.mark('1', _noon);
      await gaps.mark('2', _noon);
      await pump(tester, gaps: gaps, scale: 1.6);
      final one = [
        doc(id: 'a'),
        for (var i = 0; i < 149; i++) doc(id: 'p$i', type: DocType.proforma),
      ];
      await emit(tester, one, paid: [odd('1', 'a')]);
      expect(
        alert(tester, 'rate-gap-seen'),
        'Au moins 1 facture à écart de taux déjà vu',
      );
      final two = [doc(id: 'a'), doc(id: 'b')];
      final both = [odd('1', 'a'), odd('2', 'b')];
      await emit(tester, two, paid: both, paidFromCache: true);
      expect(
        alert(tester, 'rate-gap-seen'),
        'Au moins 2 factures à écart de taux déjà vus',
      );
      expect(tester.takeException(), isNull);
      await emit(tester, two, paid: both);
      expect(
        alert(tester, 'rate-gap-seen'),
        '2 factures à écart de taux déjà vus',
      );
    });

    testWidgets('quarante factures : cinq lignes et un seul « Voir tout »', (
      tester,
    ) async {
      await pump(tester);
      await emit(tester, many(40), paid: tooMuch(40));
      expect(find.byType(InvoiceReviewTile), findsNWidgets(5));
      expect(find.text('Voir tout (40)'), findsOneWidget);
      await tap(tester, 'review-see-all');
      expect(actions, ['examiner']);
      await tap(tester, 'alert-review-d3');
      expect(actions, ['examiner', 'facture d3']);
      await emit(tester, many(40), paid: tooMuch(40), paidFromCache: true);
      expect(find.text('Voir tout (au moins 40)'), findsOneWidget);
    });

    testWidgets('quarante factures, 400 px, texte à 160 % : lisible, sans '
        'débordement', (tester) async {
      await pump(tester, scale: 1.6, size: const Size(400, 6000));
      const max = 100000000000;
      for (final c in Currency.values) {
        await emit(
          tester,
          [
            for (var i = 1; i <= 40; i++)
              doc(
                id: 'd$i',
                number: '${1000 + i}/DR-RTCMALI-KINDU-MANIEMA/2026',
                clientName:
                    'Une organisation non gouvernementale au nom très long',
                currency: c,
                lines: [line(100, max)],
              ),
          ],
          paid: [
            for (var i = 1; i <= 40; i++) ...[
              for (final n in [1, 2])
                pay(
                  id: 'p$i-$n',
                  docId: 'd$i',
                  amountCents: max,
                  currency: c,
                  creditCurrency: c,
                ),
              pay(
                id: 'q$i',
                docId: 'd$i',
                currency: c,
                creditCurrency: Currency.values.firstWhere((o) => o != c),
                amountCents: 100000,
                creditCents: 5000,
              ),
            ],
          ],
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(InvoiceReviewTile), findsNWidgets(5));
        for (final k in [
          for (var i = 1; i <= 5; i++) 'alert-review-d$i',
          'review-see-all',
        ]) {
          final box = tester.getRect(key(k));
          expect(box.height, greaterThanOrEqualTo(48), reason: k);
          expect(box.right, lessThanOrEqualTo(400), reason: k);
        }
      }
    });

    testWidgets('payée dans une autre devise : à vérifier, jamais en retard ; '
        'excédent et autre devise : une ligne, deux motifs', (tester) async {
      const text =
          'À vérifier : paiement imputé dans une autre devise que la facture';
      await pump(tester);
      final mismatch = pay(
        id: '1',
        docId: 'a',
        amountCents: 12000,
        creditCurrency: Currency.cdf,
      );
      final list = [doc(id: 'a', dateMs: old)];
      await emit(tester, list, paid: [mismatch]);
      expect(key('alert-overdue'), findsNothing);
      expect(alert(tester, 'alert-review-a'), endsWith('| $text'));
      await tap(tester, 'alert-review-a');
      expect(actions, ['facture a']);
      await emit(
        tester,
        list,
        paid: [
          mismatch,
          pay(id: '2', docId: 'a', amountCents: 12000),
        ],
      );
      expect(find.byType(InvoiceReviewTile), findsOneWidget);
      expect(
        alert(tester, 'alert-review-a'),
        endsWith('| Payée en trop de 20,00 \$ — à examiner | $text'),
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
      expect(key('alert-review'), findsNothing);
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
      expect(find.byType(InvoiceReviewTile), findsOneWidget);
      expect(
        alert(tester, 'alert-review-a'),
        'n° 9/X · 100,00 \$ | Client | Facture annulée avec un paiement',
      );
      await tap(tester, 'alert-review-a');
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
      testWidgets('$label : tout à examiner, et les retards', (tester) async {
        await pump(tester, me: me);
        await emit(tester, all, paid: paid);
        for (final id in ['a', 'b', 'x']) {
          expect(key('alert-review-$id'), findsOneWidget, reason: id);
        }
        expect(key('alert-overdue'), findsOneWidget);
      });
    }

    testWidgets('Caissier : retards et facture annulée payée, ni le reste à '
        'examiner, ni écarts vus, ni annulations, ni '
        'requête de clôture', (tester) async {
      await putBook('b1', 'Studio');
      await putClosure('b1', 'c1');
      final prefs = FlakyPrefs();
      final gaps = SeenRateGaps(
        uid: 'cai',
        workspaceId: _ws,
        prefs: () async => prefs,
      );
      await gaps.mark('3', _noon);
      await pump(tester, me: _cai, unseen: 3, unavailable: true, gaps: gaps);
      await emit(tester, all, paid: paid);
      expect(key('dash-tocollect-USD'), findsOneWidget);
      expect(key('alert-overdue'), findsOneWidget);
      expect(find.byType(InvoiceReviewTile), findsOneWidget);
      expect(key('alert-review-x'), findsOneWidget);
      expect(key('rate-gap-seen'), findsNothing);
      expect(key('alert-cancelled-payments'), findsNothing);
      expect(key('alert-cancelled-unavailable'), findsNothing);
      expect(key('alert-closures'), findsNothing);
      expect(books.watches, 1);
      expect(closures.asked, isEmpty);
    });

    testWidgets('intérimaire hors période : chiffres visibles, pas de '
        'retard à encaisser', (tester) async {
      await pump(tester, me: _ended);
      await emit(tester, all, paid: paid);
      expect(key('dash-tocollect-USD'), findsOneWidget);
      expect(key('alert-overdue'), findsNothing);
      expect(find.byType(InvoiceReviewTile), findsOneWidget);
      expect(key('alert-review-x'), findsOneWidget);
      expect(key('rate-gap-seen'), findsNothing);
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
      expect(closures.asked, ['b1']);
    });
  });

  group('solde bas', () {
    Future<void> low(String id, String name) async {
      await putBook(id, name);
      await db.doc('workspaces/$_ws/alertSettings/$id').set({
        'lowUsdCents': 5000,
        'updatedByUid': 'dir',
        'updatedByName': 'Nom',
        'updatedAt': 1,
      });
    }

    for (final (label, me) in [
      ('Directeur', _dir),
      ('Caissier', _cai),
      ('intérimaire hors période', _ended),
    ]) {
      testWidgets('$label : dit, et ouvre le livre', (tester) async {
        await low('b1', 'Studio');
        await pump(tester, me: me);
        expect(find.text('Alertes'), findsOneWidget);
        expect(
          alert(tester, 'alert-low-b1-USD'),
          'Solde bas : Studio, 0,00 \$ (seuil 50,00 \$)',
        );
        await tap(tester, 'alert-low-b1-USD');
        expect(actions, ['livre b1']);
      });
    }

    testWidgets('après les autres alertes, sous le même titre', (tester) async {
      await low('b1', 'Studio');
      await putClosure('b1', 'c1');
      await pump(tester, unseen: 1);
      await emit(tester, [doc(id: 'a', dateMs: old)]);
      expect(find.text('Alertes'), findsOneWidget);
      final tops = [
        for (final k in [
          'alert-cancelled-payments',
          'alert-overdue',
          'alert-closures',
          'alert-low-b1-USD',
        ])
          tester.getTopLeft(key(k)).dy,
      ];
      expect(tops, [...tops]..sort());
    });

    testWidgets('livre retiré du membre : l\'alerte part, les autres ne sont '
        'pas perdues', (tester) async {
      await low('b1', 'Studio');
      await low('b2', 'Réserve');
      await pump(
        tester,
        me: _m('fin', Role.chargeFinances, books: ['b1', 'b2']),
      );
      expect(key('alert-low-b1-USD'), findsOneWidget);
      await pump(tester, me: _m('fin', Role.chargeFinances, books: ['b2']));
      expect(key('alert-low-b1-USD'), findsNothing);
      expect(key('alert-low-b2-USD'), findsOneWidget);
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
      expect(tester.takeException(), isNull);
      for (final t in [
        'alert-review-b',
        'alert-review-x',
        'open-receivables',
      ]) {
        expect(tester.getSize(key(t)).height, greaterThanOrEqualTo(48));
      }
    });
  }
}
