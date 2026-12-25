import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/invoices_source.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/seen_rate_gaps.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/invoice_review_tile.dart';
import 'package:livre_de_caisse/ui/invoices_to_review_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/flaky_prefs.dart';

final _noon = DateTime(2026, 12, 22, 12);

Member _m(Role role) => Member(
  uid: 'u',
  displayName: 'Nom',
  email: 'u@radio.cd',
  role: role,
  bookIds: const ['b1'],
);

class _Docs implements DocumentRepository {
  final ctrl = StreamController<Loaded<List<Document>>>.broadcast();
  final limits = <int>[];

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) {
    limits.add(limit);
    return ctrl.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Payments implements PaymentRepository {
  final ctrl = StreamController<Loaded<List<Payment>>>.broadcast();
  int asked = 0;

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    asked++;
    return ctrl.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Docs docs;
  late _Payments payments;
  late InvoicesSource source;
  late SeenRateGaps gaps;
  late ValueNotifier<Member> member;
  late List<String> opened;

  setUp(() {
    docs = _Docs();
    payments = _Payments();
    source = InvoicesSource(
      documents: docs,
      payments: payments,
      workspaceId: 'w1',
    )..start();
    final prefs = FlakyPrefs();
    gaps = SeenRateGaps(uid: 'u', workspaceId: 'w1', prefs: () async => prefs);
    member = ValueNotifier(_m(Role.directeur));
    opened = [];
  });

  tearDown(() {
    source.dispose();
    member.dispose();
  });

  Future<void> pump(
    WidgetTester tester, {
    bool showSeen = false,
    bool loadGaps = true,
    Size size = const Size(400, 2400),
    double scale = 1,
    void Function(BuildContext, Document)? onOpen,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    if (loadGaps) await gaps.load();
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Builder(
          builder: (context) => InvoicesToReviewPage(
            invoices: source,
            member: member,
            seenRateGaps: gaps,
            onOpen: (d) {
              opened.add(d.id);
              onOpen?.call(context, d);
            },
            now: () => _noon,
            showSeen: showSeen,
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

  Finder key(String k) => find.byKey(Key(k));
  Finder row(String id) => key('review-$id');

  Payment odd(String id, String docId) => pay(
    id: id,
    docId: docId,
    currency: Currency.cdf,
    amountCents: 100000,
    creditCents: 5000,
  );
  Payment tooMuch(String docId) =>
      pay(id: 'p-$docId', docId: docId, amountCents: 12000);

  const none = 'Aucune facture à examiner.';
  const noneLoaded = 'Aucune facture à examiner parmi celles chargées.';
  const notLoaded = 'Factures non chargées.';

  testWidgets('quarante factures : toutes accessibles en défilant, chacune '
      'ouvre la sienne, sans rien relire', (tester) async {
    await pump(tester, size: const Size(400, 800));
    expect(find.text('Factures à examiner'), findsOneWidget);
    await emit(
      tester,
      [for (var i = 1; i <= 40; i++) doc(id: 'd$i')],
      paid: [for (var i = 1; i <= 40; i++) tooMuch('d$i')],
    );
    for (var i = 1; i <= 40; i++) {
      await tester.scrollUntilVisible(row('d$i'), 100);
    }
    await tester.pumpAndSettle();
    await tester.tap(row('d40'));
    expect(opened, ['d40']);
    expect((docs.limits.length, payments.asked), (1, 2));
  });

  testWidgets('un double appui n\'ouvre qu\'une fois', (tester) async {
    await pump(
      tester,
      onOpen: (context, _) => unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Fiche')),
          ),
        ),
      ),
    );
    await emit(tester, [doc(id: 'a')], paid: [tooMuch('a')]);
    await tester.tap(row('a'));
    await tester.tap(row('a'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(opened, ['a']);
  });

  testWidgets('écarts vus : cachés, puis montrés par le filtre ; marqué '
      'pendant l\'affichage, la ligne part', (tester) async {
    await pump(tester);
    await gaps.mark('1', _noon);
    await emit(
      tester,
      [doc(id: 'a'), doc(id: 'b')],
      paid: [odd('1', 'a'), odd('2', 'b')],
    );
    final filter = key('review-show-seen');
    expect(find.text('Afficher les écarts déjà vus'), findsOneWidget);
    expect(tester.getSize(filter).height, greaterThanOrEqualTo(48));
    expect(row('a'), findsNothing);
    expect(row('b'), findsOneWidget);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(row('a'), findsOneWidget);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await gaps.mark('2', _noon);
    await tester.pumpAndSettle();
    expect(find.byType(InvoiceReviewTile), findsNothing);
    expect(find.text(none), findsOneWidget);
  });

  testWidgets('ouverte sur les écarts vus : filtre coché', (tester) async {
    await pump(tester, showSeen: true);
    await gaps.mark('1', _noon);
    await emit(tester, [doc(id: 'a')], paid: [odd('1', 'a')]);
    expect(tester.widget<FilterChip>(key('review-show-seen')).selected, isTrue);
    expect(row('a'), findsOneWidget);
  });

  testWidgets('filtre coché : « déjà vu » seulement si tous les écarts de la '
      'facture le sont', (tester) async {
    const seen = 'Paiement à écart de taux — déjà vu';
    const unseen = 'Paiement à écart de taux — à examiner';
    Finder inRow(String id, String text) =>
        find.descendant(of: row(id), matching: find.text(text));
    await pump(tester, showSeen: true, scale: 1.6);
    await gaps.mark('1', _noon);
    await gaps.mark('2', _noon);
    await emit(
      tester,
      [doc(id: 'a'), doc(id: 'b')],
      paid: [odd('1', 'a'), odd('2', 'b'), odd('3', 'b')],
    );
    expect(inRow('a', seen), findsOneWidget);
    expect(inRow('a', unseen), findsNothing);
    expect(inRow('b', unseen), findsOneWidget);
    expect(inRow('b', seen), findsNothing);
    await gaps.unmark('1');
    await tester.pumpAndSettle();
    expect(inRow('a', unseen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paiements non confirmés : la ligne dit le règlement ; '
      'confirmés, elle ne le dit plus', (tester) async {
    await pump(tester, scale: 1.6);
    final list = [doc(id: 'a'), doc(id: 'x', status: DocStatus.cancelled)];
    final paid = [tooMuch('a'), pay(docId: 'x', amountCents: 10000)];
    final label = find.text('Payée (non confirmé)');
    await emit(tester, list, paid: paid, paidFromCache: true);
    expect(label, findsOneWidget);
    expect(find.descendant(of: row('a'), matching: label), findsOneWidget);
    expect(tester.takeException(), isNull);
    await emit(tester, list, paid: paid);
    expect(find.byType(InvoiceReviewTile), findsNWidgets(2));
    expect(find.textContaining('non confirmé'), findsNothing);
  });

  testWidgets('mémoire de l\'appareil pas encore lue : ni écart montré, ni '
      '« aucune » certain', (tester) async {
    await pump(tester, loadGaps: false);
    await emit(tester, [doc(id: 'a')], paid: [odd('1', 'a')]);
    expect(row('a'), findsNothing);
    expect(find.text(none), findsNothing);
    await gaps.load();
    await tester.pumpAndSettle();
    expect(row('a'), findsOneWidget);
  });

  testWidgets('Caissier : la seule facture annulée avec un paiement, sans '
      'filtre ; un rôle retiré s\'applique aussitôt', (tester) async {
    await pump(tester, showSeen: true);
    await emit(
      tester,
      [doc(id: 'a'), doc(id: 'g'), doc(id: 'x', status: DocStatus.cancelled)],
      paid: [
        tooMuch('a'),
        odd('1', 'g'),
        pay(docId: 'x'),
      ],
    );
    expect(find.byType(InvoiceReviewTile), findsNWidgets(3));
    member.value = _m(Role.caissier);
    await tester.pumpAndSettle();
    expect(find.byType(InvoiceReviewTile), findsOneWidget);
    expect(row('x'), findsOneWidget);
    expect(key('review-show-seen'), findsNothing);
  });

  testWidgets('vide : « aucune » seulement si tout est confirmé', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text(notLoaded), findsOneWidget);
    await emit(tester, [doc(id: 'a')], paid: null);
    expect(find.text(noneLoaded), findsOneWidget);
    await emit(tester, [doc(id: 'a')], paidFromCache: true);
    expect(find.text(noneLoaded), findsOneWidget);
    expect(find.text('Des paiements récents peuvent manquer.'), findsOneWidget);
    await emit(tester, [doc(id: 'a')]);
    expect(find.text(none), findsOneWidget);
    expect(find.text(noneLoaded), findsNothing);
  });

  testWidgets('lecture impossible : non chargées, « Réessayer » relit', (
    tester,
  ) async {
    await pump(tester);
    docs.ctrl.addError(StateError('refusé'));
    await tester.pumpAndSettle();
    expect(find.text(notLoaded), findsOneWidget);
    await tester.tap(key('invoices-retry'));
    await tester.pumpAndSettle();
    expect(docs.limits, [150, 150]);
    await emit(tester, [doc(id: 'a')], paid: [tooMuch('a')]);
    expect(row('a'), findsOneWidget);
    expect(key('invoices-retry'), findsNothing);
  });

  testWidgets('« Voir plus » : à la limite seulement, montre les anciennes', (
    tester,
  ) async {
    final more = key('review-load-more');
    final recent = [
      for (var i = 0; i < 150; i++) doc(id: 'p$i', type: DocType.proforma),
    ];
    await pump(tester);
    await emit(tester, recent.take(149).toList());
    expect(more, findsNothing);
    await emit(tester, recent);
    expect(find.text(noneLoaded), findsOneWidget);
    expect(
      find.text(
        'Ces chiffres ne portent que sur les 150 documents les plus récents.',
      ),
      findsOneWidget,
    );
    expect(tester.getSize(more).height, greaterThanOrEqualTo(48));
    await tester.tap(more);
    await tester.pump();
    expect(docs.limits, [150, 300]);
    await emit(tester, [...recent, doc(id: 'a')], paid: [tooMuch('a')]);
    expect(row('a'), findsOneWidget);
    expect(more, findsNothing);
  });

  testWidgets('400 px, texte à 160 % : quarante lignes longues sans '
      'débordement', (tester) async {
    const max = 100000000000;
    await pump(tester, size: const Size(400, 800), scale: 1.6);
    await emit(
      tester,
      [
        for (var i = 1; i <= 40; i++)
          doc(
            id: 'd$i',
            number: '${1000 + i}/DR-RTCMALI-KINDU-MANIEMA/2026',
            clientName: 'Une organisation non gouvernementale au nom très long',
            currency: Currency.cdf,
            lines: [line(100, max)],
          ),
        for (var i = 0; i < 110; i++) doc(id: 'p$i', type: DocType.proforma),
      ],
      paid: [
        for (var i = 1; i <= 40; i++) ...[
          for (final n in [1, 2])
            pay(
              id: 'p$i-$n',
              docId: 'd$i',
              amountCents: max,
              currency: Currency.cdf,
              creditCurrency: Currency.cdf,
            ),
          pay(id: 'q$i', docId: 'd$i'),
        ],
      ],
      paidFromCache: true,
    );
    expect(
      tester.getSize(key('review-show-seen')).height,
      greaterThanOrEqualTo(48),
    );
    for (final i in [1, 20, 40]) {
      await tester.scrollUntilVisible(row('d$i'), 300, maxScrolls: 200);
      expect(tester.getSize(row('d$i')).height, greaterThanOrEqualTo(48));
      expect(tester.getRect(row('d$i')).right, lessThanOrEqualTo(400));
    }
    expect(find.text('Payée (non confirmé)'), findsWidgets);
    await tester.scrollUntilVisible(key('review-load-more'), 300);
    expect(tester.takeException(), isNull);
  });
}
