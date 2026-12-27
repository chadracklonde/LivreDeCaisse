import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../domain/book.dart';
import '../domain/goal.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import '../domain/role.dart';
import 'debt_form.dart' show handOver;
import 'discard_dialog.dart';
import 'offline_notice.dart';
import 'operation_form.dart' show amountError;
import 'receipt_form.dart' show ReceiptSheet;
import 'team_page.dart' show PickDate;
import 'text_dialog.dart' show answerDialog;

const _msgClosed = 'Les objectifs ne vous sont plus accessibles.';
const _msgFormClosed =
    'Formulaire fermé : vous ne pouvez plus modifier les objectifs de ce '
    'livre.';
const _msgKeepsCash = 'Mettre de côté ne sort pas l\'argent de la caisse.';
const _msgArchived =
    'Cet objectif vient d\'être archivé : fermez ce formulaire, puis '
    'rouvrez l\'objectif si besoin.';

const _msgUnread =
    'L\'objectif n\'est plus lu : fermez ce formulaire, puis touchez '
    '« Réessayer ».';

/// Après un chiffre que le serveur n'a pas entièrement confirmé.
const _unsure = ' — à confirmer';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si « Objectifs » s'ouvre à [me].
bool maySeeGoals(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.manageBudgets, now);

/// Argent d'un livre dans une devise ; `null` : pas connu.
class _Funds {
  const _Funds({
    required this.balance,
    required this.balanceSure,
    required this.aside,
    required this.asideSure,
  });

  final int? balance, aside;
  final bool balanceSure, asideSure;

  int? get available => switch ((balance, aside)) {
    (final b?, final a?) => b - a,
    _ => null,
  };

  /// Disponible au plus, pour savoir s'il faut demander : ce qui est mis de côté
  /// sans être connu le baisserait encore.
  int? get atMost => switch (balance) {
    final b? => b - (aside ?? 0),
    null => null,
  };

  bool get sure => balanceSure && asideSure;
}

/// Ce qu'un formulaire ouvert sait à l'instant : l'objectif ([goal], nul s'il
/// n'est plus lu), et l'argent du livre dans sa devise.
typedef _Live = ({GoalView? goal, bool sure, _Funds funds});

/// Objectifs d'épargne d'un livre, ce qui est mis de côté et ce qui reste
/// disponible. Se ferme si [me] perd ses droits ou son dernier livre.
class GoalsPage extends StatefulWidget {
  const GoalsPage({
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.now,
    this.pickDate,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final CashServices cash;
  final DateTime Function() now;
  final PickDate? pickDate;

  @override
  State<GoalsPage> createState() => _GoalsPageState();
}

class _GoalsPageState extends State<GoalsPage> {
  StreamSubscription<Object?>? _booksSub, _goalsSub;
  Loaded<List<Book>>? _books;

  /// Livre affiché, gardé tant qu'il est ouvert au membre.
  String? _bookId;

  /// Objectifs du livre ; nuls tant qu'ils ne sont pas arrivés, et après une
  /// erreur.
  Loaded<List<GoalView>>? _goals;
  bool _booksFailed = false, _goalsFailed = false;

  /// Faux après une erreur, jusqu'à la prochaine réponse : le nom des livres
  /// reste, leur solde n'est plus montré.
  bool _balancesRead = false;

  /// Livre du formulaire ouvert, et de quoi le redessiner quand les chiffres
  /// changent.
  String? _formBookId;
  final _changes = ValueNotifier<int>(0);

  /// Objectif dont la réouverture est en cours.
  String? _reopening;

  Book? get _book {
    for (final b in _books?.value ?? const <Book>[]) {
      if (b.id == _bookId) return b;
    }
    return null;
  }

  bool get _mayEdit =>
      !(_book?.archived ?? true) && maySeeGoals(widget.me, widget.now());

  @override
  void initState() {
    super.initState();
    if (maySeeGoals(widget.me, widget.now())) {
      _followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void didUpdateWidget(GoalsPage old) {
    super.didUpdateWidget(old);
    final me = widget.me;
    if (old.me == me) return;
    if (!maySeeGoals(me, widget.now())) {
      unawaited(_booksSub?.cancel());
      _books = null;
      _show(null);
      _closeSoon();
      return;
    }
    // Retiré de sa fiche : sûr, sans attendre la liste des livres.
    if (me.role != Role.directeur && !me.bookIds.contains(_bookId)) {
      _books = null;
      _show(null);
    }
    _updateFormSoon();
    if (old.me.uid != me.uid ||
        old.me.role != me.role ||
        !listEquals(old.me.bookIds, me.bookIds)) {
      _followBooks();
    }
  }

  @override
  void dispose() {
    unawaited(_booksSub?.cancel());
    unawaited(_goalsSub?.cancel());
    _changes.dispose();
    super.dispose();
  }

  /// Ferme la page et ce qu'elle a ouvert, après l'image en cours.
  void _closeSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(const SnackBar(content: Text(_msgClosed)));
  });

  /// Redessine le formulaire ouvert, ou le ferme si son livre, ou le droit d'y
  /// écrire, est retiré.
  void _updateFormSoon() {
    if (_formBookId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final id = _formBookId;
      if (!mounted || id == null) return;
      // Absent du cache n'est pas « retiré » : [_bookId] ne change pas alors.
      if (_bookId == id &&
          !(_book?.archived ?? false) &&
          maySeeGoals(widget.me, widget.now())) {
        _changes.value++;
        return;
      }
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).popUntil((r) => r == route);
      messenger?.showSnackBar(const SnackBar(content: Text(_msgFormClosed)));
    });
  }

