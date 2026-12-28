import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/crash_reporter.dart';
import '../data/loaded.dart';
import '../domain/crash_report.dart';
import '../domain/member.dart';
import 'offline_notice.dart';
import 'rate_sheet.dart' show formatRateDate;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgNone = 'Aucun plantage signalé.';
const _msgError =
    'Impossible de lire les plantages. Fermez cette page, puis rouvrez-la.';
const _msgNotDeleted =
    "Le plantage n'a pas été supprimé. Réessayez avec une connexion.";

/// Nom lisible de la plateforme d'un rapport.
String _platformName(String platform) => switch (platform) {
  'android' => 'Android',
  'macos' => 'Mac',
  'windows' => 'Windows',
  _ => platform,
};

DateTime _at(CrashReport r) => DateTime.fromMillisecondsSinceEpoch(r.atMs);

int _times(List<CrashReport> group) =>
    group.fold(0, (total, r) => total + r.count);

/// De quoi réparer, à transmettre : sans dire à qui c'est arrivé.
String _copyText(List<CrashReport> group) {
  final first = group.first;
  final platforms = {for (final r in group) _platformName(r.platform)};
  return [
    first.type,
    'Version ${first.version}, ${platforms.join(', ')}',
    '${_times(group)} fois, la dernière le ${formatRateDate(_at(first))}',
    first.stack,
  ].join('\n');
}

/// « Rapports de plantage », dans les réglages : l'interrupteur, et la page pour
/// le Directeur ([onOpen]).
class CrashSection extends StatefulWidget {
  const CrashSection({required this.crashes, this.onOpen, super.key});

  /// Absent : rien n'est envoyé d'ici, donc rien à régler.
  final CrashReporter? crashes;
  final VoidCallback? onOpen;

  @override
  State<CrashSection> createState() => _CrashSectionState();
}

class _CrashSectionState extends State<CrashSection> {
  /// `null` tant que rien n'est lu.
  bool? _on;
  bool _busy = false, _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final on = await widget.crashes?.isOn();
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool on) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    var failed = false;
    try {
      await widget.crashes!.setOn(on);
    } catch (_) {
      failed = true;
    }
    // Ce que l'appareil a vraiment retenu.
    await _load();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Rapports de plantage',
            style: theme.textTheme.titleMedium,
          ),
        ),
        if (widget.crashes != null) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            key: const Key('crash-switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Envoyer les rapports de plantage'),
            subtitle: const Text(
              "Ni montant, ni nom de client : l'endroit du programme, la "
              'version et votre compte.',
            ),
            value: _on ?? false,
            onChanged: _on == null || _busy
                ? null
                : (on) => unawaited(_set(on)),
          ),
          if (_failed)
            Semantics(
              liveRegion: true,
              child: Text(
                "Le réglage n'a pas pu être enregistré sur cet appareil. "
                'Réessayez.',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
        ],
        if (widget.onOpen case final onOpen?) ...[
          const SizedBox(height: 12),
          OutlinedButton(
            key: const Key('settings-crashes'),
            style: _minButton,
            // Un double appui n'ouvre pas deux pages.
            onPressed: () {
              if (ModalRoute.of(context)?.isCurrent ?? true) onOpen();
            },
            child: const Text('Voir les plantages'),
          ),
        ],
      ],
    );
  }
}

/// « Plantages » : ce que les appareils ont envoyé. Réservée, par les règles, au
/// Directeur.
class CrashReportsPage extends StatefulWidget {
  const CrashReportsPage({
    required this.workspaceId,
    required this.reports,
    required this.members,
    this.now = DateTime.now,
    super.key,
  });

  final String workspaceId;
  final CrashReportRepository reports;

  /// Pour nommer la personne : un rapport ne porte que son compte.
  final Stream<List<Member>> Function() members;
  final DateTime Function() now;

  @override
  State<CrashReportsPage> createState() => _CrashReportsPageState();
}

class _CrashReportsPageState extends State<CrashReportsPage> {
  late final StreamSubscription<Loaded<List<CrashReport>>> _reportsSub;
  late final StreamSubscription<List<Member>> _membersSub;
  Loaded<List<CrashReport>>? _reports;
  Map<String, String> _names = const {};
  bool _failed = false;

