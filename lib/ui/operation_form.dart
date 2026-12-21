import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/operation_repository.dart';
import '../domain/book.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/receipt_photo.dart';
import 'organization_page.dart' show PickImage, pickImageFromDevice;
import 'team_page.dart' show PickDate;

/// Longueurs maximales (imposées aussi par le dépôt et les règles).
const int maxOperationTitleLength = 120;
const int maxOperationNoteLength = 500;

const _msgTitleRequired = 'Saisissez le titre.';
const _msgTitleTooLong = 'Le titre ne peut pas dépasser 120 caractères.';
const _msgNoteTooLong = 'La note ne peut pas dépasser 500 caractères.';
const _msgAmountRequired = 'Saisissez le montant.';
const _msgAmountZero = 'Le montant doit être supérieur à zéro.';
const _msgAmountDecimals = 'Deux décimales au maximum.';
const _msgAmountInvalid = 'Montant invalide. Exemple : 1 250,50.';
const _msgCurrencyRequired = 'Choisissez la devise.';
const _msgCategoryRequired = 'Choisissez une catégorie.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';
const _msgPickFailed = "Impossible d'ouvrir cette image.";

/// Réduit une photo ; lève [ReceiptPhotoException] si elle est illisible.
typedef CompressPhoto = Future<Uint8List> Function(Uint8List bytes);

/// [compressReceiptPhoto] hors du fil de l'interface (sauf sur le web, qui
/// n'a pas d'isolat).
Future<Uint8List> compressInBackground(Uint8List bytes) =>
    compute(compressReceiptPhoto, bytes);

/// Message d'erreur du montant saisi, ou `null` s'il est valide. [currency] :
/// `null` tant que la devise n'est pas choisie.
String? amountError(String input, Currency? currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (text.isEmpty) return _msgAmountRequired;
  // Les bornes sont les mêmes dans les deux devises.
  if (parseAmount(text, currency ?? Currency.usd) != null) return null;
  if (RegExp(r'^[-−]\d|^0+(?:[.,]0{1,2})?$').hasMatch(text)) {
    return _msgAmountZero;
  }
  if (RegExp(r'^\d+[.,]\d{3,}$').hasMatch(text)) return _msgAmountDecimals;
  if (RegExp(r'^\d+(?:[.,]\d{1,2})?$').hasMatch(text)) {
    if (currency == null) return 'Le montant dépasse le maximum autorisé.';
    return 'Le montant dépasse le maximum autorisé '
        '(${formatMoney(maxAmountCents, currency)}).';
  }
  return _msgAmountInvalid;
}

/// Message français pour l'échec d'une écriture ; [done] dit ce qui n'a pas
/// été fait (« enregistrée », « modifiée », « supprimée »).
///
/// Une écriture en attente de réseau ne passe pas par ici : son futur reste
/// simplement en suspens. Une erreur signifie toujours que rien n'est envoyé.
String operationErrorMessage(Object error, {required String done}) {
  final notDone = "L'opération n'a pas été $done.";
  if (error is OperationException) {
    // À la modification et à la suppression, le motif suffit : « déjà
    // supprimée… n'a pas été supprimée » se contredirait.
    return done == 'enregistrée'
        ? '${error.messageFr} $notDone'
        : error.messageFr;
  }
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return 'Action refusée. Vérifiez vos droits sur ce livre. $notDone';
      case 'unavailable':
        return "Connexion indisponible : l'opération n'a pas été $done. "
            'Réessayez au retour du réseau.';
    }
  }
  return '$notDone Réessayez.';
}

String _kindLabel(OpKind kind) => switch (kind) {
  OpKind.entree => 'Entrée',
  OpKind.sortie => 'Sortie',
};

/// Nomme une opération dans un message : `Entrée « Loyer » de 120,00 $`.
String operationLabel(
  OpKind kind,
  String title,
  int amountCents,
  Currency currency,
) => '${_kindLabel(kind)} « $title » de ${formatMoney(amountCents, currency)}';

/// Marge d'un message : il laisse libres « Entrée » et « Sortie », en bas de la
/// page du livre.
const _aboveButtons = EdgeInsets.fromLTRB(16, 0, 16, 72);

/// Nombre d'échecs affichés ou en file, par messager.
final _failures = Expando<int>();

