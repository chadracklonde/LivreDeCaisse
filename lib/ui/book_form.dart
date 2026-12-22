import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';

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

const _msgNameRequired = 'Saisissez le nom du livre.';
const _msgNameTooLong = 'Le nom ne peut pas dépasser 60 caractères.';
const _msgAmountInvalid = 'Montant invalide.';
const _msgTransfersInTransit =
    'Des transferts sont en transit depuis ce livre : ils ne pourront plus '
    "être annulés tant qu'il est archivé.";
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
  });

  final String name;
  final BookType type;
  final int color;
  final int usd, cdf;
  final bool archived;
}

/// Ouvre le formulaire d'un livre (création, ou modification si [existing]).
///
/// L'enregistrement ne bloque pas : hors ligne, le dépôt ne répond qu'au
/// retour du réseau. Le formulaire se ferme dès la validation ; si l'envoi
/// échoue plus tard, un message s'affiche sur l'écran qui l'a ouvert.
///
/// [hasOutgoingTransfers] : de l'argent envoyé depuis [existing] n'est pas
/// encore reçu ; l'archivage en avertit.
Future<void> showBookForm(
  BuildContext context, {
  Book? existing,
  required BookRepository books,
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
    ),
  );
  if (draft == null) return;

  final Future<void> pending;
  if (existing == null) {
    pending = books.createBook(
      workspaceId,
      me,
      name: draft.name,
      type: draft.type,
      color: draft.color,
      openingUsdCents: draft.usd,
      openingCdfCents: draft.cdf,
    );
  } else {
    final changedName = draft.name != existing.name;
    final changedColor = draft.color != existing.color;
    final changedArchived = draft.archived != existing.archived;
    if (!changedName && !changedColor && !changedArchived) return;
    pending = books.updateBook(
      workspaceId,
      me,
      existing.id,
      name: changedName ? draft.name : null,
      color: changedColor ? draft.color : null,
      archived: changedArchived ? draft.archived : null,
    );
  }
  // Non bloquant : on n'attend pas la réponse du serveur.
  pending.then<void>(
    (_) {},
    onError: (Object error) {
      if (messenger == null || !messenger.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(bookSaveErrorMessage(error))),
      );
    },
  );
}

class _BookFormDialog extends StatefulWidget {
  const _BookFormDialog({
    required this.existing,
    required this.hasOutgoingTransfers,
  });

  final Book? existing;
  final bool hasOutgoingTransfers;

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

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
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

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.of(context).pop(
      _BookDraft(
        name: _name.text.trim(),
        type: _type,
        color: _color,
        usd: _editing ? 0 : parseOpening(_usd.text, Currency.usd)!,
        cdf: _editing ? 0 : parseOpening(_cdf.text, Currency.cdf)!,
        archived: _archived,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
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
                  decoration: const InputDecoration(labelText: 'Nom du livre'),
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
                Text('Couleur', style: Theme.of(context).textTheme.labelLarge),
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
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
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
          style: minButton,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('book-save'),
          style: minButton,
          onPressed: _submit,
          child: const Text('Enregistrer'),
        ),
      ],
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
