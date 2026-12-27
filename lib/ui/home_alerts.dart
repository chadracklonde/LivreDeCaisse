import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/due_recurrences.dart';
import '../data/loaded.dart';
import '../domain/alert_settings.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart;
import 'recurrences_page.dart' show maySeeRecurrences;

const _toConfirm = ' — à confirmer';

/// Alertes de l'accueil : [before], celles que l'accueil a déjà, puis les soldes
/// bas et les échéances à valider. Le titre n'est là que s'il y a quelque chose
/// à dire.
///
/// Une lecture suivie des seuils par livre ouvert. Les récurrences viennent de
/// [due], que la pastille du pilotage partage : rien n'est lu deux fois.
class HomeAlerts extends StatefulWidget {
  const HomeAlerts({
    required this.me,
    required this.workspaceId,
    required this.books,
    this.booksFailed = false,
    required this.onRetryBooks,
    required this.cash,
    required this.due,
    this.before = const [],
    required this.onOpenBook,
    required this.onOpenRecurrences,
    required this.now,
    super.key,
  });

  final Member me;
  final String workspaceId;

  /// Livres du membre ; `null` tant qu'ils ne sont pas arrivés.
  final Loaded<List<Book>>? books;

  /// Leur lecture a échoué : [books] n'est plus à jour.
  final bool booksFailed;
  final VoidCallback onRetryBooks;
  final CashServices cash;

  /// `null` pour qui ne tient pas les récurrences.
  final DueRecurrences? due;
  final List<Widget> before;
  final void Function(Book) onOpenBook, onOpenRecurrences;
  final DateTime Function() now;

  @override
  State<HomeAlerts> createState() => _HomeAlertsState();
}

/// Seuils suivis d'un livre.
class _Thresholds {
  StreamSubscription<Object?>? sub;

  /// Nuls avant la première réponse, et après une erreur.
  Loaded<Map<String, BookThresholds>>? last;
  bool failed = false;
}

class _HomeAlertsState extends State<HomeAlerts> {
  final _thresholds = <String, _Thresholds>{};

  @override
  void initState() {
    super.initState();
    _followOpenBooks();
  }

  @override
  void didUpdateWidget(HomeAlerts old) {
    super.didUpdateWidget(old);
    if (old.cash != widget.cash ||
        old.workspaceId != widget.workspaceId ||
        old.me.uid != widget.me.uid) {
      _stop();
    }
    _followOpenBooks();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    for (final t in _thresholds.values) {
      unawaited(t.sub?.cancel());
    }
    _thresholds.clear();
  }

  /// Suit les livres ouverts qui ne le sont pas encore, et lâche les autres.
  void _followOpenBooks() {
    final books = widget.books;
    if (books == null) return;
    final known = {for (final b in books.value) b.id};
    final open = {
      for (final b in books.value)
        if (!b.archived) b.id,
    };
    _thresholds.removeWhere((id, t) {
      // Absent du cache n'est pas « retiré ».
      if (open.contains(id) || (books.fromCache && !known.contains(id))) {
        return false;
      }
      unawaited(t.sub?.cancel());
      return true;
    });
    for (final id in open) {
      if (!_thresholds.containsKey(id)) {
        _follow(id, _thresholds[id] = _Thresholds());
      }
    }
  }

  void _follow(String bookId, _Thresholds t) {
    unawaited(t.sub?.cancel());
    t
      ..last = null
      ..failed = false
      ..sub = widget.cash.alertSettings
          .watch(widget.workspaceId, [bookId])
          .listen(
            (l) => setState(() {
              t
                ..last = l
                ..failed = false;
            }),
            onError: (Object _) => setState(() {
              t
                ..last = null
                ..failed = true;
            }),
          );
  }

  /// Refait les seules lectures en erreur.
  void _retry() {
    setState(() {
      for (final MapEntry(key: id, value: t) in _thresholds.entries) {
        if (t.failed) _follow(id, t);
      }
    });
    widget.due?.retry();
    if (_booksFailed) widget.onRetryBooks();
  }

