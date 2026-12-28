import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/loaded.dart';
import '../data/rate_repository.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import 'discard_dialog.dart';
import 'offline_notice.dart';

/// Longueur maximale de la note d'un taux.
const int maxRateNoteLength = 200;

const _msgNoRate = 'Taux du jour non fixé';
const _msgRateRequired = 'Saisissez le taux du jour.';
const _msgRateInvalid =
    'Taux invalide : saisissez un nombre positif, avec deux décimales au plus.';
const _msgRateTooHigh = 'Le taux ne peut pas dépasser 100 000 FC.';
const _msgNoteTooLong = 'La note ne peut pas dépasser 200 caractères.';

/// Texte du taux (`1 USD = 2 845,50 FC`) ou `Taux du jour non fixé`.
String rateLabel(ExchangeRate? rate) => rate == null
    ? _msgNoRate
    : '1 USD = ${formatMoney(rate.rateX100, Currency.cdf)}';

/// Lit un taux saisi (virgule ou point, deux décimales au plus) et retourne
/// le taux ×100 (`2845,50` → `284550`), ou `null` si la saisie est invalide,
/// nulle ou supérieure à [maxRateX100].
///
/// [parseAmount] lit déjà la saisie en centièmes : le résultat est le taux ×100.
int? parseRate(String input) {
  final x100 = parseAmount(input, Currency.cdf);
  if (x100 == null || x100 > maxRateX100) return null;
  return x100;
}

/// Date et heure locales en français : `21/12/2026 à 14:05`.
String formatRateDate(DateTime? at) {
  if (at == null) return 'Envoi en cours…';
  final d = at.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year} à '
      '${two(d.hour)}:${two(d.minute)}';
}

/// Message français pour une erreur d'enregistrement du taux.
String rateSaveErrorMessage(Object error) {
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return "Action refusée : vous n'avez pas le droit de fixer le taux.";
      case 'unavailable':
        return 'Connexion indisponible. Réessayez au retour du réseau.';
    }
  }
  if (error is ArgumentError) {
    return 'Taux refusé : il doit être compris entre 0,01 et 100 000 FC.';
  }
  return "L'enregistrement du taux a échoué. Réessayez.";
}

/// Badge du taux du jour, avec un bouton de modification si [canEdit].
class RateBadge extends StatelessWidget {
  const RateBadge({
    required this.current,
    required this.canEdit,
    required this.onEdit,
    super.key,
  });

  final Stream<Loaded<ExchangeRate?>> current;
  final bool canEdit;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Loaded<ExchangeRate?>>(
      stream: current,
      builder: (context, snap) {
        final loaded = snap.data;
        final fromCache = loaded?.fromCache ?? false;
        final label = snap.hasError
            ? 'Taux du jour indisponible'
            : loaded == null
            ? 'Chargement du taux…'
            : fromCache && loaded.value == null
            ? msgRateNotReceived
            : rateLabel(loaded.value);
        final badge = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                label: 'Taux du jour : $label',
                excludeSemantics: true,
                child: Text(
                  label,
                  key: const Key('rate-badge-text'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ),
            if (canEdit)
              IconButton(
                key: const Key('rate-edit'),
                tooltip: 'Modifier le taux du jour',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: const Icon(Icons.edit),
                onPressed: onEdit,
              ),
          ],
        );
        if (!fromCache) return badge;
        // Côte à côte si possible : couché, un téléphone a peu de hauteur.
        return Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [badge, const OfflineNotice(maxLines: 1)],
        );
      },
    );
  }
}

class _RateDraft {
  const _RateDraft(this.rateX100, this.note);
  final int rateX100;
  final String note;
}

