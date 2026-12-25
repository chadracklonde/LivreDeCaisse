import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/transfer_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/book_form.dart';
import 'package:livre_de_caisse/ui/books_page.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

import '../helpers/scripted_firestore.dart';

const _ws = 'w1';

Member _m(String uid, Role role, {List<String> bookIds = const []}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  bookIds: bookIds,
);

final _dir = _m('dir', Role.directeur);

Book _book(
  String id,
  String name, {
  int usd = 0,
  int cdf = 0,
  bool archived = false,
  BookType type = BookType.caisseBanque,
}) => Book(
  id: id,
  name: name,
  type: type,
  color: 0xFF1565C0,
  archived: archived,
  openingUsdCents: usd,
  openingCdfCents: cdf,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026, 1, 1),
);

class _Call {
  _Call(this.name, this.args);
  final String name;
  final Map<String, Object?> args;
}

/// Dépôt qui enregistre les appels ; `result` simule la réponse du serveur.
class _RecordingBooks extends BookRepository {
  _RecordingBooks(super.db, super.audit);

  final calls = <_Call>[];
  Future<void> Function() result = () => Completer<void>().future;
  Stream<Loaded<List<Book>>>? loaded;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) =>
      loaded ?? super.watchBooksLoaded(ws, me);

  @override
  Future<String> createBook(
    String ws,
    Member by, {
    required String name,
    required BookType type,
    required int color,
    int openingUsdCents = 0,
    int openingCdfCents = 0,
  }) async {
    calls.add(
      _Call('create', {
        'name': name,
        'type': type,
        'color': color,
        'usd': openingUsdCents,
        'cdf': openingCdfCents,
      }),
    );
    await result();
    return 'new';
  }

  @override
  Future<void> updateBook(
    String ws,
    Member by,
    String bookId, {
    String? name,
    int? color,
    bool? archived,
  }) async {
    calls.add(
      _Call('update', {
        'id': bookId,
        'name': name,
        'color': color,
        'archived': archived,
      }),
    );
    await result();
  }
}

class _Rates extends RateRepository {
  _Rates(super.db, super.audit);

  Stream<Loaded<ExchangeRate?>>? loaded;

  @override
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) =>
      loaded ?? super.watchCurrentLoaded(ws);
}

class _Summary extends StatefulWidget {
  const _Summary();

  @override
  State<_Summary> createState() => _SummaryState();
}

class _SummaryState extends State<_Summary> {
  @override
  Widget build(BuildContext context) => const Text('FACTURES');
}

