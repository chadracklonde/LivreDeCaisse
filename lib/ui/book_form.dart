import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/alert_settings_repository.dart';
import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../domain/alert_settings.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import 'discard_dialog.dart';
import 'text_dialog.dart' show answerDialog;

/// Palette proposée pour la couleur d'un livre (ARVB).
const List<int> bookColors = [
  0xFF1565C0,
  0xFF2E7D32,
  0xFFC62828,
  0xFFEF6C00,
  0xFF6A1B9A,
  0xFF00838F,
  0xFF4E342E,
  0xFF455A64,
];

/// Longueur maximale du nom d'un livre (imposée aussi par les règles).
const int maxBookNameLength = 60;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgNameRequired = 'Saisissez le nom du livre.';
const _msgNameTooLong = 'Le nom ne peut pas dépasser 60 caractères.';
const _msgAmountInvalid = 'Montant invalide.';
const _msgTransfersInTransit =
    'Des transferts sont en transit depuis ce livre : ils ne pourront plus '
    "être annulés tant qu'il est archivé.";
const _msgThresholdsLost =
    'Le livre est enregistré, mais pas ses seuils. Réessayez.';
const _msgThresholdsOnly = "Les seuils n'ont pas été enregistrés. Réessayez.";
const _msgOpeningFinal =
    "Les soldes d'ouverture ne peuvent plus être modifiés après la création "
    'du livre.';

/// Solde d'ouverture saisi : vide ou nul = 0. Renvoie `null` si la saisie est
/// invalide (négative, trois décimales, texte, au-delà du plafond).
int? parseOpening(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (text.isEmpty) return 0;
  if (RegExp(r'^0+(?:[.,]0{1,2})?$').hasMatch(text)) return 0;
  return parseAmount(text, currency);
}

/// Seuil saisi : vide = pas d'alerte. [ok] est faux si la saisie est invalide.
({bool ok, int? cents}) _parseThreshold(String input, Currency currency) {
  if (input.trim().isEmpty) return (ok: true, cents: null);
  final cents = parseUnitPrice(input, currency);
  return (ok: cents != null, cents: cents);
}

/// Message français pour une erreur d'enregistrement.
String bookSaveErrorMessage(Object error) {
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return "Action refusée : vous n'avez pas ce droit.";
      case 'unavailable':
        return 'Connexion indisponible. Réessayez au retour du réseau.';
    }
  }
  return "L'enregistrement du livre a échoué. Réessayez.";
}

class _BookDraft {
  const _BookDraft({
    required this.name,
    required this.type,
    required this.color,
    required this.usd,
    required this.cdf,
    required this.archived,
    required this.lowUsd,
    required this.lowCdf,
    required this.before,
  });

  final String name;
  final BookType type;
  final int color;
  final int usd, cdf;
  final bool archived;

  /// Seuils voulus, et ceux d'où ils partent. À la modification, [before] nul :
  /// seuils inconnus, à ne pas toucher.
  final int? lowUsd, lowCdf;
  final BookThresholds? before;
}

/// Ouvre le formulaire d'un livre (création, ou modification si [existing]).
///
/// L'enregistrement ne bloque pas : hors ligne, le dépôt ne répond qu'au
/// retour du réseau. Le formulaire se ferme dès la validation ; si l'envoi
/// échoue plus tard, un message s'affiche sur l'écran qui l'a ouvert.
///
/// [hasOutgoingTransfers] : de l'argent envoyé depuis [existing] n'est pas
/// encore reçu ; l'archivage en avertit.
///
/// Les seuils de solde bas partent à part, juste après le livre. Ils ne sont pas
/// écrits s'ils n'ont pas pu être lus.
Future<void> showBookForm(
  BuildContext context, {
  Book? existing,
  required BookRepository books,
  required AlertSettingsRepository alertSettings,
  required String workspaceId,
  required Member me,
  bool hasOutgoingTransfers = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final draft = await showDialog<_BookDraft>(
    context: context,
    builder: (_) => _BookFormDialog(
      existing: existing,
      hasOutgoingTransfers: hasOutgoingTransfers,
      alertSettings: alertSettings,
      workspaceId: workspaceId,
    ),
  );
  if (draft == null) return;

  // Vrai si les seuils sont enregistrés ; nul s'il n'y a rien à écrire.
  Future<bool>? thresholds;
  void sendThresholds(String bookId) {
    final before = draft.before;
    final changed = existing == null
        ? draft.lowUsd != null || draft.lowCdf != null
        : before != null &&
              (draft.lowUsd != before.lowUsdCents ||
                  draft.lowCdf != before.lowCdfCents);
    if (!changed) return;
    thresholds = alertSettings
        .save(
          workspaceId,
          me,
          BookThresholds(
            bookId: bookId,
            lowUsdCents: draft.lowUsd,
            lowCdfCents: draft.lowCdf,
          ),
          before: before,
        )
        .then((_) => true, onError: (Object _) => false);
  }

  // Le livre est remis à Firestore d'abord : les règles refusent les seuils d'un
  // livre qui n'existe pas. Aucun des deux n'attend le réseau.
  Future<void>? book;
  if (existing == null) {
    book = books.createBook(
      workspaceId,
      me,
      name: draft.name,
      type: draft.type,
      color: draft.color,
      openingUsdCents: draft.usd,
      openingCdfCents: draft.cdf,
      onSent: sendThresholds,
    );
  } else {
    final changedName = draft.name != existing.name;
    final changedColor = draft.color != existing.color;
    final changedArchived = draft.archived != existing.archived;
    if (changedName || changedColor || changedArchived) {
      book = books.updateBook(
        workspaceId,
        me,
        existing.id,
        name: changedName ? draft.name : null,
        color: changedColor ? draft.color : null,
        archived: changedArchived ? draft.archived : null,
      );
    }
    sendThresholds(existing.id);
  }

  // Non bloquant : on n'attend pas la réponse du serveur.
  Future<void> report() async {
    String? failure;
    try {
      await book;
      if (!(await thresholds ?? true)) {
        failure = book == null ? _msgThresholdsOnly : _msgThresholdsLost;
      }
    } catch (error) {
      failure = bookSaveErrorMessage(error);
    }
    if (failure == null || messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(failure)));
  }

  unawaited(report());
}

