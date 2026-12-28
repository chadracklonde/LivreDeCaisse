import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/backup_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart'
    show OperationException;
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/export/file_actions.dart';
import 'package:livre_de_caisse/ui/backup_page.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/flaky_prefs.dart';

final _at = DateTime(2026, 12, 24, 10, 5);
final _quota = FirebaseException(
  plugin: 'cloud_firestore',
  code: 'resource-exhausted',
);

Member _member(Role role) => Member(
  uid: 'awa',
  displayName: 'Awa Essai',
  email: 'awa@example.org',
  role: role,
);

class _Backups extends BackupRepository {
  _Backups() : super(FakeFirebaseFirestore());

  int plain = 2317, withPhotos = 3900;
  Object? estimateError;

  /// Choix de chaque estimation et de chaque lecture.
  final estimates = <bool>[], reads = <bool>[];

  /// La lecture attend cette réponse, après une première page.
  Completer<void>? gate;
  Object? readError;

  @override
  Future<int> estimateReads(String ws, {required bool photos}) async {
    estimates.add(photos);
    if (estimateError case final e?) throw e;
    return photos ? withPhotos : plain;
  }

  @override
  Future<Backup> read(
    String ws,
    Member by, {
    required bool photos,
    void Function(int done, int total)? onProgress,
  }) async {
    reads.add(photos);
    onProgress?.call(500, 2000);
    await gate?.future;
    if (readError case final e?) throw e;
    onProgress?.call(2000, 2000);
    return Backup(
      at: _at,
      byName: by.displayName,
      withPhotos: photos,
      collections: {
        'clients': [
          (path: 'clients/c1', data: const {'name': 'Client Essai'}),
        ],
      },
    );
  }
}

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
  late _Backups backups;
  late _Files files;
  late FlakyPrefs prefs;
  late ValueNotifier<Member> me;

  setUp(() {
    backups = _Backups();
    files = _Files();
    prefs = FlakyPrefs();
    me = ValueNotifier(_member(Role.directeur));
    final before = filePlatform;
    filePlatform = files;
    addTearDown(() => filePlatform = before);
  });

  Finder k(String key) => find.byKey(Key(key));
  Finder saying(String text) => find.byWidgetPredicate(
    (w) => w is Text && _norm(w.data ?? '').contains(text),
  );

  Future<void> pump(
    WidgetTester tester, {
    Object? prefsError,
    Uint8List? file,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: ValueListenableBuilder<Member>(
          valueListenable: me,
          builder: (_, me, _) => BackupPage(
            me: me,
            workspaceId: 'w1',
            backups: backups,
            prefs: () async => prefsError == null ? prefs : throw prefsError,
            encode: (b) async => file ?? encodeBackup(b),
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
    settle ? await tester.pumpAndSettle() : await tester.pump();
    expect(tester.takeException(), isNull);
  }

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<ButtonStyleButton>(k(key)).onPressed != null;

  testWidgets('avant : coût, mise en garde, jamais faite', (tester) async {
    await pump(tester);
    expect(
      saying(
        'Cette sauvegarde lira environ 2 400 éléments, sur les 50 000 permis '
        'chaque jour à toute la radio.',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        "Ce fichier contient toutes les données d'argent de la radio. "
        'Gardez-le en lieu sûr.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Aucune sauvegarde faite sur cet appareil'),
      findsOneWidget,
    );
    for (final left in [
      'invitations',
      'fiches de vérification',
      'page publique',
    ]) {
      expect(saying(left), findsOneWidget);
    }
    expect(backups.reads, isEmpty);
    for (final key in ['backup-start', 'backup-photos']) {
      expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('progression, puis fichier daté et enregistré', (tester) async {
    await pump(tester);
    backups.gate = Completer();
    await tap(tester, 'backup-start', settle: false);
    expect(saying('500 éléments lus sur 2 000'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.25,
    );
    expect(k('backup-start'), findsNothing);
    expect(files.saved, isEmpty);

    backups.gate!.complete();
    await tester.pumpAndSettle();
    final (bytes, name, mime) = files.saved.single;
    expect(name, 'Sauvegarde-2026-12-24.json');
    expect(mime, 'application/json');
    expect(bytes, isNotEmpty);
    expect(saying('Fichier enregistré : $name'), findsOneWidget);
    expect(saying('1 élément copié, sans les photos'), findsOneWidget);
    expect(saying('24/12/2026 à 10:05'), findsOneWidget);
    expect(find.text('Aucune sauvegarde faite sur cet appareil'), findsNothing);

    // Retenu sur l'appareil.
    await tester.pumpWidget(const SizedBox());
    await prefs.reload();
    await pump(tester);
    expect(saying('24/12/2026 à 10:05'), findsOneWidget);
  });

  testWidgets('photos : à demander, le coût est recompté', (tester) async {
    await pump(tester);
    expect(backups.estimates, [false]);
    await tap(tester, 'backup-photos');
    expect(backups.estimates, [false, true]);
    expect(saying('environ 3 900 éléments'), findsOneWidget);
    await tap(tester, 'backup-start');
    expect(backups.reads, [true]);
    expect(saying('avec les photos'), findsOneWidget);
  });

  testWidgets(
    'enregistrement abandonné : pas compté, puis repris sans relire',
    (tester) async {
      await pump(tester);
      files.outcome = SaveOutcome.cancelled;
      await tap(tester, 'backup-start');
      expect(saying("n'est pas encore enregistrée"), findsOneWidget);
      expect(
        find.text('Aucune sauvegarde faite sur cet appareil'),
        findsOneWidget,
      );
      expect(prefs.device, isEmpty);

      files.outcome = SaveOutcome.saved;
      await tap(tester, 'backup-save');
      expect(backups.reads, hasLength(1));
      expect(files.saved, hasLength(2));
      expect(saying('Fichier enregistré'), findsOneWidget);
      expect(k('backup-save'), findsNothing);
    },
  );

  testWidgets('dans un navigateur : téléchargé, dit et retenu', (tester) async {
    await pump(tester);
    files.outcome = SaveOutcome.downloaded;
    await tap(tester, 'backup-start');
    expect(
      saying('Fichier téléchargé : Sauvegarde-2026-12-24'),
      findsOneWidget,
    );
    expect(saying('dans vos téléchargements'), findsOneWidget);
    expect(k('backup-save'), findsNothing);
    expect(saying('24/12/2026 à 10:05'), findsOneWidget);
    expect(prefs.device, hasLength(1));
  });

  testWidgets('plus de 200 Mo : dit avant d\'enregistrer, et après', (
    tester,
  ) async {
    await pump(tester, file: Uint8List(backupMaxBytes + 1));
    await tap(tester, 'backup-start');
    expect(saying('dépasse 200 Mo'), findsOneWidget);
    expect(files.saved, isEmpty);
    await tap(tester, 'backup-save');
    expect(files.saved, hasLength(1));
    expect(saying('dépasse 200 Mo'), findsOneWidget);
  });

  testWidgets('200 Mo juste : enregistré sans mise en garde', (tester) async {
    await pump(tester, file: Uint8List(backupMaxBytes));
    await tap(tester, 'backup-start');
    expect(files.saved, hasLength(1));
    expect(saying('dépasse 200 Mo'), findsNothing);
  });

  testWidgets("enregistrement refusé par l'appareil : dit, à refaire", (
    tester,
  ) async {
    await pump(tester);
    files.error = StateError('disque plein');
    await tap(tester, 'backup-start');
    expect(saying('n’a pas pu être enregistré'), findsOneWidget);
    expect(k('backup-save'), findsOneWidget);
    expect(prefs.device, isEmpty);
  });

  for (final (what, error, message) in [
    (
      'quota atteint',
      _quota as Object,
      'Le quota gratuit du jour est atteint. Réessayez demain.',
    ),
    (
      'données changées',
      const OperationException('Des données ont changé.'),
      'Des données ont changé.',
    ),
    ('réseau coupé', StateError('x'), "Aucun fichier n'a été fait."),
  ]) {
    testWidgets('$what pendant la lecture : aucun fichier', (tester) async {
      await pump(tester);
      backups.readError = error;
      await tap(tester, 'backup-start');
      expect(saying(message), findsOneWidget);
      expect(files.saved, isEmpty);
      expect(prefs.device, isEmpty);
      expect(k('backup-save'), findsNothing);
      expect(k('backup-start'), findsOneWidget);
    });
  }

  testWidgets("compte impossible : pas de lecture à l'aveugle", (tester) async {
    backups.estimateError = StateError('x');
    await pump(tester);
    expect(saying("n'a pas pu être compté"), findsOneWidget);
    expect(enabled(tester, 'backup-start'), isFalse);
    backups.estimateError = _quota;
    await tap(tester, 'backup-recount');
    expect(
      find.text('Le quota gratuit du jour est atteint. Réessayez demain.'),
      findsOneWidget,
    );
    backups.estimateError = null;
    await tap(tester, 'backup-recount');
    expect(enabled(tester, 'backup-start'), isTrue);
  });

  testWidgets('au-delà du quota du jour : impossible, et dit', (tester) async {
    backups.withPhotos = 50001;
    await pump(tester);
    await tap(tester, 'backup-photos');
    expect(saying('Elle ne peut pas se faire en un jour.'), findsOneWidget);
    expect(enabled(tester, 'backup-start'), isFalse);
  });

  testWidgets("mémoire de l'appareil illisible : dit, pas « aucune »", (
    tester,
  ) async {
    await pump(tester, prefsError: StateError('x'));
    expect(find.text('Aucune sauvegarde faite sur cet appareil'), findsNothing);
    expect(saying("n'a pas pu être lue"), findsOneWidget);
  });

  testWidgets('page quittée pendant la lecture : aucun fichier', (
    tester,
  ) async {
    await pump(tester);
    backups.gate = Completer();
    await tap(tester, 'backup-start', settle: false);
    await tester.pumpWidget(const SizedBox());
    backups.gate!.complete();
    await tester.pumpAndSettle();
    expect(files.saved, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('droit perdu pendant la lecture : aucun fichier', (tester) async {
    await pump(tester);
    backups.gate = Completer();
    await tap(tester, 'backup-start', settle: false);
    me.value = _member(Role.chargeFinances);
    await tester.pump();
    expect(k('backup-start'), findsNothing);
    backups.gate!.complete();
    await tester.pumpAndSettle();
    expect(files.saved, isEmpty);
    expect(
      find.text('Seul le Directeur peut faire une sauvegarde.'),
      findsOneWidget,
    );
  });

  testWidgets('autre rôle : rien à faire, rien de compté', (tester) async {
    me.value = _member(Role.chargeFinances);
    await pump(tester);
    expect(
      find.text('Seul le Directeur peut faire une sauvegarde.'),
      findsOneWidget,
    );
    expect(k('backup-start'), findsNothing);
    expect(backups.estimates, isEmpty);
  });

  testWidgets('consulter : ouvre la page, fermée au droit perdu', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'backup-open');
    expect(k('backup-view-pick'), findsOneWidget);
    me.value = _member(Role.chargeFinances);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(k('backup-view-pick'), findsNothing);
    expect(
      find.text('Seul le Directeur peut consulter une sauvegarde.'),
      findsOneWidget,
    );
  });

  testWidgets('consulter : pas pendant une sauvegarde', (tester) async {
    await pump(tester);
    backups.gate = Completer();
    await tap(tester, 'backup-start', settle: false);
    expect(enabled(tester, 'backup-open'), isFalse);
    backups.gate!.complete();
    await tester.pumpAndSettle();
    expect(enabled(tester, 'backup-open'), isTrue);
  });
}
