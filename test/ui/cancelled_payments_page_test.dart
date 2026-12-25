import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/seen_cancellations.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/ui/cancelled_payments_page.dart';

import '../domain/payment_fixtures.dart';
import '../helpers/flaky_prefs.dart';

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

Book _book(String id, String name) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026),
);

void main() {
  late ValueNotifier<Loaded<List<Payment>>?> cancelled;
  late SeenCancellations seen;
  late FlakyPrefs prefs;
  late List<String> opened;
  late Stream<Loaded<List<Book>>> books;

  /// Heure du serveur, dite à l'heure de l'appareil.
  final stamp = DateTime(2026, 12, 22, 14, 5);

  setUp(() {
    cancelled = ValueNotifier(null);
    prefs = FlakyPrefs();
    seen = SeenCancellations(
      uid: 'dir',
      workspaceId: 'w1',
      prefs: () async => prefs,
    );
    opened = [];
    books = Stream.value(Loaded([_book('b1', 'Studio')]));
  });

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 1600),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: CancelledPaymentsPage(
          cancelled: cancelled,
          seen: seen,
          books: () => books,
          onOpenInvoice: opened.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder row(String id) => find.byKey(Key('cancelled-$id'));

  String textOf(WidgetTester tester, String id) => _plain(
    [
      for (final t in tester.widgetList<Text>(
        find.descendant(of: row(id), matching: find.byType(Text)),
      ))
        t.data!,
    ].join(' | '),
  );

  Payment gone(
    String id, {
    String book = 'b1',
    bool interim = false,
    DateTime? at,
    DateTime? device,
  }) => pay(
    id: id,
    docNumber: '145/DR/2026',
    bookId: book,
    cancelled: true,
    cancelReason: 'Billet refusé',
    cancelledByName: 'Bob',
    cancelledAsInterim: interim,
    cancelStampedAt: at ?? stamp,
    cancelledAtMs: (device ?? stamp).millisecondsSinceEpoch,
  );

  testWidgets('chaque ligne dit qui, quand, combien, la facture, le motif et '
      'le livre', (tester) async {
    cancelled.value = Loaded([gone('a', interim: true), gone('b', book: 'b2')]);
    await pump(tester);
    final a = textOf(tester, 'a');
    for (final part in [
      'Bob (intérim)',
      '22/12/2026 à 14:05',
      '50,00 \$',
      '145/DR/2026',
      'Billet refusé',
      'Studio',
    ]) {
      expect(a, contains(part));
    }
    expect(a, isNot(contains('appareil')));
    final b = textOf(tester, 'b');
    expect(b, contains('Autre livre'));
    expect(b, isNot(contains('intérim')));
    await tester.tap(row('a'));
    expect(opened, ['d1']);
  });

  testWidgets('300 annulations reçues : la liste ne se dit pas complète', (
    tester,
  ) async {
    const note =
        'Les 300 plus récentes ; les autres sont sur la fiche de chaque facture.';
    cancelled.value = Loaded([for (var i = 0; i < 299; i++) gone('$i')]);
    await pump(tester);
    expect(find.text(note), findsNothing);
    cancelled.value = Loaded([for (var i = 0; i < 300; i++) gone('$i')]);
    await tester.pumpAndSettle();
    expect(find.text(note), findsOneWidget);
    expect(seen.ids, hasLength(300));
    // Une illisible occupe aussi une des 300 places.
    cancelled.value = Loaded([
      for (var i = 0; i < 299; i++) gone('$i'),
    ], skipped: 1);
    await tester.pumpAndSettle();
    expect(find.text(note), findsOneWidget);
  });

  testWidgets('horloge reculée : l\'heure du serveur d\'abord, celle de '
      'l\'appareil ensuite', (tester) async {
    cancelled.value = Loaded([gone('a', device: DateTime(2026, 11, 1, 8, 30))]);
    await pump(tester);
    final a = textOf(tester, 'a');
    expect(a, contains('le 22/12/2026 à 14:05'));
    expect(a, contains("Date de l'appareil : 01/11/2026 à 08:30"));
  });

  testWidgets('pas encore envoyée : la date est celle de l\'appareil', (
    tester,
  ) async {
    final map = gone('a').toMap()..['cancelStampedAt'] = null;
    cancelled.value = Loaded([Payment.fromMap('a', map)]);
    await pump(tester);
    expect(
      textOf(tester, 'a'),
      contains("22/12/2026 à 14:05 (date de l'appareil, pas encore envoyée)"),
    );
  });

  testWidgets('livres pas encore reçus : ne dit pas « Autre livre »', (
    tester,
  ) async {
    books = Stream.value(const Loaded([], fromCache: true));
    cancelled.value = Loaded([gone('a')]);
    await pump(tester);
    expect(textOf(tester, 'a'), contains('Livre non chargé'));
    expect(textOf(tester, 'a'), isNot(contains('Autre livre')));
  });

  testWidgets('ouvrir marque vues les lignes affichées, et celles qui arrivent '
      'ensuite', (tester) async {
    await seen.markSeen(['vieille'], keep: ['vieille']);
    cancelled.value = Loaded([gone('a')]);
    await pump(tester);
    expect(seen.isSeen('a'), isTrue);
    expect(seen.isSeen('vieille'), isFalse, reason: 'hors de la fenêtre');
    // Ce qui est nouveau reste signalé tant que la page est ouverte.
    expect(textOf(tester, 'a'), contains('Nouveau'));
    cancelled.value = Loaded([gone('b'), gone('a')]);
    await tester.pumpAndSettle();
    expect(seen.isSeen('b'), isTrue);
  });

  testWidgets('liste du cache : ce qui était vu n\'est pas oublié', (
    tester,
  ) async {
    await seen.markSeen(['autre'], keep: ['autre']);
    cancelled.value = Loaded([gone('a')], fromCache: true);
    await pump(tester);
    expect((seen.isSeen('a'), seen.isSeen('autre')), (true, true));
  });

  testWidgets('page recouverte : une annulation reçue reste à voir jusqu\'au '
      'retour', (tester) async {
    cancelled.value = Loaded([gone('a')]);
    await pump(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('F'))),
    );
    await tester.pumpAndSettle();
    cancelled.value = Loaded([gone('b'), gone('a')]);
    await tester.pumpAndSettle();
    expect(seen.isSeen('b'), isFalse);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(seen.isSeen('b'), isTrue);
  });

  testWidgets('vide, inconnue, illisibles', (tester) async {
    const none = 'Aucun paiement annulé depuis 30 jours.';
    await pump(tester);
    expect(find.text(none), findsNothing);
    expect(find.byKey(const Key('cancelled-not-loaded')), findsOneWidget);
    cancelled.value = const Loaded([], fromCache: true);
    await tester.pumpAndSettle();
    expect(find.text(none), findsNothing);
    cancelled.value = const Loaded([], skipped: 2);
    await tester.pumpAndSettle();
    expect(find.text(none), findsNothing);
    expect(find.byKey(const Key('cancelled-skipped')), findsOneWidget);
    cancelled.value = const Loaded([]);
    await tester.pumpAndSettle();
    expect(find.text(none), findsOneWidget);
  });

  testWidgets('360 px, texte à 200 % : aucun débordement', (tester) async {
    books = Stream.value(
      Loaded([_book('b1', 'Caisse principale de la radio de Kindu')]),
    );
    cancelled.value = Loaded([
      Payment.fromMap('a', {
        ...gone('a', interim: true).toMap(),
        'cancelReason': 'Un motif très long, répété. ' * 7,
        'cancelledByName': 'Un nom vraiment très long pour un seul téléphone',
        'amountCents': maxAmountCents,
        'cancelledAtMs': 0,
      }),
    ], fromCache: true);
    await pump(tester, size: const Size(360, 640), scale: 2);
    expect(tester.takeException(), isNull);
  });
}
