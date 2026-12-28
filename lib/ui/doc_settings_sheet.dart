import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../domain/doc_settings.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import 'directory_pages.dart' show directoryErrorMessage;
import 'discard_dialog.dart';

const _msgNoAccess =
    'Les réglages des documents sont réservés au Directeur et au Chargé des '
    'finances.';
const _msgLabelTooLong = 'La mention ne peut pas dépasser 60 caractères.';
const _msgNotLoaded =
    'Réglages non chargés : lecture impossible pour le moment. '
    'Réessayez plus tard.';

const _msgNotReceived =
    'Réglages pas encore reçus. En attente du réseau… Rien ne sera '
    'enregistré avant leur lecture.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Ouvre la feuille des réglages des documents en bas de l'écran.
Future<void> showDocSettingsSheet(
  BuildContext context, {
  required Member me,
  required String workspaceId,
  required DirectoryRepository directory,
  DateTime Function() now = DateTime.now,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => DocSettingsSheet(
    me: me,
    workspaceId: workspaceId,
    directory: directory,
    now: now,
  ),
);

/// Réglages des documents : montant en lettres par défaut, trait de clôture
/// des lignes vides et mention de signature (60 caractères au plus).
///
/// Réservée à ceux qui gèrent les documents. L'enregistrement ne bloque pas :
/// la feuille se ferme dès la validation, un refus plus tardif s'affiche en
/// message.
class DocSettingsSheet extends StatefulWidget {
  const DocSettingsSheet({
    required this.me,
    required this.workspaceId,
    required this.directory,
    this.now = DateTime.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final DirectoryRepository directory;
  final DateTime Function() now;

  @override
  State<DocSettingsSheet> createState() => _DocSettingsSheetState();
}

class _DocSettingsSheetState extends State<DocSettingsSheet> {
  late final bool _allowed = widget.me.can(
    Permission.manageDocuments,
    widget.now(),
  );
  final _label = TextEditingController();
  StreamSubscription<Loaded<DocSettings?>>? _sub;

  /// Les champs portent des réglages lus (ou confirmés absents) : seulement
  /// alors, on peut enregistrer sans risquer d'écraser les vrais réglages.
  bool _loaded = false;

  /// Illisibles, ou pas encore reçus du serveur (hors ligne, rien en cache).
  bool _failed = false, _unknown = false;

  /// La personne a touché un champ : une lecture plus récente n'y change rien.
  bool _touched = false;
  bool _words = DocSettings.defaults.showWordsDefault;
  bool _strike = DocSettings.defaults.strikeEmptyRows;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!_allowed) return;
    _sub = widget.directory
        .watchSettingsLoaded(widget.workspaceId)
        .listen(
          (l) {
            if (!mounted) return;
            final v = l.value;
            if (v == null && (l.incomplete || l.fromCache)) {
              // Illisibles ou inconnus : jamais présentés comme « non définis ».
              if (!_loaded) {
                setState(() {
                  _failed = l.incomplete;
                  _unknown = !l.incomplete;
                });
              }
              return;
            }
            // Réglages lus, ou absents confirmés par le serveur (valeurs
            // d'origine). Une lecture plus récente (le serveur après le
            // cache) remplit les champs tant qu'on n'y a pas touché.
            if (_touched) return;
            final s = v ?? DocSettings.defaults;
            setState(() {
              _loaded = true;
              _failed = false;
              _unknown = false;
              _words = s.showWordsDefault;
              _strike = s.strikeEmptyRows;
              _label.text = s.signOffLabel;
            });
          },
          onError: (Object _) {
            if (mounted && !_loaded) {
              setState(() {
                _failed = true;
                _unknown = false;
              });
            }
          },
        );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _label.dispose();
    super.dispose();
  }

  void _save() {
    final label = _label.text.trim();
    if (label.length > 60) {
      setState(() => _error = _msgLabelTooLong);
      return;
    }
    final settings = DocSettings(
      showWordsDefault: _words,
      strikeEmptyRows: _strike,
      signOffLabel: label,
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    Future<void> run;
    try {
      run = widget.directory.saveSettings(widget.workspaceId, settings);
    } on Object catch (error) {
      run = Future<void>.error(error);
    }
    unawaited(
      run.then<void>(
        (_) {},
        onError: (Object error) {
          if (messenger == null || !messenger.mounted) return;
          messenger.showSnackBar(
            SnackBar(content: Text(directoryErrorMessage(error))),
          );
        },
      ),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(_msgNoAccess, key: Key('settings-no-access')),
        ),
      );
    }
    final theme = Theme.of(context);
    final Widget body;
    if (_failed) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text(_msgNotLoaded, key: Key('settings-not-loaded')),
      );
    } else if (_unknown && !_loaded) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text(_msgNotReceived, key: Key('settings-not-received')),
      );
    } else if (!_loaded) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: CircularProgressIndicator(
            semanticsLabel: 'Chargement des réglages',
          ),
        ),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            key: const Key('settings-words'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Montant en lettres par défaut'),
            subtitle: const Text(
              'Coché d’office sur chaque nouveau document ; modifiable '
              'document par document.',
            ),
            value: _words,
            onChanged: (v) => setState(() {
              _touched = true;
              _words = v;
            }),
          ),
          SwitchListTile(
            key: const Key('settings-strike'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Barrer les lignes vides du tableau'),
            subtitle: const Text(
              'Un trait de clôture dans la partie vide du tableau.',
            ),
            value: _strike,
            onChanged: (v) => setState(() {
              _touched = true;
              _strike = v;
            }),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('settings-label'),
            controller: _label,
            decoration: InputDecoration(
              labelText: 'Mention de signature',
              helperText: 'Au-dessus des signatures. 60 caractères au plus.',
              helperMaxLines: 2,
              errorText: _error,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {
              _touched = true;
              _error = null;
            }),
          ),
        ],
      );
    }
    return DiscardGuard(
      dirty: () => _touched,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            16 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Réglages des documents',
                style: theme.textTheme.titleLarge,
                semanticsLabel: 'Réglages des documents',
              ),
              const SizedBox(height: 12),
              body,
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      style: _minButton,
                      onPressed: () => Navigator.maybePop(context),
                      child: const Text('Fermer'),
                    ),
                    if (_loaded)
                      FilledButton(
                        key: const Key('settings-save'),
                        style: _minButton,
                        onPressed: _save,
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
}
