import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/quantity.dart';
import 'package:livre_de_caisse/ui/line_editor.dart';

Finder field(String key) => find.descendant(
  of: find.byKey(Key(key)),
  matching: find.byType(EditableText),
);

String textOf(WidgetTester t, String key) =>
    (t.widget(find.byKey(Key(key))) as Text).data!;

void main() {
  late LinesController lines;

  setUp(() => lines = LinesController(blankRows: 1));
  tearDown(() => lines.dispose());

  Future<void> pump(
    WidgetTester tester, {
    Currency currency = Currency.usd,
    List<Article> articles = const [],
    Size size = const Size(400, 800),
    double scale = 1,
    bool canAdd = true,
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
                child: LineEditor(
                  controller: lines,
                  currency: currency,
                  articles: articles,
                  canAdd: canAdd,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> fill(
    WidgetTester tester,
    int i,
    String qty,
    String designation,
    String price,
  ) async {
    await tester.enterText(field('line-qty-$i'), qty);
    await tester.enterText(field('line-designation-$i'), designation);
    await tester.enterText(field('line-price-$i'), price);
    await tester.pump();
  }

  testWidgets('le total de la ligne suit la frappe, en centimes exacts', (
    tester,
  ) async {
    await pump(tester);
    expect(textOf(tester, 'line-total-0'), '—');
    await fill(tester, 0, '2,5 m', 'Câble', '10,10');
    // 2,5 × 10,10 = 25,25 (pas d'erreur de virgule flottante)
    expect(textOf(tester, 'line-total-0'), formatMoney(2525, Currency.usd));
    await fill(tester, 0, '0,05', 'Câble', '0,10');
    // 0,05 × 0,10 = 0,005 → arrondi à la moitié supérieure : 0,01
    expect(textOf(tester, 'line-total-0'), formatMoney(1, Currency.usd));
  });

  testWidgets(
    'la ligne lue porte la quantité, l\'unité et la désignation rognée',
    (tester) async {
      await pump(tester);
      await fill(tester, 0, '150 kg', '  Riz  ', '1,50');
      final l = lines.lines(Currency.usd).single;
      expect(l.qtyHundredths, 15000);
      expect(l.unit, 'kg');
      expect(l.designation, 'Riz');
      expect(l.unitPriceCents, 150);
    },
  );

  testWidgets('une ligne vide est ignorée, sans erreur', (tester) async {
    await pump(tester);
    expect(lines.lines(Currency.usd), isEmpty);
    expect(lines.firstProblem(Currency.usd), isNull);
    expect(find.text('Saisissez la quantité.'), findsNothing);
  });

  testWidgets('quantité nulle, prix nul, texte : message à côté du champ', (
    tester,
  ) async {
    await pump(tester);
    await fill(tester, 0, '0', 'Câble', '0');
    expect(
      find.text('La quantité doit être supérieure à zéro.'),
      findsOneWidget,
    );
    expect(
      find.text('Le prix unitaire doit être supérieur à zéro.'),
      findsOneWidget,
    );
    expect(lines.lines(Currency.usd), isEmpty);
    await fill(tester, 0, 'abc', '', 'x');
    expect(find.textContaining('Quantité invalide'), findsOneWidget);
    expect(find.text('Saisissez la désignation.'), findsOneWidget);
    expect(find.textContaining('Prix invalide'), findsOneWidget);
  });

  testWidgets('prix négatif et prix au-dessus du maximum', (tester) async {
    await pump(tester);
    await fill(tester, 0, '1', 'Câble', '-5');
    expect(
      find.text('Le prix unitaire ne peut pas être négatif.'),
      findsOneWidget,
    );
    await fill(tester, 0, '1', 'Câble', '1000000001');
    expect(
      find.textContaining('Le prix dépasse le maximum autorisé'),
      findsOneWidget,
    );
  });

  testWidgets('montant de ligne au-dessus du maximum', (tester) async {
    await pump(tester);
    await fill(tester, 0, '99999999,99', 'Câble', '999999999');
    expect(find.byKey(const Key('line-total-error-0')), findsOneWidget);
    expect(lines.lines(Currency.usd), isEmpty);
  });

  testWidgets('désignation de plus de 300 caractères refusée', (tester) async {
    await pump(tester);
    await fill(tester, 0, '1', 'x' * 301, '1');
    expect(
      find.text('La désignation ne peut pas dépasser 300 caractères.'),
      findsOneWidget,
    );
    await fill(tester, 0, '1', 'x' * 300, '1');
    expect(find.textContaining('ne peut pas dépasser 300'), findsNothing);
  });

  testWidgets('choisir un article remplit désignation, unité et prix', (
    tester,
  ) async {
    await pump(
      tester,
      articles: const [
        Article(
          id: 'a1',
          designation: 'Ciment',
          unit: 'sac',
          unitPriceCents: 1250,
          currency: Currency.usd,
        ),
      ],
    );
    await tester.enterText(field('line-designation-0'), 'cim');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field('line-designation-0')).controller.text,
      'Ciment',
    );
    expect(
      tester.widget<EditableText>(field('line-qty-0')).controller.text,
      '1 sac',
    );
    expect(
      tester.widget<EditableText>(field('line-price-0')).controller.text,
      '12,50',
    );
    expect(textOf(tester, 'line-total-0'), formatMoney(1250, Currency.usd));
  });

  testWidgets('un article garde la quantité déjà saisie et prend son unité', (
    tester,
  ) async {
    await pump(
      tester,
      articles: const [
        Article(
          id: 'a1',
          designation: 'Ciment',
          unit: 'sac',
          unitPriceCents: 1250,
          currency: Currency.usd,
        ),
      ],
    );
    await tester.enterText(field('line-qty-0'), '3');
    await tester.enterText(field('line-designation-0'), 'cim');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field('line-qty-0')).controller.text,
      '3 sac',
    );
  });

  testWidgets('une unité qui commence par un chiffre ne multiplie jamais la '
      'quantité', (tester) async {
    await pump(
      tester,
      articles: const [
        Article(
          id: 'a1',
          designation: 'Sucre',
          unit: '500 g',
          unitPriceCents: 1000,
          currency: Currency.usd,
        ),
      ],
    );
    await tester.enterText(field('line-designation-0'), 'suc');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    final qty = tester.widget<EditableText>(field('line-qty-0')).controller;
    final q = parseQuantity(qty.text);
    expect(q?.qtyHundredths, 100);
    expect(qty.text, isNot(contains('500')));
    expect(textOf(tester, 'line-total-0'), formatMoney(1000, Currency.usd));
    expect(find.textContaining("n'a pas été reprise"), findsOneWidget);
    // l'avis disparaît quand la quantité est modifiée
    await tester.enterText(field('line-qty-0'), '2');
    await tester.pump();
    expect(find.textContaining("n'a pas été reprise"), findsNothing);
  });

  testWidgets('un article sans unité efface l\'unité précédente', (
    tester,
  ) async {
    await pump(
      tester,
      articles: const [
        Article(
          id: 'a1',
          designation: 'Câble',
          unit: 'm',
          unitPriceCents: 100,
          currency: Currency.usd,
        ),
        Article(
          id: 'a2',
          designation: 'Forfait',
          unit: '',
          unitPriceCents: 500,
          currency: Currency.usd,
        ),
      ],
    );
    await tester.enterText(field('line-qty-0'), '3');
    await tester.enterText(field('line-designation-0'), 'câb');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field('line-qty-0')).controller.text,
      '3 m',
    );
    await tester.enterText(field('line-designation-0'), 'for');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field('line-qty-0')).controller.text,
      '3',
    );
  });

  testWidgets('article dans une autre devise : prix non repris, avis écrit', (
    tester,
  ) async {
    await pump(
      tester,
      articles: const [
        Article(
          id: 'a1',
          designation: 'Ciment',
          unit: 'sac',
          unitPriceCents: 3500000,
          currency: Currency.cdf,
        ),
      ],
    );
    await tester.enterText(field('line-designation-0'), 'cim');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('typeahead-option-0')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field('line-price-0')).controller.text,
      '',
    );
    expect(find.textContaining('Cet article est en CDF'), findsOneWidget);
  });

  testWidgets('ajouter, monter, descendre, supprimer', (tester) async {
    await pump(tester);
    await fill(tester, 0, '1', 'A', '1');
    await tester.tap(find.byKey(const Key('line-add')));
    await tester.pumpAndSettle();
    await fill(tester, 1, '2', 'B', '2');
    expect([for (final d in lines.drafts) d.designation.text], ['A', 'B']);

    await tester.tap(find.byKey(const Key('line-up-1')));
    await tester.pumpAndSettle();
    expect([for (final d in lines.drafts) d.designation.text], ['B', 'A']);
    // le texte suit la ligne déplacée
    expect(
      tester.widget<EditableText>(field('line-designation-0')).controller.text,
      'B',
    );

    await tester.tap(find.byKey(const Key('line-down-0')));
    await tester.pumpAndSettle();
    expect([for (final d in lines.drafts) d.designation.text], ['A', 'B']);

    await tester.tap(find.byKey(const Key('line-remove-0')));
    await tester.pumpAndSettle();
    expect([for (final d in lines.drafts) d.designation.text], ['B']);
  });

  testWidgets('les boutons du premier et du dernier rang sont inactifs', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('line-add')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(find.byKey(const Key('line-up-0'))).onPressed,
      isNull,
    );
    expect(
      tester.widget<IconButton>(find.byKey(const Key('line-down-1'))).onPressed,
      isNull,
    );
  });

  testWidgets('plus de 100 lignes : « Ajouter » inactif avec explication', (
    tester,
  ) async {
    await pump(tester, canAdd: false);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('line-add'))).onPressed,
      isNull,
    );
    expect(
      find.byTooltip('Un document ne peut pas dépasser 100 lignes.'),
      findsOneWidget,
    );
  });

  testWidgets('cibles tactiles d\'au moins 48 px', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('line-add')));
    await tester.pumpAndSettle();
    for (final k in [
      'line-add',
      'line-up-1',
      'line-down-0',
      'line-remove-0',
      'line-remove-1',
    ]) {
      final s = tester.getSize(find.byKey(Key(k)));
      expect(s.width, greaterThanOrEqualTo(48), reason: k);
      expect(s.height, greaterThanOrEqualTo(48), reason: k);
    }
  });

  testWidgets('les boutons-icônes ont une étiquette', (tester) async {
    await pump(tester);
    expect(find.byTooltip('Supprimer la ligne 1'), findsOneWidget);
    expect(find.byTooltip('Monter la ligne 1'), findsOneWidget);
    expect(find.byTooltip('Descendre la ligne 1'), findsOneWidget);
  });

  group('mise en page', () {
    for (final size in const [Size(400, 800), Size(1000, 800)]) {
      for (final scale in const [1.0, 1.6]) {
        testWidgets('${size.width.toInt()} px, échelle $scale, 100 lignes '
            'et textes très longs : aucun débordement', (tester) async {
          lines.dispose();
          lines = LinesController(
            initial: [
              for (var i = 0; i < 100; i++)
                DocLine(
                  qtyHundredths: 99999999,
                  unit: 'unité-très-longue',
                  designation: 'Désignation très longue ' * 12,
                  unitPriceCents: 99999999999,
                ),
            ],
          );
          await pump(tester, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(SingleChildScrollView),
            const Offset(0, -5000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('erreurs affichées à 400 px, échelle 1,6 : aucun débordement', (
      tester,
    ) async {
      await pump(tester, scale: 1.6);
      await fill(tester, 0, '0', '', '-1');
      expect(tester.takeException(), isNull);
    });
  });
}
