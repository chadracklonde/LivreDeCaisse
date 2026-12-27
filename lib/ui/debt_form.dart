import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/debt_repository.dart';
import '../data/directory_repository.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/debt.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import 'discard_dialog.dart';
import 'operation_form.dart';
import 'receipt_form.dart' show ReceiptSheet;
import 'team_page.dart' show PickDate;
import 'typeahead_field.dart';

const _msgParty = 'Le nom du tiers est obligatoire.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';
const _msgDueTooEarly =
    'L\'échéance ne peut pas être avant la date de la dette.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Pourquoi un formulaire de dette s'est fermé seul.
const msgDebtFormClosed =
    'Formulaire fermé : vous ne pouvez plus enregistrer de dette dans ce livre.';

/// Lance [write] et se termine dès que l'écriture est remise à Firestore, avec
/// `null`, ou dès qu'elle est refusée avant cela, avec le motif : le formulaire
/// reste ouvert jusque-là. Hors ligne, la réponse du serveur vient bien après.
///
/// La suite passe par [messenger] : [confirmed] si le serveur répond aussitôt,
/// sinon [queued], et un refus, même tardif, nommé par [label]. Rien n'est
/// annoncé si [write] n'a rien eu à écrire. [instead] : voir
/// [confirmWhenAcknowledged].
Future<String?> handOver(
  Future<void> Function(void Function() onSent) write, {
  required ScaffoldMessengerState? messenger,
  required String label,
  required String confirmed,
  required String queued,
  required String done,
  String subject = "L'opération",
  String? Function()? instead,
}) async {
  final handed = Completer<String?>();
  var sent = false;
  void complete([String? error]) {
    if (!handed.isCompleted) handed.complete(error);
  }

  final pending = write(() {
    sent = true;
    complete();
  });
  unawaited(
    pending.then<void>(
      (_) => complete(),
      onError: (Object e) =>
          complete(operationErrorMessage(e, done: done, subject: subject)),
    ),
  );
  final error = await handed.future;
  if (error == null && sent) {
    confirmWhenAcknowledged(
      pending,
      messenger,
      confirmed: confirmed,
      queued: queued,
      instead: instead,
    );
    reportOperationFailure(
      pending,
      messenger,
      label: label,
      done: done,
      subject: subject,
    );
  }
  return error;
}

/// Ouvre le formulaire d'une dette de [book] : nouvelle, du côté [side] au
/// départ, ou correction de [existing], dont le sens et la devise ne changent
/// plus. Il se ferme quand la dette est remise à Firestore.
Future<void> showDebtForm(
  BuildContext context, {
  required Member me,
  required String workspaceId,
  required Book book,
  required DebtRepository debts,
  required DirectoryRepository directory,
  DebtSide side = DebtSide.receivable,
  Debt? existing,
  PickDate? pickDate,
  DateTime Function() now = DateTime.now,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final label = existing == null
      ? 'Nouvelle dette'
      : 'Correction de la dette « ${existing.party} »';
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // Une saisie ne se perd pas sur un toucher à côté : « Annuler » la ferme.
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _DebtForm(
      book: book,
      side: side,
      existing: existing,
      // Le répertoire ne se lit pas sans ces droits.
      clients: me.hasAnyBook && me.can(Permission.manageDocuments, now())
          ? directory.watchClients(workspaceId).map((l) => l.value)
          : null,
      save: (draft) => handOver(
        (onSent) => existing == null
            ? debts.create(workspaceId, me, draft, onSent: onSent)
            : debts.edit(workspaceId, me, existing, draft, onSent: onSent),
        messenger: messenger,
        label: label,
        confirmed: existing == null ? 'Dette enregistrée.' : 'Dette corrigée.',
        // Pas dans la file durable : un refus peut passer inaperçu.
        queued:
            '$label gardée sur cet appareil, en attente d\'envoi. Si vous '
            'fermez l\'application, un refus ne vous sera pas signalé.',
        done: existing == null ? 'enregistrée' : 'corrigée',
        subject: 'La dette',
      ),
      pickDate: pickDate,
      now: now,
    ),
  );
}

class _DebtForm extends StatefulWidget {
  const _DebtForm({
    required this.book,
    required this.side,
    required this.existing,
    required this.clients,
    required this.save,
    required this.pickDate,
    required this.now,
  });

  final Book book;
  final DebtSide side;
  final Debt? existing;

  /// Tiers du répertoire ; `null` pour qui ne peut pas le lire.
  final Stream<List<Client>>? clients;

  /// Rend le motif du refus, ou `null` une fois la dette remise à Firestore.
  final Future<String?> Function(Debt draft) save;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_DebtForm> createState() => _DebtFormState();
}

