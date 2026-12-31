import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/transfer_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/transfer_form.dart';

const _ws = 'w1';
final _today = DateTime(2026, 12, 21, 14, 30);

Member _m(Role role, List<String> books) => Member(
  uid: 'moi',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: role,
  bookIds: books,
);

final _cai = _m(Role.caissier, const ['b1', 'b2', 'bArch']);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 100000,
  balanceUsdCents: 0,
  balanceCdfCents: 100000,
  createdAt: DateTime.utc(2026, 1, 1),
);

final _from = _book('b1', 'Caisse principale');

class _Books extends BookRepository {
  _Books(super.db, super.audit);

  Stream<Loaded<List<Book>>>? loaded;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) =>
      loaded ?? super.watchBooksLoaded(ws, me);
}

/// Dépôt dont le test dicte la réponse aux deux étapes ; sans elle, il écrit
/// dans la base factice.
class _Transfers extends TransferRepository {
  _Transfers(FirebaseFirestore db, AuditLog audit)
    : super(db, audit, PendingWrites(), null);

  int calls = 0;
  bool handsOver = true;
  Future<void> Function()? sent, received;

  @override
  ({Transfer transfer, Future<void> sent, Future<void> received})
  sendAndReceive(
    String ws,
    Member by, {
    required Book from,
    required Book to,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    String note = '',
    void Function()? onSent,
  }) {
    calls++;
    final real = super.sendAndReceive(
      ws,
      by,
      from: from,
      to: to,
      currency: currency,
      amountCents: amountCents,
      rateX100: rateX100,
      date: date,
      note: note,
      onSent: handsOver ? onSent : null,
    );
    return (
      transfer: real.transfer,
      sent: sent?.call() ?? real.sent,
      received: received?.call() ?? real.received,
    );
  }
}

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late FakeFirebaseFirestore db;
  late _Books books;
  late _Transfers transfers;
  late List<DateTime?> nextDates;

  setUp(() async {
    db = FakeFirebaseFirestore();
    final audit = AuditLog(db);
    books = _Books(db, audit);
    transfers = _Transfers(db, audit);
    nextDates = [];
    for (final b in [
      _from,
      _book('b2', 'Studio'),
      _book('b3', 'Réserve'),
      _book('bArch', 'Ancien', archived: true),
    ]) {
      await db
          .doc('workspaces/$_ws/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a'));
    }
  });

  Finder k(String key) => find.byKey(Key(key));

  Future<void> openForm(
    WidgetTester tester, {
    Member? me,
    Size size = const Size(800, 1200),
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
              onPressed: () => showTransferForm(
                context,
                from: _from,
                me: me ?? _cai,
                workspaceId: _ws,
                books: books,
                transfers: transfers,
                rateX100: 280000,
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
    settle
        ? await tester.pumpAndSettle()
        : await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String name) async {
    await tapKey(tester, 'tr-to');
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  Future<void> amount(WidgetTester tester, String text) => tester.enterText(
    find.descendant(of: k('tr-amount'), matching: find.byType(TextField)),
    text,
  );

  Future<List<Transfer>> stored() async => [
    for (final d
        in (await db.collection('workspaces/$_ws/transfers').get()).docs)
      Transfer.fromMap(d.id, d.data()),
  ];

  Future<int> cdf(String id) async =>
      (await db.doc('workspaces/$_ws/books/$id').get())['balanceCdfCents']
          as int;

  testWidgets('francs par défaut ; un appel envoie et reçoit', (tester) async {
    await openForm(tester);
    expect(find.text('Depuis : Caisse principale'), findsOneWidget);
    await choose(tester, 'Studio');
    await amount(tester, '250');
    await tester.enterText(k('tr-note'), '  Cachets ');
    await tapKey(tester, 'tr-save');
    expect(k('tr-save'), findsNothing);
    expect(
      find.textContaining('vers « Studio » (daté du 21/12/2026)'),
      findsOneWidget,
    );
    final t = (await stored()).single;
    expect(t.currency, Currency.cdf);
    expect(t.amountCents, 25000);
    expect(t.note, 'Cachets');
    expect((t.fromBookId, t.toBookId), ('b1', 'b2'));
    expect(t.status, TransferStatus.received);
    expect(await cdf('b1'), 75000);
    expect(await cdf('b2'), 125000);
  });

  testWidgets('dollars, autre date', (tester) async {
    await openForm(tester);
    await choose(tester, 'Studio');
    await tapKey(tester, 'tr-currency-usd');
    await amount(tester, '10,50');
    nextDates.add(DateTime.utc(2026, 12, 19));
    await tapKey(tester, 'tr-date');
    await tapKey(tester, 'tr-save');
    final t = (await stored()).single;
    expect((t.currency, t.amountCents), (Currency.usd, 1050));
    final leg = await db
        .doc('workspaces/$_ws/books/b1/operations/${t.sendOpId}')
        .get();
    expect(leg['date'], DateTime.utc(2026, 12, 19).millisecondsSinceEpoch);
    expect(leg['rateX100'], 280000);
  });

  testWidgets('seuls les autres livres ouverts au membre, sans les archivés', (
    tester,
  ) async {
    await openForm(tester);
    await tapKey(tester, 'tr-to');
    expect(find.text('Studio'), findsWidgets);
    expect(find.text('Réserve'), findsNothing);
    expect(find.text('Ancien'), findsNothing);
    expect(find.text('Caisse principale'), findsNothing);
    await tester.tap(find.text('Studio').last);
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    await openForm(tester, me: _m(Role.directeur, const []));
    await tapKey(tester, 'tr-to');
    expect(find.text('Studio'), findsWidgets);
    expect(find.text('Réserve'), findsWidgets);
    expect(find.text('Ancien'), findsNothing);
  });

  testWidgets('sans autre livre : le dit, rien à enregistrer', (tester) async {
    await openForm(tester, me: _m(Role.caissier, const ['b1']));
    expect(
      find.textContaining('un transfert demande deux livres'),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(k('tr-save')).onPressed, isNull);
    await tapKey(tester, 'tr-cancel');
    expect(k('tr-save'), findsNothing);
    expect(transfers.calls, 0);
  });

  testWidgets('livres en attente, pas reçus ou en erreur', (tester) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.loaded = c.stream;
    await openForm(tester, settle: false);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    c.add(const Loaded([], fromCache: true));
    await tester.pumpAndSettle();
    expect(find.text(msgNotReceived), findsOneWidget);
    c.add(const Loaded([], failed: {'b2'}));
    await tester.pumpAndSettle();
    expect(find.textContaining('Impossible de charger'), findsOneWidget);
    c.addError(StateError('boom'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Impossible de charger'), findsOneWidget);
  });

  testWidgets('livre retiré pendant la saisie : à choisir de nouveau', (
    tester,
  ) async {
    final c = StreamController<Loaded<List<Book>>>();
    addTearDown(c.close);
    books.loaded = c.stream;
    c.add(Loaded([_from, _book('b2', 'Studio'), _book('b3', 'Réserve')]));
    await openForm(tester);
    await choose(tester, 'Studio');
    await amount(tester, '10');
    c.add(Loaded([_from, _book('b3', 'Réserve')]));
    await tester.pumpAndSettle();
    await tapKey(tester, 'tr-save');
    expect(find.text('Choisissez le livre de destination.'), findsOneWidget);
    expect(transfers.calls, 0);
  });

  testWidgets('saisie incomplète ou fausse : rien ne part', (tester) async {
    await openForm(tester);
    await tapKey(tester, 'tr-save');
    expect(find.text('Choisissez le livre de destination.'), findsOneWidget);
    await choose(tester, 'Studio');
    for (final bad in ['', '0', '-5', 'abc', '99999999999999']) {
      await amount(tester, bad);
      await tapKey(tester, 'tr-save');
      expect(k('tr-save'), findsOneWidget, reason: bad);
    }
    await amount(tester, '10');
    nextDates.add(DateTime.utc(2026, 12, 23));
    await tapKey(tester, 'tr-date');
    await tapKey(tester, 'tr-save');
    expect(find.text('La date ne peut pas dépasser demain.'), findsOneWidget);
    expect(transfers.calls, 0);
  });

  testWidgets('double appui : un seul transfert', (tester) async {
    await openForm(tester);
    await choose(tester, 'Studio');
    await amount(tester, '10');
    final press = tester.widget<FilledButton>(k('tr-save')).onPressed!;
    press();
    press();
    await tester.pumpAndSettle();
    expect(transfers.calls, 1);
    expect(find.text('ouvrir'), findsOneWidget);
  });

  testWidgets('échec tardif : le message nomme l\'étape', (tester) async {
    final denied = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    transfers.received = () async => throw denied;
    transfers.handsOver = false;
    await openForm(tester);
    await choose(tester, 'Studio');
    await amount(tester, '10');
    await tapKey(tester, 'tr-save');
    final shown = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Text),
          ),
        )
        .map((t) => _plain(t.data!))
        .join('\n');
    expect(shown, contains('Transfert depuis « Caisse principale » de 10 FC'));
  });

  testWidgets('rien n\'est annoncé avant la remise à Firestore', (
    tester,
  ) async {
    transfers.handsOver = false;
    await openForm(tester);
    await choose(tester, 'Studio');
    await amount(tester, '10');
    await tapKey(tester, 'tr-save');
    expect(transfers.calls, 1);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
    final long = 'Caisse des émissions du soir et du week-end à Kindu centre';
    books.loaded = Stream.value(Loaded([_from, _book('b2', long)]));
    await openForm(tester, size: const Size(360, 640), scale: 1.5);
    expect(tester.takeException(), isNull);
    await choose(tester, long);
    expect(tester.takeException(), isNull);
    await amount(tester, 'x');
    await tapKey(tester, 'tr-save');
    expect(tester.takeException(), isNull);
    for (final key in ['tr-save', 'tr-cancel', 'tr-date', 'tr-currency-usd']) {
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('tr-amount')), '5000');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-keep')), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tr-amount')), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tr-amount')), findsNothing);
  });
}
