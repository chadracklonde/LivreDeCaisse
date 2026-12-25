import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/team_page.dart';

const _ws = 'w1';

Member _m(
  String uid,
  String name,
  Role role, {
  List<String> bookIds = const [],
  MemberStatus status = MemberStatus.active,
}) => Member(
  uid: uid,
  displayName: name,
  email: '$uid@radio.cd',
  role: role,
  status: status,
  bookIds: bookIds,
);

final _director = _m('dir', 'Le Directeur', Role.directeur);

/// Dépôt qui enregistre les appels à `setAccess` ; peut les retenir ou les
/// faire échouer.
class _Books extends BookRepository {
  _Books(FirebaseFirestore db) : super(db, AuditLog(db));

  /// Appels sous la forme `uid:id1,id2`.
  final List<String> calls = [];
  Completer<void>? gate;
  Object? failure;
  Stream<List<Book>>? booksStream;
  bool streamFromCache = false;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) =>
      booksStream?.map((l) => Loaded(l, fromCache: streamFromCache)) ??
      super.watchBooksLoaded(ws, me);

  @override
  Future<void> setAccess(
    String ws,
    Member by,
    String uid,
    List<String> bookIds, {
    required List<String> previous,
  }) async {
    calls.add('$uid:${bookIds.join(',')}');
    await gate?.future;
    final f = failure;
    if (f != null) throw f;
    return super.setAccess(ws, by, uid, bookIds, previous: previous);
  }
}

Future<void> _putBook(
  FakeFirebaseFirestore db,
  String id,
  String name, {
  bool archived = false,
}) => db
    .doc('workspaces/$_ws/books/$id')
    .set(
      Book(
        id: id,
        name: name,
        type: BookType.caisseBanque,
        color: 0xFF1565C0,
        archived: archived,
        openingUsdCents: 0,
        openingCdfCents: 0,
        balanceUsdCents: 0,
        balanceCdfCents: 0,
        createdAt: DateTime.utc(2026, 12, 1),
      ).toCreateMap(lastAuditId: 'a'),
    );

