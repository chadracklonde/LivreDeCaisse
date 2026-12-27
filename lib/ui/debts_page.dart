import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/debt_repository.dart';
import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../domain/book.dart';
import '../domain/debt.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import 'debt_detail_page.dart';
import 'debt_form.dart';
import 'offline_notice.dart';
import 'team_page.dart' show PickDate;

const _msgClosed = 'Les dettes ne vous sont plus accessibles.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si « Dettes et créances » s'ouvre à [me].
bool maySeeDebts(Member me, DateTime now) =>
    me.hasAnyBook &&
    (me.can(Permission.payDebts, now) || me.can(Permission.manageDebts, now));

/// Dettes et créances sans facture d'un livre, « À encaisser » et « À payer ».
/// Les classées ne sont lues qu'à la demande : leur liste n'a pas de limite. Se
/// ferme si [me] perd ses droits ou son dernier livre.
class DebtsPage extends StatefulWidget {
  const DebtsPage({
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.organizations,
    this.pickDate,
    required this.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final CashServices cash;
  final OrganizationRepository organizations;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<DebtsPage> createState() => _DebtsPageState();
}

class _DebtsPageState extends State<DebtsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: DebtSide.values.length, vsync: this);

  /// Pour la fiche posée dessus, qui ne se reconstruit pas avec cette page.
  late final _member = ValueNotifier(widget.me);
  StreamSubscription<Object?>? _booksSub, _openSub, _closedSub;
  Loaded<List<Book>>? _books;
  bool _booksFailed = false;

  /// Livre affiché, gardé tant qu'il est ouvert au membre.
  String? _bookId;
  Loaded<List<DebtView>>? _open, _closed;

  /// Livre du formulaire « Nouvelle dette » ouvert.
  String? _formBookId;
  bool _openFailed = false, _closedFailed = false, _showClosed = false;

