import 'package:material_ui/material_ui.dart';

import '../data/closure_repository.dart';
import '../domain/book.dart';
import '../domain/closure.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import 'discard_dialog.dart';
import 'operation_form.dart';

const _msgCountRequired =
    'Saisissez le montant compté (0 si la caisse est vide).';
const _msgBillCount = 'Nombre entier, $maxBillCount au plus.';
const _msgNoteTooLong =
    'La note ne peut pas dépasser $maxClosureNoteLength caractères.';

class _Draft {
  const _Draft({
    required this.counted,
    required this.bills,
    required this.note,
  });

  final Map<Currency, int> counted;
  final Map<Currency, Map<int, int>> bills;
  final String note;
}

/// Écart en couleur, et toujours en toutes lettres : manque en rouge,
/// excédent dans la couleur d'attention, rien à signaler en couleur neutre.
class GapText extends StatelessWidget {
  const GapText({
    required this.label,
    required this.cents,
    required this.currency,
    this.style,
    super.key,
  });

  final String label;
  final int cents;
  final Currency currency;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = cents == 0
        ? theme.colorScheme.onSurface
        : cents < 0
        ? theme.colorScheme.error
        : theme.brightness == Brightness.dark
        ? const Color(0xFFFFB74D)
        : const Color(0xFF8A4B00);
    return Text(
      '$label : ${gapText(cents, currency)}',
      style: (style ?? theme.textTheme.bodyMedium)?.copyWith(color: color),
    );
  }
}

/// Ouvre le comptage de la caisse de [book], dont le solde à l'ouverture est
/// l'attendu.
///
/// Le formulaire se ferme après la confirmation, sans attendre le serveur ; le
/// futur renvoyé se termine à la fermeture.
Future<void> showClosureForm(
  BuildContext context, {
  required Book book,
  required Member me,
  required String workspaceId,
  required ClosureRepository closures,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final draft = await showModalBottomSheet<_Draft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Un comptage ne se perd pas sur un toucher à côté : « Annuler » le ferme.
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _ClosureForm(book: book),
  );
  if (draft == null) return;
  final usd = draft.counted[Currency.usd]!, cdf = draft.counted[Currency.cdf]!;
  final amounts =
      '${formatMoney(usd, Currency.usd)} et ${formatMoney(cdf, Currency.cdf)}';
  reportOperationFailure(
    closures.submit(
      workspaceId,
      me,
      book: book,
      countedUsdCents: usd,
      countedCdfCents: cdf,
      billsUsd: draft.bills[Currency.usd]!,
      billsCdf: draft.bills[Currency.cdf]!,
      note: draft.note,
      onSent: () => showOperationConfirmation(
        messenger,
        'Clôture de « ${book.name} » enregistrée : $amounts comptés. Elle '
        'reste à valider.',
      ),
    ),
    messenger,
    label: 'Clôture de « ${book.name} », $amounts comptés',
    done: 'soumise',
    subject: 'La clôture',
  );
}

class _ClosureForm extends StatefulWidget {
  const _ClosureForm({required this.book});

  final Book book;

  @override
  State<_ClosureForm> createState() => _ClosureFormState();
}

class _ClosureFormState extends State<_ClosureForm> {
  final _formKey = GlobalKey<FormState>();
  final _sections = {for (final c in Currency.values) c: GlobalKey()};
  final _note = TextEditingController();
  final _totals = {for (final c in Currency.values) c: TextEditingController()};
  final _counts = {
    for (final c in Currency.values)
      c: {for (final d in denominations(c)) d: TextEditingController()},
  };

