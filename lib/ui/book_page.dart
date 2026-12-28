import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/closure_repository.dart';
import '../data/debt_repository.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart';
import '../data/rate_repository.dart';
import '../data/receipt_repository.dart';
import '../data/transfer_repository.dart';
import '../domain/book.dart';
import '../domain/categories.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/transfer.dart';
import 'cashbook_import_page.dart';
import 'closures_page.dart';
import 'offline_notice.dart';
import 'exchange_form.dart';
import 'move_copy_sheet.dart';
import 'operation_form.dart';
import 'organization_page.dart' show PickImage;
import 'receipt_form.dart';
import 'receipt_offer.dart' show mayIssueReceipt;
import 'shortcuts.dart';
import 'team_page.dart' show PickDate;
import 'text_dialog.dart' show answerDialog;
import 'transfer_form.dart';
import 'transfers_sheet.dart';

const _msgEmpty = 'Aucune opération ce mois-ci.';
const _msgPaymentLinked =
    'Lié à une facture : annulez le paiement depuis la facture.';
const _msgNoMatch = 'Aucune opération ne correspond à la recherche.';
const _msgLoadError = 'Impossible de charger les opérations.';
const _msgNoRate = "Fixez d'abord le taux du jour";
const _msgAskRate =
    "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé des "
    'finances de le fixer.';
const _msgRateError = 'Taux du jour indisponible.';
const _msgReceiptIssued =
    "Un reçu a été émis pour cette entrée. Le Directeur doit d'abord "
    "l'annuler.";
const _msgReceiptCancelPending =
    "L'annulation du reçu de cette entrée n'est pas encore confirmée par le "
    "serveur. L'entrée reste bloquée jusque-là.";
const _msgRepayment =
    "Cette opération est le remboursement d'une dette : son reste dû va "
    'changer.';
const _msgMaybeRepayment =
    'Si cette opération rembourse une dette, son reste dû va changer.';
const _msgArchived = 'Livre archivé : lecture seule.';

/// Attente de [DebtRepository.isRepayment] avant de se passer de la réponse.
const _repaymentCheckLimit = Duration(milliseconds: 500);

const _months = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];

const _weekdays = [
  'Lundi',
  'Mardi',
  'Mercredi',
  'Jeudi',
  'Vendredi',
  'Samedi',
  'Dimanche',
];

String _monthLabel(DateTime m) {
  final name = _months[m.month - 1];
  return '${name[0].toUpperCase()}${name.substring(1)} ${m.year}';
}

String _dayLabel(DateTime d) =>
    '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

/// Montant signé (`+ 1 250,50 $`, `− 250,25 $`) ; zéro reste sans signe.
String signedMoney(int cents, Currency currency) {
  final text = formatMoney(cents.abs(), currency);
  if (cents == 0) return text;
  return '${cents > 0 ? '+' : '−'}\u00a0$text';
}

const _folds = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'œ': 'oe',
  'æ': 'ae',
  '’': "'",
};