/// Laisse partir une écriture sans l'attendre (hors ligne, elle ne répond
/// qu'au retour du réseau) et signale un échec tardif par [messenger], en
/// nommant l'opération ([label]).
void reportOperationFailure(
  Future<void> pending,
  ScaffoldMessengerState? messenger, {
  required String label,
  required String done,
}) {
  unawaited(
    pending.then<void>(
      (_) {},
      onError: (Object error) {
        if (messenger == null || !messenger.mounted) return;
        final before = _failures[messenger] ?? 0;
        // Remplace une confirmation, jamais un autre échec : au retour du
        // réseau, plusieurs refus arrivent ensemble et chacun doit être lu.
        if (before == 0) messenger.hideCurrentSnackBar();
        _failures[messenger] = before + 1;
        final reason = operationErrorMessage(error, done: done);
        final shown = messenger.showSnackBar(
          SnackBar(
            content: Text(
              '$label : ${reason[0].toLowerCase()}${reason.substring(1)}',
            ),
            behavior: SnackBarBehavior.floating,
            margin: _aboveButtons,
            // De l'argent n'a pas été enregistré : le message reste jusqu'à ce
            // que l'utilisateur le ferme (l'action suffit à le fermer).
            persist: true,
            action: SnackBarAction(label: 'Fermer', onPressed: () {}),
          ),
        );
        shown.closed.then((_) {
          _failures[messenger] = _failures[messenger]! - 1;
        });
      },
    ),
  );
}

/// Confirme ce qui vient d'être ajouté au livre de cet appareil. La date est
/// nommée : l'opération peut tomber hors du mois affiché, et une saisie qui
/// semble perdue serait refaite.
void _confirm(ScaffoldMessengerState? messenger, String text) {
  if (messenger == null || !messenger.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      margin: _aboveButtons,
      duration: const Duration(seconds: 3),
    ),
  );
}

class _Draft {
  const _Draft({
    required this.title,
    required this.currency,
    required this.amountCents,
    required this.date,
    required this.categoryId,
    required this.note,
    required this.photo,
  });

  final String title, categoryId, note;
  final Currency currency;
  final int amountCents;
  final DateTime date;
  final Uint8List? photo;
}

/// Ouvre le formulaire d'une opération (saisie, ou modification si
/// [existing]).
///
/// [rateX100] est le taux du jour à l'ouverture : il est figé dans la nouvelle
/// opération. À la modification, le taux et le sens stockés sont gardés.
///
/// Le formulaire se ferme dès la validation, sans attendre le serveur ; le
/// futur renvoyé se termine à la fermeture.
Future<void> showOperationForm(
  BuildContext context, {
  required OpKind kind,
  Operation? existing,
  required Book book,
  required Member me,
  required String workspaceId,
  required OperationRepository operations,
  required int rateX100,
  PickImage? pickImage,
  PickDate? pickDate,
  CompressPhoto? compress,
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
    builder: (_) => _OperationForm(
      kind: existing?.kind ?? kind,
      existing: existing,
      book: book,
      rateX100: existing?.rateX100 ?? rateX100,
      pickImage: pickImage ?? pickImageFromDevice,
      pickDate: pickDate,
      compress: compress ?? compressInBackground,
      now: now,
    ),
  );
  if (draft == null) return;
  final label = operationLabel(
    existing?.kind ?? kind,
    draft.title,
    draft.amountCents,
    draft.currency,
  );

  if (existing == null) {
    final pending = operations.record(
      workspaceId,
      me,
      bookId: book.id,
      kind: kind,
      title: draft.title,
      currency: draft.currency,
      amountCents: draft.amountCents,
      rateX100: rateX100,
      date: draft.date,
      categoryId: draft.categoryId,
      note: draft.note,
      photo: draft.photo,
    );
    _confirm(
      messenger,
      '$label ajoutée au livre, datée du ${formatDay(draft.date)}.',
    );
    reportOperationFailure(
      pending,
      messenger,
      label: label,
      done: 'enregistrée',
    );
  } else {
    final after = _edited(existing, draft);
    final pending = operations.edit(
      workspaceId,
      me,
      before: existing,
      after: after,
      newPhoto: draft.photo,
    );
    // Sans changement, le dépôt n'écrit rien : rien à confirmer.
    if (draft.photo != null || !mapEquals(existing.toMap(), after.toMap())) {
      _confirm(
        messenger,
        '$label modifiée, datée du ${formatDay(draft.date)}.',
      );
    }
    reportOperationFailure(
      pending,
      messenger,
      label: operationLabel(
        existing.kind,
        existing.title,
        existing.amountCents,
        existing.currency,
      ),
      done: 'modifiée',
    );
  }
}

Operation _edited(Operation old, _Draft d) => Operation(
  id: old.id,
  bookId: old.bookId,
  kind: old.kind,
  title: d.title,
  currency: d.currency,
  amountCents: d.amountCents,
  rateX100: old.rateX100,
  date: d.date,
  categoryId: d.categoryId,
  note: d.note,
  status: old.status,
  createdByUid: old.createdByUid,
  createdByName: old.createdByName,
  createdAt: old.createdAt,
  createdAsInterim: old.createdAsInterim,
  updatedAt: old.updatedAt,
  lastAuditId: old.lastAuditId,
  hasAttachment: old.hasAttachment,
  rev: old.rev,
);

