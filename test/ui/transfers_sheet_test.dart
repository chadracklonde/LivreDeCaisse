import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/transfer_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';
import 'package:livre_de_caisse/ui/transfers_sheet.dart';

const _ws = 'w1';

Member _m(Role role, {DateTime? from, DateTime? until}) => Member(
  uid: 'moi',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: role,
  interimFrom: from,
  interimUntil: until,
  bookIds: const ['b1', 'b2'],
);

final _fin = _m(Role.chargeFinances);
final _cai = _m(Role.caissier);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 0,
  balanceUsdCents: 10000,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

final _b1 = _book('b1', 'Caisse');
final _b2 = _book('b2', 'Studio');

/// Dépôt dont le test peut dicter la liste et la réponse d'une étape.
class _Transfers extends TransferRepository {
  _Transfers(FirebaseFirestore db)
    : super(db, AuditLog(db), PendingWrites(), null);

  Stream<Loaded<List<Transfer>>> Function()? list;
  Future<void> Function()? answer;
  int received = 0, cancelled = 0;

  @override
  Stream<Loaded<List<Transfer>>> watchForBook(String ws, String bookId) =>
      list?.call() ?? super.watchForBook(ws, bookId);

  @override
  Future<void> receive(
    String ws,
    Member by,
    Transfer t, {
    required Book to,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) {
    received++;
    return answer?.call() ??
        super.receive(
          ws,
          by,
          t,
          to: to,
          rateX100: rateX100,
          date: date,
          onSent: onSent,
        );
  }

  @override
  Future<void> cancel(
    String ws,
    Member by,
    Transfer t, {
    required Book from,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) {
    cancelled++;
    return answer?.call() ??
        super.cancel(
          ws,
          by,
          t,
          from: from,
          rateX100: rateX100,
          date: date,
          onSent: onSent,
        );
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late _Transfers transfers;
  late String id;

  setUp(() async {
    db = FakeFirebaseFirestore();
    transfers = _Transfers(db);
    for (final b in [_b1, _b2]) {
      await db
          .doc('workspaces/$_ws/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a'));
    }
    id = await transfers.send(
      _ws,
      _cai,
      from: _b1,
      to: _b2,
      currency: Currency.usd,
      amountCents: 1000,
      rateX100: 280000,
      date: DateTime(2026, 12, 21),
      note: 'Cachets',
    );
  });

  Finder k(String key) => find.byKey(Key(key));

  Future<void> open(
    WidgetTester tester, {
    required Book book,
    Member? me,
    int rate = 280000,
    Size size = const Size(800, 1000),
    double scale = 1,
    DateTime? now,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTransfersSheet(
                context,
                book: book,
                me: me ?? _fin,
                workspaceId: _ws,
                transfers: transfers,
                rateX100: rate,
                now: now == null ? DateTime.now : () => now,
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

  Future<int> usd(String book) async =>
      (await db.doc('workspaces/$_ws/books/$book').get())['balanceUsdCents']
          as int;

  testWidgets('« Recevoir » à l\'arrivée, « Annuler » au départ', (
    tester,
  ) async {
    await open(tester, book: _b2);
    expect(find.text('Depuis « Caisse »'), findsOneWidget);
    expect(find.text(formatMoney(1000, Currency.usd)), findsOneWidget);
    expect(find.text('Cachets'), findsOneWidget);
    expect(find.textContaining('Envoyé par Awa'), findsOneWidget);
    expect(k('receive-$id'), findsOneWidget);
    expect(k('cancel-$id'), findsNothing);

    await open(tester, book: _b1);
    expect(find.text('Vers « Studio »'), findsOneWidget);
    expect(k('receive-$id'), findsNothing);
    expect(k('cancel-$id'), findsOneWidget);
  });

  testWidgets('un Caissier reçoit mais n\'annule pas', (tester) async {
    await open(tester, book: _b2, me: _cai);
    expect(k('receive-$id'), findsOneWidget);
    await open(tester, book: _b1, me: _cai);
    expect(find.text('Vers « Studio »'), findsOneWidget);
    expect(k('cancel-$id'), findsNothing);
  });

  testWidgets('intérim fini, livre archivé, sans taux : lecture seule', (
    tester,
  ) async {
    final now = DateTime.now();
    final late_ = _m(
      Role.caissierInterim,
      from: now.subtract(const Duration(days: 2)),
      until: now.subtract(const Duration(days: 1)),
    );
    await open(tester, book: _b2, me: late_);
    expect(find.text('Depuis « Caisse »'), findsOneWidget);
    expect(k('receive-$id'), findsNothing);

    await open(tester, book: _book('b2', 'Studio', archived: true));
    expect(k('receive-$id'), findsNothing);
    expect(find.textContaining('Livre archivé'), findsOneWidget);

    await open(tester, book: _b2, rate: 0);
    expect(k('receive-$id'), findsNothing);
    expect(find.textContaining('Sans taux du jour'), findsOneWidget);
  });

  testWidgets('recevoir : confirmation, puis le livre monte', (tester) async {
    await open(tester, book: _b2, me: _cai);
    await tapKey(tester, 'receive-$id');
    expect(find.text('Recevoir ce transfert ?'), findsOneWidget);
    await tapKey(tester, 'transfer-back');
    expect(transfers.received, 0);
    await tapKey(tester, 'receive-$id');
    await tapKey(tester, 'transfer-confirm');
    expect(transfers.received, 1);
    expect(await usd('b2'), 11000);
    expect(find.textContaining('Transfert reçu'), findsOneWidget);
    expect(k('transfer-$id'), findsNothing);
    expect(
      find.text('Aucun transfert en transit pour ce livre.'),
      findsOneWidget,
    );
  });

  testWidgets('annuler : confirmation, puis le livre source retrouve tout', (
    tester,
  ) async {
    await open(tester, book: _b1);
    expect(await usd('b1'), 9000);
    await tapKey(tester, 'cancel-$id');
    await tapKey(tester, 'transfer-confirm');
    expect(transfers.cancelled, 1);
    expect(await usd('b1'), 10000);
    expect(find.textContaining('Transfert annulé'), findsOneWidget);
    expect(k('transfer-$id'), findsNothing);
  });

  testWidgets('en attente du serveur : pas de seconde réception ; un refus '
      'rend le bouton', (tester) async {
    final answer = Completer<void>();
    transfers.answer = () => answer.future;
    await open(tester, book: _b2, me: _cai);
    final press = tester.widget<FilledButton>(k('receive-$id')).onPressed!;
    press();
    press();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tapKey(tester, 'transfer-confirm');
    expect(transfers.received, 1);
    // Pas encore remis à Firestore : rien n'est annoncé.
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.widget<FilledButton>(k('receive-$id')).onPressed, isNull);
    answer.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(k('receive-$id')).onPressed, isNotNull);
    expect(find.textContaining('Transfert depuis « Caisse »'), findsOneWidget);
  });

  testWidgets('transfert illisible : liste annoncée incomplète', (
    tester,
  ) async {
    await db.doc('workspaces/$_ws/transfers/bad').set({
      'status': 'sent',
      'toBookId': 'b2',
    });
    await open(tester, book: _b2);
    expect(
      find.text('1 transfert illisible — total incomplet'),
      findsOneWidget,
    );
    expect(k('receive-$id'), findsOneWidget);
  });

  testWidgets('erreur de lecture : « Réessayer » relit', (tester) async {
    var fail = true;
    transfers.list = () => fail
        ? Stream.error(StateError('boom'))
        : Stream.value(const Loaded([]));
    await open(tester, book: _b2);
    expect(find.textContaining('Impossible de charger'), findsOneWidget);
    fail = false;
    await tapKey(tester, 'transfers-retry');
    expect(find.textContaining('Impossible de charger'), findsNothing);
  });

  testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
    final long = 'Caisse des émissions du soir '.padRight(60, 'x');
    await db.doc('workspaces/$_ws/transfers/$id').update({
      'fromBookName': long,
      'toBookName': long,
      'currency': 'CDF',
      'amountCents': maxAmountCents,
      'sentByName': 'x' * 60,
      'note': 'Cachets des techniciens et des invités. ' * 12,
    });
    for (final book in [_book('b1', long), _book('b2', long)]) {
      await open(tester, book: book, size: const Size(360, 640), scale: 1.5);
      expect(tester.takeException(), isNull);
      final key = book.id == 'b1' ? 'cancel-$id' : 'receive-$id';
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      await tapKey(tester, key);
      expect(tester.takeException(), isNull);
      expect(k('transfer-confirm'), findsOneWidget);
    }
  });
}
