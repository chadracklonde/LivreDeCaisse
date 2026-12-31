import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/settlement.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/payment_form.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _root = 'workspaces/$_ws';
final _now = DateTime(2026, 12, 21, 14, 30);

const _cai = Member(
  uid: 'cai',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.caissier,
  bookIds: ['b1', 'b2'],
);
const _dir = Member(
  uid: 'dir',
  displayName: 'Chef',
  email: 'chef@radio.cd',
  role: Role.directeur,
);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 0xFF1565C0,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

final _b1 = _book('b1', 'Caisse principale');
final _b2 = _book('b2', 'Studio');

/// Taux du jour : 1 USD = 2 845,50 FC.
ExchangeRate _rate([int x100 = 284550]) => ExchangeRate(
  id: 'r',
  rateX100: x100,
  at: DateTime.utc(2026, 12, 20),
  setByName: 'Dir',
  note: '',
);

class _Books extends BookRepository {
  _Books(super.db, super.audit);

  Stream<Loaded<List<Book>>> Function() answer = () =>
      Stream.value(Loaded([_b1]));

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) => answer();
}

class _Rates extends RateRepository {
  _Rates(super.db, super.audit);

  Stream<Loaded<ExchangeRate?>> Function() answer = () =>
      Stream.value(Loaded(_rate()));

  @override
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) => answer();
}