  // --------------------------------------------------------------- Lectures

  void _followBooks() {
    unawaited(_booksSub?.cancel());
    _booksFailed = false;
    _booksSub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, widget.me)
        .listen(
          (l) => setState(() {
            _books = l;
            _booksFailed = false;
            _balancesRead = true;
            final ids = [for (final b in l.value) b.id];
            // Absent du cache n'est pas « retiré ».
            if (_bookId != null && !ids.contains(_bookId) && !l.fromCache) {
              _show(null);
            }
            if (_bookId == null && l.value.isNotEmpty) {
              _show(
                l.value
                    .firstWhere((b) => !b.archived, orElse: () => l.value.first)
                    .id,
              );
            }
            _updateFormSoon();
          }),
          onError: (Object _) => setState(() {
            _booksFailed = true;
            _balancesRead = false;
            _updateFormSoon();
          }),
        );
  }

  void _show(String? bookId) {
    _bookId = bookId;
    _followGoals();
  }

  void _followGoals() {
    unawaited(_goalsSub?.cancel());
    _goalsSub = null;
    _goals = null;
    _goalsFailed = false;
    final id = _bookId;
    if (id == null) return;
    _goalsSub = widget.cash.planning
        .watchGoals(widget.workspaceId, id)
        .listen(
          (l) => setState(() {
            _goals = l;
            _goalsFailed = false;
            _updateFormSoon();
          }),
          onError: (Object _) => setState(() {
            _goals = null;
            _goalsFailed = true;
            _updateFormSoon();
          }),
        );
  }

  // --------------------------------------------------------------- Chiffres

  /// Vrai si le serveur a confirmé tout ce qui est écrit sur [v].
  static bool _isSure(Loaded<List<GoalView>> l, GoalView v) =>
      v.state.complete && !l.fromCache && !l.pending;

  _Funds _funds(Currency c) {
    final books = _books, book = _balancesRead ? _book : null, goals = _goals;
    final asideSure =
        goals != null &&
        goals.skipped == 0 &&
        goals.value
            .where((v) => !v.goal.archived && v.goal.currency == c)
            .every((v) => _isSure(goals, v)) &&
        !goals.fromCache &&
        !goals.pending;
    final aside = goals == null ? 0 : asideCents(c, goals.value);
    return _Funds(
      balance: book?.balanceIn(c),
      balanceSure: books != null && !books.fromCache && !books.pending,
      // Rien de connu ne veut pas dire « rien mis de côté ».
      aside: asideSure || aside > 0 ? aside : null,
      asideSure: asideSure,
    );
  }

  _Live _live(Goal g) {
    final goals = _goals;
    final found = goals?.value.where((v) => v.goal.id == g.id).firstOrNull;
    return (
      goal: found,
      sure: found != null && _isSure(goals!, found),
      funds: _funds(g.currency),
    );
  }

  // ----------------------------------------------------------------- Gestes

  Future<void> _openForm(
    Widget Function(Book book, ScaffoldMessengerState? messenger) form,
  ) async {
    // Un double appui n'ouvre pas deux formulaires.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!_mayEdit) {
      setState(() {});
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final book = _book!;
    _formBookId = book.id;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        // Une saisie ne se perd pas sur un toucher à côté.
        isDismissible: false,
        enableDrag: false,
        builder: (_) => ListenableBuilder(
          listenable: _changes,
          builder: (_, _) => form(book, messenger),
        ),
      );
    } finally {
      _formBookId = null;
    }
  }

  /// Remet l'objectif [g], corrigé depuis [before], à Firestore ; rend le motif d'un refus immédiat.
  /// [done] : « enregistré », « archivé », « rouvert ».
  Future<String?> _save(
    Goal g,
    String done,
    ScaffoldMessengerState? messenger, {
    required Goal? before,
  }) => handOver(
    (onSent) => widget.cash.planning.saveGoal(
      widget.workspaceId,
      widget.me,
      g,
      before: before,
      onSent: onSent,
    ),
    messenger: messenger,
    label: 'Objectif « ${g.name.trim()} »',
    confirmed: 'Objectif $done.',
    // Pas dans la file durable : un refus peut passer inaperçu.
    queued:
        'Objectif gardé sur cet appareil, en attente d\'envoi. Si vous '
        'fermez l\'application, un refus ne vous sera pas signalé.',
    done: done,
    subject: 'L\'objectif',
  );

  void _edit([Goal? existing]) => unawaited(
    _openForm(
      (book, messenger) => _GoalForm(
        book: book,
        existing: existing,
        live: existing == null ? null : _live(existing),
        save: (g) => _save(
          g,
          g.archived ? 'archivé' : 'enregistré',
          messenger,
          before: existing,
        ),
        pickDate: widget.pickDate,
        now: widget.now,
      ),
    ),
  );

  void _move(Goal g, {required bool deposit}) => unawaited(
    _openForm((book, messenger) {
      final what = deposit ? 'Apport' : 'Retrait';
      return _MoveForm(
        book: book,
        goal: g,
        deposit: deposit,
        live: _live(g),
        save: (cents) => handOver(
          (onSent) => widget.cash.planning.moveGoal(
            widget.workspaceId,
            widget.me,
            g,
            deposit ? cents : -cents,
            onSent: onSent,
          ),
          messenger: messenger,
          label: '$what de ${formatMoney(cents, g.currency)} — « ${g.name} »',
          confirmed: '$what enregistré.',
          queued:
              '$what gardé sur cet appareil, en attente d\'envoi. Si vous '
              'fermez l\'application, un refus ne vous sera pas signalé.',
          done: 'enregistré',
          subject: deposit ? 'L\'apport' : 'Le retrait',
        ),
      );
    }),
  );

  /// Rouvrir réserve de nouveau ce qui était mis de côté.
  Future<void> _reopen(Goal g) async {
    if (_reopening != null || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    if (!_mayEdit) {
      setState(() {});
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final live = _live(g);
    final state = live.goal?.state;
    final saved = state?.savedCents ?? 0;
    // Rien de reçu ne veut pas dire « rien mis de côté ».
    final unknown = state == null || (!state.complete && saved == 0);
    final atMost = live.funds.atMost;
    if (unknown || (saved > 0 && atMost != null && atMost - saved < 0)) {
      // La question se ferme avec le livre, comme un formulaire.
      _formBookId = _bookId;
      final bool ok;
      try {
        ok = await _confirmNegative(
          context,
          atMost == null ? null : atMost - saved,
          g.currency,
          sure: live.sure && live.funds.sure,
          unknownSaved: unknown,
          confirm: 'Rouvrir quand même',
        );
      } finally {
        _formBookId = null;
      }
      if (!ok || !mounted || !_mayEdit) return;
      // Une lecture a pu être coupée pendant la question.
      if (_live(g).goal == null) return;
    }
    setState(() => _reopening = g.id);
    final error = await _save(
      _with(g, archived: false),
      'rouvert',
      messenger,
      before: g,
    );
    if (error != null && (messenger?.mounted ?? false)) {
      messenger!.showSnackBar(SnackBar(content: Text(error)));
    }
    if (mounted) setState(() => _reopening = null);
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Objectifs')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(_msgKeepsCash),
              ),
              ..._bookChoice(),
              if (_booksFailed)
                _failure(
                  'Impossible de charger les livres et leur solde.',
                  'goals-books-retry',
                  () => setState(_followBooks),
                ),
              if (_bookId != null) ..._rows() else ?_noBook(),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> _bookChoice() {
    final books = _books?.value ?? const <Book>[];
    if (books.isEmpty) return const [];
    String name(Book b) => b.archived ? '${b.name} (archivé)' : b.name;
    if (books.length == 1) return [Text('Livre : ${name(books.single)}')];
    return [
      SizedBox(
        key: const Key('goals-book'),
        child: DropdownButtonFormField<String>(
          key: ValueKey((_bookId, books.map((b) => b.id).join('/'))),
          initialValue: _book?.id,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Livre'),
          items: [
            for (final b in books)
              DropdownMenuItem(
                value: b.id,
                child: Text(name(b), overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) {
            if (id != null && id != _bookId) setState(() => _show(id));
          },
        ),
      ),
    ];
  }

  Widget? _noBook() {
    final books = _books;
    if (_booksFailed) return null;
    if (books == null) return const Center(child: CircularProgressIndicator());
    return _message(
      books.fromCache || books.incomplete || books.skipped > 0
          ? msgNotReceived
          : 'Aucun livre ne vous est ouvert.',
    );
  }

  static Widget _message(String text, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.all(16),
    child: Text(text, textAlign: TextAlign.center),
  );

  Widget _failure(String text, String keyName, VoidCallback retry) => Column(
    children: [
      _message(text),
      OutlinedButton(
        key: Key(keyName),
        style: _minButton,
        onPressed: retry,
        child: const Text('Réessayer'),
      ),
    ],
  );

  List<Widget> _rows() {
    final theme = Theme.of(context);
    final goals = _goals;
    final active = [...?goals?.value.where((v) => !v.goal.archived)];
    final archived = [...?goals?.value.where((v) => v.goal.archived)];
    return [
      const SizedBox(height: 8),
      if ((goals?.fromCache ?? false) || (_books?.fromCache ?? false))
        const OfflineNotice(),
      if (_book?.archived ?? false)
        const Text('Livre archivé : ses objectifs sont en lecture seule.'),
      for (final c in Currency.values) _FundsCard(c, _funds(c)),
      if (_mayEdit)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const Key('goals-add'),
              style: _minButton,
              onPressed: _edit,
              icon: const Icon(Icons.add),
              label: const Text('Nouvel objectif'),
            ),
          ),
        ),
      if (_goalsFailed)
        _failure(
          'Impossible de charger les objectifs : ce qui est mis de côté '
              'n\'est pas connu.',
          'goals-retry',
          () => setState(_followGoals),
        )
      else if (goals == null)
        const Center(child: CircularProgressIndicator())
      else ...[
        if (goals.skipped > 0)
          Text(
            goals.skipped == 1
                ? '1 objectif illisible : la liste est incomplète.'
                : '${goals.skipped} objectifs illisibles : la liste est '
                      'incomplète.',
            style: TextStyle(color: theme.colorScheme.error),
          ),
        if (goals.value.isEmpty)
          goals.fromCache || goals.skipped > 0
              ? _message(msgNotReceived, key: const Key('goals-not-received'))
              : _message('Aucun objectif dans ce livre.'),
        for (final v in active) _card(goals, v),
        if (archived.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Text(
              'Objectifs archivés',
              style: theme.textTheme.titleMedium,
            ),
          ),
        for (final v in archived) _card(goals, v),
      ],
    ];
  }

  Widget _card(Loaded<List<GoalView>> goals, GoalView v) {
    final (goal: g, state: s) = v;
    Widget button(String action, String label, VoidCallback? onPressed) =>
        OutlinedButton(
          key: Key('goal-$action-${g.id}'),
          style: _minButton,
          onPressed: onPressed,
          child: Text(label, semanticsLabel: '$label : ${g.name}'),
        );
    return _GoalCard(
      v,
      sure: _isSure(goals, v),
      today: dayStart(widget.now().toLocal()),
      actions: [
        if (_mayEdit && g.archived)
          button(
            'reopen',
            'Rouvrir',
            _reopening == null ? () => unawaited(_reopen(g)) : null,
          )
        else if (_mayEdit) ...[
          button('deposit', 'Mettre de côté', () => _move(g, deposit: true)),
          button(
            'withdraw',
            'Retirer',
            s.complete && s.savedCents <= 0
                ? null
                : () => _move(g, deposit: false),
          ),
          button('edit', 'Modifier', () => _edit(g)),
        ],
      ],
    );
  }
}

