import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../data/backup_repository.dart';
import '../data/operation_repository.dart' show importQuotaMessage;
import '../domain/backup.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/restore.dart';
import 'cashbook_import_page.dart' show importDuration, importKeepOpen;
import 'rate_sheet.dart' show formatRateDate;
import 'report_reading.dart' show readFailure;
import 'server_request.dart' show NoteBox;
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgClosed = 'Seul le Directeur peut restaurer un livre.';
const _msgNotRead =
    "Les livres n'ont pas pu être lus sur le serveur. Vérifiez la connexion, "
    'puis réessayez.';
const _msgNotStarted =
    "La restauration n'a pas pu commencer. Vérifiez la connexion, puis "
    'réessayez.';
const _msgTooMany =
    'Cette restauration dépasse ce qui est permis en un jour. Elle '
    "s'arrêtera et reprendra demain.";

String _shown(int n) => NumberFormat('#,##0', 'fr').format(n);

/// Livre déjà commencé, ou rempli, par cette restauration.
/// [otherCopy] : date de la sauvegarde dont il vient, si ce n'est pas celle-ci.
typedef _Target = ({
  String id,
  String name,
  int already,
  String? problem,
  String? otherCopy,
});

typedef _Result = ({String text, bool failed});

/// Remettre les opérations d'un livre sauvegardé dans un livre neuf, ou
/// continuer dans celui qu'un arrêt a laissé à moitié.
class RestoreBookPage extends StatefulWidget {
  const RestoreBookPage({
    required this.me,
    required this.workspaceId,
    required this.backups,
    required this.backup,
    required this.plan,
    this.now = DateTime.now,
    super.key,
  });

  /// La personne du moment : son droit est relu avant chaque ligne.
  final ValueListenable<Member> me;
  final String workspaceId;
  final BackupRepository backups;
  final Backup backup;
  final BookRestore plan;
  final DateTime Function() now;

  @override
  State<RestoreBookPage> createState() => _RestoreBookPageState();
}

class _RestoreBookPageState extends State<RestoreBookPage> {
  /// `null` tant que le serveur n'a pas répondu : rien ne peut commencer.
  List<_Target>? _targets;
  String? _loadProblem;
  bool _loading = false;

  bool _running = false, _stopping = false, _asking = false;
  int _done = 0;
  _Result? _result;
  ModalRoute<Object?>? _route;

  int get _total => widget.plan.operations.length;

  bool get _allowed =>
      mounted && widget.me.value.can(Permission.backup, widget.now());

