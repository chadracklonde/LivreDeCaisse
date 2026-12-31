import 'package:material_ui/material_ui.dart';

import '../data/operation_repository.dart';
import '../domain/book.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import 'discard_dialog.dart';
import '../domain/permission.dart';
import 'operation_form.dart';
import 'team_page.dart' show PickDate;

const _msgNoRateSet =
    "Fixez d'abord le taux du jour : sans lui, aucun change ne s'enregistre.";
const _msgAskRate =
    "Aucun taux du jour n'est fixé. Demandez au Directeur ou au Chargé des "
    'finances de le fixer.';
const _msgRateError = 'Taux du jour indisponible.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';

/// Écart du taux effectif, en pourcentage du taux du jour, au-delà duquel le
/// formulaire avertit (sans bloquer).
const int _warnPercent = 5;

class _Draft {
  const _Draft({
    required this.from,
    required this.fromCents,
    required this.to,
    required this.toCents,
    required this.rateX100,
    required this.date,
    required this.note,
  });

  final Currency from, to;
  final int fromCents, toCents, rateX100;
  final DateTime date;
  final String note;
}

/// Ouvre le formulaire d'un change USD↔CDF dans [book].
///
/// [currentRate] est le taux du jour : il est figé dans l'opération, et sans
/// lui rien ne s'enregistre. Le formulaire se ferme dès la validation, sans
/// attendre le serveur ; le futur renvoyé se termine à la fermeture.
Future<void> showExchangeForm(
  BuildContext context, {
  required Book book,
  required Member me,
  required String workspaceId,
  required OperationRepository operations,
  required Future<ExchangeRate?> currentRate,
  PickDate? pickDate,
  DateTime Function()? now,
}) async {
  final clock = now ?? DateTime.now;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final draft = await showModalBottomSheet<_Draft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Une saisie ne se perd pas sur un toucher à côté : « Annuler » la ferme.
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _ExchangeForm(
      book: book,
      canSetRate: me.can(Permission.setExchangeRate, clock()),
      currentRate: currentRate,
      pickDate: pickDate,
      now: clock,
    ),
  );
  if (draft == null) return;
  final amounts =
      '${formatMoney(draft.fromCents, draft.from)} → '
      '${formatMoney(draft.toCents, draft.to)}';
  final pending = operations.recordExchange(
    workspaceId,
    me,
    bookId: book.id,
    bookName: book.name,
    from: draft.from,
    fromAmountCents: draft.fromCents,
    to: draft.to,
    toAmountCents: draft.toCents,
    rateX100: draft.rateX100,
    date: draft.date,
    note: draft.note,
    onSent: () => showOperationConfirmation(
      messenger,
      'Change enregistré : $amounts (daté du ${formatDay(draft.date)}).',
    ),
  );
  reportOperationFailure(
    pending,
    messenger,
    label: operationLabel(
      OpKind.change,
      'Change ${draft.from.code} → ${draft.to.code}',
      draft.fromCents,
      draft.from,
      toCurrency: draft.to,
      toAmountCents: draft.toCents,
    ),
    done: 'enregistrée',
  );
}

class _ExchangeForm extends StatefulWidget {
  const _ExchangeForm({
    required this.book,
    required this.canSetRate,
    required this.currentRate,
    required this.pickDate,
    required this.now,
  });

  final Book book;
  final bool canSetRate;
  final Future<ExchangeRate?> currentRate;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_ExchangeForm> createState() => _ExchangeFormState();
}

