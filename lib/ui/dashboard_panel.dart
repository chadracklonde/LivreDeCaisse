import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/invoices_source.dart';
import '../data/loaded.dart';
import '../data/seen_rate_gaps.dart';
import '../domain/book.dart';
import '../domain/closure.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart';

/// Clôtures lues au plus par livre.
const _closuresLimit = 20;

/// Numéros de facture écrits au plus dans une alerte.
const _maxNumbers = 5;

const _minHeight = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Factures et alertes de l'accueil. Les chiffres viennent de [invoices],
/// partagée avec « À encaisser » : ils sont la somme exacte de ses lignes.
class DashboardPanel extends StatefulWidget {
  const DashboardPanel({
    required this.invoices,
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.unseenCancellations,
    this.cancellationsUnavailable = false,
    this.cancellationsCapped = false,
    this.seenRateGaps,
    required this.onOpenCancellations,
    required this.onOpenReceivables,
    required this.onOpenDocuments,
    required this.onOpenInvoice,
    required this.onOpenBook,
    required this.now,
    super.key,
  });

  final InvoicesSource invoices;
  final Member me;
  final String workspaceId;
  final CashServices cash;

  /// Annulations de paiements que ce membre n'a pas encore vues.
  final int unseenCancellations;

  /// Leur lecture a échoué, ou certaines sont illisibles : [unseenCancellations] peut être trop bas.
  final bool cancellationsUnavailable;

  /// La liste reçue est pleine : il peut y en avoir d'autres.
  final bool cancellationsCapped;

  /// Écarts de taux déjà vus, que l'alerte tait ; `null` : elle les dit tous.
  final SeenRateGaps? seenRateGaps;
  final VoidCallback onOpenCancellations, onOpenReceivables, onOpenDocuments;

  /// Ouvre la seule facture dont parle une alerte.
  final void Function(Document) onOpenInvoice;
  final void Function(Book) onOpenBook;
  final DateTime Function() now;

  @override
  State<DashboardPanel> createState() => _DashboardPanelState();
}

/// Clôtures à valider d'un livre ouvert.
class _BookClosures {
  _BookClosures(this.book);

  Book book;
  StreamSubscription<Loaded<List<Closure>>>? sub;
  List<Closure> list = const [];
  bool failed = false;
}

