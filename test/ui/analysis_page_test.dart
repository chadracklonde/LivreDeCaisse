import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/report_source.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/analysis_page.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';

/// Lectures dictées par le test ; les autres dépôts sont réels.
class _Reports extends ReportSource {
  _Reports(super.operations, super.books);

  final asked = <String>[];
  List<Operation> ops = [];
  bool partial = false;
  Object? error, countError;
  int count = 0;
  Future<void>? gate;

  @override
  Future<int> countOperations(
    String ws,
    List<String> bookIds,
    ReportPeriod period,
  ) async {
    if (countError case final e?) throw e;
    return count;
  }

  @override
  Future<BookReport> load(
    String ws,
    Member me,
    String bookId,
    ReportPeriod period,
  ) async {
    asked.add('$bookId ${period.fileSlug}');
    await gate;
    if (error case final e?) throw e;
    return buildBookReport(
      book(bookId, 'Livre $bookId'),
      ops,
      period,
      partial: partial,
    );
  }
}

void main() {
  late PlanningWorld world;
  late _Reports reports;
  late ValueNotifier<Member> me;

  setUp(() async {
    world = PlanningWorld(
      GatedFirestore(),
      reports: (operations, books) => reports = _Reports(operations, books),
    );
    me = ValueNotifier(member(Role.chargeFinances, books: ['b1', 'b2']));
    await world.putBook(book('b1', 'Caisse'));
    await world.putBook(book('b2', 'Banque'));
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = tall,
    double scale = 1,
  }) async {
    await pumpHome(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ValueListenableBuilder<Member>(
                  valueListenable: me,
                  builder: (_, m, _) => AnalysisPage(
                    me: m,
                    workspaceId: ws,
                    cash: world.cash,
                    now: () => receiptNow,
                  ),
                ),
              ),
            ),
            child: const Text('ouvrir'),
          ),
        ),
      ),
      size: size,
      scale: scale,
    );
    await tester.tap(find.text('ouvrir'));
    await settle(tester);
    await settle(tester);
  }

  Future<void> chooseBook(WidgetTester tester, [String name = 'Caisse']) async {
    await tapKey(tester, 'analysis-book');
    await tester.tap(find.text(name).last);
    await settle(tester);
  }

  Future<void> show(WidgetTester tester) async {
    await tapKey(tester, 'analysis-show');
    await settle(tester);
  }

  Future<void> analyse(WidgetTester tester) async {
    await open(tester);
    await chooseBook(tester);
    await show(tester);
  }

  Finder within(String key, String text) =>
      find.descendant(of: k(key), matching: saying(text));

  double bar(WidgetTester tester, String key) => tester.getSize(k(key)).width;

  group('lecture', () {
    testWidgets('rien avant le choix du livre, puis une seule de six mois', (
      tester,
    ) async {
      await open(tester);
      expect(saying('Choisissez un livre'), findsOneWidget);
      expect(k('analysis-show'), findsNothing);
      expect(reports.asked, isEmpty);
      await chooseBook(tester, 'Banque');
      expect(reports.asked, isEmpty);
      await show(tester);
      expect(reports.asked, ['b2 2026-07-01_2026-12-31']);
      expect(world.planning.budgetReads, 1);
      await tapKey(tester, 'analysis-currency-USD');
      expect(reports.asked, hasLength(1));
      expect(world.planning.budgetReads, 1);
    });

    testWidgets('autre mois : le résultat se retire, sans relire seul', (
      tester,
    ) async {
      await analyse(tester);
      expect(
        tester.widget<IconButton>(k('analysis-month-next')).onPressed,
        isNull,
      );
      await tapKey(tester, 'analysis-month-prev');
      expect(k('analysis-result'), findsNothing);
      expect(reports.asked, hasLength(1));
      await show(tester);
      // Jusqu'à aujourd'hui : un paiement annulé depuis ne compte plus.
      expect(reports.asked.last, 'b1 2026-06-01_2026-12-22');
      expect(k('analysis-month-2026-11'), findsOneWidget);
      expect(k('analysis-month-2026-12'), findsNothing);
    });

    testWidgets('résultat en route après un changement de livre : ignoré', (
      tester,
    ) async {
      final gate = Completer<void>();
      reports.gate = gate.future;
      await open(tester);
      await chooseBook(tester);
      await show(tester);
      expect(k('analysis-loading'), findsOneWidget);
      await chooseBook(tester, 'Banque');
      gate.complete();
      await settle(tester);
      expect(k('analysis-result'), findsNothing);
      expect(k('analysis-loading'), findsNothing);
    });

    testWidgets('trop d’opérations : demandé, puis lu ou non', (tester) async {
      reports.count = 3001;
      await analyse(tester);
      expect(saying('Cette analyse a 3 001 opérations à lire'), findsOneWidget);
      await tapKey(tester, 'analysis-many-no');
      expect(reports.asked, isEmpty);
      expect(k('analysis-loading'), findsNothing);
      await show(tester);
      await tapKey(tester, 'analysis-many-yes');
      await settle(tester);
      expect(reports.asked, hasLength(1));
      expect(k('analysis-result'), findsOneWidget);
    });

    testWidgets('plus de douze mois en arrière : demandé', (tester) async {
      await open(tester);
      await chooseBook(tester);
      for (var i = 0; i < 8; i++) {
        await tapKey(tester, 'analysis-month-prev');
      }
      await show(tester);
      expect(reports.asked, isEmpty);
      await tapKey(tester, 'analysis-old-yes');
      await settle(tester);
      expect(reports.asked, hasLength(1));
    });

    for (final (label, error, text) in [
      (
        'limite du jour',
        FirebaseException(plugin: 'f', code: 'resource-exhausted'),
        'Limite gratuite du jour atteinte',
      ),
      (
        'refus',
        FirebaseException(plugin: 'f', code: 'permission-denied'),
        'Accès refusé par le serveur',
      ),
      (
        'motif connu',
        const OperationException('Livre absent.'),
        'Livre absent',
      ),
      ('panne', StateError('x'), "L'analyse n'a pas pu être lue"),
    ]) {
      testWidgets('échec, $label : dit, et à refaire', (tester) async {
        reports.error = error;
        await analyse(tester);
        expect(
          plain(tester.widget<Text>(k('analysis-error')).data!),
          contains(text),
        );
        expect(k('analysis-result'), findsNothing);
        reports.error = null;
        await show(tester);
        expect(k('analysis-error'), findsNothing);
        expect(k('analysis-result'), findsOneWidget);
      });
    }
  });

  group('barres', () {
    testWidgets('six mois nommés, légende, montants écrits et lus', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      reports.ops = [
        spending('e', 20000, kind: OpKind.entree),
        spending('s', 5000),
        spending('n', 10000, month: 10),
      ];
      await analyse(tester);
      expect(k('analysis-legend-in'), findsOneWidget);
      expect(k('analysis-legend-out'), findsOneWidget);
      for (final (m, name) in [
        (7, 'juillet'),
        (8, 'août'),
        (9, 'septembre'),
        (10, 'octobre'),
        (11, 'novembre'),
        (12, 'décembre'),
      ]) {
        final key = 'analysis-month-2026-${'$m'.padLeft(2, '0')}';
        expect(within(key, '$name 2026'), findsOneWidget);
      }
      // Le mois en cours n'est pas fini : le comparer tel quel tromperait.
      expect(find.text('décembre 2026 (en cours)'), findsOneWidget);
      expect(saying('(en cours)'), findsOneWidget);
      expect(
        within('analysis-month-2026-12', 'Entrées : 200,00 \$'),
        findsOneWidget,
      );
      expect(
        within('analysis-month-2026-12', 'Sorties : 50,00 \$'),
        findsOneWidget,
      );
      // Mois vide : nommé, à zéro, sans barre.
      expect(
        within('analysis-month-2026-11', 'Sorties : 0,00 \$'),
        findsOneWidget,
      );
      expect(bar(tester, 'analysis-bar-out-2026-11'), 0);
      final full = bar(tester, 'analysis-bar-in-2026-12');
      expect(bar(tester, 'analysis-bar-out-2026-12'), closeTo(full / 4, .01));
      expect(bar(tester, 'analysis-bar-out-2026-10'), closeTo(full / 2, .01));
      final read = plain(
        tester.getSemantics(k('analysis-month-2026-12')).label,
      );
      expect(read, contains('décembre 2026'));
      expect(read, contains('Entrées : 200,00 \$'));
      expect(read, contains('Sorties : 50,00 \$'));
      semantics.dispose();
    });

    testWidgets('très grand à côté de très petit : la barre reste visible', (
      tester,
    ) async {
      reports.ops = [
        spending('e', 900000000000, kind: OpKind.entree),
        spending('s', 1),
      ];
      await analyse(tester);
      expect(bar(tester, 'analysis-bar-out-2026-12'), greaterThanOrEqualTo(4));
      expect(bar(tester, 'analysis-bar-out-2026-11'), 0);
    });

    testWidgets('paiement annulé : hors des barres, et c’est expliqué', (
      tester,
    ) async {
      reports.ops = [
        spending('p', 7000, kind: OpKind.entree, paymentId: 'p1', month: 11),
        spending('x', 7000, paymentId: 'p1'),
        spending('s', 100),
      ];
      await analyse(tester);
      expect(
        within('analysis-month-2026-11', 'Entrées : 0,00 \$'),
        findsOneWidget,
      );
      expect(
        within('analysis-month-2026-12', 'Sorties : 1,00 \$'),
        findsOneWidget,
      );
      expect(saying('facture annulé'), findsOneWidget);
      expect(saying('rapport de caisse'), findsOneWidget);
    });
  });

  group('devise et parts', () {
    testWidgets('francs d’abord, puis dollars ; jamais additionnés', (
      tester,
    ) async {
      reports.ops = [
        spending('a', 30000, currency: Currency.cdf),
        spending('b', 10000, currency: Currency.cdf, categoryId: 'autre'),
        spending('c', 5000, categoryId: 'loyerLocaux'),
      ];
      await analyse(tester);
      expect(within('analysis-share-fournitures', '300 FC'), findsOneWidget);
      expect(within('analysis-share-fournitures', '75 %'), findsOneWidget);
      expect(within('analysis-share-autre', '25 %'), findsOneWidget);
      expect(k('analysis-share-loyerLocaux'), findsNothing);
      await tapKey(tester, 'analysis-currency-USD');
      expect(within('analysis-share-loyerLocaux', '100 %'), findsOneWidget);
      expect(k('analysis-share-fournitures'), findsNothing);
    });

    testWidgets('rien en francs : les dollars s’affichent', (tester) async {
      reports.ops = [spending('c', 5000)];
      await analyse(tester);
      expect(within('analysis-share-fournitures', '50,00 \$'), findsOneWidget);
    });

    testWidgets('part minime : pas « 0 % »', (tester) async {
      reports.ops = [
        spending('a', 1000000),
        spending('b', 1, categoryId: 'autre'),
      ];
      await analyse(tester);
      expect(within('analysis-share-autre', 'moins de 1 %'), findsOneWidget);
    });

    testWidgets('aucune dépense, confirmé puis incomplet', (tester) async {
      await analyse(tester);
      expect(find.text('Aucune dépense en CDF ce mois-ci'), findsOneWidget);
      await tapKey(tester, 'analysis-currency-USD');
      expect(find.text('Aucune dépense en USD ce mois-ci'), findsOneWidget);
      expect(k('analysis-partial'), findsNothing);
      reports.partial = true;
      await show(tester);
      expect(k('analysis-partial'), findsOneWidget);
      expect(saying('Aucune dépense'), findsNothing);
      // Un zéro qui n'est pas sûr n'est pas écrit comme un zéro.
      expect(
        within('analysis-month-2026-12', 'Sorties : à confirmer'),
        findsOneWidget,
      );
      expect(saying('0,00'), findsNothing);
    });
  });

  group('budgets', () {
    testWidgets('dépassés seulement, chacun dans sa devise', (tester) async {
      await world.putBudget(budget());
      await world.putBudget(budget(categoryId: 'autre'));
      await world.putBudget(budget(month: 11, categoryId: 'santeSocial'));
      reports.ops = [
        spending('a', 12000),
        spending('b', 9000, categoryId: 'autre'),
        spending('c', 99000, month: 11),
      ];
      await analyse(tester);
      const over = 'analysis-over-2026-12-fournitures-USD';
      expect(within(over, 'Fournitures'), findsOneWidget);
      expect(within(over, '120,00 \$ sur 100,00 \$'), findsOneWidget);
      expect(within(over, 'dépassé de 20,00 \$'), findsOneWidget);
      expect(saying('à confirmer'), findsNothing);
      expect(k('analysis-over-2026-12-autre-USD'), findsNothing);
    });

    testWidgets('aucun dépassé, aucun fixé, pas sûr, illisible', (
      tester,
    ) async {
      await analyse(tester);
      expect(saying('Aucun budget fixé pour ce mois'), findsOneWidget);
      await world.putBudget(budget());
      await show(tester);
      expect(saying('Aucun budget dépassé'), findsOneWidget);
      reports.partial = true;
      await show(tester);
      expect(saying('Aucun budget dépassé'), findsNothing);
      expect(saying('Budgets à confirmer'), findsOneWidget);
      reports.partial = false;
      world.planning.unconfirmedBudgets = true;
      await show(tester);
      expect(saying('Aucun budget dépassé'), findsNothing);
      expect(saying('Budgets à confirmer'), findsOneWidget);
    });

    testWidgets('dépassé d’après une lecture pas sûre : à confirmer', (
      tester,
    ) async {
      await world.putBudget(budget());
      reports
        ..partial = true
        ..ops = [spending('a', 12000)];
      await analyse(tester);
      expect(
        within(
          'analysis-over-2026-12-fournitures-USD',
          'dépassé de 20,00 \$ — à confirmer',
        ),
        findsOneWidget,
      );
    });

    testWidgets('budgets refusés : dit, le reste s’affiche', (tester) async {
      world.planning.budgetError = StateError('refusé');
      reports.ops = [spending('a', 12000)];
      await analyse(tester);
      expect(saying("Les budgets n'ont pas pu être lus"), findsOneWidget);
      expect(k('analysis-share-fournitures'), findsOneWidget);
    });
  });

  group('accès', () {
    testWidgets('Caissier : fermé', (tester) async {
      me.value = member(Role.caissier);
      await open(tester);
      await tester.pumpAndSettle();
      expect(find.byType(AnalysisPage), findsNothing);
      expect(saying("L'analyse ne vous est plus accessible"), findsOneWidget);
    });

    testWidgets('livre retiré : ses chiffres disparaissent', (tester) async {
      reports.ops = [spending('a', 12000)];
      await analyse(tester);
      expect(k('analysis-result'), findsOneWidget);
      me.value = member(Role.chargeFinances, books: ['b2']);
      await settle(tester);
      expect(k('analysis-result'), findsNothing);
      expect(saying('120,00'), findsNothing);
    });

    testWidgets('livre archivé : proposé', (tester) async {
      me.value = member(Role.chargeFinances);
      await world.putBook(book('b1', 'Vieux', archived: true));
      await open(tester);
      expect(saying('Vieux (archivé)'), findsOneWidget);
      // Seul livre : rien à choisir, mais rien n'est lu sans demande.
      expect(reports.asked, isEmpty);
      await show(tester);
      expect(k('analysis-result'), findsOneWidget);
    });
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    await world.putBudget(
      budget(currency: Currency.cdf, amountCents: 100, categoryId: 'autre'),
    );
    reports
      ..partial = true
      ..ops = [
        spending(
          'e',
          900000000000,
          kind: OpKind.entree,
          currency: Currency.cdf,
        ),
        for (final (i, c) in [
          'transportLogistique',
          'restaurationMission',
          'autre',
          'equipementDivers',
          'fournitures',
          'santeSocial',
        ].indexed)
          spending('s$i', 987654321000, currency: Currency.cdf, categoryId: c),
      ];
    await open(tester, size: const Size(400, 6000), scale: 1.6);
    await chooseBook(tester);
    await show(tester);
    expect(k('analysis-share-autres'), findsOneWidget);
    expect(tester.takeException(), isNull);
    for (final key in [
      'analysis-month-prev',
      'analysis-show',
      'analysis-currency-USD',
    ]) {
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
    }
  });
}
