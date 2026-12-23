import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/payment_repository.dart';
import '../data/rate_repository.dart';
import '../data/seen_rate_gaps.dart';
import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show formatDay;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/settlement.dart';
import 'operation_form.dart';
import 'payment_form.dart';
import 'team_page.dart' show PickDate;

const _msgUnconfirmed =
    'Les paiements de cette facture ne sont pas confirmés par le serveur : '
    'il peut en manquer.';
const _msgAcceptLater =
    "Pour accepter l'excédent, attendez la connexion, ou rouvrez la facture.";
const _msgBooksFailed =
    "Les livres n'ont pas pu être chargés : rouvrez la facture.";
const _msgSending =
    "Annulation en cours d'envoi. Hors ligne, elle partira au retour du "
    'réseau.';
const _msgExcessChanged =
    "L'excédent a changé entre-temps. Vérifiez les paiements et recommencez.";

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Paiements d'une facture, annulés compris, du plus ancien au plus récent,
/// avec ce que [me] peut faire : encaisser, annuler un paiement, accepter un
/// excédent. Rien pour une pro forma ou un devis.
class PaymentsSection extends StatefulWidget {
  const PaymentsSection({
    required this.invoice,
    required this.payments,
    required this.confirmed,
    this.unreadable = 0,
    required this.me,
    required this.workspaceId,
    required this.repository,
    required this.books,
    required this.rates,
    this.seenRateGaps,
    this.pickDate,
    required this.now,
    super.key,
  });

  final Document invoice;

  /// Dans l'ordre de [PaymentRepository.watchForDocs].
  final List<Payment> payments;

  /// Faux s'il peut manquer un paiement : le reste et l'excédent sont alors
  /// provisoires.
  final bool confirmed;

  /// Paiements reçus mais illisibles, donc absents de [payments] : attendre la
  /// connexion n'y change rien.
  final int unreadable;
  final Member me;
  final String workspaceId;
  final PaymentRepository repository;
  final BookRepository books;
  final RateRepository rates;

  /// Écarts de taux déjà vus ; `null` : ils ne peuvent pas être marqués.
  final SeenRateGaps? seenRateGaps;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<PaymentsSection> createState() => _PaymentsSectionState();
}