/// Reste en vie hors de l'écran : la liste de l'accueil jette ce qui en sort,
/// et chaque retour relirait les clôtures.
class _DashboardPanelState extends State<DashboardPanel>
    with AutomaticKeepAliveClientMixin {
  StreamSubscription<Loaded<List<Book>>>? _booksSub;
  bool _booksFailed = false;
  final _closures = <String, _BookClosures>{};

  @override
  bool get wantKeepAlive => true;

  bool _can(Permission p) => widget.me.can(p, widget.now());

  /// Directeur et Chargé des finances : eux seuls acceptent un excédent et sont
  /// avertis des annulations.
  bool get _isManager => _can(Permission.editOrDeleteCash);

  @override
  void initState() {
    super.initState();
    _followBooks();
  }

  @override
  void didUpdateWidget(DashboardPanel old) {
    super.didUpdateWidget(old);
    // La liste des livres prend un instantané du membre.
    if (old.cash != widget.cash ||
        old.workspaceId != widget.workspaceId ||
        old.me.uid != widget.me.uid ||
        old.me.role != widget.me.role ||
        old.me.status != widget.me.status ||
        !listEquals(old.me.bookIds, widget.me.bookIds)) {
      _stop();
      _followBooks();
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    unawaited(_booksSub?.cancel());
    _booksSub = null;
    _booksFailed = false;
    for (final c in _closures.values) {
      unawaited(c.sub?.cancel());
    }
    _closures.clear();
  }

  /// Sans droit de valider, ni livre ni clôture n'est demandé.
  void _followBooks() {
    if (!_can(Permission.closingValidate)) return;
    _booksSub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, widget.me)
        .listen(
          _onBooks,
          onError: (Object _) => setState(() => _booksFailed = true),
        );
  }

  void _onBooks(Loaded<List<Book>> loaded) {
    final open = {
      for (final b in loaded.value)
        if (!b.archived) b.id: b,
    };
    setState(() {
      _booksFailed = false;
      _closures.removeWhere((id, c) {
        if (open.containsKey(id)) return false;
        unawaited(c.sub?.cancel());
        return true;
      });
      for (final b in open.values) {
        final known = _closures[b.id];
        if (known == null) {
          _followClosures(b);
        } else {
          known.book = b;
        }
      }
    });
  }

  void _followClosures(Book book) {
    final entry = _closures[book.id] = _BookClosures(book);
    entry.sub = widget.cash.closures
        .watchSubmitted(widget.workspaceId, book.id, limit: _closuresLimit)
        .listen(
          (l) => setState(() {
            entry
              ..list = l.value
              ..failed = false;
          }),
          onError: (Object _) => setState(() => entry.failed = true),
        );
  }

  int get _todayMs => dayStart(widget.now().toLocal()).millisecondsSinceEpoch;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.invoices, widget.seenRateGaps]),
      builder: (context, _) {
        final snapshot = widget.invoices.snapshot;
        final alerts = [
          ..._cancellations(),
          ..._invoiceAlerts(snapshot),
          ..._closureAlerts(),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Invoices(
              invoices: widget.invoices,
              todayMs: _todayMs,
              onOpenReceivables: widget.onOpenReceivables,
            ),
            // Toujours là : une alerte vue disparaît, les annulations restent.
            if (_isManager)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('open-cancelled-payments'),
                  style: _minHeight,
                  onPressed: widget.onOpenCancellations,
                  icon: const Icon(Icons.money_off),
                  label: const Text('Voir les paiements annulés'),
                ),
              ),
            if (alerts.isNotEmpty) ...[const _Heading('Alertes'), ...alerts],
          ],
        );
      },
    );
  }

  // ---------------------------------------------------------------- Alertes

  List<Widget> _cancellations() {
    if (!_isManager) return const [];
    final n = widget.unseenCancellations;
    return [
      if (n > 0)
        _Alert(
          key: const Key('alert-cancelled-payments'),
          icon: Icons.money_off,
          text: cancelledToSeeText(n, capped: widget.cancellationsCapped),
          onTap: widget.onOpenCancellations,
        ),
      if (widget.cancellationsUnavailable)
        const _Note(
          "Des annulations de paiements n'ont pas pu être lues : il peut en "
          'manquer.',
          key: Key('alert-cancelled-unavailable'),
        ),
    ];
  }

  /// [p] a un écart de taux que ce membre n'a pas marqué vu. Aucun tant que la
  /// mémoire de l'appareil n'a pas répondu : il est peut-être déjà vu.
  bool _hasGapToSee(Payment p) {
    final seen = widget.seenRateGaps;
    return rateGapOf(p) != null &&
        (seen == null || seen.loaded && !seen.isSeen(p.id));
  }

  List<Widget> _invoiceAlerts(InvoicesSnapshot snapshot) {
    final today = _todayMs;
    final overpaid = <Document>[], mismatched = <Document>[];
    final crossed = <Document>[], offRate = <Document>[];
    final late = <Currency, int>{};
    var lateCount = 0, lateUnknown = 0, expired = 0;
    for (final d in snapshot.documents?.value ?? const <Document>[]) {
      if (d.type != DocType.invoice) {
        // Comme la pastille « Expiré » de la liste : un devis accepté ou annulé
        // n'attend plus de réponse.
        if (d.status == DocStatus.sent && isExpired(d, today)) expired++;
        continue;
      }
      final paid = snapshot.byDoc[d.id] ?? const <Payment>[];
      final s = settlementOf(d, paid);
      // `settlementOf` ne connaît pas l'annulation d'une facture.
      if (d.status == DocStatus.cancelled) {
        if (s.activeCount > 0) crossed.add(d);
        continue;
      }
      // À part : une facture soldée ainsi ne se signale par rien d'autre.
      if (paid.any(_hasGapToSee)) offRate.add(d);
      if (s.excessToReview) {
        overpaid.add(d);
      } else if (s.mismatched) {
        mismatched.add(d);
      }
      if (snapshot.isLate(d, s, today)) {
        lateCount++;
        late[d.currency] = (late[d.currency] ?? 0) + s.remainingCents;
      } else if (!s.mismatched &&
          !snapshot.paymentsConfirmedFor(d.id) &&
          isOverdue(d, s, today)) {
        lateUnknown++;
      }
    }
    final review = [...overpaid, ...mismatched];
    final lateSums = [
      for (final c in Currency.values)
        if (late[c] case final cents?) formatMoney(cents, c),
    ].join(' et ');
    // Les documents non lus sont les plus anciens, donc souvent en retard.
    final atLeast = snapshot.partial ? 'Au moins ' : '';
    return [
      if (_isManager && review.isNotEmpty)
        _Alert(
          key: const Key('alert-overpaid'),
          icon: Icons.warning_amber,
          text: _reviewText(overpaid.length, mismatched.length),
          onTap: review.length == 1
              ? () => widget.onOpenInvoice(review.single)
              : widget.onOpenDocuments,
        ),
      if (_isManager && offRate.isNotEmpty)
        _Alert(
          key: const Key('alert-rate-gap'),
          icon: Icons.currency_exchange,
          text:
              '${offRate.length == 1 ? '1 facture' : '${offRate.length} factures'}'
              ' avec un paiement à écart de taux',
          // La liste des documents ne montre pas cet écart.
          detail: _numbers(offRate),
          onTap: offRate.length == 1
              ? () => widget.onOpenInvoice(offRate.single)
              : widget.onOpenDocuments,
        ),
      if (lateCount > 0 && _can(Permission.collectPayment))
        _Alert(
          key: const Key('alert-overdue'),
          icon: Icons.schedule,
          text: lateCount == 1
              ? '${atLeast}1 facture en retard : $lateSums'
              : '$atLeast$lateCount factures en retard : $lateSums',
          onTap: widget.onOpenReceivables,
        ),
      if (lateUnknown > 0 &&
          snapshot.paymentsAnswered &&
          _can(Permission.collectPayment))
        _Note(
          lateUnknown == 1
              ? "1 facture à l'échéance passée, aux paiements non confirmés : "
                    'elle est peut-être en retard.'
              : "$lateUnknown factures à l'échéance passée, aux paiements non "
                    'confirmés : elles sont peut-être en retard.',
          key: const Key('overdue-unknown'),
        ),
      // Une ligne par facture : la liste des documents cache les annulées.
      if (crossed.isNotEmpty)
        Column(
          key: const Key('alert-cancelled-paid'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final d in crossed)
              _Alert(
                key: Key('alert-cancelled-paid-${d.id}'),
                icon: Icons.warning_amber,
                text: 'Facture annulée avec un paiement',
                detail:
                    'n° ${d.number}'
                    '${d.clientName.isEmpty ? '' : ' · ${d.clientName}'}',
                onTap: () => widget.onOpenInvoice(d),
              ),
          ],
        ),
      if (expired > 0)
        _Alert(
          key: const Key('alert-expired-quotes'),
          icon: Icons.event_busy,
          text: expired == 1 ? '1 devis expiré' : '$expired devis expirés',
          onTap: widget.onOpenDocuments,
        ),
    ];
  }

  /// `n° 1/X, n° 2/X et 3 autres`.
  static String _numbers(List<Document> invoices) {
    final more = invoices.length - _maxNumbers;
    final shown = [for (final d in invoices.take(_maxNumbers)) 'n° ${d.number}']
        .join(', ');
    return switch (more) {
      <= 0 => shown,
      1 => '$shown et 1 autre',
      _ => '$shown et $more autres',
    };
  }

  static String _reviewText(int overpaid, int mismatched) {
    final n = overpaid + mismatched;
    final invoices = n == 1 ? '1 facture' : '$n factures';
    if (mismatched == 0) {
      return n == 1
          ? '$invoices payée en trop à examiner'
          : '$invoices payées en trop à examiner';
    }
    return overpaid == 0
        ? '$invoices à examiner : paiement imputé dans une autre devise que la '
              'facture'
        : '$invoices à examiner : payées en trop, ou paiement imputé dans une '
              'autre devise que la facture';
  }

  List<Widget> _closureAlerts() {
    final now = widget.now();
    final rows = <Widget>[];
    for (final c in _closures.values) {
      final n = c.list.where((x) => x.validatableBy(widget.me, now)).length;
      if (n == 0) continue;
      final more = c.list.length >= _closuresLimit ? 'Au moins ' : '';
      rows.add(
        _Alert(
          key: Key('alert-closures-${c.book.id}'),
          icon: Icons.fact_check_outlined,
          text:
              '$more$n ${n == 1 ? 'clôture' : 'clôtures'} à valider dans '
              '« ${c.book.name} »',
          onTap: () => widget.onOpenBook(c.book),
        ),
      );
    }
    return [
      if (rows.isNotEmpty)
        Column(
          key: const Key('alert-closures'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      if (_booksFailed || _closures.values.any((c) => c.failed))
        const _Note(
          'Clôtures à valider non chargées : il peut en manquer.',
          key: Key('closures-unavailable'),
        ),
    ];
  }
}

/// Nombre d'annulations à voir ; [capped] si la liste reçue est pleine.
String cancelledToSeeText(int n, {required bool capped}) =>
    '${capped ? 'Au moins ' : ''}'
    '${n == 1 ? '1 paiement annulé' : '$n paiements annulés'} à voir';

/// Titre d'une carte de chiffres ; le dit partiel s'il peut manquer quelque
/// chose.
String totalsTitle(String title, {required bool partial}) =>
    partial ? '$title (total partiel)' : title;

/// Pourquoi les chiffres des factures peuvent être faux ; rien s'ils sont sûrs.
class InvoicesNotes extends StatelessWidget {
  const InvoicesNotes(
    this.snapshot, {
    this.mismatchedCounted = true,
    super.key,
  });

  final InvoicesSnapshot snapshot;

  /// Les factures à vérifier sont dans le total affiché.
  final bool mismatchedCounted;

  /// Factures à vérifier qui ont un reste : le total les compte sans le
  /// paiement imputé dans une autre devise.
  int get _mismatched => [
    for (final d in snapshot.documents?.value ?? const <Document>[])
      if (d.type == DocType.invoice && d.status != DocStatus.cancelled)
        settlementOf(d, snapshot.byDoc[d.id] ?? const <Payment>[]),
  ].where((s) => s.mismatched && s.remainingCents > 0).length;

  @override
  Widget build(BuildContext context) {
    final loaded = snapshot.documents;
    if (loaded == null) return const SizedBox.shrink();
    final mismatched = mismatchedCounted ? _mismatched : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snapshot.limitReached)
          _Note(
            'Ces chiffres ne portent que sur les ${snapshot.limit} documents '
            'les plus récents.',
          ),
        if (!snapshot.paymentsConfirmed)
          const _Note('Des paiements récents peuvent manquer.'),
        if (snapshot.stale || loaded.fromCache || loaded.incomplete)
          const _Note('Des factures récentes peuvent manquer.'),
        if (loaded.skipped > 0)
          _Note('${loaded.skipped} document(s) illisible(s) ignoré(s).'),
        if (mismatched > 0)
          _Note(
            mismatched == 1
                ? '1 facture à vérifier est comptée pour tout son reste : un '
                      "paiement n'y est pas imputé."
                : '$mismatched factures à vérifier sont comptées pour tout '
                      "leur reste : un paiement n'y est pas imputé.",
          ),
      ],
    );
  }
}