/// [g], avec d'autres valeurs ; le dépôt donne l'auteur et l'heure.
Goal _with(Goal g, {required bool archived}) => Goal(
  id: g.id,
  bookId: g.bookId,
  name: g.name,
  currency: g.currency,
  targetCents: g.targetCents,
  dueMs: g.dueMs,
  archived: archived,
  updatedByUid: g.updatedByUid,
  updatedByName: g.updatedByName,
  updatedAt: g.updatedAt,
);

/// Vrai si l'on accepte un disponible négatif, [after] ; ou, si [unknownSaved],
/// qui peut le devenir sans que l'on sache de combien.
Future<bool> _confirmNegative(
  BuildContext context,
  int? after,
  Currency c, {
  required bool sure,
  required String confirm,
  bool unknownSaved = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Plus que le solde ?'),
        content: Text(
          unknownSaved
              ? 'Ce qui était mis de côté pour cet objectif n\'est pas encore '
                    'connu : le rouvrir peut rendre le disponible négatif. '
                    '${_figure('Disponible au plus', after, c, sure: false)}.'
              : 'Le disponible passerait à ${formatMoney(after!, c)}'
                    '${sure ? '' : _unsure} : vous auriez mis de côté plus que '
                    'le solde du livre.',
        ),
        actions: [
          TextButton(
            key: const Key('goal-negative-no'),
            style: _minButton,
            onPressed: () => answerDialog(context, false),
            child: const Text('Revenir'),
          ),
          FilledButton(
            key: const Key('goal-negative-yes'),
            style: _minButton,
            onPressed: () => answerDialog(context, true),
            child: Text(confirm),
          ),
        ],
      ),
    ) ??
    false;

