import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../domain/book.dart';
import '../domain/budget.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/month_labels.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'debt_form.dart' show handOver;
import 'discard_dialog.dart';
import 'offline_notice.dart';
import 'operation_form.dart' show amountError;
import 'receipt_form.dart' show ReceiptSheet;
import 'text_dialog.dart' show answerDialog;

const _msgClosed = 'Les budgets ne vous sont plus accessibles.';
const _msgFormClosed =
    'Formulaire fermé : vous ne pouvez plus fixer de budget dans ce livre.';

/// Après un chiffre que le serveur n'a pas entièrement confirmé.
const _unsure = ' — à confirmer';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);
const _minIcon = BoxConstraints(minWidth: 48, minHeight: 48);

/// Vrai si « Budgets » s'ouvre à [me].
bool maySeeBudgets(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.manageBudgets, now);

/// `décembre 2026`.
String _monthText(int year, int month) => '${monthNames[month - 1]} $year';

String _budgetText(Budget b) =>
    '${categoryById(b.categoryId).labelFr}, ${_monthText(b.year, b.month)}';

/// Budgets d'un livre, mois par mois, et ce qui en est dépensé. Se ferme si [me]
/// perd ses droits ou son dernier livre.
class BudgetsPage extends StatefulWidget {
  const BudgetsPage({
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final CashServices cash;
  final DateTime Function() now;

  @override
  State<BudgetsPage> createState() => _BudgetsPageState();
}

class _BudgetsPageState extends State<BudgetsPage> {
  StreamSubscription<Object?>? _booksSub, _budgetsSub, _opsSub;
  Loaded<List<Book>>? _books;

  /// Livre affiché, gardé tant qu'il est ouvert au membre.
  String? _bookId;

  /// Mois affiché ; un mois à venir se prépare.
  late DateTime _month = () {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month);
  }();

  /// Budgets et opérations du mois affiché ; nuls tant qu'ils ne sont pas
  /// arrivés, et après une erreur.
  Loaded<List<Budget>>? _budgets;
  Loaded<List<Operation>>? _ops;
  bool _booksFailed = false, _budgetsFailed = false, _opsFailed = false;

  /// Livre du formulaire ouvert.
  String? _formBookId;
  bool _copying = false;

  Book? get _book {
    for (final b in _books?.value ?? const <Book>[]) {
      if (b.id == _bookId) return b;
    }
    return null;
  }

  bool get _mayEdit =>
      !(_book?.archived ?? true) && maySeeBudgets(widget.me, widget.now());

  @override
  void initState() {
    super.initState();
    if (maySeeBudgets(widget.me, widget.now())) {
      _followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void didUpdateWidget(BudgetsPage old) {
    super.didUpdateWidget(old);
    final me = widget.me;
    if (old.me == me) return;
    if (!maySeeBudgets(me, widget.now())) {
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
    _checkFormSoon();
    if (old.me.uid != me.uid ||
        old.me.role != me.role ||
        !listEquals(old.me.bookIds, me.bookIds)) {
      _followBooks();
    }
  }

  @override
  void dispose() {
    for (final sub in [_booksSub, _budgetsSub, _opsSub]) {
      unawaited(sub?.cancel());
    }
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

  /// Ferme le formulaire si son livre, ou le droit d'y écrire, est retiré.
  void _checkFormSoon() {
    if (_formBookId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final id = _formBookId;
      if (!mounted || id == null) return;
      // Absent du cache n'est pas « retiré » : [_bookId] ne change pas alors.
      if (_bookId == id &&
          !(_book?.archived ?? false) &&
          maySeeBudgets(widget.me, widget.now())) {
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
    _followMonth();
  }

  void _moveMonth(int by) => setState(() {
    _month = DateTime.utc(_month.year, _month.month + by);
    _followMonth();
  });

  void _followMonth() {
    _followBudgets();
    _followOps();
  }

  void _followBudgets() {
    unawaited(_budgetsSub?.cancel());
    _budgetsSub = null;
    _budgets = null;
    _budgetsFailed = false;
    final id = _bookId;
    if (id == null) return;
    _budgetsSub = widget.cash.planning
        .watchBudgets(widget.workspaceId, id, _month.year, _month.month)
        .listen(
          (l) => setState(() {
            _budgets = l;
            _budgetsFailed = false;
          }),
          onError: (Object _) => setState(() {
            _budgets = null;
            _budgetsFailed = true;
          }),
        );
  }

  void _followOps() {
    unawaited(_opsSub?.cancel());
    _opsSub = null;
    _ops = null;
    _opsFailed = false;
    final id = _bookId;
    if (id == null) return;
    _opsSub = widget.cash.operations
        .watchMonthLoaded(widget.workspaceId, id, _month.year, _month.month)
        .listen(
          (l) => setState(() {
            _ops = l;
            _opsFailed = false;
          }),
          onError: (Object _) => setState(() {
            _ops = null;
            _opsFailed = true;
          }),
        );
  }

  // ----------------------------------------------------------------- Gestes

  /// Ouvre un nouveau budget, ou corrige [existing].
  Future<void> _edit([Budget? existing]) async {
    // Un double appui n'ouvre pas deux formulaires.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!_mayEdit) {
      setState(() {});
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final planning = widget.cash.planning;
    _formBookId = _bookId;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        // Une saisie ne se perd pas sur un toucher à côté.
        isDismissible: false,
        enableDrag: false,
        builder: (_) => _BudgetForm(
          book: _book!,
          month: _month,
          existing: existing,
          current: () => _budgets,
          save: (b) => handOver(
            (onSent) => planning.saveBudget(
              widget.workspaceId,
              widget.me,
              b,
              onSent: onSent,
            ),
            messenger: messenger,
            label: 'Budget ${_budgetText(b)}',
            confirmed: 'Budget enregistré.',
            // Pas dans la file durable : un refus peut passer inaperçu.
            queued:
                'Budget gardé sur cet appareil, en attente d\'envoi. Si vous '
                'fermez l\'application, un refus ne vous sera pas signalé.',
            done: 'enregistré',
            subject: 'Le budget',
          ),
          delete: (b) => handOver(
            (onSent) => planning.deleteBudget(
              widget.workspaceId,
              widget.me,
              b,
              onSent: onSent,
            ),
            messenger: messenger,
            label: 'Suppression du budget ${_budgetText(b)}',
            confirmed: 'Budget supprimé.',
            queued:
                'Suppression gardée sur cet appareil, en attente d\'envoi. Si '
                'vous fermez l\'application, un refus ne vous sera pas signalé.',
            done: 'supprimé',
            subject: 'Le budget',
          ),
        ),
      );
    } finally {
      _formBookId = null;
    }
  }

  Future<void> _copy() async {
    final id = _bookId;
    if (_copying || id == null || !_mayEdit) return;
    setState(() => _copying = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final to = _month, from = DateTime.utc(to.year, to.month - 1);
    final before = _monthText(from.year, from.month);
    String text;
    try {
      final n = await widget.cash.planning.copyPreviousMonth(
        widget.workspaceId,
        widget.me,
        id,
        to.year,
        to.month,
      );
      text = switch (n) {
        0 =>
          'Rien à reprendre : $before n\'a aucun budget qui manque en '
              '${_monthText(to.year, to.month)}.',
        1 => '1 budget repris de $before.',
        _ => '$n budgets repris de $before.',
      };
    } on OperationException catch (e) {
      text = e.messageFr;
    } on Exception catch (_) {
      text = 'La reprise n\'a pas abouti. Recommencez : rien n\'est écrasé.';
    }
    if (messenger?.mounted ?? false) {
      messenger!.showSnackBar(SnackBar(content: Text(text)));
    }
    if (mounted) setState(() => _copying = false);
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Budgets')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ..._bookChoice(),
              if (_booksFailed)
                _failure(
                  'Impossible de charger les livres.',
                  'budgets-books-retry',
                  () => setState(_followBooks),
                ),
              if (_bookId != null) ..._monthRows() else ?_noBook(),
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
        key: const Key('budgets-book'),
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

  Widget _monthChoice() {
    final text = _monthText(_month.year, _month.month);
    return Row(
      children: [
        IconButton(
          key: const Key('budgets-month-prev'),
          tooltip: 'Mois précédent',
          constraints: _minIcon,
          icon: const Icon(Icons.chevron_left),
          onPressed: _month.isAfter(DateTime.utc(minBudgetYear))
              ? () => _moveMonth(-1)
              : null,
        ),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              '${text[0].toUpperCase()}${text.substring(1)}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ),
        IconButton(
          key: const Key('budgets-month-next'),
          tooltip: 'Mois suivant',
          constraints: _minIcon,
          icon: const Icon(Icons.chevron_right),
          onPressed: _month.isBefore(DateTime.utc(maxBudgetYear, 12))
              ? () => _moveMonth(1)
              : null,
        ),
      ],
    );
  }

  List<Widget> _monthRows() {
    final budgets = _budgets, ops = _ops;
    final error = TextStyle(color: Theme.of(context).colorScheme.error);
    return [
      _monthChoice(),
      if (budgets?.fromCache ?? false) const OfflineNotice(),
      if (_book?.archived ?? false)
        const Text('Livre archivé : ses budgets sont en lecture seule.'),
      if (_mayEdit)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('budgets-add'),
                style: _minButton,
                onPressed: _edit,
                icon: const Icon(Icons.add),
                label: const Text('Nouveau budget'),
              ),
              OutlinedButton.icon(
                key: const Key('budgets-copy'),
                style: _minButton,
                onPressed: _copying ? null : _copy,
                icon: const Icon(Icons.content_copy),
                label: const Text('Reprendre le mois précédent'),
              ),
            ],
          ),
        ),
      if (_budgetsFailed)
        _failure(
          'Impossible de charger les budgets.',
          'budgets-retry',
          () => setState(_followBudgets),
        )
      else if (budgets == null)
        const Center(child: CircularProgressIndicator())
      else ...[
        if (budgets.skipped > 0)
          Text(
            budgets.skipped == 1
                ? '1 budget illisible : la liste est incomplète.'
                : '${budgets.skipped} budgets illisibles : la liste est '
                      'incomplète.',
            style: error,
          ),
        if (budgets.value.isEmpty)
          budgets.fromCache || budgets.skipped > 0
              ? _message(msgNotReceived, key: const Key('budgets-not-received'))
              : _message(
                  'Aucun budget en ${_monthText(_month.year, _month.month)}.',
                )
        else ...[
          if (_opsFailed)
            _failure(
              'Impossible de lire les opérations du mois : ce qui est dépensé '
                  'n\'est pas connu.',
              'budgets-operations-retry',
              () => setState(_followOps),
            ),
          if (ops != null && ops.skipped > 0)
            Text(
              ops.skipped == 1
                  ? '1 opération illisible : les dépenses sont incomplètes.'
                  : '${ops.skipped} opérations illisibles : les dépenses sont '
                        'incomplètes.',
              style: error,
            ),
          ..._cards(budgets, ops),
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Dépensé : les sorties du mois, sans les transferts, les changes '
              'ni les paiements de facture annulés. Dépasser un budget n\'empêche pas une dépense.',
            ),
          ),
        ],
      ],
    ];
  }

  List<Widget> _cards(
    Loaded<List<Budget>> budgets,
    Loaded<List<Operation>>? ops,
  ) {
    VoidCallback? onTap(Budget b) => _mayEdit ? () => _edit(b) : null;
    if (ops == null) {
      return [
        for (final b in budgets.value)
          _BudgetCard(
            b,
            pending: _opsFailed ? 'Dépenses non lues' : 'Calcul en attente',
            onTap: onTap(b),
          ),
      ];
    }
    return [
      for (final u in budgetUses(budgets.value, ops.value))
        // Rien dans le cache ne veut pas dire « rien dépensé ».
        if (ops.fromCache && u.spentCents == 0)
          _BudgetCard(
            u.budget,
            pending: 'Calcul en attente',
            onTap: onTap(u.budget),
          )
        else
          _BudgetCard(
            u.budget,
            use: u,
            sure:
                !budgets.fromCache &&
                !ops.fromCache &&
                !ops.pending &&
                ops.skipped == 0,
            onTap: onTap(u.budget),
          ),
    ];
  }
}

/// Un budget, et sa jauge si [use] est connu ; sinon [pending] dit pourquoi.
/// L'état se lit : la couleur et l'icône ne font que le souligner.
class _BudgetCard extends StatelessWidget {
  const _BudgetCard(
    this.budget, {
    this.use,
    this.sure = false,
    this.pending = '',
    required this.onTap,
  });

