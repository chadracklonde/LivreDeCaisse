import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../domain/link_state.dart';

/// Durée de perte de réseau continue avant d'afficher « Hors ligne » : une
/// coupure d'une seconde ne doit pas faire clignoter le bandeau.
const offlineMentionDelay = Duration(milliseconds: 1500);

/// Bandeau d'état du réseau et des saisies en attente de synchronisation.
/// Invisible en ligne sans opération en attente.
class ConnectionBanner extends StatefulWidget {
  const ConnectionBanner({
    required this.link,
    required this.pendingWrites,
    super.key,
  });

  final Stream<LinkState> link;
  final Stream<int> pendingWrites;

  @override
  State<ConnectionBanner> createState() => _ConnectionBannerState();
}

class _ConnectionBannerState extends State<ConnectionBanner> {
  StreamSubscription<LinkState>? _sub;
  Timer? _timer;

  /// Vrai quand la perte dure depuis [offlineMentionDelay].
  bool _offline = false;

  static String _pending(int n) =>
      n == 1 ? '1 opération en attente.' : '$n opérations en attente.';

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(ConnectionBanner old) {
    super.didUpdateWidget(old);
    if (old.link != widget.link) {
      _timer?.cancel();
      _offline = false;
      _subscribe();
    }
  }

  void _subscribe() {
    unawaited(_sub?.cancel());
    _sub = widget.link.listen(_onLink, onError: (Object _) {});
  }

  void _onLink(LinkState state) {
    if (state == LinkState.offline) {
      // Une perte déjà en cours garde son échéance.
      if (_offline || (_timer?.isActive ?? false)) return;
      _timer = Timer(offlineMentionDelay, () {
        if (mounted) setState(() => _offline = true);
      });
    } else {
      _timer?.cancel();
      if (_offline) setState(() => _offline = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: widget.pendingWrites,
      initialData: 0,
      builder: (context, pendingSnap) {
        final pending = pendingSnap.data ?? 0;
        final String message;
        final Color color;
        if (_offline) {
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
  }
}
