import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/invoices_source.dart';
import '../data/seen_rate_gaps.dart';
import '../domain/document.dart';
import '../domain/invoice_review.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import 'dashboard_panel.dart' show InvoicesNotes, InvoicesRetry;
import 'invoice_review_tile.dart';

/// « Factures à examiner » : toutes celles dont l'accueil ne montre que les
/// premières. La source est celle de l'accueil : la page n'en ouvre pas d'autre
/// et ne la ferme pas ; seul « Voir plus » lui fait lire des documents plus
/// anciens.
class InvoicesToReviewPage extends StatefulWidget {
  const InvoicesToReviewPage({
    required this.invoices,
    required this.member,
    required this.seenRateGaps,
    required this.onOpen,
    required this.now,
    this.showSeen = false,
    super.key,
  });

  final InvoicesSource invoices;

  /// Fiche à jour du membre : ses droits disent quelles factures montrer.
  final ValueListenable<Member> member;
  final SeenRateGaps seenRateGaps;
  final void Function(Document) onOpen;
  final DateTime Function() now;

  /// Ouvre la page avec les écarts de taux déjà vus.
  final bool showSeen;

  @override
  State<InvoicesToReviewPage> createState() => _InvoicesToReviewPageState();
}

class _InvoicesToReviewPageState extends State<InvoicesToReviewPage> {
  late bool _showSeen = widget.showSeen;

  void _open(Document d) {
    // Un double appui n'ouvre pas deux fois la facture.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    widget.onOpen(d);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Factures à examiner')),
    body: ListenableBuilder(
      listenable: Listenable.merge([
        widget.invoices,
        widget.member,
        widget.seenRateGaps,
      ]),
      builder: (context, _) => _content(widget.invoices.snapshot),
    ),
  );

  Widget _content(InvoicesSnapshot snapshot) {
    final manager = widget.member.value.can(
      Permission.editOrDeleteCash,
      widget.now(),
    );
    final seen = widget.seenRateGaps;
    List<InvoiceReview> reviewWith(bool Function(String paymentId) gapSeen) =>
        invoicesToReview(
          snapshot.documents?.value ?? const [],
          snapshot.byDoc,
          manager: manager,
          gapSeen: gapSeen,
        );
    final review = reviewWith(_showSeen ? (_) => false : seen.hides);
    // Factures dont un écart reste à voir ; les autres sont dites déjà vues.
    final gapToSee = {
      for (final r in _showSeen ? reviewWith(seen.isSeen) : review)
        if (r.reasons.contains(ReviewReason.rateGap)) r.invoice.id,
    };
    final header = <Widget>[
      // La page n'affiche aucun total.
      InvoicesNotes(snapshot, mismatchedCounted: false),
      InvoicesRetry(widget.invoices),
      if (manager)
        Align(
          alignment: Alignment.centerLeft,
          child: FilterChip(
            key: const Key('review-show-seen'),
            label: const Text('Afficher les écarts déjà vus'),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            selected: _showSeen,
            onSelected: (v) => setState(() => _showSeen = v),
          ),
        ),
      if (review.isEmpty)
        Padding(
          key: const Key('review-empty'),
          padding: const EdgeInsets.all(24),
          child: Text(
            snapshot.documents == null
                ? 'Factures non chargées.'
                // Un écart attend peut-être la mémoire de l'appareil.
                : snapshot.partial || manager && !seen.loaded
                ? 'Aucune facture à examiner parmi celles chargées.'
                : 'Aucune facture à examiner.',
            textAlign: TextAlign.center,
          ),
        ),
    ];
    final last = header.length + review.length;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: last + (snapshot.limitReached ? 1 : 0),
          itemBuilder: (context, i) {
            if (i < header.length) return header[i];
            if (i >= last) return _loadMore();
            final r = review[i - header.length];
            return InvoiceReviewTile(
              r,
              key: Key('review-${r.invoice.id}'),
              confirmed: snapshot.paymentsConfirmedFor(r.invoice.id),
              onOpen: _open,
              gapSeen: !gapToSee.contains(r.invoice.id),
            );
          },
        ),
      ),
    );
  }

  Widget _loadMore() => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton(
        key: const Key('review-load-more'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(64, 48)),
        ),
        onPressed: widget.invoices.loadMore,
        child: const Text('Voir plus'),
      ),
    ),
  );
}
