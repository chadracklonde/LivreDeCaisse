import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../data/recurrence_repository.dart';
import '../domain/book.dart';
import '../domain/categories.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/recurrence.dart';
import 'book_follower.dart';
import 'debt_form.dart' show handOver;
import 'offline_notice.dart';
import 'operation_form.dart' show amountError;
import 'team_page.dart' show PickDate;
import 'text_dialog.dart' show answerDialog;

const _msgNothingAlone =
    'Rien ne s\'enregistre tout seul : validez chaque échéance, ou passez-la.';
const _msgClosed = 'Les récurrences ne vous sont plus accessibles.';
const _msgFormClosed =
    'Formulaire fermé : vous ne pouvez plus modifier les récurrences de ce '
    'livre.';
const _msgChanged =
    'Cette récurrence vient de changer : fermez ce formulaire, vérifiez, puis '
    'recommencez.';
const _msgChangedMeanwhile =
    'Cette récurrence vient de changer : vérifiez, puis recommencez.';
const _msgUnread =
    'La récurrence n\'est plus lue : fermez ce formulaire, puis touchez '
    '« Réessayer ».';
const _msgAwaitsServer =
    'Validation bloquée : votre dernière modification de cette récurrence attend '
    'encore le serveur. Si un collègue a passé ou suspendu l\'échéance '
    'entre-temps, elle pourrait être payée deux fois. Connectez-vous pour '
    'valider.';
const _msgResumedChanged =
    'Récurrence reprise, mais elle avait changé entre-temps : vérifiez ses '
    'échéances.';
const _msgFrozen =
    'Une échéance a déjà été traitée : le départ et la fréquence ne changent '
    'plus. Pour un autre rythme, suspendez cette récurrence et créez-en une '
    'autre.';
const _msgNoRateSet =
    'Fixez d\'abord le taux du jour : sans lui, aucune opération ne '
    's\'enregistre.';
const _msgAskRate =
    'Aucun taux du jour n\'est fixé. Demandez au Directeur ou au Chargé des '
    'finances de le fixer.';

/// Après ce que le serveur n'a pas entièrement confirmé.
const _unsure = ' — à confirmer';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si « Récurrences » s'ouvre à [me].
bool maySeeRecurrences(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.manageBudgets, now);

String _day(int ms) => formatDay(dateFromMs(ms)!);

String _kind(OpKind kind) => kind == OpKind.entree ? 'Entrée' : 'Sortie';

/// `24 ou plus` : au-delà, on ne compte plus.
String _atLeast(int count) =>
    count >= maxDueIndexes ? '$count ou plus' : '$count';

/// Ce que la page sait à l'instant d'une récurrence ; [value] nul : plus lue.
typedef _Live = ({Recurrence? value, bool sure});

/// Vrai si [live] est encore la version [r], d'où part un geste. La révision ne
/// suffit pas : un collègue a pu écrire la même avant nous.
bool _same(_Live live, Recurrence r) => switch (live.value) {
  final v? =>
    v.rev == r.rev &&
        v.updatedAt == r.updatedAt &&
        v.updatedByUid == r.updatedByUid,
  null => false,
};

enum _Missed { keep, skip }

