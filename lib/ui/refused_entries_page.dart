import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/outbox.dart';
import '../domain/member.dart';
import '../domain/role.dart';

const _msgRefused =
    "Cette saisie n'est pas dans le livre. Notez-la ou refaites-la avant de "
    'la fermer.';
const _msgMoveRefused =
    "Cette copie n'est pas dans le livre et l'originale n'a pas été supprimée. "
    'Refaites le déplacement si besoin.';
const _msgOccurrenceRefused =
    "Cette échéance n'est pas dans le livre. Validez-la de nouveau dans "
    '« Récurrences », si elle y est encore à traiter.';
const _msgChangeRefused =
    "Cette modification n'a pas été enregistrée. Ouvrez l'écriture, vérifiez, "
    'puis recommencez si besoin.';
const _msgPaymentRefused =
    "Cette écriture n'a pas été acceptée : ni la facture ni le livre n'ont "
    'changé. Ouvrez la facture, vérifiez, puis refaites-la si besoin.';

const _msgReceiptRefused =
    "Ce reçu n'existe pas. Si vous avez remis un PDF provisoire au client, "
    "prévenez-le. Vérifiez d'abord qu'un autre reçu n'a pas été émis pour ce "
    'paiement.';

/// Règle d'envoi d'un intérim, pour un délai de [days] jours après la fin.
String _interimRule(int days) {
  final until = days == 0
      ? 'si elles sont envoyées avant la fin'
      : graceText(days);
  return 'les saisies faites pendant votre période sont acceptées, $until. '
      'Remettez-la à un responsable.';
}

const _msgToVerify =
    "À vérifier : vous n'avez plus accès à ce livre. Demandez au Directeur si "
    'cette saisie y figure.';

/// Vrai si aucune saisie de la liste n'est refusée à coup sûr.
bool _onlyToVerify(List<OutboxEntry> entries) =>
    entries.isNotEmpty && entries.every((e) => e.toVerify);

/// Refus de [outbox] pour la personne [uid] : liste actuelle, puis suivie.
class _RefusedBuilder extends StatefulWidget {
  const _RefusedBuilder({
    required this.outbox,
    required this.uid,
    required this.builder,
  });

  final Outbox outbox;
  final String uid;
  final Widget Function(BuildContext, List<OutboxEntry>) builder;

  @override
  State<_RefusedBuilder> createState() => _RefusedBuilderState();
}

class _RefusedBuilderState extends State<_RefusedBuilder> {
  late final Stream<List<OutboxEntry>> _changes = widget.outbox.refusedChanges;

  @override
  Widget build(BuildContext context) => StreamBuilder<List<OutboxEntry>>(
    stream: _changes,
    initialData: widget.outbox.refused,
    builder: (context, snap) => widget.builder(context, [
      for (final e in snap.data!)
        if (e.byUid == widget.uid) e,
    ]),
  );
}

/// Bandeau « N saisies n'ont pas été acceptées », tant qu'il en reste une à
/// fermer ; « N saisies à vérifier » si aucune n'est refusée à coup sûr. Un
/// appui ouvre la liste.
class RefusedEntriesBanner extends StatelessWidget {
  const RefusedEntriesBanner({
    required this.outbox,
    required this.uid,
    required this.onOpen,
    super.key,
  });