/// `Disponible : 700,00 $ — à confirmer`.
String _figure(String label, int? cents, Currency c, {required bool sure}) =>
    cents == null
    ? '$label : à confirmer'
    : '$label : ${formatMoney(cents, c)}${sure ? '' : _unsure}';

/// Solde, mis de côté et disponible dans une devise.
class _FundsCard extends StatelessWidget {
  const _FundsCard(this.currency, this.funds);

  final Currency currency;
  final _Funds funds;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = funds;
    final available = f.available;
    final negative = available != null && available < 0;
    final red = TextStyle(
      color: theme.colorScheme.error,
      fontWeight: FontWeight.bold,
    );
    return MergeSemantics(
      child: Card(
        key: Key('goals-${currency.name}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(currency.code, style: theme.textTheme.titleSmall),
              Text(_figure('Solde', f.balance, currency, sure: f.balanceSure)),
              Text(
                _figure('Mis de côté', f.aside, currency, sure: f.asideSure),
              ),
              Text(
                _figure('Disponible', available, currency, sure: f.sure),
                style: negative
                    ? red
                    : const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (negative && (f.aside ?? 0) > 0)
                Text('Vous avez mis de côté plus que le solde.', style: red),
            ],
          ),
        ),
      ),
    );
  }
}

/// Un objectif et sa jauge. L'état se lit : la couleur et l'icône ne font que
/// le souligner.
class _GoalCard extends StatelessWidget {
  const _GoalCard(
    this.view, {
    required this.sure,
    required this.today,
    required this.actions,
  });

