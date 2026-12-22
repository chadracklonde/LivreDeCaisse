import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/outbox.dart';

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
/// fermer. Un appui ouvre la liste.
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
                      child: Text(
                        n == 1
                            ? "1 saisie n'a pas été acceptée"
                            : "$n saisies n'ont pas été acceptées",
                        style: TextStyle(color: colors.onErrorContainer),
                      ),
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

/// Saisies refusées par le serveur : chacune reste jusqu'à « Fermer ».
class RefusedEntriesPage extends StatelessWidget {
  const RefusedEntriesPage({
    required this.outbox,
    required this.uid,
    super.key,
  });

  final Outbox outbox;

  /// Seules les saisies de cette personne sont montrées.
  final String uid;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saisies refusées')),
    body: SafeArea(
      child: _RefusedBuilder(
        outbox: outbox,
        uid: uid,
        builder: (context, entries) {
          if (entries.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Aucune saisie refusée',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                "Ces saisies ne sont pas dans le livre. Notez-les ou "
                'refaites-les avant de les fermer.',
              ),
              const SizedBox(height: 8),
              for (final e in entries) _card(context, e),
            ],
          );
        },
      ),
    ),
  );

  Widget _card(BuildContext context, OutboxEntry e) {
    final text = Theme.of(context).textTheme;
    return Card(
      key: ValueKey(e.opId),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(e.label, style: text.titleMedium),
            const SizedBox(height: 4),
            Text(e.bookName, style: text.bodyMedium),
            Text('Datée du ${e.dateLabel}', style: text.bodyMedium),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: Key('refused-close-${e.opId}'),
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                ),
                onPressed: () => unawaited(outbox.dismiss(e.opId)),
                child: const Text('Fermer'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