  /// Faux dès que la page se ferme, même pendant son animation.
  bool get _open => mounted && (_route?.isActive ?? true);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  Future<void> _load() async {
    if (_loading || !_allowed) return;
    setState(() {
      _loading = true;
      _targets = null;
      _loadProblem = null;
    });
    List<_Target>? targets;
    String? problem;
    try {
      targets = [
        for (final (:book, :already, :otherCopy)
            in await widget.backups.restoreTargets(
              widget.workspaceId,
              widget.backup,
              widget.plan.saved.id,
            ))
          (
            id: book.id,
            name: book.name,
            already: already,
            problem: already < _total
                ? null
                : restoredBalanceProblem(book, widget.plan.saved),
            otherCopy: otherCopy,
          ),
      ];
    } catch (e) {
      problem = readFailure(e, quota: importQuotaMessage, failed: _msgNotRead);
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _targets = targets;
      _loadProblem = problem;
    });
  }

  Future<void> _startNew() async {
    if (_running || _asking) return;
    // Un livre commencé ou rempli existe déjà.
    if (_targets?.isNotEmpty ?? true) {
      final again = await _ask(
        const _Question(
          keyPrefix: 'restore-again',
          title: 'Restaurer une seconde fois ?',
          text:
              'Ces opérations seront dans deux livres restaurés, et comptées '
              'deux fois dans le total de la radio.',
          yes: 'Restaurer encore',
          no: 'Annuler',
        ),
      );
      if (!again) return;
    }
    await _start(null);
  }

  Future<void> _resume(_Target t) async {
    if (_running || _asking) return;
    if (t.otherCopy case final other?) {
      final anyway = await _ask(
        _Question(
          keyPrefix: 'restore-other',
          title: 'Reprendre avec une autre sauvegarde ?',
          text:
              '« ${t.name} » a été commencé avec la sauvegarde du $other. Vous '
              'avez ouvert celle du ${formatRateDate(widget.backup.at)}.\n\n'
              'Les opérations déjà remises ne seront pas corrigées : si elles '
              "ont changé entre les deux dates, c'est l'autre version qui "
              'restera. Pour ne reprendre que ce fichier, restaurez dans un '
              'livre neuf.',
          yes: 'Reprendre quand même',
          no: 'Annuler',
        ),
      );
      if (!anyway) return;
    }
    await _start(t);
  }

  Future<void> _start(_Target? into) async {
    if (_running || !_allowed) return;
    setState(() {
      _running = true;
      _stopping = false;
      _done = into?.already ?? 0;
      _result = null;
    });
    RestoreResult? r;
    String? problem;
    try {
      r = await widget.backups.restoreBook(
        widget.workspaceId,
        widget.me.value,
        widget.backup,
        widget.plan.saved.id,
        intoBookId: into?.id,
        proceed: () => _open && !_stopping && _allowed,
        onProgress: (done, _) {
          if (mounted) setState(() => _done = done);
        },
      );
    } catch (e) {
      problem = readFailure(
        e,
        quota: importQuotaMessage,
        failed: _msgNotStarted,
      );
    }
    if (!mounted) return;
    setState(() {
      _running = false;
      if (r == null) {
        _result = (text: problem!, failed: true);
      } else {
        _result = _describe(r);
        // Relire tout le livre coûterait autant de lectures que d'opérations.
        _targets = [
          for (final t in _targets ?? const <_Target>[])
            if (t.id != r.bookId) t,
          (
            id: r.bookId,
            name: r.bookName,
            already: r.added + r.alreadyThere,
            problem: r.balanceProblem,
            otherCopy: null,
          ),
        ];
      }
    });
    // Le livre neuf a pu être créé malgré l'erreur.
    if (r == null) await _load();
  }

  _Result _describe(RestoreResult r) {
    final there = r.added + r.alreadyThere, name = '« ${r.bookName} »';
    if (r.stopped case final why?) {
      return (
        text: [
          why,
          switch (there) {
            0 => "Aucune opération n'est encore dans $name.",
            1 => '1 opération sur ${_shown(_total)} est dans $name.',
            _ =>
              '${_shown(there)} opérations sur ${_shown(_total)} sont dans '
                  '$name.',
          },
          'Vous pourrez reprendre ici, avec le même fichier.',
        ].join(' '),
        failed: true,
      );
    }
    return (
      text: [
        switch (_total) {
          0 => "$name est prêt : il n'y avait aucune opération.",
          1 => "L'opération est dans $name.",
          _ => 'Les ${_shown(_total)} opérations sont dans $name.',
        },
        r.balanceProblem ??
            'Son solde est celui de la sauvegarde : '
                '${balancesText(widget.plan.saved)}.',
      ].join(' '),
      failed: r.balanceProblem != null,
    );
  }

  Future<bool> _ask(_Question question) async {
    if (_asking) return false;
    _asking = true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => question,
    );
    _asking = false;
    return yes == true && mounted;
  }

  Future<void> _askStop() async {
    if (!_running || _stopping) return;
    final stop = await _ask(
      const _Question(
        keyPrefix: 'restore-stop',
        title: 'Interrompre la restauration ?',
        text:
            "Elle s'arrêtera après l'opération en cours. Celles déjà remises "
            'restent dans le livre ; vous pourrez reprendre avec le même '
            'fichier.',
        yes: 'Interrompre',
        no: 'Continuer',
      ),
    );
    if (stop && _running) setState(() => _stopping = true);
  }

  // -------------------------------------------------------------- Affichage

  static Widget _line(String text, {bool strong = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(
      text,
      style: strong ? const TextStyle(fontWeight: FontWeight.w600) : null,
    ),
  );

  List<Widget> _progress() => [
    LinearProgressIndicator(
      value: _total == 0 ? null : _done / _total,
      semanticsLabel: 'Avancement de la restauration',
    ),
    const SizedBox(height: 12),
    Text(
      '${_shown(_done)} sur ${_shown(_total)}',
      style: Theme.of(context).textTheme.titleLarge,
    ),
    const SizedBox(height: 8),
    const Text(importKeepOpen),
    const SizedBox(height: 12),
    if (_stopping)
      const Text("Arrêt après l'opération en cours…")
    else
      OutlinedButton(
        key: const Key('restore-stop'),
        style: _minButton,
        onPressed: () => unawaited(_askStop()),
        child: const Text('Interrompre'),
      ),
  ];

  List<Widget> _target(_Target t) => t.already < _total
      ? [
          const SizedBox(height: 12),
          Text(
            'Une restauration de ce livre est commencée dans « ${t.name} » : '
            '${_shown(t.already)} sur ${_shown(_total)}.',
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: Key('restore-into-${t.id}'),
            style: _minButton,
            onPressed: () => unawaited(_resume(t)),
            child: Text(
              'Reprendre dans « ${t.name} »',
              textAlign: TextAlign.center,
            ),
          ),
        ]
      : [
          const SizedBox(height: 12),
          Text(
            [
              'Ce livre est déjà restauré en entier dans « ${t.name} ».',
              ?t.problem,
            ].join(' '),
          ),
        ];

  List<Widget> _choices(List<_Target> targets) {
    final started = [
      for (final t in targets)
        if (t.already < _total) t.already,
    ];
    // Ce qui reste, au mieux.
    final left =
        _total - started.fold<int>(0, (most, n) => n > most ? n : most);
    return [
      _line('Durée probable : ${importDuration(left)}'),
      if (left > restorePerDay) ...[
        const SizedBox(height: 8),
        const NoteBox('restore-many', _msgTooMany),
      ],
      for (final t in targets) ..._target(t),
      const SizedBox(height: 16),
      (targets.isEmpty ? FilledButton.new : OutlinedButton.new)(
        key: const Key('restore-new'),
        style: _minButton,
        onPressed: () => unawaited(_startNew()),
        child: const Text(
          'Restaurer dans un livre neuf',
          textAlign: TextAlign.center,
        ),
      ),
    ];
  }

  List<Widget> _content() {
    if (!_allowed) return const [Text(_msgClosed)];
    final plan = widget.plan, targets = _targets;
    return [
      Semantics(
        header: true,
        child: Text(
          'Livre : ${plan.saved.name}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      _line('Sauvegarde du ${formatRateDate(widget.backup.at)}'),
      const SizedBox(height: 8),
      if (_running)
        ..._progress()
      else ...[
        if (_result case (:final text, :final failed))
          Semantics(
            liveRegion: true,
            child: NoteBox('restore-result', text, warning: failed),
          ),
        _line('Opérations à remettre : ${_shown(_total)}', strong: true),
        if (plan.deleted > 0)
          _line(
            'Opérations supprimées, laissées de côté : ${_shown(plan.deleted)}',
          ),
        _line('Solde de la sauvegarde : ${balancesText(plan.saved)}'),
        const SizedBox(height: 8),
        const Text(
          "Rien n'est remplacé : les opérations vont dans un livre neuf, "
          "« … (restauré) », que vous seul verrez d'abord. Elles porteront "
          "votre nom ; celui de l'auteur d'origine sera dans la note. Les "
          'liens avec les transferts et les factures, et les photos des reçus, '
          'ne reviennent pas.',
        ),
        const SizedBox(height: 8),
        const Text(
          "Si l'ancien livre est encore là, archivez-le ensuite : sinon le "
          'total de la radio compte les deux.',
        ),
        const SizedBox(height: 8),
        if (targets != null)
          ..._choices(targets)
        else if (_loadProblem case final problem?) ...[
          Semantics(
            liveRegion: true,
            child: NoteBox('restore-unread', problem, warning: true),
          ),
          OutlinedButton(
            key: const Key('restore-retry'),
            style: _minButton,
            onPressed: () => unawaited(_load()),
            child: const Text('Réessayer'),
          ),
        ] else ...const [
          LinearProgressIndicator(semanticsLabel: 'Lecture des livres'),
          SizedBox(height: 8),
          Text('Lecture des livres sur le serveur…'),
        ],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Member>(
    valueListenable: widget.me,
    builder: (context, _, _) => PopScope(
      canPop: !_running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_askStop());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Restaurer un livre')),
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
      ),
    ),
  );
}

class _Question extends StatelessWidget {
  const _Question({
    required this.keyPrefix,
    required this.title,
    required this.text,
    required this.yes,
    required this.no,
  });

  final String keyPrefix, title, text, yes, no;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(title),
    content: Text(text),
    actions: [
      TextButton(
        key: Key('$keyPrefix-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: Text(no),
      ),
      FilledButton(
        key: Key('$keyPrefix-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: Text(yes),
      ),
    ],
  );
}
