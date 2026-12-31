import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/payment_repository.dart';
import '../data/rate_repository.dart';
import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import 'discard_dialog.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart';
import 'offline_notice.dart';
import 'operation_form.dart';
import 'team_page.dart' show PickDate;

const _msgNoBook = 'Aucun livre ne vous est ouvert pour encaisser.';
const _msgBooksError = 'Impossible de charger les livres. Réessayez.';
const _msgUnconfirmed =
    "Paiements non confirmés : le reste à payer est calculé d'après cet "
    'appareil, et la facture peut avoir changé.';
const _msgChooseBook = 'Choisissez le livre.';
const _msgTooSmall = 'Ce montant est trop petit pour cette facture.';

// Textes de `exchange_form.dart`, où ils sont privés ; le premier parle ici de
// paiement.
const _msgNoRateSet =
    "Fixez d'abord le taux du jour : sans lui, aucun paiement ne "
    "s'enregistre.";
const _msgAskRate =
    "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé des "
    'finances de le fixer.';
const _msgRateError = 'Taux du jour indisponible.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

class _Draft {
  const _Draft({
    required this.book,
    required this.method,
    required this.currency,
    required this.amountCents,
    required this.creditCents,
    required this.rateX100,
    required this.date,
    required this.payer,
    required this.note,
  });

  final Book book;
  final PaymentMethod method;
  final Currency currency;
  final int amountCents, creditCents, rateX100;
  final DateTime date;
  final String payer, note;
}

/// Ouvre la feuille « Encaisser » de [invoice], dont [settlement] est le
/// règlement à l'ouverture.
///
/// [whenConfirmed] est donné si ce règlement n'est pas confirmé par le serveur
/// (hors ligne…) : la feuille le dit et ne propose aucun montant tant qu'il n'a
/// pas rendu le règlement confirmé, qu'elle reprend alors une fois pour toutes.
/// Il doit rester dans la devise de [invoice].
///
/// Le taux du jour est figé dans le paiement : sans lui, rien ne s'enregistre.
/// La feuille se ferme dès la validation, sans attendre le serveur ; le futur
/// renvoyé se termine à la fermeture. [onRecorded] reçoit le paiement dès qu'il
/// est en file et remis à Firestore, même hors ligne.
Future<void> showPaymentForm(
  BuildContext context, {
  required Document invoice,
  required Settlement settlement,
  Future<Settlement>? whenConfirmed,
  required Member me,
  required String workspaceId,
  required PaymentRepository payments,
  required BookRepository books,
  required RateRepository rates,
  void Function(Payment payment, Book book)? onRecorded,
  PickDate? pickDate,
  DateTime Function() now = DateTime.now,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final draft = await showModalBottomSheet<_Draft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Une saisie ne se perd pas sur un toucher à côté : « Annuler » la ferme.
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _PaymentForm(
      invoice: invoice,
      settlement: settlement,
      whenConfirmed: whenConfirmed,
      canSetRate: me.can(Permission.setExchangeRate, now()),
      books: () => books.watchBooksLoaded(workspaceId, me),
      rate: () => rates.watchCurrentLoaded(workspaceId),
      pickDate: pickDate,
      now: now,
    ),
  );
  if (draft == null) return;
  final amount = formatMoney(draft.amountCents, draft.currency);
  final pending = payments.record(
    workspaceId,
    me,
    invoice: invoice,
    book: draft.book,
    method: draft.method,
    currency: draft.currency,
    amountCents: draft.amountCents,
    creditCents: draft.creditCents,
    rateX100: draft.rateX100,
    date: draft.date,
    payer: draft.payer,
    note: draft.note,
    onSent: () => showOperationConfirmation(
      messenger,
      'Paiement de $amount enregistré dans « ${draft.book.name} ».',
    ),
    onRecorded: (p) => onRecorded?.call(p, draft.book),
  );
  reportOperationFailure(
    pending,
    messenger,
    label: 'Paiement de $amount sur la facture ${invoice.number}',
    done: 'enregistrée',
  );
}

class _PaymentForm extends StatefulWidget {
  const _PaymentForm({
    required this.invoice,
    required this.settlement,
    required this.whenConfirmed,
    required this.canSetRate,
    required this.books,
    required this.rate,
    required this.pickDate,
    required this.now,
  });

  final Document invoice;
  final Settlement settlement;
  final Future<Settlement>? whenConfirmed;
  final bool canSetRate;
  final Stream<Loaded<List<Book>>> Function() books;
  final Stream<Loaded<ExchangeRate?>> Function() rate;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_PaymentForm> createState() => _PaymentFormState();
}

