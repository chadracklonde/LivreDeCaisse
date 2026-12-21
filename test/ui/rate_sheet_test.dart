import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/rate_sheet.dart';

const _ws = 'w1';

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

final _dir = _m('dir', Role.directeur);

class _SetCall {
  _SetCall(this.rateX100, this.note, this.by);
  final int rateX100;
  final String note;
  final Member by;
}

/// Dépôt qui enregistre les appels ; `result` simule la réponse du serveur.
class _RecordingRates extends RateRepository {
  _RecordingRates(super.db, super.audit);

  final calls = <_SetCall>[];
  Future<void> Function() result = () => Completer<void>().future;
  Stream<List<ExchangeRate>>? historyOverride;
  bool historyFromCache = false;

  @override
  Future<void> setRate(
    String ws,
    Member by,
    int rateX100, {
    String note = '',
  }) async {
    calls.add(_SetCall(rateX100, note, by));
    await result();
  }

  @override
  Stream<Loaded<List<ExchangeRate>>> watchHistoryLoaded(
    String ws, {
    int limit = 50,
  }) =>
      historyOverride?.map((l) => Loaded(l, fromCache: historyFromCache)) ??
      super.watchHistoryLoaded(ws, limit: limit);
}

void main() {
  late FakeFirebaseFirestore db;
  late _RecordingRates rates;

  Future<void> seed(
    String id,
    int x100,
    DateTime at,
    String who,
    String note,
  ) => db.doc('workspaces/$_ws/rates/$id').set({
    'at': Timestamp.fromDate(at),
    'rateX100': x100,
    'setByUid': who,
    'setByName': who,
    'note': note,
  });

  setUp(() {
    db = FakeFirebaseFirestore();
    rates = _RecordingRates(db, AuditLog(db));
  });

  Future<void> pump(
    WidgetTester tester,
    Widget body, {
    Size? size,
    double? scale,
  }) async {
    tester.view.physicalSize = size ?? const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale ?? 1)),
            child: Scaffold(body: body),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(
    WidgetTester tester,
    Member me, {
    Size? size,
    double? scale,
  }) async {
    await pump(
      tester,
      Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            key: const Key('open'),
            onPressed: () => showRateSheet(
              context,
              rates: rates,
              workspaceId: _ws,
              me: me,
              now: () => DateTime.utc(2026, 12, 21),
            ),
            child: const Text('Ouvrir'),
          ),
        ),
      ),
      size: size,
      scale: scale,
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester, String text, {String? note}) async {
    await tester.enterText(find.byKey(const Key('rate-input')), text);
    if (note != null) {
      await tester.enterText(find.byKey(const Key('rate-note')), note);
    }
    await tester.tap(find.byKey(const Key('rate-save')));
    await tester.pumpAndSettle();
  }

  group('parseRate', () {
    test('virgule ou point, deux décimales', () {
      expect(parseRate('2845,50'), 284550);
      expect(parseRate('2845.5'), 284550);
      expect(parseRate('2 845,50'), 284550);
      expect(parseRate('2800'), 280000);
      expect(parseRate('100000'), 10000000);
      expect(parseRate('0,01'), 1);
    });
    test('refus', () {
      expect(parseRate('0'), isNull);
      expect(parseRate('0,00'), isNull);
      expect(parseRate('abc'), isNull);
      expect(parseRate('2845,505'), isNull);
      expect(parseRate('100000,01'), isNull);
      expect(parseRate('-5'), isNull);
      expect(parseRate(''), isNull);
    });
  });

  group('RateBadge', () {
    Future<void> pumpBadge(
      WidgetTester tester,
      Stream<ExchangeRate?> s, {
      bool canEdit = false,
      bool fromCache = false,
      VoidCallback? onEdit,
      Size? size,
      double? scale,
    }) => pump(
      tester,
      Center(
        child: RateBadge(
          current: s.map((r) => Loaded(r, fromCache: fromCache)),
          canEdit: canEdit,
          onEdit: onEdit ?? () {},
        ),
      ),
      size: size,
      scale: scale,
    );

    ExchangeRate rate(int x100) => ExchangeRate(
      id: 'r',
      rateX100: x100,
      at: DateTime.utc(2026, 12, 21),
      setByName: 'Dir',
      note: '',
    );

    testWidgets('affiche « 1 USD = 2 845,50 FC »', (tester) async {
      await pumpBadge(tester, Stream.value(rate(284550)));
      expect(find.text('1 USD = 2\u202f845,50 FC'), findsOneWidget);
    });

    testWidgets('sans taux : « Taux du jour non fixé »', (tester) async {
      await pumpBadge(tester, Stream.value(null));
      expect(find.text('Taux du jour non fixé'), findsOneWidget);
    });

    testWidgets('en attente ou vide du cache : jamais « non fixé »', (
      tester,
    ) async {
      final never = StreamController<ExchangeRate?>();
      addTearDown(never.close);
      await pumpBadge(tester, never.stream);
      expect(find.text('Taux du jour non fixé'), findsNothing);
      expect(find.text(msgOfflineData), findsNothing);
      await pumpBadge(tester, Stream.value(null), fromCache: true);
      expect(find.text('Taux du jour non fixé'), findsNothing);
      expect(find.text(msgRateNotReceived), findsOneWidget);
      expect(find.text(msgOfflineData), findsOneWidget);
    });

    testWidgets('taux du cache : affiché et signalé', (tester) async {
      await pumpBadge(
        tester,
        Stream.value(rate(284550)),
        fromCache: true,
        canEdit: true,
        size: const Size(360, 640),
        scale: 1.5,
      );
      expect(find.text('1 USD = 2\u202f845,50 FC'), findsOneWidget);
      expect(find.text(msgOfflineData), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('bouton de modification seulement si canEdit', (tester) async {
      await pumpBadge(tester, Stream.value(null));
      expect(find.byKey(const Key('rate-edit')), findsNothing);

      var edited = 0;
      await pumpBadge(
        tester,
        Stream.value(null),
        canEdit: true,
        onEdit: () => edited++,
      );
      final size = tester.getSize(find.byKey(const Key('rate-edit')));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      await tester.tap(find.byKey(const Key('rate-edit')));
      expect(edited, 1);
    });

    testWidgets('étroit, large et texte agrandi : pas de débordement', (
      tester,
    ) async {
      for (final size in const [Size(360, 640), Size(1200, 800)]) {
        await pumpBadge(
          tester,
          Stream.value(rate(284550)),
          canEdit: true,
          size: size,
          scale: 1.5,
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('feuille', () {
    testWidgets('historique du plus récent au plus ancien, avec qui et note', (
      tester,
    ) async {
      await seed('r1', 280000, DateTime.utc(2026, 12, 1, 8), 'Ancien', 'début');
      await seed(
        'r3',
        284550,
        DateTime.utc(2026, 12, 20, 9),
        'Récent',
        'matin',
      );
      await seed('r2', 281000, DateTime.utc(2026, 12, 10, 8), 'Milieu', '');
      await openSheet(tester, _dir);

      final ys = [
        for (final id in ['r3', 'r2', 'r1'])
          tester.getTopLeft(find.byKey(Key('rate-$id'))).dy,
      ];
      expect(ys[0], lessThan(ys[1]));
      expect(ys[1], lessThan(ys[2]));
      expect(find.textContaining('Récent'), findsOneWidget);
      expect(find.textContaining('matin'), findsOneWidget);
      expect(find.textContaining('2\u202f845,50 FC'), findsOneWidget);
    });

    testWidgets('historique vide', (tester) async {
      await openSheet(tester, _dir);
      expect(find.text("Aucun taux n'a encore été fixé."), findsOneWidget);
    });

    testWidgets('historique vide du cache : inconnu', (tester) async {
      rates
        ..historyOverride = Stream.value(const [])
        ..historyFromCache = true;
      await openSheet(tester, _dir);
      expect(find.text("Aucun taux n'a encore été fixé."), findsNothing);
      expect(find.text(msgNotReceived), findsOneWidget);
    });

    testWidgets('erreur du flux : message français, pas de plantage', (
      tester,
    ) async {
      rates.historyOverride = Stream.error(StateError('boom'));
      await openSheet(tester, _dir);
      expect(
        find.text(
          "L'historique des taux est indisponible. Réessayez plus tard.",
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('virgule : 2845,50 → setRate(284550, note)', (tester) async {
      await openSheet(tester, _dir);
      await submit(tester, '2845,50', note: 'taux banque');
      expect(rates.calls, hasLength(1));
      expect(rates.calls.single.rateX100, 284550);
      expect(rates.calls.single.note, 'taux banque');
      expect(rates.calls.single.by.uid, 'dir');
      expect(find.byKey(const Key('rate-input')), findsNothing); // fermée
    });

    testWidgets('point : 2845.5 → 284550, note vide', (tester) async {
      await openSheet(tester, _dir);
      await submit(tester, '2845.5');
      expect(rates.calls.single.rateX100, 284550);
      expect(rates.calls.single.note, '');
    });

    testWidgets('refus : 0, texte, trois décimales, > 100 000, vide', (
      tester,
    ) async {
      await openSheet(tester, _dir);
      for (final bad in ['0', 'abc', '2845,505', '100000,01', '100001', '']) {
        await submit(tester, bad);
        expect(rates.calls, isEmpty, reason: bad);
        expect(find.byKey(const Key('rate-input')), findsOneWidget);
      }
      await submit(tester, '100001');
      expect(
        find.text('Le taux ne peut pas dépasser 100 000 FC.'),
        findsOneWidget,
      );
      await submit(tester, 'abc');
      expect(
        find.text(
          'Taux invalide : saisissez un nombre positif, avec deux décimales au plus.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('100 000 FC exactement est accepté', (tester) async {
      await openSheet(tester, _dir);
      await submit(tester, '100000');
      expect(rates.calls.single.rateX100, 10000000);
    });

    testWidgets('note limitée à 200 caractères par le champ', (tester) async {
      await openSheet(tester, _dir);
      await submit(tester, '2800', note: 'x' * 201);
      expect(rates.calls.single.note, 'x' * 200);
    });

    testWidgets('Caissier et intérimaire : historique seul, pas de saisie', (
      tester,
    ) async {
      await seed('r1', 284550, DateTime.utc(2026, 12, 20), 'Dir', '');
      for (final me in [
        _m('cai', Role.caissier),
        Member(
          uid: 'int',
          displayName: 'Intérim',
          email: 'i@radio.cd',
          role: Role.caissierInterim,
          interimFrom: DateTime.utc(2026, 12, 1),
          interimUntil: DateTime.utc(2026, 12, 31),
        ),
      ]) {
        await openSheet(tester, me);
        expect(find.byKey(const Key('rate-input')), findsNothing);
        expect(find.byKey(const Key('rate-save')), findsNothing);
        expect(find.byKey(const Key('rate-r1')), findsOneWidget);
        await tester.tapAt(const Offset(5, 5)); // ferme la feuille
        await tester.pumpAndSettle();
      }
    });

    testWidgets('le Chargé des finances peut saisir', (tester) async {
      await openSheet(tester, _m('fin', Role.chargeFinances));
      expect(find.byKey(const Key('rate-input')), findsOneWidget);
    });

    testWidgets('ne bloque pas hors ligne : fermée avant la réponse', (
      tester,
    ) async {
      await openSheet(tester, _dir); // result ne répond jamais
      await submit(tester, '2800');
      expect(find.byKey(const Key('rate-save')), findsNothing);
      expect(rates.calls, hasLength(1));
    });

    testWidgets('échec tardif : SnackBar français (Firebase et Argument)', (
      tester,
    ) async {
      rates.result = () async => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
      await openSheet(tester, _dir);
      await submit(tester, '2800');
      expect(
        find.text(
          "Action refusée : vous n'avez pas le droit de fixer le taux.",
        ),
        findsOneWidget,
      );

      rates.result = () async => throw ArgumentError('mauvais');
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await submit(tester, '2800');
      expect(
        find.text(
          'Taux refusé : il doit être compris entre 0,01 et 100 000 FC.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('pas de dépassement : 360×640 et 1200×800, texte ×1,5', (
      tester,
    ) async {
      await seed(
        'r1',
        284550,
        DateTime.utc(2026, 12, 20),
        'Directeur Général',
        'une note assez longue pour passer à la ligne ' * 3,
      );
      for (final size in const [Size(360, 640), Size(1200, 800)]) {
        await openSheet(tester, _dir, size: size, scale: 1.5);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('rate-save')), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      }
    });
  });

  test('rateLabel et formatRateDate', () {
    expect(rateLabel(null), 'Taux du jour non fixé');
    expect(formatRateDate(DateTime(2026, 12, 21, 14, 5)), '21/12/2026 à 14:05');
  });
}
