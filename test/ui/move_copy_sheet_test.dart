import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/debt_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

import '../helpers/gated_firestore.dart';

const _ws = 'w1';
const _books = 'workspaces/$_ws/books';

Member _m(Role role, [List<String> books = const ['b1', 'b2', 'bArch']]) =>
    Member(
      uid: 'moi',
      displayName: 'Awa',
      email: 'awa@radio.cd',
      role: role,
      bookIds: books,
    );

final _dir = _m(Role.directeur, const []);
final _fin = _m(Role.chargeFinances);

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

Operation _op(
  String id, {
  String? title,
  OpKind kind = OpKind.sortie,
  int amount = 1500,
  bool deleted = false,
  String? transferId,
  bool photo = false,
}) => Operation(
  id: id,
  bookId: 'b1',
  kind: kind,
  title: title ?? 'Titre $id',
  currency: Currency.usd,
  amountCents: amount,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 10),
  categoryId: 'autre',
  note: '',
  status: deleted ? OpStatus.deleted : OpStatus.active,
  createdByUid: 'u',
  createdByName: 'Ben',
  createdAt: DateTime.utc(2026, 12, 10, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: photo,
  rev: 1,
  transferId: transferId,
  toCurrency: kind == OpKind.change ? Currency.cdf : null,
  toAmountCents: kind == OpKind.change ? 4200000 : null,
);

class _BooksRepo extends BookRepository {
  _BooksRepo(super.db, super.audit);

  Stream<Loaded<List<Book>>>? loaded;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) =>
      loaded ?? super.watchBooksLoaded(ws, me);
}

/// Un rattachement qui ne se lit pas.
class _UnreadableDebts implements DebtRepository {
  @override
  Future<bool> isRepayment(String ws, String bookId, String opId) async =>
      throw StateError('refusé');

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late GatedFirestore db;
  late CashServices cash;
  late _BooksRepo books;