class _DebtFormState extends State<_DebtForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  late final _party = TextEditingController(text: widget.existing?.party);
  late final _phone = TextEditingController(text: widget.existing?.phone);
  late final _amount = TextEditingController(
    text: switch (widget.existing) {
      null => null,
      final d => plainAmount(d.amountCents),
    },
  );
  late final _description = TextEditingController(
    text: widget.existing?.description,
  );
  StreamSubscription<List<Client>>? _clientsSub;
  List<Client> _clients = const [];

  late DebtSide _side = widget.existing?.side ?? widget.side;

  /// Francs par défaut, comme pour une opération.
  late Currency _currency = widget.existing?.currency ?? Currency.cdf;
  late String? _clientId = widget.existing?.clientId;

  /// Téléphone repris d'une fiche du répertoire, retiré avec elle.
  String? _phoneFromClient;
  late DateTime _date =
      dateFromMs(widget.existing?.dateMs) ?? dayStart(widget.now().toLocal());
  late DateTime? _due = dateFromMs(widget.existing?.dueMs);

  late final Debt _initial = _draft(0);
  late final String _initialAmount = _amount.text;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Lus maintenant : la saisie les changerait.
    _initial;
    _initialAmount;
    _clientsSub = widget.clients?.listen(
      (l) => setState(() => _clients = l),
      onError: (Object _) {},
    );
  }

  @override
  void dispose() {
    unawaited(_clientsSub?.cancel());
    for (final c in [_party, _phone, _amount, _description]) {
      c.dispose();
    }
    super.dispose();
  }

  /// La dette telle que saisie ; à la création, le dépôt donne le reste.
  Debt _draft(int amountCents) {
    final old = widget.existing;
    return Debt(
      id: old?.id ?? '',
      bookId: widget.book.id,
      side: _side,
      party: _party.text.trim(),
      clientId: _clientId,
      phone: _phone.text.trim(),
      description: _description.text.trim(),
      currency: _currency,
      amountCents: amountCents,
      dateMs: _date.millisecondsSinceEpoch,
      dueMs: _due?.millisecondsSinceEpoch,
      status: old?.status ?? DebtStatus.open,
      createdByUid: old?.createdByUid ?? '',
      createdByName: old?.createdByName ?? '',
      createdAt: old?.createdAt ?? 0,
      lastAuditId: old?.lastAuditId,
      rev: old?.rev ?? 1,
    );
  }

  bool get _dirty {
    final d = _draft(0), i = _initial;
    return _amount.text != _initialAmount ||
        d.party != i.party ||
        d.phone != i.phone ||
        d.description != i.description ||
        d.dateMs != i.dateMs ||
        d.dueMs != i.dueMs;
  }

  Future<void> _leave() async {
    if (_busy || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (_dirty && !await confirmDiscard(context)) return;
    if (mounted) Navigator.of(context).pop();
  }

  void _pickClient(Client c) => setState(() {
    _clientId = c.id;
    if (_phone.text.trim().isEmpty || _phone.text == _phoneFromClient) {
      _phone.text = _phoneFromClient = c.phone;
    }
  });

  /// Un nom retapé n'est plus celui de la fiche choisie.
  void _partyTyped() => setState(() {
    _error = null;
    _clientId = null;
    if (_phoneFromClient != null && _phone.text == _phoneFromClient) {
      _phone.clear();
    }
    _phoneFromClient = null;
  });

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  String? get _dateError {
    // Une date déjà enregistrée reste acceptée.
    if (_date.millisecondsSinceEpoch != widget.existing?.dateMs &&
        _date.isAfter(_tomorrow)) {
      return _msgDateTooLate;
    }
    return _due?.isBefore(_date) ?? false ? _msgDueTooEarly : null;
  }

  Future<void> _chooseDay(
    String help,
    DateTime initial, {
    required DateTime first,
    required DateTime last,
    required void Function(DateTime) set,
  }) async {
    final pick = widget.pickDate;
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
      set(dayStart(picked));
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    final invalid = _formKey.currentState!.validateGranularly();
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
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.save(
      _draft(parseAmount(_amount.text, _currency)!),
    );
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  String? _tooLong(String? value, int max) =>
      (value ?? '').trim().length > max ? 'Au plus $max caractères.' : null;

  Widget _chip(Key key, String label, bool selected, VoidCallback onSelected) =>
      SizedBox(
        key: key,
        height: 48,
        child: Center(
          widthFactor: 1,
          child: ChoiceChip(
            label: Text(label),
            selected: selected,
            onSelected: _busy ? null : (_) => setState(onSelected),
          ),
        ),
      );

  Widget _errorText(ThemeData theme, String text, {Key? key}) => Padding(
    padding: const EdgeInsets.only(top: 4),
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
    final existing = widget.existing;
    final due = _due;
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            existing == null ? 'Nouvelle dette' : 'Corriger la dette',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text('Livre : ${widget.book.name}'),
          if (existing == null)
            const Text(
              'Enregistrer une dette ne bouge pas la caisse : l\'argent prêté '
              'ou reçu se saisit dans le livre, comme une opération.',
            )
          else
            Text(
              '${_side.labelFr}, en ${_currency.code} : le sens et la devise '
              'ne changent plus.',
            ),
          const SizedBox(height: 8),
          if (existing == null)
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final s in DebtSide.values)
                  _chip(
                    Key('debt-side-${s.name}'),
                    s.labelFr,
                    _side == s,
                    () => _side = s,
                  ),
              ],
            ),
          Text(
            _side == DebtSide.receivable
                ? 'On doit cet argent à la radio.'
                : 'La radio doit cet argent.',
          ),
          const SizedBox(height: 8),
          SizedBox(
            key: const Key('debt-party'),
            child: TypeaheadField<Client>(
              controller: _party,
              options: _busy ? const [] : _clients,
              labelOf: (c) => c.name,
              onPicked: _pickClient,
              onTextEdited: (_) => _partyTyped(),
              decoration: InputDecoration(
                labelText: _side == DebtSide.receivable
                    ? 'Qui doit l\'argent'
                    : 'À qui l\'argent est dû',
                errorMaxLines: 3,
              ),
              textInputAction: TextInputAction.next,
              validator: (v) => (v ?? '').trim().isEmpty
                  ? _msgParty
                  : _tooLong(v, maxDebtPartyLength),
            ),
          ),
          const SizedBox(height: 8),
          TextFormField(
            key: const Key('debt-phone'),
            controller: _phone,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Téléphone (facultatif)',
            ),
            maxLength: maxClientPhoneLength,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            validator: (v) => _tooLong(v, maxClientPhoneLength),
          ),
          if (existing == null)
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Devise'),
                for (final c in Currency.values)
                  _chip(
                    Key('debt-currency-${c.name}'),
                    '${c.code} (${c.symbol})',
                    _currency == c,
                    () => _currency = c,
                  ),
              ],
            ),
          TextFormField(
            key: const Key('debt-amount'),
            controller: _amount,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: 'Montant',
              suffixText: _currency.symbol,
              errorMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            validator: (v) => amountError(v ?? '', _currency),
          ),
          const SizedBox(height: 12),
          Wrap(
            key: _dateKey,
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const Key('debt-date'),
                style: _minButton,
                onPressed: _busy
                    ? null
                    : () => _chooseDay(
                        'Date de la dette',
                        _date,
                        first: DateTime.utc(2000),
                        last: _tomorrow,
                        set: (d) => _date = d,
                      ),
                icon: const Icon(Icons.calendar_today),
                label: Text('Date : ${formatDay(_date)}'),
              ),
              OutlinedButton.icon(
                key: const Key('debt-due'),
                style: _minButton,
                onPressed: _busy
                    ? null
                    : () => _chooseDay(
                        'Échéance',
                        due ?? _date,
                        first: _date,
                        last: DateTime.utc(2099, 12, 31),
                        set: (d) => _due = d,
                      ),
                icon: const Icon(Icons.event),
                label: Text(
                  due == null
                      ? 'Échéance (facultative)'
                      : 'Échéance : ${formatDay(due)}',
                ),
              ),
              if (due != null)
                IconButton(
                  key: const Key('debt-due-clear'),
                  tooltip: 'Retirer l\'échéance',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  icon: const Icon(Icons.close),
                  onPressed: _busy ? null : () => setState(() => _due = null),
                ),
            ],
          ),
          if (_dateError case final text?) _errorText(theme, text),
          const SizedBox(height: 8),
          TextFormField(
            key: const Key('debt-description'),
            controller: _description,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Description (facultative)',
            ),
            maxLength: maxDebtDescriptionLength,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            validator: (v) => _tooLong(v, maxDebtDescriptionLength),
          ),
          if (_error case final error?)
            _errorText(theme, error, key: const Key('debt-error')),
          if (_busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // `_leave` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: ReceiptSheet(
      body: _body(context),
      actions: [
        TextButton(
          key: const Key('debt-form-cancel'),
          style: _minButton,
          onPressed: _busy ? null : _leave,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('debt-save'),
          style: _minButton,
          onPressed: _busy ? null : _submit,
          child: const Text('Enregistrer'),
        ),
      ],
    ),
  );
}