/// Texte ramené à une forme comparable : sans casse, accents ni espaces
/// superflus.
String foldForSearch(String text) {
  final out = StringBuffer();
  for (final c in text.toLowerCase().split('')) {
    out.write(_folds[c] ?? c);
  }
  return out
      .toString()
      .replaceAll(RegExp('[\u0300-\u036f]'), '') // accents décomposés
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

String _categoryLabel(String id) {
  for (final c in categories) {
    if (c.id == id) return c.labelFr;
  }
  return 'Catégorie inconnue';
}

/// Opérations d'un livre, mois par mois. À placer dans un `Scaffold`.
class BookPage extends StatefulWidget {
  const BookPage({
    required this.book,
    required this.me,
    required this.workspaceId,
    required this.books,
    required this.operations,
    required this.transfers,
    required this.closures,
    required this.rates,
    required this.receipts,
    required this.debts,
    required this.onOpenReceipt,
    this.newAction,
    this.pickImage,
    this.pickDate,
    this.now = DateTime.now,
    super.key,
  });

  final Book book;
  final Member me;
  final String workspaceId;
  final BookRepository books;
  final OperationRepository operations;
  final TransferRepository transfers;
  final ClosureRepository closures;
  final RateRepository rates;
  final ReceiptRepository receipts;
  final DebtRepository debts;

  /// Ouvre la fiche d'un reçu, par son id.
  final void Function(String receiptId) onOpenReceipt;

  /// Reçoit la saisie d'une entrée, pour le clavier.
  final NewAction? newAction;
  final PickImage? pickImage;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  final _search = TextEditingController();

  /// Premier jour du mois affiché.
  late DateTime _month = _currentMonth;
  late Stream<Loaded<List<Operation>>> _operations;
  late Stream<Loaded<ExchangeRate?>> _rate;
  late Stream<Loaded<List<Transfer>>> _transfers;

  /// Dernier taux reçu, figé dans les opérations d'un transfert ; 0 sans taux.
  int _rateX100 = 0;

  /// Taux des boutons de saisie à l'écran ; 0 s'il n'y en a pas.
  int _buttonRateX100 = 0;

  /// Un formulaire ou une boîte de dialogue est ouvert : un double appui n'en
  /// ouvre pas un second.
  bool _busy = false;

  DateTime get _currentMonth {
    final n = widget.now().toLocal();
    return DateTime(n.year, n.month);
  }

  /// Reçus des entrées du mois affiché ; `null` : pas encore lus.
  StreamSubscription<Loaded<List<Receipt>>>? _receiptsSub;
  Loaded<List<Receipt>>? _receipts;
  List<String> _receiptSources = const [];

  void _subscribeOperations() {
    _operations = widget.operations
        .watchMonthLoaded(
          widget.workspaceId,
          widget.book.id,
          _month.year,
          _month.month,
        )
        .map((l) {
          _followReceipts(l.value);
          return l;
        });
  }

  /// Une entrée d'argent qui n'est ni un paiement ni un transfert.
  static bool _mayHaveReceipt(Operation op) =>
      op.kind == OpKind.entree && op.paymentId == null && op.transferId == null;

  /// Suit les seuls reçus des entrées affichées, et non toute la série.
  void _followReceipts(List<Operation> operations) {
    final ids = [
      for (final op in operations)
        if (_mayHaveReceipt(op)) op.id,
    ]..sort();
    if (_receiptsSub != null && listEquals(ids, _receiptSources)) return;
    // Les entrées déjà suivies gardent ce qu'on en sait jusqu'à la réponse,
    // sans que cela confirme quoi que ce soit.
    final known = _receipts;
    if (known != null) _receipts = Loaded(known.value, fromCache: true);
    _receiptSources = ids;
    unawaited(_receiptsSub?.cancel());
    _receiptsSub = widget.receipts
        .watchForSources(widget.workspaceId, ids)
        .listen(
          (l) {
            if (mounted) setState(() => _receipts = l);
          },
          onError: (Object _) {
            // Rien n'est su : le dépôt contrôlera avant d'émettre ou de changer.
            if (!mounted) return;
            setState(() => _receipts ??= const Loaded([], incomplete: true));
          },
        );
  }

  /// Dernier reçu émis pour l'entrée [opId], même annulé.
  Receipt? _receiptOf(String opId) {
    Receipt? last;
    for (final r in _receipts?.value ?? const <Receipt>[]) {
      if (r.sourceId == opId && r.issue > (last?.issue ?? 0)) last = r;
    }
    return last;
  }

  void _subscribeRate() {
    _rate = widget.rates.watchCurrentLoaded(widget.workspaceId).map((l) {
      _rateX100 = l.value?.rateX100 ?? 0;
      return l;
    });
  }

  void _subscribeTransfers() {
    _transfers = widget.transfers.watchForBook(
      widget.workspaceId,
      widget.book.id,
    );
  }

  @override
  void initState() {
    super.initState();
    widget.newAction?.run = _newEntry;
    _subscribeOperations();
    _subscribeRate();
    _subscribeTransfers();
  }

  @override
  void didUpdateWidget(BookPage old) {
    super.didUpdateWidget(old);
    if (old.newAction != widget.newAction) {
      _releaseNewAction(old.newAction);
      widget.newAction?.run = _newEntry;
    }
    final otherWorkspace = old.workspaceId != widget.workspaceId;
    if (otherWorkspace ||
        old.book.id != widget.book.id ||
        old.operations != widget.operations) {
      _subscribeOperations();
    }
    if (otherWorkspace || old.rates != widget.rates) _subscribeRate();
    if (otherWorkspace ||
        old.book.id != widget.book.id ||
        old.transfers != widget.transfers) {
      _subscribeTransfers();
    }
  }

  @override
  void dispose() {
    _releaseNewAction(widget.newAction);
    unawaited(_receiptsSub?.cancel());
    _search.dispose();
    super.dispose();
  }

  void _releaseNewAction(NewAction? action) {
    if (action?.run == _newEntry) action?.run = null;
  }

  /// Le bouton « Entrée », au clavier : rien si le bouton n'est pas là.
  void _newEntry() {
    if (_buttonRateX100 > 0) {
      unawaited(_record(OpKind.entree, _buttonRateX100));
    }
  }

  bool _may(Permission p) =>
      !widget.book.archived && widget.me.can(p, widget.now());

  void _moveMonth(int by) {
    final target = DateTime(_month.year, _month.month + by);
    if (target.isAfter(_currentMonth)) return;
    setState(() {
      _month = target;
      _subscribeOperations();
    });
  }

  /// Ouvre [show] si rien d'autre n'est ouvert et si le droit [p] tient
  /// toujours (une période d'intérim peut finir pendant l'affichage).
  Future<void> _open(Permission? p, Future<void> Function() show) async {
    if (_busy) return;
    if (p != null && !_may(p)) {
      setState(() {});
      return;
    }
    _busy = true;
    try {
      await show();
    } finally {
      _busy = false;
    }
  }

  Future<void> _record(OpKind kind, int rateX100) => _open(
    Permission.recordCash,
    () => showOperationForm(
      context,
      kind: kind,
      book: widget.book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      operations: widget.operations,
      rateX100: rateX100,
      pickImage: widget.pickImage,
      pickDate: widget.pickDate,
      now: widget.now,
    ),
  );

  Future<void> _exchange(ExchangeRate? rate) => _open(
    Permission.transfers,
    () => showExchangeForm(
      context,
      book: widget.book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      operations: widget.operations,
      currentRate: Future.value(rate),
      pickDate: widget.pickDate,
      now: widget.now,
    ),
  );

  Future<void> _transfer(int rateX100) => _open(
    Permission.transfers,
    () => showTransferForm(
      context,
      from: widget.book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      books: widget.books,
      transfers: widget.transfers,
      rateX100: rateX100,
      pickDate: widget.pickDate,
      now: widget.now,
    ),
  );

  Future<void> _showTransfers() => _open(
    null,
    () => showTransfersSheet(
      context,
      book: widget.book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      transfers: widget.transfers,
      rateX100: _rateX100,
      now: widget.now,
    ),
  );

  Future<void> _showClosures() => _open(
    null,
    () => showClosuresPage(
      context,
      book: widget.book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      books: widget.books,
      closures: widget.closures,
      now: widget.now,
    ),
  );

  Future<void> _importCashbook() => _open(null, () async {
    final bookId = widget.book.id, workspaceId = widget.workspaceId;
    await showCashbookImportPage(
      context,
      // Suivi pendant tout l'import : un droit ou un livre retiré l'arrête.
      current: () =>
          mounted &&
              widget.book.id == bookId &&
              widget.workspaceId == workspaceId
          ? (me: widget.me, book: widget.book)
          : null,
      workspaceId: workspaceId,
      books: widget.books,
      operations: widget.operations,
      closures: widget.closures,
      rates: widget.rates,
      now: widget.now,
    );
  });

  Future<String?> _occurrenceRefusal(Operation op) =>
      widget.operations.occurrenceRefusal(widget.workspaceId, widget.me, op);

  /// Pourquoi le reçu de [op] empêche de la modifier, déplacer ou supprimer, ou
  /// `null`. Sans réponse confirmée du serveur, le dépôt relit d'abord :
  /// « je ne sais pas » n'est pas « aucun reçu ».
  Future<String?> _receiptRefusal(Operation op) async {
    if (!_mayHaveReceipt(op)) return null;
    if (_knownRefusal(op) case final refusal?) return refusal;
    final l = _receipts;
    if (l != null && !l.fromCache && !l.incomplete && l.skipped == 0) {
      return null;
    }
    try {
      final r = await widget.receipts.activeForEntry(widget.workspaceId, op.id);
      // Les reçus suivis ont pu arriver pendant cette lecture.
      return r == null ? _knownRefusal(op) : _msgReceiptIssued;
    } on OperationException catch (e) {
      return e.messageFr;
    }
  }

  /// Ce que disent les reçus suivis. Une annulation que le serveur n'a pas
  /// datée peut encore être refusée : le reçu retient toujours l'entrée.
  String? _knownRefusal(Operation op) {
    final r = _receiptOf(op.id);
    if (r == null || r.cancelStampedAt != null) return null;
    return r.isActive ? _msgReceiptIssued : _msgReceiptCancelPending;
  }

  /// Vrai si [op] est retenue, par son reçu ou parce que son échéance attend le
  /// serveur ; une fenêtre dit alors pourquoi.
  Future<bool> _isHeld(Operation op) async {
    final waiting = await _occurrenceRefusal(op);
    final refusal = waiting ?? await _receiptRefusal(op);
    if (refusal == null) return !mounted;
    if (!mounted) return true;
    final receipt = waiting == null ? _receiptOf(op.id) : null;
    final see = await showDialog<bool>(
      context: context,
      builder: (_) => _HeldDialog(text: refusal, canOpen: receipt != null),
    );
    if (see == true && mounted) widget.onOpenReceipt(receipt!.id);
    return true;
  }

  /// L'avertissement d'une opération qui rembourse une dette. Sans réponse
  /// rapide, il le dit avec « si » : le geste ne doit pas attendre le réseau.
  Future<String?> _repaymentWarning(Operation op) async {
    // Un change, un transfert ou un paiement de facture n'en est jamais un.
    if (op.kind == OpKind.change ||
        op.transferId != null ||
        op.paymentId != null ||
        !maySeeDebts(widget.me, widget.now())) {
      return null;
    }
    try {
      final linked = await widget.debts
          .isRepayment(widget.workspaceId, op.bookId, op.id)
          .timeout(_repaymentCheckLimit);
      return linked ? _msgRepayment : null;
    } catch (_) {
      return _msgMaybeRepayment;
    }
  }

  Future<void> _issueReceipt(Operation op) => _open(null, () async {
    if (!mayIssueReceipt(widget.me, widget.book.id, widget.now())) {
      setState(() {});
      return;
    }
    final receipts = widget.receipts, ws = widget.workspaceId;
    final me = widget.me, book = widget.book;
    final draft = draftForEntry(
      op,
      number: '',
      todayMs: dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
    );
    await showReceiptForm(
      context,
      draft: draft,
      currency: op.currency,
      amountCents: op.amountCents,
      sourceDateMs: dateToMs(op.date)!,
      suggestNumber: () => receipts.suggestNumber(ws, draft.dateMs),
      issue: (d, {required onIssued}) => receipts.issueForEntry(
        ws,
        me,
        op,
        book: book,
        draft: d,
        onIssued: onIssued,
      ),
      pickDate: widget.pickDate,
      now: widget.now,
    );
  });

  Future<void> _edit(Operation op) =>
      _open(Permission.editOrDeleteCash, () async {
        if (await _isHeld(op) || !mounted) return;
        final warning = await _repaymentWarning(op);
        if (!mounted) return;
        await showOperationForm(
          context,
          kind: op.kind,
          existing: op,
          amountWarning: warning,
          book: widget.book,
          me: widget.me,
          workspaceId: widget.workspaceId,
          operations: widget.operations,
          rateX100: op.rateX100,
          pickImage: widget.pickImage,
          pickDate: widget.pickDate,
          now: widget.now,
        );
      });

  Future<void> _moveOrCopy(Operation op) => _open(
    Permission.editOrDeleteCash,
    () async {
      // La copie, sans reçu, reste possible.
      final refusal = await _occurrenceRefusal(op) ?? await _receiptRefusal(op);
      if (!mounted) return;
      final warning = await _repaymentWarning(op);
      if (!mounted) return;
      await showMoveCopySheet(
        context,
        moveRefusal: refusal,
        moveWarning: warning,
        op: op,
        from: widget.book,
        me: widget.me,
        workspaceId: widget.workspaceId,
        books: widget.books,
        operations: widget.operations,
      );
    },
  );

  Future<void> _delete(Operation op) =>
      _open(Permission.editOrDeleteCash, () async {
        if (await _isHeld(op) || !mounted) return;
        final warning = await _repaymentWarning(op);
        if (!mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final repository = widget.operations;
        final workspaceId = widget.workspaceId;
        final me = widget.me;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => _DeleteDialog(op: op, warning: warning),
        );
        if (confirmed != true) return;
        reportOperationFailure(
          repository.delete(workspaceId, me, op),
          messenger,
          label: operationLabel(
            op.kind,
            op.title,
            op.amountCents,
            op.currency,
            toCurrency: op.toCurrency,
            toAmountCents: op.toAmountCents,
          ),
          done: 'supprimée',
        );
      });

  Future<void> _showPhoto(Operation op) => _open(null, () {
    final repository = widget.operations;
    final workspaceId = widget.workspaceId;
    return showDialog<void>(
      context: context,
      builder: (_) => _PhotoViewer(
        title: op.title,
        load: () => repository.loadPhoto(workspaceId, op.bookId, op.id),
      ),
    );
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(
          children: [
            Expanded(
              // Au-dessus de la liste : celle-ci jette ce qui sort de l'écran.
              child: StreamBuilder<Loaded<List<Transfer>>>(
                stream: _transfers,
                builder: (_, transit) => StreamBuilder<Loaded<List<Operation>>>(
                  stream: _operations,
                  builder: (context, snap) => _list(context, snap, transit),
                ),
              ),
            ),
            SafeArea(top: false, child: _actions()),
          ],
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- Saisie

  Widget _actions() {
    _buttonRateX100 = 0;
    if (widget.book.archived) return const _BottomNote(_msgArchived);
    if (!_may(Permission.recordCash)) return const SizedBox.shrink();
    return StreamBuilder<Loaded<ExchangeRate?>>(
      stream: _rate,
      builder: (context, snap) {
        _buttonRateX100 = 0;
        if (snap.connectionState == ConnectionState.waiting) {
          return const SizedBox.shrink();
        }
        if (snap.hasError) return const _BottomNote(_msgRateError);
        final rateX100 = snap.data?.value?.rateX100 ?? 0;
        if (rateX100 <= 0) {
          return _BottomNote(
            snap.data?.fromCache ?? false
                ? '$msgRateNotReceived. En attente du réseau…'
                : _may(Permission.setExchangeRate)
                ? _msgNoRate
                : _msgAskRate,
          );
        }
        _buttonRateX100 = rateX100;
        const style = ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(48, 48)),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: withShortcutHint(
                      'N',
                      FilledButton.icon(
                        key: const Key('add-in'),
                        style: style,
                        onPressed: () => _record(OpKind.entree, rateX100),
                        icon: const Icon(Icons.arrow_downward),
                        label: const Text('Entrée'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      key: const Key('add-out'),
                      style: style,
                      onPressed: () => _record(OpKind.sortie, rateX100),
                      icon: const Icon(Icons.arrow_upward),
                      label: const Text('Sortie'),
                    ),
                  ),
                ],
              ),
              if (_may(Permission.transfers)) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('add-exchange'),
                        style: style,
                        onPressed: () => _exchange(snap.data?.value),
                        icon: const Icon(Icons.currency_exchange),
                        label: const Text('Change'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('add-transfer'),
                        style: style,
                        onPressed: () => _transfer(rateX100),
                        icon: const Icon(Icons.move_up),
                        label: const Text('Transférer'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------------ Liste

  Widget _list(
    BuildContext context,
    AsyncSnapshot<Loaded<List<Operation>>> snap,
    AsyncSnapshot<Loaded<List<Transfer>>> transit,
  ) {
    // Au changement de mois, `snap` porte encore les données du mois quitté :
    // l'attente passe avant tout le reste.
    final waiting = snap.connectionState == ConnectionState.waiting;
    final failed = !waiting && snap.hasError;
    final loaded = waiting || failed ? null : snap.data;
    final fromCache = loaded?.fromCache ?? false;
    // Rien dans le cache ne veut pas dire « aucune opération ».
    final unknown = fromCache && loaded!.value.isEmpty;
    final all = unknown ? null : loaded?.value;

    final Widget? message;
    final entries = <Object>[]; // DateTime (jour) ou Operation
    if (failed) {
      message = _LoadError(onRetry: () => setState(_subscribeOperations));
    } else if (unknown) {
      message = const _Message(msgNotReceived);
    } else if (all == null) {
      message = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      final query = foldForSearch(_search.text);
      DateTime? day;
      for (final op in all) {
        if (!_matches(op, query)) continue;
        final d = dayStart(op.date);
        if (d != day) entries.add(day = d);
        entries.add(op);
      }
      message = entries.isNotEmpty
          ? null
          : _Message(all.isEmpty ? _msgEmpty : _msgNoMatch);
    }

    // Paiements annulés dans le mois affiché, d'après leur contre-écriture ; la
    // recherche n'y change rien. Annulé un autre mois, un paiement garde sa
    // phrase : le savoir coûterait une lecture de plus.
    final cancelledPayments = {
      for (final op in all ?? const <Operation>[])
        if (op.kind == OpKind.sortie) ?op.paymentId,
    };
    final canChange = _may(Permission.editOrDeleteCash);
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: 1 + (message != null ? 1 : entries.length),
      itemBuilder: (context, i) {
        if (i == 0) {
          return _header(
            context,
            all,
            transit,
            fromCache: fromCache,
            skipped: loaded?.skipped ?? 0,
          );
        }
        if (message != null) return message;
        final entry = entries[i - 1];
        if (entry is DateTime) return _DayHeader(entry);
        final op = entry as Operation;
        final receipt = _mayHaveReceipt(op) ? _receiptOf(op.id) : null;
        final canIssue =
            _receipts != null &&
            _mayHaveReceipt(op) &&
            op.status == OpStatus.active &&
            // Une annulation non confirmée peut encore être refusée.
            (receipt == null || receipt.cancelStampedAt != null) &&
            mayIssueReceipt(widget.me, widget.book.id, widget.now());
        return _OperationTile(
          op: op,
          paymentCancelled: cancelledPayments.contains(op.paymentId),
          receipt: receipt,
          onReceipt: receipt == null
              ? null
              : () => widget.onOpenReceipt(receipt.id),
          onIssue: canIssue ? () => unawaited(_issueReceipt(op)) : null,
          onPhoto: op.hasAttachment ? () => _showPhoto(op) : null,
          onEdit: canChange && op.canEdit ? () => _edit(op) : null,
          onMove: canChange && op.canMove ? () => _moveOrCopy(op) : null,
          onDelete: canChange && op.canDelete ? () => _delete(op) : null,
        );
      },
    );
  }

  static bool _matches(Operation op, String query) =>
      query.isEmpty ||
      foldForSearch(op.title).contains(query) ||
      foldForSearch(op.note).contains(query) ||
      foldForSearch(_categoryLabel(op.categoryId)).contains(query);

  Widget _header(
    BuildContext context,
    List<Operation>? all,
    AsyncSnapshot<Loaded<List<Transfer>>> transit, {
    required bool fromCache,
    int skipped = 0,
  }) {
    final theme = Theme.of(context);
    final canClose = widget.me.can(Permission.closingSubmit, widget.now());
    final canImport = mayImportCashbook(widget.me, widget.book);
    const button = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.book.name, style: theme.textTheme.titleLarge),
        Row(
          children: [
            IconButton(
              key: const Key('month-prev'),
              tooltip: 'Mois précédent',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.chevron_left),
              onPressed: () => _moveMonth(-1),
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _monthLabel(_month),
                  key: const Key('month-label'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ),
            IconButton(
              key: const Key('month-next'),
              tooltip: 'Mois suivant',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.chevron_right),
              onPressed: _month.isBefore(_currentMonth)
                  ? () => _moveMonth(1)
                  : null,
            ),
          ],
        ),
        if (fromCache) const OfflineNotice(),
        _BookBalance(book: widget.book),
        _InTransitButton(snap: transit, onPressed: _showTransfers),
        // Sur un livre archivé aussi : il peut y rester une clôture à valider.
        if (canClose || canImport)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                if (canClose)
                  OutlinedButton.icon(
                    key: const Key('closures'),
                    style: button,
                    onPressed: _showClosures,
                    icon: const Icon(Icons.calculate_outlined),
                    label: const Text('Clôtures de caisse'),
                  ),
                if (canImport)
                  OutlinedButton.icon(
                    key: const Key('import-cashbook'),
                    style: button,
                    onPressed: _importCashbook,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Importer'),
                  ),
              ],
            ),
          ),
        if (all != null) _MonthTotal(operations: all, skipped: skipped),
        const SizedBox(height: 8),
        TextField(
          key: const Key('op-search'),
          controller: _search,
          decoration: const InputDecoration(
            labelText: 'Rechercher',
            hintText: 'Titre, note ou catégorie',
            prefixIcon: Icon(Icons.search),
          ),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Solde actuel du livre, toutes opérations comprises, par devise.
class _BookBalance extends StatelessWidget {
  const _BookBalance({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: double.infinity,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Solde du livre', style: theme.textTheme.titleSmall),
              for (final c in Currency.values)
                Text(
                  formatMoney(book.balanceIn(c), c),
                  key: Key('balance-${c.name}'),
                  style: theme.textTheme.titleLarge,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// « En transit (2) » : ouvre les transferts en attente du livre. Absent s'il
/// n'y en a aucun ; sans nombre si la liste n'a pas pu être lue ou reçue.
class _InTransitButton extends StatelessWidget {
  const _InTransitButton({required this.snap, required this.onPressed});

  final AsyncSnapshot<Loaded<List<Transfer>>> snap;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final loaded = snap.data;
    final String label;
    if (snap.hasError) {
      label = 'En transit : liste indisponible';
    } else if (loaded == null ||
        snap.connectionState == ConnectionState.waiting) {
      return const SizedBox.shrink();
    } else {
      final n = loaded.value.length;
      final partial = loaded.skipped > 0 || loaded.incomplete;
      // Rien dans le cache ne veut pas dire « aucun transfert ».
      final unknown = loaded.fromCache;
      if (n == 0 && !partial && !unknown) return const SizedBox.shrink();
      label = n == 0 && !partial
          ? 'En transit : en attente du réseau…'
          : partial
          ? 'En transit ($n, liste partielle)'
          : 'En transit ($n)';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: OutlinedButton.icon(
        key: const Key('in-transit'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(64, 48)),
        ),
        onPressed: onPressed,
        icon: const Icon(Icons.local_shipping_outlined),
        label: Text(label),
      ),
    );
  }
}

/// Total du mois entier (la recherche ne le change pas), par devise.
class _MonthTotal extends StatelessWidget {
  const _MonthTotal({required this.operations, this.skipped = 0});

  final List<Operation> operations;

  /// Opérations illisibles ignorées : le total est alors incomplet.
  final int skipped;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: double.infinity,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                skipped > 0 ? 'Total du mois (total partiel)' : 'Total du mois',
                style: theme.textTheme.titleSmall,
              ),
              if (skipped > 0)
                Text(
                  skipped == 1
                      ? '1 opération illisible — total incomplet'
                      : '$skipped opérations illisibles — total incomplet',
                  key: const Key('skipped-notice'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              for (final c in Currency.values)
                Text(
                  signedMoney(
                    operations.fold(0, (sum, op) => sum + op.effectCents(c)),
                    c,
                  ),
                  key: Key('total-${c.name}'),
                  style: theme.textTheme.titleLarge,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dit pourquoi une opération est retenue ; rend vrai pour ouvrir son reçu.
class _HeldDialog extends StatelessWidget {
  const _HeldDialog({required this.text, required this.canOpen});

  final String text;
  final bool canOpen;

  @override
  Widget build(BuildContext context) {
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
      key: const Key('op-held-dialog'),
      scrollable: true,
      title: const Text('Modification impossible'),
      content: Text(text),
      actions: [
        if (canOpen)
          TextButton(
            key: const Key('op-held-receipt'),
            style: minButton,
            onPressed: () => answerDialog(context, true),
            child: const Text('Voir le reçu'),
          ),
        FilledButton(
          key: const Key('op-held-close'),
          style: minButton,
          onPressed: () => answerDialog(context),
          child: const Text('Fermer'),
        ),
      ],
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader(this.day);

  final DateTime day;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Semantics(
      header: true,
      child: Text(
        _dayLabel(day),
        style: Theme.of(context).textTheme.labelLarge,
      ),
    ),
  );
}

class _OperationTile extends StatelessWidget {
  _OperationTile({
    required this.op,
    required this.paymentCancelled,
    required this.receipt,
    required this.onReceipt,
    required this.onIssue,
    required this.onPhoto,
    required this.onEdit,
    required this.onMove,
    required this.onDelete,
  }) : super(key: Key('op-${op.id}'));

  final Operation op;

  /// Le paiement lié est déjà annulé : il n'y a plus rien à annuler.
  final bool paymentCancelled;

  /// Dernier reçu de l'entrée, même annulé.
  final Receipt? receipt;
  final VoidCallback? onReceipt, onIssue, onPhoto, onEdit, onMove, onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final deleted = op.status == OpStatus.deleted;
    final (icon, kindLabel, kindColor) = switch (op.kind) {
      OpKind.entree => (
        Icons.arrow_downward,
        'Entrée',
        theme.brightness == Brightness.dark
            ? const Color(0xFF81C784)
            : const Color(0xFF1B5E20),
      ),
      OpKind.sortie => (Icons.arrow_upward, 'Sortie', scheme.error),
      OpKind.change => (Icons.swap_horiz, 'Change', scheme.onSurface),
    };
    final color = deleted ? scheme.onSurfaceVariant : kindColor;
    final to = op.toCurrency;
    final amount = [
      signedMoney(
        op.kind == OpKind.entree ? op.amountCents : -op.amountCents,
        op.currency,
      ),
      if (to != null) signedMoney(op.toAmountCents ?? 0, to),
    ].join(' → ');
    final strike = deleted ? TextDecoration.lineThrough : null;
    final edit = onEdit, move = onMove, delete = onDelete;
    final r = receipt, see = onReceipt, issue = onIssue;
    // Un seul des deux est là tant que le reçu est actif.
    final seeKey = issue == null ? 'op-receipt' : 'op-receipt-cancelled';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(
          children: [
            Icon(icon, color: color, semanticLabel: kindLabel),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      op.title,
                      style: theme.textTheme.titleMedium!.copyWith(
                        decoration: strike,
                      ),
                    ),
                    Text(
                      amount,
                      key: Key('amount-${op.id}'),
                      style: theme.textTheme.titleMedium!.copyWith(
                        color: color,
                        decoration: strike,
                      ),
                    ),
                    Text(
                      '${_categoryLabel(op.categoryId)} · ${op.createdByName}'
                      '${op.createdAsInterim ? ' (intérim)' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (op.note.isNotEmpty)
                      Text(op.note, style: theme.textTheme.bodySmall),
                    // Ni sur la contre-écriture, ni sur un paiement déjà annulé.
                    if (op.paymentId != null &&
                        op.kind == OpKind.entree &&
                        !paymentCancelled)
                      Text(_msgPaymentLinked, style: theme.textTheme.bodySmall),
                    if (r != null)
                      Text(
                        'Reçu n° ${r.number}'
                        '${r.isActive
                            ? ''
                            : r.cancelStampedAt == null
                            ? ' (annulation en attente)'
                            : ' (annulé)'}',
                        style: theme.textTheme.bodySmall,
                      ),
                    if (deleted)
                      Text(
                        'Supprimée, non comptée',
                        style: theme.textTheme.bodySmall!.copyWith(
                          color: scheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (onPhoto != null)
              IconButton(
                key: Key('photo-${op.id}'),
                tooltip: 'Voir la pièce jointe de ${op.title}',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: const Icon(Icons.attach_file),
                onPressed: onPhoto,
              ),
            if ([edit, move, delete, see, issue].nonNulls.isNotEmpty)
              SizedBox(
                key: Key('menu-${op.id}'),
                width: 48,
                height: 48,
                child: PopupMenuButton<VoidCallback>(
                  tooltip: 'Actions pour ${op.title}',
                  onSelected: (action) => action(),
                  itemBuilder: (_) => [
                    if (issue != null)
                      PopupMenuItem(
                        key: Key('op-receipt-${op.id}'),
                        value: issue,
                        child: const Text('Émettre un reçu'),
                      ),
                    if (see != null)
                      PopupMenuItem(
                        key: Key('$seeKey-${op.id}'),
                        value: see,
                        child: Text(
                          issue == null
                              ? 'Voir le reçu'
                              : 'Voir le reçu annulé',
                        ),
                      ),
                    if (edit != null)
                      PopupMenuItem(value: edit, child: const Text('Modifier')),
                    if (move != null)
                      PopupMenuItem(
                        value: move,
                        child: const Text('Déplacer ou copier'),
                      ),
                    if (delete != null)
                      PopupMenuItem(
                        value: delete,
                        child: const Text('Supprimer'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyLarge,
    ),
  );
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const _Message(_msgLoadError),
      OutlinedButton(
        key: const Key('retry'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(64, 48)),
        ),
        onPressed: onRetry,
        child: const Text('Réessayer'),
      ),
    ],
  );
}

/// Phrase affichée à la place des boutons de saisie.
class _BottomNote extends StatelessWidget {
  const _BottomNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.titleSmall,
    ),
  );
}

class _DeleteDialog extends StatefulWidget {
  const _DeleteDialog({required this.op, required this.warning});

  final Operation op;

  /// Conséquence à dire avant de confirmer.
  final String? warning;

  @override
  State<_DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<_DeleteDialog> {
  /// Un second appui fermerait aussi la page.
  bool _closing = false;

  void _close(bool confirmed) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(confirmed);
  }

  @override
  Widget build(BuildContext context) {
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    final op = widget.op;
    return AlertDialog(
      scrollable: true,
      title: const Text("Supprimer l'opération ?"),
      content: Text(
        '« ${op.title} » (${op.amountText}) ne '
        'comptera plus dans le solde du livre. Cette action est définitive.'
        '${widget.warning == null ? '' : '\n\n${widget.warning}'}',
      ),
      actions: [
        TextButton(
          key: const Key('delete-cancel'),
          style: minButton,
          onPressed: () => _close(false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('delete-confirm'),
          style: minButton,
          onPressed: () => _close(true),
          child: const Text('Supprimer'),
        ),
      ],
    );
  }
}

/// Pièce jointe en plein écran, avec zoom.
class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.title, required this.load});

  final String title;
  final Future<Uint8List?> Function() load;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late Future<Uint8List?> _photo = widget.load();
  bool _closing = false;

  void _retry() {
    setState(() {
      _photo = widget.load();
    });
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  key: const Key('photo-close'),
                  tooltip: 'Fermer la photo',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  icon: const Icon(Icons.close),
                  onPressed: _close,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            Expanded(
              child: FutureBuilder<Uint8List?>(
                future: _photo,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snap.hasError) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const _Message('Impossible de charger la photo.'),
                          OutlinedButton(
                            key: const Key('photo-retry'),
                            style: const ButtonStyle(
                              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                            ),
                            onPressed: _retry,
                            child: const Text('Réessayer'),
                          ),
                        ],
                      ),
                    );
                  }
                  final bytes = snap.data;
                  if (bytes == null) {
                    return const Center(child: _Message('Photo introuvable.'));
                  }
                  return InteractiveViewer(
                    maxScale: 5,
                    child: SizedBox.expand(
                      child: Image.memory(
                        bytes,
                        key: const Key('photo-view'),
                        fit: BoxFit.contain,
                        semanticLabel: 'Pièce jointe de ${widget.title}',
                        errorBuilder: (_, _, _) => const Center(
                          child: _Message('Cette image est illisible.'),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
