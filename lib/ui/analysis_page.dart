import 'dart:async';
import 'dart:math' show max;

import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../domain/budget.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/month_analysis.dart';
import '../domain/month_labels.dart';
import '../domain/operation.dart' show dayStart;
import '../domain/permission.dart';
import '../domain/report.dart';
import '../domain/report_wording.dart' show readAtNotice;
import 'book_follower.dart';
import 'report_reading.dart';

const _msgClosed = "L'analyse ne vous est plus accessible.";
const _msgFailed = "L'analyse n'a pas pu être lue. Réessayez.";
const _msgQuota =
    "Limite gratuite du jour atteinte. L'analyse pourra être lue demain.";
const _msgPartial =
    "Analyse incomplète : certaines données n'étaient pas confirmées par le "
    'serveur. Des montants peuvent manquer ou changer.';

/// À la place d'un zéro, ou après un chiffre, que le serveur n'a pas confirmé.
const _unknown = 'à confirmer';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);
const _minIcon = BoxConstraints(minWidth: 48, minHeight: 48);

/// Entrées et sorties : distinctes aussi pour qui voit mal les couleurs, et
/// toujours nommées à côté.
const _incomeColor = Color(0xFF1565C0), _expenseColor = Color(0xFFD9600A);

/// Part de la largeur gardée à un montant minuscule, pour que sa barre se voie.
const _minBar = 0.015;

/// Vrai si « Analyse » s'ouvre à [me].
bool maySeeAnalysis(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.exportReports, now);

String _monthText(int year, int month) => '${monthNames[month - 1]} $year';

String _monthKey(int year, int month) => '$year-${'$month'.padLeft(2, '0')}';

/// Ce qui a été lu, et quand, à l'heure de l'appareil.
typedef _Result = ({
  BookReport report,

  /// `null` si la lecture des budgets a échoué.
  Loaded<List<Budget>>? budgets,
  DateTime readAt,
});