  Book? get _book {
    for (final b in _books?.value ?? const <Book>[]) {
      if (b.id == _bookId) return b;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    if (maySeeDebts(widget.me, widget.now())) {
      _followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void didUpdateWidget(DebtsPage old) {
    super.didUpdateWidget(old);
    if (old.me == widget.me) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _member.value = widget.me;
    });
    if (!maySeeDebts(widget.me, widget.now())) {
      for (final sub in [_booksSub, _openSub, _closedSub]) {
        unawaited(sub?.cancel());
      }
      _open = _closed = null;
      _closeSoon();
      return;
    }
    _checkFormSoon();
    if (old.me.uid != widget.me.uid ||
        old.me.role != widget.me.role ||
        !listEquals(old.me.bookIds, widget.me.bookIds)) {
      _followBooks();
    }
  }

  @override
  void dispose() {
    for (final sub in [_booksSub, _openSub, _closedSub]) {
      unawaited(sub?.cancel());
    }
    _tabs.dispose();
    _member.dispose();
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

  /// Ferme « Nouvelle dette » si son livre ou le droit d'y écrire est retiré.
  void _checkFormSoon() {
    if (_formBookId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final id = _formBookId;
      if (!mounted || id == null) return;
      // Absent du cache n'est pas « retiré » : [_bookId] ne change pas alors.
      if (_bookId == id &&
          !(_book?.archived ?? false) &&
          mayManageDebts(widget.me, widget.now())) {
        return;
      }
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).popUntil((r) => r == route);
      messenger?.showSnackBar(const SnackBar(content: Text(msgDebtFormClosed)));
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
            _checkFormSoon();
          }),
          onError: (Object _) => setState(() => _booksFailed = true),
        );
  }

  void _show(String? bookId) {
    _bookId = bookId;
    _hideClosed();
    _followOpen();
  }

  void _followOpen() {
    unawaited(_openSub?.cancel());
    _openSub = null;
    _open = null;
    _openFailed = false;
    final id = _bookId;
    if (id == null) return;
    _openSub = widget.cash.debts
        .watch(widget.workspaceId, id)
        .listen(
          (l) => setState(() {
            _open = l;
            _openFailed = false;
          }),
          onError: (Object _) => setState(() {
            _open = null;
            _openFailed = true;
          }),
        );
  }

  void _hideClosed() {
    unawaited(_closedSub?.cancel());
    _closedSub = null;
    _closed = null;
    _closedFailed = _showClosed = false;
  }

  void _followClosed() {
    _hideClosed();
    _showClosed = true;
    _closedSub = widget.cash.debts
        .watch(widget.workspaceId, _bookId!, closed: true)
        .listen(
          (l) => setState(() {
            _closed = l;
            _closedFailed = false;
          }),
          onError: (Object _) => setState(() {
            _closed = null;
            _closedFailed = true;
          }),
        );
  }

  // ----------------------------------------------------------------- Gestes

  bool get _mayAdd =>
      !(_book?.archived ?? true) && mayManageDebts(widget.me, widget.now());

  Future<void> _add(DebtSide side) async {
    // Un double appui n'ouvre pas deux formulaires.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!_mayAdd) {
      setState(() {});
      return;
    }
    _formBookId = _bookId;
    try {
      await showDebtForm(
        context,
        me: widget.me,
        workspaceId: widget.workspaceId,
        book: _book!,
        debts: widget.cash.debts,
        directory: widget.cash.directory,
        side: side,
        pickDate: widget.pickDate,
        now: widget.now,
      );
    } finally {
      _formBookId = null;
    }
  }

  void _openDebt(Debt d) {
    // Un double appui n'ouvre pas deux fois la fiche.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DebtDetailPage(
            bookId: d.bookId,
            debtId: d.id,
            member: _member,
            workspaceId: widget.workspaceId,
            cash: widget.cash,
            pickDate: widget.pickDate,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Dettes et créances'),
      bottom: TabBar(
        controller: _tabs,
        tabs: [
          for (final s in DebtSide.values)
            Tab(key: Key('debts-tab-${s.name}'), height: 48, text: s.labelFr),
        ],
      ),
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              _bookChoice(),
              Expanded(
                child: _bookId == null
                    ? _noBook()
                    : TabBarView(
                        controller: _tabs,
                        children: [for (final s in DebtSide.values) _tab(s)],
                      ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _bookChoice() {
    final books = _books?.value ?? const <Book>[];
    if (books.isEmpty) return const SizedBox.shrink();
    String name(Book b) => b.archived ? '${b.name} (archivé)' : b.name;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: books.length == 1
          ? Align(
              alignment: Alignment.centerLeft,
              child: Text('Livre : ${name(books.single)}'),
            )
          : SizedBox(
              key: const Key('debts-book'),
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
    );
  }

  Widget _noBook() {
    final books = _books;
    if (_booksFailed || (books?.failed.isNotEmpty ?? false)) {
      return _failure(
        'Impossible de charger les livres.',
        () => setState(_followBooks),
      );
    }
    if (books == null) return const Center(child: CircularProgressIndicator());
    return _message(
      books.fromCache || books.incomplete || books.skipped > 0
          ? msgNotReceived
          : 'Aucun livre ne vous est ouvert.',
    );
  }

  static Widget _message(String text, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.all(24),
    child: Text(text, textAlign: TextAlign.center),
  );

  Widget _failure(String text, VoidCallback retry) => Column(
    children: [
      _message(text),
      OutlinedButton(
        key: const Key('debts-retry'),
        style: _minButton,
        onPressed: retry,
        child: const Text('Réessayer'),
      ),
    ],
  );

  Widget _tab(DebtSide side) {
    final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
    bool late(DebtView v) => isDebtOverdue(v.debt, v.state, today);
    List<DebtView> ofSide(Loaded<List<DebtView>>? l) => [
      for (final v in l?.value ?? const <DebtView>[])
        if (v.debt.side == side) v,
    ];
    final open = _open;
    final all = ofSide(open);
    // L'ordre du dépôt est gardé dans chaque groupe.
    final shown = [...all.where(late), ...all.where((v) => !late(v))];
    // Chaque ligne n'est construite qu'à l'écran : widget, ou dette et liste.
    final rows = <Object>[
      if (open?.fromCache ?? false) const OfflineNotice(),
      if (_mayAdd)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('debts-add'),
              style: _minButton,
              onPressed: () => _add(side),
              icon: const Icon(Icons.add),
              label: const Text('Nouvelle dette'),
            ),
          ),
        ),
      if (_openFailed)
        _failure(
          'Impossible de charger les dettes.',
          () => setState(_followOpen),
        )
      else if (open == null)
        const Center(child: CircularProgressIndicator())
      else ...[
        ..._totals(side, open, all),
        ..._skipped(open),
        if (all.isEmpty) _empty(side, open),
        for (final v in shown) (v, open),
      ],
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton(
          key: const Key('debts-closed'),
          style: _minButton,
          onPressed: () => setState(_showClosed ? _hideClosed : _followClosed),
          child: Text(
            _showClosed
                ? 'Masquer les dettes classées'
                : 'Voir les dettes classées',
          ),
        ),
      ),
      if (_showClosed) ..._closedRows(ofSide(_closed)),
    ];
    return ListView.builder(
      key: PageStorageKey('debts-${side.name}'),
      padding: const EdgeInsets.all(16),
      itemCount: rows.length,
      itemBuilder: (context, i) => switch (rows[i]) {
        (final DebtView v, final Loaded<List<DebtView>> l) => DebtCard(
          v,
          confirmed: !l.fromCache && v.state.complete,
          late: late(v),
          onTap: () => _openDebt(v.debt),
        ),
        final Object w => w as Widget,
      },
    );
  }

  List<Object> _closedRows(List<DebtView> list) {
    final l = _closed;
    if (_closedFailed) {
      return [
        _failure(
          'Impossible de charger les dettes classées.',
          () => setState(_followClosed),
        ),
      ];
    }
    if (l == null) return [const Center(child: CircularProgressIndicator())];
    return [
      ..._skipped(l),
      if (list.isEmpty)
        _message(
          l.fromCache || l.skipped > 0
              ? msgNotReceived
              : 'Aucune dette classée.',
        ),
      for (final v in list) (v, l),
    ];
  }

  List<Widget> _skipped(Loaded<List<DebtView>> l) => [
    if (l.skipped > 0)
      Text(
        l.skipped == 1
            ? '1 dette illisible : la liste est incomplète.'
            : '${l.skipped} dettes illisibles : la liste est incomplète.',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
  ];

  /// Restes dus par devise, jamais additionnés entre elles.
  List<Widget> _totals(
    DebtSide side,
    Loaded<List<DebtView>> l,
    List<DebtView> list,
  ) {
    if (list.isEmpty) return const [];
    final sums = <Currency, int>{};
    for (final DebtView(debt: d, state: s) in list) {
      sums[d.currency] = (sums[d.currency] ?? 0) + s.dueCents;
    }
    final sure =
        !l.fromCache &&
        l.skipped == 0 &&
        list.every((v) => v.state.complete && !v.state.toReview);
    final text = Theme.of(context).textTheme;
    return [
      Text(
        'Total restant ${side.labelFr.toLowerCase()}'
        '${sure ? '' : ' (à confirmer)'}',
        style: text.titleMedium,
      ),
      for (final c in Currency.values)
        if (sums[c] case final cents?)
          Text(
            formatMoney(cents, c),
            key: Key('debts-total-${c.code}'),
            style: text.headlineSmall,
          ),
    ];
  }

  /// Une liste vide n'est « aucune » que si le serveur l'a confirmée.
  Widget _empty(DebtSide side, Loaded<List<DebtView>> l) =>
      l.fromCache || l.skipped > 0
      ? _message(msgNotReceived, key: const Key('debts-not-received'))
      : _message('Aucune dette ${side.labelFr.toLowerCase()}.');
}

