import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transfer.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/audit_page.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/books_page.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/documents_page.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';
import 'package:livre_de_caisse/ui/refused_entries_page.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/fake_auth_service.dart';
import '../helpers/gated_firestore.dart';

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

/// Un document dont le test dicte l'arrivée.
class _SlowDocs extends DocumentRepository {
  _SlowDocs(FirebaseFirestore db)
    : super(db, AuditLog(db), DirectoryRepository(db));

  final one = StreamController<Loaded<Document?>>.broadcast();

  int asked = 0;

  @override
  Stream<Loaded<Document?>> watchOne(String ws, String id) {
    asked++;
    return one.stream;
  }
}

class _SavedPdfs implements PdfPlatform {
  final saved = <(Uint8List, String)>[];

  @override
  Future<void> share(Uint8List bytes, String fileName) async {}

  @override
  Future<void> print(Uint8List bytes, String fileName) async {}

  @override
  Future<bool> save(Uint8List bytes, String fileName) async {
    saved.add((bytes, fileName));
    return true;
  }
}

void main() {
  late GatedFirestore db;
  late FakeAuthService auth;
  late CashServices cash;
  late _Books books;
  late _Rates rates;
  late _FakeWipe wipe;
  late String ws;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GatedFirestore();
    auth = FakeAuthService();
    wipe = _FakeWipe();
    final real = CashServices.fromFirestore(db);
    books = _Books(db, real.audit, pending: real.pendingWrites);
    rates = _Rates(db, real.audit, pending: real.pendingWrites);
    cash = CashServices(
      books: books,
      operations: real.operations,
      transfers: real.transfers,
      payments: real.payments,
      closures: real.closures,
      rates: rates,
      directory: real.directory,
      documents: real.documents,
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
          'Documents',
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
        expect(destinations(tester), [
          'Accueil',
          'Documents',
          'Profil de la radio',
        ]);
        expect(find.byKey(const Key('new-book')), findsNothing);
        expect(find.byKey(const Key('rate-edit')), findsOneWidget);
      });

      for (final (label, role, from, until) in [
        ('Caissier', Role.caissier, null, null),
        ('Intérim en période', Role.caissierInterim, yesterday, tomorrow),
        ('Intérim hors période', Role.caissierInterim, lastWeek, yesterday),
      ]) {
        testWidgets('$label, $name : Accueil et Documents seulement', (
          tester,
        ) async {
          await putMember(role, from: from, until: until);
          await pumpApp(tester, user: _cai, size: size);
          expect(destinations(tester), ['Accueil', 'Documents']);
          expect(find.byType(nav), findsOneWidget);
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
      expect(destinations(tester), ['Accueil', 'Documents']);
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

  // ------------------------------------------------- Assemblage (tâche 10)

  const director = Member(
    uid: 'dir',
    displayName: 'Awa',
    email: 'directeur@radio.cd',
    role: Role.directeur,
  );

  Future<Operation> recordIn(String bookId, String name) async {
    final id = await cash.operations.record(
      ws,
      director,
      bookId: bookId,
      bookName: name,
      kind: OpKind.entree,
      title: 'Don',
      currency: Currency.usd,
      amountCents: 1000,
      rateX100: 280000,
      date: DateTime.now(),
      categoryId: 'autre',
    );
    final month = await cash.operations
        .watchMonth(ws, bookId, DateTime.now().year, DateTime.now().month)
        .first;
    return month.firstWhere((o) => o.id == id);
  }

  group('actions de la caisse selon le rôle (cahier §3)', () {
    late String opId;

    setUp(() async {
      await putBook('b1', 'Caisse principale', usd: 5000);
      await putBook('b2', 'Réserve');
      await putRate();
      opId = (await recordIn('b1', 'Caisse principale')).id;
    });

    /// Aucun bouton d'écriture à l'écran, quel que soit le livre.
    void expectNoWrite() {
      for (final key in [
        'add-in',
        'add-out',
        'add-exchange',
        'add-transfer',
        'closures',
        'menu-$opId',
      ]) {
        expect(find.byKey(Key(key)), findsNothing, reason: key);
      }
    }

    Future<void> openB1(
      WidgetTester tester,
      Role role, {
      DateTime? from,
      DateTime? until,
    }) async {
      await putMember(role, bookIds: ['b1', 'b2'], from: from, until: until);
      await pumpApp(tester, user: _cai, size: _desktop);
      await openBook(tester, 'b1');
    }

    Future<void> expectActions(
      WidgetTester tester, {
      required bool write,
      required bool manage,
    }) async {
      expect(
        find.byKey(const Key('add-in')),
        write ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const Key('add-exchange')),
        write ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const Key('add-transfer')),
        write ? findsOneWidget : findsNothing,
      );
      expect(find.text('Change'), write ? findsOneWidget : findsNothing);
      expect(find.text('Transférer'), write ? findsOneWidget : findsNothing);
      expect(
        find.text('Clôtures de caisse'),
        write ? findsOneWidget : findsNothing,
      );
      // Le menu d'une opération : Modifier, Déplacer ou copier, Supprimer.
      expect(find.text('Don'), findsOneWidget);
      final menu = find.byKey(Key('menu-$opId'));
      if (!manage) {
        expect(menu, findsNothing);
        expect(find.textContaining('Déplacer'), findsNothing);
        expect(find.textContaining('Copier'), findsNothing);
        return;
      }
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Modifier'), findsOneWidget);
      expect(find.text('Déplacer ou copier'), findsOneWidget);
      expect(find.text('Supprimer'), findsOneWidget);
    }

    testWidgets('Caissier : change, transfert, clôture, jamais déplacer', (
      tester,
    ) async {
      await openB1(tester, Role.caissier);
      await expectActions(tester, write: true, manage: false);
    });

    testWidgets('Caissier par intérim en période : comme un caissier', (
      tester,
    ) async {
      await openB1(
        tester,
        Role.caissierInterim,
        from: yesterday,
        until: tomorrow,
      );
      await expectActions(tester, write: true, manage: false);
    });

    testWidgets('Caissier par intérim hors période : aucune écriture', (
      tester,
    ) async {
      await openB1(
        tester,
        Role.caissierInterim,
        from: lastWeek,
        until: yesterday,
      );
      await expectActions(tester, write: false, manage: false);
      expect(find.byKey(const Key('closures')), findsNothing);
    });

    testWidgets('Caissier par intérim pas encore commencé : aucune écriture', (
      tester,
    ) async {
      await openB1(
        tester,
        Role.caissierInterim,
        from: tomorrow,
        until: now.add(const Duration(days: 7)),
      );
      await expectActions(tester, write: false, manage: false);
      expectNoWrite();
    });

    testWidgets('membre révoqué, livre ouvert : plus aucune écriture', (
      tester,
    ) async {
      await openB1(tester, Role.caissier);
      await expectActions(tester, write: true, manage: false);
      await db.doc('workspaces/$ws/members/cai').update({'status': 'revoked'});
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsNothing);
      expect(find.text(_msgRevoked), findsOneWidget);
      expectNoWrite();
    });

    testWidgets('Caissier sans accès au livre : ni livre ni écriture', (
      tester,
    ) async {
      await putMember(Role.caissier);
      await pumpApp(tester, user: _cai, size: _desktop);
      expect(find.byKey(const Key('book-b1')), findsNothing);
      expect(find.text('Caisse principale'), findsNothing);
      expectNoWrite();
    });

    testWidgets('clôture à valider : le Caissier la voit, sans rien pouvoir y '
        'faire ; le Directeur peut', (tester) async {
      final book = (await cash.books.watchBooks(ws, director).first).firstWhere(
        (b) => b.id == 'b1',
      );
      final id = await cash.closures.submit(
        ws,
        director,
        book: book,
        countedUsdCents: 6000,
        countedCdfCents: 0,
      );
      Future<void> openClosures() async {
        await tester.tap(find.byKey(const Key('closures')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Awa'), findsWidgets);
      }

      await openB1(tester, Role.caissier);
      await openClosures();
      expect(find.byKey(Key('closure-validate-$id')), findsNothing);
      expect(find.byKey(Key('closure-delete-$id')), findsNothing);
      expect(find.text('Valider'), findsNothing);

      await pumpApp(tester, size: _desktop);
      await openBook(tester, 'b1');
      await openClosures();
      expect(find.byKey(Key('closure-validate-$id')), findsOneWidget);
      expect(find.byKey(Key('closure-delete-$id')), findsOneWidget);
    });

    testWidgets('Chargé des finances : tout, déplacer ou copier compris', (
      tester,
    ) async {
      await openB1(tester, Role.chargeFinances);
      await expectActions(tester, write: true, manage: true);
    });

    testWidgets('Directeur : tout, déplacer ou copier compris', (tester) async {
      await pumpApp(tester, size: _desktop);
      await openBook(tester, 'b1');
      await expectActions(tester, write: true, manage: true);
    });
  });

  testWidgets(
    'parcours : changes, transfert, réception, clôture validée — soldes '
    'et « en transit » justes à chaque étape',
    (tester) async {
      final chief = Member(
        uid: 'fin',
        displayName: 'Chantal',
        email: 'chef@radio.cd',
        role: Role.chargeFinances,
        bookIds: const [],
      );
      Future<Book> book(String id) async =>
          (await cash.books.watchBooks(ws, director).first).firstWhere(
            (b) => b.id == id,
          );
      Future<List<int>> balances(String id) async {
        final b = await book(id);
        return [b.balanceUsdCents, b.balanceCdfCents];
      }

      Future<List<int>> inTransit(Member who) async {
        final list = (await cash.transfers.watchInTransit(ws, who).first).value;
        return [
          inTransitCents(list, Currency.usd),
          inTransitCents(list, Currency.cdf),
        ];
      }

      late String a, b, tid;
      late Member cai, fin;
      await tester.runAsync(() async {
        // Le Directeur crée deux livres et fixe le taux (2 800 FC pour 1 $).
        a = await cash.books.createBook(
          ws,
          director,
          name: 'Caisse A',
          type: BookType.caisseEspeces,
          color: 0xFF1565C0,
          openingUsdCents: 10000,
        );
        b = await cash.books.createBook(
          ws,
          director,
          name: 'Caisse B',
          type: BookType.caisseBanque,
          color: 0xFF2E7D32,
        );
        await cash.rates.setRate(ws, director, 280000);
        expect(await balances(a), [10000, 0]);
        expect(await balances(b), [0, 0]);

        // Il ouvre A au caissier et A et B au Chargé.
        await putMember(Role.caissier, bookIds: const []);
        await cash.books.setAccess(ws, director, 'cai', [
          a,
        ], previous: const []);
        await db.doc('workspaces/$ws/members/fin').set(chief.toMap());
        await cash.books.setAccess(ws, director, 'fin', [
          a,
          b,
        ], previous: const []);
        cai = Member.fromMap(
          'cai',
          (await db.doc('workspaces/$ws/members/cai').get()).data()!,
        );
        fin = Member.fromMap(
          'fin',
          (await db.doc('workspaces/$ws/members/fin').get()).data()!,
        );
        expect(cai.bookIds, [a]);

        // Le caissier change 10 $ en 28 000 FC.
        await cash.operations.recordExchange(
          ws,
          cai,
          bookId: a,
          from: Currency.usd,
          fromAmountCents: 1000,
          to: Currency.cdf,
          toAmountCents: 2800000,
          rateX100: 280000,
          date: DateTime.now(),
        );
        expect(await balances(a), [9000, 2800000]);
        expect(await inTransit(director), [0, 0]);

        // Il envoie 5 $ vers B : ils quittent A, ne sont pas encore dans B.
        tid = await cash.transfers.send(
          ws,
          cai,
          from: await book(a),
          to: await book(b),
          currency: Currency.usd,
          amountCents: 500,
          rateX100: 280000,
          date: DateTime.now(),
        );
        expect(await balances(a), [8500, 2800000]);
        expect(await balances(b), [0, 0]);
        expect(await inTransit(director), [500, 0]);
        expect(await inTransit(cai), [500, 0]);
      });
      // L'écran du Directeur montre l'argent en transit, hors des soldes.
      await pumpApp(tester, size: _desktop);
      expect(textOf(tester, 'in-transit-usd'), '5,00 \$');
      expect(find.byKey(const Key('in-transit-cdf')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await tester.runAsync(() async {
        // Le Directeur reçoit dans B.
        final waiting =
            (await cash.transfers.watchInTransit(ws, director).first).value;
        expect(waiting.single.id, tid);
        await cash.transfers.receive(
          ws,
          director,
          waiting.single,
          to: await book(b),
          rateX100: 280000,
          date: DateTime.now(),
        );
        expect(await balances(a), [8500, 2800000]);
        expect(await balances(b), [500, 0]);
        expect(await inTransit(director), [0, 0]);
        expect(await inTransit(cai), [0, 0]);
      });
      await pumpApp(tester, size: _desktop);
      expect(find.byKey(const Key('in-transit-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await tester.runAsync(() async {
        // Le caissier soumet une clôture de A : rien ne bouge.
        final cid = await cash.closures.submit(
          ws,
          cai,
          book: await book(a),
          countedUsdCents: 8500,
          countedCdfCents: 2800000,
        );
        expect(await balances(a), [8500, 2800000]);
        final closureRef = db.doc('workspaces/$ws/books/$a/closures/$cid');
        final submitted = Closure.fromMap(
          a,
          cid,
          (await closureRef.get()).data()!,
        );
        expect(submitted.status, ClosureStatus.submitted);
        expect(
          [submitted.expectedUsdCents, submitted.expectedCdfCents],
          [8500, 2800000],
        );

        // Le Chargé la valide : le solde noté est celui du livre.
        await cash.closures.validate(ws, fin, submitted, book: await book(a));
        final validated = Closure.fromMap(
          a,
          cid,
          (await closureRef.get()).data()!,
        );
        expect(validated.status, ClosureStatus.validated);
        expect(validated.validatedByUid, 'fin');
        expect(
          [
            validated.validatedBalanceUsdCents,
            validated.validatedBalanceCdfCents,
          ],
          [8500, 2800000],
        );
        expect(await balances(a), [8500, 2800000]);
        expect(await balances(b), [500, 0]);
        expect(await inTransit(director), [0, 0]);
      });
    },
  );

  testWidgets(
    'saisie faite hors ligne puis refusée : signalée après un redémarrage',
    (tester) async {
      await putBook('b1', 'Caisse principale', usd: 1000);
      await putRate();
      await putMember(Role.caissier, bookIds: ['b1']);
      final cai = Member(
        uid: 'cai',
        displayName: 'Bob',
        email: _cai.email,
        role: Role.caissier,
        bookIds: const ['b1'],
      );
      final prefs = await SharedPreferences.getInstance();

      // Première session : l'envoi reste en suspens (hors ligne), puis
      // l'application est fermée sans que le serveur ait jamais répondu.
      //
      // Ce test joue donc une saisie jamais arrivée au serveur, pas un refus
      // par les règles (la base factice n'en a pas) : au redémarrage, la file
      // ne la trouve pas en ligne et la signale. Le refus lui-même est couvert
      // par les tests de la file (Outbox) et du dépôt.
      db.gate = Completer<void>();
      cash = CashServices.fromFirestore(db, outbox: Outbox(prefs));
      await tester.runAsync(() async {
        unawaited(
          cash.operations
              .record(
                ws,
                cai,
                bookId: 'b1',
                bookName: 'Caisse principale',
                kind: OpKind.sortie,
                title: 'Carburant',
                currency: Currency.usd,
                amountCents: 700,
                rateX100: 280000,
                date: DateTime.now(),
                categoryId: 'autre',
              )
              .then((_) {}, onError: (Object _) {}),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      expect(Outbox(prefs).pending, hasLength(1));
      expect(Outbox(prefs).refused, isEmpty);

      // Redémarrage : nouvelle file lue sur l'appareil, serveur joignable.
      db.gate = null;
      cash = CashServices.fromFirestore(db, outbox: Outbox(prefs));
      await pumpApp(tester, user: _cai, size: _desktop);
      expect(find.text("1 saisie n'a pas été acceptée"), findsOneWidget);
      await tester.tap(find.text("1 saisie n'a pas été acceptée"));
      await tester.pumpAndSettle();
      expect(find.byType(RefusedEntriesPage), findsOneWidget);
      expect(find.textContaining('Carburant'), findsOneWidget);
      expect(find.text('Caisse principale'), findsOneWidget);
    },
  );

  group('saisies d\'un intérim terminé', () {
    const readOnly = 'lecture seule';

    /// Coquille d'un intérimaire dont la période finit le 22/12/2026.
    Future<Outbox> pumpInterim(
      WidgetTester tester, {
      required List<(String uid, DateTime firedAt)> pending,
      DateTime? now,
      LinkState link = LinkState.offline,
    }) async {
      final box = Outbox(await SharedPreferences.getInstance());
      for (final (i, (uid, at)) in pending.indexed) {
        await box.add(
          OutboxEntry(
            opId: 'o$i',
            bookId: 'b1',
            bookName: 'Caisse',
            label: 'Entrée',
            dateLabel: '21/12/2026',
            firedAtMs: at.millisecondsSinceEpoch,
            byUid: uid,
          ),
        );
      }
      final outbox = Outbox(await SharedPreferences.getInstance());
      final services = CashServices.fromFirestore(db, outbox: outbox);
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: HomeShell(
            me: Member(
              uid: 'cai',
              displayName: 'Bob',
              email: _cai.email,
              role: Role.caissierInterim,
              interimFrom: DateTime(2026, 12, 1),
              interimUntil: DateTime(2026, 12, 22),
            ),
            workspaceId: ws,
            onSignOut: () {},
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: services,
            workspaces: WorkspaceRepository(db),
            link: () => Stream.value(link),
            pendingWrites: () => services.pendingWrites.count,
            waitForPendingWrites: () async {},
            now: () => now ?? DateTime(2026, 12, 23, 9),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return outbox;
    }

    final inside = DateTime(2026, 12, 21, 15);

    testWidgets('en attente d\'envoi : la date limite', (tester) async {
      await pumpInterim(
        tester,
        pending: [('cai', inside), ('cai', inside), ('autre', inside)],
      );
      expect(
        find.text(
          "2 saisies de votre intérim attendent l'envoi. Connectez-vous avant "
          'le 29/12/2026.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(readOnly), findsNothing);
    });

    testWidgets('une seule : au singulier', (tester) async {
      await pumpInterim(tester, pending: [('cai', inside)]);
      expect(
        find.textContaining("1 saisie de votre intérim attend l'envoi."),
        findsOneWidget,
      );
    });

    for (final (name, pending, now) in [
      ('file vide', <(String, DateTime)>[], null),
      ('délai passé', [('cai', inside)], DateTime(2026, 12, 29)),
      ('pas encore commencé', [('cai', inside)], DateTime(2026, 11, 30)),
      ('saisie hors période', [('cai', DateTime(2026, 12, 22))], null),
    ]) {
      testWidgets('$name : lecture seule', (tester) async {
        await pumpInterim(tester, pending: pending, now: now);
        expect(find.textContaining(readOnly), findsOneWidget);
        expect(find.textContaining("l'envoi"), findsNothing);
      });
    }

    testWidgets('envoyée : le texte s\'efface de lui-même', (tester) async {
      await db.doc('workspaces/$ws/books/b1/operations/o0').set({'x': 1});
      final box = await pumpInterim(
        tester,
        pending: [('cai', inside)],
        link: LinkState.online,
      );
      expect(box.pending, isEmpty);
      expect(find.textContaining(readOnly), findsOneWidget);
    });
  });

  group('paiement refusé', () {
    // L'aperçu réel du PDF s'anime sans fin : on laisse couler le temps.
    Future<void> flow(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> openRefused(
      WidgetTester tester, {
      DocumentRepository? documents,
    }) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('net.nfet.printing'),
        (call) async => throw PlatformException(code: 'absent'),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        ),
      );
      final box = Outbox(await SharedPreferences.getInstance());
      await box.add(
        const OutboxEntry(
          opId: 'o1',
          bookId: 'b1',
          bookName: 'Caisse',
          label: 'Paiement de 100,00 \$ sur la facture 1/X/2026',
          dateLabel: '21/12/2026',
          firedAtMs: 1,
          byUid: 'dir',
          docId: 'd1',
        ),
      );
      await box.refuse('o1');
      final real = CashServices.fromFirestore(db, outbox: box);
      cash = CashServices(
        books: real.books,
        operations: real.operations,
        transfers: real.transfers,
        payments: real.payments,
        closures: real.closures,
        rates: real.rates,
        directory: real.directory,
        documents: documents ?? real.documents,
        audit: real.audit,
        pendingWrites: real.pendingWrites,
        outbox: box,
      );
      await pumpApp(tester);
      await tester.tap(find.text("1 saisie n'a pas été acceptée"));
      await tester.pumpAndSettle();
    }

    final open = find.byKey(const Key('refused-open-invoice-o1'));

    testWidgets('ouvre la fiche de la facture, une seule fois', (tester) async {
      await db.doc('workspaces/$ws/documents/d1').set(doc().toMap());
      await openRefused(tester);
      // Deux appuis avant que la fiche ne soit là.
      final press = tester.widget<TextButton>(open).onPressed!;
      press();
      press();
      await flow(tester);
      expect(
        find.byType(DocumentDetailPage, skipOffstage: false),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settlement-badge-d1')), findsOneWidget);
    });

    testWidgets('facture absente du serveur : le dit', (tester) async {
      await openRefused(tester);
      await tester.tap(open);
      await flow(tester);
      expect(
        find.text("Cette facture n'a pas pu être ouverte."),
        findsOneWidget,
      );
      expect(find.byType(DocumentDetailPage), findsNothing);
    });

    testWidgets('sans réponse : le dit au bout de 3 secondes', (tester) async {
      final docs = _SlowDocs(db);
      await openRefused(tester, documents: docs);
      final message = find.text("Cette facture n'a pas pu être ouverte.");
      await tester.tap(open);
      await tester.tap(open);
      expect(docs.asked, 1);
      docs.one.add(const Loaded<Document?>(null, fromCache: true));
      await tester.pump(const Duration(milliseconds: 2900));
      expect(message, findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(message, findsOneWidget);
      expect(docs.one.hasListener, isFalse);
    });

    testWidgets('page quittée entre-temps : la facture ne s\'ouvre pas', (
      tester,
    ) async {
      final docs = _SlowDocs(db);
      await openRefused(tester, documents: docs);
      await tester.tap(open);
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      docs.one.add(Loaded<Document?>(doc()));
      await flow(tester);
      expect(find.byType(DocumentDetailPage), findsNothing);
      expect(find.byType(BooksPage), findsOneWidget);
    });
  });

  testWidgets(
    'documents : créer une facture, la retrouver dans la liste, l\'ouvrir '
    'et en produire le PDF',
    (tester) async {
      // L'aperçu réel du PDF s'anime sans fin : on laisse couler le temps.
      Future<void> flow() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      // Pas de moteur d'aperçu dans les tests : le plugin répond par un refus.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('net.nfet.printing'),
        (call) async => throw PlatformException(code: 'absent'),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('net.nfet.printing'),
          null,
        ),
      );
      final platform = _SavedPdfs();
      final old = pdfPlatform;
      pdfPlatform = platform;
      addTearDown(() => pdfPlatform = old);
      await pumpApp(tester);
      await go(tester, 'Documents');
      expect(find.byType(DocumentsPage), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsOneWidget);

      await tester.tap(find.byKey(const Key('new-document')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-invoice')));
      await flow();
      Finder field(String k) => find.byKey(Key(k));
      await tester.enterText(field('doc-number'), '1/DR/2026');
      await tester.enterText(field('doc-client'), 'WCS/PNKB');
      await tester.enterText(field('line-qty-0'), '3');
      await tester.enterText(field('line-designation-0'), 'Spot radio');
      await tester.enterText(field('line-price-0'), '60');
      await tester.pump();
      await tester.ensureVisible(field('doc-save'));
      await flow();
      await tester.tap(field('doc-save'));
      await flow();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await flow();

      // Dans la liste : numéro, client, total.
      expect(find.text('Facture n° 1/DR/2026'), findsOneWidget);
      expect(find.text('WCS/PNKB'), findsOneWidget);
      // Devise par défaut : le franc congolais.
      expect(
        find.textContaining(formatMoney(18000, Currency.cdf)),
        findsWidgets,
      );

      await tester.tap(find.text('Facture n° 1/DR/2026'));
      await flow();
      expect(find.byType(DocumentDetailPage), findsOneWidget);
      await tester.ensureVisible(field('detail-save'));
      await flow();
      await tester.runAsync(() async {
        await tester.tap(field('detail-save'));
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await flow();
      expect(platform.saved, hasLength(1));
      expect(String.fromCharCodes(platform.saved.single.$1.take(4)), '%PDF');
    },
  );
}
