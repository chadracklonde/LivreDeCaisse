import 'dart:typed_data';
import 'dart:ui' show Offset, PlatformDispatcher, Rect;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:share_plus/share_plus.dart';

import '../domain/truncate.dart';
import '../pdf/pdf_actions.dart' show PdfActionException;

/// Format d'un fichier exporté.
enum ExportFormat {
  pdf('PDF', 'pdf', 'application/pdf'),
  xlsx(
    'Excel',
    'xlsx',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ),
  csv('CSV', 'csv', 'text/csv');

  const ExportFormat(this.label, this.extension, this.mimeType);

  final String label, extension, mimeType;
}

/// [name] pour un nom de fichier : lettres, chiffres et tirets, 40 unités au
/// plus, donc accepté par tous les systèmes. `livre` s'il n'en reste rien.
String fileNamePart(String name) {
  final clean = name
      .replaceAll(RegExp(r'\p{Cf}', unicode: true), '')
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), '-')
      .replaceFirst(RegExp('^-'), '');
  final short = truncate(clean, 40).replaceFirst(RegExp(r'-$'), '');
  return short.isEmpty ? 'livre' : short;
}

/// Suite d'un enregistrement. Un navigateur télécharge sans dire où, ni si
/// l'utilisateur l'a refusé : [downloaded] ne promet pas plus.
enum SaveOutcome { saved, downloaded, cancelled }

/// Ce que l'appareil sait faire d'un fichier gardé en mémoire.
abstract class FilePlatform {
  /// Un partage abandonné n'est pas une erreur. Lève [ShareUnavailable] si cet
  /// appareil ne sait pas partager de fichier.
  Future<void> share(Uint8List bytes, String fileName, String mimeType);

  /// [SaveOutcome.cancelled] si l'utilisateur renonce dans la fenêtre
  /// d'enregistrement.
  Future<SaveOutcome> save(Uint8List bytes, String fileName, String mimeType);
}

/// Le navigateur ne sait pas partager ce fichier.
class ShareUnavailable implements Exception {
  const ShareUnavailable();
}

class DeviceFilePlatform implements FilePlatform {
  const DeviceFilePlatform({this.web = kIsWeb});

  final bool web;

  @override
  Future<void> share(Uint8List bytes, String fileName, String mimeType) async {
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, name: fileName, mimeType: mimeType)],
          // Hors du web, `XFile` ne garde pas le nom.
          fileNameOverrides: [fileName],
          // Sinon le fichier serait téléchargé sans que l'écran le sache.
          downloadFallbackEnabled: false,
          sharePositionOrigin: _windowCenter(),
        ),
      );
    } on Object {
      if (web) throw const ShareUnavailable();
      rethrow;
    }
  }

  /// Point d'ancrage de la fenêtre de partage du Mac.
  static Rect? _windowCenter() {
    final view = PlatformDispatcher.instance.implicitView;
    if (view == null) return null;
    final size = view.physicalSize / view.devicePixelRatio;
    return Rect.fromCenter(
      center: size.center(Offset.zero),
      width: 1,
      height: 1,
    );
  }

  @override
  Future<SaveOutcome> save(
    Uint8List bytes,
    String fileName,
    String mimeType,
  ) async {
    final saved = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: 'Enregistrer le fichier',
    );
    // Dans un navigateur, `file_picker` télécharge et ne rend rien.
    if (web) return SaveOutcome.downloaded;
    return saved == null ? SaveOutcome.cancelled : SaveOutcome.saved;
  }
}

/// Point d'injection : les tests y mettent un faux.
FilePlatform filePlatform = const DeviceFilePlatform();

/// Suite d'un partage : fichier remis à l'appareil, ou enregistré à la place.
enum ShareOutcome { handed, downloaded }

/// Ouvre le partage de l'appareil ; là où il n'existe pas, enregistre le
/// fichier.
Future<ShareOutcome> shareFile(
  Uint8List bytes,
  String fileName,
  String mimeType, {
  FilePlatform? platform,
}) async {
  final device = platform ?? filePlatform;
  try {
    await device.share(bytes, fileName, mimeType);
    return ShareOutcome.handed;
  } on ShareUnavailable {
    final saved = await saveFile(bytes, fileName, mimeType, platform: device);
    return saved == SaveOutcome.cancelled
        ? ShareOutcome.handed
        : ShareOutcome.downloaded;
  } on Object {
    throw const PdfActionException(
      'Le fichier n’a pas pu être partagé. Réessayez, ou enregistrez-le.',
    );
  }
}

/// Enregistre le fichier là où l'utilisateur le choisit, ou le télécharge dans
/// un navigateur.
Future<SaveOutcome> saveFile(
  Uint8List bytes,
  String fileName,
  String mimeType, {
  FilePlatform? platform,
}) async {
  try {
    return await (platform ?? filePlatform).save(bytes, fileName, mimeType);
  } on Object {
    throw const PdfActionException(
      'Le fichier n’a pas pu être enregistré. Réessayez.',
    );
  }
}
