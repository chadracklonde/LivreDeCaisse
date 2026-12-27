import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/debt_repository.dart';
import '../data/loaded.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/debt.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart';
import 'debt_detail_page.dart';
import 'debt_payment_form.dart' show isDebtConfirmed;
import 'debts_page.dart' show DebtCard;
import 'documents_page.dart' show StatusBadge, documentTitle;
import 'offline_notice.dart';
import 'settlement_badge.dart';
import 'team_page.dart' show PickDate;

/// Documents lus au plus pour une fiche.
const _documentLimit = 100;

const _msgClosed = 'Cette fiche ne vous est plus accessible.';
const _msgFromDevice = "D'après cet appareil, peut-être incomplet.";
const _msgDocumentsNotLinked =
    'Les documents saisis sans choisir ce client dans la liste '
    "n'apparaissent pas ici.";
const _msgDebtsNotLinked =
    'Les dettes saisies sans choisir ce tiers dans la liste, ou tenues dans un '
    "livre qui ne vous est pas ouvert, n'apparaissent pas ici.";
const _msgLimitReached = 'Les $_documentLimit derniers documents sont montrés.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si la fiche d'un tiers s'ouvre à [me].
bool maySeeParty(Member me, DateTime now) =>
    me.hasAnyBook && me.can(Permission.manageDocuments, now);

/// Fiche d'un tiers du répertoire : coordonnées, documents, dettes des livres du
/// membre, et ce qui reste dû par devise.
///
/// Tout est lu une fois, puis relu au retour d'une facture ou d'une dette, ou
/// par « Actualiser ». Se ferme si le membre perd ses droits ou son dernier
/// livre ; un livre retiré emporte ses dettes aussitôt.
class PartyPage extends StatefulWidget {
  const PartyPage({
    required this.client,
    required this.member,
    required this.workspaceId,
    required this.cash,
    required this.onOpenDocument,
    this.pickDate,
    this.now = DateTime.now,
    super.key,
  });

  final Client client;

  /// Fiche à jour : la page est posée hors de l'écran qui l'ouvre.
  final ValueListenable<Member> member;
  final String workspaceId;
  final CashServices cash;

  /// Ouvre un document ; se termine quand on en revient.
  final Future<void> Function(Document document) onOpenDocument;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<PartyPage> createState() => _PartyPageState();
}

class _PartyPageState extends State<PartyPage> {
  late Member _me = widget.member.value;

  Loaded<List<Document>>? _docs;

  /// Paiements des factures de [_docs] ; `null` : pas lus.
  Loaded<List<Payment>>? _payments;
  bool _docsFailed = false, _paymentsFailed = false;

  StreamSubscription<Object?>? _booksSub;
  Loaded<List<Book>>? _books;
  bool _booksFailed = false;

  /// Livres dont les dettes sont demandées ; `null` avant la liste des livres.
  Set<String>? _bookIds;
  Loaded<List<DebtView>>? _debts;
  bool _debtsFailed = false;

  /// Une relecture est en cours : ce qui est affiché n'est plus sûr.
  bool _readingDocs = false, _readingDebts = false;

  /// Heure de la lecture affichée ; sans objet si rien n'est affiché.
  DateTime? _docsAt, _debtsAt;

  /// Numéro de la dernière lecture : une réponse plus ancienne est ignorée.
  int _docsTurn = 0, _debtsTurn = 0;

  bool get _allowed => maySeeParty(_me, widget.now());

