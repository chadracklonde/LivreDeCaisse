import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/data/transfer_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

import '../domain/receipt_fixtures.dart';
import '../helpers/receipt_screens.dart' show ReceiptRepos;

const _ws = 'w1';

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  bookIds: const ['b1', 'b2'],
);

final _dir = _m('dir', Role.directeur);
final _cai = _m('cai', Role.caissier);
final _fin = _m('fin', Role.chargeFinances);

Member _interim(DateTime from, DateTime until) => Member(
  uid: 'int',
  displayName: 'Nom int',
  email: 'int@radio.cd',
  role: Role.caissierInterim,
  interimFrom: from,
  interimUntil: until,
  bookIds: const ['b1'],
);

Book _book({
  String id = 'b1',
  bool archived = false,
  int usd = 0,
  int cdf = 0,
}) => Book(
  id: id,
  name: 'Caisse $id',
  type: BookType.caisseBanque,
  color: 0xFF1565C0,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026, 1, 1),
);

Operation _op(
  String id, {
  String bookId = 'b1',
  OpKind kind = OpKind.entree,
  String? title,
  Currency currency = Currency.usd,
  int amount = 1000,
  DateTime? date,
  String category = 'autre',
  String note = '',
  bool deleted = false,
  bool interim = false,
  bool photo = false,
  int hour = 8,
  String? transferId,
  String? paymentId,
  Currency? toCurrency,
  int? toAmount,
}) => Operation(
  id: id,
  bookId: bookId,
  kind: kind,
  title: title ?? 'Titre $id',
  currency: currency,
  amountCents: amount,
  rateX100: 284550,
  date: dayStart(date ?? DateTime(2026, 12, 10)),
  categoryId: category,
  note: note,
  status: deleted ? OpStatus.deleted : OpStatus.active,
  createdByUid: 'u',
  createdByName: 'Awa',
  createdAt: DateTime.utc(2026, 12, 10, hour),
  createdAsInterim: interim,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: photo,
  rev: 1,
  transferId: transferId,
  paymentId: paymentId,
  toCurrency: toCurrency,
  toAmountCents: toAmount,
);

/// Change de 10,00 $ contre 28 000 FC.
Operation _change(String id) =>
    _op(id, kind: OpKind.change, toCurrency: Currency.cdf, toAmount: 2800000);

class _RecordingOps extends OperationRepository {
  _RecordingOps(super.db, super.audit, {super.outbox}) : audit = audit;

  final AuditLog audit;

  final months = <String>[];
  final deleted = <Operation>[];
  int records = 0;
  Future<String> Function() recorded = () async => 'x';
  Future<void> Function() result = () => Completer<void>().future;
  Stream<List<Operation>> Function()? streamOverride;
  Stream<Loaded<List<Operation>>> Function()? loadedOverride;
  Future<Uint8List?> Function()? photo;

  @override
  Stream<Loaded<List<Operation>>> watchMonthLoaded(
    String ws,
    String bookId,
    int year,
    int month,
  ) {
    months.add('$ws/$bookId/$year-$month');
    return loadedOverride?.call() ??
        streamOverride?.call().map(Loaded.new) ??
        super.watchMonthLoaded(ws, bookId, year, month);
  }

  @override
  Future<String> record(
    String ws,
    Member by, {
    required String bookId,
    required String bookName,
    required OpKind kind,
    required String title,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    required String categoryId,
    String note = '',
    Uint8List? photo,
  }) async {
    records++;
    return recorded();
  }

  @override
  Future<void> delete(String ws, Member by, Operation op) async {
    deleted.add(op);
    await result();
  }

  @override
  Future<Uint8List?> loadPhoto(String ws, String bookId, String opId) =>
      photo?.call() ?? super.loadPhoto(ws, bookId, opId);
}

/// Cache vide, serveur muet.
class _CachedTransfers extends TransferRepository {
  _CachedTransfers(FirebaseFirestore db, AuditLog audit)
    : super(db, audit, PendingWrites(), null);

  @override
  Stream<Loaded<List<Transfer>>> watchForBook(String ws, String bookId) =>
      Stream.value(const Loaded([], fromCache: true));
}

class _Rates extends RateRepository {
  _Rates(super.db, super.audit);

  Stream<ExchangeRate?> Function()? answer;
  bool fromCache = false;
  int subscriptions = 0;

  @override
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) {
    subscriptions++;
    return answer?.call().map((r) => Loaded(r, fromCache: fromCache)) ??
        super.watchCurrentLoaded(ws);
  }
}

/// Reçus lus du cache seulement, et contrôle impossible.
class _UnsureReceipts implements ReceiptRepository {
  @override
  Stream<Loaded<List<Receipt>>> watchForSources(String ws, List<String> ids) =>
      Stream.value(const Loaded([], fromCache: true));

  @override
  Future<Receipt?> activeForEntry(String ws, String opId) async =>
      throw const OperationException('Reçu inconnu.');

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Une dette dont la lecture ne répond jamais, ou échoue.
class _UnsureDebts implements DebtRepository {
  _UnsureDebts(this.answer);

  final Future<bool> Function() answer;

  @override
  Future<bool> isRepayment(String ws, String bookId, String opId) => answer();

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late FakeFirebaseFirestore db;
  late _RecordingOps ops;
  late _Rates rates;
  late TransferRepository transfers;
  late DateTime clock;
  late ReceiptRepository receipts;
  late List<String> opened;
  late DebtRepository debts;

  Future<void> seed(List<Operation> list) async {
    for (final o in list) {
      await db
          .doc('workspaces/$_ws/books/${o.bookId}/operations/${o.id}')
          .set(o.toMap());
    }
  }

  setUp(() async {
    db = FakeFirebaseFirestore();
    await db
        .doc('workspaces/$_ws/books/b1')
        .set(_book().toCreateMap(lastAuditId: 'x'));
    final audit = AuditLog(db);
    ops = _RecordingOps(db, audit);
    transfers = TransferRepository(db, audit, PendingWrites(), null);
    receipts = ReceiptRepos(db).receipts;
    opened = [];
    debts = DebtRepository(db, audit, PendingWrites(), operations: ops);
    rates = _Rates(db, audit)
      ..answer = () => Stream.value(
        ExchangeRate(
          id: 'r',
          rateX100: 284550,
          at: DateTime.utc(2026, 12, 20),
          setByName: 'Dir',
          note: '',
        ),
      );
    clock = DateTime(2026, 12, 21, 10);
  });

  Widget app(Member me, Book book, {String ws = _ws}) => LivreDeCaisseApp(
    home: Scaffold(
      body: BookPage(
        book: book,
        me: me,
        workspaceId: ws,
        books: BookRepository(db, ops.audit),
        operations: ops,
        transfers: transfers,
        closures: ClosureRepository(db, ops.audit, PendingWrites()),
        rates: rates,
        receipts: receipts,
        debts: debts,
        onOpenReceipt: opened.add,
        now: () => clock,
      ),
    ),
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    Member? me,
    Book? book,
    Size size = const Size(800, 1400),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(app(me ?? _dir, book ?? _book()));
    await tester.pumpAndSettle();
  }

