import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/receipts_page.dart';

import '../domain/receipt_fixtures.dart';
import '../helpers/receipt_screens.dart';

/// Liste dictée par le test.
class _Receipts implements ReceiptRepository {
  _Receipts(this.outbox);

  @override
  final Outbox outbox;
  final limits = <int>[];
  final awaiting = <String>{};
  StreamController<Loaded<List<Receipt>>>? _live;
  Loaded<List<Receipt>>? first;

  void add(Loaded<List<Receipt>> l) => _live!.add(first = l);
  void fail() => _live!.addError(StateError('refusé'));

  @override
  Stream<Loaded<List<Receipt>>> watch(String ws, {int limit = 150}) {
    limits.add(limit);
    final c = _live = StreamController();
    if (first case final l?) c.add(l);
    return c.stream;
  }

  @override
  bool isAwaiting(String id, String uid) => awaiting.contains(id);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final _list = find
    .descendant(of: k('receipts-list'), matching: find.byType(Scrollable))
    .first;

void main() {
  late FakeFirebaseFirestore db;
  late Outbox box;
  late _Receipts receipts;
  late ReceiptRepos repos;
  late ValueNotifier<Member> me;
  late List<String> opened;

  setUp(() async {
    db = FakeFirebaseFirestore();
    SharedPreferences.setMockInitialValues({});
    box = Outbox(await SharedPreferences.getInstance());
    receipts = _Receipts(box);
    repos = ReceiptRepos(db);
    me = ValueNotifier(member(Role.directeur));
    opened = [];
  });

  Future<void> pump(
    WidgetTester tester, {
    Size size = tall,
    double scale = 1,
  }) async {
    await pumpHome(
      tester,
      ReceiptsPage(
        member: me,
        workspaceId: ws,
        receipts: receipts,
        directory: repos.directory,
        onOpen: opened.add,
        now: () => receiptNow,
      ),
      size: size,
      scale: scale,
    );
    await settle(tester);
  }

  final several = [
    receipt(id: 'p3-1', sourceId: 'p3', number: '0153/DR', payer: 'Éloïse'),
    receipt(id: 'p2-1', sourceId: 'p2', number: '0152/DR'),
    receipt(id: 'o1-1', entry: true, number: ' 0152/dr', payer: 'M. Z'),
    receipt(id: 'p1-1', number: '0151/DR', cancelled: true),
  ];

  testWidgets('attente, échec, pas reçue, vide : jamais confondus', (
    tester,
  ) async {
    me.value = member(Role.caissier);
    await pump(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    receipts.add(const Loaded([], fromCache: true));
    await frames(tester);
    expect(saying('Données pas encore reçues'), findsOneWidget);

    receipts.add(const Loaded([], skipped: 2));
    await frames(tester);
    expect(
      find.text('2 reçus illisibles : la liste est incomplète.'),
      findsOneWidget,
    );
    expect(k('receipts-empty'), findsNothing);

    receipts.add(const Loaded([]));
    await frames(tester);
    expect(k('receipts-empty'), findsOneWidget);
    expect(k('receipts-first-number'), findsNothing);
  });

  testWidgets('échec : « Réessayer » relit', (tester) async {
    await pump(tester);
    receipts.fail();
    await frames(tester);
    expect(k('receipts-not-loaded'), findsOneWidget);
    receipts.first = Loaded(several);
    await tapKey(tester, 'receipts-retry');
    expect(k('receipt-p3-1'), findsOneWidget);
    expect(k('receipts-not-loaded'), findsNothing);
  });

  testWidgets('liste : annulé barré, doublons, illisibles', (tester) async {
    receipts.first = Loaded(several, skipped: 1);
    await pump(tester);
    expect(k('receipts-list'), findsOneWidget);
    expect(
      find.text('1 reçu illisible : la liste est incomplète.'),
      findsOneWidget,
    );
    expect(find.text('ANNULÉ'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Reçu n° 0151/DR')).style?.decoration,
      TextDecoration.lineThrough,
    );
    expect(k('receipt-duplicate-p2-1'), findsOneWidget);
    expect(k('receipt-duplicate-o1-1'), findsOneWidget);
    expect(k('receipt-duplicate-p3-1'), findsNothing);
    expect(saying('Hors ligne'), findsNothing);
    await tapKey(tester, 'receipt-p2-1');
    expect(opened, ['p2-1']);
  });

  testWidgets('recherche par numéro, payeur ou facture', (tester) async {
    receipts.first = Loaded(several);
    await pump(tester);
    Future<void> search(String text, List<String> ids) async {
      await tester.enterText(k('receipts-search'), text);
      await frames(tester);
      for (final r in several) {
        expect(
          k('receipt-${r.id}'),
          ids.contains(r.id) ? findsOneWidget : findsNothing,
          reason: '$text ${r.id}',
        );
      }
    }

    await search('eloise', ['p3-1']);
    await search('0151', ['p1-1']);
    await search('145/dr', ['p3-1', 'p2-1', 'p1-1']);
    await search('zzz', []);
    expect(k('receipts-no-match'), findsOneWidget);
  });

  testWidgets('hors ligne : en attente d\'envoi, annulation non confirmée', (
    tester,
  ) async {
    final asked = Receipt.fromMap('p1-1', {
      ...receipt(cancelled: true).toMap(),
      'cancelStampedAt': null,
    });
    receipts
      ..awaiting.add('p3-1')
      ..first = Loaded([several.first, asked], fromCache: true);
    await pump(tester);
    expect(saying('Hors ligne'), findsOneWidget);
    expect(k('receipt-awaiting-p3-1'), findsOneWidget);
    expect(find.text('ANNULÉ'), findsNothing);
    expect(saying('Annulation en attente'), findsOneWidget);
  });

  testWidgets('reçus refusés ici : signalés en tête, avec leur copie', (
    tester,
  ) async {
    receipts.first = const Loaded([]);
    await tester.runAsync(() async {
      await box.add(
        OutboxEntry(
          opId: OutboxEntry.receiptKey('p9-1', 'directeur', 5),
          bookId: 'b1',
          bookName: 'Caisse',
          label: 'Reçu n° 0160 de 50,00 \$',
          dateLabel: '15/12/2026',
          firedAtMs: 5,
          byUid: 'directeur',
          receipt: true,
          docId: 'd1',
          details: 'Reçu n° 0160',
        ),
      );
      await box.refuse(OutboxEntry.receiptKey('p9-1', 'directeur', 5));
    });
    await pump(tester);
    expect(find.text('1 reçu refusé ou à vérifier'), findsOneWidget);
    await tapKey(tester, 'receipts-refused');
    expect(saying('0160'), findsWidgets);
  });

  testWidgets('première utilisation : le Directeur donne le départ', (
    tester,
  ) async {
    receipts.first = const Loaded([]);
    await pump(tester);
    expect(
      find.text('Indiquez le dernier numéro de reçu utilisé'),
      findsOneWidget,
    );
    await tapKey(tester, 'receipts-first-number');
    expect(k('seed-receipt'), findsOneWidget);
    expect(saying('ou aucun reçu'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);

    await tester.runAsync(
      () => repos.directory.setReceiptSeed(ws, '0150/DR', me.value),
    );
    await settle(tester);
    expect(k('receipts-first-number'), findsNothing);
  });

  testWidgets('une confirmation manque : pas d\'invitation', (tester) async {
    receipts.first = const Loaded([], fromCache: true);
    await pump(tester);
    expect(k('receipts-first-number'), findsNothing);
  });

  testWidgets('« Voir plus » quand la limite est atteinte', (tester) async {
    receipts.first = Loaded([
      for (var i = 0; i < 150; i++)
        receipt(id: 'q$i-1', sourceId: 'q$i', number: '$i/DR'),
    ]);
    await pump(tester);
    await tester.scrollUntilVisible(
      k('receipts-more'),
      2000,
      scrollable: _list,
    );
    await tapKey(tester, 'receipts-more');
    expect(receipts.limits, [150, 300]);
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    receipts.first = const Loaded([]);
    await pump(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, ['receipts-first-number', 'receipts-search']);
    receipts
      ..awaiting.add('p2-1')
      ..add(Loaded(several, fromCache: true, skipped: 1));
    await frames(tester);
    await tester.scrollUntilVisible(k('receipt-p1-1'), 200, scrollable: _list);
    await expectUsable(tester, ['receipt-p1-1']);
  });
}
