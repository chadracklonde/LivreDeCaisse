import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/invoices_source.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/ui/receivables_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';

/// Midi, heure de l'appareil : le jour est le même dans tous les fuseaux.
final _noon = DateTime(2026, 12, 22, 12);

class _Docs implements DocumentRepository {
  final ctrl = StreamController<Loaded<List<Document>>>.broadcast();
  final limits = <int>[];
  int get asked => limits.length;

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

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late _Docs docs;
  late _Payments payments;
  late InvoicesSource source;
  late List<String> opened;

  setUp(() {
    docs = _Docs();
    payments = _Payments();
    source = InvoicesSource(
      documents: docs,
      payments: payments,
      workspaceId: 'w1',
    )..start();
    opened = [];
  });

  tearDown(() => source.dispose());

  Future<void> pump(
    WidgetTester tester, {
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
        home: ReceivablesPage(
          invoices: source,
          onOpen: (d) => opened.add(d.id),
          now: () => _noon,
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

  Finder row(String id) => find.byKey(Key('receivable-$id'));

  /// Tout le texte d'une ligne.
  String textOf(WidgetTester tester, String id) => _plain(
    [
      for (final t in tester.widgetList<Text>(
        find.descendant(of: row(id), matching: find.byType(Text)),
      ))
        t.data!,
    ].join(' | '),
  );

  String total(WidgetTester tester, String code) => _plain(
    tester.widget<Text>(find.byKey(Key('receivables-total-$code'))).data!,
  );

  final late10 = doc(
    id: 'retard',
    number: '1/X',
    clientName: 'ONG Espoir',
    dueMs: day(2026, 12, 10),
    dateMs: day(2026, 12, 1),
  );
  final soon = doc(
    id: 'bientot',
    number: '2/X',
    clientName: 'WCS',
    dueMs: day(2026, 12, 30),
  );
  final yesterday = doc(
    id: 'hier',
    number: '3/X',
    dueMs: day(2026, 12, 21),
    dateMs: day(2026, 12, 1),
  );

  testWidgets('de la plus ancienne échéance à la plus récente, avec reste, '
      'total et retard', (tester) async {
    await pump(tester);
    await emit(
      tester,
      [
        soon,
        yesterday,
        late10,
        doc(id: 'soldee'),
        doc(id: 'annulee', status: DocStatus.cancelled),
        doc(id: 'devis', type: DocType.proforma),
        doc(id: 'francs', currency: Currency.cdf, dueMs: day(2026, 12, 31)),
      ],
      paid: [
        pay(id: 'a', docId: 'retard', amountCents: 4000),
        pay(id: 'b', docId: 'soldee', amountCents: 10000),
      ],
    );
    final tops = [
      for (final id in ['retard', 'hier', 'bientot', 'francs'])
        tester.getTopLeft(row(id)).dy,
    ];
    expect(tops, [...tops]..sort());
    for (final id in ['soldee', 'annulee', 'devis']) {
      expect(row(id), findsNothing);
    }
    final first = textOf(tester, 'retard');
    expect(first, contains('ONG Espoir'));
    expect(first, contains('1/X'));
    expect(first, contains('60,00 \$'));
    expect(first, contains('Total : 100,00 \$'));
    expect(first, contains('En retard de 12 jours'));
    expect(textOf(tester, 'hier'), contains('En retard de 1 jour'));
    expect(textOf(tester, 'hier'), isNot(contains('jours')));
    expect(textOf(tester, 'hier'), isNot(contains('Total')));
    expect(textOf(tester, 'bientot'), contains('Échéance le 30/12/2026'));
    // Une somme par devise, jamais mélangées.
    expect(total(tester, 'USD'), '260,00 \$');
    expect(total(tester, 'CDF'), '100 FC');
    expect(find.textContaining('total partiel'), findsNothing);
  });

  testWidgets('filtre « En retard »', (tester) async {
    await pump(tester);
    await emit(tester, [late10, soon]);
    await tester.tap(find.byKey(const Key('receivables-overdue-filter')));
    await tester.pumpAndSettle();
    expect(row('retard'), findsOneWidget);
    expect(row('bientot'), findsNothing);
    expect(total(tester, 'USD'), '100,00 \$');
    await emit(tester, [soon]);
    expect(find.text('Aucune facture en retard.'), findsOneWidget);
  });

  testWidgets('vide : seulement quand le serveur l\'a confirmé', (
    tester,
  ) async {
    const none = 'Aucune facture à encaisser.';
    await pump(tester);
    expect(find.text(none), findsNothing);
    await emit(tester, const [], cache: true);
    expect(find.text(none), findsNothing);
    expect(find.byKey(const Key('receivables-not-loaded')), findsOneWidget);
    await emit(tester, const []);
    expect(find.text(none), findsOneWidget);
    // Soldée d'après le cache seulement : rien de sûr.
    await emit(
      tester,
      [doc(id: 'a')],
      paid: [pay(docId: 'a', amountCents: 10000)],
      paidFromCache: true,
    );
    expect(find.text(none), findsNothing);
  });

  testWidgets('lecture impossible : non chargées', (tester) async {
    await pump(tester);
    docs.ctrl.addError(StateError('refusé'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('receivables-not-loaded')), findsOneWidget);
    await tester.tap(find.byKey(const Key('invoices-retry')));
    await tester.pumpAndSettle();
    expect(docs.asked, 2);
    await emit(tester, [soon]);
    expect(row('bientot'), findsOneWidget);
    expect(find.byKey(const Key('invoices-retry')), findsNothing);
  });

  testWidgets('paiements non confirmés : total partiel, jamais « En retard »', (
    tester,
  ) async {
    await pump(tester);
    await emit(tester, [late10], paid: null);
    expect(textOf(tester, 'retard'), contains('Paiements non chargés'));
    expect(textOf(tester, 'retard'), isNot(contains('En retard')));
    expect(find.textContaining('total partiel'), findsOneWidget);
    await tester.tap(find.byKey(const Key('receivables-overdue-filter')));
    await tester.pumpAndSettle();
    expect(row('retard'), findsNothing);
    expect(find.text('Aucune facture en retard.'), findsNothing);
    expect(find.byKey(const Key('receivables-unknown-note')), findsOneWidget);
  });

  testWidgets('acompte non confirmé : déduit, et dit « non confirmés », pas '
      '« non chargés »', (tester) async {
    await pump(tester, scale: 1.6);
    final paid = [pay(docId: 'retard', amountCents: 4000)];
    await emit(tester, [late10], paid: paid, paidFromCache: true);
    expect(textOf(tester, 'retard'), contains('Reste : 60,00 \$'));
    expect(textOf(tester, 'retard'), endsWith('| Paiements non confirmés'));
    expect(textOf(tester, 'retard'), isNot(contains('non chargés')));
    expect(tester.takeException(), isNull);
    await emit(tester, [late10], paid: paid);
    expect(textOf(tester, 'retard'), contains('Reste : 60,00 \$'));
    expect(textOf(tester, 'retard'), isNot(contains('Paiements non')));
  });

  testWidgets('payée dans une autre devise : à vérifier, jamais en retard', (
    tester,
  ) async {
    await pump(tester);
    await emit(
      tester,
      [late10],
      paid: [pay(docId: 'retard', creditCurrency: Currency.cdf)],
    );
    expect(textOf(tester, 'retard'), contains('À vérifier'));
    expect(textOf(tester, 'retard'), contains('Échéance le 10/12/2026'));
    expect(textOf(tester, 'retard'), isNot(contains('En retard')));
    await tester.tap(find.byKey(const Key('receivables-overdue-filter')));
    await tester.pumpAndSettle();
    expect(row('retard'), findsNothing);
    // Écartée du filtre, mais dite : elle est peut-être en retard.
    expect(find.text('Aucune facture en retard.'), findsNothing);
    final note = find.byKey(const Key('receivables-mismatched-note'));
    expect(
      tester.widget<Text>(note).data,
      '1 facture à vérifier n\'est pas dans ce filtre.',
    );
    await emit(
      tester,
      [late10, yesterday],
      paid: [
        pay(docId: 'retard', creditCurrency: Currency.cdf),
        pay(id: 'p2', docId: 'hier', creditCurrency: Currency.cdf),
      ],
    );
    expect(
      tester.widget<Text>(note).data,
      '2 factures à vérifier ne sont pas dans ce filtre.',
    );
    // Pas encore échue : elle n'a rien à faire dans ce filtre.
    await emit(
      tester,
      [soon],
      paid: [pay(docId: 'bientot', creditCurrency: Currency.cdf)],
    );
    expect(note, findsNothing);
    expect(find.text('Aucune facture en retard.'), findsOneWidget);
  });

  testWidgets('le total dit les factures à vérifier comptées en entier ; pas '
      'le filtre « En retard », qui les exclut', (tester) async {
    await pump(tester);
    await emit(
      tester,
      [late10, soon],
      paid: [
        pay(docId: 'bientot', amountCents: 10000, creditCurrency: Currency.cdf),
      ],
    );
    final note = find.text(
      '1 facture à vérifier est comptée pour tout son reste : un paiement '
      "n'y est pas imputé.",
    );
    expect(total(tester, 'USD'), '200,00 \$');
    expect(note, findsOneWidget);
    expect(
      textOf(tester, 'bientot'),
      contains(
        'À vérifier : paiement imputé dans une autre devise que la facture',
      ),
    );
    await tester.tap(find.byKey(const Key('receivables-overdue-filter')));
    await tester.pumpAndSettle();
    expect(total(tester, 'USD'), '100,00 \$');
    expect(note, findsNothing);
  });

  testWidgets('un appui ouvre la facture ; la page suit la source sans rien '
      'relire', (tester) async {
    await pump(tester);
    await emit(tester, [late10, soon]);
    expect((docs.asked, payments.asked), (1, 1));
    await tester.tap(row('retard'));
    expect(opened, ['retard']);
    payments.ctrl.add(Loaded([pay(docId: 'retard', amountCents: 10000)]));
    await tester.pumpAndSettle();
    expect(row('retard'), findsNothing);
    expect((docs.asked, payments.asked), (1, 1));
  });

  testWidgets('limite de 150 documents : dite, avec « total partiel »', (
    tester,
  ) async {
    await pump(tester);
    await emit(tester, [
      late10,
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

  testWidgets('« Voir plus » : à la limite seulement, lit 150 documents de '
      'plus et montre les anciennes factures', (tester) async {
    final more = find.byKey(const Key('receivables-load-more'));
    final recent = [
      for (var i = 0; i < 150; i++) doc(id: 'p$i', type: DocType.proforma),
    ];
    await pump(tester);
    await emit(tester, recent.take(149).toList());
    expect(more, findsNothing);
    // Même sans aucune facture parmi les plus récents.
    await emit(tester, recent);
    expect(more, findsOneWidget);
    expect(tester.getSize(more).height, greaterThanOrEqualTo(48));
    await tester.tap(more);
    await tester.pump();
    expect(docs.limits, [150, 300]);
    await emit(tester, [...recent, late10]);
    expect(row('retard'), findsOneWidget);
    expect(more, findsNothing);
    expect(find.textContaining('total partiel'), findsNothing);
  });

  testWidgets('360 px, texte à 200 % : aucun débordement', (tester) async {
    await pump(tester, size: const Size(360, 640), scale: 2);
    await emit(
      tester,
      [
        doc(
          id: 'a',
          number: '145/DR-RTCMALI-KINDU-MANIEMA/2026',
          clientName: 'Une organisation non gouvernementale au nom très long',
          dueMs: day(2026, 12, 15),
          lines: [line(100, 99999999999)],
        ),
        soon,
      ],
      paid: [
        pay(docId: 'a'),
        pay(id: 'x', docId: 'a', creditCurrency: Currency.cdf),
      ],
      paidFromCache: true,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