  /// La confirmation est ouverte, ou le formulaire se ferme.
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    for (final c in Currency.values) {
      _totals[c]!.dispose();
      for (final count in _counts[c]!.values) {
        count.dispose();
      }
    }
    super.dispose();
  }

  /// Nombre de billets saisi ; 0 si la case est vide, `null` s'il est invalide.
  static int? _parseCount(String input) {
    final text = input.replaceAll(RegExp(r'\s'), '');
    if (text.isEmpty) return 0;
    if (!RegExp(r'^\d{1,9}$').hasMatch(text)) return null;
    final n = int.parse(text);
    return n > maxBillCount ? null : n;
  }

  /// Le détail est utilisé dès qu'une case est remplie, même d'un zéro.
  bool _hasDetail(Currency c) =>
      _counts[c]!.values.any((t) => t.text.trim().isNotEmpty);

  /// Billets comptés, ou `null` si une case est invalide.
  Map<int, int>? _bills(Currency c) {
    final bills = <int, int>{};
    for (final MapEntry(key: value, value: field) in _counts[c]!.entries) {
      final n = _parseCount(field.text);
      if (n == null) return null;
      if (n > 0) bills[value] = n;
    }
    return bills;
  }

  static int? _parseTotal(String input, Currency c) {
    final text = input.replaceAll(RegExp(r'\s'), '');
    if (RegExp(r'^0+(?:[.,]0{1,2})?$').hasMatch(text)) return 0;
    return parseAmount(text, c);
  }

  /// Montant compté en centimes, ou `null` s'il n'est pas encore lisible.
  int? _counted(Currency c) {
    if (!_hasDetail(c)) return _parseTotal(_totals[c]!.text, c);
    final bills = _bills(c);
    if (bills == null) return null;
    final cents = billsCents(bills);
    return cents > maxAmountCents ? null : cents;
  }

  String? _totalError(String? input, Currency c) {
    if (_hasDetail(c)) return null;
    final text = (input ?? '').trim();
    if (text.isEmpty) return _msgCountRequired;
    return _parseTotal(text, c) != null ? null : amountError(text, c);
  }

  /// Détail lisible, mais dont le total dépasse le maximum.
  bool _tooMuch(Currency c) =>
      _hasDetail(c) && _bills(c) != null && _counted(c) == null;

  Future<void> _submit() async {
    if (_busy) return;
    final invalid = _formKey.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      Scrollable.ensureVisible(
        invalid.first.context,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }
    for (final c in Currency.values) {
      if (_counted(c) != null) continue;
      Scrollable.ensureVisible(
        _sections[c]!.currentContext!,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }
    final draft = _Draft(
      counted: {for (final c in Currency.values) c: _counted(c)!},
      bills: {
        for (final c in Currency.values)
          c: _hasDetail(c) ? _bills(c)! : const {},
      },
      note: _note.text.trim(),
    );
    _busy = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ClosureDialog(
        title: 'Soumettre cette clôture ?',
        confirm: 'Soumettre',
        children: [
          for (final c in Currency.values) ...[
            Text('Compté : ${formatMoney(draft.counted[c]!, c)}'),
            GapText(
              label: 'Écart ${c.code}',
              cents: draft.counted[c]! - widget.book.balanceIn(c),
              currency: c,
            ),
            const SizedBox(height: 8),
          ],
          const Text(
            'Une clôture soumise ne se modifie plus. Le solde du livre ne '
            'change pas.',
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      _busy = false;
      return;
    }
    Navigator.of(context).pop(draft);
  }

  void _cancel() {
    if (_busy) return;
    _busy = true;
    Navigator.of(context).pop();
  }

  bool get _dirty => [
    _note,
    ..._totals.values,
    for (final counts in _counts.values) ...counts.values,
  ].any((c) => c.text.trim().isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Clôture de caisse',
                            style: theme.textTheme.titleLarge,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Livre : ${widget.book.name}',
                            style: theme.textTheme.bodyMedium,
                          ),
                          for (final c in Currency.values) _section(theme, c),
                          const SizedBox(height: 16),
                          TextFormField(
                            key: const Key('cl-note'),
                            controller: _note,
                            decoration: const InputDecoration(
                              labelText: 'Note (facultative)',
                              hintText: 'Raison de l\'écart',
                            ),
                            maxLength: maxClosureNoteLength,
                            minLines: 1,
                            maxLines: 3,
                            textCapitalization: TextCapitalization.sentences,
                            validator: (v) =>
                                (v ?? '').trim().length > maxClosureNoteLength
                                ? _msgNoteTooLong
                                : null,
                          ),
                        ],
                      ),
                    ),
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
                        key: const Key('cl-cancel'),
                        style: minButton,
                        onPressed: _cancel,
                        child: const Text('Annuler'),
                      ),
                      FilledButton(
                        key: const Key('cl-save'),
                        style: minButton,
                        onPressed: _submit,
                        child: const Text('Soumettre'),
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

  Widget _section(ThemeData theme, Currency c) {
    final counted = _counted(c);
    final detail = _hasDetail(c);
    return Column(
      key: _sections[c],
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            '${c.code} (${c.symbol})',
            style: theme.textTheme.titleMedium,
          ),
        ),
        Text(
          'Attendu : ${formatMoney(widget.book.balanceIn(c), c)}',
          key: Key('cl-expected-${c.name}'),
        ),
        if (detail)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _tooMuch(c)
                  ? 'Le total du détail dépasse le maximum autorisé '
                        '(${formatMoney(maxAmountCents, c)}).'
                  : counted == null
                  ? 'Total compté : corrigez le détail'
                  : 'Total compté : ${formatMoney(counted, c)}',
              key: Key('cl-sum-${c.name}'),
              style: theme.textTheme.titleMedium?.copyWith(
                color: counted == null ? theme.colorScheme.error : null,
              ),
            ),
          )
        else
          TextFormField(
            key: Key('cl-total-${c.name}'),
            controller: _totals[c],
            decoration: InputDecoration(
              labelText: 'Total compté (${c.code})',
              suffixText: c.symbol,
              errorMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
            validator: (v) => _totalError(v, c),
          ),
        if (counted != null)
          Semantics(
            liveRegion: true,
            child: GapText(
              key: Key('cl-gap-${c.name}'),
              label: 'Écart',
              cents: counted - widget.book.balanceIn(c),
              currency: c,
              style: theme.textTheme.titleMedium,
            ),
          ),
        ExpansionTile(
          key: Key('cl-bills-${c.name}'),
          tilePadding: EdgeInsets.zero,
          // Les cases gardent leur contrôle de saisie, même repliées.
          maintainState: true,
          title: Text('Détail des billets ${c.code}'),
          subtitle: const Text('Facultatif : le total est alors calculé'),
          children: [
            for (final MapEntry(key: value, value: field)
                in _counts[c]!.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextFormField(
                  key: Key('cl-${c.name}-$value'),
                  controller: field,
                  decoration: InputDecoration(
                    labelText: 'Billets de ${formatBill(value, c)}',
                    errorMaxLines: 3,
                  ),
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) => setState(() {}),
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) =>
                      _parseCount(v ?? '') == null ? _msgBillCount : null,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Valeur d'une coupure : `20 $`, `20 000 FC`.
String formatBill(int value, Currency c) =>
    formatMoney(value * 100, c).replaceFirst(',00', '');

/// Question à deux boutons ; rend `true` si l'on confirme.
class ClosureDialog extends StatefulWidget {
  const ClosureDialog({
    required this.title,
    required this.confirm,
    required this.children,
    super.key,
  });

  final String title, confirm;
  final List<Widget> children;

  @override
  State<ClosureDialog> createState() => _ClosureDialogState();
}

class _ClosureDialogState extends State<ClosureDialog> {
  /// Un second appui fermerait aussi ce qu'il y a dessous.
  bool _closing = false;

  void _close(bool confirmed) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(confirmed);
  }

  @override
  Widget build(BuildContext context) {
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: widget.children,
      ),
      actions: [
        TextButton(
          key: const Key('closure-back'),
          style: style,
          onPressed: () => _close(false),
          child: const Text('Retour'),
        ),
        FilledButton(
          key: const Key('closure-confirm'),
          style: style,
          onPressed: () => _close(true),
          child: Text(widget.confirm),
        ),
      ],
    );
  }
}
