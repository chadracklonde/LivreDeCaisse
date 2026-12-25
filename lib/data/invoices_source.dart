import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/document.dart';
import '../domain/payment.dart';
import '../domain/settlement.dart';
import 'document_repository.dart';
import 'loaded.dart';
import 'payment_repository.dart';

/// Répartit [ids] en groupes de [size] au plus, sans toucher aux groupes déjà
/// formés : un identifiant nouveau complète le dernier, puis en ouvre d'autres.
/// Un identifiant qui n'est plus demandé garde sa place, car changer un groupe
/// le fait relire en entier.
List<List<String>> stableChunks(
  List<List<String>> current,
  Iterable<String> ids, {
  int size = PaymentRepository.maxDocIds,
}) {
  final result = [
    for (final c in current) [...c],
  ];
  final known = {for (final c in current) ...c};
  for (final id in ids) {
    if (!known.add(id)) continue;
    if (result.isEmpty || result.last.length >= size) result.add([]);
    result.last.add(id);
  }
  return result;
}

/// Documents et paiements reçus à un instant, avec leur degré de certitude.
class InvoicesSnapshot {
  const InvoicesSnapshot({
    required this.documents,
    required this.byDoc,
    required this.limit,
    required this.failed,
    required this.stale,
    required this.limitReached,
    required this.paymentsConfirmed,
    required this.partial,
    required this.paymentsAnswered,
    this.canRetry = false,
    this._confirmedIds = const {},
  });

  /// Derniers documents reçus ; `null` avant la première réponse.
  final Loaded<List<Document>>? documents;

  /// Paiements par facture, annulés compris, du plus ancien au plus récent. Une
  /// facture absente n'a aucun paiement **connu** : voir [paymentsConfirmedFor].
  final Map<String, List<Payment>> byDoc;

  /// Limite qui a produit [documents] ; « Voir plus » ne la change qu'à la
  /// réponse.
  final int limit;

  /// La première lecture des documents a échoué : il n'y a rien à montrer.
  final bool failed;

  /// Une lecture a échoué alors que des documents étaient déjà là.
  final bool stale;

  /// Des documents plus anciens peuvent exister au-delà de [limit].
  final bool limitReached;

  /// Vrai si le serveur a confirmé les paiements de toutes les factures, sans
  /// en trouver d'illisible.
  final bool paymentsConfirmed;

  /// Un total calculé d'ici peut être faux : il manque peut-être des documents
  /// ou des paiements.
  final bool partial;

  /// Chaque groupe de paiements a répondu, du cache ou du serveur, ou échoué.
  /// Avant, « non confirmé » veut seulement dire « pas encore lu ».
  final bool paymentsAnswered;

  /// Une lecture a échoué, et [InvoicesSource.retry] peut la refaire.
  final bool canRetry;

  final Set<String> _confirmedIds;

  /// Il peut manquer des documents, ou en rester de périmés, sans compter ceux
  /// d'au-delà de [limit].
  bool get documentsUncertain {
    final l = documents;
    return l == null || stale || l.fromCache || l.incomplete || l.skipped > 0;
  }

  /// En retard à coup sûr : paiements confirmés, et aucun imputé dans une autre
  /// devise que celle de la facture. De l'argent est alors entré, et « en
  /// retard » serait peut-être faux. [s] est le règlement de [invoice].
  bool isLate(Document invoice, Settlement s, int todayMs) =>
      paymentsConfirmedFor(invoice.id) &&
      !s.mismatched &&
      isOverdue(invoice, s, todayMs);

  /// Même certitude que [paymentsConfirmed], pour la seule facture [docId].
  bool paymentsConfirmedFor(String docId) => _confirmedIds.contains(docId);
}

/// Paiements d'un groupe de factures.
class _Group {
  _Group(this.ids, this.last);

  final List<String> ids;
  StreamSubscription<Loaded<List<Payment>>>? sub;
  Loaded<List<Payment>>? last;
  bool failed = false;

  bool get confirmed {
    final l = last;
    return !failed &&
        l != null &&
        !l.fromCache &&
        !l.incomplete &&
        l.skipped == 0;
  }
}

/// Factures et paiements réunis : une seule source pour la liste et l'accueil.
///
/// Les paiements sont suivis par groupes de factures, jamais facture par
/// facture : 150 documents coûtent six abonnements au plus.
class InvoicesSource extends ChangeNotifier {
  InvoicesSource({
    required this.documents,
    required this.payments,
    required this.workspaceId,
    int limit = pageSize,
  }) : _limit = limit,
       _loadedLimit = limit;

  /// Nombre de documents lus d'un coup, et ajoutés par [loadMore].
  static const pageSize = 150;

  final DocumentRepository documents;
  final PaymentRepository payments;
  final String workspaceId;