/// Ouvre la feuille du taux du jour : historique pour tous, saisie pour ceux
/// qui ont le droit de fixer le taux.
///
/// L'enregistrement ne bloque pas : la feuille se ferme dès la validation et,
/// si l'envoi échoue plus tard, un message s'affiche sur l'écran appelant.
Future<void> showRateSheet(
  BuildContext context, {
  required RateRepository rates,
  required String workspaceId,
  required Member me,
  DateTime Function()? now,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final canEdit = me.can(Permission.setExchangeRate, (now ?? DateTime.now)());
  final draft = await showModalBottomSheet<_RateDraft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _RateSheet(
      history: rates.watchHistoryLoaded(workspaceId),
      canEdit: canEdit,
    ),
  );
  if (draft == null) return;

  final Future<void> pending;
  try {
    pending = rates.setRate(workspaceId, me, draft.rateX100, note: draft.note);
  } on ArgumentError catch (error) {
    _report(messenger, error);
    return;
  }
  // Non bloquant : on n'attend pas la réponse du serveur.
  unawaited(
    pending.then<void>(
      (_) {},
      onError: (Object error) => _report(messenger, error),
    ),
  );
}

void _report(ScaffoldMessengerState? messenger, Object error) {
  if (messenger == null || !messenger.mounted) return;
  messenger.showSnackBar(SnackBar(content: Text(rateSaveErrorMessage(error))));
}

class _RateSheet extends StatefulWidget {
  const _RateSheet({required this.history, required this.canEdit});

  final Stream<Loaded<List<ExchangeRate>>> history;
  final bool canEdit;

  @override
  State<_RateSheet> createState() => _RateSheetState();
}

class _RateSheetState extends State<_RateSheet> {
  final _formKey = GlobalKey<FormState>();
  final _rate = TextEditingController();
  final _note = TextEditingController();
  bool _submitted = false;

  @override
  void dispose() {
    _rate.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _validateRate(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return _msgRateRequired;
    if (parseRate(text) != null) return null;
    final x100 = parseAmount(text, Currency.cdf);
    return x100 != null ? _msgRateTooHigh : _msgRateInvalid;
  }

  String? _validateNote(String? value) =>
      (value ?? '').trim().length > maxRateNoteLength ? _msgNoteTooLong : null;

  bool _dirty() => _rate.text.trim().isNotEmpty || _note.text.trim().isNotEmpty;

  void _submit() {
    if (_submitted) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    _submitted = true;
    Navigator.of(context)
        .pop(_RateDraft(parseRate(_rate.text)!, _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DiscardGuard(
      dirty: _dirty,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                Text('Taux du jour', style: theme.textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                  'Francs congolais (FC) pour 1 dollar (USD).',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                if (widget.canEdit) ...[
                  Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFormField(
                          key: const Key('rate-input'),
                          controller: _rate,
                          decoration: const InputDecoration(
                            labelText: 'Nouveau taux (FC pour 1 USD)',
                            hintText: '2 845,50',
                          ),
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          textInputAction: TextInputAction.next,
                          validator: _validateRate,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const Key('rate-note'),
                          controller: _note,
                          decoration: const InputDecoration(
                            labelText: 'Note (facultative)',
                          ),
                          maxLength: maxRateNoteLength,
                          validator: _validateNote,
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton(
                            key: const Key('rate-save'),
                            style: const ButtonStyle(
                              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                            ),
                            onPressed: _submit,
                            child: const Text('Enregistrer'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 32),
                ],
                Text('Historique', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                StreamBuilder<Loaded<List<ExchangeRate>>>(
                  stream: widget.history,
                  builder: (context, snap) {
                    if (snap.hasError) {
                      return const Text(
                        "L'historique des taux est indisponible. Réessayez plus tard.",
                      );
                    }
                    final loaded = snap.data;
                    if (loaded == null) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final items = loaded.value;
                    if (loaded.fromCache && items.isEmpty) {
                      return const Text(msgNotReceived);
                    }
                    if (items.isEmpty) {
                      return const Text("Aucun taux n'a encore été fixé.");
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (loaded.fromCache) const OfflineNotice(),
                        for (final r in items) _HistoryTile(rate: r),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.rate});

  final ExchangeRate rate;

  @override
  Widget build(BuildContext context) {
    final who = rate.setByName.isEmpty ? 'Inconnu' : rate.setByName;
    final sub = [
      '$who, ${formatRateDate(rate.at)}',
      if (rate.note.isNotEmpty) rate.note,
    ].join('\n');
    return ListTile(
      key: Key('rate-${rate.id}'),
      contentPadding: EdgeInsets.zero,
      minVerticalPadding: 8,
      title: Text(rateLabel(rate)),
      subtitle: Text(sub),
    );
  }
}
