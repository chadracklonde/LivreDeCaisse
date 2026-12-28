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
import 'discard_dialog.dart';
import 'organization_page.dart' show PickImage, pickImageFromDevice;
import 'shortcuts.dart';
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
const _msgCategoryRequired = 'Choisissez une catégorie.';
const _msgDateTooLate = 'La date ne peut pas dépasser demain.';
const _msgUnconfirmed =
    "L'enregistrement n'a pas pu être confirmé. Vérifiez dans le livre avant "
    'de refaire cette saisie.';
const _operation = "L'opération";
const _msgPickFailed = "Impossible d'ouvrir cette image.";

/// Réduit une photo ; lève [ReceiptPhotoException] si elle est illisible.
typedef CompressPhoto = Future<Uint8List> Function(Uint8List bytes);

/// [compressReceiptPhoto] hors du fil de l'interface (sauf sur le web, qui
/// n'a pas d'isolat).
Future<Uint8List> compressInBackground(Uint8List bytes) =>
    compute(compressReceiptPhoto, bytes);

/// Message d'erreur du montant saisi dans [currency], ou `null` s'il est
/// valide.
String? amountError(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (text.isEmpty) return _msgAmountRequired;
  // Les bornes sont les mêmes dans les deux devises.
  if (parseAmount(text, currency) != null) return null;
  if (RegExp(r'^[-−]\d|^0+(?:[.,]0{1,2})?$').hasMatch(text)) {
    return _msgAmountZero;
  }
  if (RegExp(r'^\d+[.,]\d{3,}$').hasMatch(text)) return _msgAmountDecimals;
  if (RegExp(r'^\d+(?:[.,]\d{1,2})?$').hasMatch(text)) {
    return 'Le montant dépasse le maximum autorisé '
        '(${formatMoney(maxAmountCents, currency)}).';
  }
  return _msgAmountInvalid;
}

/// Message français pour l'échec d'une écriture ; [subject] n'a pas été [done]
/// (« enregistrée », « modifiée », « supprimée »).
///
/// Une écriture en attente de réseau ne passe pas par ici : son futur reste
/// simplement en suspens. Une erreur ne prouve pas toujours que rien n'est
/// enregistré : si l'issue d'une saisie est inconnue, le message ne propose pas
/// de la refaire, elle serait comptée deux fois.
String operationErrorMessage(
  Object error, {
  required String done,
  String subject = _operation,
}) {
  if (error is OperationUnconfirmedException) return _msgUnconfirmed;
  final notDone = "$subject n'a pas été $done.";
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
        if (done == 'enregistrée') return _msgUnconfirmed;
        return 'Connexion indisponible : '
            '${notDone[0].toLowerCase()}${notDone.substring(1)} '
            'Réessayez au retour du réseau.';
    }
  }
  return '$notDone Réessayez.';
}

/// Marge d'un message : il laisse libres « Entrée », « Sortie » et « Change »,
/// en bas de la page du livre.
const _aboveButtons = EdgeInsets.fromLTRB(16, 0, 16, 128);

/// Barres de message d'un messager : les échecs non lus et les confirmations en
/// cours. Un échec reste affiché jusqu'à sa fermeture, mais il ne retient pas
/// les confirmations : elles passent devant, puis l'échec revient.
class _Bars {
  /// Échecs que l'utilisateur n'a pas encore fermés ; le premier est affiché.
  final unread = <String>[];
  bool failureVisible = false;

  /// Vrai quand c'est nous qui retirons l'échec affiché pour faire place à une
  /// confirmation : il n'est pas lu, il reviendra.
  bool yielding = false;

  /// Confirmations affichées, en file ou en train de se retirer.
  int confirmations = 0;

  /// Change à chaque [discardOperationBars] : une barre d'avant ne touche plus
  /// à l'état d'après, même si elle se ferme plus tard.
  int epoch = 0;
}

final _bars = Expando<_Bars>();