  final Outbox outbox;
  final String uid;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => _RefusedBuilder(
    outbox: outbox,
    uid: uid,
    builder: (context, entries) {
      final n = entries.length;
      if (n == 0) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      return Material(
        key: const Key('refused-banner'),
        color: colors.errorContainer,
        child: Semantics(
          button: true,
          liveRegion: true,
          child: InkWell(
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline, color: colors.onErrorContainer),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(switch ((_onlyToVerify(entries), n)) {
                        (true, 1) => '1 saisie à vérifier',
                        (true, _) => '$n saisies à vérifier',
                        (false, 1) => "1 saisie n'a pas été acceptée",
                        (false, _) => "$n saisies n'ont pas été acceptées",
                      }, style: TextStyle(color: colors.onErrorContainer)),
                    ),
                    Icon(Icons.chevron_right, color: colors.onErrorContainer),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Saisies refusées par le serveur, ou à vérifier : chacune reste jusqu'à « Fermer ».
class RefusedEntriesPage extends StatelessWidget {
  const RefusedEntriesPage({
    required this.outbox,
    required this.uid,
    this.me,
    this.onOpenInvoice,
    this.now = DateTime.now,
    super.key,
  });

  final Outbox outbox;

  /// Seules les saisies de cette personne sont montrées.
  final String uid;

  /// Sa fiche : une période d'intérim peut expliquer un refus.
  final Member? me;

  /// Ouvre la facture d'un paiement ou d'un reçu refusé.
  final void Function(String docId)? onOpenInvoice;
  final DateTime Function() now;

  /// Ce que l'intérim explique du refus de [e], ou `null`.
  String? _interimNote(OutboxEntry e) {
    final m = me;
    if (m == null || m.role != Role.caissierInterim || e.toVerify) return null;
    final until = m.interimUntil, deadline = m.interimSyncDeadline;
    if (until == null || deadline == null) return null;
    final inPeriod = m.interimActiveAt(
      DateTime.fromMillisecondsSinceEpoch(e.firedAtMs, isUtc: true),
    );
    final today = now();
    if (inPeriod && today.isBefore(deadline)) return null;
    // Une saisie d'avant la période peut être refusée pendant celle-ci.
    return today.isBefore(until)
        ? 'Seules ${_interimRule(m.graceDays)}'
        : 'Votre intérim est terminé : seules ${_interimRule(m.graceDays)}';
  }

  @override
  Widget build(BuildContext context) => _RefusedBuilder(
    outbox: outbox,
    uid: uid,
    builder: (context, entries) => Scaffold(
      appBar: AppBar(
        title: Text(
          _onlyToVerify(entries) ? 'Saisies à vérifier' : 'Saisies refusées',
        ),
      ),
      body: SafeArea(
        child: entries.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Aucune saisie refusée',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [for (final e in entries) _card(context, e)],
              ),
      ),
    ),
  );

  Widget _card(BuildContext context, OutboxEntry e) {
    final text = Theme.of(context).textTheme;
    final interim = _interimNote(e);
    final docId = e.docId, open = onOpenInvoice;
    const button = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return Card(
      key: ValueKey(e.opId),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              !e.receipt
                  ? e.label
                  : e.toVerify
                  ? 'Reçu à vérifier'
                  : 'Reçu refusé',
              style: text.titleMedium,
            ),
            const SizedBox(height: 4),
            if (e.bookName.isNotEmpty) Text(e.bookName, style: text.bodyMedium),
            // Un reçu donne sa date avec ses autres champs.
            if (!e.receipt)
              Text('Datée du ${e.dateLabel}', style: text.bodyMedium),
            if (e.details case final details?)
              Text(
                details,
                key: Key('refused-details-${e.opId}'),
                style: text.bodyMedium,
              ),
            const SizedBox(height: 4),
            Text(
              e.toVerify
                  ? e.notice ?? _msgToVerify
                  : e.change != null
                  ? _msgChangeRefused
                  : e.move != null
                  ? _msgMoveRefused
                  : e.receipt
                  ? _msgReceiptRefused
                  : e.isOccurrence
                  ? _msgOccurrenceRefused
                  : docId != null
                  ? _msgPaymentRefused
                  : _msgRefused,
              style: text.bodyMedium,
            ),
            if (interim != null) ...[
              const SizedBox(height: 4),
              Text(interim, style: text.bodyMedium),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                children: [
                  if (docId != null && open != null)
                    TextButton(
                      key: Key('refused-open-invoice-${e.opId}'),
                      style: button,
                      onPressed: () => open(docId),
                      child: const Text('Ouvrir la facture'),
                    ),
                  TextButton(
                    key: Key('refused-close-${e.opId}'),
                    style: button,
                    onPressed: () => unawaited(outbox.dismiss(e.opId)),
                    child: const Text('Fermer'),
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