  Future<void> seedBook(Book b) =>
      db.doc('$_books/${b.id}').set(b.toCreateMap(lastAuditId: 'x'));
  Future<void> seed(Operation op) =>
      db.doc('$_books/b1/operations/${op.id}').set(op.toMap());
  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc(path).get()).data()!;
  Future<int> copies([String book = 'b2']) async =>
      (await db.collection('$_books/$book/operations').get()).docs.length;

  setUp(() async {
    db = GatedFirestore();
    cash = CashServices.fromFirestore(db);
    books = _BooksRepo(db, cash.audit);
    await seedBook(_book('b1', 'Caisse'));
    await seedBook(_book('b2', 'Studio'));
    await seedBook(_book('b3', 'Réserve'));
    await seedBook(_book('bArch', 'Ancien', archived: true));
  });

  Finder k(String key) => find.byKey(Key(key));

  Future<void> pumpPage(
    WidgetTester tester, {
    Member? me,
    Size size = const Size(800, 1400),
    double scale = 1,
    String name = 'Caisse',
    DebtRepository? debts,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: BookPage(
            key: UniqueKey(),
            book: _book('b1', name),
            me: me ?? _dir,
            workspaceId: _ws,
            books: books,
            operations: cash.operations,
            transfers: cash.transfers,
            closures: cash.closures,
            rates: cash.rates,
            receipts: cash.receipts,
            debts: debts ?? cash.debts,
            onOpenReceipt: (_) {},
            now: () => DateTime(2026, 12, 21, 10),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tap(tester, k('menu-a'));
    await tap(tester, find.text('Déplacer ou copier'));
  }

  Future<void> choose(WidgetTester tester, String name) async {
    await tester.ensureVisible(k('mc-to'));
    await tester.pumpAndSettle();
    await tap(tester, k('mc-to'));
    await tap(tester, find.text(name).last);
  }

  testWidgets('menu : Directeur et Chargé, jamais le Caissier', (tester) async {
    await seed(_op('a'));
    for (final me in [_dir, _fin]) {
      await pumpPage(tester, me: me);
      await tap(tester, k('menu-a'));
      expect(find.text('Déplacer ou copier'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
    await pumpPage(tester, me: _m(Role.caissier));
    expect(k('op-a'), findsOneWidget);
    expect(k('menu-a'), findsNothing);
  });

  testWidgets('menu : ni change, ni transfert, ni opération supprimée', (
    tester,
  ) async {
    await seed(_op('x', kind: OpKind.change));
    await seed(_op('t', transferId: 't1'));
    await seed(_op('d', deleted: true));
    await pumpPage(tester);
    expect(k('menu-t'), findsNothing);
    expect(k('menu-d'), findsNothing);
    await tap(tester, k('menu-x'));
    expect(find.text('Supprimer'), findsOneWidget);
    expect(find.text('Déplacer ou copier'), findsNothing);
  });

  testWidgets(
    'remboursement d\'une dette : dit au déplacement, pas à la copie',
    (tester) async {
      final warning = find.textContaining(
        'Cette opération est le remboursement d\'une dette : son reste dû va '
        'changer.',
      );
      await seed(_op('a'));
      await db.doc('$_books/b1/debtPayments/a').set({
        'debtId': 'd1',
        'createdByUid': 'u',
        'createdAt': 1,
      });
      await pumpPage(tester);
      await openSheet(tester);
      await choose(tester, 'Studio');
      await tap(tester, k('mc-copy'));
      expect(k('mc-confirm'), findsOneWidget);
      expect(warning, findsNothing);
      await tap(tester, k('mc-confirm-cancel'));
      await tap(tester, k('mc-move'));
      expect(warning, findsOneWidget);
      await tap(tester, k('mc-confirm-cancel'));
      expect(await copies(), 0);
    },
  );

  testWidgets(
    'rattachement illisible : « si » au déplacement, pas à la copie',
    (tester) async {
      final unsure = find.textContaining(
        'Si cette opération rembourse une dette, son reste dû va changer.',
      );
      await seed(_op('a'));
      await pumpPage(tester, debts: _UnreadableDebts());
      await openSheet(tester);
      await choose(tester, 'Studio');
      await tap(tester, k('mc-copy'));
      expect(k('mc-confirm'), findsOneWidget);
      expect(unsure, findsNothing);
      await tap(tester, k('mc-confirm-cancel'));
      await tap(tester, k('mc-move'));
      expect(unsure, findsOneWidget);
    },
  );

  testWidgets('liste les autres livres ouverts et non archivés', (
    tester,
  ) async {
    await seed(_op('a'));
    for (final (me, names) in [
      (_dir, ['Réserve', 'Studio']),
      (_fin, ['Studio']),
    ]) {
      await pumpPage(tester, me: me);
      await openSheet(tester);
      final field = tester.widget<DropdownButton<String>>(
        find.byType(DropdownButton<String>),
      );
      expect([for (final i in field.items!) (i.child as Text).data], names);
      await tap(tester, k('mc-cancel'));
      expect(k('mc-to'), findsNothing);
    }
  });

  testWidgets('aucun autre livre, ou pas encore reçu', (tester) async {
    await seed(_op('a'));
    for (final (loaded, text) in [
      (const Loaded<List<Book>>([]), 'Aucun autre livre'),
      (const Loaded<List<Book>>([], fromCache: true), msgNotReceived),
      (
        const Loaded<List<Book>>([], failed: {'b2'}),
        'Impossible de charger les livres',
      ),
    ]) {
      books.loaded = Stream.value(loaded);
      await pumpPage(tester);
      await openSheet(tester);
      expect(find.textContaining(text), findsOneWidget);
      expect(tester.widget<FilledButton>(k('mc-move')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(k('mc-copy')).onPressed, isNull);
      await tap(tester, k('mc-cancel'));
    }
  });

  testWidgets('sans livre choisi, rien ne part', (tester) async {
    await seed(_op('a'));
    await pumpPage(tester);
    await openSheet(tester);
    await tap(tester, k('mc-copy'));
    expect(find.text('Choisissez le livre de destination.'), findsOneWidget);
    expect(k('mc-confirm'), findsNothing);
  });

  testWidgets('copier : confirmation qui nomme le livre, une seule copie', (
    tester,
  ) async {
    await seed(_op('a', title: 'Loyer'));
    await pumpPage(tester);
    await openSheet(tester);
    await choose(tester, 'Studio');

    // Double appui sur « Copier » : une seule confirmation.
    final copy = tester.widget<OutlinedButton>(k('mc-copy')).onPressed!;
    copy();
    copy();
    await tester.pumpAndSettle();
    expect(find.text('Copier dans « Studio » ?'), findsOneWidget);
    expect(find.textContaining('dans les deux livres'), findsOneWidget);
    await tap(tester, k('mc-confirm-cancel'));
    expect(k('mc-to'), findsOneWidget);
    expect(await copies(), 0);

    await tap(tester, k('mc-copy'));
    final ok = tester.widget<FilledButton>(k('mc-confirm')).onPressed!;
    ok();
    ok();
    await tester.pumpAndSettle();
    expect(await copies(), 1);
    expect((await doc('$_books/b2'))['balanceUsdCents'], 8500);
    expect((await doc('$_books/b1/operations/a'))['status'], 'active');
    expect(k('mc-to'), findsNothing);
    expect(k('op-a'), findsOneWidget);
    expect(find.textContaining('copiée dans « Studio »'), findsOneWidget);
  });

  testWidgets('déplacer : attend le serveur, puis barre l\'originale', (
    tester,
  ) async {
    await seed(_op('a', title: 'Loyer'));
    await pumpPage(tester, me: _fin);
    await openSheet(tester);
    await choose(tester, 'Studio');
    await tap(tester, k('mc-move'));
    expect(find.text('Déplacer vers « Studio » ?'), findsOneWidget);
    expect(find.textContaining('supprimée de « Caisse »'), findsOneWidget);

    db.gate = Completer<void>();
    await tap(tester, k('mc-confirm'));
    // La feuille se ferme sans attendre ; l'originale compte toujours.
    expect(k('mc-to'), findsNothing);
    expect(
      find.textContaining('Copie envoyée vers « Studio »'),
      findsOneWidget,
    );
    expect(find.text('Supprimée, non comptée'), findsNothing);
    expect((await doc('$_books/b1/operations/a'))['status'], 'active');

    db.gate!.complete();
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(await copies(), 1);
    expect(find.text('Supprimée, non comptée'), findsOneWidget);
    expect((await doc('$_books/b1'))['balanceUsdCents'], 11500);
    await tester.pumpAndSettle(const Duration(seconds: 4));
    expect(find.textContaining('déplacée vers « Studio »'), findsOneWidget);
  });

  testWidgets('copie refusée : le message dit que l\'originale est intacte', (
    tester,
  ) async {
    await seed(_op('a', title: 'Loyer'));
    await pumpPage(tester);
    await openSheet(tester);
    await choose(tester, 'Studio');
    await tap(tester, k('mc-move'));
    db.gate = Completer<void>();
    await tap(tester, k('mc-confirm'));
    db.gate!.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining("l'originale est intacte"), findsOneWidget);
    expect(find.textContaining('Sortie « Loyer »'), findsWidgets);
    expect((await doc('$_books/b1/operations/a'))['status'], 'active');
  });

  testWidgets('photo lente : boutons éteints, la feuille ne se ferme pas', (
    tester,
  ) async {
    final slow = _SlowPhoto(db, cash);
    cash = CashServices(
      books: cash.books,
      operations: slow,
      transfers: cash.transfers,
      payments: cash.payments,
      receipts: cash.receipts,
      closures: cash.closures,
      debts: cash.debts,
      planning: cash.planning,
      recurrences: cash.recurrences,
      alertSettings: cash.alertSettings,
      backups: cash.backups,
      rates: cash.rates,
      directory: cash.directory,
      documents: cash.documents,
      verifications: cash.verifications,
      publicProfiles: cash.publicProfiles,
      audit: cash.audit,
      pendingWrites: cash.pendingWrites,
    );
    await seed(_op('a', photo: true));
    await pumpPage(tester);
    await openSheet(tester);
    await choose(tester, 'Studio');
    await tap(tester, k('mc-copy'));
    await tester.tap(k('mc-confirm'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(k('mc-running'), findsOneWidget);
    for (final key in ['mc-cancel', 'mc-copy', 'mc-move']) {
      expect(tester.widget<ButtonStyleButton>(k(key)).onPressed, isNull);
    }
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    expect(k('mc-running'), findsOneWidget);

    // Jamais de réponse : rien n'est copié, et l'écran le dit.
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(k('mc-to'), findsNothing);
    expect(find.textContaining("n'a pas pu être lue"), findsOneWidget);
    expect(await copies(), 0);
  });

  testWidgets('aucun débordement à 360×640, texte ×1,5, noms longs', (
    tester,
  ) async {
    final long = 'Caisse des projets et partenariats de la radio communautaire'
        .padRight(60, 'x');
    expect(long.length, 60);
    await seedBook(_book('b2', long));
    await seed(_op('a', title: 'T' * 120, amount: maxAmountCents));
    for (final button in ['mc-copy', 'mc-move']) {
      await pumpPage(
        tester,
        size: const Size(360, 640),
        scale: 1.5,
        name: long,
      );
      await tester.scrollUntilVisible(
        k('menu-a'),
        100,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(k('menu-a'));
      await tester.pumpAndSettle();
      await openSheet(tester);
      await choose(tester, long);
      await tap(tester, k(button));
      expect(k('mc-confirm'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, k('mc-confirm'));
      expect(tester.takeException(), isNull);
      expect(k('mc-to'), findsNothing);
      // Les confirmations se retirent.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }
    expect(await copies(), 2);
  });

  testWidgets('échec de la suppression : message entier à 360×640 ×1,5', (
    tester,
  ) async {
    final long = 'Studio'.padRight(60, 'x');
    await seedBook(_book('b2', long));
    final failing = _FailingDelete(db, cash);
    cash = CashServices(
      books: cash.books,
      operations: failing,
      transfers: cash.transfers,
      payments: cash.payments,
      receipts: cash.receipts,
      closures: cash.closures,
      debts: cash.debts,
      planning: cash.planning,
      recurrences: cash.recurrences,
      alertSettings: cash.alertSettings,
      backups: cash.backups,
      rates: cash.rates,
      directory: cash.directory,
      documents: cash.documents,
      verifications: cash.verifications,
      publicProfiles: cash.publicProfiles,
      audit: cash.audit,
      pendingWrites: cash.pendingWrites,
    );
    await seed(_op('a', title: 'T' * 120, amount: maxAmountCents));
    await pumpPage(tester, size: const Size(360, 640), scale: 1.5);
    final page = tester.widget<BookPage>(find.byType(BookPage));
    expect(page.operations, same(failing));
    await tester.scrollUntilVisible(
      k('menu-a'),
      100,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(k('menu-a'));
    await tester.pumpAndSettle();
    await openSheet(tester);
    await choose(tester, long);
    await tap(tester, k('mc-move'));
    await tap(tester, k('mc-confirm'));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(await copies(), 1);
    final message = find.textContaining(
      "copiée, mais l'originale n'a pas pu être supprimée",
    );
    expect(message, findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(message).top, greaterThanOrEqualTo(0));
    expect(find.text('Fermer').hitTestable(), findsOneWidget);
  });
}

class _SlowPhoto extends OperationRepository {
  _SlowPhoto(FirebaseFirestore db, CashServices cash)
    : super(db, cash.audit, pending: cash.pendingWrites);

  @override
  Future<Never> loadPhoto(String ws, String bookId, String opId) =>
      Completer<Never>().future;
}

/// La copie passe, puis l'originale change avant sa suppression.
class _FailingDelete extends OperationRepository {
  _FailingDelete(this._base, CashServices cash)
    : super(_base, cash.audit, pending: cash.pendingWrites);

  final FirebaseFirestore _base;

  @override
  Future<void> commitCreation(
    WriteBatch batch,
    String ws,
    Operation op,
    String? bookName, {
    String? label,
    Future<String?> Function()? localCheck,
    void Function()? onSent,
    OutboxMove? move,
    String? docId,
    String? details,
    Future<bool> Function()? exists,
  }) async {
    await super.commitCreation(
      batch,
      ws,
      op,
      bookName,
      onSent: onSent,
      move: move,
      docId: docId,
    );
    await _base.doc('$_books/b1/operations/a').update({'rev': 2});
  }
}
