import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/backup_repository.dart';
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/export/backup_sheets.dart';
import 'package:livre_de_caisse/export/file_actions.dart';
import 'package:livre_de_caisse/export/xlsx.dart';
import 'package:livre_de_caisse/ui/backup_view_page.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/checked_operations.dart';
import '../helpers/import_firestore.dart';
import '../helpers/restore_fixtures.dart';

final _file = encodeBackup(
  Backup(
    at: DateTime(2026, 12, 24, 10, 5),
    byName: 'Awa Essai',
    withPhotos: false,
    collections: {
      'clients': [
        for (var i = 0; i < 1200; i++)
          (path: 'clients/c$i', data: {'name': 'Client $i'}),
      ],
      'articles': const [],
    },
  ),
);

/// La même, un nom changé à la main.
final _edited = utf8.encode(
  utf8.decode(_file).replaceFirst('"Client 7"', '"Client X"'),
);

const _damaged = 'Ce fichier a été modifié ou est abîmé.';

Member _member(Role role) => Member(
  uid: 'awa',
  displayName: 'Awa Essai',
  email: 'awa@example.org',
  role: role,
);

class _Files implements FilePlatform {
  final saved = <(Uint8List, String, String)>[];
  SaveOutcome outcome = SaveOutcome.saved;
  Object? error;

  @override
  Future<void> share(Uint8List bytes, String fileName, String mimeType) =>
      throw UnimplementedError();

  @override
  Future<SaveOutcome> save(
    Uint8List bytes,
    String fileName,
    String mimeType,
  ) async {
    if (error case final e?) throw e;
    saved.add((bytes, fileName, mimeType));
    return outcome;
  }
}

class _Broken extends BackupRepository {
  _Broken(super.db);

  Object? failure;

  @override
  Future<List<RestoreTarget>> restoreTargets(
    String ws,
    Backup b,
    String oldBookId,
  ) async {
    if (failure case final e?) throw e;
    return super.restoreTargets(ws, b, oldBookId);
  }
}