/// « Réessayer », quand une lecture des factures ou de leurs paiements a échoué.
class InvoicesRetry extends StatelessWidget {
  const InvoicesRetry(this.invoices, {super.key});

  final InvoicesSource invoices;

  @override
  Widget build(BuildContext context) => invoices.snapshot.canRetry
      ? Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('invoices-retry'),
            style: _minHeight,
            onPressed: invoices.retry,
            icon: const Icon(Icons.refresh),
            label: const Text('Réessayer'),
          ),
        )
      : const SizedBox.shrink();
}

/// Une carte par devise de facture.
class _Invoices extends StatelessWidget {
  const _Invoices({
    required this.invoices,
    required this.todayMs,
    required this.onOpenReceivables,
  });

  final InvoicesSource invoices;
  final int todayMs;
  final VoidCallback onOpenReceivables;

  @override
  Widget build(BuildContext context) {
    final snapshot = invoices.snapshot;
    final loaded = snapshot.documents;
    final totals = computeInvoiceTotals(
      loaded?.value ?? const [],
      snapshot.byDoc,
      todayMs,
    );
    if (totals.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Heading('Factures'),
          _Note(
            loaded == null && !snapshot.failed
                ? 'Chargement des factures…'
                : snapshot.documentsUncertain
                ? 'Factures non chargées'
                : snapshot.limitReached
                ? 'Aucune facture parmi les ${snapshot.limit} documents les '
                      'plus récents.'
                : 'Aucune facture pour le moment.',
            key: const Key('dash-no-invoices'),
          ),
          InvoicesRetry(invoices),
        ],
      );
    }
    final documentsSure =
        !snapshot.documentsUncertain && !snapshot.limitReached;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in Currency.values)
          if (totals[c] case final t?)
            Card(
              key: Key('dash-invoices-${c.code}'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      totalsTitle(
                        'Factures en ${c.code}',
                        partial: snapshot.partial,
                      ),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 24,
                      runSpacing: 8,
                      children: [
                        _Figure(
                          'Encaissé',
                          t.collectedCents,
                          c,
                          sure: !snapshot.partial,
                          valueKey: Key('dash-collected-${c.code}'),
                        ),
                        _Figure(
                          'À encaisser',
                          t.toCollectCents,
                          c,
                          sure: !snapshot.partial,
                          valueKey: Key('dash-tocollect-${c.code}'),
                        ),
                        _Figure(
                          "Chiffre d'affaires du mois",
                          t.monthTurnoverCents,
                          c,
                          sure: documentsSure,
                          valueKey: Key('dash-turnover-${c.code}'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        InvoicesNotes(snapshot),
        InvoicesRetry(invoices),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('open-receivables'),
            style: _minHeight,
            onPressed: onOpenReceivables,
            icon: const Icon(Icons.request_quote_outlined),
            label: const Text('Voir les factures à encaisser'),
          ),
        ),
      ],
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure(
    this.label,
    this.cents,
    this.currency, {
    required this.sure,
    required this.valueKey,
  });

  final String label;
  final int cents;
  final Currency currency;

  /// Faux : un zéro voudrait dire « rien de reçu », pas « rien ».
  final bool sure;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.bodySmall),
          Text(
            cents == 0 && !sure ? 'Non connu' : formatMoney(cents, currency),
            key: valueKey,
            style: theme.titleLarge,
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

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

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );
}

/// Une alerte : ce qui se passe, et où aller en un appui.
class _Alert extends StatelessWidget {
  const _Alert({
    required this.icon,
    required this.text,
    this.detail,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String text;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      minTileHeight: 48,
      leading: Icon(icon, color: Theme.of(context).colorScheme.error),
      title: Text(text),
      subtitle: switch (detail) {
        final d? => Text(d),
        null => null,
      },
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    ),
  );
}
