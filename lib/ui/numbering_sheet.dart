import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/member.dart';
import '../domain/numbering.dart';
import '../domain/permission.dart';
import 'directory_pages.dart' show directoryErrorMessage;
import 'offline_notice.dart';

const _msgNoAccess =
    'La numérotation est réservée au Directeur et au Chargé des finances.';
const _msgNeedDigit =
    'Le numéro doit contenir au moins un chiffre, par exemple '
    '145/DR-RTCMALI/2026.';
const _msgTooLong = 'Le numéro ne peut pas dépasser 60 caractères.';
const _msgNothing =
    'Aucun numéro à enregistrer. Saisissez un numéro ou fermez cette fenêtre.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

String _plural(DocType t) => switch (t) {
  DocType.invoice => 'Factures',
  DocType.proforma => 'Factures pro forma',
  DocType.quote => 'Devis',
};

/// Ouvre la feuille de numérotation en bas de l'écran.
Future<void> showNumberingSheet(
  BuildContext context, {
  required Member me,
  required String workspaceId,
  required DirectoryRepository directory,
  DateTime Function() now = DateTime.now,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => NumberingSheet(
    me: me,
    workspaceId: workspaceId,
    directory: directory,
    now: now,
  ),
);

/// Dernier numéro déjà émis pour chaque type de document : le prochain
/// document en prendra le suivant, tant qu'aucun document de ce type n'existe.
///
/// Réservée à ceux qui gèrent les documents : pour les autres, la feuille
/// n'affiche qu'un message et ne lit rien. L'enregistrement ne bloque pas :
/// hors ligne, le dépôt ne répond qu'au retour du réseau ; la feuille se ferme
/// dès la validation et un refus plus tardif s'affiche en message.
class NumberingSheet extends StatefulWidget {
  const NumberingSheet({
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
  State<NumberingSheet> createState() => _NumberingSheetState();
}

class _NumberingSheetState extends State<NumberingSheet> {
  late final bool _allowed = widget.me.can(
    Permission.manageDocuments,
    widget.now(),
  );
  final _controllers = {
    for (final t in DocType.values) t: TextEditingController(),
  };
  final _errors = <DocType, String>{};
  final _seeds = <DocType, Loaded<String?>>{};
  final _subscriptions = <StreamSubscription<Loaded<String?>>>[];
  final _failed = <DocType>{};
  String? _formError;

  @override
  void initState() {
    super.initState();
    if (!_allowed) return;
    for (final t in DocType.values) {
      _subscriptions.add(
        widget.directory
            .watchSeedLoaded(widget.workspaceId, t)
            .listen(
              (l) {
                if (!mounted) return;
                setState(() {
                  _seeds[t] = l;
                  _failed.remove(t);
                });
              },
              onError: (Object _) {
                if (mounted) setState(() => _failed.add(t));
              },
            ),
      );
    }
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Ce que la feuille dit du numéro de départ : jamais « pas défini » tant
  /// qu'on ne sait pas.
  (String, bool) _status(DocType t) {
    if (_failed.contains(t)) {
      return ('Numéro de départ illisible pour le moment.', false);
    }
    final seed = _seeds[t];
    if (seed == null) return ('Lecture en cours…', false);
    if (seed.incomplete) {
      return ('Numéro de départ illisible pour le moment.', false);
    }
    final value = seed.value;
    if (value != null) {
      return ('Numéro de départ actuel : $value', seed.fromCache);
    }
    if (seed.fromCache) {
      return ('Pas encore reçu. En attente du réseau…', false);
    }
    return ('Aucun numéro de départ enregistré.', false);
  }

  void _save() {
    final writes = <DocType, String>{};
    final errors = <DocType, String>{};
    for (final t in DocType.values) {
      final text = _controllers[t]!.text.trim();
      if (text.isEmpty) continue;
      if (text.length > maxNumberLength) {
        errors[t] = _msgTooLong;
      } else if (nextNumber(text, 0) == null) {
        errors[t] = _msgNeedDigit;
      } else if (text != _seeds[t]?.value) {
        writes[t] = text;
      }
    }
    setState(() {
      _errors
        ..clear()
        ..addAll(errors);
      _formError = errors.isEmpty && writes.isEmpty ? _msgNothing : null;
    });
    if (errors.isNotEmpty || writes.isEmpty) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    for (final e in writes.entries) {
      Future<void> run;
      try {
        run = widget.directory.setSeed(
          widget.workspaceId,
          e.key,
          e.value,
          widget.me,
        );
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
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(_msgNoAccess, key: Key('numbering-no-access')),
        ),
      );
    }
    final theme = Theme.of(context);
    return SafeArea(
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
              'Numérotation des documents',
              style: theme.textTheme.titleLarge,
              semanticsLabel: 'Numérotation des documents',
            ),
            const SizedBox(height: 8),
            const Text(
              'Saisissez le dernier numéro déjà émis pour chaque type : le '
              'prochain document prendra le suivant. Ce numéro ne sert que '
              "tant qu'aucun document de ce type n'existe dans l'application. "
              'Laissez vide pour ne rien changer.',
            ),
            for (final t in DocType.values) ...[
              const SizedBox(height: 20),
              Semantics(
                header: true,
                child: Text(_plural(t), style: theme.textTheme.titleMedium),
              ),
              const SizedBox(height: 4),
              Builder(
                builder: (context) {
                  final (text, cached) = _status(t);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(text, key: Key('seed-status-${t.code}')),
                      if (cached) const OfflineNotice(),
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
              TextField(
                key: Key('seed-${t.code}'),
                controller: _controllers[t],
                decoration: InputDecoration(
                  labelText: 'Dernier numéro déjà émis',
                  hintText: '145/DR-RTCMALI/2026',
                  errorText: _errors[t],
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {
                  _errors.remove(t);
                  _formError = null;
                }),
              ),
            ],
            if (_formError != null) ...[
              const SizedBox(height: 12),
              Text(
                _formError!,
                key: const Key('numbering-form-error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 20),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    style: _minButton,
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Fermer'),
                  ),
                  FilledButton(
                    key: const Key('numbering-save'),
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
    );
  }
}