  @override
  void initState() {
    super.initState();
    widget.member.addListener(_onMember);
    if (_allowed) {
      unawaited(_readDocs());
      _followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    unawaited(_booksSub?.cancel());
    super.dispose();
  }

  void _onMember() {
    final old = _me;
    setState(() {
      _me = widget.member.value;
      if (!_allowed) {
        unawaited(_booksSub?.cancel());
        _docsTurn++;
        _docs = null;
        _payments = null;
        _forgetDebts();
        _closeSoon();
      } else if (old.uid != _me.uid ||
          old.role != _me.role ||
          !setEquals(old.bookIds.toSet(), _me.bookIds.toSet())) {
        _forgetDebts();
        _followBooks();
      }
    });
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

  // --------------------------------------------------------------- Lectures

  Future<void> _readDocs() async {
    final turn = ++_docsTurn;
    bool current() => mounted && turn == _docsTurn;
    setState(() {
      _docsFailed = _paymentsFailed = false;
      _readingDocs = true;
    });
    try {
      final docs = await widget.cash.documents.readForClient(
        widget.workspaceId,
        widget.client.id,
        limit: _documentLimit,
      );
      if (!current()) return;
      setState(() => _docs = docs);
    } on Object catch (_) {
      if (!current()) return;
      setState(() {
        _docs = null;
        _payments = null;
        _docsFailed = true;
        _readingDocs = false;
      });
      return;
    }
    Loaded<List<Payment>>? payments;
    try {
      payments = await widget.cash.payments.readForDocs(widget.workspaceId, [
        for (final d in _docs!.value)
          if (_isDue(d)) d.id,
      ]);
    } on Object catch (_) {
      // Rien n'est su des paiements : dit à l'écran.
    }
    if (!current()) return;
    setState(() {
      _payments = payments;
      _paymentsFailed = payments == null;
      _docsAt = widget.now();
      _readingDocs = false;
    });
  }

  /// Facture non annulée : la seule pièce qui doive de l'argent.
  static bool _isDue(Document d) =>
      d.type == DocType.invoice && d.status != DocStatus.cancelled;

  void _followBooks() {
    unawaited(_booksSub?.cancel());
    _books = null;
    _booksFailed = false;
    _booksSub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, _me)
        .listen(
          (l) {
            final ids = {for (final b in l.value) b.id};
            setState(() {
              _books = l;
              _booksFailed = false;
              if (setEquals(ids, _bookIds)) return;
              _forgetDebts();
              _bookIds = ids;
            });
            if (_debts == null && !_readingDebts && !_debtsFailed) {
              unawaited(_readDebts());
            }
          },
          onError: (Object _) => setState(() {
            _booksFailed = true;
            _forgetDebts();
          }),
        );
  }

  void _forgetDebts() {
    _debtsTurn++;
    _bookIds = null;
    _debts = null;
    _debtsFailed = _readingDebts = false;
  }

  Future<void> _readDebts() async {
    final ids = _bookIds;
    if (ids == null) return;
    final turn = ++_debtsTurn;
    setState(() {
      _debtsFailed = false;
      _readingDebts = true;
    });
    Loaded<List<DebtView>>? debts;
    try {
      debts = await widget.cash.debts.readForClient(widget.workspaceId, [
        ...ids,
      ], widget.client.id);
    } on Object catch (_) {
      // Rien n'est su des dettes : dit à l'écran.
    }
    if (!mounted || turn != _debtsTurn) return;
    setState(() {
      _debts = debts;
      _debtsFailed = debts == null;
      _debtsAt = widget.now();
      _readingDebts = false;
    });
  }

  void _retryDebts() {
    if (_booksFailed) {
      setState(_followBooks);
    } else {
      unawaited(_readDebts());
    }
  }

  void _refresh() {
    unawaited(_readDocs());
    _retryDebts();
  }

  // ----------------------------------------------------------------- Gestes

  Future<void> _openDocument(Document d) async {
    // Un double appui n'ouvre pas deux fois le document.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    await widget.onOpenDocument(d);
    if (mounted && _allowed) await _readDocs();
  }

  Future<void> _openDebt(Debt d) async {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DebtDetailPage(
          bookId: d.bookId,
          debtId: d.id,
          member: widget.member,
          workspaceId: widget.workspaceId,
          cash: widget.cash,
          pickDate: widget.pickDate,
          now: widget.now,
        ),
      ),
    );
    if (mounted && _allowed) await _readDebts();
  }

  // --------------------------------------------------------------- Certitude

  static bool _isSure(Loaded<Object?>? l) =>
      l != null && !l.fromCache && !l.incomplete && l.skipped == 0;

  /// Le serveur a confirmé les factures et leurs paiements.
  bool get _paymentsConfirmed =>
      !_readingDocs && !(_docs?.fromCache ?? true) && _isSure(_payments);

  bool _debtConfirmed(DebtView v) => isDebtConfirmed(
    Loaded(v, fromCache: _readingDebts || (_debts?.fromCache ?? true)),
  );

  bool get _limitReached => (_docs?.value.length ?? 0) >= _documentLimit;

  Settlement _settlement(Document d) => settlementOf(d, [
    for (final p in _payments?.value ?? const <Payment>[])
      if (p.docId == d.id) p,
  ]);

  /// Heure de la plus ancienne des lectures affichées ; `null` sans aucune.
  String? get _readAt {
    final times = [if (_docs != null) ?_docsAt, if (_debts != null) ?_debtsAt]
      ..sort();
    if (times.isEmpty) return null;
    final t = times.first.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Lu à ${two(t.hour)}:${two(t.minute)}';
  }

  // -------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Fiche du tiers'),
      actions: [
        IconButton(
          key: const Key('party-refresh'),
          tooltip: 'Actualiser',
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.refresh),
          onPressed: _refresh,
        ),
      ],
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: !_allowed
                ? const []
                : [
                    ..._contact(),
                    if ([
                      _docs,
                      _payments,
                      _debts,
                      _books,
                    ].any((l) => l?.fromCache ?? false))
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(_msgFromDevice),
                      ),
                    if (_readAt case final text?)
                      Text(text, style: Theme.of(context).textTheme.bodySmall),
                    ..._totals(),
                    ..._documentSections(),
                    ..._debtSection(),
                  ],
          ),
        ),
      ),
    ),
  );

  List<Widget> _contact() {
    final c = widget.client;
    return [
      Text(c.name, style: Theme.of(context).textTheme.titleLarge),
      Text(c.kind.labelFr),
      if (c.phone.isNotEmpty) Text(c.phone),
      if (c.address.isNotEmpty) Text(c.address),
      if (c.phone.isEmpty && c.address.isEmpty)
        const Text('Aucune coordonnée enregistrée.'),
    ];
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  static Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(text),
  );

  Widget _error(String text) =>
      Text(text, style: TextStyle(color: Theme.of(context).colorScheme.error));

  static Widget _failure(String text, String key, VoidCallback retry) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _note(text),
      OutlinedButton(
        key: Key(key),
        style: _minButton,
        onPressed: retry,
        child: const Text('Réessayer'),
      ),
    ],
  );

  static const _waiting = Padding(
    padding: EdgeInsets.all(16),
    child: Center(child: CircularProgressIndicator()),
  );

  /// Restes dus par devise, jamais additionnés entre elles. Rien tant qu'une
  /// lecture manque, ni quand des documents plus anciens peuvent manquer.
  List<Widget> _totals() {
    final docs = _docs, debts = _debts;
    if (_limitReached) return const [];
    if (_docsFailed || _paymentsFailed || _debtsFailed || _booksFailed) {
      return [
        _title('Montants dus'),
        const Text("Totaux non calculés : une lecture n'a pas abouti."),
      ];
    }
    if (docs == null || _payments == null || debts == null) return const [];
    final due = {for (final s in DebtSide.values) s: <Currency, int>{}};
    void add(DebtSide side, Currency c, int cents) {
      if (cents > 0) due[side]![c] = (due[side]![c] ?? 0) + cents;
    }

    var sure =
        _isSure(docs) &&
        _paymentsConfirmed &&
        _isSure(debts) &&
        _isSure(_books);
    for (final d in docs.value.where(_isDue)) {
      final s = _settlement(d);
      add(DebtSide.receivable, d.currency, s.remainingCents);
      if (s.mismatched) sure = false;
    }
    for (final v in debts.value) {
      if (v.debt.status != DebtStatus.open) continue;
      add(v.debt.side, v.debt.currency, v.state.dueCents);
      if (!_debtConfirmed(v) || v.state.toReview) sure = false;
    }
    if (due.values.every((m) => m.isEmpty)) {
      return [
        _title('Montants dus'),
        Text(sure ? 'Rien de dû.' : 'Montants dus à confirmer.'),
      ];
    }
    return [
      for (final (side, title, code) in const [
        (DebtSide.receivable, 'Dû par ce tiers', 'in'),
        (DebtSide.payable, 'Dû à ce tiers', 'out'),
      ])
        if (due[side]!.isNotEmpty) ...[
          _title('$title${sure ? '' : ' (à confirmer)'}'),
          for (final c in Currency.values)
            if (due[side]![c] case final cents?)
              Text(
                formatMoney(cents, c),
                key: Key('party-total-$code-${c.code}'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
        ],
    ];
  }

  List<Widget> _documentSections() {
    final docs = _docs;
    if (docs == null) {
      return [
        _title('Documents'),
        if (_docsFailed)
          _failure(
            'Impossible de charger les documents.',
            'party-retry-docs',
            _readDocs,
          )
        else
          _waiting,
      ];
    }
    // Une liste vide n'est « aucune » que si le serveur l'a confirmée.
    String none(String text) => !_isSure(docs) || _readingDocs
        ? msgNotReceived
        : _limitReached
        ? '$text Des documents plus anciens peuvent exister.'
        : text;
    final invoices = [
      for (final d in docs.value)
        if (d.type == DocType.invoice) d,
    ];
    final others = [
      for (final d in docs.value)
        if (d.type != DocType.invoice) d,
    ];
    return [
      const SizedBox(height: 12),
      _note(_msgDocumentsNotLinked),
      if (_limitReached) _note(_msgLimitReached),
      if (docs.skipped > 0)
        _error(
          docs.skipped == 1
              ? '1 document illisible : la liste est incomplète.'
              : '${docs.skipped} documents illisibles : la liste est '
                    'incomplète.',
        ),
      _title('Factures'),
      if (_paymentsFailed)
        _failure(
          'Impossible de charger les paiements.',
          'party-retry-docs',
          _readDocs,
        ),
      if (invoices.isEmpty) _note(none('Aucune facture.')),
      for (final d in invoices) _documentCard(d),
      _title('Pro forma et devis'),
      if (others.isEmpty) _note(none('Aucune facture pro forma ni devis.')),
      for (final d in others) _documentCard(d),
    ];
  }

  Widget _documentCard(Document d) => MergeSemantics(
    child: Card(
      key: Key('party-doc-${d.id}'),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openDocument(d),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                documentTitle(d),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text(
                '${formatDay(dateFromMs(d.dateMs)!)} · Total : '
                '${formatMoney(d.totalCents, d.currency)}',
              ),
              const SizedBox(height: 4),
              if (_isDue(d))
                ..._due(d)
              else
                Align(alignment: Alignment.centerLeft, child: StatusBadge(d)),
            ],
          ),
        ),
      ),
    ),
  );

  /// Règlement d'une facture. Sans paiement connu ni confirmé, « En attente »
  /// serait une supposition.
  List<Widget> _due(Document d) {
    if (_payments == null) return const [Text('Paiements non chargés')];
    final s = _settlement(d);
    final confirmed = _paymentsConfirmed;
    final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
    return [
      Text(
        'Reste : ${formatMoney(s.remainingCents, d.currency)}'
        '${confirmed ? '' : ' (à confirmer)'}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (s.mismatched)
        const Text(
          'À vérifier : paiement imputé dans une autre devise que la facture',
        ),
      if (confirmed || s.creditedCents > 0)
        Align(
          alignment: Alignment.centerLeft,
          child: SettlementBadge(
            s,
            docId: d.id,
            confirmed: confirmed,
            overdue: confirmed && !s.mismatched && isOverdue(d, s, today),
          ),
        )
      else
        const Text('Paiements non confirmés'),
      if (s.overpaidCents > 0)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OverpaidBadge(s, d.currency, docId: d.id),
          ),
        ),
    ];
  }

  List<Widget> _debtSection() {
    final debts = _debts, books = _books;
    if (debts == null) {
      return [
        _title('Dettes et créances'),
        if (_booksFailed || _debtsFailed)
          _failure(
            _booksFailed
                ? 'Impossible de charger les livres.'
                : 'Impossible de charger les dettes.',
            'party-retry-debts',
            _retryDebts,
          )
        else
          _waiting,
      ];
    }
    final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
    final names = {
      for (final b in books?.value ?? const <Book>[]) b.id: b.name,
    };
    return [
      _title('Dettes et créances'),
      _note(_msgDebtsNotLinked),
      if ((books?.skipped ?? 0) > 0)
        _error('Un livre est illisible : ses dettes manquent.'),
      if (debts.skipped > 0)
        _error(
          debts.skipped == 1
              ? '1 dette illisible : la liste est incomplète.'
              : '${debts.skipped} dettes illisibles : la liste est incomplète.',
        ),
      if (debts.value.isEmpty)
        _note(
          _isSure(debts) && _isSure(books) && !_readingDebts
              ? 'Aucune dette dans vos livres.'
              : msgNotReceived,
        ),
      for (final side in DebtSide.values)
        if (debts.value.any((v) => v.debt.side == side)) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              side.labelFr,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          for (final v in debts.value)
            if (v.debt.side == side)
              DebtCard(
                v,
                confirmed: _debtConfirmed(v),
                late:
                    _debtConfirmed(v) && isDebtOverdue(v.debt, v.state, today),
                bookName: names.length > 1 ? names[v.debt.bookId] : null,
                onTap: () => _openDebt(v.debt),
              ),
        ],
    ];
  }
}