  /// Limite demandée, et limite qui a produit [_loaded].
  int _limit, _loadedLimit;
  Loaded<List<Document>>? _loaded;
  bool _failed = false, _stale = false, _started = false, _disposed = false;
  StreamSubscription<Loaded<List<Document>>>? _sub;
  final _groups = <_Group>[];
  InvoicesSnapshot? _snapshot;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    _watchDocuments();
  }

  /// Lit [pageSize] documents de plus ; ceux déjà reçus restent en attendant.
  void loadMore() {
    if (_disposed) return;
    _started = true;
    _limit += pageSize;
    _watchDocuments();
  }

  /// Refait les seules lectures en erreur, qui ne reprennent pas d'elles-mêmes.
  /// Ce qui est déjà reçu reste en attendant, non confirmé.
  void retry() {
    if (_disposed || !snapshot.canRetry) return;
    if (_failed || _stale) {
      _failed = false;
      _watchDocuments();
    }
    for (final (i, g) in _groups.indexed.toList()) {
      if (g.failed) _followGroup(i, g.ids);
    }
    _changed();
  }

  /// Résultat d'après ce qui est reçu ; n'attend rien.
  InvoicesSnapshot get snapshot => _snapshot ??= _compose();

  void _watchDocuments() {
    unawaited(_sub?.cancel());
    final limit = _limit;
    _sub = documents
        .watch(workspaceId, limit: limit)
        .listen(
          (l) {
            _loaded = l;
            _loadedLimit = limit;
            _failed = false;
            _stale = false;
            _followPayments(l.value);
            _changed();
          },
          onError: (Object _) {
            if (_loaded == null) {
              _failed = true;
            } else {
              // Une lecture plus large a échoué : les documents déjà reçus
              // restent, avec leur limite.
              _stale = true;
              _limit = _loadedLimit;
            }
            _changed();
          },
        );
  }

  /// Une facture annulée est suivie aussi : un paiement a pu la croiser.
  void _followPayments(List<Document> docs) {
    final chunks = stableChunks(
      [for (final g in _groups) g.ids],
      [
        for (final d in docs)
          if (d.type == DocType.invoice) d.id,
      ],
    );
    for (final (i, ids) in chunks.indexed) {
      final old = i < _groups.length ? _groups[i] : null;
      // Un abonnement en erreur ne reprend pas de lui-même : on relit.
      if (old != null && !old.failed && old.ids.length == ids.length) continue;
      _followGroup(i, ids);
    }
  }

  /// Suit les paiements de [ids] à la place [i], en remplaçant l'abonnement qui
  /// l'occupe.
  void _followGroup(int i, List<String> ids) {
    final old = i < _groups.length ? _groups[i] : null;
    unawaited(old?.sub?.cancel());
    // Les paiements connus restent, non confirmés : une facture payée ne passe
    // pas un instant pour impayée.
    final group = _Group(ids, switch (old?.last) {
      final l? => Loaded(l.value, fromCache: true, skipped: l.skipped),
      null => null,
    });
    if (old == null) {
      _groups.add(group);
    } else {
      _groups[i] = group;
    }
    group.sub = payments
        .watchForDocs(workspaceId, ids)
        .listen(
          (l) {
            group
              ..last = l
              ..failed = false;
            _changed();
          },
          onError: (Object _) {
            group.failed = true;
            _changed();
          },
        );
  }

  void _changed() {
    if (_disposed) return;
    _snapshot = null;
    notifyListeners();
  }

  InvoicesSnapshot _compose() {
    final byDoc = <String, List<Payment>>{};
    for (final g in _groups) {
      for (final p in g.last?.value ?? const <Payment>[]) {
        (byDoc[p.docId] ??= []).add(p);
      }
    }
    final l = _loaded;
    final confirmed = l != null && _groups.every((g) => g.confirmed);
    final limitReached =
        l != null && l.value.length + l.skipped >= _loadedLimit;
    return InvoicesSnapshot(
      documents: l,
      byDoc: byDoc,
      limit: _loadedLimit,
      failed: _failed,
      stale: _stale,
      limitReached: limitReached,
      paymentsConfirmed: confirmed,
      // Des documents du cache ou périmés peuvent aussi en cacher d'autres.
      partial:
          !confirmed ||
          limitReached ||
          _stale ||
          l.fromCache ||
          l.incomplete ||
          l.skipped > 0,
      paymentsAnswered: _groups.every((g) => g.last != null || g.failed),
      canRetry: _failed || _stale || _groups.any((g) => g.failed),
      confirmedIds: {
        for (final g in _groups)
          if (g.confirmed) ...g.ids,
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    for (final g in _groups) {
      unawaited(g.sub?.cancel());
    }
    super.dispose();
  }
}
