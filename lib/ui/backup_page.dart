import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/backup_repository.dart';
import '../domain/backup.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../export/file_actions.dart';
import '../pdf/pdf_actions.dart' show PdfActionException;
import 'backup_view_page.dart';
import 'rate_sheet.dart' show formatRateDate;
import 'report_reading.dart' show readFailure;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Lectures gratuites d'un jour, pour toute la radio et la page publique.
const _dailyReads = 50000;

const _msgClosed = 'Seul le Directeur peut faire une sauvegarde.';
const _msgQuota = 'Le quota gratuit du jour est atteint. Réessayez demain.';
const _msgNotCounted =
    "Le nombre d'éléments à lire n'a pas pu être compté. Vérifiez la "
    'connexion, puis réessayez.';
const _msgFailed =
    "La sauvegarde n'a pas pu être faite : tout n'a pas été lu. Aucun fichier "
    "n'a été fait. Vérifiez la connexion, puis réessayez.";

String _shown(int n) => NumberFormat('#,##0', 'fr').format(n);

/// Une estimation, arrondie vers le haut.
int _about(int n) {
  final step = n < 1000 ? 10 : 100;
  return (n / step).ceil() * step;
}

/// Entrée « Sauvegarde » de la page « Réglages », pour le Directeur.
class BackupSection extends StatelessWidget {
  const BackupSection({required this.onOpen, super.key});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(
          'Sauvegarde',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 8),
      const Text('Garder dans un fichier une copie des données de la radio.'),
      const SizedBox(height: 12),
      FilledButton(
        key: const Key('settings-backup'),
        style: _minButton,
        // Un double appui n'ouvre pas deux pages.
        onPressed: () {
          if (ModalRoute.of(context)?.isCurrent ?? true) onOpen();
        },
        child: const Text('Faire une sauvegarde'),
      ),
    ],
  );
}

/// La page n'est plus là, ou la personne n'est plus Directeur : la lecture
/// s'arrête, sans rien coûter de plus.
class _Stopped implements Exception {
  const _Stopped();
}

const _msgTooBig =
    "Ce fichier dépasse 200 Mo : l'application ne pourra pas le relire. ";

/// Copie lue en entier, prête à enregistrer.
typedef _Copy = ({
  Uint8List bytes,
  String name,
  DateTime at,
  bool withPhotos,
  String content,
});

