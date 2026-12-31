import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/closure_form.dart';

const _ws = 'w1';

const _cai = Member(
  uid: 'cai',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.caissier,
  bookIds: ['b1'],
);

/// 100 $ et 30 000 FC attendus.
Book _book({String name = 'Caisse', int usd = 10000, int cdf = 3000000}) =>
    Book(
      id: 'b1',
      name: name,
      type: BookType.caisseEspeces,
      color: 1,
      archived: false,
      openingUsdCents: usd,
      openingCdfCents: cdf,
      balanceUsdCents: usd,
      balanceCdfCents: cdf,
      createdAt: DateTime.utc(2026, 1, 1),
    );

class _Closures extends ClosureRepository {
  _Closures(FirebaseFirestore db) : super(db, AuditLog(db), PendingWrites());

  int submitted = 0;
  Future<String> Function()? answer;

  @override
  Future<String> submit(
    String ws,
    Member by, {
    required Book book,
    required int countedUsdCents,
    required int countedCdfCents,
    Map<int, int> billsUsd = const {},
    Map<int, int> billsCdf = const {},
    String note = '',
    void Function()? onSent,
  }) {
    submitted++;
    return answer?.call() ??
        super.submit(
          ws,
          by,
          book: book,
          countedUsdCents: countedUsdCents,
          countedCdfCents: countedCdfCents,
          billsUsd: billsUsd,
          billsCdf: billsCdf,
          note: note,
          onSent: onSent,
        );
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late _Closures closures;

  setUp(() {
    db = FakeFirebaseFirestore();
    closures = _Closures(db);
  });

  Finder k(String key) => find.byKey(Key(key));
  String plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');
  String text(WidgetTester tester, String key) => plain(
    tester
        .widget<Text>(
          find.descendant(
            of: k(key),
            matching: find.byType(Text),
            matchRoot: true,
          ),
        )
        .data!,
  );

  Future<void> open(
    WidgetTester tester, {
    Book? book,
    Size size = const Size(800, 1600),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showClosureForm(
                context,
                book: book ?? _book(),
                me: _cai,
                workspaceId: _ws,
                closures: closures,
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String key, String value) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.enterText(k(key), value);
    await tester.pumpAndSettle();
  }

  Future<void> openBills(WidgetTester tester, Currency c) async {
    final header = find.descendant(
      of: k('cl-bills-${c.name}'),
      matching: find.byType(ListTile),
    );
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pumpAndSettle();
  }

  Future<List<Closure>> stored() async => [
    for (final d
        in (await db.collection('workspaces/$_ws/books/b1/closures').get())
            .docs)
      Closure.fromMap('b1', d.id, d.data()),
  ];

  testWidgets('totaux saisis : attendu et écart affichés, puis soumis', (
    tester,
  ) async {
    await open(tester);
    expect(text(tester, 'cl-expected-usd'), 'Attendu : 100,00 \$');
    expect(text(tester, 'cl-expected-cdf'), 'Attendu : 30 000 FC');
    expect(k('cl-gap-usd'), findsNothing);

    await type(tester, 'cl-total-usd', '95');
    expect(text(tester, 'cl-gap-usd'), 'Écart : − 5,00 \$ (manque)');
    await type(tester, 'cl-total-cdf', '30 500');
    expect(text(tester, 'cl-gap-cdf'), 'Écart : + 500 FC (excédent)');
    Color? color(String key) => tester
        .widget<Text>(find.descendant(of: k(key), matching: find.byType(Text)))
        .style!
        .color;
    expect(color('cl-gap-usd'), isNot(color('cl-gap-cdf')));
    await type(tester, 'cl-note', 'Monnaie rendue');

    await tapKey(tester, 'cl-save');
    // La confirmation nomme les écarts ; rien n'est encore parti.
    expect(find.text('Soumettre cette clôture ?'), findsOneWidget);
    final dialog = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Text),
          ),
        )
        .map((t) => plain(t.data!))
        .join('\n');
    expect(dialog, contains('Écart USD : − 5,00 \$ (manque)'));
    expect(dialog, contains('Écart CDF : + 500 FC (excédent)'));
    expect(closures.submitted, 0);

    await tapKey(tester, 'closure-confirm');
    expect(find.text('Clôture de caisse'), findsNothing);
    final c = (await stored()).single;
    expect((c.countedUsdCents, c.countedCdfCents), (9500, 3050000));
    expect((c.expectedUsdCents, c.expectedCdfCents), (10000, 3000000));
    expect(c.billsUsd, isEmpty);
    expect(c.note, 'Monnaie rendue');
    expect(find.textContaining('reste à valider'), findsOneWidget);
  });

  testWidgets('détail des billets : le total suit chaque frappe', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'cl-total-usd', '1');
    await openBills(tester, Currency.usd);
    for (final d in denominations(Currency.usd)) {
      expect(k('cl-usd-$d'), findsOneWidget);
    }
    await type(tester, 'cl-usd-50', '1');
    // Le total saisi à la main cède la place au total calculé.
    expect(k('cl-total-usd'), findsNothing);
    expect(text(tester, 'cl-sum-usd'), 'Total compté : 50,00 \$');
    await type(tester, 'cl-usd-20', '3');
    expect(text(tester, 'cl-sum-usd'), 'Total compté : 110,00 \$');
    expect(text(tester, 'cl-gap-usd'), 'Écart : + 10,00 \$ (excédent)');
    // Cases vidées : retour à la saisie libre.
    await type(tester, 'cl-usd-50', '');
    await type(tester, 'cl-usd-20', '');
    expect(k('cl-total-usd'), findsOneWidget);
    expect(text(tester, 'cl-gap-usd'), 'Écart : − 99,00 \$ (manque)');
    await type(tester, 'cl-usd-100', '1');
    expect(text(tester, 'cl-gap-usd'), 'Écart : aucun');

    await openBills(tester, Currency.cdf);
    for (final d in denominations(Currency.cdf)) {
      expect(k('cl-cdf-$d'), findsOneWidget);
    }
    await type(tester, 'cl-cdf-20000', '1');
    await type(tester, 'cl-cdf-50', '3');
    expect(text(tester, 'cl-sum-cdf'), 'Total compté : 20 150 FC');

    await tapKey(tester, 'cl-save');
    await tapKey(tester, 'closure-confirm');
    final c = (await stored()).single;
    expect((c.countedUsdCents, c.countedCdfCents), (10000, 2015000));
    expect(c.billsUsd, {100: 1});
    expect(c.billsCdf, {20000: 1, 50: 3});
  });

  testWidgets('saisie manquante ou invalide : rien ne part', (tester) async {
    await open(tester);
    await tapKey(tester, 'cl-save');
    expect(find.textContaining('0 si la caisse est vide'), findsNWidgets(2));
    await type(tester, 'cl-total-usd', '-5');
    await type(tester, 'cl-total-cdf', '99999999999999');
    await tapKey(tester, 'cl-save');
    expect(find.textContaining('dépasse le maximum'), findsOneWidget);

    await openBills(tester, Currency.usd);
    await type(tester, 'cl-usd-5', '1,5');
    expect(find.textContaining('Nombre entier'), findsOneWidget);
    expect(text(tester, 'cl-sum-usd'), contains('corrigez'));
    await type(tester, 'cl-usd-5', '100001');
    expect(find.textContaining('Nombre entier'), findsOneWidget);
    await type(tester, 'cl-usd-5', '1');
    await openBills(tester, Currency.cdf);
    // 100 000 billets de 20 000 FC : chaque case est valable, pas le total.
    await type(tester, 'cl-cdf-20000', '100000');
    expect(text(tester, 'cl-sum-cdf'), contains('dépasse le maximum'));
    await tapKey(tester, 'cl-save');
    expect(find.byType(AlertDialog), findsNothing);
    expect(closures.submitted, 0);
  });

  testWidgets('une caisse vide se saisit par 0', (tester) async {
    await open(tester, book: _book(usd: 0, cdf: 0));
    await type(tester, 'cl-total-usd', '0');
    await type(tester, 'cl-total-cdf', '0,00');
    expect(text(tester, 'cl-gap-usd'), 'Écart : aucun');
    await tapKey(tester, 'cl-save');
    await tapKey(tester, 'closure-confirm');
    expect((await stored()).single.countedCdfCents, 0);
  });

  testWidgets('« Retour » garde la saisie, « Annuler » ferme', (tester) async {
    await open(tester);
    await type(tester, 'cl-total-usd', '95');
    await type(tester, 'cl-total-cdf', '1');
    await tapKey(tester, 'cl-save');
    await tapKey(tester, 'closure-back');
    expect(text(tester, 'cl-gap-usd'), 'Écart : − 5,00 \$ (manque)');
    await tapKey(tester, 'cl-cancel');
    expect(k('cl-save'), findsNothing);
    expect(closures.submitted, 0);
  });

  testWidgets('double appui : une seule question, une seule clôture', (
    tester,
  ) async {
    await open(tester);
    await type(tester, 'cl-total-usd', '95');
    await type(tester, 'cl-total-cdf', '1');
    final save = tester.getCenter(k('cl-save'));
    await tester.tapAt(save);
    await tester.tapAt(save);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    final confirm = tester.getCenter(k('closure-confirm'));
    await tester.tapAt(confirm);
    await tester.tapAt(confirm);
    await tester.pumpAndSettle();
    expect(closures.submitted, 1);
    expect(find.text('ouvrir'), findsOneWidget);
  });

  testWidgets('hors ligne : fermé sans attendre ; un refus tardif est dit', (
    tester,
  ) async {
    final reply = Completer<String>();
    closures.answer = () => reply.future;
    await open(tester);
    await type(tester, 'cl-total-usd', '95');
    await type(tester, 'cl-total-cdf', '1');
    await tapKey(tester, 'cl-save');
    await tapKey(tester, 'closure-confirm');
    expect(k('cl-save'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    reply.completeError(const OperationException('Clôture refusée : test.'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('comptés : clôture refusée : test.'),
      findsOneWidget,
    );
  });

  testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
    await open(
      tester,
      book: _book(
        name: 'Caisse des émissions du soir '.padRight(60, 'x'),
        usd: -maxAmountCents,
        cdf: maxAmountCents,
      ),
      size: const Size(360, 640),
      scale: 1.5,
    );
    await openBills(tester, Currency.usd);
    await type(tester, 'cl-usd-100', '100000');
    await type(tester, 'cl-total-cdf', '1');
    expect(tester.takeException(), isNull);
    for (final key in ['cl-save', 'cl-cancel']) {
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
    }
    await tapKey(tester, 'cl-save');
    expect(k('closure-confirm'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'closure-confirm');
    expect(closures.submitted, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byKey(const Key('cl-note')), 'Manque');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-keep')), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cl-note')), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('cl-note')), findsNothing);
  });
}
