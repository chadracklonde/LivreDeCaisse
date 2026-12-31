import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/exchange_form.dart';

const _ws = 'w1';
final _today = DateTime(2026, 12, 21, 14, 30);

const _cai = Member(
  uid: 'cai',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.caissier,
  bookIds: ['b1'],
);
const _dir = Member(
  uid: 'dir',
  displayName: 'Chef',
  email: 'chef@radio.cd',
  role: Role.directeur,
);

final _book = Book(
  id: 'b1',
  name: 'Caisse principale',
  type: BookType.caisseBanque,
  color: 0xFF1565C0,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

/// Taux du jour : 1 USD = 2 800 FC.
ExchangeRate _rate([int x100 = 280000]) => ExchangeRate(
  id: 'r',
  rateX100: x100,
  at: DateTime.utc(2026, 12, 20),
  setByName: 'Dir',
  note: '',
);

class _Call {
  _Call(this.values);
  final Map<Symbol, Object?> values;
}

/// Dépôt qui enregistre les appels ; `result` simule la réponse du serveur.
class _RecordingOps extends OperationRepository {
  _RecordingOps(super.db, super.audit);

  final calls = <_Call>[];

  /// Le lot est remis aussitôt à Firestore.
  bool handsOver = true;
  Future<void> Function() result = () => Completer<void>().future;

  @override
  Future<String> recordExchange(
    String ws,
    Member by, {
    required String bookId,
    required Currency from,
    required int fromAmountCents,
    required Currency to,
    required int toAmountCents,
    required int rateX100,
    required DateTime date,
    String note = '',
    String? bookName,
    void Function()? onSent,
  }) async {
    if (handsOver) onSent?.call();
    calls.add(
      _Call({
        #ws: ws,
        #by: by.uid,
        #bookId: bookId,
        #bookName: bookName,
        #from: from,
        #fromAmount: fromAmountCents,
        #to: to,
        #toAmount: toAmountCents,
        #rate: rateX100,
        #date: date,
        #note: note,
      }),
    );
    await result();
    return 'new';
  }
}

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late FakeFirebaseFirestore db;
  late _RecordingOps ops;
  late List<DateTime?> nextDates;

  setUp(() {
    db = FakeFirebaseFirestore();
    ops = _RecordingOps(db, AuditLog(db));
    nextDates = [];
  });

  Future<void> openForm(
    WidgetTester tester, {
    Member me = _cai,
    Future<ExchangeRate?>? rate,
    OperationRepository? repository,
    Size size = const Size(800, 1400),
    double scale = 1,
    bool settle = true,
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
              onPressed: () => showExchangeForm(
                context,
                book: _book,
                me: me,
                workspaceId: _ws,
                operations: repository ?? ops,
                currentRate: rate ?? Future.value(_rate()),
                pickDate: (context, {required initial, required help}) async =>
                    nextDates.removeAt(0),
                now: () => _today,
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    // L'attente du taux anime un indicateur sans fin.
    settle
        ? await tester.pumpAndSettle()
        : await tester.pump(const Duration(milliseconds: 100));
  }

  Finder k(String key) => find.byKey(Key(key));
  String text(WidgetTester tester, String key) =>
      _plain(tester.widget<Text>(k(key)).data!);

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, String from, String to) async {
    await tester.enterText(k('ex-from-amount'), from);
    await tester.enterText(k('ex-to-amount'), to);
    await tester.pumpAndSettle();
  }

  InputDecoration decoration(WidgetTester tester, String key) => tester
      .widget<TextField>(
        find.descendant(of: k(key), matching: find.byType(TextField)),
      )
      .decoration!;

  const warning = 'Taux différent du taux du jour (2 800 FC)';

  /// Texte de l'avertissement affiché, ou `null`.
  String? shownWarning(WidgetTester tester) {
    final finder = find.descendant(
      of: k('ex-warning'),
      matching: find.byType(Text),
    );
    return finder.evaluate().isEmpty
        ? null
        : _plain(tester.widget<Text>(finder).data!);
  }

  testWidgets('deux montants avec leur devise, francs au départ (R19)', (
    tester,
  ) async {
    await openForm(tester);
    expect(find.text('Change USD ↔ CDF'), findsOneWidget);
    expect(find.text('Caisse principale'), findsOneWidget);
    expect(text(tester, 'ex-day-rate'), 'Taux du jour : 1 \$ = 2 800 FC');
    expect(decoration(tester, 'ex-from-amount').labelText, contains('CDF'));
    expect(decoration(tester, 'ex-from-amount').suffixText, 'FC');
    expect(decoration(tester, 'ex-to-amount').labelText, contains('USD'));
    expect(decoration(tester, 'ex-to-amount').suffixText, '\$');
    expect(text(tester, 'ex-rate'), contains('saisissez les deux montants'));
    expect(k('ex-warning'), findsNothing);
    expect(find.text('Inverser'), findsOneWidget);
  });

  testWidgets('taux effectif : 28 000 FC contre 10 \$ = 1 \$ = 2 800 FC', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, '28 000', '10');
    expect(text(tester, 'ex-rate'), 'Taux effectif : 1 \$ = 2 800 FC');
    await enter(tester, '28 000', '9,5');
    // 28 000 / 9,50 = 2 947,368… → 2 947,37 (calcul exact, arrondi au centime)
    expect(text(tester, 'ex-rate'), 'Taux effectif : 1 \$ = 2 947,37 FC');
    // Un montant invalide, nul ou vide n'a pas de taux.
    for (final bad in ['', '0', 'abc', '1,234']) {
      await enter(tester, '28 000', bad);
      expect(text(tester, 'ex-rate'), contains('saisissez'), reason: bad);
    }
  });

  testWidgets('« Inverser » : les devises et leurs montants changent de côté', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, '28 000', '10');
    await tapKey(tester, 'ex-swap');
    expect(decoration(tester, 'ex-from-amount').suffixText, '\$');
    expect(decoration(tester, 'ex-from-amount').labelText, contains('USD'));
    expect(decoration(tester, 'ex-to-amount').suffixText, 'FC');
    expect(
      tester
          .widget<TextFormField>(
            find.descendant(
              of: k('ex-from-amount'),
              matching: find.byType(TextFormField),
            ),
          )
          .controller!
          .text,
      '10',
    );
    expect(text(tester, 'ex-rate'), 'Taux effectif : 1 \$ = 2 800 FC');
    await tapKey(tester, 'ex-swap');
    expect(decoration(tester, 'ex-from-amount').suffixText, 'FC');
  });

  testWidgets('écart de plus de 5 % : avertit sans bloquer, puis disparaît', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, '28 000', '10');
    expect(k('ex-warning'), findsNothing);
    // 2 947,37 FC : +5,3 %.
    await enter(tester, '28 000', '9,5');
    expect(shownWarning(tester), warning);
    // Pile 5 % (2 940 FC) : pas d'avertissement.
    await enter(tester, '29 400', '10');
    expect(k('ex-warning'), findsNothing);
    // Dans l'autre sens : 2 600 FC = −7,1 %.
    await enter(tester, '26 000', '10');
    expect(shownWarning(tester), warning);
    // L'avertissement ne bloque pas l'enregistrement.
    await tapKey(tester, 'ex-save');
    expect(ops.calls, hasLength(1));
    expect(ops.calls.single.values[#fromAmount], 2600000);
  });

  testWidgets('sans taux du jour : message habituel, aucun enregistrement', (
    tester,
  ) async {
    await openForm(tester, me: _dir, rate: Future.value(null));
    expect(
      find.text(
        "Fixez d'abord le taux du jour : sans lui, aucun change ne "
        "s'enregistre.",
      ),
      findsOneWidget,
    );
    expect(k('ex-from-amount'), findsNothing);
    expect(tester.widget<FilledButton>(k('ex-save')).onPressed, isNull);
    await tester.tap(k('ex-save'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(ops.calls, isEmpty);
    await tapKey(tester, 'ex-cancel');
    expect(k('ex-save'), findsNothing);

    await openForm(tester, rate: Future.value(null));
    expect(
      find.text(
        "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé "
        'des finances de le fixer.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(k('ex-save')).onPressed, isNull);
  });

  testWidgets('taux en attente puis reçu, ou en erreur', (tester) async {
    final answer = Completer<ExchangeRate?>();
    await openForm(tester, rate: answer.future, settle: false);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<FilledButton>(k('ex-save')).onPressed, isNull);
    answer.complete(_rate());
    await tester.pumpAndSettle();
    expect(k('ex-from-amount'), findsOneWidget);
    expect(tester.widget<FilledButton>(k('ex-save')).onPressed, isNotNull);
    await tapKey(tester, 'ex-cancel');

    final failing = Completer<ExchangeRate?>();
    await openForm(tester, rate: failing.future, settle: false);
    failing.completeError(StateError('boom'));
    await tester.pumpAndSettle();
    expect(find.text('Taux du jour indisponible.'), findsOneWidget);
    expect(tester.widget<FilledButton>(k('ex-save')).onPressed, isNull);
  });

  testWidgets('montants obligatoires et valides', (tester) async {
    await openForm(tester);
    await tapKey(tester, 'ex-save');
    expect(find.text('Saisissez le montant.'), findsNWidgets(2));
    expect(ops.calls, isEmpty);
    await enter(tester, '0', '-3');
    await tapKey(tester, 'ex-save');
    expect(
      find.text('Le montant doit être supérieur à zéro.'),
      findsNWidgets(2),
    );
    await enter(tester, '12,345', 'x');
    await tapKey(tester, 'ex-save');
    expect(find.text('Deux décimales au maximum.'), findsOneWidget);
    await enter(tester, '1 000 000 000 000', '10');
    await tapKey(tester, 'ex-save');
    expect(find.textContaining('dépasse le maximum'), findsOneWidget);
    expect(ops.calls, isEmpty);
    expect(k('ex-save'), findsOneWidget);
  });

  testWidgets('inverser efface les erreurs calculées pour l\'autre devise', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'ex-save');
    expect(find.text('Saisissez le montant.'), findsNWidgets(2));
    await tapKey(tester, 'ex-swap');
    expect(find.text('Saisissez le montant.'), findsNothing);
  });

  testWidgets('enregistre : appel exact, confirmation avec les deux montants', (
    tester,
  ) async {
    await openForm(tester);
    await enter(tester, '28 000', '10');
    await tester.enterText(k('ex-note'), '  Remise à la banque ');
    await tapKey(tester, 'ex-save');
    expect(k('ex-save'), findsNothing);
    final c = ops.calls.single.values;
    expect(c[#ws], _ws);
    expect(c[#by], 'cai');
    expect((c[#bookId], c[#bookName]), ('b1', 'Caisse principale'));
    expect((c[#from], c[#fromAmount]), (Currency.cdf, 2800000));
    expect((c[#to], c[#toAmount]), (Currency.usd, 1000));
    expect(c[#rate], 280000);
    expect(c[#date], DateTime.utc(2026, 12, 21));
    expect(c[#note], 'Remise à la banque');
    expect(
      _plain(
        tester.widget<Text>(find.textContaining('Change enregistré')).data!,
      ),
      'Change enregistré : 28 000 FC → 10,00 \$ (daté du 21/12/2026).',
    );
  });

  testWidgets('enregistre dans le sens inverse : dollars contre francs', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'ex-swap');
    await enter(tester, '10', '28 000');
    await tapKey(tester, 'ex-save');
    final c = ops.calls.single.values;
    expect((c[#from], c[#fromAmount]), (Currency.usd, 1000));
    expect((c[#to], c[#toAmount]), (Currency.cdf, 2800000));
    expect(
      _plain(
        tester.widget<Text>(find.textContaining('Change enregistré')).data!,
      ),
      'Change enregistré : 10,00 \$ → 28 000 FC (daté du 21/12/2026).',
    );
  });

  testWidgets('le change réel met à jour les deux soldes du livre', (
    tester,
  ) async {
    await db.doc('workspaces/$_ws/books/b1').set({
      'name': 'Caisse principale',
      'archived': false,
      'balanceUsdCents': 1000,
      'balanceCdfCents': 0,
    });
    await openForm(tester, repository: OperationRepository(db, AuditLog(db)));
    await tapKey(tester, 'ex-swap');
    await enter(tester, '10', '28 000');
    await tapKey(tester, 'ex-save');
    await tester.pumpAndSettle();
    final book = (await db.doc('workspaces/$_ws/books/b1').get()).data()!;
    expect((book['balanceUsdCents'], book['balanceCdfCents']), (0, 2800000));
    final stored =
        (await db.collection('workspaces/$_ws/books/b1/operations').get())
            .docs
            .single
            .data();
    expect(stored['kind'], 'exchange');
    expect(stored['title'], 'Change USD → CDF');
    expect(stored['rateX100'], 280000);
  });

  testWidgets('échec tardif : signalé avec les deux montants', (tester) async {
    ops.result = () async =>
        throw const OperationException('Ce livre est archivé.');
    await openForm(tester);
    await enter(tester, '28 000', '10');
    await tapKey(tester, 'ex-save');
    final shown = _plain(
      tester.widgetList<Text>(find.textContaining('archivé')).first.data!,
    );
    expect(
      shown,
      'Change « Change CDF → USD » de 28 000 FC → 10,00 \$ : ce livre est '
      "archivé. L'opération n'a pas été enregistrée.",
    );
  });

  testWidgets('issue inconnue : ne propose pas de refaire le change', (
    tester,
  ) async {
    ops.result = () async => throw const OperationUnconfirmedException('x');
    await openForm(tester);
    await enter(tester, '28 000', '10');
    await tapKey(tester, 'ex-save');
    expect(find.textContaining('Vérifiez dans le livre'), findsOneWidget);
  });

  testWidgets('date : choisie, et pas au-delà de demain', (tester) async {
    await openForm(tester);
    expect(find.text('21/12/2026'), findsOneWidget);
    nextDates = [DateTime(2026, 12, 25)];
    await tapKey(tester, 'ex-date');
    expect(find.text('La date ne peut pas dépasser demain.'), findsOneWidget);
    await enter(tester, '28 000', '10');
    await tapKey(tester, 'ex-save');
    expect(ops.calls, isEmpty);
    nextDates = [DateTime(2026, 12, 3, 23)];
    await tapKey(tester, 'ex-date');
    expect(find.text('La date ne peut pas dépasser demain.'), findsNothing);
    await tapKey(tester, 'ex-save');
    expect(ops.calls.single.values[#date], DateTime.utc(2026, 12, 3));
  });

  testWidgets('annuler n\'enregistre rien', (tester) async {
    await openForm(tester);
    await enter(tester, '28 000', '10');
    await tapKey(tester, 'ex-cancel');
    expect(k('ex-save'), findsNothing);
    expect(ops.calls, isEmpty);
  });

  testWidgets('360×640, texte ×1,5 : aucun débordement, cibles de 48 dp', (
    tester,
  ) async {
    await openForm(tester, size: const Size(360, 640), scale: 1.5);
    await enter(tester, '28 000', '9,5');
    expect(shownWarning(tester), warning);
    await tester.enterText(k('ex-note'), 'x' * 500);
    await enter(tester, '1 000 000 000 000', 'abc');
    await tapKey(tester, 'ex-save'); // erreurs de montants
    await tapKey(tester, 'ex-swap');
    expect(tester.takeException(), isNull);
    for (final key in ['ex-swap', 'ex-date', 'ex-save', 'ex-cancel']) {
      final s = tester.getSize(k(key));
      expect(s.height, greaterThanOrEqualTo(48), reason: key);
      expect(s.width, greaterThanOrEqualTo(48), reason: key);
    }
    expect(ops.calls, isEmpty);
  });

  testWidgets('360×640, texte ×1,5, sans taux : aucun débordement', (
    tester,
  ) async {
    await openForm(
      tester,
      rate: Future.value(null),
      size: const Size(360, 640),
      scale: 1.5,
    );
    expect(tester.takeException(), isNull);
    expect(k('ex-no-rate'), findsOneWidget);
  });

  testWidgets('rien n\'est annoncé avant la remise à Firestore', (
    tester,
  ) async {
    ops.handsOver = false;
    await openForm(tester);
    await enter(tester, '10', '28000');
    await tapKey(tester, 'ex-save');
    expect(ops.calls, hasLength(1));
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('ex-from-amount')), '5000');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-keep')), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ex-from-amount')), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ex-from-amount')), findsNothing);
  });
}
