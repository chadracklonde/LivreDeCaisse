import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../data/debt_repository.dart';
import '../data/loaded.dart';
import '../data/rate_repository.dart';
import '../domain/book.dart';
import '../domain/categories.dart';
import '../domain/debt.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import 'debt_form.dart' show handOver;
import 'offline_notice.dart' show msgRateNotReceived;
import 'operation_form.dart';
import 'discard_dialog.dart';
import 'receipt_form.dart' show ReceiptSheet;
import 'team_page.dart' show PickDate;
import 'text_dialog.dart' show answerDialog;

const _msgUnconfirmed =
    'Reste à confirmer : il est calculé d\'après cet appareil, un autre '
    'remboursement a pu être enregistré. Saisissez le montant.';
const _msgReview =
    'Le reste affiché n\'en tient pas compte : vérifiez, puis saisissez le '
    'montant.';
const _msgNotTwice =
    'Si cet argent est déjà noté dans le livre, ne le saisissez pas à nouveau '
    'ici : il serait compté deux fois.';
const _msgSettled = 'Cette dette est déjà entièrement remboursée.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';
const _msgNoRateSet =
    'Fixez d\'abord le taux du jour : sans lui, aucun remboursement ne '
    's\'enregistre.';
const _msgAskRate =
    'Aucun taux du jour n\'est fixé. Demandez au Directeur ou au Chargé des '
    'finances de le fixer.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si le serveur a confirmé la dette et tous ses remboursements.
bool isDebtConfirmed(Loaded<DebtView?> l) =>
    !l.fromCache && !l.incomplete && (l.value?.state.complete ?? false);

/// Ouvre « Rembourser » pour la dette suivie par [current], déjà arrivée, par
/// une opération de [book]. La feuille se ferme quand le remboursement est en
/// file et remis à Firestore.
///
/// Le reste dû n'est proposé que confirmé, et sans remboursement à examiner :
/// faux, il serait validé sans être lu.
/// Un remboursement n'a pas de photo.
Future<void> showDebtPaymentForm(
  BuildContext context, {
  required ValueListenable<Loaded<DebtView?>?> current,
  required Book book,
  required Member me,
  required String workspaceId,
  required DebtRepository debts,
  required RateRepository rates,
  PickDate? pickDate,
  DateTime Function() now = DateTime.now,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _DebtPaymentForm(
      current: current,
      book: book,
      canSetRate: me.can(Permission.setExchangeRate, now()),
      rate: () => rates.watchCurrentLoaded(workspaceId),
      save: (d) {
        final what =
            'Remboursement de '
            '${formatMoney(d.amountCents, d.view.debt.currency)}';
        return handOver(
          (onSent) => debts.pay(
            workspaceId,
            me,
            d.view,
            book: book,
            amountCents: d.amountCents,
            rateX100: d.rateX100,
            date: d.date,
            categoryId: d.categoryId,
            note: d.note,
            onSent: onSent,
          ),
          messenger: messenger,
          label: '$what — ${d.view.debt.party}',
          confirmed: '$what enregistré dans « ${book.name} ».',
          queued: '$what gardé sur cet appareil, en attente d\'envoi.',
          done: 'enregistrée',
        );
      },
      pickDate: pickDate,
      now: now,
    ),
  );
}

typedef _Draft = ({
  DebtView view,
  int amountCents,
  int rateX100,
  DateTime date,
  String categoryId,
  String note,
});

class _DebtPaymentForm extends StatefulWidget {
  const _DebtPaymentForm({
    required this.current,
    required this.book,
    required this.canSetRate,
    required this.rate,
    required this.save,
    required this.pickDate,
    required this.now,
  });

  final ValueListenable<Loaded<DebtView?>?> current;
  final Book book;
  final bool canSetRate;
  final Stream<Loaded<ExchangeRate?>> Function() rate;

  /// Rend le motif du refus, ou `null` une fois le remboursement parti.
  final Future<String?> Function(_Draft) save;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_DebtPaymentForm> createState() => _DebtPaymentFormState();
}