void main() {
  late FakeFirebaseFirestore db;
  late _Books books;

  Future<void> putMember(Member m) =>
      db.doc('workspaces/$_ws/members/${m.uid}').set(m.toMap());

  setUp(() async {
    db = FakeFirebaseFirestore();
    books = _Books(db);
    for (final m in [
      _director,
      _m('awa', 'Awa', Role.caissier),
      _m('bob', 'Bob', Role.caissier, bookIds: ['b1', 'b2']),
      _m('chg', 'Chantal', Role.chargeFinances, bookIds: ['b1']),
      _m(
        'rev',
        'Zoé',
        Role.caissier,
        bookIds: ['b3'],
        status: MemberStatus.revoked,
      ),
    ]) {
      await putMember(m);
    }
    await _putBook(db, 'b1', 'Caisse principale');
    await _putBook(db, 'b2', 'Réserve');
    await _putBook(db, 'b3', 'Projets');
    await _putBook(db, 'bA', 'Ancien livre', archived: true);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Member? me,
    Size size = const Size(1000, 3000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: TeamPage(
            me: me ?? _director,
            team: TeamRepository(db),
            workspaces: WorkspaceRepository(db),
            workspaceId: _ws,
            books: books,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester, String uid) async {
    final f = find.byKey(Key('books-$uid'));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<List<String>> storedIds(String uid) async {
    final data = (await db.doc('workspaces/$_ws/members/$uid').get()).data()!;
    return List<String>.from(data['bookIds'] as List);
  }

  bool checked(WidgetTester tester, String id) =>
      tester.widget<CheckboxListTile>(find.byKey(Key('book-check-$id'))).value!;

  testWidgets('« Livres » : pas sur le Directeur ni sur un membre révoqué', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.byKey(const Key('books-dir')), findsNothing);
    expect(find.byKey(const Key('books-rev')), findsNothing);
    expect(find.byKey(const Key('books-awa')), findsOneWidget);
    expect(find.byKey(const Key('books-bob')), findsOneWidget);
    expect(find.byKey(const Key('books-chg')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('books-awa')),
        matching: find.text('Livres'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('un non-Directeur ne voit jamais « Livres »', (tester) async {
    await pumpPage(tester, me: _m('chg', 'Chantal', Role.chargeFinances));
    expect(find.byKey(const Key('books-awa')), findsNothing);
    expect(find.byKey(const Key('books-bob')), findsNothing);
    expect(find.text('Livres'), findsNothing);
  });

  testWidgets('la ligne indique le nombre de livres accordés', (tester) async {
    await pumpPage(tester);
    expect(
      tester.widget<Text>(find.byKey(const Key('books-count-awa'))).data,
      'Aucun livre',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('books-count-chg'))).data,
      '1 livre',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('books-count-bob'))).data,
      '2 livres',
    );
    expect(find.byKey(const Key('books-count-dir')), findsNothing);
  });

  testWidgets('cocher deux livres puis enregistrer appelle setAccess', (
    tester,
  ) async {
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    expect(find.text('Livres de Awa'), findsOneWidget);
    // Les livres archivés non accordés ne sont pas proposés.
    expect(find.byKey(const Key('book-check-bA')), findsNothing);
    expect(find.text('Ancien livre'), findsNothing);
    expect(checked(tester, 'b1'), isFalse);

    await tester.tap(find.byKey(const Key('book-check-b1')));
    await tester.tap(find.byKey(const Key('book-check-b3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();

    expect(find.text('Livres de Awa'), findsNothing);
    expect(books.calls, ['awa:b1,b3']);
    expect(await storedIds('awa'), ['b1', 'b3']);
    expect(
      tester.widget<Text>(find.byKey(const Key('books-count-awa'))).data,
      '2 livres',
    );
  });

  testWidgets('« Reprendre les livres de… » coche exactement ceux du membre', (
    tester,
  ) async {
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    await tester.tap(find.byKey(const Key('book-check-b3')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('books-copy')));
    await tester.pumpAndSettle();
    // Ni le Directeur, ni le membre lui-même, ni un membre révoqué.
    expect(find.byKey(const Key('books-copy-dir')), findsNothing);
    expect(find.byKey(const Key('books-copy-awa')), findsNothing);
    expect(find.byKey(const Key('books-copy-rev')), findsNothing);
    expect(find.byKey(const Key('books-copy-chg')), findsOneWidget);
    await tester.tap(find.byKey(const Key('books-copy-bob')));
    await tester.pumpAndSettle();

    expect(checked(tester, 'b1'), isTrue);
    expect(checked(tester, 'b2'), isTrue);
    expect(checked(tester, 'b3'), isFalse);

    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(books.calls, ['awa:b1,b2']);
  });

  testWidgets('livre archivé déjà accordé : listé grisé, conservé', (
    tester,
  ) async {
    await putMember(_m('bob', 'Bob', Role.caissier, bookIds: ['b1', 'bA']));
    await pumpPage(tester);
    await openSheet(tester, 'bob');

    expect(find.text('Ancien livre'), findsOneWidget);
    expect(find.text('Archivé'), findsOneWidget);
    expect(checked(tester, 'bA'), isTrue);

    // On décoche un autre livre : l'archivé reste accordé.
    await tester.tap(find.byKey(const Key('book-check-b1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(books.calls, ['bob:bA']);
    expect(await storedIds('bob'), ['bA']);
  });

  testWidgets('livre archivé : le décocher explicitement le retire', (
    tester,
  ) async {
    await putMember(_m('bob', 'Bob', Role.caissier, bookIds: ['b1', 'bA']));
    await pumpPage(tester);
    await openSheet(tester, 'bob');
    await tester.tap(find.byKey(const Key('book-check-bA')));
    await tester.pumpAndSettle();
    expect(checked(tester, 'bA'), isFalse);
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(books.calls, ['bob:b1']);
  });

  testWidgets('identifiants de livres disparus : signalés et conservés', (
    tester,
  ) async {
    await putMember(_m('bob', 'Bob', Role.caissier, bookIds: ['b1', 'ghost']));
    await pumpPage(tester);
    await openSheet(tester, 'bob');

    expect(find.byKey(const Key('book-check-ghost')), findsNothing);
    expect(
      find.text(
        "1 livre accordé n'existe plus ; son accès est conservé tel quel.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('book-check-b2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(books.calls, ['bob:b1,b2,ghost']);
  });

  testWidgets('double appui sur « Enregistrer » : un seul setAccess', (
    tester,
  ) async {
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    await tester.tap(find.byKey(const Key('book-check-b2')));
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('books-save'));
    await tester.tap(save);
    await tester.tap(save, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(books.calls, ['awa:b2']);
    // La page est toujours là (la feuille n'a été fermée qu'une fois).
    expect(find.byKey(const Key('books-awa')), findsOneWidget);
  });

  testWidgets('double appui sur « Livres » : une seule feuille', (
    tester,
  ) async {
    await pumpPage(tester);
    final f = find.byKey(const Key('books-awa'));
    await tester.tap(f);
    await tester.tap(f, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Livres de Awa'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(find.text('Livres de Awa'), findsNothing);
    expect(books.calls, isEmpty);
  });

  testWidgets('enregistrer ne bloque pas : feuille fermée avant la réponse', (
    tester,
  ) async {
    books.gate = Completer<void>();
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    await tester.tap(find.byKey(const Key('book-check-b1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(find.text('Livres de Awa'), findsNothing);
    expect(books.calls.length, 1);
    books.gate!.complete();
    await tester.pumpAndSettle();
    expect(await storedIds('awa'), ['b1']);
  });

  testWidgets('échec d\'envoi : message français sur la page', (tester) async {
    books.failure = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    await tester.tap(find.byKey(const Key('book-check-b1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(
      find.text(
        "Action refusée : seul le Directeur peut changer l'accès aux livres.",
      ),
      findsOneWidget,
    );
    expect(await storedIds('awa'), isEmpty);
  });

  testWidgets('CannotModifyDirector : message français', (tester) async {
    books.failure = const CannotModifyDirector();
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    await tester.tap(find.byKey(const Key('books-save')));
    await tester.pumpAndSettle();
    expect(
      find.text('Le Directeur a déjà accès à tous les livres.'),
      findsOneWidget,
    );
  });

  testWidgets('aucun livre créé : message vide, enregistrement impossible', (
    tester,
  ) async {
    books.booksStream = Stream.value(const <Book>[]);
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    expect(
      find.text(
        "Aucun livre n'a encore été créé. Créez-en un depuis l'accueil.",
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('books-save')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('liste vide du cache : ne dit pas « aucun livre créé »', (
    tester,
  ) async {
    books
      ..booksStream = Stream.value(const <Book>[])
      ..streamFromCache = true;
    await pumpPage(tester);
    await openSheet(tester, 'awa');
    expect(find.textContaining("Aucun livre n'a encore"), findsNothing);
    expect(find.text(msgNotReceived), findsOneWidget);
  });

  testWidgets('chargement puis erreur de la liste des livres', (tester) async {
    final controller = StreamController<List<Book>>();
    addTearDown(controller.close);
    books.booksStream = controller.stream;
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('books-awa')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('books-loading')), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('books-save')))
          .onPressed,
      isNull,
    );
    controller.addError(StateError('x'));
    await tester.pumpAndSettle();
    expect(
      find.text('Les livres sont indisponibles pour le moment.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('books-loading')), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('books-save')))
          .onPressed,
      isNull,
    );
  });

  for (final c in [
    (const Size(360, 640), 1.5, 'téléphone, texte ×1,5'),
    (const Size(1200, 800), 1.0, 'large'),
    (const Size(360, 640), 1.0, 'téléphone'),
  ]) {
    testWidgets('pas de débordement, cibles de 48 dp : ${c.$3}', (
      tester,
    ) async {
      await putMember(
        _m('bob', 'Bob', Role.caissier, bookIds: ['b1', 'bA', 'ghost']),
      );
      await pumpPage(tester, size: c.$1, textScale: c.$2);
      expect(tester.takeException(), isNull);
      for (final uid in ['awa', 'bob', 'chg']) {
        final f = find.byKey(Key('books-$uid'));
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        final size = tester.getSize(f);
        expect(size.height, greaterThanOrEqualTo(48));
        expect(size.width, greaterThanOrEqualTo(48));
      }
      await openSheet(tester, 'bob');
      expect(tester.takeException(), isNull);
      for (final key in [
        'book-check-b1',
        'book-check-bA',
        'books-copy',
        'books-save',
      ]) {
        final f = find.byKey(Key(key));
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        expect(tester.getSize(f).height, greaterThanOrEqualTo(48), reason: key);
      }
      await tester.tap(find.byKey(const Key('books-copy')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
