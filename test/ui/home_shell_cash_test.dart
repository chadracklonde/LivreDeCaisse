import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/audit_page.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/books_page.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';

import '../helpers/fake_auth_service.dart';

const _dir = AuthUser(uid: 'dir', email: 'directeur@radio.cd');
const _cai = AuthUser(uid: 'cai', email: 'caissier@radio.cd');

const _phone = Size(360, 640);
const _desktop = Size(1200, 800);

const _msgRevoked =
    "Votre accès a été retiré. Fermez puis rouvrez l'application.";

/// Espaces insécables ramenées à des espaces simples.
String _norm(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

class _FakeWipe implements LocalWipe {
  int calls = 0;

  @override
  Future<void> wipe() async => calls++;
}

/// Compte les abonnements demandés.
class _Books extends BookRepository {
  _Books(super.db, super.audit, {super.pending});
  int watches = 0;

  /// Réponse imposée, au lieu de la base.
  Stream<Loaded<List<Book>>> Function()? answer;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) {
    watches++;
    return answer?.call() ?? super.watchBooksLoaded(ws, me);
  }
}

class _Rates extends RateRepository {
  _Rates(super.db, super.audit, {super.pending});
  int watches = 0;
  bool fromCache = false;

  @override
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) {
    watches++;
    return super
        .watchCurrentLoaded(ws)
        .map((l) => Loaded(l.value, fromCache: fromCache));
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late FakeAuthService auth;
  late CashServices cash;
  late _Books books;
  late _Rates rates;
  late _FakeWipe wipe;
  late String ws;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = FakeFirebaseFirestore();
    auth = FakeAuthService();
    wipe = _FakeWipe();
    final real = CashServices.fromFirestore(db);
    books = _Books(db, real.audit, pending: real.pendingWrites);
    rates = _Rates(db, real.audit, pending: real.pendingWrites);
    cash = CashServices(
      books: books,
      operations: real.operations,
      transfers: real.transfers,
      closures: real.closures,
      rates: rates,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
    );
    ws = await WorkspaceRepository(db)
        .createWorkspace(director: _dir, name: 'Radio', displayName: 'Awa');
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    AuthUser user = _dir,
    Size size = _desktop,
    double textScale = 1,
    LinkState link = LinkState.online,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    auth.signedInUser = user;
    await tester.pumpWidget(
      LivreDeCaisseApp(
        key: UniqueKey(), // une nouvelle ouverture de l'application
        home: AppRoot(
          services: AppServices(
            auth: auth,
            workspaces: WorkspaceRepository(db),
            session: FirestoreMemberSession(db),
            wipe: wipe,
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: cash,
            link: () => Stream.value(link),
            pendingWrites: () => cash.pendingWrites.count,
            waitForPendingWrites: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomeShell), findsOneWidget);
  }

  Future<void> putMember(
    Role role, {
    List<String> bookIds = const [],
    DateTime? from,
    DateTime? until,
  }) => db
      .doc('workspaces/$ws/members/cai')
      .set(
        Member(
          uid: 'cai',
          displayName: 'Bob',
          email: _cai.email,
          role: role,
          bookIds: bookIds,
          interimFrom: from,
          interimUntil: until,
        ).toMap(),
      );

  Future<void> putBook(String id, String name, {int usd = 0}) => db
      .doc('workspaces/$ws/books/$id')
      .set(
        Book(
          id: id,
          name: name,
          type: BookType.caisseBanque,
          color: 0xFF1565C0,
          archived: false,
          openingUsdCents: usd,
          openingCdfCents: 0,
          balanceUsdCents: usd,
          balanceCdfCents: 0,
          createdAt: DateTime.utc(2026, 12, 1),
        ).toCreateMap(lastAuditId: 'a'),
      );

  Future<void> putRate() => db.collection('workspaces/$ws/rates').add({
    'at': DateTime.utc(2026, 12, 20),
    'rateX100': 280000,
    'setByUid': 'dir',
    'setByName': 'Awa',
    'note': '',
    'lastAuditId': 'a',
  });

  /// Libellés des destinations, dans l'ordre ; vide sans navigation.
  List<String> destinations(WidgetTester tester) {
    final bar = find.byType(NavigationBar);
    if (bar.evaluate().isNotEmpty) {
      return [
        for (final d in tester.widget<NavigationBar>(bar).destinations)
          (d as NavigationDestination).label,
      ];
    }
    final rail = find.byType(NavigationRail);
    if (rail.evaluate().isEmpty) return [];
    return [
      for (final d in tester.widget<NavigationRail>(rail).destinations)
        (d.label as Text).data!,
    ];
  }

  Future<void> go(WidgetTester tester, String label) async {
    final nav = find.byWidgetPredicate(
      (w) => w is NavigationBar || w is NavigationRail,
    );
    final entry = find.descendant(of: nav, matching: find.text(label));
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  Future<void> openBook(WidgetTester tester, String id) async {
    // La liste ne construit que ce qui est proche de l'écran.
    final list = find.descendant(
      of: find.byType(BooksPage),
      matching: find.byType(ListView),
    );
    await tester.dragUntilVisible(
      find.byKey(Key('book-$id')),
      list,
      const Offset(0, -60),
    );
    await tester.ensureVisible(find.byKey(Key('book-$id')));
    await tester.pumpAndSettle();
    // En haut de la carte : elle peut être plus haute que la zone visible.
    await tester.tapAt(
      tester.getTopLeft(find.byKey(Key('book-$id'))) + const Offset(80, 40),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BookPage), findsOneWidget);
  }

  String textOf(WidgetTester tester, String key) =>
      _norm(tester.widget<Text>(find.byKey(Key(key))).data!);

  final now = DateTime.now();
  final yesterday = now.subtract(const Duration(days: 1));
  final tomorrow = now.add(const Duration(days: 1));
  final lastWeek = now.subtract(const Duration(days: 7));

  group('destinations selon les droits (cahier §3)', () {
    for (final (name, size, nav) in [
      ('étroit', _phone, NavigationBar),
      ('large', _desktop, NavigationRail),
    ]) {
      testWidgets('Directeur, $name', (tester) async {
        await pumpApp(tester, size: size);
        expect(find.byType(nav), findsOneWidget);
        expect(destinations(tester), [
          'Accueil',
          'Équipe',
          'Profil de la radio',
          'Journal',
        ]);
        expect(find.byType(BooksPage), findsOneWidget);
        expect(find.byKey(const Key('new-book')), findsOneWidget);
        expect(find.byKey(const Key('rate-edit')), findsOneWidget);
      });

      testWidgets('Chargé des finances, $name', (tester) async {
        await putMember(Role.chargeFinances);
        await pumpApp(tester, user: _cai, size: size);
        expect(find.byType(nav), findsOneWidget);
        expect(destinations(tester), ['Accueil', 'Profil de la radio']);
        expect(find.byKey(const Key('new-book')), findsNothing);
        expect(find.byKey(const Key('rate-edit')), findsOneWidget);
      });

      for (final (label, role, from, until) in [
        ('Caissier', Role.caissier, null, null),
        ('Intérim en période', Role.caissierInterim, yesterday, tomorrow),
        ('Intérim hors période', Role.caissierInterim, lastWeek, yesterday),
      ]) {
        testWidgets('$label, $name : Accueil seul, sans barre', (tester) async {
          await putMember(role, from: from, until: until);
          await pumpApp(tester, user: _cai, size: size);
          expect(destinations(tester), isEmpty);
          expect(find.byType(NavigationBar), findsNothing);
          expect(find.byType(NavigationRail), findsNothing);
          expect(find.byType(BooksPage), findsOneWidget);
          expect(find.text('Journal'), findsNothing);
          expect(find.byKey(const Key('new-book')), findsNothing);
          expect(find.byKey(const Key('rate-edit')), findsNothing);
        });
      }
    }

    testWidgets('Journal ouvre la page du journal', (tester) async {
      await books.createBook(
        ws,
        const Member(
          uid: 'dir',
          displayName: 'Awa',
          email: 'directeur@radio.cd',
          role: Role.directeur,
        ),
        name: 'Caisse principale',
        type: BookType.caisseBanque,
        color: 0xFF1565C0,
      );
      await pumpApp(tester);
      await go(tester, 'Journal');
      final page = tester.widget<AuditPage>(find.byType(AuditPage));
      expect(page.audit, same(cash.audit));
      expect(page.audit, isA<AuditLog>());
      expect(find.textContaining('a créé un livre'), findsOneWidget);
    });

    testWidgets('droit à une page perdu : retour à l\'accueil', (tester) async {
      await putMember(Role.chargeFinances);
      await pumpApp(tester, user: _cai);
      await go(tester, 'Profil de la radio');
      expect(find.byType(OrganizationPage), findsOneWidget);
      await putMember(Role.caissier);
      await tester.pumpAndSettle();
      expect(find.byType(OrganizationPage), findsNothing);
      expect(find.byType(BooksPage), findsOneWidget);
      expect(destinations(tester), isEmpty);
    });
  });

  group('saisie selon les droits', () {
    setUp(() async {
      await putBook('b1', 'Caisse principale', usd: 1000);
      await putRate();
    });

    testWidgets('intérim en période : saisie possible', (tester) async {
      await putMember(
        Role.caissierInterim,
        bookIds: ['b1'],
        from: yesterday,
        until: tomorrow,
      );
      await pumpApp(tester, user: _cai, size: _phone);
      expect(find.textContaining('lecture seule'), findsNothing);
      await openBook(tester, 'b1');
      expect(find.text('Entrée'), findsOneWidget);
      expect(find.text('Sortie'), findsOneWidget);
    });

    testWidgets('intérim hors période : lecture seule', (tester) async {
      await putMember(
        Role.caissierInterim,
        bookIds: ['b1'],
        from: lastWeek,
        until: yesterday,
      );
      await pumpApp(tester, user: _cai, size: _phone);
      expect(find.textContaining('lecture seule'), findsOneWidget);
      await openBook(tester, 'b1');
      expect(find.text('Entrée'), findsNothing);
      expect(find.text('Sortie'), findsNothing);
    });

    testWidgets('intérim prolongé, livre ouvert : la saisie apparaît', (
      tester,
    ) async {
      await putMember(
        Role.caissierInterim,
        bookIds: ['b1'],
        from: lastWeek,
        until: yesterday,
      );
      await pumpApp(tester, user: _cai);
      await openBook(tester, 'b1');
      expect(find.text('Entrée'), findsNothing);

      await putMember(
        Role.caissierInterim,
        bookIds: ['b1'],
        from: lastWeek,
        until: tomorrow,
      );
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsOneWidget);
      expect(find.text('Entrée'), findsOneWidget);
    });
  });

  group('page du livre', () {
    setUp(() async {
      await putBook('b1', 'Caisse principale');
      await putBook('b2', 'Projets');
      await putRate();
      await putMember(Role.caissier, bookIds: ['b1', 'b2']);
    });

    testWidgets('titre, taux, bandeau hors ligne et retour', (tester) async {
      await pumpApp(tester, user: _cai, link: LinkState.offline);
      await openBook(tester, 'b1');
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Caisse principale'),
        ),
        findsOneWidget,
      );
      expect(textOf(tester, 'rate-badge-text'), contains('1 USD = 2'));
      // La mention n'apparaît qu'après 1,5 s de perte continue.
      expect(find.textContaining('Hors ligne'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.textContaining('Hors ligne'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsNothing);
      expect(find.byType(BooksPage), findsOneWidget);
    });

    testWidgets('livre renommé puis archivé : l\'écran suit', (tester) async {
      await pumpApp(tester, user: _cai);
      await openBook(tester, 'b1');
      expect(find.text('Entrée'), findsOneWidget);

      await db.doc('workspaces/$ws/books/b1').update({
        'name': 'Ancienne caisse',
        'archived': true,
      });
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Ancienne caisse'),
        ),
        findsOneWidget,
      );
      expect(find.text('Livre archivé : lecture seule.'), findsOneWidget);
      expect(find.text('Entrée'), findsNothing);
    });

    testWidgets('accès retiré pendant une saisie : retour à la liste', (
      tester,
    ) async {
      await pumpApp(tester, user: _cai);
      await openBook(tester, 'b1');
      await tester.tap(find.text('Entrée'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('op-save')), findsOneWidget);

      await putMember(Role.caissier, bookIds: ['b2']);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('op-save')), findsNothing);
      expect(find.byType(BookPage), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.byKey(const Key('book-b1')), findsNothing);
      expect(find.byKey(const Key('book-b2')), findsOneWidget);
      expect(
        find.text("Ce livre ne vous est plus accessible."),
        findsOneWidget,
      );
    });

    testWidgets('livre absent du cache : la page attend le serveur', (
      tester,
    ) async {
      final answers = <StreamController<Loaded<List<Book>>>>[];
      await pumpApp(tester, user: _cai);
      books.answer = () {
        final c = StreamController<Loaded<List<Book>>>();
        answers.add(c);
        return c.stream;
      };
      await openBook(tester, 'b1');
      answers.last.add(const Loaded([], fromCache: true, incomplete: true));
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsOneWidget);
      answers.last.add(const Loaded([]));
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsNothing);
      for (final c in answers) {
        unawaited(c.close());
      }
    });

    testWidgets('membre révoqué pendant une saisie : écran du plan 1', (
      tester,
    ) async {
      await pumpApp(tester, user: _cai);
      await openBook(tester, 'b1');
      await tester.tap(find.text('Entrée'));
      await tester.pumpAndSettle();

      await db.doc('workspaces/$ws/members/cai').update({'status': 'revoked'});
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsNothing);
      expect(find.byType(BookPage), findsNothing);
      expect(find.byKey(const Key('op-save')), findsNothing);
      expect(find.text(_msgRevoked), findsOneWidget);
      expect(wipe.calls, 1);
      expect(auth.signOutCalls, 1);
    });

    testWidgets('membre révoqué sur l\'accueil : écran du plan 1', (
      tester,
    ) async {
      await pumpApp(tester, user: _cai);
      await db.doc('workspaces/$ws/members/cai').update({'status': 'revoked'});
      await tester.pumpAndSettle();
      expect(find.byType(BooksPage), findsNothing);
      expect(find.text(_msgRevoked), findsOneWidget);
      expect(wipe.calls, 1);
      expect(auth.signOutCalls, 1);
    });

    testWidgets('un rafraîchissement du membre ne réabonne rien', (
      tester,
    ) async {
      await pumpApp(tester, user: _cai);
      await openBook(tester, 'b1');
      final b = books.watches, r = rates.watches;

      await db.doc('workspaces/$ws/members/cai').update({
        'displayName': 'Bobby',
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<BookPage>(find.byType(BookPage)).me.displayName,
        'Bobby',
      );
      expect(books.watches, b);
      expect(rates.watches, r);
    });

    testWidgets('livre ajouté au membre : la liste suit', (tester) async {
      await putMember(Role.caissier, bookIds: ['b1']);
      await pumpApp(tester, user: _cai);
      expect(find.byKey(const Key('book-b2')), findsNothing);
      await putMember(Role.caissier, bookIds: ['b1', 'b2']);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('book-b2')), findsOneWidget);
    });
  });

  group('aucun débordement', () {
    for (final size in [_phone, _desktop, const Size(740, 320)]) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('${size.width}×${size.height}, texte ×$scale', (
          tester,
        ) async {
          await putBook('b1', 'Caisse principale de la radio');
          await putRate();
          await putMember(
            Role.caissierInterim,
            bookIds: ['b1'],
            from: lastWeek,
            until: yesterday,
          );
          // Un débordement ferait échouer le test (exception de rendu).
          await pumpApp(
            tester,
            size: size,
            textScale: scale,
            link: LinkState.offline,
          );
          await go(tester, 'Journal');
          await go(tester, 'Accueil');
          await openBook(tester, 'b1');
          await pumpApp(tester, user: _cai, size: size, textScale: scale);
          await openBook(tester, 'b1');
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  testWidgets('données du cache, petits écrans : aucun débordement', (
    tester,
  ) async {
    await putBook('b1', 'Caisse principale de la radio');
    await putRate();
    rates.fromCache = true;
    for (final size in [_phone, const Size(740, 320)]) {
      await pumpApp(
        tester,
        size: size,
        textScale: 1.5,
        link: LinkState.offline,
      );
      expect(find.textContaining('données de cet appareil'), findsOneWidget);
      await openBook(tester, 'b1');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('parcours complet : livre, taux, accès, entrée de 500 USD', (
    tester,
  ) async {
    await putMember(Role.caissier);
    await pumpApp(tester, size: const Size(1000, 1000));

    // Le Directeur crée un livre…
    await tester.tap(find.byKey(const Key('new-book')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('book-name')),
      'Caisse principale',
    );
    await tester.tap(find.byKey(const Key('book-save')));
    await tester.pumpAndSettle();
    expect(find.text('Caisse principale'), findsOneWidget);
    final bookDocs = await db.collection('workspaces/$ws/books').get();
    final id = bookDocs.docs.single.id;

    // … fixe le taux…
    expect(textOf(tester, 'rate-badge-text'), 'Taux du jour non fixé');
    await tester.tap(find.byKey(const Key('rate-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('rate-input')), '2800,00');
    await tester.tap(find.byKey(const Key('rate-save')));
    await tester.pumpAndSettle();
    expect(textOf(tester, 'rate-badge-text'), '1 USD = 2 800 FC');
    expect(textOf(tester, 'consolidated-total'), '0 FC');

    // … et ouvre le livre au caissier.
    await go(tester, 'Équipe');
    await tester.ensureVisible(find.byKey(const Key('books-cai')));
    await tester.tap(find.byKey(const Key('books-cai')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('book-check-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();

    // Le caissier enregistre une entrée de 500 USD.
    await pumpApp(tester, user: _cai, size: const Size(1000, 1000));
    await openBook(tester, id);
    await tester.tap(find.byKey(const Key('add-in')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('op-title')), 'Don');
    await tester.enterText(find.byKey(const Key('op-amount')), '500');
    await tester.tap(find.byKey(const Key('op-currency-usd')));
    await tester.tap(find.byKey(const Key('op-category')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ventes & Recettes').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('op-save')));
    await tester.pumpAndSettle();
    expect(find.text('Don'), findsOneWidget);
    expect(textOf(tester, 'total-usd'), '+ 500,00 \$');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    final tile = find.byKey(Key('book-$id'));
    expect(
      find.descendant(
        of: tile,
        matching: find.byWidgetPredicate(
          (w) => w is Text && _norm(w.data ?? '') == '500,00 \$',
        ),
      ),
      findsOneWidget,
    );

    // Le Directeur voit le solde du livre et le consolidé.
    await pumpApp(tester, size: const Size(1000, 1000));
    expect(
      find.descendant(
        of: tile,
        matching: find.byWidgetPredicate(
          (w) => w is Text && _norm(w.data ?? '') == '500,00 \$',
        ),
      ),
      findsOneWidget,
    );
    expect(textOf(tester, 'consolidated-total'), '1 400 000 FC');
    await tester.tap(find.byKey(const Key('currency-usd')));
    await tester.pumpAndSettle();
    expect(textOf(tester, 'consolidated-total'), '500,00 \$');

    // Le journal garde les trois actions du Directeur.
    await go(tester, 'Journal');
    expect(find.textContaining('a créé un livre'), findsOneWidget);
    expect(find.textContaining('a fixé le taux du jour'), findsOneWidget);
    expect(find.textContaining("a changé l'accès"), findsOneWidget);
  });
}