/// Oublie les échecs non lus et l'état des barres de [messenger] : à la fin
/// d'une session, rien ne doit ressortir, ni pendant le retrait d'une
/// confirmation, ni chez le compte suivant.
void discardOperationBars(ScaffoldMessengerState? messenger) {
  if (messenger == null) return;
  final bars = _bars[messenger];
  if (bars == null) return;
  bars.epoch++;
  bars
    ..unread.clear()
    ..failureVisible = false
    ..yielding = false
    ..confirmations = 0;
}

/// Affiche le premier échec non lu, s'il n'y en a pas déjà un à l'écran : une
/// seule barre d'échec visible à la fois, chacune lue avant la suivante.
void _showNextFailure(ScaffoldMessengerState messenger, _Bars bars) {
  if (!messenger.mounted || bars.failureVisible || bars.unread.isEmpty) return;
  bars.failureVisible = true;
  final epoch = bars.epoch;
  final text = bars.unread.first;
  final shown = messenger.showSnackBar(
    SnackBar(
      // Un long message défile : « Fermer » reste toujours à l'écran.
      content: Builder(
        builder: (context) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.45,
          ),
          child: SingleChildScrollView(child: Text(text)),
        ),
      ),
      behavior: SnackBarBehavior.floating,
      margin: _aboveButtons,
      // De l'argent n'a pas été enregistré : le message reste jusqu'à ce
      // que l'utilisateur le ferme (l'action suffit à le fermer).
      persist: true,
      action: SnackBarAction(label: 'Fermer', onPressed: () {}),
      // Arrivé à l'écran pendant que des confirmations attendent derrière lui :
      // il leur cède la place, et reviendra.
      onVisible: () {
        if (bars.epoch != epoch || bars.confirmations == 0) return;
        bars.yielding = true;
        messenger.hideCurrentSnackBar();
      },
    ),
  );
  unawaited(
    shown.closed.then((reason) {
      if (bars.epoch != epoch) return;
      bars.failureVisible = false;
      final byUser =
          reason == SnackBarClosedReason.action ||
          reason == SnackBarClosedReason.dismiss ||
          reason == SnackBarClosedReason.swipe;
      if (byUser) {
        // Lu : le suivant, s'il y en a un, prend sa place.
        bars.unread.remove(text);
      } else if (!bars.yielding) {
        // Retiré par quelqu'un d'autre (déconnexion, `clearSnackBars`) : tout
        // ce qui attendait est balayé avec lui.
        bars.unread.clear();
      }
      bars.yielding = false;
      if (bars.confirmations == 0) _showNextFailure(messenger, bars);
    }),
  );
}

/// Laisse partir une écriture sans l'attendre (hors ligne, elle ne répond
/// qu'au retour du réseau) et signale un échec tardif par [messenger], en
/// nommant l'opération ([label]). [subject] comme pour
/// [operationErrorMessage].
void reportOperationFailure(
  Future<void> pending,
  ScaffoldMessengerState? messenger, {
  required String label,
  required String done,
  String subject = _operation,
}) {
  unawaited(
    pending.then<void>(
      (_) {},
      onError: (Object error) {
        if (messenger == null || !messenger.mounted) return;
        final bars = _bars[messenger] ??= _Bars();
        final reason = operationErrorMessage(
          error,
          done: done,
          subject: subject,
        );
        // Chaque échec est lu, l'un après l'autre : au retour du réseau,
        // plusieurs refus arrivent ensemble.
        bars.unread.add(
          '$label : ${reason[0].toLowerCase()}${reason.substring(1)}',
        );
        // Remplace une confirmation, jamais un autre échec.
        if (!bars.failureVisible) {
          messenger.hideCurrentSnackBar();
          _showNextFailure(messenger, bars);
        }
      },
    ),
  );
}