  final GoalView view;

  /// Vrai si le serveur a confirmé l'objectif et tous ses mouvements.
  final bool sure;
  final DateTime today;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (goal: g, state: s) = view;
    String money(int cents) => formatMoney(cents, g.currency);
    final set = dateFromMs(g.updatedAt)!.toLocal();
    final due = dateFromMs(g.dueMs);
    final late =
        due != null && due.isBefore(today) && sure && !s.reached && !g.archived;
    // Rien de reçu ne veut pas dire « rien mis de côté ».
    final known = s.complete || s.savedCents != 0;
    return Card(
      key: Key('goal-${g.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${g.name} — ${g.currency.code}',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  if (known)
                    ..._gauge(theme, g, s, money)
                  else ...[
                    const Text('Montant à confirmer'),
                    Text('Cible : ${money(g.targetCents)}'),
                  ],
                  if (g.archived)
                    const Text(
                      'Archivé : il ne réserve plus rien sur le solde.',
                    ),
                  if (due != null)
                    Text(
                      'Échéance : ${formatDay(due)}${late ? ', dépassée' : ''}',
                      style: late
                          ? TextStyle(color: theme.colorScheme.error)
                          : null,
                    ),
                  Text(
                    'Modifié par ${g.updatedByName}, le ${formatDay(set)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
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

  List<Widget> _gauge(
    ThemeData theme,
    Goal g,
    GoalState s,
    String Function(int cents) money,
  ) {
    final (icon, color, text) = s.savedCents < 0
        ? (
            Icons.error_outline,
            theme.colorScheme.error,
            'Plus retiré que mis de côté : à examiner',
          )
        : s.leftCents == 0
        ? (
            Icons.check_circle_outline,
            theme.colorScheme.primary,
            'Cible atteinte',
          )
        : (
            Icons.flag_outlined,
            theme.colorScheme.primary,
            'Reste ${money(s.leftCents)} à mettre de côté',
          );
    return [
      Text(
        '${sure ? '' : 'Montant à confirmer : '}${money(s.savedCents)} sur '
        '${money(g.targetCents)} (${s.percent} %)',
      ),
      const SizedBox(height: 4),
      ExcludeSemantics(
        child: LinearProgressIndicator(
          value: (s.savedCents / g.targetCents).clamp(0, 1).toDouble(),
          minHeight: 8,
          color: color,
        ),
      ),
      const SizedBox(height: 4),
      Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text('$text${sure ? '' : _unsure}')),
        ],
      ),
    ];
  }
}

