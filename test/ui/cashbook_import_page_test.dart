import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/closure_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/cashbook_import_page.dart';

import '../domain/cashbook_fixtures.dart';
import '../helpers/checked_operations.dart';
import '../helpers/import_firestore.dart';

const _ws = 'w1';

Member _m({Role role = Role.directeur}) => Member(
  uid: 'dir',
  displayName: 'Nom dir',
  email: 'dir@radio.cd',
  role: role,
  bookIds: const ['b1', 'b2'],
);

Book _book(String id, {int cdf = 0, bool archived = false}) => Book(
  id: id,
  name: 'Caisse $id',
  type: BookType.caisseEspeces,
  color: 0xFF1565C0,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: cdf,
  balanceUsdCents: 0,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026),
);

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

class _Books extends BookRepository {
  _Books(super.db, super.audit);

  Object? failure;

  @override
  Future<Book?> fromServer(String ws, String id) async {
    if (failure case final e?) throw e;
    return super.fromServer(ws, id);
  }
}

class _Closures extends ClosureRepository {
  _Closures(FirebaseFirestore db, AuditLog audit)
    : super(db, audit, PendingWrites());

  bool broken = false;

  @override
  Stream<Loaded<List<Closure>>> watchSubmitted(
    String ws,
    String bookId, {
    int limit = 20,
  }) => broken
      ? Stream.error(_error('permission-denied'))
      : super.watchSubmitted(ws, bookId, limit: limit);
}