  /// Premiers rapports des groupes en cours de suppression.
  final _deleting = <String>{};

  @override
  void initState() {
    super.initState();
    _reportsSub = widget.reports
        .watch(widget.workspaceId)
        .listen(
          (l) => setState(() {
            _reports = l;
            _failed = false;
          }),
          onError: (Object _) => setState(() => _failed = true),
        );
    _membersSub = widget.members().listen(
      (members) => setState(
        () => _names = {for (final m in members) m.uid: m.displayName},
      ),
      // Sans les noms, les plantages se lisent quand même.
      onError: (Object _) {},
    );
    unawaited(_sweep());
  }

  Future<void> _sweep() async {
    try {
      await widget.reports.sweep(widget.workspaceId, widget.now());
    } catch (_) {
      // Refait à la prochaine ouverture.
    }
  }

  @override
  void dispose() {
    unawaited(_reportsSub.cancel());
    unawaited(_membersSub.cancel());
    super.dispose();
  }

  Future<void> _copy(List<CrashReport> group) async {
    final messenger = ScaffoldMessenger.of(context);
    var said = 'Plantage copié.';
    try {
      await Clipboard.setData(ClipboardData(text: _copyText(group)));
    } catch (_) {
      said = "La copie n'a pas marché.";
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(said)));
    }
  }

  Future<void> _delete(List<CrashReport> group) async {
    final messenger = ScaffoldMessenger.of(context);
    final key = group.first.id;
    setState(() => _deleting.add(key));
    try {
      for (final r in group) {
        await widget.reports.delete(widget.workspaceId, r.id);
      }
    } catch (_) {
      if (messenger.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text(_msgNotDeleted)));
      }
    }
    if (mounted) setState(() => _deleting.remove(key));
  }

  Widget _group(int i, List<CrashReport> group) {
    final theme = Theme.of(context);
    final first = group.first;
    return Card(
      key: Key('crash-group-$i'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(first.type, style: theme.textTheme.titleMedium),
            Text('Version ${first.version}, ${_times(group)} fois'),
            const SizedBox(height: 8),
            for (final r in group)
              Text(
                [
                  _names[r.uid] ?? 'Personne inconnue',
                  _platformName(r.platform),
                  formatRateDate(_at(r)),
                  '${r.count} fois',
                ].join(', '),
              ),
            const SizedBox(height: 8),
            Text(
              first.stack.isEmpty
                  ? 'Endroit du programme inconnu.'
                  : first.stack,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  key: Key('crash-copy-$i'),
                  style: _minButton,
                  onPressed: () => unawaited(_copy(group)),
                  child: const Text('Copier'),
                ),
                TextButton(
                  key: Key('crash-delete-$i'),
                  style: _minButton,
                  onPressed: _deleting.contains(first.id)
                      ? null
                      : () => unawaited(_delete(group)),
                  child: const Text('Supprimer'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Ce qui manque ou n'est pas sûr dans [reports].
  List<String> _notices(Loaded<List<CrashReport>> reports) => [
    if (_failed) _msgError,
    if (reports.fromCache)
      reports.value.isEmpty ? msgNotReceived : msgOfflineData,
    if (reports.skipped > 0)
      '${reports.skipped} rapport(s) illisible(s), absent(s) de cette liste.',
    if (reports.value.length + reports.skipped >= CrashReportRepository.limit)
      'Seuls les ${CrashReportRepository.limit} plus récents sont affichés.',
  ];

  @override
  Widget build(BuildContext context) {
    final reports = _reports;
    final Widget body;
    if (reports == null) {
      body = Center(
        child: _failed
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text(_msgError, textAlign: TextAlign.center),
              )
            : const CircularProgressIndicator(),
      );
    } else {
      final notices = _notices(reports);
      final groups = groupCrashReports(reports.value);
      final top = [
        for (final n in notices)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(n)),
        if (groups.isEmpty && notices.isEmpty) const Text(_msgNone),
      ];
      body = ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: top.length + groups.length,
        itemBuilder: (_, i) => i < top.length
            ? top[i]
            : _group(i - top.length, groups[i - top.length]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Plantages')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: body,
          ),
        ),
      ),
    );
  }
}