class _PaymentsSectionState extends State<PaymentsSection>
    with AutomaticKeepAliveClientMixin {
  StreamSubscription<Loaded<List<Book>>>? _booksSub;
  Map<String, Book> _books = const {};
  bool _booksFailed = false;

  /// Paiements dont l'annulation est partie d'ici et attend le serveur.
  final _cancelling = <String>{};
  bool _accepting = false;

  /// Une question ou la feuille « Encaisser » est ouverte.
  bool _asking = false;

  /// Attendu par une feuille ouverte sur des paiements non confirmés, avec la
  /// devise de la facture à l'ouverture.
  (Completer<Settlement>, Currency)? _confirmation;

  /// Hors de l'écran, la section reste vivante : le clavier d'une question peut
  /// la faire sortir de la liste, et la réponse serait perdue.
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _watchBooks();
  }

  @override
  void didUpdateWidget(PaymentsSection old) {
    super.didUpdateWidget(old);
    final a = old.me, b = widget.me;
    if (a.uid != b.uid ||
        a.role != b.role ||
        !listEquals(a.bookIds, b.bookIds)) {
      _watchBooks();
    }
    final settlement = _settlement;
    if (_confirmation case (final waiting, final currency)
        when widget.confirmed &&
            settlement != null &&
            // La feuille lirait des francs comme des dollars. Elle reste non
            // confirmée, et le dépôt refuse le paiement en disant pourquoi.
            widget.invoice.currency == currency) {
      _confirmation = null;
      waiting.complete(settlement);
    }
  }

  void _watchBooks() {
    unawaited(_booksSub?.cancel());
    _books = const {};
    _booksFailed = false;
    _booksSub = widget.books
        .watchBooksLoaded(widget.workspaceId, widget.me)
        .listen(
          (l) => setState(() {
            _books = {for (final b in l.value) b.id: b};
            _booksFailed = false;
          }),
          onError: (Object _) => setState(() => _booksFailed = true),
        );
  }

  @override
  void dispose() {
    unawaited(_booksSub?.cancel());
    super.dispose();
  }

  // ----------------------------------------------------------------- Droits

  bool _can(Permission p) => widget.me.can(p, widget.now());

  bool get _cancelled => widget.invoice.status == DocStatus.cancelled;

  /// `null` pour une facture annulée : elle n'a plus rien à régler.
  Settlement? get _settlement =>
      _cancelled ? null : settlementOf(widget.invoice, widget.payments);

  bool _isOpen(String bookId) =>
      widget.me.role == Role.directeur || widget.me.bookIds.contains(bookId);

  bool get _mayCollect => !_cancelled && _can(Permission.collectPayment);

  // ---------------------------------------------------------------- Actions

  /// Une seule question à la fois, même sur un double appui.
  Future<T?> _ask<T>(Future<T?> Function() question) async {
    if (_asking || !(ModalRoute.of(context)?.isCurrent ?? true)) return null;
    _asking = true;
    try {
      return await question();
    } finally {
      _asking = false;
    }
  }

  Future<void> _collect() async {
    final settlement = _settlement;
    if (!_mayCollect || settlement == null) {
      // Le droit a pris fin sans que l'écran soit redessiné.
      setState(() {});
      return;
    }
    await _ask<void>(() async {
      final waiting = widget.confirmed ? null : Completer<Settlement>();
      _confirmation = waiting == null
          ? null
          : (waiting, widget.invoice.currency);
      await showPaymentForm(
        context,
        invoice: widget.invoice,
        settlement: settlement,
        // Hors ligne, on encaisse quand même : un trop-perçu sera signalé.
        whenConfirmed: waiting?.future,
        me: widget.me,
        workspaceId: widget.workspaceId,
        payments: widget.repository,
        books: widget.books,
        rates: widget.rates,
        pickDate: widget.pickDate,
        now: widget.now,
      );
      _confirmation = null;
    });
  }

  Future<void> _cancel(Payment p, Book book) async {
    // Livre archivé : inutile de demander un motif, le dépôt refuse avant de le
    // lire et dit quoi faire.
    if (book.archived) return _sendCancel(p, book, '');
    final role = widget.me.role;
    final reason = await _ask<String>(
      () => showDialog<String>(
        context: context,
        builder: (_) => _CancelDialog(
          text: [
            '${formatMoney(p.amountCents, p.currency)} sortiront du livre '
                "« ${book.name} » aujourd'hui. Le paiement reste visible, "
                'marqué annulé.',
            if (role == Role.caissier || role == Role.caissierInterim)
              'Le Directeur et le Chargé des finances en seront avertis.',
          ].join(' '),
        ),
      ),
    );
    if (reason == null || !mounted) return;
    // Le paiement, le livre et les droits ont pu changer pendant la question :
    // le dépôt juge leur état actuel et dit pourquoi il refuse.
    _sendCancel(
      widget.payments.where((o) => o.id == p.id).firstOrNull ?? p,
      _books[p.bookId] ?? book,
      reason,
    );
  }

  void _sendCancel(Payment p, Book book, String reason) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final amount = formatMoney(p.amountCents, p.currency);
    setState(() => _cancelling.add(p.id));
    final pending = widget.repository.cancel(
      widget.workspaceId,
      widget.me,
      p,
      book: book,
      reason: reason,
      onSent: () => showOperationConfirmation(
        messenger,
        'Paiement de $amount annulé : une sortie du même montant est '
        'enregistrée dans « ${book.name} ».',
      ),
    );
    reportOperationFailure(
      pending,
      messenger,
      label: 'Annulation du paiement de $amount',
      done: 'enregistrée',
      subject: "L'annulation",
    );
    _whenDone(pending, () => _cancelling.remove(p.id));
  }

  Future<void> _accept() async {
    final excess = _settlement?.overpaidCents ?? 0;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final amount = formatMoney(excess, widget.invoice.currency);
    final yes = await _ask<bool>(
      () => showDialog<bool>(
        context: context,
        builder: (_) => _AcceptDialog(amount: amount),
      ),
    );
    if (yes != true || !mounted) return;
    final now = _settlement;
    final label = 'Excédent de $amount';
    // L'accord porte sur le montant lu, pas sur un autre arrivé entre-temps.
    if (now == null ||
        !widget.confirmed ||
        !now.excessToReview ||
        now.overpaidCents != excess) {
      reportOperationFailure(
        Future<void>.error(const OperationException(_msgExcessChanged)),
        messenger,
        label: label,
        done: 'accepté',
      );
      return;
    }
    // Le plus récent, dans la devise de la facture : le seul accord compté.
    final carrier = widget.payments.lastWhere(
      (p) => p.isActive && p.creditCurrency == widget.invoice.currency,
    );
    setState(() => _accepting = true);
    final pending = widget.repository.acceptExcess(
      widget.workspaceId,
      widget.me,
      carrier,
      excessCents: excess,
      onSent: () => showOperationConfirmation(messenger, '$label accepté.'),
    );
    reportOperationFailure(
      pending,
      messenger,
      label: label,
      done: 'enregistré',
      subject: "L'accord",
    );
    _whenDone(pending, () => _accepting = false);
  }

  /// [change] à la réponse du serveur, réussite ou refus.
  void _whenDone(Future<void> pending, VoidCallback change) {
    void done() {
      if (mounted) setState(change);
    }

    unawaited(pending.then((_) => done(), onError: (Object _) => done()));
  }

  // ------------------------------------------------------------------ Écran

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final payments = widget.payments;
    if (widget.invoice.type != DocType.invoice ||
        _cancelled && payments.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final settlement = _settlement;
    final review =
        settlement != null &&
        settlement.excessToReview &&
        _can(Permission.editOrDeleteCash);
    // Le montant accepté affiché est celui qui couvre l'excédent.
    final agreement = settlement == null || settlement.excessToReview
        ? null
        : payments
              .where(
                (p) =>
                    settlement.overpaidCents > 0 &&
                    p.isActive &&
                    p.creditCurrency == widget.invoice.currency &&
                    p.excessAcceptedCents == settlement.acceptedExcessCents,
              )
              .lastOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text('Paiements', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 8),
        for (final p in payments) _row(theme, p),
        if (_booksFailed &&
            payments.any(
              (p) => _isOpen(p.bookId) && !_books.containsKey(p.bookId),
            ))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _msgBooksFailed,
              key: const Key('payments-books-error'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        if (settlement != null) ...[
          // Sans paiement actif connu, le reste serait « tout », sans preuve.
          if (payments.any((p) => p.isActive) ||
              widget.confirmed && payments.isNotEmpty)
            Text(
              'Reste à payer : '
              '${formatMoney(settlement.remainingCents, widget.invoice.currency)}'
              '${widget.confirmed ? '' : ' (provisoire)'}',
              key: const Key('payments-remaining'),
              style: theme.textTheme.titleSmall,
            )
          else if (widget.confirmed)
            const Text('Aucun paiement enregistré.'),
          if (agreement != null)
            Text(
              'Accepté le ${_instant(agreement.excessAcceptedAtMs!)} par '
              '${agreement.excessAcceptedByName}.',
              key: const Key('excess-accepted'),
              style: theme.textTheme.bodySmall,
            ),
          if (!widget.confirmed)
            Text(
              _uncertainty(review: review),
              key: const Key('payments-unconfirmed'),
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (_mayCollect)
                FilledButton.icon(
                  key: const Key('payment-add'),
                  style: _minButton,
                  onPressed: _collect,
                  icon: const Icon(Icons.payments_outlined),
                  label: Text(
                    settlement.status == SettlementStatus.paid
                        ? 'Encaisser un autre paiement'
                        : 'Encaisser',
                  ),
                ),
              if (review)
                OutlinedButton.icon(
                  key: const Key('excess-accept'),
                  style: _minButton,
                  onPressed: widget.confirmed && !_accepting ? _accept : null,
                  icon: const Icon(Icons.check),
                  label: const Text("Accepter l'excédent"),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  /// Pourquoi le reste est provisoire, et l'excédent pas encore acceptable.
  String _uncertainty({required bool review}) {
    final n = widget.unreadable;
    if (n == 0) {
      return review ? '$_msgUnconfirmed $_msgAcceptLater' : _msgUnconfirmed;
    }
    return [
      n == 1
          ? "Un paiement de cette facture est illisible : il n'est pas compté "
                'ici.'
          : '$n paiements de cette facture sont illisibles : ils ne sont pas '
                'comptés ici.',
      if (review)
        "L'excédent ne pourra pas être accepté tant "
            "${n == 1 ? "qu'il reste illisible" : "qu'ils restent illisibles"}.",
    ].join(' ');
  }

  /// Jour local d'une heure enregistrée (et non d'un jour du calendrier).
  static String _instant(int ms) => formatDay(dateFromMs(ms)!.toLocal());

  static String _percent(int tenths) => '${tenths ~/ 10},${tenths % 10} %';

  static String _by(String? name, bool? interim) =>
      '$name${interim ?? false ? ' (intérim)' : ''}';

  /// L'heure du serveur fait foi ; celle de l'appareil peut être fausse.
  static String _cancelledLine(Payment p) {
    final stamped = p.cancelStampedAt;
    final when = stamped != null
        ? formatDay(stamped.toLocal())
        : '${_instant(p.cancelledAtMs!)} (date de cet appareil, pas encore '
              'confirmée par le serveur)';
    return 'Annulé le $when par ${_by(p.cancelledByName, p.cancelledAsInterim)}'
        ' : ${p.cancelReason}';
  }

  /// Rang de [p] dans la liste, si un autre paiement a le même jour et le même
  /// montant : un lecteur d'écran ne les distinguerait pas.
  String _rank(Payment p) {
    final all = widget.payments;
    final twin = all.any(
      (o) =>
          o.id != p.id &&
          o.dateMs == p.dateMs &&
          o.amountCents == p.amountCents &&
          o.currency == p.currency,
    );
    return twin ? ', paiement ${all.indexOf(p) + 1} sur ${all.length}' : '';
  }

  /// [p] pour un lecteur d'écran.
  String _spoken(Payment p) =>
      'paiement de ${formatMoney(p.amountCents, p.currency)} du '
      '${formatDay(dateFromMs(p.dateMs)!)}${_rank(p)}';

  /// Marque vu l'écart de taux de [p], ou le signale à nouveau. L'écart, lui,
  /// reste écrit : seule l'alerte de l'accueil se tait.
  Widget _gapSeen(ThemeData theme, Payment p, SeenRateGaps seen) {
    if (!seen.loaded) return const SizedBox.shrink();
    final isSeen = seen.isSeen(p.id);
    final label = isSeen ? 'Signaler à nouveau' : 'Marquer comme vu';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isSeen)
          Text('Vu sur cet appareil.', style: theme.textTheme.bodySmall),
        TextButton(
          key: Key('payment-gap-${isSeen ? 'unseen' : 'seen'}-${p.id}'),
          style: _minButton,
          onPressed: () => unawaited(
            isSeen ? seen.unmark(p.id) : seen.mark(p.id, widget.now()),
          ),
          child: Text(
            label,
            semanticsLabel: '$label : écart de taux du ${_spoken(p)}',
          ),
        ),
      ],
    );
  }

  Widget _row(ThemeData theme, Payment p) {
    final open = _isOpen(p.bookId);
    final book = open ? _books[p.bookId] : null;
    final bookName = !open ? 'Autre livre' : book?.name ?? 'Livre non chargé';
    final struck = p.isActive
        ? null
        : const TextStyle(decoration: TextDecoration.lineThrough);
    final small = theme.textTheme.bodyMedium;
    final sending = p.isActive && _cancelling.contains(p.id);
    return Padding(
      key: Key('payment-${p.id}'),
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${formatDay(dateFromMs(p.dateMs)!)} — '
            '${formatMoney(p.amountCents, p.currency)}',
            style: theme.textTheme.bodyLarge?.merge(struck),
          ),
          if (p.currency != p.creditCurrency)
            Text(
              'Retiré de la facture : '
              '${formatMoney(p.creditCents, p.creditCurrency)}',
              style: small?.merge(struck),
            ),
          // La feuille n'avertit que la personne qui encaisse.
          if (rateGapOf(p) case final gap?)
            Text(
              'Écart de taux : ${_percent(gap.tenthsOfPercent)} '
              '(1 ${Currency.usd.symbol} = '
              '${formatMoney(gap.effectiveX100, Currency.cdf)} au lieu de '
              '${formatMoney(gap.rateX100, Currency.cdf)})',
              key: Key('payment-gap-${p.id}'),
              style: small?.copyWith(color: theme.colorScheme.error),
            ),
          if (widget.seenRateGaps case final seen?
              when rateGapOf(p) != null && _can(Permission.editOrDeleteCash))
            ListenableBuilder(
              listenable: seen,
              builder: (_, _) => _gapSeen(theme, p, seen),
            ),
          Text('${p.method.labelFr} · $bookName', style: small?.merge(struck)),
          if (p.payer.isNotEmpty)
            Text('Payeur : ${p.payer}', style: small?.merge(struck)),
          Text(
            'Encaissé par ${_by(p.createdByName, p.createdAsInterim)}',
            style: theme.textTheme.bodySmall,
          ),
          if (!p.isActive)
            Text(
              _cancelledLine(p),
              style: small?.copyWith(color: theme.colorScheme.error),
            ),
          if (sending)
            Semantics(
              liveRegion: true,
              child: Text(_msgSending, style: theme.textTheme.bodySmall),
            ),
          if (p.isActive && open && _can(Permission.cancelPayment))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OutlinedButton(
                key: Key('payment-cancel-${p.id}'),
                style: _minButton,
                onPressed: book == null || sending
                    ? null
                    : () => unawaited(_cancel(p, book)),
                child: Text(
                  'Annuler le paiement',
                  semanticsLabel: 'Annuler le ${_spoken(p)}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Ferme la question avec [answer] ; un double appui fermerait aussi la page.
void _answer(BuildContext context, [Object? answer]) {
  if (ModalRoute.of(context)?.isCurrent ?? false) {
    Navigator.of(context).pop(answer);
  }
}

/// Demande le motif d'une annulation ; rend le motif rogné, ou `null`.
class _CancelDialog extends StatefulWidget {
  const _CancelDialog({required this.text});

  final String text;

  @override
  State<_CancelDialog> createState() => _CancelDialogState();
}

class _CancelDialogState extends State<_CancelDialog> {
  final _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reason.text.trim();
    if (reason.isEmpty || reason.length > maxCancelReasonLength) {
      setState(
        () => _error = reason.isEmpty
            ? 'Indiquez le motif.'
            : 'Au plus $maxCancelReasonLength caractères.',
      );
      return;
    }
    _answer(context, reason);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Annuler ce paiement ?'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.text),
        const SizedBox(height: 12),
        TextField(
          key: const Key('payment-cancel-reason'),
          controller: _reason,
          maxLength: maxCancelReasonLength,
          minLines: 1,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: 'Motif (obligatoire)',
            errorText: _error,
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
      ],
    ),
    actions: [
      TextButton(
        key: const Key('payment-cancel-no'),
        style: _minButton,
        onPressed: () => _answer(context),
        child: const Text('Garder le paiement'),
      ),
      FilledButton(
        key: const Key('payment-cancel-yes'),
        style: _minButton,
        onPressed: _submit,
        child: const Text('Annuler le paiement'),
      ),
    ],
  );
}

class _AcceptDialog extends StatelessWidget {
  const _AcceptDialog({required this.amount});

  final String amount;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text("Accepter l'excédent ?"),
    content: Text(
      "$amount resteront en avoir pour ce client. Rien n'est remboursé.",
    ),
    actions: [
      TextButton(
        key: const Key('excess-no'),
        style: _minButton,
        onPressed: () => _answer(context, false),
        child: const Text('Ne pas accepter'),
      ),
      FilledButton(
        key: const Key('excess-yes'),
        style: _minButton,
        onPressed: () => _answer(context, true),
        child: const Text("Accepter l'excédent"),
      ),
    ],
  );
}