  final Budget budget;
  final BudgetUse? use;

  /// Vrai si le serveur a confirmé le budget et toutes les dépenses.
  final bool sure;
  final String pending;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = budget;
    String money(int cents) => formatMoney(cents, b.currency);
    final set = dateFromMs(b.updatedAt)!.toLocal();
    return MergeSemantics(
      child: Card(
        key: Key('budget-${b.id}'),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${categoryById(b.categoryId).labelFr} — ${b.currency.code}',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                if (use case final u?)
                  ..._gauge(theme, u, money)
                else ...[
                  Text('Budget : ${money(b.amountCents)}'),
                  Text(pending),
                ],
                Text(
                  'Fixé par ${b.updatedByName}, le ${formatDay(set)}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _gauge(
    ThemeData theme,
    BudgetUse u,
    String Function(int cents) money,
  ) {
    final left = money(u.leftCents);
    final (icon, color, text) = switch (u.level) {
      BudgetLevel.ok => (
        Icons.check_circle_outline,
        theme.colorScheme.primary,
        'Reste $left',
      ),
      BudgetLevel.near => (
        Icons.warning_amber,
        theme.colorScheme.tertiary,
        u.leftCents == 0 ? 'Épuisé' : 'Bientôt épuisé : reste $left',
      ),
      BudgetLevel.over => (
        Icons.error_outline,
        theme.colorScheme.error,
        'Dépassé de ${money(-u.leftCents)}',
      ),
    };
    final tail = sure ? '' : _unsure;
    return [
      Text(
        '${money(u.spentCents)} sur ${money(budget.amountCents)} '
        '(${u.percent} %)$tail',
      ),
      const SizedBox(height: 4),
      ExcludeSemantics(
        child: LinearProgressIndicator(
          value: u.level == BudgetLevel.over
              ? 1
              : u.spentCents / budget.amountCents,
          minHeight: 8,
          color: color,
        ),
      ),
      const SizedBox(height: 4),
      Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$text$tail',
              style: u.level == BudgetLevel.over
                  ? TextStyle(color: color, fontWeight: FontWeight.bold)
                  : null,
            ),
          ),
        ],
      ),
    ];
  }
}