class _DebtPaymentFormState extends State<_DebtPaymentForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late final StreamSubscription<Object?> _rateSub;
  Loaded<ExchangeRate?>? _rate;
  bool _rateFailed = false;

  /// Dernier état connu : une lecture perdue ne vide pas la feuille.
  late DebtView _view = widget.current.value!.value!;
  late bool _confirmed = isDebtConfirmed(widget.current.value!);
  String _category = 'autre';
  late DateTime _date = dayStart(widget.now().toLocal());

  bool _amountTyped = false, _asking = false, _busy = false;
  String? _error;

  Debt get _debt => _view.debt;
  int get _due => _view.state.dueCents;
  int get _rateX100 => _rate?.value?.rateX100 ?? 0;

  @override
  void initState() {
    super.initState();
    _propose();
    widget.current.addListener(_onDebt);
    _rateSub = widget.rate().listen(
      (l) => setState(() => _rate = l),
      onError: (Object _) => setState(() => _rateFailed = true),
    );
  }

  @override
  void dispose() {
    widget.current.removeListener(_onDebt);
    unawaited(_rateSub.cancel());
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _onDebt() {
    // Pendant l'envoi, le remboursement lui-même change le reste.
    if (_busy) return;
    final l = widget.current.value;
    setState(() {
      if (l?.value case final view?) _view = view;
      _confirmed = l != null && isDebtConfirmed(l);
      _propose();
    });
  }

  /// Un montant proposé, jamais relu, s'efface si le reste n'est plus confirmé
  /// ou devient à examiner.
  void _propose() {
    if (_amountTyped) return;
    final sure = _confirmed && !_view.state.toReview;
    _amount.text = sure && _due > 0 ? plainAmount(_due) : '';
  }

  /// Le plafond n'est sûr que confirmé ; sinon, [_submit] pose la question.
  String? _validateAmount(String? value) {
    if (amountError(value ?? '', _debt.currency) case final error?) {
      return error;
    }
    if (!_confirmed || parseAmount(value!, _debt.currency)! <= _due) {
      return null;
    }
    return _due == 0
        ? _msgSettled
        : 'Il ne reste que ${formatMoney(_due, _debt.currency)} à rembourser.';
  }

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  String? get _dateError => _date.isAfter(_tomorrow) ? _msgDateTooLate : null;

  Future<void> _chooseDate() async {
    const help = 'Date du remboursement';
    final initial = _date, pick = widget.pickDate, last = _tomorrow;
    final picked = pick != null
        ? await pick(context, initial: initial, help: help)
        : await showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: DateTime.utc(2000),
            lastDate: initial.isAfter(last) ? initial : last,
            helpText: help,
          );
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  bool _valid() {
    final invalid = _formKey.currentState!.validateGranularly();
    final target = invalid.isNotEmpty
        ? invalid.first.context
        : (_dateError != null ? _dateKey.currentContext : null);
    if (target == null) return true;
    unawaited(
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 200),
      ),
    );
    return false;
  }

  Future<void> _submit() async {
    if (_busy || _asking || _rateX100 <= 0 || !_valid()) return;
    final amount = parseAmount(_amount.text, _debt.currency)!;
    // Le reste peut changer pendant la question : on redemande alors.
    int? asked;
    while (!_confirmed && amount > _due && asked != _due) {
      asked = _due;
      _asking = true;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (_) => _OverDialog(
          amount: formatMoney(amount, _debt.currency),
          due: formatMoney(_due, _debt.currency),
        ),
      );
      _asking = false;
      if (accepted != true || !mounted) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    }
    if (asked != null && !_valid()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.save((
      // Dépassement accepté sur un reste non confirmé : sans plafond.
      view: asked != null && !_confirmed ? _unconfirmed(_view) : _view,
      amountCents: amount,
      rateX100: _rateX100,
      date: _date,
      categoryId: _category,
      note: _note.text.trim(),
    ));
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
    _onDebt();
  }

  static DebtView _unconfirmed(DebtView v) =>
      DebtView(v.debt, debtStateOf(v.debt, v.state.payments, complete: false));

  void _cancel() {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    Navigator.of(context).pop();
  }

  /// Retour et Échap : la question d'abord si une saisie serait perdue.
  Future<void> _back() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final dirty = _amountTyped || _note.text.trim().isNotEmpty;
    if (dirty && !await confirmDiscard(context)) return;
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
      Navigator.of(context).pop();
    }
  }

  /// Pourquoi le taux du jour manque ; `null` : réponse attendue.
  String? get _noRateReason {
    final rate = _rate;
    if (rate == null) return _rateFailed ? 'Taux du jour indisponible.' : null;
    if (rate.fromCache) return msgRateNotReceived;
    return widget.canSetRate ? _msgNoRateSet : _msgAskRate;
  }

  Widget _alert(ThemeData theme, String text, {Key? key}) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(
      liveRegion: true,
      child: Text(
        text,
        key: key,
        style: TextStyle(color: theme.colorScheme.error),
      ),
    ),
  );

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final currency = _debt.currency;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _debt.side == DebtSide.receivable
                ? 'Encaisser un remboursement'
                : 'Payer un remboursement',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(_debt.party),
          Text('Livre : ${widget.book.name}'),
          Text(
            _confirmed
                ? 'Reste dû : ${formatMoney(_due, currency)}'
                : 'Reste connu sur cet appareil : '
                      '${formatMoney(_due, currency)}',
          ),
          if (!_confirmed)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(_msgUnconfirmed, key: Key('repay-unconfirmed')),
            ),
          if (_view.state.toReview)
            _alert(
              theme,
              [..._view.state.reviewNotesFr, _msgReview].join(' '),
              key: const Key('repay-review'),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(_msgNotTwice),
          ),
          if (_rateX100 <= 0)
            switch (_noRateReason) {
              final reason? => _alert(theme, reason),
              null => const Center(child: CircularProgressIndicator()),
            },
          const SizedBox(height: 8),
          SizedBox(
            key: const Key('repay-amount'),
            child: TextFormField(
              controller: _amount,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: 'Montant',
                suffixText: currency.symbol,
                errorMaxLines: 3,
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.next,
              validator: _validateAmount,
              onChanged: (_) => setState(() {
                _amountTyped = true;
                _error = null;
              }),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            key: const Key('repay-category'),
            child: DropdownButtonFormField<String>(
              initialValue: _category,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Catégorie'),
              items: [
                for (final c in categories)
                  DropdownMenuItem(
                    value: c.id,
                    child: Text(c.labelFr, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy ? null : (id) => _category = id ?? _category,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('repay-date'),
            style: _minButton,
            onPressed: _busy ? null : _chooseDate,
            icon: const Icon(Icons.calendar_today),
            label: Text('Date : ${formatDay(_date)}', key: _dateKey),
          ),
          if (_dateError case final text?) _alert(theme, text),
          const SizedBox(height: 8),
          TextFormField(
            key: const Key('repay-note'),
            controller: _note,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: 'Note (facultative)'),
            maxLength: maxOperationNoteLength,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            validator: (v) => (v ?? '').trim().length > maxOperationNoteLength
                ? 'Au plus $maxOperationNoteLength caractères.'
                : null,
          ),
          if (_error case final error?)
            _alert(theme, error, key: const Key('repay-error')),
          if (_busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // `_back` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_back());
    },
    child: ReceiptSheet(
      body: _body(context),
      actions: [
        TextButton(
          key: const Key('repay-cancel'),
          style: _minButton,
          onPressed: _busy ? null : _cancel,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('repay-save'),
          style: _minButton,
          onPressed: _busy || _rateX100 <= 0 ? null : _submit,
          child: const Text('Enregistrer'),
        ),
      ],
    ),
  );
}

/// Demande avant d'enregistrer plus que le reste connu, non confirmé.
class _OverDialog extends StatelessWidget {
  const _OverDialog({required this.amount, required this.due});

  final String amount, due;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Plus que le reste connu'),
    content: Text(
      'Vous enregistrez $amount, mais d\'après cet appareil il ne reste que '
      '$due. Le reste n\'est pas confirmé par le serveur : la dette pourrait '
      'être remboursée en trop.',
    ),
    actions: [
      TextButton(
        key: const Key('repay-over-fix'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Corriger'),
      ),
      FilledButton(
        key: const Key('repay-over-save'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: const Text('Enregistrer quand même'),
      ),
    ],
  );
}