void main() {
  late FakeFirebaseFirestore db;
  late _RecordingBooks books;
  late _Rates rates;
  late TransferRepository transfers;
  late List<Book> opened;

  Future<void> seed(Book b) => db
      .doc('workspaces/$_ws/books/${b.id}')
      .set(b.toCreateMap(lastAuditId: 'a'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = FakeFirebaseFirestore();
    final audit = AuditLog(db);
    books = _RecordingBooks(db, audit);
    rates = _Rates(db, audit);
    transfers = TransferRepository(db, audit, PendingWrites(), null);
    opened = [];
    await seed(_book('b1', 'Caisse principale', usd: 10000, cdf: 280000));
    await seed(_book('b2', 'Réserve secrète', usd: 7777, cdf: 0));
    await seed(_book('b3', 'Ancien livre', usd: 100000, archived: true));
  });

  Widget app(Member me, {Widget? summary}) => LivreDeCaisseApp(
    home: Scaffold(
      body: BooksPage(
        me: me,
        workspaceId: _ws,
        books: books,
        transfers: transfers,
        rates: rates,
        onOpenBook: opened.add,
        now: () => DateTime.utc(2026, 12, 21),
        summary: summary,
      ),
    ),
  );

  Future<void> pumpPage(
    WidgetTester tester,
    Member me, {
    Size size = const Size(800, 1000),
    Widget? summary,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(me, summary: summary));
    await tester.pumpAndSettle();
  }

  Future<void> setRate() async {
    await rates.setRate(_ws, _dir, 280000);
  }

  String total(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('un caissier ouvert sur b1 ne voit que b1', (tester) async {
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));

    expect(find.text('Caisse principale'), findsOneWidget);
    expect(find.text('Réserve secrète'), findsNothing);
    expect(find.text('Ancien livre'), findsNothing);
    expect(find.textContaining(formatMoney(7777, Currency.usd)), findsNothing);
    expect(find.byKey(const Key('new-book')), findsNothing);
  });

  group('résumé des factures', () {
    const summary = _Summary();

    testWidgets('sous le solde consolidé puis les livres', (tester) async {
      await pumpPage(tester, _dir, summary: summary);
      double top(Finder f) => tester.getTopLeft(f).dy;
      final y = top(find.byType(_Summary));
      expect(y, greaterThan(top(find.text('Solde consolidé'))));
      final livre = top(find.byKey(const Key('book-b1')));
      expect(livre, greaterThan(top(find.text('Solde consolidé'))));
      expect(y, greaterThan(livre));
    });

    testWidgets('membre sans livre : affiché quand même', (tester) async {
      await pumpPage(tester, _m('cai', Role.caissier), summary: summary);
      expect(find.byType(_Summary), findsOneWidget);
    });

    testWidgets(
      'le solde consolidé reste affiché quand le bandeau hors ligne disparaît',
      (tester) async {
        // Comme Firestore : un flux partagé, qui ne redonne pas la dernière
        // valeur à un abonné arrivé après.
        final taux = StreamController<Loaded<ExchangeRate?>>.broadcast();
        final livres = StreamController<Loaded<List<Book>>>();
        rates.loaded = taux.stream;
        books.loaded = livres.stream;
        await tester.pumpWidget(app(_dir));
        final liste = [_book('b1', 'Caisse principale', cdf: 280000)];

        livres.add(Loaded(liste, fromCache: true));
        await tester.pump();
        await tester.pump();
        taux.add(
          Loaded(
            ExchangeRate(
              id: 't',
              rateX100: 280000,
              at: DateTime.utc(2026, 12, 21),
              setByName: 'Nom dir',
              note: '',
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('consolidated-total')), findsOneWidget);

        // Le serveur confirme : le bandeau placé au-dessus s'en va.
        livres.add(Loaded(liste));
        await tester.pumpAndSettle();

        expect(find.byType(OfflineNotice), findsNothing);
        expect(find.byKey(const Key('consolidated-total')), findsOneWidget);
      },
    );

    testWidgets('livres illisibles : affiché quand même', (tester) async {
      books.loaded = Stream.error(StateError('refusé'));
      await pumpPage(tester, _dir, summary: summary);
      expect(
        find.text('Impossible de charger les livres. Réessayez.'),
        findsOneWidget,
      );
      expect(find.byType(_Summary), findsOneWidget);
    });

    testWidgets('l\'avis hors ligne qui part ne le recrée pas', (tester) async {
      final ctrl = StreamController<Loaded<List<Book>>>();
      addTearDown(ctrl.close);
      books.loaded = ctrl.stream;
      ctrl.add(Loaded([_book('b1', 'Caisse')], fromCache: true));
      await pumpPage(tester, _dir, summary: summary);
      expect(find.byType(OfflineNotice), findsOneWidget);
      final state = tester.state(find.byType(_Summary));
      ctrl.add(Loaded([_book('b1', 'Caisse')]));
      await tester.pumpAndSettle();
      expect(find.byType(OfflineNotice), findsNothing);
      expect(tester.state(find.byType(_Summary)), same(state));
    });
  });

  testWidgets('état vide pour un membre sans livre', (tester) async {
    await pumpPage(tester, _m('cai', Role.caissier));
    expect(
      find.text(
        'Aucun livre ne vous est attribué. Demandez au Directeur de vous en '
        'attribuer un.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'seul livre archivé : « aucun livre actif », pas « aucun livre »',
    (tester) async {
      await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b3']));
      expect(
        find.text('Aucun livre actif ne vous est attribué.'),
        findsOneWidget,
      );
      expect(find.textContaining('Aucun livre ne vous'), findsNothing);
      expect(find.text('Ancien livre'), findsNothing);
    },
  );

  testWidgets('le Directeur voit tout (sauf archivés) et « Nouveau livre »', (
    tester,
  ) async {
    await pumpPage(tester, _dir);
    expect(find.text('Caisse principale'), findsOneWidget);
    expect(find.text('Réserve secrète'), findsOneWidget);
    expect(find.text('Ancien livre'), findsNothing);
    expect(find.text('Nouveau livre'), findsOneWidget);
  });

  testWidgets('Chargé et Caissier n\'ont pas « Nouveau livre »', (
    tester,
  ) async {
    await pumpPage(tester, _m('fin', Role.chargeFinances, bookIds: ['b1']));
    expect(find.text('Nouveau livre'), findsNothing);
    expect(find.byKey(const Key('edit-b1')), findsNothing);
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));
    expect(find.text('Nouveau livre'), findsNothing);
  });

  testWidgets('consolidé : somme des seuls livres affichés, taux appliqué', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'displayCurrency': 'USD'});
    await setRate();
    await pumpPage(tester, _dir);
    // b1 + b2 (b3 archivé exclu) : 17777 USD-cents + 280000 CDF-cents.
    final expected = consolidateCents(
      usdCents: 17777,
      cdfCents: 280000,
      into: Currency.usd,
      rateX100: 280000,
    );
    expect(
      total(tester, 'consolidated-total'),
      formatMoney(expected, Currency.usd),
    );
    expect(find.text('Taux du jour non fixé'), findsNothing);

    // Un caissier sur b1 seul : b2 n'entre pas dans son total.
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));
    final only1 = consolidateCents(
      usdCents: 10000,
      cdfCents: 280000,
      into: Currency.usd,
      rateX100: 280000,
    );
    expect(
      total(tester, 'consolidated-total'),
      formatMoney(only1, Currency.usd),
    );
  });

  testWidgets('afficher les archivés les inclut dans le consolidé', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'displayCurrency': 'USD'});
    await setRate();
    await pumpPage(tester, _dir);
    await tester.tap(find.byKey(const Key('show-archived')));
    await tester.pumpAndSettle();
    expect(find.text('Ancien livre'), findsOneWidget);
    final expected = consolidateCents(
      usdCents: 117777,
      cdfCents: 280000,
      into: Currency.usd,
      rateX100: 280000,
    );
    expect(
      total(tester, 'consolidated-total'),
      formatMoney(expected, Currency.usd),
    );
  });

  testWidgets('bascule USD ↔ CDF : recalcul et mémorisation', (tester) async {
    await setRate();
    await pumpPage(tester, _dir);
    await tester.tap(find.byKey(const Key('currency-cdf')));
    await tester.pumpAndSettle();
    final cdf = consolidateCents(
      usdCents: 17777,
      cdfCents: 280000,
      into: Currency.cdf,
      rateX100: 280000,
    );
    expect(total(tester, 'consolidated-total'), formatMoney(cdf, Currency.cdf));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('displayCurrency'), 'CDF');

    // Au prochain affichage, le choix est repris.
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, _dir);
    expect(total(tester, 'consolidated-total'), formatMoney(cdf, Currency.cdf));
  });

  testWidgets('devise d\'affichage : CDF par défaut sans préférence', (
    tester,
  ) async {
    await setRate();
    await pumpPage(tester, _dir);
    final cdf = consolidateCents(
      usdCents: 17777,
      cdfCents: 280000,
      into: Currency.cdf,
      rateX100: 280000,
    );
    expect(total(tester, 'consolidated-total'), formatMoney(cdf, Currency.cdf));
  });

  testWidgets('devise d\'affichage : la préférence USD mémorisée l\'emporte', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'displayCurrency': 'USD'});
    await setRate();
    await pumpPage(tester, _dir);
    final usd = consolidateCents(
      usdCents: 17777,
      cdfCents: 280000,
      into: Currency.usd,
      rateX100: 280000,
    );
    expect(total(tester, 'consolidated-total'), formatMoney(usd, Currency.usd));
  });

  testWidgets('sans taux : devises séparées et « Taux du jour non fixé »', (
    tester,
  ) async {
    await pumpPage(tester, _dir);
    expect(find.text('Taux du jour non fixé'), findsOneWidget);
    expect(find.byKey(const Key('consolidated-total')), findsNothing);
    expect(total(tester, 'consolidated-usd'), formatMoney(17777, Currency.usd));
    expect(
      total(tester, 'consolidated-cdf'),
      formatMoney(280000, Currency.cdf),
    );
  });

  group('hors ligne', () {
    const noBook = [
      'Aucun livre ne vous est attribué. Demandez au Directeur de vous en '
          'attribuer un.',
      'Aucun livre pour le moment. Créez le premier avec « Nouveau livre ».',
    ];

    testWidgets('cache vide : ni « aucun livre », ni solde nul', (
      tester,
    ) async {
      await setRate();
      for (final me in [
        _dir,
        _m('cai', Role.caissier, bookIds: ['b1']),
      ]) {
        final c = StreamController<Loaded<List<Book>>>();
        books.loaded = c.stream;
        c.add(const Loaded([], fromCache: true, incomplete: true));
        await tester.pumpWidget(const SizedBox());
        await pumpPage(tester, me);
        for (final m in noBook) {
          expect(find.text(m), findsNothing);
        }
        expect(find.text(msgOfflineData), findsOneWidget);
        expect(find.text(msgNotReceived), findsOneWidget);
        expect(find.byKey(const Key('consolidated-total')), findsNothing);

        c.add(const Loaded([])); // le serveur confirme
        await tester.pumpAndSettle();
        expect(find.text(msgOfflineData), findsNothing);
        expect(find.text(noBook[me == _dir ? 1 : 0]), findsOneWidget);
        unawaited(c.close());
      }
    });

    testWidgets('livre pas encore reçu : « total partiel »', (tester) async {
      await setRate();
      final b1 = _book('b1', 'Caisse principale', usd: 10000);
      final c = StreamController<Loaded<List<Book>>>();
      addTearDown(c.close);
      books.loaded = c.stream;
      c.add(Loaded([b1], fromCache: true, incomplete: true));
      await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1', 'b2']));
      expect(find.text('Caisse principale'), findsOneWidget);
      expect(find.textContaining('total partiel'), findsOneWidget);
      expect(find.text(msgOfflineData), findsOneWidget);
      c.add(Loaded([b1]));
      await tester.pumpAndSettle();
      expect(find.textContaining('total partiel'), findsNothing);
      expect(find.text(msgOfflineData), findsNothing);
    });

    testWidgets('livre illisible ignoré : « total partiel »', (tester) async {
      await setRate();
      books.loaded = Stream.value(
        Loaded([_book('b1', 'Caisse principale', usd: 10000)], skipped: 1),
      );
      await pumpPage(tester, _dir);
      expect(find.textContaining('total partiel'), findsOneWidget);
      expect(find.text('Caisse principale'), findsOneWidget);
    });

    testWidgets('taux vide du cache ou en erreur : pas « non fixé »', (
      tester,
    ) async {
      rates.loaded = Stream.value(const Loaded(null, fromCache: true));
      await pumpPage(tester, _dir);
      expect(find.text('Taux du jour non fixé'), findsNothing);
      expect(find.text(msgRateNotReceived), findsOneWidget);

      rates.loaded = Stream.error(StateError('boom'));
      await tester.pumpWidget(const SizedBox());
      await pumpPage(tester, _dir);
      expect(find.text('Taux du jour non fixé'), findsNothing);
      expect(find.text('Taux indisponible'), findsOneWidget);
      expect(total(tester, 'consolidated-usd'), isNotEmpty);
    });
  });

  group('en transit', () {
    Future<void> transfer(
      String id, {
      String from = 'b1',
      String to = 'b2',
      String currency = 'USD',
      int amount = 1000,
      String status = 'sent',
    }) => db.doc('workspaces/$_ws/transfers/$id').set({
      'fromBookId': from,
      'fromBookName': 'Caisse principale',
      'toBookId': to,
      'toBookName': 'Réserve secrète',
      'currency': currency,
      'amountCents': amount,
      'note': '',
      'status': status,
      'sentByUid': 'u',
      'sentByName': 'Awa',
      'sentAtMs': 1700000000000,
      'sendOpId': 'o',
    });
    Finder k(String key) => find.byKey(Key(key));

    testWidgets('total par devise des transferts envoyés visibles', (
      tester,
    ) async {
      await pumpPage(tester, _dir);
      expect(k('in-transit-card'), findsNothing);

      await transfer('t1');
      await transfer('t2', from: 'b2', to: 'b1', amount: 250);
      await transfer('t3', from: 'b2', to: 'b3', amount: 5);
      await transfer('t4', status: 'received');
      await transfer('t5', status: 'cancelled');
      await tester.pumpAndSettle();
      expect(find.text('En transit'), findsOneWidget);
      expect(total(tester, 'in-transit-usd'), formatMoney(1255, Currency.usd));
      expect(k('in-transit-cdf'), findsNothing);

      await transfer('t6', currency: 'CDF', amount: 700);
      // b1 et b2 : le transfert entre les deux ne compte qu'une fois.
      final both = _m('cai', Role.caissier, bookIds: ['b1', 'b2']);
      await pumpPage(tester, both);
      expect(total(tester, 'in-transit-usd'), formatMoney(1255, Currency.usd));
      expect(total(tester, 'in-transit-cdf'), formatMoney(700, Currency.cdf));
      await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));
      expect(total(tester, 'in-transit-usd'), formatMoney(1250, Currency.usd));
      await pumpPage(tester, _m('cai', Role.caissier));
      expect(k('in-transit-card'), findsNothing);
    });

    testWidgets('cache vide : inconnu, pas « aucun »', (tester) async {
      final scripted = ScriptedFirestore();
      transfers = TransferRepository(
        scripted,
        AuditLog(scripted),
        PendingWrites(),
        null,
      );
      scripted.emitQuery('workspaces/$_ws/transfers', {}, cache: true);
      await pumpPage(tester, _dir);
      expect(k('in-transit-card'), findsOneWidget);
      expect(k('in-transit-unknown'), findsOneWidget);
      expect(find.text(msgNotReceived), findsOneWidget);
      scripted.emitQuery('workspaces/$_ws/transfers', {});
      await tester.pumpAndSettle();
      expect(k('in-transit-card'), findsNothing);
    });

    testWidgets('archiver un livre d\'où part un transfert : averti', (
      tester,
    ) async {
      await transfer('t1');
      await pumpPage(tester, _dir);
      for (final (id, warned) in [('b1', true), ('b2', false)]) {
        await tester.ensureVisible(k('edit-$id'));
        await tester.tap(k('edit-$id'));
        await tester.pumpAndSettle();
        expect(k('archive-transfers'), findsNothing);
        await tester.ensureVisible(k('book-archived'));
        await tester.tap(k('book-archived'));
        await tester.pumpAndSettle();
        expect(k('archive-transfers'), warned ? findsOneWidget : findsNothing);
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('transfert illisible : « total partiel »', (tester) async {
      await transfer('t1');
      await transfer('bad', currency: 'EUR');
      await pumpPage(tester, _dir);
      expect(find.text('En transit (total partiel)'), findsOneWidget);
      expect(
        find.text('1 transfert illisible — total incomplet'),
        findsOneWidget,
      );
      expect(total(tester, 'in-transit-usd'), formatMoney(1000, Currency.usd));
    });

    testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await transfer('t1', amount: 100000000000);
      await transfer('t2', currency: 'CDF', amount: 100000000000);
      await transfer('bad', currency: 'EUR');
      await pumpPage(tester, _dir, size: const Size(360, 640));
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Sortie de l'écran puis revenue, la carte garde son total.
      await tester.drag(find.byType(ListView), const Offset(0, 500));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('archivés masqués ; interrupteur réservé au Directeur', (
    tester,
  ) async {
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1', 'b3']));
    expect(find.text('Ancien livre'), findsNothing);
    expect(find.text('Afficher les archivés'), findsNothing);

    await pumpPage(tester, _dir);
    expect(find.text('Afficher les archivés'), findsOneWidget);
  });

  testWidgets('toucher une ligne appelle onOpenBook', (tester) async {
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));
    await tester.tap(find.byKey(const Key('book-b1')));
    expect(opened.map((b) => b.id), ['b1']);
  });

  testWidgets('se réabonne quand les livres ouverts changent', (tester) async {
    await pumpPage(tester, _m('cai', Role.caissier, bookIds: ['b1']));
    expect(find.text('Réserve secrète'), findsNothing);
    await tester.pumpWidget(
      app(_m('cai', Role.caissier, bookIds: ['b1', 'b2'])),
    );
    await tester.pumpAndSettle();
    expect(find.text('Réserve secrète'), findsOneWidget);
    await tester.pumpWidget(app(_m('cai', Role.caissier, bookIds: ['b2'])));
    await tester.pumpAndSettle();
    expect(find.text('Caisse principale'), findsNothing);
    expect(find.text('Réserve secrète'), findsOneWidget);
  });

  testWidgets('aucun débordement à 360×640 et 1200×800', (tester) async {
    await setRate();
    for (final size in const [Size(360, 640), Size(1200, 800)]) {
      await pumpPage(tester, _dir, size: size);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('currency-cdf')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('cibles tactiles d\'au moins 48 dp', (tester) async {
    await pumpPage(tester, _dir, size: const Size(360, 1400));
    for (final key in ['new-book', 'edit-b1', 'currency-usd', 'currency-cdf']) {
      final size = tester.getSize(find.byKey(Key(key)));
      expect(size.height, greaterThanOrEqualTo(48), reason: key);
      expect(size.width, greaterThanOrEqualTo(48), reason: key);
    }
  });

  group('formulaire', () {
    Future<void> openForm(WidgetTester tester, {Book? existing}) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showBookForm(
                  context,
                  existing: existing,
                  books: books,
                  workspaceId: _ws,
                  me: _dir,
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

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('book-save')));
      await tester.pumpAndSettle();
    }

    testWidgets('soldes d\'ouverture : prévient qu\'ils sont définitifs', (
      tester,
    ) async {
      const help =
          "Les soldes d'ouverture ne peuvent plus être modifiés après la "
          'création du livre.';
      await openForm(tester);
      expect(find.text(help), findsOneWidget);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      await openForm(tester, existing: _book('b1', 'Caisse'));
      expect(find.text('Modifier le livre'), findsOneWidget);
      expect(find.text(help), findsNothing);
    });

    testWidgets('exige un nom', (tester) async {
      await openForm(tester);
      await save(tester);
      expect(find.text('Saisissez le nom du livre.'), findsOneWidget);
      expect(books.calls, isEmpty);
    });

    testWidgets('refuse un nom de 61 caractères, accepte 60', (tester) async {
      await openForm(tester);
      await tester.enterText(find.byKey(const Key('book-name')), 'a' * 61);
      await save(tester);
      expect(
        find.text('Le nom ne peut pas dépasser 60 caractères.'),
        findsOneWidget,
      );
      expect(books.calls, isEmpty);
      await tester.enterText(find.byKey(const Key('book-name')), 'a' * 60);
      await save(tester);
      expect(books.calls.single.args['name'], 'a' * 60);
    });

    testWidgets('refuse des soldes d\'ouverture mal saisis', (tester) async {
      await openForm(tester);
      await tester.enterText(find.byKey(const Key('book-name')), 'Caisse');
      for (final bad in ['abc', '-5', '1,234', '2000000000,00']) {
        await tester.enterText(find.byKey(const Key('opening-usd')), bad);
        await save(tester);
        expect(find.text('Montant invalide.'), findsOneWidget, reason: bad);
      }
      await tester.enterText(find.byKey(const Key('opening-usd')), '');
      await tester.enterText(find.byKey(const Key('opening-cdf')), '12.5.0');
      await save(tester);
      expect(find.text('Montant invalide.'), findsOneWidget);
      expect(books.calls, isEmpty);
    });

    testWidgets('création : createBook, fermeture immédiate', (tester) async {
      await openForm(tester);
      await tester.enterText(find.byKey(const Key('book-name')), '  Caisse  ');
      await tester.enterText(find.byKey(const Key('opening-usd')), '1 250,50');
      await tester.enterText(find.byKey(const Key('opening-cdf')), '');
      await save(tester);
      // Le futur ne se termine jamais (hors ligne) : le formulaire se ferme.
      expect(find.byKey(const Key('book-name')), findsNothing);
      final c = books.calls.single;
      expect(c.name, 'create');
      expect(c.args['name'], 'Caisse');
      expect(c.args['type'], BookType.caisseBanque);
      expect(c.args['usd'], 125050);
      expect(c.args['cdf'], 0);
    });

    testWidgets('propose les 4 types et une palette de couleurs', (
      tester,
    ) async {
      await openForm(tester);
      await tester.tap(find.byKey(const Key('book-type')));
      await tester.pumpAndSettle();
      for (final t in BookType.values) {
        expect(find.text(t.labelFr), findsWidgets);
      }
      await tester.tap(find.text(BookType.capitalProjets.labelFr).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('color-2')));
      await tester.enterText(find.byKey(const Key('book-name')), 'Projet');
      await save(tester);
      expect(books.calls.single.args['type'], BookType.capitalProjets);
      expect(books.calls.single.args['color'], bookColors[2]);
    });

    testWidgets('modification : updateBook avec les champs changés', (
      tester,
    ) async {
      await openForm(tester, existing: _book('b1', 'Caisse principale'));
      expect(find.byKey(const Key('opening-usd')), findsNothing);
      await tester.enterText(find.byKey(const Key('book-name')), 'Nouveau nom');
      await tester.tap(find.byKey(const Key('book-archived')));
      await save(tester);
      final c = books.calls.single;
      expect(c.name, 'update');
      expect(c.args['id'], 'b1');
      expect(c.args['name'], 'Nouveau nom');
      expect(c.args['archived'], true);
      expect(c.args['color'], isNull);
    });

    testWidgets('échec différé : message en français, sans bloquer', (
      tester,
    ) async {
      books.result = () async => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
      await openForm(tester);
      await tester.enterText(find.byKey(const Key('book-name')), 'Caisse');
      await save(tester);
      await tester.pump();
      expect(
        find.text("Action refusée : vous n'avez pas ce droit."),
        findsOneWidget,
      );
    });
  });
}