  Finder k(String key) => find.byKey(Key(key));
  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(k(key)).data!;
  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  testWidgets('échéance pas encore confirmée : ni modifier, ni supprimer, ni '
      'déplacer, jusqu\'à la réponse', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final box = Outbox(await SharedPreferences.getInstance());
    await box.add(
      OutboxEntry(
        opId: 'rec_r1_0',
        bookId: 'b1',
        bookName: 'Caisse b1',
        label: 'Sortie',
        dateLabel: '10/12/2026',
        firedAtMs: 1,
        byUid: _dir.uid,
      ),
    );
    ops = _RecordingOps(db, ops.audit, outbox: box);
    await seed([_op('rec_r1_0', kind: OpKind.sortie)]);
    await pumpPage(tester, size: const Size(400, 1600), scale: 1.6);
    final waiting = find.textContaining('pas encore confirmée par le serveur');
    for (final action in ['Modifier', 'Supprimer']) {
      await tapKey(tester, 'menu-rec_r1_0');
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(waiting, findsOneWidget, reason: action);
      expect(k('op-held-receipt'), findsNothing);
      await tapKey(tester, 'op-held-close');
    }
    expect(ops.deleted, isEmpty);
    await tapKey(tester, 'menu-rec_r1_0');
    await tester.tap(find.text('Déplacer ou copier'));
    await tester.pumpAndSettle();
    expect(waiting, findsOneWidget);
    expect(k('mc-move'), findsNothing);
    expect(k('mc-copy'), findsOneWidget);
    await tapKey(tester, 'mc-cancel');
    expect(tester.takeException(), isNull);

    await box.acknowledge('rec_r1_0');
    await tapKey(tester, 'menu-rec_r1_0');
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    expect(k('op-held-dialog'), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  group('clôtures', () {
    testWidgets('« Clôtures de caisse » ouvre la page, même sans taux ou sur '
        'un livre archivé', (tester) async {
      rates.answer = () => Stream.value(null);
      for (final archived in [false, true]) {
        await pumpPage(
          tester,
          me: _cai,
          book: _book(archived: archived),
        );
        await tapKey(tester, 'closures');
        expect(find.text('Aucune clôture pour ce livre.'), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('intérim : seulement pendant la période', (tester) async {
      final day = DateTime(2026, 12, 21);
      await pumpPage(
        tester,
        me: _interim(day, day.add(const Duration(days: 1))),
      );
      expect(k('closures'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await pumpPage(
        tester,
        me: _interim(day.subtract(const Duration(days: 2)), day),
      );
      expect(k('closures'), findsNothing);
    });
  });

  group('import CashBook', () {
    testWidgets('« Importer » : Directeur et livre non archivé seulement', (
      tester,
    ) async {
      for (final (me, archived, shown) in [
        (_dir, false, true),
        (_dir, true, false),
        (_fin, false, false),
        (_cai, false, false),
      ]) {
        await pumpPage(
          tester,
          me: me,
          book: _book(archived: archived),
        );
        expect(k('import-cashbook'), shown ? findsOneWidget : findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('ouvre la page d\'import', (tester) async {
      await pumpPage(tester, size: const Size(400, 1400), scale: 1.6);
      expect(
        tester.getSize(k('import-cashbook')).height,
        greaterThanOrEqualTo(48),
      );
      await tapKey(tester, 'import-cashbook');
      expect(k('import-pick'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('liste', () {
    testWidgets('mois courant, total signé par devise, sans les supprimées', (
      tester,
    ) async {
      await seed([
        _op('a', amount: 125050),
        _op('b', kind: OpKind.sortie, amount: 25025),
        _op('c', kind: OpKind.sortie, currency: Currency.cdf, amount: 280000),
        _op('d', amount: 999999, deleted: true),
        _op('n', amount: 777, date: DateTime(2026, 11, 30)),
      ]);
      await pumpPage(tester);
      expect(text(tester, 'month-label'), 'Décembre 2026');
      expect(text(tester, 'total-usd'), '+\u00a01\u202f000,25 \$');
      expect(text(tester, 'total-cdf'), '−\u00a02\u202f800 FC');
      expect(find.text('Titre n'), findsNothing);

      expect(text(tester, 'amount-a'), '+\u00a01\u202f250,50 \$');
      expect(text(tester, 'amount-b'), '−\u00a0250,25 \$');
      expect(
        tester.widget<Text>(k('amount-a')).style!.color,
        isNot(tester.widget<Text>(k('amount-b')).style!.color),
      );
      expect(
        find.descendant(
          of: k('op-a'),
          matching: find.byIcon(Icons.arrow_downward),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: k('op-b'),
          matching: find.byIcon(Icons.arrow_upward),
        ),
        findsOneWidget,
      );
    });

    testWidgets('un change montre ses deux montants, en couleur neutre', (
      tester,
    ) async {
      await seed([
        _change('x'),
        _op('a', amount: 500),
        _op('b', kind: OpKind.sortie, amount: 100),
      ]);
      await pumpPage(tester);
      expect(
        text(tester, 'amount-x'),
        '${signedMoney(-1000, Currency.usd)} → '
        '${signedMoney(2800000, Currency.cdf)}',
      );
      expect(text(tester, 'total-usd'), signedMoney(-600, Currency.usd));
      expect(text(tester, 'total-cdf'), signedMoney(2800000, Currency.cdf));
      final icon = tester.widget<Icon>(
        find.descendant(of: k('op-x'), matching: find.byIcon(Icons.swap_horiz)),
      );
      expect(icon.semanticLabel, 'Change');
      for (final other in ['amount-a', 'amount-b']) {
        expect(icon.color, isNot(tester.widget<Text>(k(other)).style!.color));
      }
    });

    testWidgets('solde du livre, au-dessus du total du mois, à jour', (
      tester,
    ) async {
      await seed([_op('a', amount: 500)]);
      await pumpPage(tester, book: _book(usd: 123450, cdf: -280000));
      expect(find.text('Solde du livre'), findsOneWidget);
      expect(text(tester, 'balance-usd'), formatMoney(123450, Currency.usd));
      expect(text(tester, 'balance-cdf'), formatMoney(-280000, Currency.cdf));
      expect(
        tester.getTopLeft(k('balance-cdf')).dy,
        lessThan(tester.getTopLeft(find.text('Total du mois')).dy),
      );
      await tester.pumpWidget(app(_dir, _book(usd: 100)));
      await tester.pumpAndSettle();
      expect(text(tester, 'balance-usd'), '1,00 \$');
    });

    testWidgets('supprimée : barrée, signalée, sans actions', (tester) async {
      await seed([_op('d', deleted: true), _op('a')]);
      await pumpPage(tester);
      TextDecoration? deco(String t) =>
          tester.widget<Text>(find.text(t)).style!.decoration;
      expect(deco('Titre d'), TextDecoration.lineThrough);
      expect(deco('Titre a'), isNot(TextDecoration.lineThrough));
      expect(find.textContaining('Supprimée'), findsOneWidget);
      expect(k('menu-a'), findsOneWidget);
      expect(k('menu-d'), findsNothing);
    });

    testWidgets('groupées par jour, la plus récente en tête', (tester) async {
      await seed([
        _op('old', date: DateTime(2026, 12, 7)),
        _op('new1', date: DateTime(2026, 12, 21), hour: 7),
        _op('new2', date: DateTime(2026, 12, 21), hour: 9),
      ]);
      await pumpPage(tester);
      expect(find.text('Lundi 21 décembre'), findsOneWidget);
      expect(find.text('Lundi 7 décembre'), findsOneWidget);
      final ys = [
        for (final id in ['new2', 'new1', 'old'])
          tester.getTopLeft(k('op-$id')).dy,
      ];
      expect(ys[0], lessThan(ys[1]));
      expect(ys[1], lessThan(ys[2]));
    });

    testWidgets('le 1er décembre reste le 1er décembre, en décembre', (
      tester,
    ) async {
      // Saisie du 1er décembre à Kindu, telle que stockée (jour en UTC).
      final id = await OperationRepository(db, AuditLog(db)).record(
        _ws,
        _cai,
        bookId: 'b1',
        bookName: 'Caisse',
        kind: OpKind.entree,
        title: 'Premier',
        currency: Currency.usd,
        amountCents: 100,
        rateX100: 284550,
        date: DateTime(2026, 12, 1, 0, 30),
        categoryId: 'autre',
      );
      final raw = await db.doc('workspaces/$_ws/books/b1/operations/$id').get();
      expect(raw.data()!['date'], 1796083200000);
      await pumpPage(tester);
      expect(find.text('Mardi 1 décembre'), findsOneWidget);
      expect(find.text('Premier'), findsOneWidget);
      await tapKey(tester, 'month-prev');
      expect(find.text('Premier'), findsNothing);
    });

    testWidgets('auteur, catégorie et mention « intérim »', (tester) async {
      await seed([
        _op('a', category: 'loyerLocaux', interim: true),
        _op('b', category: 'inconnue'),
      ]);
      await pumpPage(tester);
      expect(find.text('Loyer & Locaux · Awa (intérim)'), findsOneWidget);
      expect(find.text('Catégorie inconnue · Awa'), findsOneWidget);
    });

    testWidgets('flèches : passé libre, jamais de mois futur', (tester) async {
      clock = DateTime(2027, 1, 5);
      await seed([_op('a'), _op('j', date: DateTime(2027, 1, 2))]);
      await pumpPage(tester);
      expect(text(tester, 'month-label'), 'Janvier 2027');
      expect(tester.widget<IconButton>(k('month-next')).onPressed, isNull);
      expect(find.text('Titre a'), findsNothing);
      await tapKey(tester, 'month-prev');
      expect(text(tester, 'month-label'), 'Décembre 2026');
      expect(find.text('Titre a'), findsOneWidget);
      expect(find.text('Titre j'), findsNothing);
      await tapKey(tester, 'month-next');
      expect(text(tester, 'month-label'), 'Janvier 2027');
      expect(tester.widget<IconButton>(k('month-next')).onPressed, isNull);
    });

    testWidgets('recherche : titre, note, catégorie, sans accent ni casse', (
      tester,
    ) async {
      await seed([
        _op('a', title: 'Réparation émetteur', amount: 1000),
        _op('b', title: 'Divers', note: 'Reçu de la SŒUR Élise'),
        _op('c', title: 'Achat', category: 'santeSocial'),
      ]);
      await pumpPage(tester);
      Future<List<String>> search(String q) async {
        await tester.enterText(k('op-search'), q);
        await tester.pumpAndSettle();
        return [
          for (final id in ['a', 'b', 'c'])
            if (k('op-$id').evaluate().isNotEmpty) id,
        ];
      }

      expect(await search('REPARATION'), ['a']);
      expect(await search(' soeur elise '), ['b']);
      expect(await search('Santé'), ['c']);
      // Le total reste celui du mois entier.
      expect(text(tester, 'total-usd'), '+\u00a030,00 \$');
      expect(await search('zzz'), isEmpty);
      expect(
        find.text('Aucune opération ne correspond à la recherche.'),
        findsOneWidget,
      );
      expect(await search(''), ['a', 'b', 'c']);
    });

    testWidgets('mois vide', (tester) async {
      await pumpPage(tester);
      expect(find.text('Aucune opération ce mois-ci.'), findsOneWidget);
      expect(text(tester, 'total-usd'), '0,00 \$');
      expect(text(tester, 'total-cdf'), '0 FC');
    });

    testWidgets('cache vide : ni « aucune opération », ni total nul', (
      tester,
    ) async {
      final c = StreamController<Loaded<List<Operation>>>();
      addTearDown(c.close);
      ops.loadedOverride = () => c.stream;
      c.add(const Loaded([], fromCache: true));
      await pumpPage(tester);
      expect(find.text(msgOfflineData), findsOneWidget);
      expect(find.text(msgNotReceived), findsOneWidget);
      expect(find.text('Aucune opération ce mois-ci.'), findsNothing);
      expect(find.text('Total du mois'), findsNothing);
      expect(k('total-usd'), findsNothing);
      expect(k('add-in'), findsOneWidget); // la saisie reste possible

      // Une saisie faite ici : montrée, toujours signalée.
      c.add(Loaded([_op('a')], fromCache: true));
      await tester.pumpAndSettle();
      expect(find.text('Titre a'), findsOneWidget);
      expect(find.text(msgOfflineData), findsOneWidget);

      // Le serveur confirme : vide veut dire « aucune ».
      c.add(const Loaded([]));
      await tester.pumpAndSettle();
      expect(find.text(msgOfflineData), findsNothing);
      expect(find.text('Aucune opération ce mois-ci.'), findsOneWidget);
      expect(text(tester, 'total-usd'), '0,00 \$');
    });

    testWidgets('document malformé : ignoré, les autres s\'affichent', (
      tester,
    ) async {
      await seed([_op('a')]);
      final bad = db.doc('workspaces/$_ws/books/b1/operations/bad');
      await bad.set({..._op('bad').toMap(), 'kind': 'zzz'});
      await pumpPage(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Impossible de charger les opérations.'), findsNothing);
      expect(find.text('Titre a'), findsOneWidget);
      expect(find.text('Titre bad'), findsNothing);
      expect(k('month-prev'), findsOneWidget);
      expect(k('add-in'), findsOneWidget);
      expect(k('total-usd'), findsOneWidget);
      expect(
        find.text('1 opération illisible — total incomplet'),
        findsOneWidget,
      );
      expect(find.text('Total du mois (total partiel)'), findsOneWidget);
    });
  });

  group('abonnement', () {
    testWidgets('un seul par mois ; l\'ancien est annulé ; rien d\'ancien '
        'affiché en attendant', (tester) async {
      final ctrls = <StreamController<List<Operation>>>[];
      ops.streamOverride = () {
        final c = StreamController<List<Operation>>();
        ctrls.add(c);
        return c.stream;
      };
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(_dir, _book()));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      ctrls[0].add([_op('a')]);
      await tester.pumpAndSettle();
      expect(find.text('Titre a'), findsOneWidget);

      await tester.pumpWidget(app(_cai, _book())); // simple reconstruction
      await tester.pumpAndSettle();
      expect(ops.months, ['w1/b1/2026-12']);
      expect(rates.subscriptions, 1);

      await tester.tap(k('month-prev'));
      await tester.pump();
      expect(ops.months.last, 'w1/b1/2026-11');
      expect(ctrls[0].hasListener, isFalse);
      expect(find.text('Titre a'), findsNothing);
      expect(k('total-usd'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(app(_cai, _book(id: 'b2')));
      await tester.pump();
      expect(ops.months.last, 'w1/b2/2026-11');
      expect(ctrls[1].hasListener, isFalse);
      await tester.pumpWidget(app(_cai, _book(id: 'b2'), ws: 'w2'));
      await tester.pump();
      expect(ops.months.last, 'w2/b2/2026-11');
      expect(rates.subscriptions, 2);
      expect(ops.months, hasLength(4));

      await tester.pumpWidget(const SizedBox());
      expect(ctrls.every((c) => !c.hasListener), isTrue);
    });
  });

  group('droits', () {
    testWidgets('Caissier : saisit, ne modifie pas', (tester) async {
      await seed([_op('a')]);
      await pumpPage(tester, me: _cai);
      expect(find.text('Entrée'), findsOneWidget);
      expect(find.text('Sortie'), findsOneWidget);
      await tapKey(tester, 'menu-a');
      expect(k('op-receipt-a'), findsOneWidget);
      for (final action in ['Modifier', 'Déplacer ou copier', 'Supprimer']) {
        expect(find.text(action), findsNothing);
      }
    });

    testWidgets('Directeur et Chargé : Modifier et Supprimer', (tester) async {
      await seed([_op('a')]);
      for (final me in [_dir, _m('fin', Role.chargeFinances)]) {
        await pumpPage(tester, me: me);
        await tapKey(tester, 'menu-a');
        expect(find.text('Modifier'), findsOneWidget);
        expect(find.text('Supprimer'), findsOneWidget);
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('intérim : boutons dans la période, lecture seule en dehors', (
      tester,
    ) async {
      await seed([_op('a')]);
      final me = _interim(DateTime(2026, 12, 20), DateTime(2026, 12, 22));
      await pumpPage(tester, me: me);
      expect(k('add-in'), findsOneWidget);

      // La période prend fin pendant que la page est ouverte.
      clock = DateTime(2026, 12, 22);
      await tapKey(tester, 'add-in');
      expect(k('op-save'), findsNothing);
      expect(k('add-in'), findsNothing);
      expect(k('add-out'), findsNothing);
      expect(k('op-a'), findsOneWidget);
      expect(find.textContaining('Fixez'), findsNothing);
    });

    testWidgets('livre archivé : lecture seule, même pour le Directeur', (
      tester,
    ) async {
      await seed([_op('a')]);
      await pumpPage(tester, book: _book(archived: true));
      expect(k('op-a'), findsOneWidget);
      expect(k('add-in'), findsNothing);
      expect(find.textContaining('Livre archivé'), findsOneWidget);
      // Prouver un encaissement passé reste possible.
      await tapKey(tester, 'menu-a');
      expect(k('op-receipt-a'), findsOneWidget);
      for (final action in ['Modifier', 'Déplacer ou copier', 'Supprimer']) {
        expect(find.text(action), findsNothing);
      }
    });

    testWidgets('sans taux : chacun sait quoi faire selon ses droits', (
      tester,
    ) async {
      const fix = "Fixez d'abord le taux du jour";
      const ask =
          "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé "
          'des finances de le fixer.';
      rates.answer = () => Stream.value(null);
      for (final (me, shown, hidden) in [
        (_dir, fix, ask),
        (_m('fin', Role.chargeFinances), fix, ask),
        (_cai, ask, fix),
        (_interim(DateTime(2026, 12, 20), DateTime(2026, 12, 22)), ask, fix),
      ]) {
        await pumpPage(tester, me: me);
        expect(find.text(shown), findsOneWidget);
        expect(find.text(hidden), findsNothing);
        expect(k('add-in'), findsNothing);
        expect(k('add-out'), findsNothing);
      }
    });

    testWidgets('taux absent du cache : inconnu, pas « à fixer »', (
      tester,
    ) async {
      rates
        ..answer = (() => Stream.value(null))
        ..fromCache = true;
      await pumpPage(tester);
      expect(find.textContaining('Fixez'), findsNothing);
      expect(find.textContaining(msgRateNotReceived), findsOneWidget);
      expect(k('add-in'), findsNothing);
    });

    testWidgets('taux en erreur : dit indisponible, pas de saisie', (
      tester,
    ) async {
      rates.answer = () => Stream.error(StateError('boom'));
      await pumpPage(tester);
      expect(find.text('Taux du jour indisponible.'), findsOneWidget);
      expect(k('add-in'), findsNothing);
    });
  });

  group('actions', () {
    testWidgets('« Entrée » et « Sortie » ouvrent leur formulaire, une fois', (
      tester,
    ) async {
      await pumpPage(tester);
      final press = tester.widget<FilledButton>(k('add-in')).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      expect(find.text('Nouvelle entrée'), findsOneWidget);
      expect(
        find.text('Taux du jour : 1 USD = 2\u202f845,50 FC'),
        findsOneWidget,
      );
      await tapKey(tester, 'op-cancel');
      await tapKey(tester, 'add-out');
      expect(find.text('Nouvelle sortie'), findsOneWidget);
    });

    testWidgets('confirmation puis échec : boutons de saisie dégagés', (
      tester,
    ) async {
      for (final size in const [Size(360, 740), Size(1200, 900)]) {
        final answer = Completer<String>();
        ops.recorded = () => answer.future;
        await pumpPage(tester, size: size);
        await tapKey(tester, 'add-in');
        await tester.enterText(k('op-title'), 'Don');
        await tester.enterText(k('op-amount'), '10');
        for (final key in ['op-currency-usd', 'op-category']) {
          await tester.ensureVisible(k(key));
          await tapKey(tester, key);
        }
        await tester.tap(find.text('Autre').last);
        await tester.pumpAndSettle();
        await tapKey(tester, 'op-save');

        void expectClear(String message) {
          expect(find.textContaining(message), findsOneWidget);
          final bar = tester.getRect(
            find
                .descendant(
                  of: find.byType(SnackBar),
                  matching: find.byType(Material),
                )
                .first,
          );
          for (final key in ['add-in', 'add-out']) {
            expect(bar.bottom, lessThanOrEqualTo(tester.getRect(k(key)).top));
            expect(k(key).hitTestable(), findsOneWidget);
          }
        }

        expectClear('Entrée « Don » de 10,00 \$ ajoutée');
        answer.completeError(const OperationException('Motif.'));
        await tester.pumpAndSettle();
        expectClear('Entrée « Don » de 10,00 \$ : motif.');
        await tester.tap(find.text('Fermer'));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('Modifier ouvre le formulaire pré-rempli, même sans taux', (
      tester,
    ) async {
      rates.answer = () => Stream.value(null);
      await seed([_op('a', title: 'Loyer', kind: OpKind.sortie)]);
      await pumpPage(tester);
      await tapKey(tester, 'menu-a');
      await tester.tap(find.text('Modifier'));
      await tester.pumpAndSettle();
      expect(find.text('Modifier la sortie'), findsOneWidget);
      expect(
        tester.widget<TextFormField>(k('op-title')).controller!.text,
        'Loyer',
      );
    });

    testWidgets('un change se supprime mais ne se modifie pas', (tester) async {
      await seed([_change('x')]);
      await pumpPage(tester);
      await tapKey(tester, 'menu-x');
      expect(find.text('Modifier'), findsNothing);
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          '${formatMoney(1000, Currency.usd)} → '
          '${formatMoney(2800000, Currency.cdf)}',
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'delete-confirm');
      expect(ops.deleted.map((o) => o.id), ['x']);
    });

    testWidgets('une opération liée à un transfert n\'a pas d\'actions', (
      tester,
    ) async {
      await seed([_op('t', transferId: 't1'), _op('a')]);
      await pumpPage(tester);
      expect(k('menu-a'), findsOneWidget);
      expect(k('menu-t'), findsNothing);
    });

    testWidgets('un paiement de facture dit où l\'annuler ; ni sa '
        'contre-écriture, ni les autres opérations', (tester) async {
      await seed([
        _op('p', paymentId: 'p1'),
        _op('r', paymentId: 'p2', kind: OpKind.sortie),
        _op('t', transferId: 't1'),
        _op('a'),
      ]);
      await pumpPage(tester);
      expect(k('menu-p'), findsNothing);
      expect(k('menu-r'), findsNothing);
      final linked = find.text(
        'Lié à une facture : annulez le paiement depuis la facture.',
      );
      expect(linked, findsOneWidget);
      expect(find.descendant(of: k('op-p'), matching: linked), findsOneWidget);
    });

    group('paiement annulé dans le mois', () {
      final linked = find.text(
        'Lié à une facture : annulez le paiement depuis la facture.',
      );

      testWidgets('entrée et contre-écriture : la phrase n\'est nulle part, '
          'même si la recherche cache la contre-écriture', (tester) async {
        await seed([
          _op('p', title: 'Encaissement', paymentId: 'p1'),
          _op('r', title: 'Retour', paymentId: 'p1', kind: OpKind.sortie),
        ]);
        await pumpPage(tester);
        expect(k('op-p'), findsOneWidget);
        expect(k('op-r'), findsOneWidget);
        expect(linked, findsNothing);
        await tester.enterText(k('op-search'), 'encaissement');
        await tester.pumpAndSettle();
        expect(k('op-p'), findsOneWidget);
        expect(k('op-r'), findsNothing);
        expect(linked, findsNothing);
      });

      testWidgets('deux paiements dont un annulé : une seule fois', (
        tester,
      ) async {
        await seed([
          _op('p', paymentId: 'p1'),
          _op('r', paymentId: 'p1', kind: OpKind.sortie),
          _op('q', paymentId: 'p2'),
        ]);
        await pumpPage(tester);
        expect(linked, findsOneWidget);
        expect(
          find.descendant(of: k('op-q'), matching: linked),
          findsOneWidget,
        );
      });

      testWidgets('contre-écriture un autre mois : la phrase reste', (
        tester,
      ) async {
        await seed([
          _op('p', paymentId: 'p1', date: DateTime.utc(2026, 11, 10)),
          _op('r', paymentId: 'p1', kind: OpKind.sortie),
        ]);
        await pumpPage(tester);
        await tapKey(tester, 'month-prev');
        expect(k('op-p'), findsOneWidget);
        expect(k('op-r'), findsNothing);
        expect(linked, findsOneWidget);
      });
    });

    Future<void> askDelete(WidgetTester tester) async {
      await tapKey(tester, 'menu-a');
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
    }

    testWidgets('Supprimer demande une confirmation', (tester) async {
      await seed([_op('a', title: 'Loyer', amount: 5000)]);
      await pumpPage(tester);
      await askDelete(tester);
      expect(find.text("Supprimer l'opération ?"), findsOneWidget);
      expect(find.textContaining('50,00 \$'), findsWidgets);
      await tapKey(tester, 'delete-cancel');
      expect(ops.deleted, isEmpty);

      await askDelete(tester);
      final press = tester.widget<FilledButton>(k('delete-confirm')).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      // La réponse ne vient jamais (hors ligne) : la page reste utilisable.
      expect(ops.deleted.map((o) => o.id), ['a']);
      expect(k('delete-confirm'), findsNothing);
      expect(k('op-a'), findsOneWidget);
    });

    group('remboursement d\'une dette', () {
      final warning = find.textContaining(
        'Cette opération est le remboursement d\'une dette : son reste dû va '
        'changer.',
      );

      testWidgets('dit avant de supprimer, seulement s\'il est lié', (
        tester,
      ) async {
        await seed([_op('a')]);
        await pumpPage(tester);
        await askDelete(tester);
        expect(warning, findsNothing);
        await tapKey(tester, 'delete-cancel');
        await db.doc('workspaces/$_ws/books/b1/debtPayments/a').set({
          'debtId': 'd1',
          'createdByUid': 'u',
          'createdAt': 1,
        });
        await askDelete(tester);
        expect(warning, findsOneWidget);
        await tapKey(tester, 'delete-confirm');
        expect(ops.deleted.map((o) => o.id), ['a']);
      });

      final unsure = find.textContaining(
        'Si cette opération rembourse une dette, son reste dû va changer.',
      );

      testWidgets('sans réponse en 500 ms : demandé, avec « si »', (
        tester,
      ) async {
        debts = _UnsureDebts(() => Completer<bool>().future);
        await seed([_op('a')]);
        await pumpPage(tester);
        await tapKey(tester, 'menu-a');
        await tester.tap(find.text('Supprimer'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 100));
        expect(k('delete-confirm'), findsNothing);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(k('delete-confirm'), findsOneWidget);
        expect(warning, findsNothing);
        expect(unsure, findsOneWidget);
      });

      testWidgets('lecture refusée : demandé, avec « si »', (tester) async {
        debts = _UnsureDebts(() async => throw StateError('refusé'));
        await seed([_op('a')]);
        await pumpPage(tester);
        await askDelete(tester);
        expect(k('delete-confirm'), findsOneWidget);
        expect(warning, findsNothing);
        expect(unsure, findsOneWidget);
      });

      testWidgets('un change n\'en est jamais un : ni lecture, ni phrase', (
        tester,
      ) async {
        var reads = 0;
        debts = _UnsureDebts(() async {
          reads++;
          throw StateError('refusé');
        });
        await seed([_change('x')]);
        await pumpPage(tester);
        await tapKey(tester, 'menu-x');
        await tester.tap(find.text('Supprimer'));
        await tester.pumpAndSettle();
        expect(k('delete-confirm'), findsOneWidget);
        expect(unsure, findsNothing);
        expect(reads, 0);
      });

      Future<void> askEdit(WidgetTester tester) async {
        await tapKey(tester, 'menu-a');
        await tester.tap(find.text('Modifier'));
        await tester.pumpAndSettle();
      }

      Future<void> type(WidgetTester tester, String key, String text) async {
        await tester.enterText(
          find.descendant(of: k(key), matching: find.byType(EditableText)),
          text,
        );
        await tester.pumpAndSettle();
      }

      testWidgets('modifier : dit si le montant ou la devise change', (
        tester,
      ) async {
        debts = _UnsureDebts(() async => true);
        await seed([_op('a')]);
        await pumpPage(tester);
        await askEdit(tester);
        expect(warning, findsNothing);
        await type(tester, 'op-title', 'Autre titre');
        expect(warning, findsNothing);
        await type(tester, 'op-amount', '7');
        expect(warning, findsOneWidget);
        await type(tester, 'op-amount', '10,00');
        expect(warning, findsNothing);
        await tapKey(tester, 'op-currency-cdf');
        expect(warning, findsOneWidget);
        await tapKey(tester, 'op-currency-usd');
        expect(warning, findsNothing);
      });

      testWidgets('modifier sans réponse : « si » ; non lié : rien', (
        tester,
      ) async {
        await seed([_op('a')]);
        for (final (answer, shown) in [
          (() async => throw StateError('refusé'), findsOneWidget),
          (() async => false, findsNothing),
        ]) {
          debts = _UnsureDebts(answer);
          await pumpPage(tester);
          await askEdit(tester);
          await type(tester, 'op-amount', '7');
          expect(warning, findsNothing);
          expect(unsure, shown);
          await tapKey(tester, 'op-cancel');
        }
      });
    });

    testWidgets('suppression refusée : messages en français', (tester) async {
      await seed([_op('a')]);
      await pumpPage(tester);
      for (final (error, message) in [
        (
          const OperationException('Cette opération est déjà supprimée.'),
          'Entrée « Titre a » de 10,00 \$ : cette opération est déjà '
              'supprimée.',
        ),
        (
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
          'Entrée « Titre a » de 10,00 \$ : action refusée. Vérifiez vos '
              "droits sur ce livre. L'opération n'a pas été supprimée.",
        ),
      ]) {
        ops.result = () async => throw error;
        await askDelete(tester);
        await tapKey(tester, 'delete-confirm');
        expect(find.text(message), findsOneWidget);
        ScaffoldMessenger.of(tester.element(k('op-a'))).clearSnackBars();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('suppression d\'un change refusée : les deux montants', (
      tester,
    ) async {
      await seed([_change('x')]);
      await pumpPage(tester);
      ops.result = () async => throw const OperationException('Refusé.');
      await tapKey(tester, 'menu-x');
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      await tapKey(tester, 'delete-confirm');
      expect(
        find.text(
          'Change « Titre x » de ${formatMoney(1000, Currency.usd)} → '
          '${formatMoney(2800000, Currency.cdf)} : refusé.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('suppression réelle : barrée et hors total', (tester) async {
      await seed([_op('a', amount: 5000), _op('b', amount: 700)]);
      final real = OperationRepository(db, AuditLog(db));
      await db
          .doc('workspaces/$_ws/books/b1')
          .set(_book().toCreateMap(lastAuditId: 'x'));
      await pumpPage(tester);
      expect(text(tester, 'total-usd'), '+\u00a057,00 \$');
      await real.delete(_ws, _dir, _op('a', amount: 5000));
      await tester.pumpAndSettle();
      expect(text(tester, 'total-usd'), '+\u00a07,00 \$');
      expect(k('menu-a'), findsNothing);
    });
  });

  group('photo', () {
    final jpg = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 4, height: 4)),
    );

    testWidgets('icône seulement s\'il y a une pièce ; attente puis image', (
      tester,
    ) async {
      final answer = Completer<Uint8List?>();
      ops.photo = () => answer.future;
      await seed([_op('a', photo: true), _op('b')]);
      await pumpPage(tester, me: _cai);
      expect(k('photo-b'), findsNothing);
      await tester.tap(k('photo-a'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      answer.complete(jpg);
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(k('photo-view'));
      expect((image.image as MemoryImage).bytes, jpg);
      await tapKey(tester, 'photo-close');
      expect(k('photo-view'), findsNothing);
      expect(k('op-a'), findsOneWidget);
    });

    testWidgets('introuvable, puis erreur et nouvel essai', (tester) async {
      ops.photo = () async => null;
      await seed([_op('a', photo: true)]);
      await pumpPage(tester);
      await tapKey(tester, 'photo-a');
      expect(find.text('Photo introuvable.'), findsOneWidget);
      await tapKey(tester, 'photo-close');

      ops.photo = () async => throw StateError('boom');
      await tapKey(tester, 'photo-a');
      expect(find.text('Impossible de charger la photo.'), findsOneWidget);
      ops.photo = () async => jpg;
      await tapKey(tester, 'photo-retry');
      expect(k('photo-view'), findsOneWidget);
    });
  });

  testWidgets('pas de débordement ; cibles d\'au moins 48 dp', (tester) async {
    await seed([
      _op(
        'a',
        title: 'Un titre vraiment long pour une opération de caisse ' * 2,
        amount: 100000000000,
        kind: OpKind.sortie,
        note: 'une note assez longue ' * 5,
        photo: true,
        interim: true,
        category: 'restaurationMission',
      ),
      _op('b', deleted: true, currency: Currency.cdf, amount: 100000000000),
    ]);
    for (final size in const [Size(360, 640), Size(1200, 800)]) {
      await pumpPage(tester, size: size, scale: 1.5);
      expect(tester.takeException(), isNull);
      for (final key in [
        'month-prev',
        'month-next',
        'add-in',
        'add-out',
        'add-exchange',
      ]) {
        final s = tester.getSize(k(key));
        expect(s.height, greaterThanOrEqualTo(48), reason: key);
        expect(s.width, greaterThanOrEqualTo(48), reason: key);
      }
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(k('menu-a'), 100, scrollable: list);
      for (final key in ['menu-a', 'photo-a']) {
        final s = tester.getSize(k(key));
        expect(s.height, greaterThanOrEqualTo(48), reason: key);
        expect(s.width, greaterThanOrEqualTo(48), reason: key);
      }
      await tester.scrollUntilVisible(k('op-b'), 100, scrollable: list);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('bouton « Change »', () {
    testWidgets('pour qui a le droit « transferts », livre ouvert', (
      tester,
    ) async {
      for (final me in [
        _dir,
        _m('fin', Role.chargeFinances),
        _cai,
        _interim(DateTime(2026, 12, 20), DateTime(2026, 12, 22)),
      ]) {
        await pumpPage(tester, me: me);
        expect(k('add-exchange'), findsOneWidget, reason: me.role.name);
        expect(find.text('Change'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('ni archivé, ni sans taux, ni sans le droit', (tester) async {
      // Livre archivé.
      await pumpPage(tester, book: _book(archived: true));
      expect(k('add-exchange'), findsNothing);
      // Intérim hors période, membre révoqué : pas de droit.
      await pumpPage(
        tester,
        me: _interim(DateTime(2026, 12, 1), DateTime(2026, 12, 5)),
      );
      expect(k('add-exchange'), findsNothing);
      expect(k('add-in'), findsNothing);
      await pumpPage(
        tester,
        me: const Member(
          uid: 'rev',
          displayName: 'Rev',
          email: 'rev@radio.cd',
          role: Role.caissier,
          status: MemberStatus.revoked,
          bookIds: ['b1'],
        ),
      );
      expect(k('add-exchange'), findsNothing);
      // Sans taux : comme les boutons « Entrée » et « Sortie ».
      rates.answer = () => Stream.value(null);
      await tester.pumpWidget(const SizedBox());
      await pumpPage(tester);
      expect(k('add-exchange'), findsNothing);
      expect(k('add-in'), findsNothing);
    });

    testWidgets('ouvre le formulaire de change, une seule fois', (
      tester,
    ) async {
      await pumpPage(tester);
      final press = tester.widget<OutlinedButton>(k('add-exchange')).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      expect(find.text('Change USD ↔ CDF'), findsOneWidget);
      expect(
        text(tester, 'ex-day-rate').replaceAll(RegExp('[\u00a0\u202f]'), ' '),
        'Taux du jour : 1 \$ = 2 845,50 FC',
      );
      await tapKey(tester, 'ex-cancel');
      expect(k('ex-save'), findsNothing);
    });

    testWidgets('la période d\'intérim finit pendant l\'affichage', (
      tester,
    ) async {
      await pumpPage(
        tester,
        me: _interim(DateTime(2026, 12, 20), DateTime(2026, 12, 22)),
      );
      clock = DateTime(2026, 12, 22);
      await tapKey(tester, 'add-exchange');
      expect(k('ex-save'), findsNothing);
      expect(k('add-exchange'), findsNothing);
    });
  });

  group('transferts', () {
    Future<void> transfer(String id, Map<String, Object?> over) =>
        db.doc('workspaces/$_ws/transfers/$id').set({
          'fromBookId': 'b1',
          'fromBookName': 'Caisse b1',
          'toBookId': 'b2',
          'toBookName': 'Caisse b2',
          'currency': 'USD',
          'amountCents': 1000,
          'note': '',
          'status': 'sent',
          'sentByUid': 'u',
          'sentByName': 'Awa',
          'sentAtMs': 1700000000000,
          'sendOpId': 'o',
          ...over,
        });

    testWidgets('« Transférer » ouvre le formulaire, une seule fois', (
      tester,
    ) async {
      await pumpPage(tester, me: _cai);
      final press = tester.widget<OutlinedButton>(k('add-transfer')).onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      expect(find.text('Depuis : Caisse b1'), findsOneWidget);
      await tapKey(tester, 'tr-cancel');
      expect(k('tr-save'), findsNothing);
    });

    testWidgets('masqué hors période, si archivé et sans taux', (tester) async {
      final late_ = _interim(DateTime(2026, 11), DateTime(2026, 12));
      await pumpPage(tester, me: late_);
      expect(k('add-transfer'), findsNothing);
      await pumpPage(tester, book: _book(archived: true));
      expect(k('add-transfer'), findsNothing);
      rates.answer = () => Stream.value(null);
      await tester.pumpWidget(const SizedBox());
      await pumpPage(tester);
      expect(k('add-transfer'), findsNothing);
    });

    testWidgets('cache vide : « en attente du réseau », pas masqué', (
      tester,
    ) async {
      transfers = _CachedTransfers(db, ops.audit);
      await pumpPage(tester);
      expect(find.text('En transit : en attente du réseau…'), findsOneWidget);
    });

    testWidgets('« En transit (n) » compte départs et arrivées', (
      tester,
    ) async {
      await pumpPage(tester);
      expect(k('in-transit'), findsNothing);
      await transfer('t1', {});
      await transfer('t2', {'fromBookId': 'b2', 'toBookId': 'b1'});
      await transfer('t3', {'status': 'received'});
      await transfer('t4', {'fromBookId': 'b2', 'toBookId': 'b3'});
      await tester.pumpAndSettle();
      expect(find.text('En transit (2)'), findsOneWidget);
      await tapKey(tester, 'in-transit');
      expect(k('receive-t2'), findsOneWidget);
      expect(k('cancel-t1'), findsOneWidget);
      await tapKey(tester, 'transfers-close');

      await transfer('bad', {'currency': 'EUR'});
      await tester.pumpAndSettle();
      expect(find.text('En transit (2, liste partielle)'), findsOneWidget);
      // Lecture seule : la liste reste ouverte à la consultation.
      await pumpPage(tester, book: _book(archived: true));
      expect(k('in-transit'), findsOneWidget);
    });

    testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
      await transfer('t1', {});
      await transfer('bad', {'currency': 'EUR'});
      await pumpPage(tester, size: const Size(360, 640), scale: 1.5);
      expect(tester.takeException(), isNull);
      for (final key in ['add-transfer', 'add-exchange']) {
        expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      }
    });
  });

  group('reçus des entrées', () {
    const refusal =
        'Un reçu a été émis pour cette entrée. Le Directeur doit d\'abord '
        'l\'annuler.';

    Future<void> putReceipt({bool cancelled = false}) => db
        .doc('workspaces/$_ws/receipts/a-1')
        .set(
          receipt(
            id: 'a-1',
            entry: true,
            sourceId: 'a',
            sourceDateMs: DateTime.utc(2026, 12, 10).millisecondsSinceEpoch,
            amountCents: 1000,
            cancelled: cancelled,
          ).toMap(),
        );

    Future<void> menu(WidgetTester tester, String id) =>
        tapKey(tester, 'menu-$id');

    testWidgets('émettre : une entrée active, ni paiement ni transfert', (
      tester,
    ) async {
      await seed([
        _op('a'),
        _op('p', paymentId: 'p1'),
        _op('t', transferId: 't1'),
        _op('s', kind: OpKind.sortie),
        _op('d', deleted: true),
      ]);
      for (final me in [_dir, _fin, _cai]) {
        await pumpPage(tester, me: me);
        await menu(tester, 'a');
        expect(k('op-receipt-a'), findsOneWidget);
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();
        for (final id in ['p', 't', 's', 'd']) {
          if (k('menu-$id').evaluate().isEmpty) continue;
          await menu(tester, id);
          expect(k('op-receipt-$id'), findsNothing, reason: id);
          await tester.tapAt(Offset.zero);
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(const SizedBox());
      }
      final day = DateTime(2026, 12, 21);
      await pumpPage(
        tester,
        me: _interim(day.subtract(const Duration(days: 2)), day),
      );
      expect(k('menu-a'), findsNothing);
    });

    testWidgets('le formulaire demande le payeur, puis émet', (tester) async {
      await seed([_op('a')]);
      await pumpPage(tester, me: _cai);
      await menu(tester, 'a');
      await tapKey(tester, 'op-receipt-a');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.enterText(k('receipt-number'), '0001/DR-RTC-MALI/2026');
      await tapKey(tester, 'receipt-submit');
      expect(find.text('Saisissez le nom du payeur.'), findsOneWidget);
      await tester.enterText(k('receipt-payer'), 'Mme Y');
      await tester.tap(k('receipt-submit'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();
      final r = (await db.doc('workspaces/$_ws/receipts/a-1').get()).data()!;
      expect((r['payer'], r['sourceKind']), ('Mme Y', 'entry'));
      expect(find.text('Reçu n° 0001/DR-RTC-MALI/2026'), findsOneWidget);
      await menu(tester, 'a');
      expect(find.text('Voir le reçu'), findsOneWidget);
      await tapKey(tester, 'op-receipt-a');
      expect(opened, ['a-1']);
    });

    testWidgets('reçu actif : ni modifier, ni supprimer, ni déplacer', (
      tester,
    ) async {
      await seed([_op('a')]);
      await putReceipt();
      await pumpPage(tester);
      for (final action in ['Modifier', 'Supprimer']) {
        await menu(tester, 'a');
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(find.text(refusal), findsOneWidget, reason: action);
        expect(find.byType(TextField), findsOneWidget); // la recherche
        await tapKey(tester, 'op-held-close');
      }
      expect(ops.deleted, isEmpty);
      await menu(tester, 'a');
      await tester.tap(find.text('Déplacer ou copier'));
      await tester.pumpAndSettle();
      expect(find.textContaining(refusal), findsOneWidget);
      expect(k('mc-move'), findsNothing);
      expect(k('mc-copy'), findsOneWidget);
      await tapKey(tester, 'mc-cancel');

      await menu(tester, 'a');
      await tester.tap(find.text('Modifier'));
      await tester.pumpAndSettle();
      await tapKey(tester, 'op-held-receipt');
      expect(opened, ['a-1']);
    });

    testWidgets('reçu annulé : l\'entrée se modifie, un autre s\'émet', (
      tester,
    ) async {
      await seed([_op('a')]);
      await putReceipt(cancelled: true);
      await pumpPage(tester);
      expect(
        find.text('Reçu n° 0151/DR/RTC-MALI/2026 (annulé)'),
        findsOneWidget,
      );
      await menu(tester, 'a');
      expect(k('op-receipt-a'), findsOneWidget);
      expect(find.text('Émettre un reçu'), findsOneWidget);
      expect(k('op-receipt-cancelled-a'), findsOneWidget);
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(find.text(refusal), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('annulation du reçu non confirmée : l\'entrée reste bloquée', (
      tester,
    ) async {
      const pending =
          'L\'annulation du reçu de cette entrée n\'est pas encore confirmée '
          'par le serveur. L\'entrée reste bloquée jusque-là.';
      await seed([_op('a')]);
      await putReceipt(cancelled: true);
      final doc = db.doc('workspaces/$_ws/receipts/a-1');
      await doc.update({'cancelStampedAt': null});
      await pumpPage(tester, size: const Size(400, 1600), scale: 1.6);
      expect(find.textContaining('annulation en attente'), findsOneWidget);
      for (final action in ['Modifier', 'Supprimer']) {
        await menu(tester, 'a');
        expect(find.text('Émettre un reçu'), findsNothing);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(find.text(pending), findsOneWidget, reason: action);
        await tapKey(tester, 'op-held-close');
      }
      await menu(tester, 'a');
      await tester.tap(find.text('Déplacer ou copier'));
      await tester.pumpAndSettle();
      expect(find.textContaining(pending), findsOneWidget);
      expect(k('mc-move'), findsNothing);
      await tapKey(tester, 'mc-cancel');
      expect(tester.takeException(), isNull);
      await menu(tester, 'a');
      await tester.tap(find.text('Modifier'));
      await tester.pumpAndSettle();
      await tapKey(tester, 'op-held-receipt');
      expect(opened, ['a-1']);

      // Le serveur date l'annulation : l'entrée se libère.
      await doc.set(
        receipt(id: 'a-1', entry: true, sourceId: 'a', cancelled: true).toMap(),
      );
      await tester.pumpAndSettle();
      await menu(tester, 'a');
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(k('op-held-dialog'), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('400 px, texte à 160 % : menu et refus tiennent', (
      tester,
    ) async {
      await seed([_op('a')]);
      await putReceipt();
      await pumpPage(tester, size: const Size(400, 1600), scale: 1.6);
      await tester.ensureVisible(k('menu-a'));
      await menu(tester, 'a');
      expect(
        tester.getSize(k('op-receipt-a')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.text('Modifier'));
      await tester.pumpAndSettle();
      for (final key in ['op-held-receipt', 'op-held-close']) {
        expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      }
      await tapKey(tester, 'op-held-close');
      await menu(tester, 'a');
      await tester.tap(find.text('Déplacer ou copier'));
      await tester.pumpAndSettle();
      expect(k('mc-move-refused'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reçus non confirmés : relus avant de toucher à l\'entrée', (
      tester,
    ) async {
      receipts = _UnsureReceipts();
      await seed([_op('a')]);
      await pumpPage(tester);
      await menu(tester, 'a');
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(find.text('Reçu inconnu.'), findsOneWidget);
      expect(k('op-held-receipt'), findsNothing);
      await tapKey(tester, 'op-held-close');
      expect(ops.deleted, isEmpty);
    });
  });
}