/// Faire une copie de tout l'espace dans un fichier.
class BackupPage extends StatefulWidget {
  const BackupPage({
    required this.me,
    required this.workspaceId,
    required this.backups,
    this.now = DateTime.now,
    this.prefs = SharedPreferences.getInstance,
    this.encode = _encodeAside,
    this.pick = pickBackupFromDevice,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final BackupRepository backups;
  final DateTime Function() now;
  final Future<SharedPreferences> Function() prefs;

  /// Fabrique le fichier ; hors du navigateur, sans arrêter l'écran.
  final Future<Uint8List> Function(Backup backup) encode;

  /// Choix du fichier à consulter.
  final PickBackup pick;

  static Future<Uint8List> _encodeAside(Backup b) => compute(encodeBackup, b);

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  /// La même personne, pour la page de consultation ouverte par-dessus.
  late final ValueNotifier<Member> _me = ValueNotifier(widget.me);

  bool _photos = false;

  /// Lectures prévues pour le choix du moment ; `null` tant qu'inconnues.
  int? _reads;
  String? _countProblem;
  int _countings = 0;

  /// Dernière sauvegarde enregistrée depuis cet appareil.
  DateTime? _last;
  bool _lastRead = false, _lastUnknown = false;

  bool _busy = false;

  /// Avancement de la lecture ; `null` avant la première page.
  ({int done, int total})? _progress;
  _Copy? _copy;

  /// `null` tant que le fichier n'est ni enregistré ni téléchargé.
  SaveOutcome? _saved;
  String? _problem;

  bool get _allowed =>
      mounted && widget.me.can(Permission.backup, widget.now());

  /// Une clé par espace, non par personne : c'est l'appareil qui a la copie.
  String get _key => 'sauvegarde_faite_${widget.workspaceId}';

  @override
  void initState() {
    super.initState();
    if (!_allowed) return;
    unawaited(_readLast());
    unawaited(_countReads());
  }

  @override
  void didUpdateWidget(BackupPage old) {
    super.didUpdateWidget(old);
    // Le fichier lu ne reste pas à la portée de qui a perdu le droit.
    if (!_allowed) _copy = null;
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

  void _openView() {
    // Un double appui n'ouvre pas deux pages.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => BackupViewPage(
              me: me,
              workspaceId: widget.workspaceId,
              backups: widget.backups,
              now: widget.now,
              pick: widget.pick,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _readLast() async {
    DateTime? last;
    var unknown = false;
    try {
      final text = (await widget.prefs()).getString(_key);
      if (text != null) last = DateTime.parse(text);
    } catch (_) {
      unknown = true;
    }
    if (!mounted || _last != null) return;
    setState(() {
      _last = last;
      _lastRead = true;
      _lastUnknown = unknown;
    });
  }

  Future<void> _countReads() async {
    final counting = ++_countings;
    setState(() {
      _reads = null;
      _countProblem = null;
    });
    int? reads;
    String? problem;
    try {
      reads = await widget.backups.estimateReads(
        widget.workspaceId,
        photos: _photos,
      );
    } catch (e) {
      problem = readFailure(e, quota: _msgQuota, failed: _msgNotCounted);
    }
    if (!mounted || counting != _countings) return;
    setState(() {
      _reads = reads;
      _countProblem = problem;
    });
  }

  Future<void> _start() async {
    if (_busy || !_allowed) return;
    setState(() {
      _busy = true;
      _progress = null;
      _copy = null;
      _saved = null;
      _problem = null;
    });
    String? problem;
    try {
      final backup = await widget.backups.read(
        widget.workspaceId,
        widget.me,
        photos: _photos,
        onProgress: (done, total) {
          if (!_allowed) throw const _Stopped();
          setState(() => _progress = (done: done, total: total));
        },
      );
      final bytes = await widget.encode(backup);
      if (!_allowed) throw const _Stopped();
      _copy = _toCopy(backup, bytes);
    } on _Stopped {
      // La page dit déjà pourquoi, ou n'est plus là.
    } catch (e) {
      problem = readFailure(e, quota: _msgQuota, failed: _msgFailed);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
    });
    // Trop gros, le fichier attend que la personne ait lu la mise en garde.
    if (_copy case final copy? when !_tooBig(copy)) await _save();
  }

  static bool _tooBig(_Copy copy) => copy.bytes.length > backupMaxBytes;

  static _Copy _toCopy(Backup b, Uint8List bytes) {
    final count = b.collections.values.fold(0, (n, docs) => n + docs.length);
    return (
      bytes: bytes,
      name: backupFileName(b.at, 'json'),
      at: b.at,
      withPhotos: b.withPhotos,
      content:
          '${_shown(count)} ${count < 2 ? 'élément copié' : 'éléments copiés'}, '
          '${b.withPhotos ? 'avec' : 'sans'} les photos des reçus.',
    );
  }

  Future<void> _save() async {
    final copy = _copy;
    if (_busy || copy == null) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    var outcome = SaveOutcome.cancelled;
    String? problem;
    try {
      outcome = await saveFile(copy.bytes, copy.name, 'application/json');
    } on PdfActionException catch (e) {
      problem = e.messageFr;
    }
    final saved = outcome != SaveOutcome.cancelled;
    if (saved) {
      try {
        final prefs = await widget.prefs();
        await prefs.setString(_key, copy.at.toUtc().toIso8601String());
      } catch (_) {
        // La date affichée plus tard sera plus ancienne, jamais trop récente.
        debugPrint('Date de la sauvegarde : écriture impossible');
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
      if (saved) {
        _saved = outcome;
        _last = copy.at;
        _lastRead = true;
        _lastUnknown = false;
      }
    });
  }

  Widget _error(String text) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Semantics(
      liveRegion: true,
      child: Text(
        text,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    ),
  );

  String get _lastText {
    if (_lastUnknown) {
      return "La date de la dernière sauvegarde n'a pas pu être lue sur cet "
          'appareil.';
    }
    final last = _last;
    return last == null
        ? 'Aucune sauvegarde faite sur cet appareil'
        : 'Dernière sauvegarde faite sur cet appareil : '
              '${formatRateDate(last)}';
  }

  /// Coût de la lecture, à connaître avant de la lancer.
  List<Widget> _cost() {
    final reads = _reads;
    if (_countProblem case final problem?) {
      return [
        _error(problem),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('backup-recount'),
          style: _minButton,
          onPressed: () => unawaited(_countReads()),
          child: const Text('Réessayer'),
        ),
      ];
    }
    if (reads == null) {
      return const [
        SizedBox(height: 12),
        Text('Compte des éléments à lire en cours…'),
      ];
    }
    return [
      const SizedBox(height: 12),
      Text(
        'Cette sauvegarde lira environ ${_shown(_about(reads))} éléments, sur '
        'les ${_shown(_dailyReads)} permis chaque jour à toute la radio.',
      ),
      if (reads > _dailyReads) _error('Elle ne peut pas se faire en un jour.'),
    ];
  }

  List<Widget> _reading() {
    final p = _progress;
    // Tout lu : le contrôle et l'écriture du fichier restent à faire.
    final value = p == null || p.total == 0 || p.done >= p.total
        ? null
        : p.done / p.total;
    return [
      const SizedBox(height: 16),
      LinearProgressIndicator(
        value: value,
        semanticsLabel: 'Sauvegarde en cours',
      ),
      const SizedBox(height: 8),
      Text(switch (p) {
        null => 'Lecture en cours…',
        _ when value == null => 'Contrôle et préparation du fichier…',
        (:final done, :final total) =>
          '${_shown(done)} éléments lus sur ${_shown(total)}',
      }),
      const SizedBox(height: 8),
      const Text("Gardez cette page ouverte jusqu'à la fin."),
    ];
  }

  List<Widget> _result(_Copy copy) => [
    const SizedBox(height: 16),
    Semantics(
      liveRegion: true,
      child: Text(switch (_saved) {
        SaveOutcome.saved =>
          'Fichier enregistré : ${copy.name}. ${copy.content}',
        SaveOutcome.downloaded =>
          "Fichier téléchargé : ${copy.name}. Vérifiez qu'il est bien dans "
              'vos téléchargements. ${copy.content}',
        _ =>
          "La copie est prête, mais elle n'est pas encore enregistrée. "
              '${copy.content}',
      }),
    ),
    if (_tooBig(copy))
      _error(
        copy.withPhotos
            ? '${_msgTooBig}Refaites la sauvegarde sans les photos.'
            : _msgTooBig.trimRight(),
      ),
    if (_saved == null) ...[
      const SizedBox(height: 12),
      FilledButton(
        key: const Key('backup-save'),
        style: _minButton,
        onPressed: _busy ? null : () => unawaited(_save()),
        child: const Text('Enregistrer le fichier'),
      ),
    ],
  ];

  List<Widget> _content() {
    if (!_allowed) return const [Text(_msgClosed)];
    final copy = _copy, reads = _reads;
    final reading = _busy && copy == null;
    return [
      const Text(
        'Une copie des livres, des documents, des paiements, des reçus, du '
        "journal et des réglages, dans un fichier. N'y sont pas : les "
        'invitations, les fiches de vérification ouvertes par le code QR et '
        'les coordonnées de la page publique.',
      ),
      const SizedBox(height: 12),
      const Text(
        "Ce fichier contient toutes les données d'argent de la radio. "
        'Gardez-le en lieu sûr.',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 12),
      if (_lastRead) Text(_lastText),
      const SizedBox(height: 12),
      SwitchListTile(
        key: const Key('backup-photos'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Ajouter les photos des reçus'),
        subtitle: const Text('Le fichier sera plus gros et plus long à faire.'),
        value: _photos,
        onChanged: _busy
            ? null
            : (on) {
                _photos = on;
                unawaited(_countReads());
              },
      ),
      ..._cost(),
      if (reading) ..._reading(),
      if (_problem case final problem?) _error(problem),
      if (copy != null) ..._result(copy),
      if (!reading) ...[
        const SizedBox(height: 16),
        (copy == null ? FilledButton.new : OutlinedButton.new)(
          key: const Key('backup-start'),
          style: _minButton,
          onPressed: _busy || reads == null || reads > _dailyReads
              ? null
              : () => unawaited(_start()),
          child: Text(
            copy == null ? 'Faire la sauvegarde' : 'Refaire une sauvegarde',
          ),
        ),
      ],
      const Divider(height: 32),
      const Text(
        'Voir ce que contient une sauvegarde déjà faite, ou en restaurer un '
        'livre.',
      ),
      const SizedBox(height: 12),
      OutlinedButton(
        key: const Key('backup-open'),
        style: _minButton,
        onPressed: _busy ? null : _openView,
        child: const Text('Consulter une sauvegarde'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Sauvegarde')),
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
