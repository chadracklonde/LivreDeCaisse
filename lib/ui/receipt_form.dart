import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../domain/amount_words.dart';
import '../domain/member.dart' show dateFromMs;
import '../domain/document_math.dart' show maxNumberLength;
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/payment.dart' show maxPayerLength;
import '../domain/receipt.dart';
import 'discard_dialog.dart';
import 'operation_form.dart';
import 'team_page.dart' show PickDate;

const _msgDateTooLate = 'La date ne peut pas dépasser demain.';
const _msgSearching = 'Recherche du dernier numéro…';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Émet un reçu ; `onIssued` reçoit son id quand il est en file et remis à
/// Firestore.
typedef IssueReceipt = Future<String> Function(
  ReceiptDraft draft, {
  required void Function(String id) onIssued,
});

/// Lance [issue] et se termine dès que le reçu est en file et remis à
/// Firestore, avec son id, ou dès qu'il est refusé avant cela, avec le motif.
/// D'ici là, l'écran reste ouvert et n'annonce rien.
///
/// La suite passe par [messenger] : « émis » si le serveur répond aussitôt,
/// sinon « en attente d'envoi », et un refus, même tardif.
Future<({String? id, String? error})> issueReceipt(
  IssueReceipt issue,
  ReceiptDraft draft, {
  required ScaffoldMessengerState? messenger,
}) async {
  const done = 'émis', subject = 'Le reçu';
  final handed = Completer<({String? id, String? error})>();
  void complete({String? id, String? error}) {
    if (!handed.isCompleted) handed.complete((id: id, error: error));
  }

  final pending = issue(draft, onIssued: (id) => complete(id: id));
  unawaited(
    pending.then<void>(
      (id) => complete(id: id),
      onError: (Object e) => complete(
        error: operationErrorMessage(e, done: done, subject: subject),
      ),
    ),
  );
  final result = await handed.future;
  if (result.id != null) {
    final label = 'Reçu n° ${draft.number.trim()}';
    confirmWhenAcknowledged(
      pending,
      messenger,
      confirmed: '$label émis.',
      queued:
          '$label gardé sur cet appareil, en attente d\'envoi. Il ne sera '
          'définitif que lorsque le serveur l\'aura reçu.',
    );
    reportOperationFailure(
      pending,
      messenger,
      label: label,
      done: done,
      subject: subject,
    );
  }
  return result;
}

/// Avis si [number] porte une autre année que celle du reçu, ou `null`.
String? numberYearHint(String number, int dateMs) {
  final written = yearOfNumber(number), year = dateFromMs(dateMs)!.year;
  return written == null || written == year
      ? null
      : 'Ce numéro porte l\'année $written, mais le reçu est daté de $year. '
            'Vérifiez-le.';
}

/// Avis de [numberYearHint], à placer sous le champ du numéro.
class NumberYearHint extends StatelessWidget {
  const NumberYearHint({required this.number, required this.dateMs, super.key});

  final String number;
  final int dateMs;

  @override
  Widget build(BuildContext context) {
    final text = numberYearHint(number, dateMs);
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          key: const Key('receipt-year-hint'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
    );
  }
}

/// Attente de la mise en file.
class ReceiptBusy extends StatelessWidget {
  const ReceiptBusy({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: const Column(
      key: Key('receipt-busy'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(),
        SizedBox(height: 8),
        Text('Préparation du reçu…'),
      ],
    ),
  );
}

/// Ouvre le formulaire d'un reçu, rempli avec [draft]. Rend l'id du reçu une
/// fois en file, ou `null` si l'utilisateur renonce.
///
/// L'argent ([currency], [amountCents]) et sa date viennent de la source et ne
/// se changent pas. [suggestNumber] cherche le numéro à proposer si [draft]
/// n'en a pas ; il n'écrase jamais une saisie.
Future<String?> showReceiptForm(
  BuildContext context, {
  required ReceiptDraft draft,
  required Currency currency,
  required int amountCents,
  required int sourceDateMs,
  required IssueReceipt issue,
  Future<String?> Function()? suggestNumber,
  PickDate? pickDate,
  DateTime Function() now = DateTime.now,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Une saisie ne se perd pas sur un toucher à côté : « Annuler » la ferme.
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _ReceiptForm(
      draft: draft,
      currency: currency,
      amountCents: amountCents,
      sourceDateMs: sourceDateMs,
      issue: (d) => issueReceipt(issue, d, messenger: messenger),
      suggestNumber: suggestNumber,
      pickDate: pickDate,
      now: now,
    ),
  );
}

enum _Field { number, payer, purpose, words, date }

class _ReceiptForm extends StatefulWidget {
  const _ReceiptForm({
    required this.draft,
    required this.currency,
    required this.amountCents,
    required this.sourceDateMs,
    required this.issue,
    required this.suggestNumber,
    required this.pickDate,
    required this.now,
  });

