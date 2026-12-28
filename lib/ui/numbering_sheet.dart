import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/member.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show dayStart;
import '../domain/permission.dart';
import 'directory_pages.dart' show directoryErrorMessage;
import 'discard_dialog.dart';
import 'offline_notice.dart';

const _msgNoAccess =
    'La numérotation est réservée au Directeur et au Chargé des finances.';
const _msgNeedDigit =
    'Le numéro doit contenir au moins un chiffre, par exemple '
    '0145/DR-RTC-MALI/2026.';
const _msgTooLong = 'Le numéro ne peut pas dépasser 60 caractères.';
const _msgNothing =
    'Aucun numéro à enregistrer. Saisissez un numéro ou fermez cette fenêtre.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Séries numérotées : une par type de document, plus les reçus.
enum _Series {
  invoice(DocType.invoice, 'Factures'),
  proforma(DocType.proforma, 'Factures pro forma'),
  quote(DocType.quote, 'Devis'),
  receipt(null, 'Reçus');

  const _Series(this.type, this.plural);

  /// `null` pour les reçus.
  final DocType? type;
  final String plural;

  String get code => type?.code ?? 'receipt';

  /// Vrai si le numéro doit suivre le modèle officiel.
  bool get official => switch (type) {
    final t? => usesOfficialNumber(t),
    null => true,
  };
}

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

/// Dernier numéro déjà émis pour chaque type de document et pour les reçus : le
/// prochain en prendra le suivant, tant qu'aucun de cette série n'existe.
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
    for (final t in _Series.values) t: TextEditingController(),
  };
  final _errors = <_Series, String>{};
  final _seeds = <_Series, Loaded<String?>>{};
  final _subscriptions = <StreamSubscription<Loaded<String?>>>[];
  final _failed = <_Series>{};
  String? _formError;

  @override
  void initState() {
    super.initState();
    if (!_allowed) return;
    for (final t in _Series.values) {
      _subscriptions.add(
        _watch(t).listen(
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

  Stream<Loaded<String?>> _watch(_Series s) => switch (s.type) {
    final type? => widget.directory.watchSeedLoaded(widget.workspaceId, type),
    null => widget.directory.watchReceiptSeedLoaded(widget.workspaceId),
  };

  Future<void> _write(_Series s, String number) => switch (s.type) {
    final type? => widget.directory.setSeed(
      widget.workspaceId,
      type,
      number,
      widget.me,
    ),
    null => widget.directory.setReceiptSeed(
      widget.workspaceId,
      number,
      widget.me,
    ),
  };

  int get _todayMs => dayStart(widget.now().toLocal()).millisecondsSinceEpoch;

  /// Numéro que prendrait un reçu émis aujourd'hui, d'après la saisie ; `null`
  /// si elle serait refusée.
  String? _nextReceipt() {
    final text = _controllers[_Series.receipt]!.text.trim();
    return text.length <= maxNumberLength && isOfficialNumber(text)
        ? nextOfficialNumber(text, _todayMs)
        : null;
  }

  /// Ce qui empêche d'enregistrer [text] pour [s], ou `null`.
  String? _problem(_Series s, String text) {
    if (text.length > maxNumberLength) return _msgTooLong;
    if (s.official) return officialNumberProblem(text, _todayMs);
    return nextNumber(text, 0) == null ? _msgNeedDigit : null;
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
  (String, bool) _status(_Series t) {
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

  /// Vrai si fermer perdrait un numéro saisi.
  bool _dirty() => _Series.values.any((t) {
    final text = _controllers[t]!.text.trim();
    return text.isNotEmpty && text != _seeds[t]?.value;
  });

  void _save() {
    final writes = <_Series, String>{};
    final errors = <_Series, String>{};
    for (final t in _Series.values) {
      final text = _controllers[t]!.text.trim();
      // Déjà enregistré, un numéro à un ancien format reste valable.
      if (text.isEmpty || text == _seeds[t]?.value) continue;
      if (_problem(t, text) case final problem?) {
        errors[t] = problem;
      } else {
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
        run = _write(e.key, e.value);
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
    return DiscardGuard(
      dirty: _dirty,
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
                'Numérotation des documents',
                style: theme.textTheme.titleLarge,
                semanticsLabel: 'Numérotation des documents',
              ),
              const SizedBox(height: 8),
              const Text(
                'Saisissez le dernier numéro déjà émis pour chaque type de '
                'document et pour les reçus : le prochain prendra le suivant. '
                "Ce numéro ne sert que tant qu'aucun document de ce type, ou "
                "aucun reçu, n'existe dans l'application ; ensuite, il est "
                'ignoré. '
                'Laissez vide pour ne rien changer.',
              ),
              for (final t in _Series.values) ...[
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(t.plural, style: theme.textTheme.titleMedium),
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
                    labelText: t == _Series.receipt
                        ? 'Dernier numéro de reçu utilisé'
                        : 'Dernier numéro déjà émis',
                    // Posé dans le champ, ce libellé plus long serait coupé.
                    floatingLabelBehavior: t == _Series.receipt
                        ? FloatingLabelBehavior.always
                        : null,
                    hintText: t.official
                        ? officialNumberExample(_todayMs)
                        : '0145/DR-RTC-MALI/2026',
                    helperText: t == _Series.receipt
                        ? 'Le prochain reçu prendra le numéro suivant.'
                        : null,
                    helperMaxLines: 4,
                    errorText: _errors[t],
                    errorMaxLines: 10,
                    border: const OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.next,
                  onChanged: (_) => setState(() {
                    _errors.remove(t);
                    _formError = null;
                  }),
                ),
              ],
              if (_nextReceipt() case final next?) ...[
                const SizedBox(height: 8),
                Text('Prochain : $next', key: const Key('seed-next-receipt')),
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
                      onPressed: () => Navigator.maybePop(context),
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
      ),
    );
  }
}