/// Confirme ce qui vient d'être ajouté au livre de cet appareil. La date est
/// nommée : l'opération peut tomber hors du mois affiché, et une saisie qui
/// semble perdue serait refaite. Passe devant un échec resté affiché, qui
/// revient ensuite. Ne vide pas la file : les messages d'autres écrans restent.
void showOperationConfirmation(
  ScaffoldMessengerState? messenger,
  String text, {
  Duration duration = const Duration(seconds: 3),
}) {
  if (messenger == null || !messenger.mounted) return;
  final bars = _bars[messenger] ??= _Bars();
  final epoch = bars.epoch;
  bars.confirmations++;
  if (bars.failureVisible) {
    bars.yielding = true;
    messenger.hideCurrentSnackBar();
  }
  final shown = messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      margin: _aboveButtons,
      duration: duration,
    ),
  );
  unawaited(
    shown.closed.then((_) {
      if (bars.epoch != epoch) return;
      if (bars.confirmations > 0) bars.confirmations--;
      if (bars.confirmations == 0) _showNextFailure(messenger, bars);
    }),
  );
}

/// Confirme [pending] sans annoncer trop tôt que c'est fait : [confirmed] si le
/// serveur répond tout de suite, sinon [queued] (en attente du réseau). Rien en
/// cas d'échec : [reportOperationFailure] s'en charge. Rien non plus après
/// [discardOperationBars], pour ne pas parler au compte suivant.
///
/// [instead], lu une fois [pending] réussi, remplace [confirmed] ; il est dit
/// même si la réponse tarde, après [queued].
void confirmWhenAcknowledged(
  Future<void> pending,
  ScaffoldMessengerState? messenger, {
  required String confirmed,
  required String queued,
  String? Function()? instead,
}) {
  if (messenger == null) return;
  final bars = _bars[messenger] ??= _Bars();
  final epoch = bars.epoch;
  void show(String text) {
    if (bars.epoch == epoch) showOperationConfirmation(messenger, text);
  }

  final timer = Timer(acknowledgementGrace, () => show(queued));
  unawaited(
    pending.then<void>((_) {
      final other = instead?.call();
      if (!timer.isActive && other == null) return;
      timer.cancel();
      show(other ?? confirmed);
    }, onError: (Object _) => timer.cancel()),
  );
}