/// Facture de [totalCents], au nom de « Client ».
Document _invoice({int totalCents = 18000, Currency currency = Currency.usd}) =>
    doc(lines: [line(100, totalCents)], currency: currency);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late GatedFirestore db;
  late _Books books;
  late _Rates rates;
  late PaymentRepository payments;
  late List<DateTime?> nextDates;

  setUp(() async {
    db = GatedFirestore();
    final audit = AuditLog(db);
    final pending = PendingWrites();
    books = _Books(db, audit);
    rates = _Rates(db, audit);
    payments = PaymentRepository(
      db,
      pending,
      operations: OperationRepository(db, audit, pending: pending),
      verifications: VerificationRepository(db, audit, pending),
      now: () => _now,
    );
    nextDates = [];
    for (final b in [_b1, _b2]) {
      await db
          .doc('$_root/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a0'));
    }
  });

  /// Par défaut : facture de 180,00 $ dont 80,00 $ réglés.
  Future<void> openForm(
    WidgetTester tester, {
    Member me = _cai,
    Document? invoice,
    List<Payment>? paid,
    Size size = const Size(800, 1600),
    double scale = 1,
    bool settle = true,
    bool useDialog = false,
    Future<Settlement>? whenConfirmed,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final d = invoice ?? _invoice();
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPaymentForm(
                context,
                invoice: d,
                settlement: settlementOf(d, paid ?? [pay(amountCents: 8000)]),
                whenConfirmed: whenConfirmed,
                me: me,
                workspaceId: _ws,
                payments: payments,
                books: books,
                rates: rates,
                pickDate: useDialog
                    ? null
                    : (context, {required initial, required help}) async =>
                          nextDates.removeAt(0),
                now: () => _now,
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    // L'attente anime un indicateur sans fin.
    settle
        ? await tester.pumpAndSettle()
        : await tester.pump(const Duration(milliseconds: 400));
  }

  Finder k(String key) => find.byKey(Key(key));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Finder input(String key) =>
      find.descendant(of: k(key), matching: find.byType(EditableText));
  String value(WidgetTester tester, String key) =>
      tester.widget<EditableText>(input(key)).controller.text;
  String text(WidgetTester tester, String key) =>
      _plain(tester.widget<Text>(k(key)).data!);
  Future<void> enter(WidgetTester tester, String key, String text) async {
    await tester.enterText(input(key), text);
    await tester.pumpAndSettle();
  }

  bool selected(WidgetTester tester, String key) => tester
      .widget<ChoiceChip>(
        find.descendant(of: k(key), matching: find.byType(ChoiceChip)),
      )
      .selected;

  T? choice<T>(WidgetTester tester, String key) => tester
      .state<FormFieldState<T>>(
        find.descendant(
          of: k(key),
          matching: find.byType(DropdownButtonFormField<T>),
        ),
      )
      .value;

  bool canSave(WidgetTester tester) =>
      tester.widget<FilledButton>(k('pay-save')).onPressed != null;

  Future<void> pick(WidgetTester tester, String key, String label) async {
    await tapKey(tester, key);
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  /// Textes affichés contenant [part], espaces ordinaires.
  List<String> shown(WidgetTester tester, String part) => [
    for (final t in tester.widgetList<Text>(find.byType(Text)))
      if (_plain(t.data ?? '').contains(part)) _plain(t.data!),
  ];

  Future<List<Payment>> stored() async => [
    for (final d in (await db.collection('$_root/payments').get()).docs)
      Payment.fromMap(d.id, d.data()),
  ];

  testWidgets('ouverture : reste, devise de la facture, valeurs proposées', (
    tester,
  ) async {
    await openForm(tester);
    expect(find.text('Encaisser la facture 1/X/2026'), findsOneWidget);
    expect(text(tester, 'pay-remaining'), 'Reste à payer : 100,00 \$');
    expect(selected(tester, 'pay-currency-usd'), isTrue);
    expect(selected(tester, 'pay-currency-cdf'), isFalse);
    expect(value(tester, 'pay-amount'), '100');
    expect(choice<PaymentMethod>(tester, 'pay-method'), PaymentMethod.cash);
    expect(find.text('Espèces'), findsOneWidget);
    expect(find.text('21/12/2026'), findsOneWidget);
    expect(value(tester, 'pay-payer'), 'Client');
    expect(k('pay-credit'), findsNothing);
    expect(k('pay-rate'), findsNothing);
    expect(choice<String>(tester, 'pay-book'), 'b1');
  });

  group('paiements non confirmés', () {
    const notice =
        'Paiements non confirmés : le reste à payer est calculé d\'après cet '
        'appareil, et la facture peut avoir changé.';
    late Completer<Settlement> answer;

    /// Créé dans le test : son horloge fictive doit livrer la réponse.
    Future<void> openUnconfirmed(WidgetTester tester) {
      answer = Completer();
      return openForm(tester, whenConfirmed: answer.future);
    }

    /// 50,00 $ de plus que ce que l'appareil savait : reste 50,00 $.
    void confirm() =>
        answer.complete(settlementOf(_invoice(), [pay(amountCents: 13000)]));

    testWidgets('on le dit, et aucun montant n\'est proposé', (tester) async {
      await openUnconfirmed(tester);
      expect(text(tester, 'pay-unconfirmed'), notice);
      expect(text(tester, 'pay-remaining'), 'Reste à payer : 100,00 \$');
      expect(value(tester, 'pay-amount'), '');
      await tapKey(tester, 'pay-currency-cdf');
      expect(value(tester, 'pay-amount'), '');
      expect(value(tester, 'pay-credit'), '');
      await tapKey(tester, 'pay-save');
      expect(await stored(), isEmpty);
      await enter(tester, 'pay-amount', '142275');
      expect(value(tester, 'pay-credit'), '50');
      await tapKey(tester, 'pay-save');
      final p = (await stored()).single;
      expect((p.amountCents, p.creditCents), (14227500, 5000));
    });

    testWidgets('confirmés pendant la saisie : montant proposé', (
      tester,
    ) async {
      await openUnconfirmed(tester);
      confirm();
      await tester.pumpAndSettle();
      expect(k('pay-unconfirmed'), findsNothing);
      expect(text(tester, 'pay-remaining'), 'Reste à payer : 50,00 \$');
      expect(value(tester, 'pay-amount'), '50');
    });

    testWidgets('confirmés après la frappe : le montant saisi reste, et le '
        'trop-perçu suit le vrai reste', (tester) async {
      await openUnconfirmed(tester);
      await enter(tester, 'pay-amount', '80');
      confirm();
      await tester.pumpAndSettle();
      expect(value(tester, 'pay-amount'), '80');
      await tapKey(tester, 'pay-save');
      expect(shown(tester, 'Payé en trop de 30,00 \$'), hasLength(1));
    });

    for (final (name, paid, next) in [
      ('plus grand : redemandé', 13000, 'Payé en trop de 70,00 \$'),
      ('identique : une seule question', 8000, null),
      ('disparu : enregistré', 1000, null),
    ]) {
      testWidgets('confirmés pendant la question, excédent $name', (
        tester,
      ) async {
        await openUnconfirmed(tester);
        await enter(tester, 'pay-amount', '120');
        await tapKey(tester, 'pay-save');
        expect(shown(tester, 'Payé en trop de 20,00 \$'), hasLength(1));
        answer.complete(settlementOf(_invoice(), [pay(amountCents: paid)]));
        await tester.pumpAndSettle();
        await tapKey(tester, 'pay-excess-save');
        if (next != null) {
          expect(shown(tester, next), hasLength(1));
          expect(await stored(), isEmpty);
          await tapKey(tester, 'pay-excess-save');
        }
        expect(k('pay-excess-save'), findsNothing);
        expect((await stored()).single.amountCents, 12000);
      });
    }

    testWidgets('confirmés après la fermeture : sans effet', (tester) async {
      await openUnconfirmed(tester);
      await tapKey(tester, 'pay-cancel');
      confirm();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('déjà confirmés à l\'ouverture : ni avis, ni champ vide', (
      tester,
    ) async {
      await openForm(tester);
      expect(k('pay-unconfirmed'), findsNothing);
      expect(value(tester, 'pay-amount'), '100');
    });
  });

  testWidgets('facture en francs : la devise préchoisie est le franc', (
    tester,
  ) async {
    await openForm(
      tester,
      invoice: _invoice(currency: Currency.cdf),
      paid: const [],
    );
    expect(selected(tester, 'pay-currency-cdf'), isTrue);
    expect(value(tester, 'pay-amount'), '180');
  });

  testWidgets('plusieurs livres : aucun choix fait, l\'archivé est absent', (
    tester,
  ) async {
    books.answer = () =>
        Stream.value(Loaded([_b1, _b2, _book('b3', 'Vieux', archived: true)]));
    await openForm(tester);
    expect(choice<String>(tester, 'pay-book'), isNull);
    await tapKey(tester, 'pay-save');
    expect(find.text('Choisissez le livre.'), findsOneWidget);
    expect(await stored(), isEmpty);
    await tapKey(tester, 'pay-book');
    expect(find.text('Vieux'), findsNothing);
    await tester.tap(find.text('Studio').last);
    await tester.pumpAndSettle();
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.bookId, 'b2');
  });

  testWidgets('un second livre arrive : le premier n\'est plus préchoisi', (
    tester,
  ) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.answer = () => c.stream;
    await openForm(tester, settle: false);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(canSave(tester), isFalse);
    // Liste incomplète : un seul livre connu n'est pas « le seul livre ».
    c.add(Loaded([_b1], fromCache: true, incomplete: true));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
    c.add(Loaded([_b1, _b2]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    await pick(tester, 'pay-book', 'Studio');
    // Le livre choisi est archivé pendant la saisie : l'argent n'irait pas de
    // lui-même dans l'autre livre, il faut choisir de nouveau.
    c.add(Loaded([_b1, _book('b2', 'Studio', archived: true)]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    await tapKey(tester, 'pay-save');
    expect(find.text('Choisissez le livre.'), findsOneWidget);
    expect(await stored(), isEmpty);
    await pick(tester, 'pay-book', 'Caisse principale');
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.bookId, 'b1');
  });

  testWidgets('livre choisi disparu de la liste : rien ne le remplace', (
    tester,
  ) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded([_b1, _b2]));
    await tester.pumpAndSettle();
    await pick(tester, 'pay-book', 'Studio');
    // Accès retiré : le dépôt l'ôte sans dire que la liste est incomplète.
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    await tapKey(tester, 'pay-save');
    expect(await stored(), isEmpty);
  });

  testWidgets('aucun choix fait et un seul livre reste : il est préchoisi', (
    tester,
  ) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded([_b1, _b2]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
    // Un livre illisible est peut-être l'autre livre ouvert.
    c.add(Loaded([_b1], skipped: 1));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    // Hors ligne, le seul livre de cet appareil reste proposé.
    c.add(Loaded([_b1], fromCache: true));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
  });

  testWidgets('seul livre remplacé par un autre avant tout choix : à choisir', (
    tester,
  ) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
    c.add(Loaded([_b2]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    await tapKey(tester, 'pay-save');
    expect(find.text('Choisissez le livre.'), findsOneWidget);
    expect(await stored(), isEmpty);
    // Le premier revient : c'est lui que la personne a vu.
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
    c.add(Loaded([_b1, _b2]));
    await tester.pumpAndSettle();
    c.add(Loaded([_b2]));
    await tester.pumpAndSettle();
    expect(choice<String>(tester, 'pay-book'), isNull);
    await pick(tester, 'pay-book', 'Studio');
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.bookId, 'b2');
  });

  for (final (name, before, after, picked) in [
    ('le livre choisi vient de disparaître', [_b1, _b2], [_b1], true),
    ('le seul livre vient d\'être remplacé', [_b1], [_b2], false),
  ]) {
    testWidgets('« Enregistrer » avant que l\'écran suive : $name', (
      tester,
    ) async {
      final c = StreamController<Loaded<List<Book>>>();
      addTearDown(c.close);
      books.answer = () => c.stream;
      await openForm(tester, settle: false);
      c.add(Loaded(before));
      await tester.pumpAndSettle();
      if (picked) await pick(tester, 'pay-book', 'Studio');
      await tester.ensureVisible(k('pay-save'));
      await tester.pumpAndSettle();
      // La liste est reçue, mais aucune image n'a été redessinée.
      c.add(Loaded(after));
      await tester.idle();
      expect(choice<String>(tester, 'pay-book'), picked ? 'b2' : 'b1');
      await tester.tap(k('pay-save'));
      await tester.idle();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('Choisissez le livre.'), findsOneWidget);
      expect(await stored(), isEmpty);
    });
  }

  testWidgets('« Enregistrer » quand un second livre arrive : le livre affiché '
      'reçoit l\'argent', (tester) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded([_b1]));
    await tester.pumpAndSettle();
    await tester.ensureVisible(k('pay-save'));
    await tester.pumpAndSettle();
    c.add(Loaded([_b1, _b2]));
    await tester.idle();
    expect(choice<String>(tester, 'pay-book'), 'b1');
    await tester.tap(k('pay-save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect((await stored()).single.bookId, 'b1');
  });

  testWidgets('aucun livre ouvert, pas encore reçu, ou illisible', (
    tester,
  ) async {
    books.answer = () =>
        Stream.value(Loaded([_book('b1', 'Vieux', archived: true)]));
    await openForm(tester);
    expect(
      find.text('Aucun livre ne vous est ouvert pour encaisser.'),
      findsOneWidget,
    );
    expect(canSave(tester), isFalse);
    await tapKey(tester, 'pay-cancel');

    books.answer = () => Stream.value(const Loaded([], fromCache: true));
    await openForm(tester);
    expect(find.text(msgNotReceived), findsOneWidget);
    expect(canSave(tester), isFalse);
    await tapKey(tester, 'pay-cancel');

    for (final failure in [
      Stream.value(const Loaded(<Book>[], failed: {'b1'})),
      Stream<Loaded<List<Book>>>.error(StateError('boom')),
    ]) {
      books.answer = () => failure;
      await openForm(tester);
      expect(
        find.text('Impossible de charger les livres. Réessayez.'),
        findsOneWidget,
      );
      expect(canSave(tester), isFalse);
      await tapKey(tester, 'pay-cancel');
    }
  });

  testWidgets('en francs : montant proposé, imputation du reste exact', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'pay-currency-cdf');
    expect(value(tester, 'pay-amount'), '284550');
    expect(value(tester, 'pay-credit'), '100');
    expect(text(tester, 'pay-rate'), 'Taux effectif : 1 \$ = 2 845,50 FC');
    expect(k('pay-warning'), findsNothing);
    await tapKey(tester, 'pay-save');
    final p = (await stored()).single;
    expect((p.currency, p.amountCents), (Currency.cdf, 28455000));
    expect((p.creditCurrency, p.creditCents), (Currency.usd, 10000));
    expect(p.rateX100, 284550);
  });

  testWidgets('l\'imputation suit le montant jusqu\'à sa correction', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'pay-currency-cdf');
    await enter(tester, 'pay-amount', '142 275');
    expect(value(tester, 'pay-credit'), '50');
    await enter(tester, 'pay-amount', 'abc');
    expect(value(tester, 'pay-credit'), '');
    await enter(tester, 'pay-amount', '284550');
    await enter(tester, 'pay-credit', '90');
    // 284 550 / 90 = 3 161,666…
    expect(text(tester, 'pay-rate'), 'Taux effectif : 1 \$ = 3 161,67 FC');
    expect(shown(tester, 'Taux différent'), [
      'Taux différent du taux du jour (2 845,50 FC)',
    ]);
    await enter(tester, 'pay-amount', '142275');
    expect(value(tester, 'pay-credit'), '90');
    // Changer de devise oublie la correction.
    await tapKey(tester, 'pay-currency-usd');
    await tapKey(tester, 'pay-currency-cdf');
    expect(value(tester, 'pay-credit'), '50');
    await enter(tester, 'pay-credit', '90');
    await enter(tester, 'pay-amount', '284550');
    // L'avertissement ne bloque pas.
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.creditCents, 9000);
  });

  testWidgets('changer de devise garde un montant saisi à la main', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, 'pay-amount', '50000');
    await tapKey(tester, 'pay-currency-cdf');
    expect(value(tester, 'pay-amount'), '50000');
    expect(value(tester, 'pay-credit'), '17,57');
    // Effacé : le montant est de nouveau proposé.
    await enter(tester, 'pay-amount', '');
    await tapKey(tester, 'pay-currency-usd');
    expect(value(tester, 'pay-amount'), '100');
    expect(k('pay-credit'), findsNothing);
  });

  testWidgets('un nouveau taux recalcule ce qui n\'a pas été saisi', (
    tester,
  ) async {
    final c = StreamController<Loaded<ExchangeRate?>>();
    addTearDown(c.close);
    rates.answer = () => c.stream;
    await openForm(tester, settle: false);
    expect(canSave(tester), isFalse);
    c.add(Loaded(_rate()));
    await tester.pumpAndSettle();
    await tapKey(tester, 'pay-currency-cdf');
    c.add(Loaded(_rate(280000)));
    await tester.pumpAndSettle();
    expect(value(tester, 'pay-amount'), '280000');
    expect(value(tester, 'pay-credit'), '100');
    await enter(tester, 'pay-amount', '140000');
    c.add(Loaded(_rate(200000)));
    await tester.pumpAndSettle();
    expect(value(tester, 'pay-amount'), '140000');
    expect(value(tester, 'pay-credit'), '70');
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.rateX100, 200000);
  });

  testWidgets('un montant effacé ne revient pas avec le taux', (tester) async {
    final c = StreamController<Loaded<ExchangeRate?>>();
    addTearDown(c.close);
    rates.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded(_rate(), fromCache: true));
    await tester.pumpAndSettle();
    await tapKey(tester, 'pay-currency-cdf');
    await enter(tester, 'pay-amount', '');
    // Le serveur confirme le même taux, puis en envoie un autre.
    for (final rate in [_rate(), _rate(280000)]) {
      c.add(Loaded(rate));
      await tester.pumpAndSettle();
      expect(value(tester, 'pay-amount'), '');
      expect(value(tester, 'pay-credit'), '');
    }
    // Changer de devise le propose de nouveau, et il suit alors le taux.
    await tapKey(tester, 'pay-currency-usd');
    expect(value(tester, 'pay-amount'), '100');
    await tapKey(tester, 'pay-currency-cdf');
    expect(value(tester, 'pay-amount'), '280000');
    c.add(Loaded(_rate()));
    await tester.pumpAndSettle();
    expect(value(tester, 'pay-amount'), '284550');
  });

  testWidgets('le même taux reçu de nouveau ne réécrit aucun champ', (
    tester,
  ) async {
    final c = StreamController<Loaded<ExchangeRate?>>();
    addTearDown(c.close);
    rates.answer = () => c.stream;
    await openForm(tester, settle: false);
    c.add(Loaded(_rate(), fromCache: true));
    await tester.pumpAndSettle();
    await tapKey(tester, 'pay-currency-cdf');
    var writes = 0;
    for (final key in ['pay-amount', 'pay-credit']) {
      final field = tester.widget<EditableText>(input(key)).controller;
      // Réécrire le texte déplacerait le curseur.
      field.selection = const TextSelection.collapsed(offset: 1);
      field.addListener(() => writes++);
    }
    c.add(Loaded(_rate()));
    await tester.pumpAndSettle();
    expect(writes, 0);
  });

  testWidgets('facture en francs payée en dollars', (tester) async {
    await openForm(
      tester,
      invoice: _invoice(totalCents: 28455000, currency: Currency.cdf),
      paid: const [],
    );
    await tapKey(tester, 'pay-currency-usd');
    expect(value(tester, 'pay-amount'), '100');
    expect(value(tester, 'pay-credit'), '284550');
    await enter(tester, 'pay-amount', '50');
    expect(value(tester, 'pay-credit'), '142275');
    expect(text(tester, 'pay-rate'), 'Taux effectif : 1 \$ = 2 845,50 FC');
    await enter(tester, 'pay-credit', '140000');
    expect(text(tester, 'pay-rate'), 'Taux effectif : 1 \$ = 2 800 FC');
    expect(k('pay-warning'), findsNothing); // Moins de 5 %.
    await tapKey(tester, 'pay-save');
    final p = (await stored()).single;
    expect((p.currency, p.amountCents), (Currency.usd, 5000));
    expect((p.creditCurrency, p.creditCents), (Currency.cdf, 14000000));
    expect(p.rateX100, 284550);
  });

  testWidgets('montant trop petit pour la devise de la facture', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'pay-currency-cdf');
    await enter(tester, 'pay-amount', '14,22');
    await tapKey(tester, 'pay-save');
    expect(
      find.text('Ce montant est trop petit pour cette facture.'),
      findsOneWidget,
    );
    // Une seule erreur : l'imputation vide n'en ajoute pas.
    expect(find.text('Saisissez le montant.'), findsNothing);
    // Imputer un centime à la main n'y change rien.
    await enter(tester, 'pay-credit', '0,01');
    await tapKey(tester, 'pay-save');
    expect(await stored(), isEmpty);
    // 14,23 FC valent un centime.
    await enter(tester, 'pay-amount', '14,23');
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.creditCents, 1);
  });

  testWidgets('montants invalides et trop grands : refusés', (tester) async {
    await openForm(tester);
    await enter(tester, 'pay-amount', '');
    await tapKey(tester, 'pay-save');
    expect(find.text('Saisissez le montant.'), findsOneWidget);
    await enter(tester, 'pay-amount', '0');
    await tapKey(tester, 'pay-save');
    expect(find.text('Le montant doit être supérieur à zéro.'), findsOneWidget);
    await tapKey(tester, 'pay-currency-cdf');
    await enter(tester, 'pay-amount', '1000');
    await enter(tester, 'pay-credit', '');
    await tapKey(tester, 'pay-save');
    expect(find.text('Saisissez le montant.'), findsOneWidget);
    expect(await stored(), isEmpty);
    await tapKey(tester, 'pay-cancel');

    // Le montant proposé pour solder dépasse lui-même le maximum.
    await openForm(
      tester,
      invoice: _invoice(totalCents: maxAmountCents),
      paid: const [],
    );
    await tapKey(tester, 'pay-currency-cdf');
    await tapKey(tester, 'pay-save');
    expect(find.textContaining('dépasse le maximum autorisé'), findsOneWidget);
    expect(await stored(), isEmpty);
  });

  testWidgets('trop-perçu : « Corriger » garde la saisie, puis accepté', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, 'pay-amount', '120');
    await tapKey(tester, 'pay-save');
    expect(shown(tester, 'Payé en trop'), [
      'Payé en trop de 20,00 \$ : le Directeur ou le Chargé des finances devra '
          "l'examiner.",
    ]);
    await tester.tap(find.text('Corriger'));
    await tester.pumpAndSettle();
    expect(value(tester, 'pay-amount'), '120');
    expect(await stored(), isEmpty);
    await tapKey(tester, 'pay-save');
    await tester.tap(find.text('Enregistrer quand même'));
    await tester.pumpAndSettle();
    expect(k('pay-save'), findsNothing);
    expect((await stored()).single.amountCents, 12000);
  });

  testWidgets('facture déjà payée : montant vide, excédent total annoncé', (
    tester,
  ) async {
    await openForm(tester, paid: [pay(amountCents: 19000)]);
    expect(value(tester, 'pay-amount'), '');
    expect(text(tester, 'pay-remaining'), 'Reste à payer : 0,00 \$');
    await tapKey(tester, 'pay-currency-cdf');
    expect(value(tester, 'pay-amount'), '');
    await tapKey(tester, 'pay-currency-usd');
    await enter(tester, 'pay-amount', '5');
    await tapKey(tester, 'pay-save');
    // 190 $ déjà encaissés sur 180 $, et 5 $ de plus.
    expect(shown(tester, 'Payé en trop de 15,00 \$'), hasLength(1));
  });

  testWidgets('sans taux du jour, rien ne s\'enregistre', (tester) async {
    Future<void> expectBlocked(Member me, String message) async {
      await openForm(tester, me: me);
      expect(find.text(message), findsOneWidget);
      expect(k('pay-amount'), findsNothing);
      expect(canSave(tester), isFalse);
      await tapKey(tester, 'pay-cancel');
    }

    rates.answer = () => Stream.value(const Loaded(null));
    await expectBlocked(
      _dir,
      "Fixez d'abord le taux du jour : sans lui, aucun paiement ne "
      "s'enregistre.",
    );
    await expectBlocked(
      _cai,
      "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé des "
      'finances de le fixer.',
    );
    rates.answer = () => Stream.value(const Loaded(null, fromCache: true));
    await expectBlocked(_cai, msgRateNotReceived);
    rates.answer = () => Stream.error(StateError('boom'));
    await expectBlocked(_cai, 'Taux du jour indisponible.');
  });

  testWidgets('date : demain accepté, après-demain refusé', (tester) async {
    await openForm(tester);
    nextDates = [DateTime(2026, 12, 23)];
    await tapKey(tester, 'pay-date');
    expect(find.text('La date ne peut pas dépasser demain.'), findsOneWidget);
    await tapKey(tester, 'pay-save');
    expect(await stored(), isEmpty);
    nextDates = [DateTime(2026, 12, 22, 23)];
    await tapKey(tester, 'pay-date');
    expect(find.text('La date ne peut pas dépasser demain.'), findsNothing);
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.dateMs, day(2026, 12, 22));
  });

  testWidgets('sans sélecteur fourni, le calendrier s\'ouvre', (tester) async {
    await openForm(tester, useDialog: true);
    await tapKey(tester, 'pay-date');
    expect(find.byType(DatePickerDialog), findsOneWidget);
  });

  testWidgets('enregistre tous les champs et le solde du livre', (
    tester,
  ) async {
    await openForm(tester);
    await pick(tester, 'pay-method', 'Mobile money');
    await enter(tester, 'pay-payer', '  Jean ');
    await enter(tester, 'pay-note', ' Reçu 12 ');
    await tapKey(tester, 'pay-save');
    final p = (await stored()).single;
    expect((p.docId, p.docNumber, p.bookId), ('d1', '1/X/2026', 'b1'));
    expect(
      (p.method, p.payer, p.note),
      (PaymentMethod.mobileMoney, 'Jean', 'Reçu 12'),
    );
    expect((p.amountCents, p.creditCents), (10000, 10000));
    expect(p.dateMs, day(2026, 12, 21));
    expect(p.createdByUid, 'cai');
    final book = (await db.doc('$_root/books/b1').get()).data()!;
    expect(book['balanceUsdCents'], 10000);
  });

  testWidgets('payeur et note trop longs : refusés', (tester) async {
    await openForm(tester);
    for (final (key, max) in [('pay-payer', 120), ('pay-note', 500)]) {
      // La frappe est limitée par le champ ; sans elle (saisie composée d'un
      // clavier), c'est le contrôle qui refuse.
      final typed = tester.widget<EditableText>(input(key)).controller;
      typed.text = 'x' * (max + 1);
      await tapKey(tester, 'pay-save');
      expect(
        find.textContaining('ne peut pas dépasser $max caractères'),
        findsOneWidget,
      );
      expect(await stored(), isEmpty);
      await enter(tester, key, 'x' * (max + 10));
      expect(value(tester, key), hasLength(max));
    }
    await tapKey(tester, 'pay-save');
    expect((await stored()).single.payer, hasLength(120));
  });

  testWidgets('un double appui n\'enregistre qu\'une fois', (tester) async {
    /// Deux appuis avant la moindre image. Un geste simulé ne suffit pas : le
    /// navigateur avale le second dès qu'une page se ferme.
    Future<void> pressTwice(String key) async {
      final press = tester.widget<ButtonStyleButton>(k(key)).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await openForm(tester);
    await pressTwice('pay-save');
    expect(await stored(), hasLength(1));
    expect(find.text('ouvrir'), findsOneWidget);

    // Même chose quand la question du trop-perçu s'ouvre.
    await openForm(tester);
    await enter(tester, 'pay-amount', '120');
    await pressTwice('pay-save');
    expect(find.text('Enregistrer quand même'), findsOneWidget);
    await pressTwice('pay-excess-save');
    expect(k('pay-save'), findsNothing);
    expect(await stored(), hasLength(2));
    expect(find.text('ouvrir'), findsOneWidget);
  });

  testWidgets('hors ligne : la feuille se ferme et l\'envoi est confirmé', (
    tester,
  ) async {
    final gate = db.gate = Completer<void>();
    await openForm(tester);
    await tapKey(tester, 'pay-save');
    expect(k('pay-save'), findsNothing);
    expect(await stored(), isEmpty); // Le serveur n'a pas répondu.
    expect(shown(tester, 'enregistré dans'), [
      'Paiement de 100,00 \$ enregistré dans « Caisse principale ».',
    ]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(await stored(), hasLength(1));
  });

  testWidgets('refus : le message du dépôt, sans confirmation', (tester) async {
    await db
        .doc('$_root/documents/d1')
        .set(_invoice().copyWith(status: DocStatus.cancelled).toMap());
    await openForm(tester);
    await tapKey(tester, 'pay-save');
    expect(await stored(), isEmpty);
    expect(shown(tester, 'enregistré dans'), isEmpty);
    expect(shown(tester, 'Paiement de'), [
      'Paiement de 100,00 \$ sur la facture 1/X/2026 : cette facture est '
          "annulée : elle ne reçoit plus de paiement. L'opération n'a pas été "
          'enregistrée.',
    ]);
  });

  testWidgets('annuler n\'enregistre rien', (tester) async {
    await openForm(tester);
    // Deux appuis de suite ne ferment que la feuille.
    final cancel = tester.widget<TextButton>(k('pay-cancel')).onPressed!;
    cancel();
    cancel();
    await tester.pumpAndSettle();
    expect(k('pay-save'), findsNothing);
    expect(find.text('ouvrir'), findsOneWidget);
    expect(await stored(), isEmpty);
  });

  testWidgets('360×640, texte à 200 % : aucun débordement, cibles de 48 dp', (
    tester,
  ) async {
    books.answer = () =>
        Stream.value(Loaded([_book('b1', 'Caisse principale ' * 5), _b2]));
    await openForm(tester, size: const Size(360, 640), scale: 2);
    await tapKey(tester, 'pay-currency-cdf');
    await enter(tester, 'pay-credit', '90');
    expect(k('pay-warning'), findsOneWidget);
    await enter(tester, 'pay-note', 'x' * 500);
    nextDates = [DateTime(2026, 12, 25)];
    await tapKey(tester, 'pay-date');
    await enter(tester, 'pay-amount', '1000000000000');
    await tapKey(tester, 'pay-save'); // Toutes les erreurs à la fois.
    expect(tester.takeException(), isNull);
    for (final key in [
      'pay-book',
      'pay-currency-usd',
      'pay-currency-cdf',
      'pay-method',
      'pay-date',
      'pay-save',
      'pay-cancel',
    ]) {
      final s = tester.getSize(k(key));
      expect(s.height, greaterThanOrEqualTo(48), reason: key);
      expect(s.width, greaterThanOrEqualTo(48), reason: key);
    }
    await pick(tester, 'pay-book', 'Studio');
    nextDates = [DateTime(2026, 12, 21)];
    await tapKey(tester, 'pay-date');
    await enter(tester, 'pay-amount', '300000');
    await enter(tester, 'pay-credit', '120');
    await tapKey(tester, 'pay-save');
    expect(find.text('Enregistrer quand même'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('pay-amount')), '80');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-keep')), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pay-amount')), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pay-amount')), findsNothing);
  });
}