/// Entrées et sorties régulières d'un livre, et leurs échéances à valider. Se
/// ferme si [me] perd ses droits ou son dernier livre.
class RecurrencesPage extends StatefulWidget {
  const RecurrencesPage({
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.now,
    this.pickDate,
    this.initialBookId,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final CashServices cash;
  final DateTime Function() now;
  final PickDate? pickDate;

  /// Livre montré d'abord ; sinon le premier ouvert.
  final String? initialBookId;

  @override
  State<RecurrencesPage> createState() => _RecurrencesPageState();
}

class _RecurrencesPageState extends State<RecurrencesPage> with BookFollower {
  StreamSubscription<Object?>? _sub;

  /// Récurrences du livre ; nulles tant qu'elles ne sont pas arrivées, et après
  /// une erreur.
  Loaded<List<Recurrence>>? _list;
  bool _failed = false;

  /// Révision attendue après un geste en cours, par récurrence : jusque-là, ses
  /// boutons partiraient d'une version dépassée.
  final _expected = <String, int>{};

  RecurrenceRepository get _repo => widget.cash.recurrences;

  int get _today => dayStart(widget.now().toLocal()).millisecondsSinceEpoch;

  @override
  BookScope scopeOf(RecurrencesPage widget) => (
    me: widget.me,
    workspaceId: widget.workspaceId,
    cash: widget.cash,
    now: widget.now,
  );

  @override
  bool mayOpen(Member me, DateTime now) => maySeeRecurrences(me, now);

  @override
  String get keyPrefix => 'recurrences';

  @override
  String get closedText => _msgClosed;

  @override
  String get formClosedText => _msgFormClosed;

  @override
  String get booksFailedText => 'Impossible de charger les livres.';

  @override
  void initState() {
    super.initState();
    final first = widget.initialBookId;
    if (first != null && mayOpen(widget.me, widget.now())) showBook(first);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  void followContent() {
    unawaited(_sub?.cancel());
    _sub = null;
    _list = null;
    _failed = false;
    final id = bookId;
    if (id == null) return;
    _sub = _repo
        .watch(widget.workspaceId, id)
        .listen(
          (l) => setState(() {
            _list = l;
            _failed = false;
            updateFormSoon();
          }),
          onError: (Object _) => setState(() {
            _list = null;
            _failed = true;
            updateFormSoon();
          }),
        );
  }

  static bool _isSure(Loaded<Object?> l) => !l.fromCache && !l.pending;

  _Live _live(Recurrence r) {
    final l = _list;
    return (
      value: l?.value.where((v) => v.id == r.id).firstOrNull,
      sure: l != null && _isSure(l),
    );
  }

  bool _isBusy(Recurrence r) => switch (_expected[r.id]) {
    final rev? => r.rev < rev,
    null => false,
  };

  // ----------------------------------------------------------------- Gestes

  /// Remet [write] à Firestore, avec les boutons de [r] retenus jusqu'à la
  /// révision `r.rev + steps` ou à la réponse. Rend le motif d'un refus
  /// immédiat. [subject] n'a pas été [done].
  Future<String?> _hand(
    Recurrence r,
    Future<void> Function(void Function() onSent) write, {
    required ScaffoldMessengerState? messenger,
    required String label,
    required String confirmed,
    required String queued,
    required String done,
    String subject = 'La récurrence',
    int steps = 1,
    String? Function()? instead,
  }) {
    final target = r.rev + steps;
    // Une création n'a pas encore d'identifiant.
    if (r.id.isNotEmpty) setState(() => _expected[r.id] = target);
    return handOver(
      (onSent) async {
        try {
          await write(onSent);
        } finally {
          if (_expected[r.id] == target) {
            _expected.remove(r.id);
            if (mounted) setState(() {});
          }
        }
      },
      messenger: messenger,
      label: label,
      confirmed: confirmed,
      queued: queued,
      done: done,
      subject: subject,
      instead: instead,
    );
  }

  /// Hors de la file durable : un refus peut passer inaperçu.
  static String _kept(String what) =>
      '$what sur cet appareil, en attente d\'envoi. Si vous fermez '
      'l\'application, un refus ne vous sera pas signalé.';

  void _say(ScaffoldMessengerState? messenger, String? text) {
    if (text == null || !(messenger?.mounted ?? false)) return;
    messenger!.showSnackBar(SnackBar(content: Text(text)));
  }

  void _edit([Recurrence? existing]) => unawaited(
    openForm(
      (book, messenger) => _RecurrenceForm(
        book: book,
        existing: existing,
        live: existing == null ? null : _live(existing),
        save: (r) => _hand(
          r,
          (onSent) => _repo.save(
            widget.workspaceId,
            widget.me,
            r,
            before: existing,
            onSent: onSent,
          ),
          messenger: messenger,
          label: 'Récurrence « ${r.title} »',
          confirmed: 'Récurrence enregistrée.',
          queued: _kept('Récurrence gardée'),
          done: 'enregistrée',
        ),
        delete: (r) => _hand(
          r,
          (onSent) =>
              _repo.delete(widget.workspaceId, widget.me, r, onSent: onSent),
          messenger: messenger,
          label: 'Suppression de « ${r.title} »',
          confirmed: 'Récurrence supprimée.',
          queued: _kept('Suppression gardée'),
          done: 'supprimée',
        ),
        pickDate: widget.pickDate,
        now: widget.now,
      ),
    ),
  );

  void _validate(Recurrence r) => unawaited(
    openForm((book, messenger) {
      final due = _day(r.nextDueMs);
      return _ValidateForm(
        book: book,
        recurrence: r,
        live: _live(r),
        canSetRate: widget.me.can(Permission.setExchangeRate, widget.now()),
        rate: () => widget.cash.rates.watchCurrentLoaded(widget.workspaceId),
        save: ({required amountCents, required rateX100, required date}) {
          var outcome = OccurrenceOutcome.recorded;
          final amount = formatMoney(amountCents, r.currency);
          return _hand(
            r,
            (onSent) async => outcome = await _repo.validate(
              widget.workspaceId,
              widget.me,
              r,
              book: book,
              amountCents: amountCents,
              rateX100: rateX100,
              date: date,
              onSent: onSent,
            ),
            messenger: messenger,
            label: '« ${r.title} », échéance du $due, $amount',
            confirmed:
                'Échéance du $due enregistrée dans « ${book.name} » : $amount.',
            queued:
                'Échéance du $due gardée sur cet appareil, en attente d\'envoi.',
            done: 'enregistrée',
            subject: 'L\'échéance',
            instead: () => outcome.message,
          );
        },
        pickDate: widget.pickDate,
        now: widget.now,
      );
    }),
  );

  /// Vrai si le geste commencé sur [r] peut encore partir, après une question ;
  /// sinon, dit pourquoi.
  bool _stillFrom(Recurrence r, ScaffoldMessengerState? messenger) {
    if (!mounted || !mayEdit) return false;
    if (_same(_live(r), r)) return true;
    _say(messenger, _msgChangedMeanwhile);
    return false;
  }

  Future<void> _skip(Recurrence r) async {
    if (_isBusy(r) || !mayStart()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final due = _day(r.nextDueMs);
    final ok = await withBook(
      () => showDialog<bool>(
        context: context,
        builder: (context) => _Question(
          title: 'Passer cette échéance ?',
          text:
              '« ${r.title} », échéance du $due : elle ne sera pas enregistrée '
              'dans le livre, et ne reviendra pas.',
          actions: [
            TextButton(
              key: const Key('rec-skip-no'),
              style: _minButton,
              onPressed: () => answerDialog(context, false),
              child: const Text('La garder'),
            ),
            FilledButton(
              key: const Key('rec-skip-yes'),
              style: _minButton,
              onPressed: () => answerDialog(context, true),
              child: const Text('Passer'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !_stillFrom(r, messenger)) return;
    _say(
      messenger,
      await _hand(
        r,
        (onSent) =>
            _repo.skip(widget.workspaceId, widget.me, r, onSent: onSent),
        messenger: messenger,
        label: '« ${r.title} », échéance du $due',
        confirmed: 'Échéance du $due passée : la caisse n\'a pas bougé.',
        queued: _kept('Échéance du $due passée'),
        done: 'passée',
        subject: 'L\'échéance',
      ),
    );
  }

  Future<void> _suspend(Recurrence r) async {
    if (_isBusy(r) || !mayStart()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    _say(
      messenger,
      await _hand(
        r,
        (onSent) => _repo.setActive(
          widget.workspaceId,
          widget.me,
          r,
          false,
          onSent: onSent,
        ),
        messenger: messenger,
        label: 'Suspension de « ${r.title} »',
        confirmed: 'Récurrence suspendue.',
        queued: _kept('Suspension gardée'),
        done: 'suspendue',
      ),
    );
  }

  /// Reprend [r]. Celles d'avant aujourd'hui sont manquées : on propose de les
  /// passer d'un coup. Celle d'aujourd'hui reste à traiter.
  Future<void> _resume(Recurrence r) async {
    if (_isBusy(r) || !mayStart()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final missed = dueIndexes(
      r.copyWith(active: true),
      _today - Duration.millisecondsPerDay,
      max: maxDueIndexes + 1,
    ).length;
    var skipped = 0;
    // Un passage refusé : un collègue a traité l'échéance.
    var changed = false;
    if (missed > 0) {
      final count = missed.clamp(1, maxDueIndexes);
      final answer = await withBook(
        () => _askMissed(r, count, more: missed > count),
      );
      if (answer == null || !_stillFrom(r, messenger)) return;
      if (answer == _Missed.skip) skipped = count;
    }
    _say(
      messenger,
      await _hand(
        r,
        (onSent) async {
          // Remis dans l'ordre, sans attendre : chacun part de la révision que
          // laisse le précédent. La reprise vient en dernier, et elle seule dit
          // si la récurrence est reprise.
          final sent = <Future<void>>[];
          var current = r;
          for (var i = 0; i < skipped; i++) {
            sent.add(
              _repo
                  .skip(widget.workspaceId, widget.me, current)
                  .catchError((Object _) => changed = true),
            );
            current = current.copyWith(
              nextIndex: current.nextIndex + 1,
              rev: current.rev + 1,
            );
          }
          sent.add(
            _repo.setActive(
              widget.workspaceId,
              widget.me,
              current,
              true,
              onSent: onSent,
            ),
          );
          await Future.wait(sent);
        },
        steps: skipped + 1,
        instead: () => changed ? _msgResumedChanged : null,
        messenger: messenger,
        label: 'Reprise de « ${r.title} »',
        confirmed: switch (skipped) {
          0 => 'Récurrence reprise.',
          1 => 'Récurrence reprise, 1 échéance passée.',
          _ => 'Récurrence reprise, $skipped échéances passées.',
        },
        queued: _kept('Reprise gardée'),
        done: 'reprise',
      ),
    );
  }

  Future<_Missed?> _askMissed(Recurrence r, int count, {required bool more}) {
    String day(int index) =>
        _day(occurrenceMs(r.startMs, r.frequency, r.nextIndex + index));
    final one = count == 1;
    return showDialog<_Missed>(
      context: context,
      builder: (context) => _Question(
        title: one
            ? 'Passer l\'échéance manquée ?'
            : more
            ? 'Passer les $count premières échéances manquées ?'
            : 'Passer les $count échéances manquées ?',
        text: [
          one ? 'Celle du ${day(0)}.' : 'Du ${day(0)} au ${day(count - 1)}.',
          if (one)
            'Passée, elle ne sera pas enregistrée dans le livre. Gardée, elle '
                'sera à valider.'
          else
            'Passées, elles ne seront pas enregistrées dans le livre. Gardées, '
                'elles seront à valider une par une.',
          if (more)
            'D\'autres resteront à traiter : pour les passer aussi, suspendez '
                'puis reprenez encore.',
        ].join(' '),
        actions: [
          TextButton(
            key: const Key('rec-missed-cancel'),
            style: _minButton,
            onPressed: () => answerDialog(context),
            child: const Text('Annuler'),
          ),
          OutlinedButton(
            key: const Key('rec-missed-keep'),
            style: _minButton,
            onPressed: () => answerDialog(context, _Missed.keep),
            child: Text(one ? 'La garder' : 'Les garder'),
          ),
          FilledButton(
            key: const Key('rec-missed-skip'),
            style: _minButton,
            onPressed: () => answerDialog(context, _Missed.skip),
            child: Text(one ? 'La passer' : 'Les passer'),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) =>
      bookPage('Récurrences', _rows, intro: _msgNothingAlone);

  List<Widget> _rows() {
    final theme = Theme.of(context);
    final list = _list;
    final suspended = [...?list?.value.where((r) => !r.active)];
    return [
      const SizedBox(height: 8),
      if ((list?.fromCache ?? false) || (books?.fromCache ?? false))
        const OfflineNotice(),
      if (book?.archived ?? false)
        const Text('Livre archivé : ses récurrences sont en lecture seule.'),
      if (mayEdit)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const Key('recurrences-add'),
              style: _minButton,
              onPressed: _edit,
              icon: const Icon(Icons.add),
              label: const Text('Nouvelle récurrence'),
            ),
          ),
        ),
      if (_failed)
        failure(
          'Impossible de charger les récurrences : les échéances à traiter ne '
              'sont pas connues.',
          'recurrences-retry',
          () => setState(followContent),
        )
      else if (list == null)
        const Center(child: CircularProgressIndicator())
      else ...[
        if (list.skipped > 0)
          Text(
            list.skipped == 1
                ? '1 récurrence illisible : la liste est incomplète.'
                : '${list.skipped} récurrences illisibles : la liste est '
                      'incomplète.',
            style: TextStyle(color: theme.colorScheme.error),
          ),
        if (list.value.isEmpty)
          list.fromCache || list.skipped > 0
              ? message(
                  msgNotReceived,
                  key: const Key('recurrences-not-received'),
                )
              : message('Aucune récurrence dans ce livre.'),
        for (final r in list.value)
          if (r.active) _card(list, r),
        if (suspended.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Text(
              'Récurrences suspendues',
              style: theme.textTheme.titleMedium,
            ),
          ),
        for (final r in suspended) _card(list, r),
      ],
    ];
  }

  Widget _card(Loaded<List<Recurrence>> list, Recurrence r) {
    final due = dueIndexes(r, _today).length;
    final busy = _isBusy(r);
    final awaits = due > 0 && _repo.awaitsServer(widget.workspaceId, r);
    Widget button(
      String action,
      String label,
      void Function(Recurrence r) run, {
      bool filled = false,
      bool blocked = false,
    }) {
      final key = Key('rec-$action-${r.id}');
      final onPressed = busy || blocked ? null : () => run(r);
      final child = Text(label, semanticsLabel: '$label : ${r.title}');
      return filled
          ? FilledButton(
              key: key,
              style: _minButton,
              onPressed: onPressed,
              child: child,
            )
          : OutlinedButton(
              key: key,
              style: _minButton,
              onPressed: onPressed,
              child: child,
            );
    }

    return _RecurrenceCard(
      r,
      due: due,
      sure: _isSure(list),
      notice: awaits && mayEdit ? _msgAwaitsServer : null,
      actions: [
        if (mayEdit) ...[
          if (due > 0) ...[
            button(
              'validate',
              'Valider',
              _validate,
              filled: true,
              blocked: awaits,
            ),
            button('skip', 'Passer cette échéance', _skip),
          ],
          if (r.active)
            button('suspend', 'Suspendre', _suspend)
          else
            button('resume', 'Reprendre', _resume),
          button('edit', 'Modifier', _edit),
        ],
      ],
    );
  }
}

class _Question extends StatelessWidget {
  const _Question({
    required this.title,
    required this.text,
    required this.actions,
  });

  final String title, text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(title),
    content: Text(text),
    actions: actions,
  );
}

/// Une récurrence et sa plus ancienne échéance à traiter : on les traite dans
/// l'ordre, une par une.
class _RecurrenceCard extends StatelessWidget {
  const _RecurrenceCard(
    this.recurrence, {
    required this.due,
    required this.sure,
    required this.notice,
    required this.actions,
  });

  final Recurrence recurrence;

  /// Nombre d'échéances à traiter ; à [maxDueIndexes], peut-être plus.
  final int due;
  final bool sure;

  /// Pourquoi rien ne peut être validé pour l'instant.
  final String? notice;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = recurrence;
    final end = sure ? '' : _unsure;
    final set = dateFromMs(r.updatedAt)!.toLocal();
    return Card(
      key: Key('rec-${r.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(r.title, style: theme.textTheme.titleSmall),
                  Text(
                    '${_kind(r.kind)} de '
                    '${formatMoney(r.amountCents, r.currency)}, '
                    '${r.frequency.label.toLowerCase()}',
                  ),
                  Text(categoryById(r.categoryId).labelFr),
                  if (!r.active)
                    Text('Suspendue : rien n\'est à valider$end')
                  else if (due == 0)
                    Text('Prochaine échéance : ${_day(r.nextDueMs)}$end')
                  else ...[
                    Text(
                      'Échéances à traiter : ${_atLeast(due)}$end',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      '${due == 1 ? 'Échéance' : 'La plus ancienne'} : '
                      '${_day(r.nextDueMs)}',
                    ),
                  ],
                  Text(
                    'Modifiée par ${r.updatedByName}, le ${formatDay(set)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            if (notice case final text?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(text),
              ),
            if (actions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(spacing: 8, runSpacing: 8, children: actions),
              ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------- Formulaires

/// Pourquoi la correction ou la validation de [r] ne peut plus partir, ou `null`.
String? _staleReason(_Live live, Recurrence r) => live.value == null
    ? _msgUnread
    : _same(live, r)
    ? null
    : _msgChanged;

Widget _alert(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(top: 8),
  child: Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  ),
);

/// Enregistre la plus ancienne échéance de [recurrence] : montant et date se
/// corrigent, le reste vient de la récurrence.
class _ValidateForm extends StatefulWidget {
  const _ValidateForm({
    required this.book,
    required this.recurrence,
    required this.live,
    required this.canSetRate,
    required this.rate,
    required this.save,
    required this.pickDate,
    required this.now,
  });

  final Book book;

  /// Telle qu'elle était à l'ouverture : c'est elle qui part.
  final Recurrence recurrence;
  final _Live live;
  final bool canSetRate;
  final Stream<Loaded<ExchangeRate?>> Function() rate;
  final Future<String?> Function({
    required int amountCents,
    required int rateX100,
    required DateTime date,
  })
  save;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_ValidateForm> createState() => _ValidateFormState();
}

class _ValidateFormState extends State<_ValidateForm> with SheetForm {
  late final String _initial = plainAmount(widget.recurrence.amountCents);
  late final _amount = TextEditingController(text: _initial);
  late final DateTime _today = dayStart(widget.now().toLocal());
  late DateTime _date = _today;
  late final StreamSubscription<Object?> _rateSub;
  Loaded<ExchangeRate?>? _rate;
  bool _rateFailed = false;

  int get _rateX100 => _rate?.value?.rateX100 ?? 0;

  @override
  void initState() {
    super.initState();
    _rateSub = widget.rate().listen(
      (l) => setState(() {
        _rate = l;
        _rateFailed = false;
      }),
      onError: (Object _) => setState(() {
        _rate = null;
        _rateFailed = true;
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_rateSub.cancel());
    _amount.dispose();
    super.dispose();
  }

  @override
  bool get dirty => _amount.text != _initial || _date != _today;

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  /// Pourquoi le taux du jour manque ; `null` : réponse attendue.
  String? get _noRateReason {
    final rate = _rate;
    if (rate == null) return _rateFailed ? 'Taux du jour indisponible.' : null;
    if (rate.fromCache) return msgRateNotReceived;
    return widget.canSetRate ? _msgNoRateSet : _msgAskRate;
  }

  Future<void> _chooseDate() async {
    if (!ready) return;
    const help = 'Date de l\'opération';
    final pick = widget.pickDate, last = _tomorrow;
    final picked = pick != null
        ? await pick(context, initial: _date, help: help)
        : await showDatePicker(
            context: context,
            initialDate: _date,
            firstDate: DateTime.utc(2000),
            lastDate: last,
            helpText: help,
          );
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  Future<void> _submit() async {
    if (!ready || _rateX100 <= 0 || !formKey.currentState!.validate()) return;
    final problem =
        _staleReason(widget.live, widget.recurrence) ??
        (_date.isAfter(_tomorrow)
            ? 'La date ne peut pas dépasser demain.'
            : null);
    if (problem != null) {
      setState(() => error = problem);
      return;
    }
    await hand(
      widget.save(
        amountCents: parseAmount(_amount.text, widget.recurrence.currency)!,
        rateX100: _rateX100,
        date: _date,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.recurrence;
    return sheet(
      cancelKey: 'rec-validate-cancel',
      saveKey: 'rec-validate-save',
      saveLabel: 'Enregistrer',
      onSave: _rateX100 > 0 ? _submit : null,
      children: [
        Text(
          'Valider une échéance',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text('${_kind(r.kind)} : ${r.title}'),
        Text('Échéance du ${_day(r.nextDueMs)}'),
        Text('Livre : ${widget.book.name}'),
        if (!widget.live.sure)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'À confirmer par le serveur : un collègue a peut-être déjà traité '
              'cette échéance. Validée deux fois ici, elle n\'entrera '
              'qu\'une fois dans le livre. Mais une opération saisie à la main '
              'pour la même échéance compterait en plus.',
            ),
          ),
        if (_rateX100 <= 0)
          switch (_noRateReason) {
            final reason? => _alert(context, reason),
            null => const Center(child: CircularProgressIndicator()),
          },
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('rec-validate-amount'),
          controller: _amount,
          enabled: !busy,
          decoration: InputDecoration(
            labelText: 'Montant',
            helperText: 'Pour cette échéance seulement.',
            helperMaxLines: 3,
            suffixText: r.currency.symbol,
            errorMaxLines: 3,
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) => amountError(v ?? '', r.currency),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('rec-validate-date'),
          style: _minButton,
          onPressed: busy ? null : _chooseDate,
          icon: const Icon(Icons.calendar_today),
          label: Text('Date : ${formatDay(_date)}'),
        ),
      ],
    );
  }
}

/// Crée une récurrence dans [book], ou corrige [existing]. Le départ et la
/// fréquence sont figés dès la première échéance traitée.
class _RecurrenceForm extends StatefulWidget {
  const _RecurrenceForm({
    required this.book,
    required this.existing,
    required this.live,
    required this.save,
    required this.delete,
    required this.pickDate,
    required this.now,
  });

  final Book book;
  final Recurrence? existing;

  /// [existing] telle que la page la connaît ; `null` pour une nouvelle.
  final _Live? live;
  final Future<String?> Function(Recurrence r) save, delete;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_RecurrenceForm> createState() => _RecurrenceFormState();
}

class _RecurrenceFormState extends State<_RecurrenceForm> with SheetForm {
  late final int _today = dayStart(widget.now().toLocal())
      .millisecondsSinceEpoch;
  late final String _initialAmount = switch (widget.existing) {
    null => '',
    final r => plainAmount(r.amountCents),
  };
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _amount = TextEditingController(text: _initialAmount);
  late final _note = TextEditingController(text: widget.existing?.note);
  late OpKind _kindValue = widget.existing?.kind ?? OpKind.sortie;

  /// Francs par défaut, comme pour une opération.
  late Currency _currency = widget.existing?.currency ?? Currency.cdf;
  late String? _category = widget.existing?.categoryId;
  late Frequency _frequency = widget.existing?.frequency ?? Frequency.monthly;
  late int _startMs = widget.existing?.startMs ?? _today;

  bool get _frozen =>
      ((widget.live?.value ?? widget.existing)?.nextIndex ?? 0) > 0;

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  bool get dirty {
    final old = widget.existing;
    return _title.text != (old?.title ?? '') ||
        _amount.text != _initialAmount ||
        _note.text != (old?.note ?? '') ||
        _category != old?.categoryId ||
        _kindValue != (old?.kind ?? OpKind.sortie) ||
        _currency != (old?.currency ?? Currency.cdf) ||
        _frequency != (old?.frequency ?? Frequency.monthly) ||
        _startMs != (old?.startMs ?? _today);
  }

  Recurrence _draft({int amountCents = 1}) => Recurrence(
    id: widget.existing?.id ?? '',
    bookId: widget.book.id,
    title: _title.text.trim(),
    kind: _kindValue,
    categoryId: _category ?? '',
    currency: _currency,
    amountCents: amountCents,
    note: _note.text.trim(),
    frequency: _frequency,
    startMs: _startMs,
    nextIndex: widget.existing?.nextIndex ?? 0,
    active: widget.existing?.active ?? true,
    // Le dépôt donne l'auteur et l'heure.
    updatedByUid: '',
    updatedByName: '',
    updatedAt: 0,
    rev: widget.existing?.rev ?? 0,
  );

  /// Faux, et dit pourquoi, si la récurrence à corriger a changé ou n'est plus
  /// lue.
  bool _stillCurrent() {
    final existing = widget.existing;
    if (existing == null) return true;
    final problem = _staleReason(widget.live!, existing);
    if (problem != null) setState(() => error = problem);
    return problem == null;
  }

  Future<void> _submit() async {
    if (!ready || !formKey.currentState!.validate() || !_stillCurrent()) return;
    await hand(
      widget.save(_draft(amountCents: parseAmount(_amount.text, _currency)!)),
    );
  }

  Future<void> _delete() async {
    if (!ready || !_stillCurrent()) return;
    final r = widget.existing!;
    final due = dueIndexes(r, _today).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => _Question(
        title: 'Supprimer cette récurrence ?',
        text: [
          'Les opérations déjà enregistrées restent dans le livre.',
          if (due == 1)
            'Son échéance à traiter disparaît avec elle.'
          else if (due > 1)
            'Ses échéances à traiter (${_atLeast(due)}) disparaissent avec '
                'elle.',
        ].join(' '),
        actions: [
          TextButton(
            key: const Key('rec-delete-no'),
            style: _minButton,
            onPressed: () => answerDialog(context, false),
            child: const Text('La garder'),
          ),
          FilledButton(
            key: const Key('rec-delete-yes'),
            style: _minButton,
            onPressed: () => answerDialog(context, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    // Le formulaire a pu être fermé pendant la question.
    if (ok != true || !mounted) return;
    if (!(ModalRoute.of(context)?.isActive ?? false) || !_stillCurrent()) {
      return;
    }
    await hand(widget.delete(r));
  }

  Future<void> _chooseStart() async {
    if (!ready) return;
    const help = 'Première échéance';
    final initial = dateFromMs(_startMs)!;
    final oldest = DateTime.utc(2000);
    final pick = widget.pickDate;
    final picked = pick != null
        ? await pick(context, initial: initial, help: help)
        : await showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: initial.isBefore(oldest) ? initial : oldest,
            lastDate: DateTime.utc(2099, 12, 31),
            helpText: help,
          );
    if (picked == null || !mounted) return;
    setState(() => _startMs = dayStart(picked).millisecondsSinceEpoch);
  }

  /// Un départ passé donne d'un coup des échéances à traiter.
  String? get _alreadyDue {
    if (_startMs >= _today) return null;
    final due = dueIndexes(_draft(), _today).length;
    return switch (due) {
      0 => null,
      1 => '1 échéance déjà due : elle sera à valider ou à passer.',
      _ =>
        '${_atLeast(due)} échéances déjà dues : elles seront à valider ou à '
            'passer une par une.',
    };
  }

  Widget _chip<T>(
    String keyName,
    String label,
    T value,
    T current,
    void Function(T v) set,
  ) => SizedBox(
    key: Key(keyName),
    height: 48,
    child: Center(
      widthFactor: 1,
      child: ChoiceChip(
        label: Text(label),
        selected: current == value,
        onSelected: busy ? null : (_) => setState(() => set(value)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return sheet(
      cancelKey: 'rec-form-cancel',
      saveKey: 'rec-save',
      saveLabel: 'Enregistrer',
      onSave: _submit,
      children: [
        Text(
          existing == null ? 'Nouvelle récurrence' : 'Modifier la récurrence',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text('Livre : ${widget.book.name}'),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('rec-title'),
          controller: _title,
          enabled: !busy,
          maxLength: maxRecurrenceTitleLength,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Titre'),
          validator: (v) =>
              (v ?? '').trim().isEmpty ? 'Saisissez le titre.' : null,
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final kind in [OpKind.entree, OpKind.sortie])
              _chip(
                'rec-kind-${kind.code}',
                _kind(kind),
                kind,
                _kindValue,
                (v) => _kindValue = v,
              ),
          ],
        ),
        TextFormField(
          key: const Key('rec-amount'),
          controller: _amount,
          enabled: !busy,
          decoration: InputDecoration(
            labelText: 'Montant habituel',
            suffixText: _currency.symbol,
            errorMaxLines: 3,
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) => amountError(v ?? '', _currency),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Devise'),
            for (final c in Currency.values)
              _chip(
                'rec-currency-${c.name}',
                '${c.code} (${c.symbol})',
                c,
                _currency,
                (v) => _currency = v,
              ),
          ],
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const Key('rec-category'),
          initialValue: _category,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Catégorie'),
          items: [
            for (final c in categories)
              DropdownMenuItem(
                value: c.id,
                child: Text(c.labelFr, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: busy ? null : (id) => setState(() => _category = id),
          validator: (id) => id == null ? 'Choisissez une catégorie.' : null,
        ),
        const SizedBox(height: 12),
        if (_frozen) ...[
          Text('${_frequency.label}, depuis le ${_day(_startMs)}'),
          const Text(_msgFrozen),
        ] else ...[
          DropdownButtonFormField<Frequency>(
            key: const Key('rec-frequency'),
            initialValue: _frequency,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Fréquence'),
            items: [
              for (final f in Frequency.values)
                DropdownMenuItem(value: f, child: Text(f.label)),
            ],
            onChanged: busy
                ? null
                : (f) => setState(() => _frequency = f ?? _frequency),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('rec-start'),
            style: _minButton,
            onPressed: busy ? null : _chooseStart,
            icon: const Icon(Icons.event),
            label: Text('Première échéance : ${_day(_startMs)}'),
          ),
          if (_alreadyDue case final text?)
            Semantics(liveRegion: true, child: Text(text)),
        ],
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('rec-note'),
          controller: _note,
          enabled: !busy,
          maxLength: maxRecurrenceNoteLength,
          minLines: 1,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Note (facultative)',
            helperText: 'Recopiée dans chaque opération, avec l\'échéance.',
            helperMaxLines: 3,
          ),
        ),
        if (existing != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              key: const Key('rec-delete'),
              style: _minButton,
              onPressed: busy ? null : _delete,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Supprimer la récurrence'),
            ),
          ),
      ],
    );
  }
}