/// Fixe un budget de [month] dans [book], ou corrige le montant de [existing].
/// Se ferme quand l'écriture est remise à Firestore.
class _BudgetForm extends StatefulWidget {
  const _BudgetForm({
    required this.book,
    required this.month,
    required this.existing,
    required this.current,
    required this.save,
    required this.delete,
  });

  final Book book;
  final DateTime month;
  final Budget? existing;

  /// Budgets du mois, tels que la page les connaît à l'instant.
  final Loaded<List<Budget>>? Function() current;

  /// Rendent le motif du refus, ou `null` une fois l'écriture remise.
  final Future<String?> Function(Budget b) save, delete;

  @override
  State<_BudgetForm> createState() => _BudgetFormState();
}

class _BudgetFormState extends State<_BudgetForm> {
  final _formKey = GlobalKey<FormState>();
  late final String _initialAmount = switch (widget.existing) {
    null => '',
    final b => plainAmount(b.amountCents),
  };
  late final _amount = TextEditingController(text: _initialAmount);
  late String? _categoryId = widget.existing?.categoryId;

  /// Francs par défaut, comme pour une opération.
  late Currency _currency = widget.existing?.currency ?? Currency.cdf;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final dirty =
        _amount.text != _initialAmount ||
        _categoryId != widget.existing?.categoryId;
    if (dirty && !await confirmDiscard(context)) return;
    if (mounted) answerDialog(context);
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final b = Budget(
      bookId: widget.book.id,
      year: widget.month.year,
      month: widget.month.month,
      categoryId: _categoryId!,
      currency: _currency,
      amountCents: parseAmount(_amount.text, _currency)!,
      // Le dépôt donne l'auteur et l'heure.
      updatedByUid: '',
      updatedByName: '',
      updatedAt: 0,
    );
    if (widget.existing == null &&
        (widget.current()?.value.any((o) => o.id == b.id) ?? false)) {
      setState(
        () => _error =
            'Ce budget existe déjà en ${_currency.code} : fermez ce '
            'formulaire, puis touchez-le dans la liste pour le corriger.',
      );
      return;
    }
    await _hand(widget.save(b));
  }

  Future<void> _delete() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Supprimer ce budget ?'),
        content: const Text('Les opérations du livre ne changent pas.'),
        actions: [
          TextButton(
            key: const Key('budget-delete-no'),
            style: _minButton,
            onPressed: () => answerDialog(context, false),
            child: const Text('Le garder'),
          ),
          FilledButton(
            key: const Key('budget-delete-yes'),
            style: _minButton,
            onPressed: () => answerDialog(context, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    // Le formulaire a pu être fermé pendant la question.
    if (ok != true || !mounted) return;
    if (!(ModalRoute.of(context)?.isActive ?? false)) return;
    await _hand(widget.delete(widget.existing!));
  }

  Future<void> _hand(Future<String?> write) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await write;
    if (!mounted) return;
    if (error == null) {
      // Sans effet si la page vient de fermer le formulaire.
      answerDialog(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final existing = widget.existing;
    final month = _monthText(widget.month.year, widget.month.month);
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            existing == null ? 'Nouveau budget' : 'Corriger le budget',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text('Livre : ${widget.book.name}'),
          Text('Mois : $month'),
          if (existing != null)
            Text(
              '${categoryById(existing.categoryId).labelFr}, en '
              '${existing.currency.code}',
            )
          else ...[
            if (widget.current()?.fromCache ?? true)
              const Text(
                'La liste des budgets n\'est pas confirmée : si celui-ci existe '
                'déjà, il sera remplacé.',
              ),
            const SizedBox(height: 8),
            SizedBox(
              key: const Key('budget-category'),
              child: DropdownButtonFormField<String>(
                initialValue: _categoryId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Catégorie',
                  errorMaxLines: 3,
                ),
                items: [
                  for (final c in categories)
                    DropdownMenuItem(
                      value: c.id,
                      child: Text(c.labelFr, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (id) => setState(() {
                        _categoryId = id;
                        _error = null;
                      }),
                validator: (id) =>
                    id == null ? 'Choisissez une catégorie.' : null,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Devise'),
                for (final c in Currency.values)
                  SizedBox(
                    key: Key('budget-currency-${c.name}'),
                    height: 48,
                    child: Center(
                      widthFactor: 1,
                      child: ChoiceChip(
                        label: Text('${c.code} (${c.symbol})'),
                        selected: _currency == c,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() {
                                _currency = c;
                                _error = null;
                              }),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          TextFormField(
            key: const Key('budget-amount'),
            controller: _amount,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: 'Montant pour le mois',
              suffixText: _currency.symbol,
              errorMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (v) => amountError(v ?? '', _currency),
          ),
          if (existing != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton.icon(
                key: const Key('budget-delete'),
                style: _minButton,
                onPressed: _busy ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Supprimer le budget'),
              ),
            ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // `_leave` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: ReceiptSheet(
      body: _body(context),
      actions: [
        TextButton(
          key: const Key('budget-form-cancel'),
          style: _minButton,
          onPressed: _busy ? null : _leave,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('budget-save'),
          style: _minButton,
          onPressed: _busy ? null : _submit,
          child: const Text('Enregistrer'),
        ),
      ],
    ),
  );
}