class _ExchangeFormState extends State<_ExchangeForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  final _fromAmount = TextEditingController();
  final _toAmount = TextEditingController();
  final _note = TextEditingController();

  /// Francs congolais au départ (R19) ; « Inverser » change le sens.
  Currency _from = Currency.cdf;
  Currency get _to => _from == Currency.cdf ? Currency.usd : Currency.cdf;

  late DateTime _date = dayStart(widget.now().toLocal());

  /// Taux du jour : en attente, absent ou en erreur tant que [_rateLoaded] ne
  /// l'a pas rendu.
  int _rateX100 = 0;
  bool _rateLoading = true;
  bool _rateFailed = false;

  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _fromAmount.addListener(_changed);
    _toAmount.addListener(_changed);
    widget.currentRate.then<void>(
      (rate) {
        if (!mounted) return;
        setState(() {
          _rateLoading = false;
          _rateX100 = rate?.rateX100 ?? 0;
        });
      },
      onError: (Object _) {
        if (!mounted) return;
        setState(() {
          _rateLoading = false;
          _rateFailed = true;
        });
      },
    );
  }

  @override
  void dispose() {
    _fromAmount.dispose();
    _toAmount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _hasRate => !_rateLoading && !_rateFailed && _rateX100 > 0;

  /// Montant en dollars et en francs, selon le sens du change.
  ({int? usd, int? cdf}) get _amounts {
    final from = parseAmount(_fromAmount.text, _from);
    final to = parseAmount(_toAmount.text, _to);
    return _from == Currency.usd ? (usd: from, cdf: to) : (usd: to, cdf: from);
  }

  /// Francs pour 1 USD d'après les deux montants saisis, ×100.
  int? get _effectiveRateX100 {
    final a = _amounts;
    final usd = a.usd, cdf = a.cdf;
    if (usd == null || cdf == null) return null;
    return effectiveRateX100(usdCents: usd, cdfCents: cdf);
  }

  void _swap() {
    final from = _fromAmount.text;
    setState(() {
      _from = _to;
      // Chaque montant garde sa devise : on remet les textes à leur place.
      _fromAmount.value = _toAmount.value;
      _toAmount.text = from;
    });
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
      helpText: 'Date du change',
    );
  }

  Future<void> _chooseDate() async {
    final current = _date;
    final pick = widget.pickDate;
    final picked = pick == null
        ? await _pickWithDialog(current)
        : await pick(context, initial: current, help: 'Date du change');
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  void _close([_Draft? draft]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(draft);
  }

  bool get _dirty =>
      [_fromAmount, _toAmount, _note].any((c) => c.text.trim().isNotEmpty);

  void _submit() {
    if (_closing || !_hasRate) return;
    final invalid = _formKey.currentState!.validateGranularly();
    final target = invalid.isNotEmpty
        ? invalid.first.context
        : (_dateError != null ? _dateKey.currentContext : null);
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }
    _close(
      _Draft(
        from: _from,
        fromCents: parseAmount(_fromAmount.text, _from)!,
        to: _to,
        toCents: parseAmount(_toAmount.text, _to)!,
        rateX100: _rateX100,
        date: _date,
        note: _note.text.trim(),
      ),
    );
  }

  String? _validateNote(String? value) =>
      (value ?? '').trim().length > maxOperationNoteLength
      ? 'La note ne peut pas dépasser $maxOperationNoteLength caractères.'
      : null;

  @override
  Widget build(BuildContext context) {
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    // `useSafeArea` de la feuille ne protège pas le bas (barre de gestes).
    return DiscardGuard(
      dirty: () => _dirty,
      child: SafeArea(
        top: false,
        minimum: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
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
                        key: const Key('ex-cancel'),
                        style: minButton,
                        onPressed: _close,
                        child: const Text('Annuler'),
                      ),
                      FilledButton(
                        key: const Key('ex-save'),
                        style: minButton,
                        onPressed: _hasRate ? _submit : null,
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
  }

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final header = <Widget>[
      Text('Change USD ↔ CDF', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(widget.book.name, style: theme.textTheme.bodyMedium),
    ];
    if (_rateLoading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...header,
          const SizedBox(height: 16),
          const Center(child: CircularProgressIndicator()),
        ],
      );
    }
    if (!_hasRate) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...header,
          const SizedBox(height: 16),
          _Note(
            key: const Key('ex-no-rate'),
            _rateFailed
                ? _msgRateError
                : widget.canSetRate
                ? _msgNoRateSet
                : _msgAskRate,
          ),
        ],
      );
    }
    final dayRate = formatMoney(_rateX100, Currency.cdf);
    final effective = _effectiveRateX100;
    final differs =
        effective != null &&
        differsByMoreThan(effective, _rateX100, _warnPercent);
    final dateError = _dateError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...header,
        Text(
          'Taux du jour : 1 ${Currency.usd.symbol} = $dayRate',
          key: const Key('ex-day-rate'),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        _amountField(
          const Key('ex-from-amount'),
          _fromAmount,
          _from,
          'Montant donné (${_from.code})',
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('ex-swap'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
            ),
            onPressed: _swap,
            icon: const Icon(Icons.swap_vert),
            label: const Text('Inverser'),
          ),
        ),
        const SizedBox(height: 4),
        _amountField(
          const Key('ex-to-amount'),
          _toAmount,
          _to,
          'Montant reçu (${_to.code})',
        ),
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            effective == null
                ? 'Taux effectif : saisissez les deux montants.'
                : 'Taux effectif : 1 ${Currency.usd.symbol} = '
                      '${formatMoney(effective, Currency.cdf)}',
            key: const Key('ex-rate'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
        if (differs)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Semantics(
              liveRegion: true,
              child: Row(
                key: const Key('ex-warning'),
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
        const SizedBox(height: 16),
        Wrap(
          key: _dateKey,
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Date', style: theme.textTheme.bodyMedium),
            OutlinedButton.icon(
              key: const Key('ex-date'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: _chooseDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(formatDay(_date)),
            ),
          ],
        ),
        if (dateError != null) _Note(dateError, isError: true),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('ex-note'),
          controller: _note,
          decoration: const InputDecoration(labelText: 'Note (facultative)'),
          maxLength: maxOperationNoteLength,
          minLines: 1,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          validator: _validateNote,
        ),
      ],
    );
  }

  /// La clé `key` est sur l'enveloppe ; le champ est recréé à chaque
  /// changement de devise, ce qui efface une erreur calculée pour l'autre.
  Widget _amountField(
    Key key,
    TextEditingController controller,
    Currency currency,
    String label,
  ) => SizedBox(
    key: key,
    child: TextFormField(
      key: ValueKey(currency),
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        hintText: currency == Currency.usd ? '10' : '28 000',
        suffixText: currency.symbol,
        errorMaxLines: 3,
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.next,
      validator: (v) => amountError(v ?? '', currency),
    ),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key, this.isError = false});

  final String text;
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
