import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/export/backup_sheets.dart';
import 'package:livre_de_caisse/export/file_actions.dart';
import 'package:livre_de_caisse/export/xlsx.dart';
import 'package:livre_de_caisse/ui/backup_view_page.dart';
import 'package:material_ui/material_ui.dart';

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

String _norm(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late _Files files;
  late ValueNotifier<Member> me;

  /// Fichier rendu par le choix suivant ; une erreur est levée.
  Object? picked;
  Completer<void>? decoding, building;
  Object? buildError;

  setUp(() {
    files = _Files();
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

  test(
    "à part de l'écran : le refus garde son message, l'export passe",
    () async {
      final page = BackupViewPage(me: _member(Role.directeur));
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