// --------------------------------------------------------------- Formulaires

/// Ce que partagent les deux formulaires : un seul envoi à la fois, et la
/// fermeture quand l'écriture est remise à Firestore.
mixin _SheetForm<T extends StatefulWidget> on State<T> {
  final formKey = GlobalKey<FormState>();
  bool busy = false;
  String? error;

  /// Vrai si une saisie serait perdue.
  bool get dirty;

  /// Vrai si aucune question n'est posée dessus et que rien ne part.
  bool get ready => !busy && (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> leave() async {
    if (!ready) return;
    if (dirty && !await confirmDiscard(context)) return;
    if (mounted) answerDialog(context);
  }

  /// [write] rend le motif du refus, ou `null` une fois l'écriture remise.
  Future<void> hand(Future<String?> write) async {
    setState(() {
      busy = true;
      error = null;
    });
    final refusal = await write;
    if (!mounted) return;
    if (refusal == null) {
      // Sans effet si la page vient de fermer le formulaire.
      answerDialog(context);
      return;
    }
    setState(() {
      busy = false;
      error = refusal;
    });
  }

  Widget sheet({
    required List<Widget> children,
    required String cancelKey,
    required String saveKey,
    required String saveLabel,
    required VoidCallback onSave,
  }) => PopScope(
    // `leave` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(leave());
    },
    child: ReceiptSheet(
      body: Form(
        key: formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...children,
            if (error case final text?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    text,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            if (busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: Key(cancelKey),
          style: _minButton,
          onPressed: busy ? null : leave,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: Key(saveKey),
          style: _minButton,
          onPressed: busy ? null : onSave,
          child: Text(saveLabel),
        ),
      ],
    ),
  );
}

/// Crée un objectif dans [book], ou corrige [existing], dont la devise ne change
/// pas.
class _GoalForm extends StatefulWidget {
  const _GoalForm({
    required this.book,
    required this.existing,
    required this.live,
    required this.save,
    required this.pickDate,
    required this.now,
  });

  final Book book;
  final Goal? existing;

  /// [existing] tel que la page le connaît ; `null` pour un nouveau.
  final _Live? live;
  final Future<String?> Function(Goal g) save;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_GoalForm> createState() => _GoalFormState();
}

class _GoalFormState extends State<_GoalForm> with _SheetForm {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final String _initialTarget = switch (widget.existing) {
    null => '',
    final g => plainAmount(g.targetCents),
  };
  late final _target = TextEditingController(text: _initialTarget);
  late DateTime? _due = dateFromMs(widget.existing?.dueMs);

  /// Francs par défaut, comme pour une opération.
  late Currency _currency = widget.existing?.currency ?? Currency.cdf;

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  @override
  bool get dirty =>
      _name.text != (widget.existing?.name ?? '') ||
      _target.text != _initialTarget ||
      _due?.millisecondsSinceEpoch != widget.existing?.dueMs;

  /// Faux, et dit pourquoi, si l'objectif à corriger n'est plus lu, ou a été
  /// archivé pendant la saisie.
  bool _stillActive() {
    if (widget.existing == null) return true;
    final g = widget.live?.goal?.goal;
    if (g != null && !g.archived) return true;
    setState(() => error = g == null ? _msgUnread : _msgArchived);
    return false;
  }

  Future<void> _submit() async {
    if (!ready || !formKey.currentState!.validate() || !_stillActive()) return;
    await hand(
      widget.save(
        Goal(
          id: widget.existing?.id ?? '',
          bookId: widget.book.id,
          name: _name.text,
          currency: _currency,
          targetCents: parseAmount(_target.text, _currency)!,
          dueMs: _due?.millisecondsSinceEpoch,
          archived: false,
          // Le dépôt donne l'auteur et l'heure.
          updatedByUid: '',
          updatedByName: '',
          updatedAt: 0,
        ),
      ),
    );
  }

  Future<void> _archive() async {
    if (!ready || !_stillActive()) return;
    final live = widget.live;
    final g = widget.existing!;
    final saved = live?.goal?.state.savedCents ?? 0;
    final sure = live?.sure ?? false;
    final freed = saved > 0
        ? '${formatMoney(saved, g.currency)} redeviennent disponibles'
              '${sure ? '' : _unsure}. '
        : sure
        ? ''
        : 'Ce qui est mis de côté redevient disponible. ';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Archiver cet objectif ?'),
        content: Text(
          '${freed}La caisse ne bouge pas. Vous pourrez le rouvrir.'
          '${dirty ? ' Vos changements en cours ne seront pas enregistrés.' : ''}',
        ),
        actions: [
          TextButton(
            key: const Key('goal-archive-no'),
            style: _minButton,
            onPressed: () => answerDialog(context, false),
            child: const Text('Le garder'),
          ),
          FilledButton(
            key: const Key('goal-archive-yes'),
            style: _minButton,
            onPressed: () => answerDialog(context, true),
            child: const Text('Archiver'),
          ),
        ],
      ),
    );
    // Le formulaire a pu être fermé pendant la question.
    if (ok != true || !mounted) return;
    if (!(ModalRoute.of(context)?.isActive ?? false) || !_stillActive()) {
      return;
    }
    await hand(widget.save(_with(g, archived: true)));
  }

  Future<void> _chooseDue() async {
    if (!ready) return;
    final today = dayStart(widget.now().toLocal());
    final initial = _due ?? today;
    final last = DateTime.utc(2099, 12, 31);
    final pick = widget.pickDate;
    const help = 'Échéance';
    final picked = pick != null
        ? await pick(context, initial: initial, help: help)
        : await showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: initial.isBefore(today) ? initial : today,
            lastDate: initial.isAfter(last) ? initial : last,
            helpText: help,
          );
    if (picked == null || !mounted) return;
    setState(() => _due = dayStart(picked));
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing, due = _due;
    return sheet(
      cancelKey: 'goal-form-cancel',
      saveKey: 'goal-save',
      saveLabel: 'Enregistrer',
      onSave: _submit,
      children: [
        Text(
          existing == null ? 'Nouvel objectif' : 'Modifier l\'objectif',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text('Livre : ${widget.book.name}'),
        if (existing != null) Text('Devise : ${existing.currency.code}'),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('goal-name'),
          controller: _name,
          enabled: !busy,
          maxLength: maxGoalNameLength,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Nom de l\'objectif',
            errorMaxLines: 3,
          ),
          validator: (v) =>
              (v ?? '').trim().isEmpty ? 'Donnez un nom à l\'objectif.' : null,
        ),
        if (existing == null)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('Devise'),
              for (final c in Currency.values)
                SizedBox(
                  key: Key('goal-currency-${c.name}'),
                  height: 48,
                  child: Center(
                    widthFactor: 1,
                    child: ChoiceChip(
                      label: Text('${c.code} (${c.symbol})'),
                      selected: _currency == c,
                      onSelected: busy
                          ? null
                          : (_) => setState(() => _currency = c),
                    ),
                  ),
                ),
            ],
          ),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('goal-target'),
          controller: _target,
          enabled: !busy,
          decoration: InputDecoration(
            labelText: 'Cible',
            suffixText: _currency.symbol,
            errorMaxLines: 3,
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) => amountError(v ?? '', _currency),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const Key('goal-due'),
              style: _minButton,
              onPressed: busy ? null : _chooseDue,
              icon: const Icon(Icons.event),
              label: Text(
                due == null
                    ? 'Échéance (facultative)'
                    : 'Échéance : ${formatDay(due)}',
              ),
            ),
            if (due != null)
              IconButton(
                key: const Key('goal-due-clear'),
                tooltip: 'Retirer l\'échéance',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: const Icon(Icons.close),
                onPressed: busy ? null : () => setState(() => _due = null),
              ),
          ],
        ),
        if (existing != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              key: const Key('goal-archive'),
              style: _minButton,
              onPressed: busy ? null : _archive,
              icon: const Icon(Icons.archive_outlined),
              label: const Text('Archiver l\'objectif'),
            ),
          ),
      ],
    );
  }
}

