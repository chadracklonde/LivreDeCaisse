import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/loaded.dart';
import '../data/seen_cancellations.dart';
import '../domain/book.dart';
import '../domain/member.dart' show dateFromMs;
import '../domain/money.dart';
import '../domain/payment.dart';
import 'offline_notice.dart';
import 'rate_sheet.dart' show formatRateDate;

/// Au-delà, l'heure de l'appareil est montrée à côté de celle du serveur : elle
/// a pu être reculée, ou l'annulation est partie longtemps après.
const _clockGap = Duration(minutes: 5);

/// Paiements annulés des [cancelledWindowDays] derniers jours, pour le Directeur
/// et le Chargé des finances. Ouvrir la page marque vues les lignes affichées.
class CancelledPaymentsPage extends StatefulWidget {
  const CancelledPaymentsPage({
    required this.cancelled,
    required this.seen,
    required this.books,
    required this.onOpenInvoice,
    super.key,
  });

  final ValueListenable<Loaded<List<Payment>>?> cancelled;
  final SeenCancellations seen;

  /// Livres ouverts au lecteur, pour les nommer.
  final Stream<Loaded<List<Book>>> Function() books;
  final void Function(String docId) onOpenInvoice;

  @override
  State<CancelledPaymentsPage> createState() => _CancelledPaymentsPageState();
}

class _CancelledPaymentsPageState extends State<CancelledPaymentsPage> {
  /// À voir quand la page les a montrées : signalées tant qu'elle est ouverte.
  final _fresh = <String>{};
  Loaded<List<Book>>? _books;
  late final StreamSubscription<Loaded<List<Book>>> _booksSub;

  @override
  void initState() {
    super.initState();
    widget.cancelled.addListener(_onList);
    _booksSub = widget.books().listen(
      (l) => setState(() => _books = l),
      // Sans les livres, leur nom manque : la ligne le dit.
      onError: (Object _) {},
    );
  }

  /// Appelé aussi quand la page redevient visible, à la fermeture de la
  /// facture qui la recouvrait.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _markSeen();
  }

  @override
  void dispose() {
    widget.cancelled.removeListener(_onList);
    unawaited(_booksSub.cancel());
    super.dispose();
  }

  void _onList() {
    setState(() {});
    _markSeen();
  }

  void _markSeen() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    // Après l'image en cours : la coquille se redessine quand la liste change.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_mark()));
  }

  Future<void> _mark() async {
    final seen = widget.seen;
    await seen.load();
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final loaded = widget.cancelled.value;
    if (loaded == null) return;
    final ids = [for (final p in loaded.value) p.id];
    final fresh = [
      for (final p in loaded.value)
        if (p.cancelledByUid != seen.uid && !seen.isSeen(p.id)) p.id,
    ];
    if (fresh.isNotEmpty) setState(() => _fresh.addAll(fresh));
    // Une liste incomplète ne dit pas ce qui est sorti de la fenêtre.
    final sure = !loaded.fromCache && loaded.skipped == 0;
    await seen.markSeen(ids, keep: sure ? ids : [...ids, ...seen.ids]);
  }

  void _open(Payment p) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    widget.onOpenInvoice(p.docId);
  }

  String _bookName(String id) {
    final loaded = _books;
    for (final b in loaded?.value ?? const <Book>[]) {
      if (b.id == id) return 'Livre « ${b.name} »';
    }
    final sure =
        loaded != null &&
        !loaded.fromCache &&
        !loaded.incomplete &&
        loaded.skipped == 0;
    return sure ? 'Autre livre' : 'Livre non chargé';
  }

  /// L'heure du serveur fait foi ; celle de l'appareil ne sert que sans elle,
  /// ou pour montrer qu'elle s'en écarte.
  static List<String> _when(Payment p) {
    final device = dateFromMs(p.cancelledAtMs), server = p.cancelStampedAt;
    if (server == null) {
      return [
        if (device != null)
          'le ${formatRateDate(device)} '
              "(date de l'appareil, pas encore envoyée)",
      ];
    }
    return [
      'le ${formatRateDate(server)}',
      if (device != null && server.difference(device).abs() > _clockGap)
        "Date de l'appareil : ${formatRateDate(device)}",
    ];
  }

  @override
  Widget build(BuildContext context) {
    final loaded = widget.cancelled.value;
    final list = loaded?.value ?? const <Payment>[];
    final header = <Widget>[
      if (loaded != null && loaded.fromCache) const OfflineNotice(),
      if (loaded != null && loaded.skipped > 0)
        Text(
          '${loaded.skipped} annulation(s) illisible(s) ignorée(s) : la liste '
          'est incomplète.',
          key: const Key('cancelled-skipped'),
        ),
      if (cancellationsCapped(loaded))
        const Text(
          'Les $cancelledLimit plus récentes ; les autres sont sur la fiche de '
          'chaque facture.',
          key: Key('cancelled-capped'),
        ),
      if (list.isEmpty)
        if (loaded == null || loaded.fromCache)
          const _Message(
            'Annulations non chargées. En attente du réseau…',
            key: Key('cancelled-not-loaded'),
          )
        else if (loaded.skipped == 0)
          const _Message(
            'Aucun paiement annulé depuis $cancelledWindowDays jours.',
          ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Paiements annulés')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: header.length + list.length,
            itemBuilder: (context, i) => i < header.length
                ? header[i]
                : _row(context, list[i - header.length]),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, Payment p) {
    final theme = Theme.of(context);
    final who = p.cancelledByName ?? 'Auteur inconnu';
    final [at, ...device] = switch (_when(p)) {
      [] => ['à une date inconnue'],
      final lines => lines,
    };
    return MergeSemantics(
      child: Card(
        key: Key('cancelled-${p.id}'),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _open(p),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_fresh.contains(p.id))
                  Text(
                    'Nouveau',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                Text(
                  formatMoney(p.amountCents, p.currency),
                  style: theme.textTheme.titleMedium,
                ),
                Text('Facture n° ${p.docNumber}'),
                Text(
                  'Annulé par $who'
                  '${p.cancelledAsInterim ?? false ? ' (intérim)' : ''} $at',
                ),
                for (final line in device) Text(line),
                Text('Motif : ${p.cancelReason ?? 'non indiqué'}'),
                Text(_bookName(p.bookId)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(text, textAlign: TextAlign.center),
  );
}