class _BookFormDialog extends StatefulWidget {
  const _BookFormDialog({
    required this.existing,
    required this.hasOutgoingTransfers,
    required this.alertSettings,
    required this.workspaceId,
  });

  final Book? existing;
  final bool hasOutgoingTransfers;
  final AlertSettingsRepository alertSettings;
  final String workspaceId;

  @override
  State<_BookFormDialog> createState() => _BookFormDialogState();
}

class _BookFormDialogState extends State<_BookFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  final _usd = TextEditingController();
  final _cdf = TextEditingController();
  late BookType _type = widget.existing?.type ?? BookType.caisseBanque;
  late int _color = widget.existing?.color ?? bookColors.first;
  late bool _archived = widget.existing?.archived ?? false;

  /// Champ du seuil de chaque devise, et le texte mis par la dernière lecture :
  /// une saisie en diffère, et la lecture suivante n'y touche pas.
  final _low = {for (final c in Currency.values) c: TextEditingController()};
  final _lowRead = {for (final c in Currency.values) c: ''};
  StreamSubscription<Object?>? _lowSub;

  /// Dernière réponse ; nulle avant la première, et après une erreur.
  Loaded<Map<String, BookThresholds>>? _thresholds;
  bool _thresholdsFailed = false;

  bool get _editing => widget.existing != null;

  /// Seuils connus du livre modifié ; nuls s'ils n'ont pas pu être lus.
  BookThresholds? get _known => _thresholds?.value[widget.existing?.id];

  @override
  void initState() {
    super.initState();
    _followThresholds();
  }

  void _followThresholds() {
    final id = widget.existing?.id;
    if (id == null) return;
    unawaited(_lowSub?.cancel());
    _thresholdsFailed = false;
    _lowSub = widget.alertSettings
        .watch(widget.workspaceId, [id])
        .listen(
          (l) => setState(() {
            _thresholds = l;
            _thresholdsFailed = false;
            final known = _known;
            if (known == null) return;
            for (final c in Currency.values) {
              final field = _low[c]!;
              final low = known.lowIn(c);
              final text = low == null ? '' : plainAmount(low);
              if (field.text == _lowRead[c]) field.text = text;
              _lowRead[c] = text;
            }
          }),
          onError: (Object _) => setState(() {
            _thresholds = null;
            _thresholdsFailed = true;
          }),
        );
  }

  @override
  void dispose() {
    unawaited(_lowSub?.cancel());
    for (final field in _low.values) {
      field.dispose();
    }
    _name.dispose();
    _usd.dispose();
    _cdf.dispose();
    super.dispose();
  }

  String? _validateName(String? value) {
    final name = (value ?? '').trim();
    if (name.isEmpty) return _msgNameRequired;
    if (name.length > maxBookNameLength) return _msgNameTooLong;
    return null;
  }

  String? _validateAmount(String? value, Currency c) =>
      parseOpening(value ?? '', c) == null ? _msgAmountInvalid : null;

  int? _threshold(Currency c) => _parseThreshold(_low[c]!.text, c).cents;

  /// Vrai si fermer perdrait une saisie.
  bool _dirty() {
    final old = widget.existing;
    return _name.text != (old?.name ?? '') ||
        _usd.text.isNotEmpty ||
        _cdf.text.isNotEmpty ||
        _type != (old?.type ?? BookType.caisseBanque) ||
        _color != (old?.color ?? bookColors.first) ||
        _archived != (old?.archived ?? false) ||
        Currency.values.any((c) => _low[c]!.text != _lowRead[c]);
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    // Sans effet au deuxième appui : le formulaire est déjà fermé.
    answerDialog(
      context,
      _BookDraft(
        name: _name.text.trim(),
        type: _type,
        color: _color,
        usd: _editing ? 0 : parseOpening(_usd.text, Currency.usd)!,
        cdf: _editing ? 0 : parseOpening(_cdf.text, Currency.cdf)!,
        archived: _archived,
        lowUsd: _threshold(Currency.usd),
        lowCdf: _threshold(Currency.cdf),
        before: _known,
      ),
    );
  }

  List<Widget> _thresholdFields(ThemeData theme) {
    final l = _thresholds;
    final unknown = !_editing || _known != null
        ? null
        : _thresholdsFailed
        ? 'Seuils impossibles à lire : ils ne changeront pas.'
        : l != null && l.skipped > 0
        ? 'Seuils illisibles : ils ne changeront pas.'
        : 'Seuils pas encore reçus : ils ne changeront pas.';
    return [
      Text(
        'Prévenir si le solde passe sous',
        style: theme.textTheme.labelLarge,
      ),
      const SizedBox(height: 4),
      if (unknown != null) ...[
        Semantics(liveRegion: true, child: Text(unknown)),
        if (_thresholdsFailed)
          OutlinedButton(
            key: const Key('alert-retry'),
            style: _minButton,
            onPressed: () => setState(_followThresholds),
            child: const Text('Réessayer'),
          ),
      ] else ...[
        if (l != null && l.fromCache)
          Text(
            'Seuils connus de cet appareil, à confirmer par le serveur.',
            style: theme.textTheme.bodySmall,
          ),
        // Francs d'abord, comme les soldes d'ouverture.
        for (final (c, label) in [
          (Currency.cdf, 'Seuil en francs (FC)'),
          (Currency.usd, 'Seuil en dollars (\$)'),
        ])
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextFormField(
              key: Key('alert-${c.name}'),
              controller: _low[c],
              decoration: InputDecoration(
                labelText: label,
                helperText: "Vide : pas d'alerte",
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              validator: (v) =>
                  _parseThreshold(v ?? '', c).ok ? null : _msgAmountInvalid,
            ),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return DiscardGuard(
      dirty: _dirty,
      child: AlertDialog(
        title: Text(_editing ? 'Modifier le livre' : 'Nouveau livre'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    key: const Key('book-name'),
                    controller: _name,
                    decoration: const InputDecoration(
                      labelText: 'Nom du livre',
                    ),
                    textInputAction: TextInputAction.next,
                    validator: _validateName,
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<BookType>(
                    key: const Key('book-type'),
                    initialValue: _type,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Type de livre',
                      helperText: _editing
                          ? 'Le type ne peut pas être modifié.'
                          : null,
                    ),
                    items: [
                      for (final t in BookType.values)
                        DropdownMenuItem(value: t, child: Text(t.labelFr)),
                    ],
                    onChanged: _editing
                        ? null
                        : (t) => setState(() => _type = t ?? _type),
                  ),
                  if (!_editing) ...[
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const Key('opening-cdf'),
                      controller: _cdf,
                      decoration: const InputDecoration(
                        labelText: "Solde d'ouverture en francs congolais (FC)",
                        hintText: '0',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      textInputAction: TextInputAction.next,
                      validator: (v) => _validateAmount(v, Currency.cdf),
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const Key('opening-usd'),
                      controller: _usd,
                      decoration: const InputDecoration(
                        labelText: "Solde d'ouverture en dollars (\$)",
                        hintText: '0,00',
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      validator: (v) => _validateAmount(v, Currency.usd),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _msgOpeningFinal,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 16),
                  ..._thresholdFields(Theme.of(context)),
                  const SizedBox(height: 16),
                  Text(
                    'Couleur',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    children: [
                      for (var i = 0; i < bookColors.length; i++)
                        _ColorChoice(
                          key: Key('color-$i'),
                          color: bookColors[i],
                          selected: _color == bookColors[i],
                          onTap: () => setState(() => _color = bookColors[i]),
                        ),
                    ],
                  ),
                  if (_editing) ...[
                    SwitchListTile(
                      key: const Key('book-archived'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Livre archivé'),
                      subtitle: const Text(
                        'Un livre archivé disparaît de la liste.',
                      ),
                      value: _archived,
                      onChanged: (v) => setState(() => _archived = v),
                    ),
                    if (_archived && widget.hasOutgoingTransfers)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _msgTransfersInTransit,
                          key: const Key('archive-transfers'),
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.error,
                              ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            style: _minButton,
            onPressed: () => answerDialog(context),
            child: const Text('Annuler'),
          ),
          FilledButton(
            key: const Key('book-save'),
            style: _minButton,
            onPressed: _submit,
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    );
  }
}

class _ColorChoice extends StatelessWidget {
  const _ColorChoice({
    required this.color,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = Color(color);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Couleur du livre',
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: c, shape: BoxShape.circle),
              child: selected
                  ? Icon(
                      Icons.check,
                      color:
                          ThemeData.estimateBrightnessForColor(c) ==
                              Brightness.dark
                          ? const Color(0xFFFFFFFF)
                          : const Color(0xFF000000),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}