class _PaymentFormState extends State<_PaymentForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  final _amount = TextEditingController();
  final _credit = TextEditingController();
  late final _payer = TextEditingController(text: widget.invoice.clientName);
  final _note = TextEditingController();

  late final StreamSubscription<Object?> _booksSub, _rateSub;

  /// Dernière réponse ; une erreur ne compte que si rien n'est arrivé avant.
  Loaded<List<Book>>? _books;
  Loaded<ExchangeRate?>? _rate;
  bool _booksFailed = false, _rateFailed = false;

  late Settlement _settlement = widget.settlement;
  late bool _confirmed = widget.whenConfirmed == null;

  /// Livre choisi par la personne ; voir [_bookId].
  String? _pickedId;

  /// Premier livre préchoisi parce qu'il était seul.
  String? _firstSoleId;

  /// Livre affiché par la liste déroulante au dernier contrôle, même refusé.
  String? _shownId;
  PaymentMethod _method = PaymentMethod.cash;
  late Currency _currency = _invoiceCurrency;
  late DateTime _date = dayStart(widget.now().toLocal());

  /// Vrai quand la personne a saisi elle-même le montant ou l'imputation : ils
  /// ne sont plus recalculés.
  bool _amountTyped = false, _creditTyped = false;

  /// La question du trop-perçu est à l'écran.
  bool _asking = false;
  bool _closing = false;

  Currency get _invoiceCurrency => widget.invoice.currency;
  bool get _converted => _currency != _invoiceCurrency;
  int get _rateX100 => _rate?.value?.rateX100 ?? 0;
  bool get _hasRate => _rateX100 > 0;

  List<Book> get _choices => [
    for (final b in _books?.value ?? const <Book>[])
      if (!b.archived) b,
  ];

  /// Vrai si aucun livre ne manque à coup sûr : ni attendu, ni illisible.
  bool get _booksComplete => !_books!.incomplete && _books!.skipped == 0;

  /// Le livre choisi ; tant que rien n'a été choisi, le seul livre ouvert.
  ///
  /// Un livre choisi qui disparaît (archivé, accès retiré) n'est jamais
  /// remplacé : l'argent irait dans un livre que personne n'a désigné. Une
  /// liste du cache suffit pour préchoisir : sinon il faudrait choisir à chaque
  /// saisie hors ligne, et un second livre reçu ensuite annule ce choix. Un
  /// autre livre devenu seul à son tour n'est pas préchoisi : la personne a vu
  /// le premier, et ne remarquerait pas l'échange.
  String? get _bookId {
    final choices = _choices, picked = _pickedId;
    if (picked != null) {
      return choices.any((b) => b.id == picked) ? picked : null;
    }
    final sole = _soleId;
    return sole == _firstSoleId ? sole : null;
  }

  String? get _soleId =>
      _choices.length == 1 && _booksComplete ? _choices.single.id : null;

  bool get _ready => _hasRate && _choices.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _recompute();
    widget.whenConfirmed?.then((settlement) {
      if (!mounted) return;
      setState(() {
        _settlement = settlement;
        _confirmed = true;
        _recompute();
      });
    });
    _booksSub = widget.books().listen(
      (l) => setState(() {
        _books = l;
        _firstSoleId ??= _soleId;
      }),
      onError: (Object _) => setState(() => _booksFailed = true),
    );
    _rateSub = widget.rate().listen(
      (l) => setState(() {
        final before = _rateX100;
        _rate = l;
        // Le flux répète le même taux quand le serveur confirme le cache.
        if (_rateX100 != before) _recompute();
      }),
      onError: (Object _) => setState(() => _rateFailed = true),
    );
  }

  @override
  void dispose() {
    _booksSub.cancel();
    _rateSub.cancel();
    _amount.dispose();
    _credit.dispose();
    _payer.dispose();
    _note.dispose();
    super.dispose();
  }

  /// Montant retiré de la facture d'après le taux du jour ; `null` si le
  /// montant saisi est invalide, 0 s'il est trop petit.
  int? get _computedCredit {
    final amount = parseAmount(_amount.text, _currency);
    return amount == null
        ? null
        : creditFor(
            amount,
            paid: _currency,
            invoice: _invoiceCurrency,
            rateX100: _rateX100,
            remainingCents: _settlement.remainingCents,
          );
  }

  /// Propose de nouveau ce qui n'a pas été saisi à la main.
  void _recompute() {
    if (_converted && !_hasRate) return;
    if (!_amountTyped) {
      // Un reste peut-être faux n'est pas proposé : il serait validé sans être
      // lu.
      _amount.text = _confirmed
          ? _proposal(
              suggestedAmountCents(
                _settlement.remainingCents,
                invoice: _invoiceCurrency,
                paid: _currency,
                rateX100: _rateX100,
              ),
            )
          : '';
    }
    if (_converted && !_creditTyped) {
      _credit.text = _proposal(_computedCredit ?? 0);
    }
  }

  static String _proposal(int cents) => cents < 1 ? '' : plainAmount(cents);

  void _selectCurrency(Currency currency) {
    if (currency == _currency) return;
    setState(() {
      _currency = currency;
      _creditTyped = false;
      // Seul un changement de devise propose de nouveau un montant effacé : un
      // taux reçu pendant la frappe ne remplit pas le champ.
      if (_amount.text.trim().isEmpty) _amountTyped = false;
      _recompute();
    });
  }

  /// Francs pour 1 USD d'après les deux montants saisis, ×100.
  int? get _effectiveRateX100 {
    final amount = parseAmount(_amount.text, _currency);
    final credit = parseAmount(_credit.text, _invoiceCurrency);
    if (amount == null || credit == null) return null;
    return _currency == Currency.usd
        ? effectiveRateX100(usdCents: amount, cdfCents: credit)
        : effectiveRateX100(usdCents: credit, cdfCents: amount);
  }

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  String? get _dateError => _date.isAfter(_tomorrow) ? _msgDateTooLate : null;

  Future<DateTime?> _pickWithDialog(DateTime initial) {
    final oldest = DateTime.utc(2000);
    final tomorrow = _tomorrow;
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: initial.isBefore(oldest) ? initial : oldest,
      lastDate: initial.isAfter(tomorrow) ? initial : tomorrow,
      helpText: 'Date du paiement',
    );
  }

  Future<void> _chooseDate() async {
    final current = _date;
    final pick = widget.pickDate;
    final picked = pick == null
        ? await _pickWithDialog(current)
        : await pick(context, initial: current, help: 'Date du paiement');
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  void _close([_Draft? draft]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(draft);
  }

  bool get _dirty =>
      _amountTyped ||
      _creditTyped ||
      _note.text.trim().isNotEmpty ||
      _payer.text != widget.invoice.clientName;

  Future<void> _submit() async {
    if (_closing || _asking || !_ready) return;
    final invalid = _formKey.currentState!.validateGranularly();
    final shown = _shownId;
    if (shown != null && !_isChoice(shown)) {
      // Une liste de livres vient d'arriver : l'image suivante recrée la liste
      // déroulante, sans son message.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _formKey.currentState?.validateGranularly();
      });
    }
    final target = invalid.isNotEmpty
        ? invalid.first.context
        : (_dateError != null ? _dateKey.currentContext : null);
    if (target != null) {
      unawaited(
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 200),
        ),
      );
      return;
    }
    final amount = parseAmount(_amount.text, _currency)!;
    final draft = _Draft(
      // Celui que la personne voit, et que le contrôle vient d'accepter.
      book: _choices.firstWhere((b) => b.id == shown),
      method: _method,
      currency: _currency,
      amountCents: amount,
      creditCents: _converted
          ? parseAmount(_credit.text, _invoiceCurrency)!
          : amount,
      rateX100: _rateX100,
      date: _date,
      payer: _payer.text.trim(),
      note: _note.text.trim(),
    );
    int excessNow() =>
        _settlement.creditedCents + draft.creditCents - _settlement.totalCents;
    // La confirmation des paiements peut arriver pendant la question : on
    // redemande tant que la réponse porte sur un autre montant.
    int? asked;
    for (var e = excessNow(); e > 0 && e != asked; e = excessNow()) {
      asked = e;
      _asking = true;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (_) => _ExcessDialog(excess: formatMoney(e, _invoiceCurrency)),
      );
      _asking = false;
      // La feuille a pu être fermée entre-temps (fin de session).
      if (accepted != true || !mounted) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    }
    _close(draft);
  }

  bool _isChoice(String? id) => _choices.any((b) => b.id == id);

  /// [id] est le livre affiché : il a pu quitter la liste depuis.
  String? _validateBook(String? id) {
    _shownId = id;
    return _isChoice(id) ? null : _msgChooseBook;
  }

  String? _validateAmount(String? value) =>
      amountError(value ?? '', _currency) ??
      (_computedCredit == 0 ? _msgTooSmall : null);

  /// Muet tant que le montant lui-même est refusé : une erreur à la fois.
  String? _validateCredit(String? value) =>
      _validateAmount(_amount.text) == null
      ? amountError(value ?? '', _invoiceCurrency)
      : null;

  @override
  Widget build(BuildContext context) => DiscardGuard(
    dirty: () => _dirty,
    child: SafeArea(
      // `useSafeArea` de la feuille ne protège pas le bas (barre de gestes).
      top: false,
      minimum: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Form(key: _formKey, child: _body(context)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      key: const Key('pay-cancel'),
                      style: _minButton,
                      onPressed: _close,
                      child: const Text('Annuler'),
                    ),
                    FilledButton(
                      key: const Key('pay-save'),
                      style: _minButton,
                      onPressed: _ready ? _submit : null,
                      child: const Text('Enregistrer'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// Pourquoi aucun livre n'est proposé ; `null` : réponse attendue.
  String? get _noBookReason {
    final books = _books;
    if (books == null) return _booksFailed ? _msgBooksError : null;
    if (books.failed.isNotEmpty) return _msgBooksError;
    return books.fromCache || books.incomplete ? msgNotReceived : _msgNoBook;
  }

  /// Pourquoi le taux du jour manque ; `null` : réponse attendue.
  String? get _noRateReason {
    final rate = _rate;
    if (rate == null) return _rateFailed ? _msgRateError : null;
    if (rate.fromCache) return msgRateNotReceived;
    return widget.canSetRate ? _msgNoRateSet : _msgAskRate;
  }

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final choices = _choices;
    final reasons = [
      if (choices.isEmpty) _noBookReason,
      if (!_hasRate) _noRateReason,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Encaisser la facture ${widget.invoice.number}',
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text(
          'Reste à payer : '
          '${formatMoney(_settlement.remainingCents, _invoiceCurrency)}',
          key: const Key('pay-remaining'),
          style: theme.textTheme.bodyMedium,
        ),
        if (!_confirmed)
          const _Note(_msgUnconfirmed, textKey: Key('pay-unconfirmed')),
        const SizedBox(height: 16),
        if (reasons.isEmpty)
          ..._fields(theme, choices)
        else ...[
          for (final reason in reasons.nonNulls) _Note(reason),
          if (reasons.contains(null))
            const Center(child: CircularProgressIndicator()),
        ],
      ],
    );
  }

  List<Widget> _fields(ThemeData theme, List<Book> choices) {
    final dateError = _dateError;
    return [
      SizedBox(
        key: const Key('pay-book'),
        child: DropdownButtonFormField<String>(
          // Recréé quand la liste change : un livre retiré ou archivé pendant
          // la saisie n'est plus choisi.
          key: ValueKey((choices.map((b) => b.id).join('/'), _booksComplete)),
          initialValue: _bookId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Livre qui reçoit l\'argent',
            errorMaxLines: 3,
          ),
          items: [
            for (final b in choices)
              DropdownMenuItem(
                value: b.id,
                child: Text(b.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) => _pickedId = id,
          validator: _validateBook,
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Devise', style: theme.textTheme.bodyMedium),
          for (final c in Currency.values)
            SizedBox(
              key: Key('pay-currency-${c.name}'),
              height: 48,
              child: Center(
                widthFactor: 1,
                child: ChoiceChip(
                  label: Text('${c.code} (${c.symbol})'),
                  selected: _currency == c,
                  onSelected: (_) => _selectCurrency(c),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      _amountField(
        const Key('pay-amount'),
        _amount,
        _currency,
        'Montant reçu (${_currency.code})',
        validator: _validateAmount,
        onChanged: (_) => setState(() {
          _amountTyped = true;
          if (!_creditTyped && _converted) {
            _credit.text = _proposal(_computedCredit ?? 0);
          }
        }),
      ),
      if (_converted) ..._conversion(theme),
      const SizedBox(height: 12),
      SizedBox(
        key: const Key('pay-method'),
        child: DropdownButtonFormField<PaymentMethod>(
          initialValue: _method,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Mode de paiement'),
          items: [
            for (final m in PaymentMethod.values)
              DropdownMenuItem(
                value: m,
                child: Text(m.labelFr, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (m) => _method = m ?? _method,
        ),
      ),
      const SizedBox(height: 12),
      TextFormField(
        key: const Key('pay-payer'),
        controller: _payer,
        decoration: const InputDecoration(labelText: 'Payeur (facultatif)'),
        maxLength: maxPayerLength,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        validator: (v) => (v ?? '').trim().length > maxPayerLength
            ? 'Le nom du payeur ne peut pas dépasser $maxPayerLength '
                  'caractères.'
            : null,
      ),
      const SizedBox(height: 8),
      Wrap(
        key: _dateKey,
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Date', style: theme.textTheme.bodyMedium),
          OutlinedButton.icon(
            key: const Key('pay-date'),
            style: _minButton,
            onPressed: _chooseDate,
            icon: const Icon(Icons.calendar_today),
            label: Text(formatDay(_date)),
          ),
        ],
      ),
      if (dateError != null) _Note(dateError, isError: true),
      const SizedBox(height: 8),
      TextFormField(
        key: const Key('pay-note'),
        controller: _note,
        decoration: const InputDecoration(labelText: 'Note (facultative)'),
        maxLength: maxPaymentNoteLength,
        minLines: 1,
        maxLines: 3,
        textCapitalization: TextCapitalization.sentences,
        validator: (v) => (v ?? '').trim().length > maxPaymentNoteLength
            ? 'La note ne peut pas dépasser $maxPaymentNoteLength caractères.'
            : null,
      ),
    ];
  }

  /// Montant imputé à la facture et taux effectif, quand la devise reçue n'est
  /// pas celle de la facture.
  List<Widget> _conversion(ThemeData theme) {
    final dayRate = formatMoney(_rateX100, Currency.cdf);
    final effective = _effectiveRateX100;
    final differs =
        effective != null &&
        differsByMoreThan(effective, _rateX100, rateWarnPercent);
    return [
      const SizedBox(height: 12),
      _amountField(
        const Key('pay-credit'),
        _credit,
        _invoiceCurrency,
        'Retiré de la facture (${_invoiceCurrency.code})',
        validator: _validateCredit,
        onChanged: (_) => setState(() => _creditTyped = true),
      ),
      const SizedBox(height: 12),
      Text(
        'Taux du jour : 1 ${Currency.usd.symbol} = $dayRate',
        key: const Key('pay-day-rate'),
        style: theme.textTheme.bodySmall,
      ),
      Semantics(
        liveRegion: true,
        child: Text(
          effective == null
              ? 'Taux effectif : saisissez les deux montants.'
              : 'Taux effectif : 1 ${Currency.usd.symbol} = '
                    '${formatMoney(effective, Currency.cdf)}',
          key: const Key('pay-rate'),
          style: theme.textTheme.bodyMedium,
        ),
      ),
      if (differs)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Semantics(
            liveRegion: true,
            child: Row(
              key: const Key('pay-warning'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.warning_amber,
                  size: 20,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Taux différent du taux du jour ($dayRate)',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  /// La clé `key` est sur l'enveloppe ; le champ est recréé à chaque
  /// changement de devise, ce qui efface une erreur calculée pour l'autre.
  Widget _amountField(
    Key key,
    TextEditingController controller,
    Currency currency,
    String label, {
    required FormFieldValidator<String> validator,
    required ValueChanged<String> onChanged,
  }) => SizedBox(
    key: key,
    child: TextFormField(
      key: ValueKey(currency),
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        suffixText: currency.symbol,
        errorMaxLines: 3,
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.next,
      validator: validator,
      onChanged: onChanged,
    ),
  );
}

/// Demande avant d'enregistrer un paiement qui dépasse le reste ; [excess] est
/// l'excédent total de la facture après ce paiement.
class _ExcessDialog extends StatelessWidget {
  const _ExcessDialog({required this.excess});

  final String excess;

  @override
  Widget build(BuildContext context) {
    void answer(bool accepted) {
      // Un double appui fermerait aussi la feuille.
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop(accepted);
      }
    }

    return AlertDialog(
      scrollable: true,
      content: Text(
        'Payé en trop de $excess : le Directeur ou le Chargé des finances '
        "devra l'examiner.",
      ),
      actions: [
        TextButton(
          key: const Key('pay-excess-fix'),
          style: _minButton,
          onPressed: () => answer(false),
          child: const Text('Corriger'),
        ),
        FilledButton(
          key: const Key('pay-excess-save'),
          style: _minButton,
          onPressed: () => answer(true),
          child: const Text('Enregistrer quand même'),
        ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.isError = false, this.textKey});

  final String text;
  final Key? textKey;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          key: textKey,
          style: isError
              ? theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                )
              : theme.textTheme.bodyMedium,
        ),
      ),
    );
  }
}