  final ReceiptDraft draft;
  final Currency currency;
  final int amountCents, sourceDateMs;
  final Future<({String? id, String? error})> Function(ReceiptDraft) issue;
  final Future<String?> Function()? suggestNumber;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_ReceiptForm> createState() => _ReceiptFormState();
}

class _ReceiptFormState extends State<_ReceiptForm> {
  late final _controllers = {
    _Field.number: TextEditingController(text: widget.draft.number),
    _Field.payer: TextEditingController(text: widget.draft.payer),
    _Field.purpose: TextEditingController(text: widget.draft.purpose),
    _Field.words: TextEditingController(text: widget.draft.amountWords),
  };
  final _keys = {for (final f in _Field.values) f: GlobalKey()};
  final _wordsFocus = FocusNode();
  late int _dateMs = widget.draft.dateMs;

  /// Le numéro à proposer est encore cherché.
  bool _searching = false;
  bool _noSeries = false, _numberTyped = false;
  bool _busy = false;

  /// Numéro proposé, sans saisie : celui de la série une fois trouvé.
  late String _proposed = widget.draft.number;
  (_Field, String)? _problem;
  String? _error;

  @override
  void initState() {
    super.initState();
    _wordsFocus.addListener(() {
      if (!_wordsFocus.hasFocus) _restoreWords();
    });
    final search = widget.suggestNumber;
    if (_text(_Field.number).isEmpty) {
      if (search == null) {
        _noSeries = true;
      } else {
        _searching = true;
        unawaited(_search(search));
      }
    }
  }

  Future<void> _search(Future<String?> Function() search) async {
    String? found;
    try {
      found = await search();
    } on Object {
      found = null;
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _noSeries = found == null;
      if (found != null && !_numberTyped) {
        _controllers[_Field.number]!.text = _proposed = found;
      }
    });
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _wordsFocus.dispose();
    super.dispose();
  }

  String _text(_Field f) => _controllers[f]!.text.trim();

  bool get _dirty {
    final d = widget.draft;
    return _dateMs != d.dateMs ||
        _text(_Field.number) != _proposed.trim() ||
        _text(_Field.payer) != d.payer.trim() ||
        _text(_Field.purpose) != d.purpose.trim() ||
        _text(_Field.words) != d.amountWords.trim();
  }

