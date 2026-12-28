import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../domain/backup.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../export/backup_sheets.dart';
import '../export/file_actions.dart';
import '../export/xlsx.dart';
import '../pdf/pdf_actions.dart' show PdfActionException;
import 'rate_sheet.dart' show formatRateDate;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgClosed = 'Seul le Directeur peut consulter une sauvegarde.';
const _msgUnread = "Ce fichier n'a pas pu être lu. Réessayez.";
const _msgNotBuilt = "Le fichier Excel n'a pas pu être fait. Réessayez.";

/// Choix d'une sauvegarde ; `null` si l'utilisateur renonce. Lève
/// [BackupException] si le fichier est trop gros, sans le lire.
typedef PickBackup = Future<Uint8List?> Function();

/// Tous les fichiers sont proposés : certains téléphones grisent les `.json`
/// quand on filtre. Le contenu décide.
Future<Uint8List?> pickBackupFromDevice() async {
  final file = await FilePicker.pickFile(type: FileType.any);
  if (file == null) return null;
  if ((await file.length() ?? 0) > backupMaxBytes) throw backupTooLarge;
  return file.readAsBytes();
}

/// Contrôler une sauvegarde, voir ce qu'elle contient, l'exporter en Excel.
/// Tout se passe sur l'appareil : rien n'est lu ni écrit au serveur.
class BackupViewPage extends StatefulWidget {
  const BackupViewPage({
    required this.me,
    this.now = DateTime.now,
    this.pick = pickBackupFromDevice,
    this.decode = _decodeAside,
    this.buildExcel = _buildAside,
    super.key,
  });

  final Member me;
  final DateTime Function() now;
  final PickBackup pick;

  /// Hors du navigateur, ces deux étapes n'arrêtent pas l'écran.
  final Future<Backup> Function(Uint8List bytes) decode;
  final Future<Uint8List> Function(Backup backup) buildExcel;

  static Future<Backup> _decodeAside(Uint8List bytes) =>
      compute(decodeBackup, bytes);

  static Future<Uint8List> _buildAside(Backup b) => compute(_excel, b);

  static Uint8List _excel(Backup b) => buildXlsx(backupSheets(b));

  @override
  State<BackupViewPage> createState() => _BackupViewPageState();
}

enum _Work { none, reading, exporting }

class _BackupViewPageState extends State<BackupViewPage> {
  _Work _work = _Work.none;

  /// Seulement une sauvegarde contrôlée en entier.
  Backup? _backup;
  String? _problem, _exported;

  bool get _allowed =>
      mounted && widget.me.can(Permission.backup, widget.now());

  @override
  void didUpdateWidget(BackupViewPage old) {
    super.didUpdateWidget(old);
    // Le contenu ne reste pas à la portée de qui a perdu le droit.
    if (!_allowed) _backup = _exported = null;
  }

  Future<void> _open() async {
    if (_work != _Work.none || !_allowed) return;
    setState(() => _work = _Work.reading);
    Backup? backup;
    String? problem;
    try {
      final bytes = await widget.pick();
      if (!mounted) return;
      if (bytes == null) {
        setState(() => _work = _Work.none);
        return;
      }
      // L'ancien contenu part avant le contrôle du nouveau fichier.
      setState(() => _backup = _problem = _exported = null);
      await WidgetsBinding.instance.endOfFrame;
      backup = await widget.decode(bytes);
    } on BackupException catch (e) {
      problem = e.messageFr;
    } on Object {
      problem = _msgUnread;
    }
    if (!mounted) return;
    setState(() {
      _work = _Work.none;
      _backup = _allowed ? backup : null;
      _problem = problem;
      _exported = null;
    });
  }

  Future<void> _export() async {
    final backup = _backup;
    if (_work != _Work.none || backup == null || !_allowed) return;
    setState(() {
      _work = _Work.exporting;
      _problem = _exported = null;
    });
    final name = backupFileName(backup.at, ExportFormat.xlsx.extension);
    String? problem, exported;
    try {
      // Laisse l'attente s'afficher : la suite peut occuper l'appareil.
      await WidgetsBinding.instance.endOfFrame;
      final bytes = await widget.buildExcel(backup);
      if (_allowed) {
        exported = switch (await saveFile(
          bytes,
          name,
          ExportFormat.xlsx.mimeType,
        )) {
          SaveOutcome.saved => 'Fichier enregistré : $name.',
          SaveOutcome.downloaded =>
            "Fichier téléchargé : $name. Vérifiez qu'il est bien dans vos "
                'téléchargements.',
          SaveOutcome.cancelled => null,
        };
      }
    } on PdfActionException catch (e) {
      problem = e.messageFr;
    } on Object {
      problem = _msgNotBuilt;
    }
    if (!mounted) return;
    setState(() {
      _work = _Work.none;
      _problem = problem;
      _exported = exported;
    });
  }

  List<Widget> _wait(String text) => [
    const SizedBox(height: 16),
    LinearProgressIndicator(semanticsLabel: text),
    const SizedBox(height: 8),
    Text(text),
  ];

  Widget _count(String label, String count) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Text(count),
      ],
    ),
  );

  List<Widget> _summary(Backup b) {
    final missing = [
      for (final name in const [
        ...backupCollections,
        ...backupBookCollections,
        backupPhotos,
      ])
        if (!b.collections.containsKey(name)) backupLabel(name),
    ];
    return [
      const SizedBox(height: 16),
      Semantics(
        header: true,
        child: Text(
          'Sauvegarde du ${formatRateDate(b.at)}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 4),
      Text('Faite par ${b.byName}'),
      const SizedBox(height: 12),
      for (final name in backupOrder(b))
        _count(
          backupLabel(name),
          NumberFormat('#,##0', 'fr').format(b.collections[name]!.length),
        ),
      if (missing.isNotEmpty) ...[
        const SizedBox(height: 8),
        // Absent n'est pas zéro.
        Text('Pas dans cette copie : ${missing.join(', ')}.'),
      ],
      const SizedBox(height: 16),
      const Text(
        "Le fichier Excel contiendra lui aussi toutes les données d'argent de "
        'la radio. Gardez-le en lieu sûr.',
      ),
      const SizedBox(height: 12),
      FilledButton(
        key: const Key('backup-view-export'),
        style: _minButton,
        onPressed: _work == _Work.none ? () => unawaited(_export()) : null,
        child: const Text('Exporter en Excel'),
      ),
    ];
  }

  List<Widget> _content() {
    if (!_allowed) return const [Text(_msgClosed)];
    final backup = _backup;
    return [
      const Text(
        "Choisissez un fichier de sauvegarde. Il est contrôlé puis lu sur cet "
        "appareil : rien n'est envoyé, et rien ne change dans la caisse.",
      ),
      const SizedBox(height: 12),
      (backup == null ? FilledButton.new : OutlinedButton.new)(
        key: const Key('backup-view-pick'),
        style: _minButton,
        onPressed: _work == _Work.none ? () => unawaited(_open()) : null,
        child: Text(
          backup == null ? 'Choisir un fichier' : 'Choisir un autre fichier',
        ),
      ),
      if (_work == _Work.reading) ..._wait('Lecture et contrôle du fichier…'),
      if (backup != null) ..._summary(backup),
      if (_work == _Work.exporting) ..._wait('Préparation du fichier Excel…'),
      if (_problem ?? _exported case final text?)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: _problem == null
                  ? null
                  : TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Consulter une sauvegarde')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _content(),
            ),
          ),
        ),
      ),
    ),
  );
}