/// Une dette dans une liste : tiers, reste et échéance. [confirmed] : le serveur
/// a tout confirmé ; [late] : en retard à coup sûr.
class DebtCard extends StatelessWidget {
  const DebtCard(
    this.view, {
    required this.confirmed,
    required this.late,
    required this.onTap,
    this.bookName,
    super.key,
  });

  final DebtView view;
  final bool confirmed, late;
  final VoidCallback onTap;

  /// Livre de la dette, là où plusieurs se mêlent.
  final String? bookName;

  @override
  Widget build(BuildContext context) {
    final DebtView(debt: d, state: s) = view;
    final theme = Theme.of(context);
    final due = d.dueMs;
    return MergeSemantics(
      child: Card(
        key: Key('debt-${d.id}'),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(d.party, style: theme.textTheme.titleSmall),
                if (d.description.isNotEmpty)
                  Text(
                    d.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (bookName case final name?) Text('Livre : $name'),
                if (d.status != DebtStatus.cancelled)
                  Text(
                    'Reste : ${formatMoney(s.dueCents, d.currency)}',
                    style: theme.textTheme.titleMedium,
                  ),
                if (d.status == DebtStatus.cancelled ||
                    s.dueCents != d.amountCents)
                  Text(
                    'Montant de départ : '
                    '${formatMoney(d.amountCents, d.currency)}',
                  ),
                if (late)
                  Text(
                    'En retard : échéance le ${formatDay(dateFromMs(due)!)}',
                    style: TextStyle(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.bold,
                    ),
                  )
                else if (due != null)
                  Text('Échéance le ${formatDay(dateFromMs(due)!)}'),
                DebtNotes(view, confirmed: confirmed),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