/// Dépenses d'un mois par catégorie, budgets dépassés, et comparaison sur six
/// mois, pour un livre. Rien n'est lu avant « Afficher l'analyse ». Se ferme si
/// [me] perd le droit d'exporter ou son dernier livre.
class AnalysisPage extends StatefulWidget {
  const AnalysisPage({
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
  State<AnalysisPage> createState() => _AnalysisPageState();
}

class _AnalysisPageState extends State<AnalysisPage> with BookFollower {
  late DateTime _month = _thisMonth;

  /// Devise choisie ; `null` : la première qui a servi, francs d'abord.
  Currency? _currency;

  /// Une question ou une lecture est en cours.
  bool _busy = false, _reading = false;
  _Result? _result;
  String? _error;

  /// Change dès qu'un résultat attendu ne doit plus s'afficher.
  int _generation = 0;

  DateTime get _today => dayStart(widget.now().toLocal());
  DateTime get _thisMonth => DateTime.utc(_today.year, _today.month);

  @override
  BookScope scopeOf(AnalysisPage widget) => (
    me: widget.me,
    workspaceId: widget.workspaceId,
    cash: widget.cash,
    now: widget.now,
  );

  @override
  bool mayOpen(Member me, DateTime now) => maySeeAnalysis(me, now);

  @override
  String get keyPrefix => 'analysis';

  @override
  String get closedText => _msgClosed;

  /// Cette page n'a pas de formulaire.
  @override
  String get formClosedText => _msgClosed;

  @override
  String get booksFailedText => 'Impossible de charger les livres.';

  @override
  bool get opensFirstBook => false;

  /// Autre livre, ou plus de livre : ce qui était lu ou en route est oublié.
  @override
  void followContent() {
    _generation++;
    _busy = _reading = false;
    _result = null;
    _error = null;
  }

  void _moveMonth(int by) => setState(() {
    _month = DateTime.utc(_month.year, _month.month + by);
    followContent();
  });

  // ---------------------------------------------------------------- Lecture

  Future<void> _show() async {
    final id = bookId;
    if (_busy || id == null) return;
    setState(() {
      followContent();
      _busy = true;
    });
    final generation = _generation;
    bool current() => mounted && generation == _generation;

    final month = _month;
    final period = analysisPeriod(month.year, month.month, _today);
    _Result? result;
    String? error;
    try {
      if (isOldReading(period.from, _today) &&
          !await confirmOldReading(context, 'analysis', 'Cette analyse')) {
        return;
      }
      if (!current()) return;
      setState(() => _reading = true);
      final count = await operationsToConfirm(
        widget.cash.reports,
        widget.workspaceId,
        [id],
        period,
      );
      if (!mounted || !current()) return;
      if (count != null) {
        setState(() => _reading = false);
        if (!await confirmManyOperations(
          context,
          'analysis',
          'Cette analyse',
          count,
        )) {
          return;
        }
        if (!current()) return;
        setState(() => _reading = true);
      }
      final (report, budgets) = await (
        widget.cash.reports.load(widget.workspaceId, widget.me, id, period),
        _readBudgets(id, month),
      ).wait;
      result = (
        report: report,
        budgets: budgets,
        readAt: widget.now().toLocal(),
      );
    } on Object catch (e) {
      error = readFailure(
        // Seule la lecture du rapport peut échouer ici.
        e is ParallelWaitError<Object?, (AsyncError?, AsyncError?)>
            ? e.errors.$1?.error ?? e
            : e,
        quota: _msgQuota,
        failed: _msgFailed,
      );
    } finally {
      if (current()) {
        setState(() {
          _busy = _reading = false;
          _result = result;
          _error = error;
        });
      }
    }
  }

  /// Un échec ne retire pas le reste de l'analyse.
  Future<Loaded<List<Budget>>?> _readBudgets(String id, DateTime month) async {
    try {
      return await widget.cash.planning.readBudgets(
        widget.workspaceId,
        id,
        month.year,
        month.month,
      );
    } on Object {
      return null;
    }
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => bookPage('Analyse', _rows);

  List<Widget> _rows() => [
    _monthChoice(),
    const SizedBox(height: 8),
    FilledButton.icon(
      key: const Key('analysis-show'),
      style: _minButton,
      onPressed: _busy ? null : _show,
      icon: const Icon(Icons.bar_chart),
      label: const Text("Afficher l'analyse"),
    ),
    if (_reading)
      const ReadProgress(ReadProgress.reading, key: Key('analysis-loading')),
    if (_error case final error?)
      Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Semantics(
          liveRegion: true,
          child: Text(
            error,
            key: const Key('analysis-error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ),
    if (_result case final result?) _analysis(result),
  ];

  Widget _monthChoice() => Row(
    children: [
      IconButton(
        key: const Key('analysis-month-prev'),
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
            _capital(_monthText(_month.year, _month.month)),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
      IconButton(
        key: const Key('analysis-month-next'),
        tooltip: 'Mois suivant',
        constraints: _minIcon,
        icon: const Icon(Icons.chevron_right),
        onPressed: _month.isBefore(_thisMonth) ? () => _moveMonth(1) : null,
      ),
    ],
  );

  bool _isThisMonth(MonthPoint p) =>
      p.year == _thisMonth.year && p.month == _thisMonth.month;

  static String _capital(String s) => '${s[0].toUpperCase()}${s.substring(1)}';

  Widget _analysis(_Result result) {
    final theme = Theme.of(context);
    final (:report, :budgets, :readAt) = result;
    final points = {for (final c in Currency.values) c: monthPoints(report, c)};
    bool used(Currency c) =>
        points[c]!.any((p) => p.incomeCents + p.expenseCents > 0);
    final currency =
        _currency ??
        (!used(Currency.cdf) && used(Currency.usd)
            ? Currency.usd
            : Currency.cdf);
    final shares = expenseShares(report, _month.year, _month.month, currency);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Semantics(
        header: true,
        child: Text(text, style: theme.textTheme.titleMedium),
      ),
    );
    return Column(
      key: const Key('analysis-result'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 32),
        Text(readAtNotice(readAt), style: theme.textTheme.bodySmall),
        if (report.partial)
          Container(
            key: const Key('analysis-partial'),
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _msgPartial,
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        heading('Budgets dépassés'),
        ..._overBudgets(report, budgets),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            for (final c in Currency.values.reversed)
              ChoiceChip(
                key: Key('analysis-currency-${c.code}'),
                label: Text(c.code),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                selected: c == currency,
                onSelected: (_) => setState(() => _currency = c),
              ),
          ],
        ),
        heading('Dépenses du mois par catégorie'),
        if (shares.isEmpty)
          Text(
            report.partial
                ? 'Dépenses du mois à confirmer'
                : 'Aucune dépense en ${currency.code} ce mois-ci',
          )
        else
          for (final s in shares)
            _ShareRow(
              s,
              currency,
              total: shares.fold(0, (n, s) => n + s.cents),
            ),
        heading('Comparaison sur six mois'),
        const Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            _Legend('Entrées', _incomeColor, key: Key('analysis-legend-in')),
            _Legend('Sorties', _expenseColor, key: Key('analysis-legend-out')),
          ],
        ),
        ..._months(points[currency]!, currency, partial: report.partial),
        const Padding(
          padding: EdgeInsets.only(top: 16),
          child: Text(
            'Sans les transferts ni les changes. Un paiement de facture annulé '
            'ne compte ni en entrée ni en sortie, même s\'il a été annulé un '
            'autre mois ; le rapport de caisse, lui, montre les deux.',
          ),
        ),
      ],
    );
  }

  /// Dans toutes les devises : un dépassement ne se cache pas derrière le choix.
  List<Widget> _overBudgets(BookReport report, Loaded<List<Budget>>? budgets) {
    if (budgets == null) {
      return const [Text("Les budgets n'ont pas pu être lus.")];
    }
    final sure = !report.partial && !budgets.fromCache && budgets.skipped == 0;
    final over = [
      for (final u in budgetUses(
        budgets.value,
        monthOperations(report, _month.year, _month.month),
      ))
        if (u.level == BudgetLevel.over) u,
    ];
    if (over.isEmpty) {
      return [
        Text(
          !sure
              ? 'Budgets à confirmer : un dépassement peut manquer.'
              : budgets.value.isEmpty
              ? 'Aucun budget fixé pour ce mois.'
              : 'Aucun budget dépassé.',
        ),
      ];
    }
    final color = Theme.of(context).colorScheme.error;
    return [
      for (final BudgetUse(budget: b, :spentCents, :leftCents) in over)
        MergeSemantics(
          key: Key('analysis-over-${b.id}'),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, color: color, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${categoryById(b.categoryId).labelFr} : '
                    '${formatMoney(spentCents, b.currency)} sur '
                    '${formatMoney(b.amountCents, b.currency)}, dépassé de '
                    '${formatMoney(-leftCents, b.currency)}'
                    '${sure ? '' : ' — $_unknown'}',
                  ),
                ),
              ],
            ),
          ),
        ),
      if (!sure) const Text('D\'autres dépassements peuvent manquer.'),
    ];
  }

  List<Widget> _months(
    List<MonthPoint> points,
    Currency currency, {
    required bool partial,
  }) {
    // Une seule échelle pour les deux séries et les six mois.
    final top = points.fold(
      0,
      (m, p) => max(m, max(p.incomeCents, p.expenseCents)),
    );
    String money(int cents) =>
        partial && cents == 0 ? _unknown : formatMoney(cents, currency);
    return [
      for (final p in points)
        MergeSemantics(
          key: Key('analysis-month-${_monthKey(p.year, p.month)}'),
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${_monthText(p.year, p.month)}'
                  '${_isThisMonth(p) ? ' (en cours)' : ''}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                for (final (key, label, cents, color) in [
                  ('in', 'Entrées', p.incomeCents, _incomeColor),
                  ('out', 'Sorties', p.expenseCents, _expenseColor),
                ]) ...[
                  const SizedBox(height: 4),
                  Text('$label : ${money(cents)}'),
                  const SizedBox(height: 2),
                  _Bar(
                    cents,
                    top,
                    color,
                    barKey: Key(
                      'analysis-bar-$key-${_monthKey(p.year, p.month)}',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
    ];
  }
}

/// Barre de [value] sur [top] ; absente à zéro, visible dès un centime. Le
/// montant est écrit à côté : le lecteur d'écran ne la lit pas.
class _Bar extends StatelessWidget {
  const _Bar(this.value, this.top, this.color, {this.barKey});

  final int value, top;
  final Color color;
  final Key? barKey;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 10,
      child: FractionallySizedBox(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: value == 0 ? 0 : max(value / top, _minBar),
        child: DecoratedBox(
          key: barKey,
          decoration: BoxDecoration(
            color: color,
            borderRadius: const BorderRadiusDirectional.horizontal(
              end: Radius.circular(4),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Legend extends StatelessWidget {
  const _Legend(this.label, this.color, {super.key});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
        child: const SizedBox.square(dimension: 14),
      ),
      const SizedBox(width: 6),
      Text(label),
    ],
  );
}

/// Une catégorie : son montant, sa part, et une barre sur l'ensemble du mois.
class _ShareRow extends StatelessWidget {
  const _ShareRow(this.share, this.currency, {required this.total});

  final CategoryShare share;
  final Currency currency;

  /// Dépenses du mois, toutes catégories.
  final int total;

  @override
  Widget build(BuildContext context) {
    final CategoryShare(:categoryId, :cents, :percent) = share;
    final label = categoryId == otherShares
        ? 'Autres catégories'
        : categoryById(categoryId).labelFr;
    final part = percent == 0 ? 'moins de 1 %' : '$percent %';
    return MergeSemantics(
      key: Key('analysis-share-$categoryId'),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('$label : ${formatMoney(cents, currency)} ($part)'),
            const SizedBox(height: 2),
            _Bar(cents, total, _expenseColor),
          ],
        ),
      ),
    );
  }
}