/// Met de côté pour [goal], ou en retire.
class _MoveForm extends StatefulWidget {
  const _MoveForm({
    required this.book,
    required this.goal,
    required this.deposit,
    required this.live,
    required this.save,
  });

  final Book book;
  final Goal goal;
  final bool deposit;

  /// Ce que la page sait à l'instant.
  final _Live live;

  /// Reçoit un montant positif, apport ou retrait.
  final Future<String?> Function(int cents) save;

  @override
  State<_MoveForm> createState() => _MoveFormState();
}

class _MoveFormState extends State<_MoveForm> with _SheetForm {
  final _amount = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  bool get dirty => _amount.text.isNotEmpty;

  Currency get _currency => widget.goal.currency;

  /// Mis de côté pour cet objectif ; `null` : pas connu.
  int? get _saved => switch (widget.live.goal?.state) {
    final s? when s.complete || s.savedCents != 0 => s.savedCents,
    _ => null,
  };

  /// Ce qui interdit ce mouvement, ou `null`.
  String? _refusal(int cents) {
    final live = widget.live.goal;
    if (live == null) return _msgUnread;
    if (live.goal.archived) return _msgArchived;
    if (widget.deposit) return null;
    final saved = _saved;
    if (saved == null) {
      return 'Le montant mis de côté n\'est pas encore reçu : recommencez avec '
          'une connexion.';
    }
    if (cents <= saved) return null;
    return 'Il n\'y a que ${formatMoney(saved, _currency)} mis de côté'
        '${widget.live.sure ? '' : _unsure}.';
  }

