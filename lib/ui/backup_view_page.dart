import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../data/backup_repository.dart';
import '../data/operation_repository.dart' show importQuotaMessage;
import '../domain/backup.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/restore.dart';
import '../export/backup_sheets.dart';
import '../export/file_actions.dart';
import '../export/xlsx.dart';
import '../pdf/pdf_actions.dart' show PdfActionException;
import 'rate_sheet.dart' show formatRateDate;
import 'report_reading.dart' show readFailure;
import 'restore_book_page.dart';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgClosed = 'Seul le Directeur peut consulter une sauvegarde.';
const _msgUnread = "Ce fichier n'a pas pu être lu. Réessayez.";
const _msgNotBuilt = "Le fichier Excel n'a pas pu être fait. Réessayez.";

const _msgNotAdded =
    "Tout n'a pas pu être ajouté. Vérifiez la connexion, puis réessayez : ce "
    'qui est déjà ajouté ne le sera pas deux fois.';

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

/// Contrôler une sauvegarde, voir ce qu'elle contient, l'exporter en Excel :
/// tout cela sur l'appareil. Puis, sur demande, en remettre une partie.
class BackupViewPage extends StatefulWidget {
  const BackupViewPage({
    required this.me,
    required this.workspaceId,
    required this.backups,
    this.now = DateTime.now,
    this.pick = pickBackupFromDevice,
    this.decode = _decodeAside,
    this.buildExcel = _buildAside,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final BackupRepository backups;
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

enum _Work { none, reading, exporting, adding }

class _BackupViewPageState extends State<BackupViewPage> {
  /// La même personne, pour la page de restauration ouverte par-dessus.
  late final ValueNotifier<Member> _me = ValueNotifier(widget.me);

  _Work _work = _Work.none;

  /// Seulement une sauvegarde contrôlée en entier.
  Backup? _backup;

  /// Livres de [_backup].
  ({List<BookRestore> books, int unreadable})? _books;
  String? _problem, _exported;

  bool get _allowed =>
      mounted && widget.me.can(Permission.backup, widget.now());

  @override
  void didUpdateWidget(BackupViewPage old) {
    super.didUpdateWidget(old);
    // Le contenu ne reste pas à la portée de qui a perdu le droit.
    if (!_allowed) {
      _backup = _exported = null;
      _books = null;
    }
    if (old.me == widget.me) return;
    // Après l'image en cours : prévenir l'autre page pendant une construction
    // est interdit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _me.value = widget.me;
    });
  }

  @override
  void dispose() {
    _me.dispose();
    super.dispose();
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
      setState(() {
        _backup = _problem = _exported = null;
        _books = null;
      });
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
      _books = switch (_backup) {
        final b? => bookRestores(b),
        null => null,
      };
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
    } on SheetTooLarge catch (e) {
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

  void _openRestore(Backup backup, BookRestore plan) {
    // Un double appui n'ouvre pas deux pages.
    if (!_allowed || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RestoreBookPage(
            me: _me,
            workspaceId: widget.workspaceId,
            backups: widget.backups,
            backup: backup,
            plan: plan,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  Future<void> _addMissing(Backup backup) async {
    if (_work != _Work.none || !_allowed) return;
    setState(() {
      _work = _Work.adding;
      _problem = _exported = null;
    });
    String? problem, done;
    try {
      final n = await widget.backups.restoreMissing(
        widget.workspaceId,
        widget.me,
        backup,
      );
      done = switch (n) {
        0 => "Rien ne manquait : rien n'a été ajouté.",
        1 => '1 élément ajouté.',
        _ => '${NumberFormat('#,##0', 'fr').format(n)} éléments ajoutés.',
      };
    } catch (e) {
      problem = readFailure(e, quota: importQuotaMessage, failed: _msgNotAdded);
    }
    if (!mounted) return;
    setState(() {
      _work = _Work.none;
      _problem = problem;
      _exported = done;
    });
  }

  List<Widget> _restore(Backup b) {
    final (:books, :unreadable) = _books!;
    final idle = _work == _Work.none;
    final titles = Theme.of(context).textTheme;
    return [
      const Divider(height: 32),
      Semantics(
        header: true,
        child: Text('Restaurer un livre', style: titles.titleMedium),
      ),
      const SizedBox(height: 4),
      const Text(
        'Ses opérations sont remises dans un livre neuf. Rien de ce qui existe '
        "n'est changé.",
      ),
      for (final plan in books) ...[
        const SizedBox(height: 12),
        if (plan.problem case final problem?)
          Text('${plan.saved.name} : $problem')
        else
          OutlinedButton(
            key: Key('restore-open-${plan.saved.id}'),
            style: _minButton,
            onPressed: idle ? () => _openRestore(b, plan) : null,
            child: Text(
              'Restaurer « ${plan.saved.name} »',
              textAlign: TextAlign.center,
            ),
          ),
      ],
      if (books.isEmpty) ...[
        const SizedBox(height: 12),
        const Text('Aucun livre à restaurer dans cette copie.'),
      ],
      if (unreadable > 0) ...[
        const SizedBox(height: 12),
        Text('Livres illisibles dans cette copie : $unreadable.'),
      ],
      const Divider(height: 32),
      Semantics(
        header: true,
        child: Text('Ajouter ce qui manque', style: titles.titleMedium),
      ),
      const SizedBox(height: 4),
      const Text(
        'Clients, articles, réglages des documents et profil de la radio : '
        "ajoutés s'ils manquent, jamais remplacés. Les factures, paiements, "
        'reçus, clôtures, dettes et budgets ne se remettent pas en place : ils '
        'se consultent dans le fichier Excel.',
      ),
      const SizedBox(height: 12),
      OutlinedButton(
        key: const Key('restore-missing'),
        style: _minButton,
        onPressed: idle ? () => unawaited(_addMissing(b)) : null,
        child: const Text('Ajouter ce qui manque'),
      ),
    ];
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
        "appareil. Rien ne change dans la caisse tant que vous ne demandez pas "
        'à restaurer.',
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
      if (backup != null) ...[..._summary(backup), ..._restore(backup)],
      if (_work == _Work.exporting) ..._wait('Préparation du fichier Excel…'),
      if (_work == _Work.adding) ..._wait('Ajout en cours…'),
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
