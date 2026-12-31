import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/transfer_repository.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import 'discard_dialog.dart';
import 'offline_notice.dart';
import 'operation_form.dart';
import 'team_page.dart' show PickDate;

const _msgNoOtherBook =
    "Aucun autre livre ne vous est ouvert : un transfert demande deux livres. "
    'Demandez au Directeur de vous ouvrir le livre de destination.';
const _msgBooksError = 'Impossible de charger les livres. Réessayez.';
const _msgChooseBook = 'Choisissez le livre de destination.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';

class _Draft {
  const _Draft({
    required this.to,
    required this.currency,
    required this.amountCents,
    required this.date,
    required this.note,
  });

  final Book to;
  final Currency currency;
  final int amountCents;
  final DateTime date;
  final String note;
}

/// Ouvre le formulaire d'un transfert au départ de [from], vers un autre livre
/// ouvert à [me].
///
/// [me] a accès aux deux livres : l'envoi et la réception partent l'un derrière
/// l'autre. [rateX100] est le taux du jour, figé dans les deux opérations. Le
/// formulaire se ferme dès la validation, sans attendre le serveur ; le futur
/// renvoyé se termine à la fermeture.
Future<void> showTransferForm(
  BuildContext context, {
  required Book from,
  required Member me,
  required String workspaceId,
  required BookRepository books,
  required TransferRepository transfers,
  required int rateX100,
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
    builder: (_) => _TransferForm(
      from: from,
      books: () => books.watchBooksLoaded(workspaceId, me),
      pickDate: pickDate,
      now: now,
    ),
  );
  if (draft == null) return;
  final done = transfers.sendAndReceive(
    workspaceId,
    me,
    from: from,
    to: draft.to,
    currency: draft.currency,
    amountCents: draft.amountCents,
    rateX100: rateX100,
    date: draft.date,
    note: draft.note,
    onSent: () => showOperationConfirmation(
      messenger,
      'Transfert enregistré : '
      '${formatMoney(draft.amountCents, draft.currency)} '
      'de « ${from.name} » vers « ${draft.to.name} » '
      '(daté du ${formatDay(draft.date)}).',
    ),
  );
  reportOperationFailure(
    done.sent,
    messenger,
    label: done.transfer.sendLabel,
    done: 'enregistrée',
  );
  reportOperationFailure(
    done.received,
    messenger,
    label: done.transfer.receiveLabel,
    done: 'enregistrée',
  );
}

class _TransferForm extends StatefulWidget {
  const _TransferForm({
    required this.from,
    required this.books,
    required this.pickDate,
    required this.now,
  });

  final Book from;
  final Stream<Loaded<List<Book>>> Function() books;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_TransferForm> createState() => _TransferFormState();
}

class _TransferFormState extends State<_TransferForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late final Stream<Loaded<List<Book>>> _books = widget.books();

  String? _toId;

  /// Francs congolais au départ (R19).
  Currency _currency = Currency.cdf;
  late DateTime _date = dayStart(widget.now().toLocal());
  bool _closing = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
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
      helpText: 'Date du transfert',
    );
  }

  Future<void> _chooseDate() async {
    final current = _date;
    final pick = widget.pickDate;
    final picked = pick == null
        ? await _pickWithDialog(current)
        : await pick(context, initial: current, help: 'Date du transfert');
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  void _close([_Draft? draft]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(draft);
  }

  bool get _dirty =>
      _amount.text.trim().isNotEmpty || _note.text.trim().isNotEmpty;

  void _submit(List<Book> choices) {
    if (_closing) return;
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
        to: choices.firstWhere((b) => b.id == _toId),
        currency: _currency,
        amountCents: parseAmount(_amount.text, _currency)!,
        date: _date,
        note: _note.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<Loaded<List<Book>>>(
    stream: _books,
    builder: (context, snap) {
      final choices = [
        for (final b in snap.data?.value ?? const <Book>[])
          if (b.id != widget.from.id && !b.archived) b,
      ];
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
                        child: _body(context, snap, choices),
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
                          key: const Key('tr-cancel'),
                          style: minButton,
                          onPressed: _close,
                          child: const Text('Annuler'),
                        ),
                        FilledButton(
                          key: const Key('tr-save'),
                          style: minButton,
                          onPressed: choices.isEmpty
                              ? null
                              : () => _submit(choices),
                          child: const Text('Transférer'),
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
    },
  );

  Widget _body(
    BuildContext context,
    AsyncSnapshot<Loaded<List<Book>>> snap,
    List<Book> choices,
  ) {
    final theme = Theme.of(context);
    final loaded = snap.data;
    final header = <Widget>[
      Text('Transfert vers un autre livre', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text('Depuis : ${widget.from.name}', style: theme.textTheme.bodyMedium),
      const SizedBox(height: 16),
    ];
    if (choices.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...header,
          if (!snap.hasError && loaded == null)
            const Center(child: CircularProgressIndicator())
          else
            Text(
              snap.hasError || loaded!.failed.isNotEmpty
                  ? _msgBooksError
                  : loaded.fromCache
                  ? msgNotReceived
                  : _msgNoOtherBook,
              key: const Key('tr-no-book'),
              style: theme.textTheme.bodyMedium,
            ),
        ],
      );
    }
    final dateError = _dateError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ...header,
        SizedBox(
          key: const Key('tr-to'),
          child: DropdownButtonFormField<String>(
            // Un livre retiré ou archivé pendant la saisie n'est plus choisi.
            key: ValueKey(choices.map((b) => b.id).join('/')),
            initialValue: choices.any((b) => b.id == _toId) ? _toId : null,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Vers le livre',
              errorMaxLines: 3,
            ),
            items: [
              for (final b in choices)
                DropdownMenuItem(
                  value: b.id,
                  child: Text(b.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (id) => _toId = id,
            validator: (id) => id == null ? _msgChooseBook : null,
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
                key: Key('tr-currency-${c.name}'),
                height: 48,
                child: Center(
                  child: ChoiceChip(
                    label: Text('${c.code} (${c.symbol})'),
                    selected: _currency == c,
                    onSelected: (_) => setState(() => _currency = c),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          key: const Key('tr-amount'),
          child: TextFormField(
            // Recréé à chaque devise : efface une erreur calculée pour l'autre.
            key: ValueKey(_currency),
            controller: _amount,
            decoration: InputDecoration(
              labelText: 'Montant (${_currency.code})',
              suffixText: _currency.symbol,
              errorMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            validator: (v) => amountError(v ?? '', _currency),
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
              key: const Key('tr-date'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: _chooseDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(formatDay(_date)),
            ),
          ],
        ),
        if (dateError != null)
          Semantics(
            liveRegion: true,
            child: Text(
              dateError,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('tr-note'),
          controller: _note,
          decoration: const InputDecoration(labelText: 'Note (facultative)'),
          maxLength: maxOperationNoteLength,
          minLines: 1,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          validator: (v) => (v ?? '').trim().length > maxOperationNoteLength
              ? 'La note ne peut pas dépasser $maxOperationNoteLength '
                    'caractères.'
              : null,
        ),
      ],
    );
  }
}
