import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/debt_repository.dart';
import '../data/loaded.dart';
import '../domain/book.dart';
import '../domain/debt.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/role.dart';
import '../domain/truncate.dart';
import 'debt_form.dart';
import 'debt_payment_form.dart';
import 'offline_notice.dart';
import 'receipt_form.dart';
import 'receipt_offer.dart' show mayIssueReceipt;
import 'server_request.dart';
import 'team_page.dart' show PickDate;
import 'text_dialog.dart' show answerDialog;

const _msgBookGone = 'Ce livre ne vous est plus accessible.';
const _msgBookUnreadable = 'Ce livre ne peut pas être lu pour le moment.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si [me] peut créer, corriger, classer ou annuler une dette.
bool mayManageDebts(Member me, DateTime now) =>
    me.can(Permission.manageDebts, now);

/// Où en est une dette, à lire avec son reste ; [confirmed] : le serveur a tout
/// confirmé. Vide pour une dette sans rien à signaler.
class DebtNotes extends StatelessWidget {
  const DebtNotes(this.view, {required this.confirmed, super.key});

  final DebtView view;
  final bool confirmed;

  @override
  Widget build(BuildContext context) {
    final DebtView(debt: d, state: s) = view;
    final error = TextStyle(color: Theme.of(context).colorScheme.error);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (d.status != DebtStatus.open)
          Text(d.status == DebtStatus.closed ? 'Classée' : 'Annulée'),
        if (!confirmed) const Text('Reste à confirmer'),
        if (s.excessCents > 0)
          Text(
            'Remboursée en trop : ${formatMoney(s.excessCents, d.currency)}',
            style: error,
          )
        else if (confirmed && s.settled)
          const Text('Entièrement remboursée'),
        if (s.otherCurrency > 0)
          Text(
            s.otherCurrency == 1
                ? 'Un remboursement a changé de devise : à examiner.'
                : '${s.otherCurrency} remboursements ont changé de devise : à '
                      'examiner.',
            style: error,
          ),
        if (s.wrongSide > 0)
          Text(
            s.wrongSide == 1
                ? 'Un remboursement a changé de sens : à examiner.'
                : '${s.wrongSide} remboursements ont changé de sens : à '
                      'examiner.',
            style: error,
          ),
      ],
    );
  }
}

/// Fiche d'une dette, suivie en direct : reste dû, remboursements, et ce que le
/// membre peut y faire. Se ferme si le livre [bookId] ne lui est plus ouvert.
class DebtDetailPage extends StatefulWidget {
  const DebtDetailPage({
    required this.bookId,
    required this.debtId,
    required this.member,
    required this.workspaceId,
    required this.cash,
    this.pickDate,
    this.now = DateTime.now,
    super.key,
  });

  final String bookId, debtId;

  /// Fiche à jour : la page est posée hors de l'écran qui l'ouvre.
  final ValueListenable<Member> member;
  final String workspaceId;
  final CashServices cash;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<DebtDetailPage> createState() => _DebtDetailPageState();
}