String _norm(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late _Files files;
  late ImportFirestore db;
  late CheckedOperations ops;
  late BackupRepository backups;
  late ValueNotifier<Member> me;

  /// Fichier rendu par le choix suivant ; une erreur est levée.
  Object? picked;
  Completer<void>? decoding, building;
  Object? buildError;

  setUp(() {
    files = _Files();
    db = ImportFirestore();
    ops = CheckedOperations(db, AuditLog(db));
    backups = BackupRepository(db, operations: ops);
    me = ValueNotifier(_member(Role.directeur));
    picked = _file;
    decoding = building = null;
    buildError = null;
    final before = filePlatform;
    filePlatform = files;
    addTearDown(() => filePlatform = before);
  });

  Finder k(String key) => find.byKey(Key(key));
  Finder saying(String text) => find.byWidgetPredicate(
    (w) => w is Text && _norm(w.data ?? '').contains(text),
  );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: ValueListenableBuilder<Member>(
          valueListenable: me,
          builder: (_, me, _) => BackupViewPage(
            me: me,
            workspaceId: 'w1',
            backups: backups,
            pick: () async => switch (picked) {
              final Uint8List? bytes => bytes,
              final error => throw error,
            },
            decode: (bytes) async {
              await decoding?.future;
              return decodeBackup(bytes);
            },
            buildExcel: (b) async {
              await building?.future;
              if (buildError case final e?) throw e;
              return buildXlsx(backupSheets(b));
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> tap(
    WidgetTester tester,
    String key, {
    bool settle = true,
  }) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  }

  testWidgets('date, auteur, nombre par collection', (tester) async {
    await pump(tester);
    expect(tester.getSize(k('backup-view-pick')).height, greaterThan(47));
    expect(k('backup-view-export'), findsNothing);
    await tap(tester, 'backup-view-pick');
    expect(find.text('Sauvegarde du 24/12/2026 à 10:05'), findsOneWidget);
    expect(find.text('Faite par Awa Essai'), findsOneWidget);
    String count(String label) => _norm(
      tester
          .widgetList<Text>(
            find.descendant(
              of: find.ancestor(
                of: find.text(label),
                matching: find.byType(Row),
              ),
              matching: find.byType(Text),
            ),
          )
          .last
          .data!,
    );
    expect(count('Clients'), '1 200');
    expect(count('Articles'), '0');
    // Absent n'est pas zéro.
    expect(find.text('Photos des reçus'), findsNothing);
    expect(saying('Pas dans cette copie : '), findsOneWidget);
    expect(saying('Photos des reçus.'), findsOneWidget);
    expect(tester.getSize(k('backup-view-export')).height, greaterThan(47));
  });

  testWidgets('export Excel : fichier daté, une feuille par collection', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'backup-view-pick');
    building = Completer();
    await tap(tester, 'backup-view-export', settle: false);
    expect(saying('Préparation du fichier Excel'), findsOneWidget);
    expect(files.saved, isEmpty);
    building!.complete();
    await tester.pumpAndSettle();
    final (bytes, name, mime) = files.saved.single;
    expect(name, 'Sauvegarde-2026-12-24.xlsx');
    expect(mime, contains('spreadsheetml'));
    final book = utf8.decode(
      ZipDecoder().decodeBytes(bytes).findFile('xl/workbook.xml')!.content,
    );
    expect(book, allOf(contains('"Clients"'), contains('"Articles"')));
    expect(saying('Fichier enregistré : $name'), findsOneWidget);
  });

  testWidgets('export : téléchargé, abandonné, refusé, impossible', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'backup-view-pick');
    files.outcome = SaveOutcome.downloaded;
    await tap(tester, 'backup-view-export');
    expect(saying('Fichier téléchargé'), findsOneWidget);
    files.outcome = SaveOutcome.cancelled;
    await tap(tester, 'backup-view-export');
    expect(saying('Fichier téléchargé'), findsNothing);
    expect(saying('Fichier enregistré'), findsNothing);
    files.error = StateError('disque plein');
    await tap(tester, 'backup-view-export');
    expect(saying('n’a pas pu être enregistré'), findsOneWidget);
    buildError = StateError('x');
    await tap(tester, 'backup-view-export');
    expect(saying("n'a pas pu être fait"), findsOneWidget);
    buildError = const SheetTooLarge('trop de lignes.');
    await tap(tester, 'backup-view-export');
    expect(saying('trop de lignes.'), findsOneWidget);
    expect(k('backup-view-export'), findsOneWidget);
  });

  testWidgets("fichier modifié : refusé, rien n'en est montré", (tester) async {
    await pump(tester);
    picked = _edited;
    decoding = Completer();
    await tap(tester, 'backup-view-pick', settle: false);
    expect(saying('Lecture et contrôle'), findsOneWidget);
    expect(saying('Sauvegarde du'), findsNothing);
    decoding!.complete();
    await tester.pumpAndSettle();
    expect(find.text(_damaged), findsOneWidget);
    expect(saying('Sauvegarde du'), findsNothing);
    expect(k('backup-view-export'), findsNothing);
  });

  testWidgets('second fichier refusé : le premier ne reste pas', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'backup-view-pick');
    expect(saying('Sauvegarde du'), findsOneWidget);
    // Renoncer au choix ne change rien.
    picked = null;
    await tap(tester, 'backup-view-pick');
    expect(saying('Sauvegarde du'), findsOneWidget);
    picked = _edited;
    decoding = Completer();
    await tap(tester, 'backup-view-pick', settle: false);
    expect(saying('Sauvegarde du'), findsNothing);
    decoding!.complete();
    await tester.pumpAndSettle();
    expect(saying('Sauvegarde du'), findsNothing);
    expect(find.text(_damaged), findsOneWidget);
    picked = _file;
    await tap(tester, 'backup-view-pick');
    expect(find.text(_damaged), findsNothing);
    expect(saying('Sauvegarde du'), findsOneWidget);
  });

  testWidgets('trop gros, ou illisible : dit', (tester) async {
    await pump(tester);
    picked = backupTooLarge;
    await tap(tester, 'backup-view-pick');
    expect(saying('dépasse 200 Mo'), findsOneWidget);
    picked = StateError('x');
    await tap(tester, 'backup-view-pick');
    expect(saying("n'a pas pu être lu."), findsOneWidget);
  });

  testWidgets('droit perdu : le contenu disparaît, même en cours de lecture', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'backup-view-pick');
    building = Completer();
    await tap(tester, 'backup-view-export', settle: false);
    me.value = _member(Role.chargeFinances);
    await tester.pump();
    expect(saying('Sauvegarde du'), findsNothing);
    building!.complete();
    await tester.pumpAndSettle();
    expect(files.saved, isEmpty);

    me.value = _member(Role.directeur);
    await tester.pumpAndSettle();
    expect(saying('Sauvegarde du'), findsNothing);
    decoding = Completer();
    await tap(tester, 'backup-view-pick', settle: false);
    me.value = _member(Role.chargeFinances);
    await tester.pump();
    decoding!.complete();
    await tester.pumpAndSettle();
    me.value = _member(Role.directeur);
    await tester.pumpAndSettle();
    expect(saying('Sauvegarde du'), findsNothing);
  });

  testWidgets('page quittée pendant la lecture : sans erreur', (tester) async {
    await pump(tester);
    decoding = Completer();
    await tap(tester, 'backup-view-pick', settle: false);
    await tester.pumpWidget(const SizedBox());
    decoding!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('restaurer', () {
    FirebaseException error(String code) =>
        FirebaseException(plugin: 'cloud_firestore', code: code);

    Backup copy(int n) => savedCopy(
      books: {'b1': savedBook(cdf: 700000 + n * 10000)},
      operations: {
        for (var i = 0; i < n; i++) 'b1/o$i': savedOp(),
        'b1/z': savedOp(over: {'status': 'deleted'}),
      },
      others: {
        'clients/c1': {
          'name': 'Client Essai',
          'address': '',
          'phone': '',
          'kind': 'customer',
        },
      },
    );
    Future<int> count(String path) async =>
        (await db.collection('workspaces/w1/$path').get()).size;
    Future<String> onlyBook() async =>
        (await db.collection('workspaces/w1/books').get()).docs.single.id;

    Future<void> openBook(WidgetTester tester, {int n = 3}) async {
      picked = encodeBackup(copy(n));
      await pump(tester);
      await tap(tester, 'backup-view-pick');
      await tap(tester, 'restore-open-b1');
    }

    testWidgets('livre neuf : annoncé, rempli, solde comparé', (tester) async {
      await openBook(tester);
      expect(saying('Opérations à remettre : 3'), findsOneWidget);
      expect(
        saying('Opérations supprimées, laissées de côté : 1'),
        findsOneWidget,
      );
      expect(saying('5,00 \$ et 7 300 FC'), findsOneWidget);
      expect(await count('books'), 0);
      expect(tester.getSize(k('restore-new')).height, greaterThan(47));
      final gate = Completer<void>();
      db.beforeCommit = () => gate.future;
      await tap(tester, 'restore-new', settle: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(
          "Gardez l'application ouverte et l'écran allumé jusqu'à la fin.",
        ),
        findsOneWidget,
      );
      expect(saying('0 sur 3'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(
        saying('Les 3 opérations sont dans « Caisse (restauré) ».'),
        findsOneWidget,
      );
      expect(saying('Son solde est celui de la sauvegarde'), findsOneWidget);
      expect(await count('books/${await onlyBook()}/operations'), 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('coupure, puis reprise dans le même livre', (tester) async {
      await openBook(tester);
      db.beforeCommit = () async {
        if (db.transactions > 2) throw error('unavailable');
      };
      await tap(tester, 'restore-new');
      expect(saying('Connexion interrompue.'), findsOneWidget);
      expect(saying('1 opération sur 3 est dans'), findsOneWidget);
      final id = await onlyBook();
      db.beforeCommit = null;
      await tap(tester, 'restore-into-$id');
      expect(saying('Les 3 opérations sont dans'), findsOneWidget);
      expect(await onlyBook(), id);
      expect(await count('books/$id/operations'), 3);

      // Tout y est : une seconde copie se demande.
      expect(k('restore-into-$id'), findsNothing);
      expect(saying('déjà restauré en entier'), findsOneWidget);
      await tap(tester, 'restore-new');
      await tap(tester, 'restore-again-no');
      expect(await count('books'), 1);
      await tap(tester, 'restore-new');
      await tap(tester, 'restore-again-yes');
      expect(await count('books'), 2);
    });

    testWidgets("reprise avec une sauvegarde d'une autre date : demandé", (
      tester,
    ) async {
      final first = copy(3);
      await backups.restoreBook(
        'w1',
        me.value,
        Backup(
          at: DateTime(2026, 12, 20, 8, 30),
          byName: first.byName,
          withPhotos: false,
          collections: first.collections,
        ),
        'b1',
        perDay: 1,
      );
      final id = await onlyBook();
      expect(await count('books/$id/operations'), 1);
      await openBook(tester);
      await tap(tester, 'restore-into-$id');
      expect(saying('sauvegarde du 20/12/2026 à 08:30'), findsOneWidget);
      expect(saying('celle du 24/12/2026 à 10:05'), findsOneWidget);
      await tap(tester, 'restore-other-no');
      expect(await count('books/$id/operations'), 1);
      await tap(tester, 'restore-into-$id');
      await tap(tester, 'restore-other-yes');
      expect(await count('books/$id/operations'), 3);
    });

    testWidgets('interrompre : question, puis arrêt après la ligne', (
      tester,
    ) async {
      await openBook(tester);
      final gate = Completer<void>();
      db.beforeCommit = () async {
        if (db.transactions == 2) await gate.future;
      };
      await tap(tester, 'restore-new', settle: false);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(k('restore-stop-yes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(saying('Arrêt après'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(saying('Restauration interrompue.'), findsOneWidget);
      expect(await count('books/${await onlyBook()}/operations'), 1);
    });

    testWidgets('écart de solde : dit', (tester) async {
      final b = copy(2);
      b.collections['books']![0] = (path: 'books/b1', data: savedBook());
      picked = encodeBackup(b);
      await pump(tester);
      await tap(tester, 'backup-view-pick');
      await tap(tester, 'restore-open-b1');
      await tap(tester, 'restore-new');
      expect(
        saying(
          'Le solde obtenu (5,00 \$ et 7 200 FC) diffère de celui de la '
          'sauvegarde (5,00 \$ et 7 000 FC).',
        ),
        findsWidgets,
      );
      expect(saying('Son solde est celui'), findsNothing);
    });

    testWidgets("plus de 9 000 opérations : dit avant", (tester) async {
      const text =
          'Cette restauration dépasse ce qui est permis en un jour. Elle '
          "s'arrêtera et reprendra demain.";
      await openBook(tester, n: 9000);
      expect(find.text(text), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await openBook(tester, n: 9001);
      expect(find.text(text), findsOneWidget);
    });

    testWidgets('serveur muet : rien ne part, on réessaie', (tester) async {
      final broken = _Broken(db)..failure = error('unavailable');
      backups = broken;
      await openBook(tester);
      expect(k('restore-new'), findsNothing);
      expect(saying("n'ont pas pu être lus"), findsOneWidget);
      broken.failure = null;
      await tap(tester, 'restore-retry');
      expect(k('restore-new'), findsOneWidget);
    });

    testWidgets("droit perdu pendant l'envoi : arrêt, contenu fermé", (
      tester,
    ) async {
      await openBook(tester);
      final gate = Completer<void>();
      db.beforeCommit = () async {
        if (db.transactions == 2) await gate.future;
      };
      await tap(tester, 'restore-new', settle: false);
      await tester.pump(const Duration(milliseconds: 50));
      me.value = _member(Role.chargeFinances);
      await tester.pump();
      await tester.pump();
      expect(saying('sur 3'), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(await count('books/${await onlyBook()}/operations'), 1);
      expect(
        find.text('Seul le Directeur peut restaurer un livre.'),
        findsOneWidget,
      );
    });

    testWidgets('ajouter ce qui manque', (tester) async {
      picked = encodeBackup(copy(1));
      await pump(tester);
      await tap(tester, 'backup-view-pick');
      await tap(tester, 'restore-missing');
      expect(saying('1 élément ajouté.'), findsOneWidget);
      expect(await count('clients'), 1);
      await tap(tester, 'restore-missing');
      expect(saying('Rien ne manquait'), findsOneWidget);
      expect(await count('clients'), 1);
      await db.doc('workspaces/w1/clients/c1').delete();
      db.beforeCommit = () => throw error('unavailable');
      await tap(tester, 'restore-missing');
      expect(saying("Tout n'a pas pu être ajouté"), findsOneWidget);
    });
  });

  test(
    "à part de l'écran : le refus garde son message, l'export passe",
    () async {
      final page = BackupViewPage(
        me: _member(Role.directeur),
        workspaceId: 'w1',
        backups: backups,
      );
      await expectLater(
        page.decode(_edited),
        throwsA(
          isA<BackupException>().having(
            (e) => e.messageFr,
            'message',
            _damaged,
          ),
        ),
      );
      expect(await page.buildExcel(await page.decode(_file)), isNotEmpty);
    },
  );
}
