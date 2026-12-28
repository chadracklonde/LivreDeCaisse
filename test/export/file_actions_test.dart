import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// Dépendance de file_picker : aucun paquet de plus pour les tests.
// ignore: depend_on_referenced_packages
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import 'package:livre_de_caisse/export/csv.dart';
import 'package:livre_de_caisse/export/file_actions.dart';
import 'package:livre_de_caisse/export/report_sheets.dart';
import 'package:livre_de_caisse/export/xlsx.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart' show PdfActionException;

class _Fake implements FilePlatform {
  final calls = <String>[];
  Object? shareError, saveError;
  SaveOutcome outcome = SaveOutcome.saved;

  @override
  Future<void> share(Uint8List bytes, String fileName, String mimeType) async {
    calls.add('partager $fileName $mimeType');
    if (shareError case final e?) throw e;
  }

  @override
  Future<SaveOutcome> save(
    Uint8List bytes,
    String fileName,
    String mimeType,
  ) async {
    calls.add('enregistrer $fileName $mimeType');
    if (saveError case final e?) throw e;
    return outcome;
  }
}

class _FakeShare extends SharePlatform {
  ShareParams? params;
  ShareResult result = const ShareResult('', ShareResultStatus.dismissed);
  Object? error;

  @override
  Future<ShareResult> share(ShareParams params) async {
    this.params = params;
    if (error case final e?) throw e;
    return result;
  }
}

/// Fenêtre d'enregistrement qui rend [answer] ; `null` dans un navigateur, où le
/// fichier est téléchargé, ou si l'utilisateur renonce.
class _FakePicker extends FilePickerPlatform {
  Uri? answer;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => answer;
}

void main() {
  test('nom de fichier : signes sûrs partout, longueur bornée', () {
    for (final (name, slug) in [
      ('Caisse centrale', 'Caisse-centrale'),
      (r'a\b/c:d*e?f"g<h>i|j', 'a-b-c-d-e-f-g-h-i-j'),
      ('..secret. ', 'secret'),
      ('Dépôt\u200B\n\u0001 n° 2', 'Dépôt-n-2'),
      ('🎉', 'livre'),
      ('  ', 'livre'),
    ]) {
      expect(fileNamePart(name), slug);
    }
    expect(fileNamePart('é' * 300), 'é' * 40);
    // Coupé sur un tiret : il ne reste pas au bout.
    expect(fileNamePart('${'a' * 39} bcd'), 'a' * 39);
    // Un caractère écrit sur deux unités n'est pas coupé en deux.
    expect(fileNamePart('a${'𝐀' * 40}'), 'a${'𝐀' * 19}');
  });

  final bytes = Uint8List.fromList([1, 2, 3]);
  const name = 'Rapport.csv', mime = 'text/csv';

  test('partager : le fichier part avec son nom et son type', () async {
    final fake = _Fake();
    expect(
      await shareFile(bytes, name, mime, platform: fake),
      ShareOutcome.handed,
    );
    expect(fake.calls, ['partager $name $mime']);
  });

  test('partage impossible ici : le fichier est enregistré', () async {
    final fake = _Fake()
      ..shareError = const ShareUnavailable()
      ..outcome = SaveOutcome.downloaded;
    expect(
      await shareFile(bytes, name, mime, platform: fake),
      ShareOutcome.downloaded,
    );
    expect(fake.calls, ['partager $name $mime', 'enregistrer $name $mime']);
  });

  test('une erreur devient un message lisible, sans détail', () async {
    final fake = _Fake()
      ..shareError = StateError('boom')
      ..saveError = StateError('boom');
    for (final (action, expected) in [
      (shareFile, 'partagé'),
      (saveFile, 'enregistré'),
    ]) {
      await expectLater(
        action(bytes, name, mime, platform: fake),
        throwsA(
          isA<PdfActionException>().having(
            (e) => e.messageFr,
            'messageFr',
            allOf(contains(expected), isNot(contains('boom'))),
          ),
        ),
      );
    }
    // Hors du web, un échec n'enregistre rien à l'insu de l'utilisateur.
    expect(fake.calls, hasLength(2));
  });

  test('enregistré, téléchargé ou abandonné : la suite ressort', () async {
    for (final outcome in SaveOutcome.values) {
      final fake = _Fake()..outcome = outcome;
      expect(await saveFile(bytes, name, mime, platform: fake), outcome);
    }
  });

  test(
    'partage impossible, puis enregistrement abandonné : rien à dire',
    () async {
      final fake = _Fake()
        ..shareError = const ShareUnavailable()
        ..outcome = SaveOutcome.cancelled;
      expect(
        await shareFile(bytes, name, mime, platform: fake),
        ShareOutcome.handed,
      );
    },
  );

  test(
    'sans réponse : téléchargé dans un navigateur, abandonné ailleurs',
    () async {
      final picker = _FakePicker();
      FilePickerPlatform.instance = picker;
      Future<SaveOutcome> save({required bool web}) =>
          DeviceFilePlatform(web: web).save(bytes, name, mime);
      expect(await save(web: true), SaveOutcome.downloaded);
      expect(await save(web: false), SaveOutcome.cancelled);
      picker.answer = Uri.file('/tmp/$name');
      expect(await save(web: false), SaveOutcome.saved);
    },
  );

  group('partage de l’appareil', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    // `SharePlus` garde le premier appareil qu'il voit : un seul faux.
    final device = _FakeShare();
    setUpAll(() => SharePlatform.instance = device);

    test('fichier en mémoire, nommé, sans téléchargement caché', () async {
      await const DeviceFilePlatform().share(bytes, name, mime);
      final p = device.params!;
      expect(p.fileNameOverrides, [name]);
      expect(p.files!.single, isA<XFile>());
      expect(await p.files!.single.readAsBytes(), bytes);
      expect(p.files!.single.mimeType, mime);
      expect(p.downloadFallbackEnabled, isFalse);
      // Mac : la fenêtre de partage s'ancre dans la fenêtre.
      expect(p.sharePositionOrigin!.isEmpty, isFalse);
    });

    test('abandonné ou sans réponse : pas une erreur', () async {
      for (final r in [
        const ShareResult('', ShareResultStatus.dismissed),
        ShareResult.unavailable,
      ]) {
        device.result = r;
        await const DeviceFilePlatform().share(bytes, name, mime);
      }
    });

    test('échec : le web enregistre à la place, ailleurs il ressort', () async {
      device.error = Exception('Navigator.canShare() is false');
      await expectLater(
        const DeviceFilePlatform(web: true).share(bytes, name, mime),
        throwsA(isA<ShareUnavailable>()),
      );
      await expectLater(
        const DeviceFilePlatform(web: false).share(bytes, name, mime),
        throwsA(isNot(isA<ShareUnavailable>())),
      );
    });
  });

  test('CSV de plusieurs feuilles : une ligne vide entre elles', () {
    final rows = chainSheets(const [
      Sheet('A', [
        [TextCell('a')],
      ]),
      Sheet('B', [
        [TextCell('b')],
      ]),
    ]);
    expect(String.fromCharCodes(buildCsv(rows).skip(3)), 'a\r\n\r\nb\r\n');
  });
}
