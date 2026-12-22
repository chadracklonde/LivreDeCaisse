import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/ui/quote_sections_editor.dart';

Finder field(String key) => find.descendant(
  of: find.byKey(Key(key)),
  matching: find.byType(EditableText),
);

String textOf(WidgetTester t, String key) =>
    (t.widget(find.byKey(Key(key))) as Text).data!;

DocLine ln(int q, int p, [String d = 'Article']) =>
    DocLine(qtyHundredths: q, designation: d, unitPriceCents: p);

void main() {
  late SectionsController sections;

  setUp(() => sections = SectionsController(startWithOne: true));
  tearDown(() => sections.dispose());

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 800),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: QuoteSectionsEditor(
                  controller: sections,
                  currency: Currency.usd,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> fillLine(
    WidgetTester tester,
    int s,
    int i,
    String qty,
    String name,
    String price,
  ) async {
    await tester.enterText(field('s$s-line-qty-$i'), qty);
    await tester.enterText(field('s$s-line-designation-$i'), name);
    await tester.enterText(field('s$s-line-price-$i'), price);
    await tester.pump();
  }

  test('une nouvelle liste commence par une rubrique A', () {
    expect(sections.sections, hasLength(1));
    expect(sectionLetter(0), 'A');
    expect(sectionLetter(25), 'Z');
  });

  testWidgets('sous-totaux par rubrique et TOTAL GÉNÉRAL', (tester) async {
    await pump(tester);
    await tester.enterText(field('section-name-0'), 'Studio');
    await fillLine(tester, 0, 0, '2', 'Micro', '50');
    await tester.tap(find.byKey(const Key('section-add')));
    await tester.pumpAndSettle();
    await tester.enterText(field('section-name-1'), 'Antenne');
    await fillLine(tester, 1, 0, '1', 'Mât', '3,5');
    expect(
      textOf(tester, 'section-subtotal-0'),
      'Sous-total A : ${formatMoney(10000, Currency.usd)}',
    );
    expect(
      textOf(tester, 'section-subtotal-1'),
      'Sous-total B : ${formatMoney(350, Currency.usd)}',
    );
    expect(
      textOf(tester, 'quote-grand-total'),
      formatMoney(10350, Currency.usd),
    );
    expect(find.text('TOTAL GÉNÉRAL'), findsOneWidget);
    expect(sections.totalCents(Currency.usd), 10350);
    final built = sections.build(Currency.usd);
    expect([for (final s in built) s.name], ['Studio', 'Antenne']);
  });

  testWidgets('rubrique sans nom refusée, avec message sur le champ', (
    tester,
  ) async {
    await pump(tester);
    await fillLine(tester, 0, 0, '1', 'Micro', '50');
    expect(find.text('Donnez un nom à la rubrique A.'), findsOneWidget);
    expect(
      sections.firstProblem(Currency.usd),
      'Donnez un nom à la rubrique A.',
    );
    await tester.enterText(field('section-name-0'), '   ');
    await tester.pump();
    expect(
      sections.firstProblem(Currency.usd),
      'Donnez un nom à la rubrique A.',
    );
    await tester.enterText(field('section-name-0'), ' Studio ');
    await tester.pump();
    expect(sections.firstProblem(Currency.usd), isNull);
    expect(sections.build(Currency.usd).single.name, 'Studio');
  });

  testWidgets('rubrique vide refusée (nom mais aucun article)', (tester) async {
    await pump(tester);
    await tester.enterText(field('section-name-0'), 'Studio');
    await tester.pump();
    expect(find.byKey(const Key('section-error-0')), findsOneWidget);
    expect(
      sections.firstProblem(Currency.usd),
      'La rubrique A est vide : ajoutez un article ou supprimez-la.',
    );
  });

  testWidgets('une rubrique vierge ne crie pas mais bloque quand même', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Donnez un nom à la rubrique A.'), findsNothing);
    expect(find.byKey(const Key('section-error-0')), findsNothing);
    expect(sections.firstProblem(Currency.usd), isNotNull);
  });

  test('aucune rubrique : message dédié', () {
    sections.removeAt(0);
    expect(
      sections.firstProblem(Currency.usd),
      'Ajoutez au moins une rubrique avec un article.',
    );
  });

  testWidgets('supprimer une rubrique pleine demande confirmation', (
    tester,
  ) async {
    sections.dispose();
    sections = SectionsController(
      initial: [
        QuoteSection(name: 'Studio', items: [ln(100, 100)]),
        QuoteSection(name: 'Antenne', items: [ln(100, 200)]),
      ],
    );
    await pump(tester);
    await tester.tap(find.byKey(const Key('section-remove-0')));
    await tester.pumpAndSettle();
    expect(find.text('Supprimer la rubrique A ?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('section-remove-cancel')));
    await tester.pumpAndSettle();
    expect(sections.sections, hasLength(2));
    await tester.tap(find.byKey(const Key('section-remove-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('section-remove-confirm')));
    await tester.pumpAndSettle();
    expect([for (final s in sections.sections) s.name.text], ['Antenne']);
    // l'ancienne B devient A
    expect(find.text('Nom de la rubrique A'), findsOneWidget);
  });

  testWidgets('supprimer une rubrique vide ne demande rien', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('section-remove-0')));
    await tester.pumpAndSettle();
    expect(sections.sections, isEmpty);
    expect(find.byKey(const Key('sections-empty')), findsOneWidget);
  });

  testWidgets('monter et descendre les rubriques', (tester) async {
    sections.dispose();
    sections = SectionsController(
      initial: [
        QuoteSection(name: 'Studio', items: [ln(100, 100)]),
        QuoteSection(name: 'Antenne', items: [ln(100, 200)]),
      ],
    );
    await pump(tester);
    await tester.tap(find.byKey(const Key('section-down-0')));
    await tester.pumpAndSettle();
    expect(
      [for (final s in sections.sections) s.name.text],
      ['Antenne', 'Studio'],
    );
    await tester.tap(find.byKey(const Key('section-up-1')));
    await tester.pumpAndSettle();
    expect(
      [for (final s in sections.sections) s.name.text],
      ['Studio', 'Antenne'],
    );
  });

  testWidgets('déplacer un article dans la rubrique et vers une autre', (
    tester,
  ) async {
    sections.dispose();
    sections = SectionsController(
      initial: [
        QuoteSection(
          name: 'Studio',
          items: [ln(100, 100, 'A1'), ln(100, 200, 'A2')],
        ),
        QuoteSection(name: 'Antenne', items: [ln(100, 300, 'B1')]),
      ],
    );
    await pump(tester);
    await tester.tap(find.byKey(const Key('s0-line-down-0')));
    await tester.pumpAndSettle();
    expect(
      [for (final d in sections.sections[0].lines.drafts) d.designation.text],
      ['A2', 'A1'],
    );
    await tester.tap(find.byKey(const Key('s0-line-moveto-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('s0-line-moveto-0-0')));
    await tester.pumpAndSettle();
    expect(
      [for (final d in sections.sections[0].lines.drafts) d.designation.text],
      ['A1'],
    );
    expect(
      [for (final d in sections.sections[1].lines.drafts) d.designation.text],
      ['B1', 'A2'],
    );
    // les sous-totaux suivent
    expect(
      textOf(tester, 'section-subtotal-0'),
      'Sous-total A : ${formatMoney(100, Currency.usd)}',
    );
    expect(
      textOf(tester, 'section-subtotal-1'),
      'Sous-total B : ${formatMoney(500, Currency.usd)}',
    );
  });

  testWidgets('au plus 26 rubriques : « Ajouter » inactif', (tester) async {
    for (var i = 0; i < 25; i++) {
      sections.add();
    }
    await pump(tester);
    expect(sections.sections, hasLength(26));
    expect(
      tester.widget<TextButton>(find.byKey(const Key('section-add'))).onPressed,
      isNull,
    );
    sections.add();
    expect(sections.sections, hasLength(26));
  });

  testWidgets('cibles tactiles d\'au moins 48 px et étiquettes', (
    tester,
  ) async {
    await pump(tester);
    for (final k in [
      'section-add',
      'section-up-0',
      'section-down-0',
      'section-remove-0',
      's0-line-add',
    ]) {
      final s = tester.getSize(find.byKey(Key(k)));
      expect(s.width, greaterThanOrEqualTo(48), reason: k);
      expect(s.height, greaterThanOrEqualTo(48), reason: k);
    }
    expect(find.byTooltip('Supprimer la rubrique A'), findsOneWidget);
    expect(find.byTooltip('Monter la rubrique A'), findsOneWidget);
  });

  group('mise en page', () {
    for (final size in const [Size(400, 800), Size(1000, 800)]) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('${size.width.toInt()} px, échelle $scale : aucun '
            'débordement', (tester) async {
          sections.dispose();
          sections = SectionsController(
            initial: [
              for (var s = 0; s < 4; s++)
                QuoteSection(
                  name: 'Rubrique au nom très long ' * 4,
                  items: [
                    for (var i = 0; i < 25; i++)
                      DocLine(
                        qtyHundredths: 99999999,
                        unit: 'unité-très-longue',
                        designation: 'Désignation très longue ' * 12,
                        unitPriceCents: 99999999999,
                      ),
                  ],
                ),
            ],
          );
          await pump(tester, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(SingleChildScrollView),
            const Offset(0, -20000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  test('une ligne déplacée puis son ancienne rubrique supprimée : le total '
      'suit la saisie, sans écouteur périmé', () {
    final c = SectionsController();
    addTearDown(c.dispose);
    c.add();
    c.add();
    c.sections[0].lines.drafts[0]
      ..qty.text = '2'
      ..designation.text = 'Micro'
      ..price.text = '10';
    c.moveLine(0, 0, 1);
    c.removeAt(0);
    var calls = 0;
    c.addListener(() => calls++);
    final moved = c.sections[0].lines.drafts.firstWhere((d) => !d.isBlank);
    expect(c.totalCents(Currency.usd), 2000);
    moved.qty.text = '50';
    expect(calls, greaterThan(0), reason: 'le formulaire doit être prévenu');
    expect(c.totalCents(Currency.usd), 50000);
    expect(c.build(Currency.usd).single.items.single.qtyHundredths, 5000);
  });
}