/// Montant tel qu'on le saisirait (`1250,50`), relu par [parseAmount].
String _amountInput(int cents) {
  final frac = cents % 100;
  return frac == 0
      ? '${cents ~/ 100}'
      : '${cents ~/ 100},${frac.toString().padLeft(2, '0')}';
}

class _OperationForm extends StatefulWidget {
  const _OperationForm({
    required this.kind,
    required this.existing,
    required this.book,
    required this.rateX100,
    required this.pickImage,
    required this.pickDate,
    required this.compress,
    required this.now,
  });

  final OpKind kind;
  final Operation? existing;
  final Book book;
  final int rateX100;
  final PickImage pickImage;
  final PickDate? pickDate;
  final CompressPhoto compress;
  final DateTime Function() now;

  @override
  State<_OperationForm> createState() => _OperationFormState();
}

class _OperationFormState extends State<_OperationForm> {
  final _formKey = GlobalKey<FormState>();
  final _dateKey = GlobalKey();
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _amount = TextEditingController(
    text: widget.existing == null
        ? null
        : _amountInput(widget.existing!.amountCents),
  );
  late final _note = TextEditingController(text: widget.existing?.note);

  /// Aucune devise par défaut : des francs saisis en dollars fausseraient la
  /// caisse.
  late Currency? _currency = widget.existing?.currency;
  late String? _category =
      categories.any((c) => c.id == widget.existing?.categoryId)
      ? widget.existing!.categoryId
      : null;

  /// Jour choisi ; à la saisie, aujourd'hui selon le calendrier d'ici.
  late DateTime _date = dayStart(
    widget.existing?.date ?? widget.now().toLocal(),
  );

  Uint8List? _photo;
  String? _photoError;

  /// Du choix de la photo à la fin de sa réduction : enregistrer entre-temps
  /// la perdrait.
  bool _photoBusy = false;

  /// Fermeture demandée : un second appui ne ferme ni n'enregistre plus rien.
  bool _closing = false;

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  DateTime get _tomorrow {
    final n = widget.now().toLocal();
    return DateTime.utc(n.year, n.month, n.day + 1);
  }

  String? get _dateError {
    final stored = widget.existing?.date;
    if (stored != null && _date == dayStart(stored)) return null;
    return _date.isAfter(_tomorrow) ? _msgDateTooLate : null;
  }