  /// « Annuler » ou retour : une saisie ne se perd pas sans question.
  Future<void> _leave() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (_dirty && !await confirmDiscard(context)) return;
    if (mounted) Navigator.of(context).pop();
  }

  /// Un champ vidé reprend la somme calculée.
  void _restoreWords() {
    if (_text(_Field.words).isEmpty) {
      _controllers[_Field.words]!.text = amountWordsLine(
        widget.amountCents,
        widget.currency,
      );
    }
  }

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  /// Premier champ à corriger, dans l'ordre de [receiptProblem].
  (_Field, String)? _check(ReceiptDraft d) {
    final text = receiptProblem(d, sourceDateMs: widget.sourceDateMs);
    if (text == null) {
      return dateFromMs(d.dateMs)!.isAfter(_tomorrow)
          ? (_Field.date, _msgDateTooLate)
          : null;
    }
    for (final (field, value, max) in [
      (_Field.number, d.number, maxNumberLength),
      (_Field.payer, d.payer, maxPayerLength),
      (_Field.purpose, d.purpose, maxPurposeLength),
      (_Field.words, d.amountWords, maxAmountWordsLength),
    ]) {
      if (value.isEmpty ||
          value.length > max ||
          field == _Field.number && !isOfficialNumber(value)) {
        return (field, text);
      }
    }
    return (_Field.date, text);
  }

  Future<void> _submit() async {
    if (_busy) return;
    _restoreWords();
    final draft = ReceiptDraft(
      number: _text(_Field.number),
      dateMs: _dateMs,
      payer: _text(_Field.payer),
      purpose: _text(_Field.purpose),
      amountWords: _text(_Field.words),
    );
    final problem = _check(draft);
    setState(() {
      _problem = problem;
      _error = null;
      _busy = problem == null;
    });
    if (problem != null) {
      if (_keys[problem.$1]!.currentContext case final target?) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 200),
          ),
        );
      }
      return;
    }
    final result = await widget.issue(draft);
    if (!mounted) return;
    if (result.id != null) {
      Navigator.of(context).pop(result.id);
      return;
    }
    setState(() {
      _busy = false;
      _error = result.error;
    });
  }

  Future<void> _chooseDate() async {
    final initial = dateFromMs(_dateMs)!, pick = widget.pickDate;
    const help = 'Date du reçu';
    final first = dateFromMs(widget.sourceDateMs)!, last = _tomorrow;
    final picked = pick != null
        ? await pick(context, initial: initial, help: help)
        : await showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: initial.isBefore(first) ? initial : first,
            lastDate: initial.isAfter(last) ? initial : last,
            helpText: help,
          );
    if (picked == null || !mounted) return;
    setState(() {
      _dateMs = dayStart(picked).millisecondsSinceEpoch;
      _clear(_Field.date);
    });
  }

  void _clear(_Field field) {
    if (_problem?.$1 == field) _problem = null;
    _error = null;
  }

  Widget _input(
    _Field field,
    String key,
    String label, {
    int lines = 1,
    String? helper,
    FocusNode? focus,
  }) => Padding(
    key: _keys[field],
    padding: const EdgeInsets.only(top: 16),
    child: TextField(
      key: Key(key),
      controller: _controllers[field],
      focusNode: focus,
      enabled: !_busy,
      minLines: 1,
      maxLines: lines,
      textCapitalization: field == _Field.number
          ? TextCapitalization.none
          : TextCapitalization.sentences,
      decoration: InputDecoration(
        labelText: label,
        hintText: field == _Field.number
            ? officialNumberExample(_dateMs)
            : null,
        helperText: helper,
        helperMaxLines: 4,
        errorText: _problem?.$1 == field ? _problem!.$2 : null,
        errorMaxLines: 10,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => setState(() {
        if (field == _Field.number) _numberTyped = true;
        _clear(field);
      }),
    ),
  );

  Widget _body(ThemeData theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        header: true,
        child: Text('Émettre un reçu', style: theme.textTheme.titleLarge),
      ),
      const SizedBox(height: 8),
      Text(
        'Somme reçue : ${formatMoney(widget.amountCents, widget.currency)}',
        style: theme.textTheme.titleMedium,
      ),
      _input(
        _Field.number,
        'receipt-number',
        'Numéro du reçu',
        helper: _searching
            ? _msgSearching
            : _noSeries
            ? 'Dernier numéro inconnu : saisissez celui de ce reçu, par '
                  'exemple ${officialNumberExample(_dateMs)}.'
            : null,
      ),
      NumberYearHint(number: _text(_Field.number), dateMs: _dateMs),
      Padding(
        key: _keys[_Field.date],
        padding: const EdgeInsets.only(top: 16),
        child: OutlinedButton.icon(
          key: const Key('receipt-date'),
          style: _minButton,
          onPressed: _busy ? null : _chooseDate,
          icon: const Icon(Icons.event),
          label: Text('Date du reçu : ${formatDay(dateFromMs(_dateMs)!)}'),
        ),
      ),
      if (_problem case (_Field.date, final text))
        Text(text, style: TextStyle(color: theme.colorScheme.error)),
      _input(_Field.payer, 'receipt-payer', 'Reçu de (payeur)', lines: 2),
      _input(_Field.purpose, 'receipt-purpose', 'Pour (motif)', lines: 4),
      _input(
        _Field.words,
        'receipt-words',
        'Somme en toutes lettres',
        lines: 4,
        helper: 'Videz le champ pour reprendre la somme calculée.',
        focus: _wordsFocus,
      ),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Semantics(
            liveRegion: true,
            child: Text(
              error,
              key: const Key('receipt-error'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ),
      if (_busy)
        const Padding(padding: EdgeInsets.only(top: 16), child: ReceiptBusy()),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    // `_leave` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: ReceiptSheet(
      body: _body(Theme.of(context)),
      actions: [
        TextButton(
          key: const Key('receipt-close'),
          style: _minButton,
          onPressed: _busy ? null : _leave,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('receipt-submit'),
          style: _minButton,
          onPressed: _busy ? null : _submit,
          child: const Text('Émettre le reçu'),
        ),
      ],
    ),
  );
}

/// Feuille du bas : [body] défile, [actions] restent visibles au-dessus du
/// clavier.
class ReceiptSheet extends StatelessWidget {
  const ReceiptSheet({required this.body, required this.actions, super.key});

  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SafeArea(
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
                child: body,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: SizedBox(
                width: double.infinity,
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  children: actions,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