  /// Tous les livres, ou l'un d'eux.
  bool get _booksFailed =>
      widget.booksFailed || (widget.books?.failed.isNotEmpty ?? false);

  static bool _isSure(Loaded<Object?> l) =>
      !l.fromCache && !l.pending && !l.incomplete;

  @override
  Widget build(BuildContext context) => switch (widget.due) {
    final due? => ListenableBuilder(
      listenable: due,
      builder: (_, _) => _content(due),
    ),
    null => _content(null),
  };

  Widget _content(DueRecurrences? due) {
    final rows = <Widget>[];
    // Une réponse est arrivée, que le serveur n'a pas confirmée.
    var unconfirmed = false;
    // Une lecture a échoué, ou un document est illisible.
    var failed = _booksFailed, unreadable = false;

    // Après un échec, le solde affiché ne serait plus à jour.
    final books = widget.booksFailed ? null : widget.books;
    if (books != null) {
      final booksSure = _isSure(books);
      unconfirmed |= !booksSure;
      unreadable |= books.skipped > 0;
      for (final b in books.value) {
        final t = _thresholds[b.id];
        if (b.archived || t == null) continue;
        failed |= t.failed;
        final l = t.last;
        if (l == null) continue;
        unreadable |= l.skipped > 0;
        final sure = _isSure(l);
        unconfirmed |= !sure;
        final limits = l.value[b.id];
        for (final c in lowBalances(b, limits)) {
          rows.add(
            AlertTile(
              key: Key('alert-low-${b.id}-${c.code}'),
              icon: Icons.trending_down,
              text:
                  'Solde bas : ${b.name}, ${formatMoney(b.balanceIn(c), c)} '
                  '(seuil ${formatMoney(limits!.lowIn(c)!, c)})'
                  '${booksSure && sure ? '' : _toConfirm}',
              onTap: () => widget.onOpenBook(b),
            ),
          );
        }
      }
    }

    if (due != null && maySeeRecurrences(widget.me, widget.now())) {
      final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
      failed |= due.booksFailed;
      for (final d in due.byBook(today)) {
        failed |= d.failed;
        unreadable |= d.unreadable;
        final (:count, :more, :sure, :answered) = d.due;
        if (!answered || d.failed) continue;
        unconfirmed |= !sure;
        if (count == 0) continue;
        rows.add(
          AlertTile(
            key: Key('alert-due-${d.book.id}'),
            icon: Icons.event_repeat_outlined,
            text:
                '$count ${count == 1 ? 'échéance' : 'échéances'}'
                '${more ? ' ou plus' : ''} à valider : ${d.book.name}'
                '${sure ? '' : _toConfirm}',
            onTap: () => widget.onOpenRecurrences(d.book),
          ),
        );
      }
    }

    final all = [
      ...widget.before,
      ...rows,
      if (failed || unreadable)
        const PanelNote(
          "Certaines alertes n'ont pas pu être vérifiées.",
          key: Key('alerts-unverified'),
        ),
      if (failed)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('alerts-retry'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
            ),
            onPressed: _retry,
            icon: const Icon(Icons.refresh),
            label: const Text('Réessayer'),
          ),
        ),
      if (unconfirmed)
        const PanelNote(
          'Des alertes restent à confirmer par le serveur.',
          key: Key('alerts-unconfirmed'),
        ),
    ];
    if (all.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const PanelHeading('Alertes'), ...all],
    );
  }
}

/// Titre d'une partie de l'accueil.
class PanelHeading extends StatelessWidget {
  const PanelHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    ),
  );
}

/// Ce qu'il faut savoir des chiffres ou des alertes de l'accueil.
class PanelNote extends StatelessWidget {
  const PanelNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );
}

/// Une alerte : ce qui se passe, et où aller en un appui.
class AlertTile extends StatelessWidget {
  const AlertTile({
    required this.icon,
    required this.text,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      minTileHeight: 48,
      leading: Icon(icon, color: Theme.of(context).colorScheme.error),
      title: Text(text),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    ),
  );
}