  Future<void> _submit() async {
    if (!ready || !formKey.currentState!.validate()) return;
    final cents = parseAmount(_amount.text, _currency)!;
    if (_refusal(cents) case final text?) {
      setState(() => error = text);
      return;
    }
    final atMost = widget.live.funds.atMost;
    if (widget.deposit && atMost != null && atMost - cents < 0) {
      final ok = await _confirmNegative(
        context,
        atMost - cents,
        _currency,
        sure: widget.live.funds.sure,
        confirm: 'Mettre de côté quand même',
      );
      // Le formulaire a pu être fermé pendant la question.
      if (!ok || !mounted) return;
      if (!(ModalRoute.of(context)?.isActive ?? false)) return;
      // L'objectif a pu être archivé pendant la question.
      if (_refusal(cents) case final text?) {
        setState(() => error = text);
        return;
      }
    }
    await hand(widget.save(cents));
  }

  @override
  Widget build(BuildContext context) {
    final _MoveForm(:deposit, :live) = widget;
    return sheet(
      cancelKey: 'goal-move-cancel',
      saveKey: 'goal-move-save',
      saveLabel: deposit ? 'Mettre de côté' : 'Retirer',
      onSave: _submit,
      children: [
        Text(
          deposit ? 'Mettre de côté' : 'Retirer de ce qui est mis de côté',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text('Livre : ${widget.book.name}'),
        Text('Objectif : ${widget.goal.name}'),
        Text(
          _figure(
            'Mis de côté pour cet objectif',
            _saved,
            _currency,
            sure: live.sure,
          ),
        ),
        Text(
          _figure(
            'Disponible dans le livre',
            live.funds.available,
            _currency,
            sure: live.funds.sure,
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(_msgKeepsCash),
        ),
        TextFormField(
          key: const Key('goal-move-amount'),
          controller: _amount,
          enabled: !busy,
          decoration: InputDecoration(
            labelText: 'Montant',
            suffixText: _currency.symbol,
            errorMaxLines: 3,
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) => amountError(v ?? '', _currency),
        ),
      ],
    );
  }
}
