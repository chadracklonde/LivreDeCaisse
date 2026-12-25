import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/closures_page.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/operation_form.dart';

const _ws = 'w1';
const _bookPath = 'workspaces/$_ws/books/b1';

Member _m(String uid, Role role, {DateTime? from, DateTime? until}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  interimFrom: from,
  interimUntil: until,
  bookIds: const ['b1'],
);

final _dir = _m('dir', Role.directeur);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);

/// 100 $ et 200 FC au livre.
Book _book({String name = 'Caisse', bool archived = false}) => Book(
  id: 'b1',
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 20000,
  balanceUsdCents: 10000,
  balanceCdfCents: 20000,
  createdAt: DateTime.utc(2026, 1, 1),
);

class _Closures extends ClosureRepository {
  _Closures(FirebaseFirestore db) : super(db, AuditLog(db), PendingWrites());

  Stream<Loaded<List<Closure>>> Function()? list;
  Future<void> Function()? answer;
  int validated = 0;

  @override
  Stream<Loaded<List<Closure>>> watchForBook(
    String ws,
    String bookId, {
    int limit = 50,
  }) => list?.call() ?? super.watchForBook(ws, bookId, limit: limit);

  @override
  Future<void> validate(String ws, Member by, Closure c, {required Book book}) {
    validated++;
    return answer?.call() ?? super.validate(ws, by, c, book: book);
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late _Closures closures;

  setUp(() async {
    db = FakeFirebaseFirestore();
    closures = _Closures(db);
    await db.doc(_bookPath).set(_book().toCreateMap(lastAuditId: 'a'));
  });

  Future<void> put(
    String id, {
    String by = 'cai',
    int usd = 9500,
    int at = 1700000000000,
    Map<String, Object?> over = const {},
  }) => db.doc('$_bookPath/closures/$id').set({
    ...Closure(
      id: id,
      bookId: 'b1',
      expectedUsdCents: 10000,
      expectedCdfCents: 20000,
      countedUsdCents: usd,
      countedCdfCents: 20000,
      billsUsd: usd == 9500 ? const {50: 1, 20: 2, 5: 1} : const {},
      billsCdf: const {},
      note: 'Monnaie',
      status: ClosureStatus.submitted,
      submittedByUid: by,
      submittedByName: 'Nom $by',
      submittedAsInterim: false,
      submittedAtMs: at,
      rev: 1,
    ).toMap(),
    ...over,
  });

  const done = <String, Object?>{
    'status': 'validated',
    'validatedByUid': 'dir',
    'validatedByName': 'Nom dir',
    'validatedAtMs': 1700000100000,
    'validatedBalanceUsdCents': 9000,
    'validatedBalanceCdfCents': 20000,
    'rev': 2,
  };

  Finder k(String key) => find.byKey(Key(key));
  String plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');
  String all(WidgetTester tester, Finder of) => tester
      .widgetList<Text>(
        find.descendant(of: of, matching: find.byType(Text), matchRoot: true),
      )
      .map((t) => plain(t.data ?? ''))
      .join('\n');

  Future<void> open(
    WidgetTester tester,
    Member me, {
    Book? book,
    Size size = const Size(800, 2000),
    double scale = 1,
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
              onPressed: () => showClosuresPage(
                context,
                book: book ?? _book(),
                me: me,
                workspaceId: _ws,
                books: BookRepository(db, AuditLog(db)),
                closures: closures,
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

  Future<Map<String, dynamic>> stored(String id) async =>
      (await db.doc('$_bookPath/closures/$id').get()).data()!;

  testWidgets('statuts, écarts, billets et solde de contrôle', (tester) async {
    await put('c1');
    await put('c2', at: 1700000000001, over: done);
    await put('c3', at: 1700000000002, over: {'status': 'deleted', 'rev': 2});
    await open(tester, _cai);
    expect(all(tester, k('closure-status-c1')), 'À valider');
    expect(all(tester, k('closure-status-c2')), 'Validée');
    expect(all(tester, k('closure-status-c3')), 'Supprimée');
    final first = all(tester, k('closure-c1'));
    expect(first, contains('USD : 95,00 \$ comptés, 100,00 \$ attendus'));
    expect(first, contains('Écart : − 5,00 \$ (manque)'));
    expect(first, contains('Écart : aucun'));
    expect(first, contains('Billets : 1 × 50 \$, 2 × 20 \$, 1 × 5 \$'));
    expect(first, contains('Soumise par Nom cai'));
    expect(first, contains('Monnaie'));
    // Le solde du livre est encore l'attendu : rien de plus à dire.
    expect(first, isNot(contains('Solde actuel')));
    final second = all(tester, k('closure-c2'));
    expect(second, contains('Validée par Nom dir'));
    expect(
      second,
      contains('Solde à la validation : 90,00 \$, écart : + 5,00 \$'),
    );
    // Un Caissier ne valide ni ne supprime.
    expect(find.text('Valider'), findsNothing);
    expect(find.text('Supprimer'), findsNothing);
  });

  testWidgets('boutons selon le rôle, l\'auteur et le statut', (tester) async {
    await put('c1');
    await put('mine', by: 'fin');
    await put('yours', by: 'dir');
    await put('ok', over: done);
    await put('gone', over: {'status': 'deleted', 'rev': 2});

    await open(tester, _fin);
    expect(k('closure-validate-c1'), findsOneWidget);
    expect(k('closure-validate-yours'), findsOneWidget);
    expect(k('closure-validate-mine'), findsNothing);
    expect(k('closure-delete-mine'), findsOneWidget);
    expect(find.textContaining('Un autre responsable'), findsOneWidget);
    for (final id in ['ok', 'gone']) {
      expect(k('closure-validate-$id'), findsNothing);
      expect(k('closure-delete-$id'), findsNothing);
    }

    await open(tester, _dir);
    for (final id in ['c1', 'mine', 'yours']) {
      expect(k('closure-validate-$id'), findsOneWidget);
      expect(k('closure-delete-$id'), findsOneWidget);
    }
    expect(find.textContaining('Un autre responsable'), findsNothing);
  });

  testWidgets('valider : l\'écart vient du solde du moment, qui est noté', (
    tester,
  ) async {
    await put('c1');
    await open(tester, _fin);
    // Le livre bouge après la soumission, pendant que la liste est ouverte.
    await db.doc(_bookPath).update({'balanceUsdCents': 9000});
    await tester.pumpAndSettle();
    expect(
      all(tester, k('closure-control-c1-usd')),
      'Solde actuel : 90,00 \$, écart : + 5,00 \$ (excédent)',
    );
    await tapKey(tester, 'closure-validate-c1');
    final question = all(tester, find.byType(AlertDialog));
    expect(question, contains('Solde actuel du livre : 90,00 \$'));
    expect(question, contains('Écart USD : + 5,00 \$ (excédent)'));
    await tapKey(tester, 'closure-confirm');
    final c = await stored('c1');
    expect(c['status'], 'validated');
    expect(c['validatedBalanceUsdCents'], 9000);
    expect(find.text('Clôture validée.'), findsOneWidget);
    expect(k('closure-validate-c1'), findsNothing);
    final book = (await db.doc(_bookPath).get()).data()!;
    expect(book['balanceUsdCents'], 9000);
  });

  testWidgets('le solde bouge pendant la question : rien ne part', (
    tester,
  ) async {
    await put('c1');
    await open(tester, _fin);
    await tapKey(tester, 'closure-validate-c1');
    await db.doc(_bookPath).update({'balanceCdfCents': 1});
    await tester.pumpAndSettle();
    await tapKey(tester, 'closure-confirm');
    expect(find.textContaining('vient de changer'), findsOneWidget);
    expect(closures.validated, 0);
    expect((await stored('c1'))['status'], 'submitted');
  });

  testWidgets('supprimer : « Retour » n\'écrit rien, puis confirmé', (
    tester,
  ) async {
    await put('c1');
    await open(tester, _fin);
    await tapKey(tester, 'closure-delete-c1');
    await tapKey(tester, 'closure-back');
    expect((await stored('c1'))['status'], 'submitted');
    await tapKey(tester, 'closure-delete-c1');
    await tapKey(tester, 'closure-confirm');
    expect((await stored('c1'))['status'], 'deleted');
    expect(all(tester, k('closure-status-c1')), 'Supprimée');
  });

  testWidgets('hors ligne : bouton éteint ; après un refus, il revient', (
    tester,
  ) async {
    final reply = Completer<void>();
    closures.answer = () => reply.future;
    await put('c1');
    await open(tester, _fin);
    await tapKey(tester, 'closure-validate-c1');
    final confirm = tester.getCenter(k('closure-confirm'));
    await tester.tapAt(confirm);
    await tester.tapAt(confirm);
    await tester.pumpAndSettle();
    bool enabled() =>
        tester.widget<FilledButton>(k('closure-validate-c1')).enabled;
    expect(enabled(), isFalse);
    expect(closures.validated, 1);
    // Sans réponse du serveur, rien ne dit que c'est validé.
    expect(find.text('Clôture validée.'), findsNothing);
    await tester.pump(acknowledgementGrace);
    await tester.pumpAndSettle();
    expect(
      find.text('Validation enregistrée, en attente du réseau.'),
      findsOneWidget,
    );
    expect(find.text('Clôture validée.'), findsNothing);
    reply.completeError(const OperationException('Validation refusée : test.'));
    await tester.pumpAndSettle();
    expect(enabled(), isTrue);
    expect(find.textContaining('validation refusée : test.'), findsOneWidget);
  });

  testWidgets('échec sans motif : le message parle de la clôture', (
    tester,
  ) async {
    for (final (code, text) in [
      ('unavailable', "la clôture n'a pas été validée. Réessayez au retour"),
      ('internal', "la clôture n'a pas été validée. Réessayez."),
    ]) {
      closures.answer = () async =>
          throw FirebaseException(plugin: 'cloud_firestore', code: code);
      await put('c1');
      await open(tester, _fin);
      await tapKey(tester, 'closure-validate-c1');
      await tapKey(tester, 'closure-confirm');
      expect(find.textContaining(text), findsOneWidget);
      expect(find.textContaining("L'opération"), findsNothing);
      expect(find.textContaining('en attente du réseau'), findsNothing);
    }
  });

  testWidgets('compter la caisse depuis la liste', (tester) async {
    await open(tester, _cai);
    expect(find.text('Aucune clôture pour ce livre.'), findsOneWidget);
    await tapKey(tester, 'closure-new');
    await tester.enterText(k('cl-total-usd'), '100');
    await tester.enterText(k('cl-total-cdf'), '200');
    await tapKey(tester, 'cl-save');
    await tapKey(tester, 'closure-confirm');
    expect(find.text('À valider'), findsOneWidget);
  });

  testWidgets('livre archivé ou intérim fini : pas de nouvelle clôture', (
    tester,
  ) async {
    await put('c1');
    await db.doc(_bookPath).update({'archived': true});
    await open(tester, _fin, book: _book(archived: true));
    expect(k('closure-new'), findsNothing);
    expect(find.textContaining('Livre archivé'), findsOneWidget);
    // Celle qui attendait se valide encore.
    expect(k('closure-validate-c1'), findsOneWidget);

    await db.doc(_bookPath).update({'archived': false});
    await open(
      tester,
      _m(
        'int',
        Role.caissierInterim,
        from: DateTime(2020),
        until: DateTime(2021),
      ),
    );
    expect(k('closure-new'), findsNothing);
    expect(k('closure-c1'), findsOneWidget);
  });

  testWidgets('clôture illisible : signalée, le reste s\'affiche', (
    tester,
  ) async {
    await put('c1');
    await put('bad', over: {'status': 'autre'});
    await open(tester, _cai);
    expect(k('closure-c1'), findsOneWidget);
    expect(
      all(tester, k('closures-partial')),
      '1 clôture illisible — liste incomplète',
    );
  });

  testWidgets('cache vide : « pas encore reçues » ; erreur : « Réessayer »', (
    tester,
  ) async {
    closures.list = () => Stream.value(const Loaded([], fromCache: true));
    await open(tester, _cai);
    expect(find.text(msgNotReceived), findsOneWidget);
    expect(find.textContaining('Aucune clôture'), findsNothing);

    closures.list = () => Stream.error(StateError('boom'));
    await open(tester, _cai);
    expect(find.textContaining('Impossible de charger'), findsOneWidget);
    closures.list = null;
    await tapKey(tester, 'closures-retry');
    expect(find.text('Aucune clôture pour ce livre.'), findsOneWidget);
  });

  testWidgets('au-delà de 50 : « Voir plus »', (tester) async {
    for (var i = 0; i < 51; i++) {
      await put('c$i', at: 1700000000000 + i);
    }
    await open(tester, _cai);
    expect(k('closure-c50'), findsOneWidget);
    await tester.scrollUntilVisible(
      k('closures-more'),
      1000,
      scrollable: find.byType(Scrollable).first,
    );
    expect(k('closure-c0'), findsNothing);
    await tapKey(tester, 'closures-more');
    await tester.scrollUntilVisible(
      k('closure-c0'),
      1000,
      scrollable: find.byType(Scrollable).first,
    );
    expect(k('closures-more'), findsNothing);
  });

  testWidgets('aucun débordement à 360×640, texte ×1,5', (tester) async {
    final long = 'x' * 100;
    await db.doc(_bookPath).update({
      'name': 'Caisse des émissions du soir '.padRight(60, 'x'),
      'balanceUsdCents': -maxAmountCents,
    });
    await put(
      'c1',
      over: {
        'submittedByName': long,
        'submittedAsInterim': true,
        'countedCdfCents': maxAmountCents,
        'note': 'Monnaie rendue aux invités. ' * 17,
      },
    );
    await open(tester, _fin, size: const Size(360, 640), scale: 1.5);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      k('closure-validate-c1'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
    for (final key in ['closure-validate-c1', 'closure-delete-c1']) {
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
    }
    await tapKey(tester, 'closure-validate-c1');
    expect(k('closure-confirm'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'closure-confirm');
    expect(tester.takeException(), isNull);
    expect(closures.validated, 1);
  });
}
