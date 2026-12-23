import 'package:material_ui/material_ui.dart';

import '../data/invoices_source.dart';
import '../domain/document.dart';
import '../domain/member.dart' show dateFromMs;
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/settlement.dart';
import 'dashboard_panel.dart' show InvoicesNotes, InvoicesRetry, totalsTitle;
import 'documents_page.dart' show documentTitle;

/// « À encaisser » : factures qui ont un reste à payer, de la plus ancienne
/// échéance à la plus récente. La source est celle de l'accueil : la page n'en
/// ouvre pas d'autre et ne la ferme pas ; seul « Voir plus » lui fait lire des
/// documents plus anciens.
class ReceivablesPage extends StatefulWidget {
  const ReceivablesPage({
    required this.invoices,
    required this.onOpen,
    required this.now,
    super.key,
  });

  final InvoicesSource invoices;
  final void Function(Document) onOpen;
  final DateTime Function() now;

  @override
  State<ReceivablesPage> createState() => _ReceivablesPageState();
}

class _ReceivablesPageState extends State<ReceivablesPage> {
  bool _lateOnly = false;

  void _open(Document d) {
    // Un double appui n'ouvre pas deux fois la facture.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    widget.onOpen(d);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('À encaisser')),
    body: ListenableBuilder(
      listenable: widget.invoices,
      builder: (context, _) => _content(context, widget.invoices.snapshot),
    ),
  );

  Widget _content(BuildContext context, InvoicesSnapshot snapshot) {
    final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
    final all = receivablesOf(
      snapshot.documents?.value ?? const [],
      snapshot.byDoc,
      today,
    );
    bool isLate(Receivable r) =>
        snapshot.isLate(r.invoice, r.settlement, today);
    final shown = _lateOnly ? all.where(isLate).toList() : all;
    // Peut-être en retard, mais leurs paiements ne sont pas confirmés.
    final unknown = _lateOnly
        ? all
              .where(
                (r) =>
                    r.overdue &&
                    !r.settlement.mismatched &&
                    !snapshot.paymentsConfirmedFor(r.invoice.id),
              )
              .length
        : 0;
    // Peut-être en retard aussi : un paiement est imputé dans une autre devise.
    final toCheck = _lateOnly
        ? all.where((r) => r.overdue && r.settlement.mismatched).length
        : 0;

    final theme = Theme.of(context).textTheme;
    final sums = <Currency, int>{};
    for (final r in shown) {
      final c = r.invoice.currency;
      sums[c] = (sums[c] ?? 0) + r.settlement.remainingCents;
    }
    final header = <Widget>[
      if (sums.isNotEmpty) ...[
        Text(
          totalsTitle(
            _lateOnly ? 'Total en retard' : 'Total à encaisser',
            partial: snapshot.partial,
          ),
          style: theme.titleMedium,
        ),
        for (final c in Currency.values)
          if (sums[c] case final cents?)
            Text(
              formatMoney(cents, c),
              key: Key('receivables-total-${c.code}'),
              style: theme.headlineSmall,
            ),
      ],
      // Le filtre « En retard » exclut les factures à vérifier.
      InvoicesNotes(snapshot, mismatchedCounted: !_lateOnly),
      InvoicesRetry(widget.invoices),
      if (all.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: FilterChip(
            key: const Key('receivables-overdue-filter'),
            label: const Text('En retard'),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            selected: _lateOnly,
            onSelected: (v) => setState(() => _lateOnly = v),
          ),
        ),
      if (unknown > 0)
        Text(
          '$unknown facture(s) aux paiements non confirmés ne sont pas dans ce '
          'filtre.',
          key: const Key('receivables-unknown-note'),
        ),
      if (toCheck > 0)
        Text(
          toCheck == 1
              ? "1 facture à vérifier n'est pas dans ce filtre."
              : '$toCheck factures à vérifier ne sont pas dans ce filtre.',
          key: const Key('receivables-mismatched-note'),
        ),
      if (shown.isEmpty && unknown == 0 && toCheck == 0)
        _empty(snapshot, all.isEmpty),
    ];
    // Les plus anciennes, souvent en retard, sont les premières hors limite.
    final footer = <Widget>[
      if (snapshot.limitReached)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const Key('receivables-load-more'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: widget.invoices.loadMore,
              child: const Text('Voir plus'),
            ),
          ),
        ),
    ];
    final last = header.length + shown.length;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: last + footer.length,
          itemBuilder: (context, i) => i < header.length
              ? header[i]
              : i >= last
              ? footer[i - last]
              : _row(context, snapshot, shown[i - header.length], isLate),
        ),
      ),
    );
  }

  /// Une liste vide n'est « aucune » que si le serveur l'a confirmée.
  Widget _empty(InvoicesSnapshot snapshot, bool noneAtAll) {
    final (text, key) = snapshot.documents == null && !snapshot.failed
        ? ('Chargement des factures…', 'receivables-loading')
        : snapshot.documentsUncertain || !snapshot.paymentsConfirmed
        ? (
            'Factures non chargées : on ne sait pas encore ce qui reste à '
                'encaisser.',
            'receivables-not-loaded',
          )
        : !noneAtAll
        ? ('Aucune facture en retard.', 'receivables-none-late')
        : ('Aucune facture à encaisser.', 'receivables-empty');
    return Padding(
      key: Key(key),
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    );
  }

  Widget _row(
    BuildContext context,
    InvoicesSnapshot snapshot,
    Receivable r,
    bool Function(Receivable) isLate,
  ) {
    final d = r.invoice;
    final theme = Theme.of(context);
    final late = isLate(r);
    final unsure = !snapshot.paymentsConfirmedFor(d.id);
    final remaining = r.settlement.remainingCents;
    return MergeSemantics(
      child: Card(
        key: Key('receivable-${d.id}'),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _open(d),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  d.clientName.isEmpty ? 'Sans client' : d.clientName,
                  style: theme.textTheme.titleSmall,
                ),
                Text(documentTitle(d), style: theme.textTheme.bodyMedium),
                const SizedBox(height: 4),
                Text(
                  'Reste : ${formatMoney(remaining, d.currency)}',
                  style: theme.textTheme.titleMedium,
                ),
                if (remaining != d.totalCents)
                  Text('Total : ${formatMoney(d.totalCents, d.currency)}'),
                Text(
                  late
                      ? 'En retard de ${r.daysLate} '
                            '${r.daysLate == 1 ? 'jour' : 'jours'}'
                      : 'Échéance le ${formatDay(dateFromMs(r.dueMs)!)}',
                  style: late
                      ? theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.bold,
                        )
                      : null,
                ),
                if (r.settlement.mismatched)
                  const Text(
                    'À vérifier : paiement imputé dans une autre devise que la '
                    'facture',
                  ),
                if (unsure)
                  Text(
                    r.settlement.creditedCents > 0
                        ? 'Paiements non confirmés'
                        : 'Paiements non chargés',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
