import 'package:material_ui/material_ui.dart';

import '../domain/link_state.dart';

/// Bandeau d'état du réseau et des saisies en attente de synchronisation.
/// Invisible en ligne sans opération en attente.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({
    required this.link,
    required this.pendingWrites,
    super.key,
  });

  final Stream<LinkState> link;
  final Stream<int> pendingWrites;

  static String _pending(int n) =>
      n == 1 ? '1 opération en attente.' : '$n opérations en attente.';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<LinkState>(
      stream: link,
      initialData: LinkState.online,
      builder: (context, linkSnap) {
        return StreamBuilder<int>(
          stream: pendingWrites,
          initialData: 0,
          builder: (context, pendingSnap) {
            final state = linkSnap.data ?? LinkState.online;
            final pending = pendingSnap.data ?? 0;
            final String message;
            final Color color;
            if (state == LinkState.offline) {
              const offline =
                  'Hors ligne — vos saisies seront synchronisées dès le retour du réseau.';
              message = pending > 0 ? '$offline ${_pending(pending)}' : offline;
              color = Colors.orange.shade100;
            } else if (pending > 0) {
              message = 'Synchronisation en cours… ${_pending(pending)}';
              color = Colors.blue.shade100;
            } else {
              return const SizedBox.shrink();
            }
            return Container(
              width: double.infinity,
              color: color,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(message),
            );
          },
        );
      },
    );
  }
}