/// Délai laissé au serveur avant de dire qu'une écriture attend le réseau.
const acknowledgementGrace = Duration(seconds: 1);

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
/// opération. À la modification, le taux et le sens stockés sont gardés, et
/// [amountWarning] se dit dès que le montant ou la devise change.
///
/// Le formulaire se ferme dès la validation, sans attendre le serveur ; le
/// futur renvoyé se termine à la fermeture.
Future<void> showOperationForm(
  BuildContext context, {
  required OpKind kind,
  Operation? existing,
  String? amountWarning,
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
      amountWarning: amountWarning,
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
      bookName: book.name,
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
    showOperationConfirmation(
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
      // Sans changement, le dépôt n'écrit rien et n'appelle pas : rien à
      // confirmer.
      onSent: () => showOperationConfirmation(
        messenger,
        '$label modifiée, datée du ${formatDay(draft.date)}.',
      ),
    );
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
  transferId: old.transferId,
  paymentId: old.paymentId,
  toCurrency: old.toCurrency,
  toAmountCents: old.toAmountCents,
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
    required this.amountWarning,
    required this.book,
    required this.rateX100,
    required this.pickImage,
    required this.pickDate,
    required this.compress,
    required this.now,
  });

  final OpKind kind;
  final Operation? existing;
  final String? amountWarning;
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
  final _amountKey = GlobalKey<FormFieldState<String>>();
  final _dateKey = GlobalKey();
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _amount = TextEditingController(
    text: widget.existing == null
        ? null
        : _amountInput(widget.existing!.amountCents),
  );
  late final _note = TextEditingController(text: widget.existing?.note);

  /// Francs congolais par défaut (R19) ; la devise reste visible et se change
  /// d'une touche, car des francs saisis en dollars fausseraient la caisse.
  late final _startCurrency = widget.existing?.currency ?? Currency.cdf;
  late Currency _currency = _startCurrency;
  late final String? _startCategory =
      categories.any((c) => c.id == widget.existing?.categoryId)
      ? widget.existing!.categoryId
      : null;
  late String? _category = _startCategory;

  /// Jour choisi ; à la saisie, aujourd'hui selon le calendrier d'ici.
  late final DateTime _startDate;
  late DateTime _date = _startDate;

  Uint8List? _photo;
  String? _photoError;

  /// Du choix de la photo à la fin de sa réduction : enregistrer entre-temps
  /// la perdrait.
  bool _photoBusy = false;

  /// Fermeture demandée : un second appui ne ferme ni n'enregistre plus rien.
  bool _closing = false;

  bool get _editing => widget.existing != null;

  /// Vrai si l'opération modifiée ne compterait plus pour la même somme.
  bool get _amountChanged {
    final old = widget.existing;
    return old != null &&
        (_currency != old.currency ||
            parseAmount(_amount.text, _currency) != old.amountCents);
  }

  @override
  void initState() {
    super.initState();
    _startDate = dayStart(widget.existing?.date ?? widget.now().toLocal());
  }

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

  /// Vrai si fermer perdrait une saisie.
  bool get _dirty {
    final old = widget.existing;
    return _title.text != (old?.title ?? '') ||
        _amount.text != (old == null ? '' : _amountInput(old.amountCents)) ||
        _note.text != (old?.note ?? '') ||
        _currency != _startCurrency ||
        _category != _startCategory ||
        _date != _startDate ||
        _photo != null ||
        _photoBusy;
  }

  /// Échap, et Retour sur un ordinateur.
  Future<void> _leave() async {
    if (_closing) return;
    if (_dirty && !await confirmDiscard(context)) return;
    if (mounted) _close();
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
        currency: _currency,
        amountCents: parseAmount(_amount.text, _currency)!,
        date: _date,
        categoryId: _category!,
        note: _note.text.trim(),
        photo: _photo,
      ),
    );
  }

  /// L'erreur du montant a été calculée pour l'ancienne devise (le maximum
  /// n'est pas le même) : on l'efface, sans toucher au texte tapé. Elle revient
  /// à l'enregistrement si le montant reste invalide.
  void _clearAmountError() {
    final field = _amountKey.currentState;
    if (field == null) return;
    final typed = _amount.text;
    // `reset` efface l'erreur mais remet aussi le texte de départ.
    field.reset();
    _amount.text = typed;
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
    return PopScope(
      canPop: !hasShortcuts,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: AppShortcuts(
        onSave: _submit,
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
                        withShortcutHint(
                          'S',
                          FilledButton(
                            key: const Key('op-save'),
                            style: minButton,
                            onPressed: _photoBusy ? null : _submit,
                            child: const Text('Enregistrer'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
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
      // Jamais ouvert pour un change : il ne se modifie pas.
      (OpKind.change, _) => 'Change',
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
        // La clé `op-amount` est sur l'enveloppe : le champ porte la clé qui
        // permet d'effacer son erreur quand la devise change.
        SizedBox(
          key: const Key('op-amount'),
          child: TextFormField(
            key: _amountKey,
            controller: _amount,
            decoration: InputDecoration(
              labelText: 'Montant',
              hintText: '1 250,50',
              suffixText: _currency.symbol,
              errorMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            validator: (v) => amountError(v ?? '', _currency),
          ),
        ),
        const SizedBox(height: 8),
        FormField<Currency>(
          initialValue: _currency,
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
                            _clearAmountError();
                            field.didChange(c);
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (widget.amountWarning case final warning?)
          ListenableBuilder(
            listenable: _amount,
            builder: (_, _) =>
                _amountChanged ? _ErrorText(warning) : const SizedBox.shrink(),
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