void main() {
  late ImportFirestore db;
  late CheckedOperations ops;
  late _Books books;
  late _Closures closures;
  late Uint8List? file;
  late Member me;
  late Book open;
  late bool gone;

  Future<void> putBook(Book b) => db
      .doc('workspaces/$_ws/books/${b.id}')
      .set(b.toCreateMap(lastAuditId: 'x'));
  Future<void> putRate(int rateX100) => db.doc('workspaces/$_ws/rates/r1').set({
    'at': Timestamp.fromMillisecondsSinceEpoch(1),
    'rateX100': rateX100,
    'setByUid': 'dir',
    'setByName': 'Nom dir',
    'note': '',
    'lastAuditId': 'x',
  });
  Future<int> balance([String b = 'b1']) async =>
      (await db.doc('workspaces/$_ws/books/$b').get())
              .data()!['balanceCdfCents']
          as int;
  Future<List<Map<String, dynamic>>> saved([String b = 'b1']) async => [
    for (final d
        in (await db.collection('workspaces/$_ws/books/$b/operations').get())
            .docs)
      d.data(),
  ];
  Future<List<String>> journal() async => [
    for (final d in (await db.collection('workspaces/$_ws/audit').get()).docs)
      d.data()['detail'] as String,
  ];

  setUp(() async {
    db = ImportFirestore();
    final audit = AuditLog(db);
    ops = CheckedOperations(db, audit);
    books = _Books(db, audit);
    closures = _Closures(db, audit);
    file = smallFile();
    me = _m();
    open = _book('b1');
    gone = false;
    await putBook(open);
    await putRate(284550);
  });

  Finder k(String key) => find.byKey(Key(key));
  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(k(key)).data!;

  /// Texte affiché, espaces insécables ramenés à des espaces.
  String plain(WidgetTester tester, String key) =>
      text(tester, key).replaceAll(RegExp('[\u00a0\u202f]'), ' ');

  Future<void> tapKey(
    WidgetTester tester,
    String key, {
    bool settle = true,
  }) async {
    await tester.ensureVisible(k(key));
    await tester.pump();
    await tester.tap(k(key));
    settle ? await tester.pumpAndSettle() : await tester.pump();
  }

  Future<void> openPage(
    WidgetTester tester, {
    Size size = const Size(800, 1600),
    double scale = 1,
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
              onPressed: () => showCashbookImportPage(
                context,
                current: () => gone ? null : (me: me, book: open),
                workspaceId: _ws,
                books: books,
                operations: ops,
                closures: closures,
                rates: RateRepository(db, AuditLog(db)),
                pick: () async => file,
                now: () => DateTime.utc(2026, 12, 25, 8),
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

  Future<void> openPreview(
    WidgetTester tester, {
    Size size = const Size(800, 1600),
    double scale = 1,
  }) async {
    await openPage(tester, size: size, scale: scale);
    await tapKey(tester, 'import-pick');
  }

  /// Rouvre le même fichier depuis la page affichée.
  Future<void> reopen(WidgetTester tester) => tapKey(tester, 'import-pick');

  group('choix du fichier', () {
    testWidgets('annulé : rien ne change', (tester) async {
      file = null;
      await openPreview(tester);
      expect(k('import-pick'), findsOneWidget);
      expect(k('import-preview'), findsNothing);
      expect(k('import-error'), findsNothing);
    });

    testWidgets('fichier refusé : le message, et on peut recommencer', (
      tester,
    ) async {
      file = cashbookBytes('Date,Montant\n1,2');
      await openPreview(tester);
      expect(
        text(tester, 'import-error'),
        "Ce fichier n'est pas un export CashBook.",
      );
      expect(k('import-preview'), findsNothing);
      file = smallFile();
      await reopen(tester);
      expect(k('import-error'), findsNothing);
      expect(k('import-preview'), findsOneWidget);
      expect(db.transactions, 0);
    });
  });

  group('aperçu', () {
    testWidgets('lignes, totaux, soldes, dates, taux et durée', (tester) async {
      await openPreview(tester);
      expect(k('import-preview'), findsOneWidget);
      expect(
        plain(tester, 'import-lines'),
        'Lignes du fichier : 8, dont 1 identique à une autre, gardée',
      );
      expect(plain(tester, 'import-already'), 'Déjà importées : 0');
      expect(plain(tester, 'import-new'), 'Nouvelles : 8');
      expect(plain(tester, 'import-in'), 'Total des entrées : 18 500 FC');
      expect(plain(tester, 'import-out'), 'Total des sorties : 12 500 FC');
      expect(
        plain(tester, 'import-final'),
        'Solde final du fichier : 6 000 FC',
      );
      expect(plain(tester, 'import-check'), 'Colonne Balance : vérifiée');
      expect(
        plain(tester, 'import-after'),
        "Solde du livre après l'import : 6 000 FC",
      );
      expect(plain(tester, 'import-dates'), 'Du 02/11/2023 au 10/01/2024');
      expect(
        plain(tester, 'import-rate'),
        'Taux appliqué à toutes les lignes : 2 845,50 FC pour 1 \$',
      );
      expect(
        plain(tester, 'import-duration'),
        'Durée probable : environ une minute',
      );
      expect(find.textContaining('livre neuf'), findsOneWidget);
      expect(find.text('Importer 8 lignes dans « Caisse b1 »'), findsOneWidget);
      for (final n in ['balance', 'partial', 'closure', 'orphans']) {
        expect(k('import-notice-$n'), findsNothing, reason: n);
      }
      expect(db.transactions, 0);
    });

    testWidgets('1 325 lignes : durée de l\'ordre annoncé', (tester) async {
      file = cashbookBytes(cashbookCsv(manyRows()));
      await openPreview(tester);
      expect(plain(tester, 'import-new'), 'Nouvelles : 1 325');
      expect(
        plain(tester, 'import-duration'),
        'Durée probable : 23 à 45 minutes',
      );
    });

    testWidgets('livre déjà rempli : le total est annoncé, avec un avis', (
      tester,
    ) async {
      // Le solde à l'écran est périmé : seul celui du serveur compte.
      await putBook(_book('b1', cdf: 1000000));
      await openPreview(tester);
      expect(
        plain(tester, 'import-after'),
        "Solde du livre après l'import : 16 000 FC",
      );
      expect(plain(tester, 'import-notice-balance'), contains('16 000 FC'));
      expect(plain(tester, 'import-notice-balance'), contains('6 000 FC'));
      expect(k('import-start'), findsOneWidget);
    });

    testWidgets('export partiel', (tester) async {
      file = cashbookBytes(cashbookCsv(smallRows, opening: 700));
      await openPreview(tester);
      expect(plain(tester, 'import-notice-partial'), contains('700 FC'));
      expect(k('import-start'), findsOneWidget);
    });

    testWidgets('clôture soumise, ou clôtures illisibles', (tester) async {
      await db
          .doc('workspaces/$_ws/books/b1/closures/c1')
          .set(
            Closure(
              id: 'c1',
              bookId: 'b1',
              expectedUsdCents: 0,
              expectedCdfCents: 0,
              countedUsdCents: 0,
              countedCdfCents: 0,
              billsUsd: const {},
              billsCdf: const {},
              note: '',
              status: ClosureStatus.submitted,
              submittedByUid: 'cai',
              submittedByName: 'Nom cai',
              submittedAsInterim: false,
              submittedAtMs: 1700000000000,
              rev: 1,
            ).toMap(),
          );
      await openPreview(tester);
      expect(
        text(tester, 'import-notice-closure'),
        contains('attend une validation'),
      );
      closures.broken = true;
      await reopen(tester);
      expect(
        text(tester, 'import-notice-closure'),
        contains("n'ont pas pu être lues"),
      );
      expect(k('import-start'), findsOneWidget);
    });

    testWidgets('ligne importée absente du fichier', (tester) async {
      await openPreview(tester);
      await tapKey(tester, 'import-start');
      final rows = [...smallRows]
        ..[7] = const CashRow(
          '10 January 2024',
          '1:15 pm',
          'Don corrigé',
          cashIn: 1000,
        );
      file = cashbookBytes(cashbookCsv(rows));
      await reopen(tester);
      expect(plain(tester, 'import-already'), 'Déjà importées : 7');
      expect(plain(tester, 'import-new'), 'Nouvelles : 1');
      expect(
        text(tester, 'import-notice-orphans'),
        contains('leur nouvelle version sera ajoutée en plus de l\'ancienne'),
      );
      expect(find.text('Importer 1 ligne dans « Caisse b1 »'), findsOneWidget);
    });
  });

  group('bloqué', () {
    testWidgets('serveur sans réponse, puis « Réessayer »', (tester) async {
      books.failure = _error('unavailable');
      await openPreview(tester);
      expect(
        text(tester, 'import-error'),
        contains("n'ont pas pu être lus sur le serveur"),
      );
      expect(k('import-preview'), findsNothing);
      expect(k('import-start'), findsNothing);
      books.failure = null;
      await tapKey(tester, 'import-retry');
      expect(k('import-preview'), findsOneWidget);
    });

    testWidgets('identifiants non lus : jamais « aucune déjà importée »', (
      tester,
    ) async {
      books.failure = _error('resource-exhausted');
      await openPreview(tester);
      expect(
        text(tester, 'import-error'),
        contains('Limite gratuite du jour atteinte'),
      );
      expect(k('import-already'), findsNothing);
    });

    Future<void> blocked(WidgetTester tester, String why) async {
      await openPreview(tester);
      expect(text(tester, 'import-blocked'), why);
      expect(k('import-start'), findsNothing);
    }

    testWidgets('aucun taux', (tester) async {
      await db.doc('workspaces/$_ws/rates/r1').delete();
      await blocked(tester, "Fixez d'abord le taux du jour.");
    });

    testWidgets('livre archivé', (tester) async {
      await putBook(_book('b1', archived: true));
      await blocked(tester, 'Livre archivé : import impossible.');
    });

    testWidgets('tout est déjà importé', (tester) async {
      await openPreview(tester);
      await tapKey(tester, 'import-start');
      final before = db.transactions;
      await reopen(tester);
      expect(text(tester, 'import-blocked'), 'Tout est déjà importé.');
      expect(k('import-start'), findsNothing);
      expect(db.transactions, before);
    });
  });

  group('import', () {
    testWidgets('journal d\'abord, puis les lignes dans l\'ordre', (
      tester,
    ) async {
      final order = <int>[];
      db.afterCommit = () async => order.add((await saved()).length);
      await openPreview(tester);
      await tapKey(tester, 'import-start');
      expect(order, [0, 1, 2, 3, 4, 5, 6, 7, 8]);
      expect(await balance(), 600000);
      final detail = (await journal()).single;
      expect(
        detail.replaceAll(RegExp('[\u00a0\u202f]'), ' '),
        'Import CashBook : 8 lignes, entrées 18 500 FC, sorties 12 500 FC',
      );
      final ops = await saved()
        ..sort(
          (a, b) => (a['createdAt'] as int).compareTo(b['createdAt'] as int),
        );
      final start = DateTime.utc(2026, 12, 25, 8).millisecondsSinceEpoch;
      expect(
        [for (final o in ops) o['createdAt']],
        [for (var i = 0; i < 8; i++) start + i],
      );
      expect(ops.first['title'], "Don de l'association Exemple");
      expect(ops.last['title'], 'Don de Personne Fictive');
      expect(
        plain(tester, 'import-result'),
        '8 lignes importées. Solde du livre : 6 000 FC, comme annoncé.',
      );
    });

    testWidgets('progression, une ligne à la fois ; double appui', (
      tester,
    ) async {
      await openPreview(tester);
      var gate = Completer<void>();
      db.beforeCommit = () => gate.future;
      await tester.ensureVisible(k('import-start'));
      await tester.pump();
      await tester.tap(k('import-start'));
      await tester.tap(k('import-start'), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(db.transactions, 1);
      expect(text(tester, 'import-progress'), '0 sur 8');
      expect(
        find.text(
          "Gardez l'application ouverte et l'écran allumé jusqu'à la fin.",
        ),
        findsOneWidget,
      );
      Future<void> step() async {
        final old = gate;
        gate = Completer<void>();
        old.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      await step();
      expect(db.transactions, 2);
      expect(text(tester, 'import-progress'), '0 sur 8');
      await step();
      expect(db.transactions, 3);
      expect(text(tester, 'import-progress'), '1 sur 8');
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        1 / 8,
      );
      db.beforeCommit = null;
      gate.complete();
      await tester.pumpAndSettle();
      expect(await journal(), hasLength(1));
      expect(await balance(), 600000);
    });

    testWidgets('journal refusé : aucune ligne ne part', (tester) async {
      await openPreview(tester);
      db.beforeCommit = () => throw _error('unavailable');
      await tapKey(tester, 'import-start');
      expect(db.transactions, 1);
      expect(await saved(), isEmpty);
      expect(
        text(tester, 'import-result'),
        allOf(
          startsWith("L'import n'a pas pu commencer. Vérifiez la connexion."),
          contains("Aucune ligne n'est importée."),
        ),
      );
    });

    testWidgets('journal refusé par les règles : la cause est dite', (
      tester,
    ) async {
      await openPreview(tester);
      db.beforeCommit = () => throw _error('permission-denied');
      await tapKey(tester, 'import-start');
      expect(db.transactions, 1);
      expect(
        text(tester, 'import-result'),
        "Le serveur refuse l'import : ses règles ne sont pas à jour. "
        "Prévenez la personne qui gère l'application. Aucune ligne n'est "
        'importée.',
      );
    });

    testWidgets('coupure après la ligne 3, puis reprise', (tester) async {
      await openPreview(tester);
      // 1 : le journal ; 2 à 4 : trois lignes.
      db.beforeCommit = () async {
        if (db.transactions > 4) throw _error('unavailable');
      };
      ops.check = (_, _) async => throw _error('unavailable');
      await tapKey(tester, 'import-start');
      expect(
        text(tester, 'import-result'),
        allOf(
          contains(
            '3 lignes sur 8 sont importées. Rouvrez le même fichier pour '
            'reprendre.',
          ),
          contains("La ligne en cours n'a pas pu être vérifiée"),
        ),
      );
      expect(await saved(), hasLength(3));
      expect(db.transactions, 5);

      db.beforeCommit = null;
      ops.check = null;
      await reopen(tester);
      expect(plain(tester, 'import-already'), 'Déjà importées : 3');
      expect(plain(tester, 'import-new'), 'Nouvelles : 5');
      expect(
        plain(tester, 'import-after'),
        "Solde du livre après l'import : 6 000 FC",
      );
      expect(k('import-notice-balance'), findsNothing);
      await tapKey(tester, 'import-start');
      expect(db.transactions, 5 + 1 + 5);
      expect(await saved(), hasLength(8));
      expect(await balance(), 600000);
      expect(text(tester, 'import-result'), startsWith('5 lignes importées.'));
    });

    testWidgets(
      'réponse perdue : la ligne compte une fois, l\'import continue',
      (tester) async {
        await openPreview(tester);
        db.afterCommit = () async {
          if (db.transactions == 3) throw _error('unavailable');
        };
        await tapKey(tester, 'import-start');
        expect(await saved(), hasLength(8));
        expect(await balance(), 600000);
        expect(
          text(tester, 'import-result'),
          startsWith('8 lignes importées.'),
        );
      },
    );

    testWidgets('quota du jour épuisé, même sans relecture possible', (
      tester,
    ) async {
      await openPreview(tester);
      db.beforeCommit = () async {
        if (db.transactions > 3) throw _error('resource-exhausted');
      };
      ops.check = (_, _) async => throw _error('resource-exhausted');
      await tapKey(tester, 'import-start');
      expect(
        text(tester, 'import-result'),
        allOf(
          contains('2 lignes sur 8 sont importées.'),
          contains(
            'Limite gratuite du jour atteinte. Reprenez demain avec le même '
            'fichier.',
          ),
        ),
      );
      expect(db.transactions, 4);
    });

    /// Lance l'import et le laisse sur sa première ligne ; rend la main par
    /// [Completer.complete].
    Future<Completer<void>> atFirstLine(WidgetTester tester) async {
      await openPreview(tester);
      final gate = Completer<void>();
      db.beforeCommit = () async {
        if (db.transactions == 2) await gate.future;
      };
      await tapKey(tester, 'import-start', settle: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(db.transactions, 2);
      return gate;
    }

    testWidgets('« Interrompre » : question, puis arrêt après la ligne', (
      tester,
    ) async {
      final gate = await atFirstLine(tester);
      await tapKey(tester, 'import-stop');
      await tapKey(tester, 'import-stop-no');
      expect(k('import-stopping'), findsNothing);
      await tapKey(tester, 'import-stop');
      await tapKey(tester, 'import-stop-yes');
      expect(k('import-stopping'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(await saved(), hasLength(1));
      expect(db.transactions, 2);
      expect(
        text(tester, 'import-result'),
        contains(
          '1 ligne sur 8 est importée. Rouvrez le même fichier pour '
          'reprendre.',
        ),
      );
    });

    testWidgets('retour pendant l\'import : la même question', (tester) async {
      final gate = await atFirstLine(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(k('import-stop-yes'), findsOneWidget);
      await tapKey(tester, 'import-stop-yes');
      expect(k('import-progress'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(await saved(), hasLength(1));
      expect(k('import-result'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(k('import-result'), findsNothing);
      expect(find.text('ouvrir'), findsOneWidget);
    });

    testWidgets('page fermée de l\'extérieur : plus aucun envoi', (
      tester,
    ) async {
      final gate = await atFirstLine(tester);
      Navigator.of(tester.element(k('import-progress'))).pop();
      gate.complete();
      await tester.pumpAndSettle();
      expect(db.transactions, 2);
      expect(await saved(), hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('rôle changé, livre archivé ou retiré : arrêt', (tester) async {
      for (final change in [
        () => me = _m(role: Role.chargeFinances),
        () => open = _book('b1', archived: true),
        () => gone = true,
      ]) {
        db.transactions = 0;
        for (final d
            in (await db
                    .collection('workspaces/$_ws/books/b1/operations')
                    .get())
                .docs) {
          await d.reference.delete();
        }
        await putBook(_book('b1'));
        final gate = await atFirstLine(tester);
        change();
        gate.complete();
        await tester.pumpAndSettle();
        expect(await saved(), hasLength(1));
        expect(db.transactions, 2);
        expect(
          text(tester, 'import-result'),
          contains('Vos droits ou ce livre ont changé.'),
        );
        me = _m();
        open = _book('b1');
        gone = false;
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('refus du serveur : arrêt', (tester) async {
      await openPreview(tester);
      db.beforeCommit = () async {
        if (db.transactions > 2) throw _error('permission-denied');
      };
      await tapKey(tester, 'import-start');
      expect(db.transactions, 3);
      expect(
        text(tester, 'import-result'),
        allOf(
          contains('Le serveur a refusé la ligne suivante'),
          contains('1 ligne sur 8 est importée.'),
        ),
      );
    });

    testWidgets('le même fichier dans deux livres : deux imports entiers', (
      tester,
    ) async {
      await putBook(_book('b2'));
      await openPreview(tester);
      await tapKey(tester, 'import-start');
      await tester.pumpWidget(const SizedBox());
      open = _book('b2');
      await openPreview(tester);
      expect(plain(tester, 'import-already'), 'Déjà importées : 0');
      await tapKey(tester, 'import-start');
      expect(await balance(), 600000);
      expect(await balance('b2'), 600000);
      expect(await saved('b2'), hasLength(8));
    });

    testWidgets('solde final différent de l\'annonce : dit, pas corrigé', (
      tester,
    ) async {
      await openPreview(tester);
      db.beforeCommit = () async {
        if (db.transactions == 5) {
          await db.doc('workspaces/$_ws/books/b1').update({
            'balanceCdfCents': FieldValue.increment(12300),
          });
        }
      };
      await tapKey(tester, 'import-start');
      expect(
        plain(tester, 'import-result'),
        allOf(
          contains('6 123 FC'),
          contains('6 000 FC'),
          contains('une autre saisie a pu avoir lieu'),
        ),
      );
      expect(await balance(), 612300);
    });

    testWidgets('solde final illisible : dit', (tester) async {
      await openPreview(tester);
      books.failure = _error('unavailable');
      await tapKey(tester, 'import-start');
      expect(text(tester, 'import-result'), contains("n'a pas pu être relu"));
    });
  });

  testWidgets('400 px et texte 1,6 : aperçu, import et résultat', (
    tester,
  ) async {
    await putBook(_book('b1', cdf: 1000000));
    file = cashbookBytes(cashbookCsv(smallRows, opening: 700));
    await openPreview(tester, size: const Size(400, 800), scale: 1.6);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(k('import-start'));
    await tester.pump();
    expect(tester.getSize(k('import-start')).height, greaterThanOrEqualTo(48));
    final gate = Completer<void>();
    db.beforeCommit = () => gate.future;
    await tapKey(tester, 'import-start', settle: false);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(k('import-stop')).height, greaterThanOrEqualTo(48));
    await tapKey(tester, 'import-stop');
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'import-stop-no');
    gate.complete();
    await tester.pumpAndSettle();
    expect(k('import-result'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(await balance(), 1000000 + 600000);
  });
}