class _DebtDetailPageState extends State<DebtDetailPage>
    with ServerRequests<DebtDetailPage> {
  late Member _me = widget.member.value;
  StreamSubscription<Object?>? _booksSub, _debtSub, _receiptsSub;

  /// `null` tant que le livre n'est pas arrivé : rien ne se fait sans lui.
  Book? _book;

  /// Suivie aussi par « Rembourser ».
  final _debt = ValueNotifier<Loaded<DebtView?>?>(null);

  /// Reçus des remboursements ; `null` : pas encore lus.
  Loaded<List<Receipt>>? _receipts;
  List<String> _sources = const [];

  /// Une feuille est ouverte : un double appui n'en ouvre pas une seconde.
  bool _opening = false;

  /// La feuille ouverte est « Corriger ».
  bool _editing = false;

  @override
  String get requestKeyPrefix => 'debt';

  @override
  String get requestTarget => 'cette dette';

  @override
  void initState() {
    super.initState();
    widget.member.addListener(_onMember);
    _followBooks();
    _followDebt();
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    for (final sub in [_booksSub, _debtSub, _receiptsSub]) {
      unawaited(sub?.cancel());
    }
    _debt.dispose();
    super.dispose();
  }

  void _onMember() {
    final old = _me;
    setState(() => _me = widget.member.value);
    if (_editing && !mayManageDebts(_me, widget.now())) _closeEdit();
    if (old.uid != _me.uid ||
        old.role != _me.role ||
        !listEquals(old.bookIds, _me.bookIds)) {
      _followBooks();
    }
  }

  void _followBooks() {
    unawaited(_booksSub?.cancel());
    _booksSub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, _me)
        .listen(_onBooks, onError: (Object _) => _close(_msgBookUnreadable));
  }

  void _onBooks(Loaded<List<Book>> books) {
    for (final b in books.value) {
      if (b.id == widget.bookId) {
        setState(() => _book = b);
        return;
      }
    }
    // Absent du cache n'est pas « retiré » : on attend la réponse du serveur.
    final granted =
        _me.role == Role.directeur || _me.bookIds.contains(widget.bookId);
    if (books.fromCache && granted) return;
    _close(granted && books.skipped > 0 ? _msgBookUnreadable : _msgBookGone);
  }

  /// Ferme « Corriger » et ce qui est posé dessus.
  void _closeEdit() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).popUntil((r) => r == route);
    messenger?.showSnackBar(const SnackBar(content: Text(msgDebtFormClosed)));
  }

  /// Ferme la page et tout ce qu'elle a ouvert, une seule fois, en disant
  /// [why].
  void _close(String why) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(SnackBar(content: Text(why)));
  }

  void _followDebt() {
    unawaited(_debtSub?.cancel());
    _debtSub = widget.cash.debts
        .watchOne(widget.workspaceId, widget.bookId, widget.debtId)
        .listen((l) {
          setState(() => _debt.value = l);
          if (l.value case final v?) _followReceipts(v);
        });
  }

  /// Une dette à payer n'a que des sorties : aucun reçu.
  void _followReceipts(DebtView v) {
    if (v.debt.side != DebtSide.receivable) return;
    final ids = [for (final o in v.state.payments) o.id]..sort();
    if (_receiptsSub != null && listEquals(ids, _sources)) return;
    _sources = ids;
    unawaited(_receiptsSub?.cancel());
    _receiptsSub = widget.cash.receipts
        .watchForSources(widget.workspaceId, ids)
        .listen(
          (l) => setState(() => _receipts = l),
          // Rien n'est su : le dépôt contrôlera avant d'émettre.
          onError: (Object _) =>
              setState(() => _receipts ??= const Loaded([], incomplete: true)),
        );
  }

  /// Dernier reçu émis pour [opId], même annulé.
  Receipt? _receiptOf(String opId) {
    Receipt? last;
    for (final r in _receipts?.value ?? const <Receipt>[]) {
      if (r.sourceId == opId && r.issue > (last?.issue ?? 0)) last = r;
    }
    return last;
  }

  // ---------------------------------------------------------------- Gestes

  bool _mayPay(DebtView v) {
    final book = _book;
    return book != null &&
        !book.archived &&
        v.debt.status == DebtStatus.open &&
        !(v.state.complete && v.state.dueCents == 0) &&
        _me.can(Permission.payDebts, widget.now());
  }

  /// Ouvre [show] si rien d'autre ne l'est et si [may] tient toujours : une
  /// période d'intérim peut finir pendant l'affichage.
  Future<void> _open(bool may, Future<void> Function() show) async {
    if (_opening || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!may) {
      setState(() {});
      return;
    }
    _opening = true;
    try {
      await show();
    } finally {
      _opening = false;
    }
  }

  Future<void> _pay(DebtView v) => _open(
    _mayPay(v),
    () => showDebtPaymentForm(
      context,
      current: _debt,
      book: _book!,
      me: _me,
      workspaceId: widget.workspaceId,
      debts: widget.cash.debts,
      rates: widget.cash.rates,
      pickDate: widget.pickDate,
      now: widget.now,
    ),
  );

  Future<void> _edit(Debt d) =>
      _open(mayManageDebts(_me, widget.now()), () async {
        _editing = true;
        try {
          await showDebtForm(
            context,
            me: _me,
            workspaceId: widget.workspaceId,
            book: _book!,
            debts: widget.cash.debts,
            directory: widget.cash.directory,
            existing: d,
            pickDate: widget.pickDate,
            now: widget.now,
          );
        } finally {
          _editing = false;
        }
      });

  Future<void> _issue(Debt d, Operation op) =>
      _open(mayIssueReceipt(_me, widget.bookId, widget.now()), () {
        final receipts = widget.cash.receipts, ws = widget.workspaceId;
        final me = _me, book = _book!;
        final base = draftForEntry(
          op,
          number: '',
          todayMs: dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
        );
        final about = d.description.trim().replaceAll(RegExp(r'\s+'), ' ');
        return showReceiptForm(
          context,
          draft: ReceiptDraft(
            number: '',
            dateMs: base.dateMs,
            payer: d.party,
            purpose: truncate(
              about.isEmpty
                  ? 'Remboursement de dette'
                  : 'Remboursement de dette : $about',
              maxPurposeLength,
            ),
            amountWords: base.amountWords,
          ),
          currency: op.currency,
          amountCents: op.amountCents,
          sourceDateMs: dateToMs(op.date)!,
          suggestNumber: () => receipts.suggestNumber(ws, base.dateMs),
          issue: (draft, {required onIssued}) => receipts.issueForEntry(
            ws,
            me,
            op,
            book: book,
            draft: draft,
            onIssued: onIssued,
          ),
          pickDate: widget.pickDate,
          now: widget.now,
        );
      });

  Future<void> _closeDebt(DebtView v) async {
    final due = v.state.dueCents;
    final confirmed = isDebtConfirmed(_debt.value!);
    if (due > 0 || !confirmed) {
      final yes = await askRequest<bool>(
        _StatusDialog(
          keyName: 'debt-close',
          title: 'Classer cette dette ?',
          text:
              '${due > 0 ? 'Il reste ${formatMoney(due, v.debt.currency)} à '
                        'rembourser. ' : ''}'
              '${confirmed ? '' : 'Ce reste est à confirmer. '}'
              'Une dette classée ne reçoit plus de remboursement ; vous '
              'pourrez la rouvrir.',
          confirm: 'Classer',
        ),
      );
      if (yes != true) return;
    }
    _setStatus(
      v.debt,
      DebtStatus.closed,
      what: 'Demande de classement envoyée',
      done: 'classée',
    );
  }

  Future<void> _voidDebt(Debt d) async {
    final yes = await askRequest<bool>(
      const _StatusDialog(
        keyName: 'debt-void',
        title: 'Annuler cette dette ?',
        text:
            'À faire seulement si elle a été saisie par erreur. L\'annulation '
            'est définitive et s\'inscrit au journal. Il faut une connexion : '
            'le serveur vérifie qu\'il n\'y a aucun remboursement.',
        confirm: 'Annuler la dette',
      ),
    );
    if (yes != true) return;
    _setStatus(
      d,
      DebtStatus.cancelled,
      what: 'Demande d\'annulation envoyée',
      done: 'annulée',
    );
  }

  /// La dette a pu changer pendant la question : sa révision fait foi.
  void _setStatus(
    Debt asked,
    DebtStatus to, {
    required String what,
    required String done,
  }) {
    if (requestPending) return;
    final d = _debt.value?.value?.debt ?? asked;
    sendRequest(
      widget.cash.debts.setStatus(widget.workspaceId, _me, d, to),
      what: what,
      doneText: 'Dette $done.',
      done: done,
      subject: 'La dette',
    );
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Dette')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _content(context),
            ),
          ),
        ),
      ),
    ),
  );

  List<Widget> _content(BuildContext context) {
    final l = _debt.value;
    if (l == null) return const [Center(child: CircularProgressIndicator())];
    final v = l.value;
    if (v == null) {
      return [
        ?requestCard(),
        Text(
          l.incomplete
              ? 'Cette dette n\'a pas pu être lue.'
              : l.fromCache
              ? msgNotReceived
              : 'Cette dette est introuvable.',
          textAlign: TextAlign.center,
        ),
        if (l.incomplete)
          Center(
            child: OutlinedButton(
              key: const Key('debt-retry'),
              style: _minButton,
              onPressed: _followDebt,
              child: const Text('Réessayer'),
            ),
          ),
      ];
    }
    final d = v.debt, s = v.state;
    final text = Theme.of(context).textTheme;
    final confirmed = isDebtConfirmed(l);
    String money(int cents) => formatMoney(cents, d.currency);
    String day(int ms) => formatDay(dateFromMs(ms)!);
    final late = isDebtOverdue(
      d,
      s,
      dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
    );
    return [
      ?requestCard(),
      Text(d.party, style: text.titleLarge),
      Text(
        d.side == DebtSide.receivable
            ? 'À encaisser : on doit cet argent à la radio.'
            : 'À payer : la radio doit cet argent.',
      ),
      const SizedBox(height: 8),
      if (d.status != DebtStatus.cancelled)
        Text('Reste : ${money(s.dueCents)}', style: text.headlineSmall),
      DebtNotes(v, confirmed: confirmed),
      const SizedBox(height: 8),
      Text('Montant de départ : ${money(d.amountCents)}'),
      if (s.paidCents > 0) Text('Déjà remboursé : ${money(s.paidCents)}'),
      Text('Date : ${day(d.dateMs)}'),
      Text(
        d.dueMs == null
            ? 'Sans échéance'
            : 'Échéance : ${day(d.dueMs!)}${late ? ' (en retard)' : ''}',
      ),
      if (d.phone.isNotEmpty) Text('Téléphone : ${d.phone}'),
      if (d.description.isNotEmpty) Text(d.description),
      Text('Livre : ${_book?.name ?? '…'}'),
      Text('Saisie par ${d.createdByName}', style: text.bodySmall),
      const SizedBox(height: 12),
      _actions(v),
      const SizedBox(height: 16),
      Text('Remboursements', style: text.titleMedium),
      ..._payments(v),
    ];
  }

  Widget _actions(DebtView v) {
    final d = v.debt;
    final manages =
        _book != null &&
        d.status != DebtStatus.cancelled &&
        mayManageDebts(_me, widget.now());
    // Une demande en attente changerait la révision sous la suivante.
    final free = !requestPending;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (_mayPay(v))
          FilledButton.icon(
            key: const Key('debt-pay'),
            style: _minButton,
            onPressed: free ? () => _pay(v) : null,
            icon: const Icon(Icons.payments_outlined),
            label: const Text('Rembourser'),
          ),
        if (manages) ...[
          OutlinedButton(
            key: const Key('debt-edit'),
            style: _minButton,
            onPressed: free ? () => _edit(d) : null,
            child: const Text('Corriger'),
          ),
          if (d.status == DebtStatus.open)
            OutlinedButton(
              key: const Key('debt-close'),
              style: _minButton,
              onPressed: free ? () => _closeDebt(v) : null,
              child: const Text('Classer'),
            )
          else
            OutlinedButton(
              key: const Key('debt-reopen'),
              style: _minButton,
              onPressed: free
                  ? () => _setStatus(
                      d,
                      DebtStatus.open,
                      what: 'Demande de réouverture envoyée',
                      done: 'rouverte',
                    )
                  : null,
              child: const Text('Rouvrir'),
            ),
          TextButton(
            key: const Key('debt-void'),
            style: _minButton,
            onPressed: free ? () => _voidDebt(d) : null,
            child: const Text('Annuler la dette'),
          ),
        ],
      ],
    );
  }

  List<Widget> _payments(DebtView v) {
    final list = [...v.state.payments]
      ..sort((a, b) {
        final byDate = b.date.compareTo(a.date);
        return byDate != 0 ? byDate : b.createdAt.compareTo(a.createdAt);
      });
    return [
      // Incomplet, une liste vide n'est pas « aucun ».
      if (!v.state.complete)
        const Text(
          'Des remboursements manquent peut-être : le serveur ne les a pas '
          'tous confirmés.',
        )
      else if (list.isEmpty)
        const Text('Aucun remboursement.'),
      for (final o in list) _payment(v.debt, o),
    ];
  }

  Widget _payment(Debt d, Operation o) {
    final text = Theme.of(context).textTheme;
    final r = d.side == DebtSide.receivable ? _receiptOf(o.id) : null;
    final canIssue =
        d.side == DebtSide.receivable &&
        _book != null &&
        _receipts != null &&
        // Une annulation non confirmée peut encore être refusée.
        (r == null || r.cancelStampedAt != null) &&
        mayIssueReceipt(_me, widget.bookId, widget.now());
    return Card(
      key: Key('debt-payment-${o.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              formatMoney(o.amountCents, o.currency),
              style: text.titleMedium,
            ),
            Text(
              '${formatDay(o.date)} · ${o.createdByName}'
              '${o.createdAsInterim ? ' (intérim)' : ''}',
            ),
            if (o.note.isNotEmpty) Text(o.note, style: text.bodySmall),
            if (r != null)
              Text(
                'Reçu n° ${r.number}'
                '${r.isActive
                    ? ''
                    : r.cancelStampedAt == null
                    ? ' (annulation en attente)'
                    : ' (annulé)'}',
              ),
            if (canIssue)
              TextButton.icon(
                key: Key('debt-receipt-${o.id}'),
                style: _minButton,
                onPressed: () => _issue(d, o),
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('Faire un reçu'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Confirme un changement de statut ; clés `<keyName>-no` et `<keyName>-yes`.
class _StatusDialog extends StatelessWidget {
  const _StatusDialog({
    required this.keyName,
    required this.title,
    required this.text,
    required this.confirm,
  });

  final String keyName, title, text, confirm;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(title),
    content: Text(text),
    actions: [
      TextButton(
        key: Key('$keyName-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Ne rien changer'),
      ),
      FilledButton(
        key: Key('$keyName-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: Text(confirm),
      ),
    ],
  );
}