  Future<DateTime?> _pickWithDialog(DateTime initial) {
    final oldest = DateTime.utc(2000);
    final tomorrow = _tomorrow;
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: initial.isBefore(oldest) ? initial : oldest,
      lastDate: initial.isAfter(tomorrow) ? initial : tomorrow,
      helpText: "Date de l'opération",
    );
  }

  Future<void> _chooseDate() async {
    final current = _date;
    final pick = widget.pickDate;
    final picked = pick == null
        ? await _pickWithDialog(current)
        : await pick(context, initial: current, help: "Date de l'opération");
    if (picked == null || !mounted) return;
    setState(() => _date = dayStart(picked));
  }

  Future<void> _choosePhoto() async {
    if (_photoBusy) return;
    setState(() => _photoBusy = true);
    Uint8List? bytes;
    try {
      bytes = await widget.pickImage();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _photoBusy = false;
        _photoError = _msgPickFailed;
      });
      return;
    }
    if (!mounted) return;
    if (bytes == null) {
      setState(() => _photoBusy = false);
      return;
    }
    setState(() => _photoError = null);
    // L'attente doit être à l'écran avant la réduction : sur le web, celle-ci
    // bloque l'interface.
    await WidgetsBinding.instance.endOfFrame;
    if (kIsWeb) await Future<void>.delayed(const Duration(milliseconds: 50));
    Uint8List? reduced;
    String? error;
    try {
      reduced = await widget.compress(bytes);
    } on ReceiptPhotoException catch (e) {
      error = e.messageFr;
    } catch (_) {
      error = const ReceiptPhotoException().messageFr;
    }
    if (!mounted) return;
    setState(() {
      _photoBusy = false;
      _photoError = error;
      if (reduced != null) _photo = reduced;
    });
  }

  void _close([_Draft? draft]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(draft);
  }

  void _submit() {
    if (_closing || _photoBusy) return;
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
        title: _title.text.trim(),
        currency: _currency!,
        amountCents: parseAmount(_amount.text, _currency!)!,
        date: _date,
        categoryId: _category!,
        note: _note.text.trim(),
        photo: _photo,
      ),
    );
  }

  String? _validateTitle(String? value) {
    final title = (value ?? '').trim();
    if (title.isEmpty) return _msgTitleRequired;
    return title.length > maxOperationTitleLength ? _msgTitleTooLong : null;
  }

  String? _validateNote(String? value) =>
      (value ?? '').trim().length > maxOperationNoteLength
      ? _msgNoteTooLong
      : null;

  @override
  Widget build(BuildContext context) {
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    // `useSafeArea` de la feuille ne protège pas le bas (barre de gestes).
    return SafeArea(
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
              // Tous les champs restent construits (pas de liste paresseuse) :
              // la validation doit les voir tous.
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Form(key: _formKey, child: _fields(context)),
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
                      key: const Key('op-cancel'),
                      style: minButton,
                      onPressed: _close,
                      child: const Text('Annuler'),
                    ),
                    FilledButton(
                      key: const Key('op-save'),
                      style: minButton,
                      onPressed: _photoBusy ? null : _submit,
                      child: const Text('Enregistrer'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fields(BuildContext context) {
    final theme = Theme.of(context);
    final heading = switch ((widget.kind, _editing)) {
      (OpKind.entree, false) => 'Nouvelle entrée',
      (OpKind.sortie, false) => 'Nouvelle sortie',
      (OpKind.entree, true) => "Modifier l'entrée",
      (OpKind.sortie, true) => 'Modifier la sortie',
    };
    final rate = formatMoney(widget.rateX100, Currency.cdf);
    final rateName = _editing ? "Taux de l'opération" : 'Taux du jour';
    final dateError = _dateError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(heading, style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(widget.book.name, style: theme.textTheme.bodyMedium),
        Text('$rateName : 1 USD = $rate', style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        TextFormField(
          key: const Key('op-title'),
          controller: _title,
          decoration: const InputDecoration(labelText: 'Titre'),
          maxLength: maxOperationTitleLength,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.next,
          validator: _validateTitle,
        ),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('op-amount'),
          controller: _amount,
          decoration: InputDecoration(
            labelText: 'Montant',
            hintText: '1 250,50',
            suffixText: _currency?.symbol,
            errorMaxLines: 3,
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.next,
          validator: (v) => amountError(v ?? '', _currency),
        ),
        const SizedBox(height: 8),
        FormField<Currency>(
          initialValue: _currency,
          validator: (c) => c == null ? _msgCurrencyRequired : null,
          builder: (field) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('Devise', style: theme.textTheme.bodyMedium),
                  for (final c in Currency.values)
                    SizedBox(
                      key: Key('op-currency-${c.name}'),
                      height: 48,
                      child: Center(
                        widthFactor: 1,
                        child: ChoiceChip(
                          label: Text('${c.code} (${c.symbol})'),
                          selected: _currency == c,
                          onSelected: (_) {
                            setState(() => _currency = c);
                            field
                              ..didChange(c)
                              ..validate(); // efface l'erreur
                          },
                        ),
                      ),
                    ),
                ],
              ),
              if (field.errorText case final error?) _ErrorText(error),
            ],
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const Key('op-category'),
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
          onChanged: (id) => setState(() => _category = id),
          validator: (id) => id == null ? _msgCategoryRequired : null,
        ),
        const SizedBox(height: 16),
        Wrap(
          key: _dateKey,
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Date', style: theme.textTheme.bodyMedium),
            OutlinedButton.icon(
              key: const Key('op-date'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: _chooseDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(formatDay(_date)),
            ),
          ],
        ),
        if (dateError != null) _ErrorText(dateError),
        const SizedBox(height: 8),
        TextFormField(
          key: const Key('op-note'),
          controller: _note,
          decoration: const InputDecoration(labelText: 'Note (facultative)'),
          maxLength: maxOperationNoteLength,
          minLines: 1,
          maxLines: 3,
          textCapitalization: TextCapitalization.sentences,
          validator: _validateNote,
        ),
        const SizedBox(height: 8),
        ..._photoFields(),
      ],
    );
  }

  List<Widget> _photoFields() {
    final photo = _photo;
    final attached = photo != null || (widget.existing?.hasAttachment ?? false);
    final error = _photoError;
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            key: const Key('op-photo'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
            ),
            onPressed: _photoBusy ? null : _choosePhoto,
            icon: const Icon(Icons.attach_file),
            label: Text(attached ? 'Remplacer la photo' : 'Joindre une photo'),
          ),
          if (photo != null) ...[
            Image.memory(
              photo,
              height: 64,
              semanticLabel: 'Photo choisie',
              errorBuilder: (_, _, _) => const Icon(Icons.image),
            ),
            IconButton(
              key: const Key('op-photo-remove'),
              tooltip: 'Retirer la photo choisie',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.close),
              onPressed: _photoBusy
                  ? null
                  : () => setState(() => _photo = null),
            ),
          ],
        ],
      ),
      if (_photoBusy)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Semantics(
            liveRegion: true,
            child: const Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 12),
                Expanded(child: Text('Réduction de la photo…')),
              ],
            ),
          ),
        ),
      if (error != null) _ErrorText(error),
    ];
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ),
    );
  }
}
