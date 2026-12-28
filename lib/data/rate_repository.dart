import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'pending_writes.dart';

/// Taux de change (`workspaces/{ws}/rates`) : on ajoute, on ne corrige ni
/// n'efface. Le taux courant est le plus récent.
class RateRepository {
  RateRepository(this._db, this._audit, {PendingWrites? pending})
    : _pending = pending ?? PendingWrites();

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;

  CollectionReference<Map<String, dynamic>> _rates(String ws) =>
      _db.collection('workspaces').doc(ws).collection('rates');

  /// Taux lisible, ou `null` si le document est illisible : il est ignoré au
  /// lieu de faire échouer le flux.
  ExchangeRate? _rate(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    try {
      return ExchangeRate.fromMap(
        doc.id,
        Map<String, Object?>.from(doc.data()),
      );
    } on ArgumentError catch (_) {
      debugPrint('Taux illisible ignoré : ${doc.id}');
    } on StateError catch (_) {
      debugPrint('Taux illisible ignoré : ${doc.id}');
    } on TypeError catch (_) {
      debugPrint('Taux illisible ignoré : ${doc.id}');
    } on FormatException catch (_) {
      debugPrint('Taux illisible ignoré : ${doc.id}');
    }
    return null;
  }

  /// Taux en vigueur, ou `null` tant qu'aucun n'est fixé.
  Stream<ExchangeRate?> watchCurrent(String ws) =>
      watchCurrentLoaded(ws).map((l) => l.value);

  /// Comme [watchCurrent], en disant si la réponse vient du cache : `null` y
  /// veut alors dire « inconnu ».
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) =>
      _rates(ws)
          .orderBy('at', descending: true)
          .limit(1)
          .snapshots(includeMetadataChanges: true)
          .map(
            (snap) => Loaded(
              snap.docs.isEmpty ? null : _rate(snap.docs.first),
              fromCache: snap.metadata.isFromCache,
            ),
          );

  /// Historique, du plus récent au plus ancien.
  Stream<List<ExchangeRate>> watchHistory(String ws, {int limit = 50}) =>
      watchHistoryLoaded(ws, limit: limit).map((l) => l.value);

  /// Comme [watchHistory], en disant si la liste vient du cache.
  Stream<Loaded<List<ExchangeRate>>> watchHistoryLoaded(
    String ws, {
    int limit = 50,
  }) =>
      _rates(ws)
          .orderBy('at', descending: true)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final list = [for (final doc in snap.docs) ?_rate(doc)];
            return Loaded(
              list,
              fromCache: snap.metadata.isFromCache,
              skipped: snap.docs.length - list.length,
            );
          });

  /// Fixe un taux (FC pour 1 USD, ×100) et trace `rateSet`, dans un lot.
  Future<void> setRate(
    String ws,
    Member by,
    int rateX100, {
    String note = '',
  }) async {
    if (rateX100 < 1 || rateX100 > maxRateX100) {
      throw ArgumentError.value(
        rateX100,
        'rateX100',
        'Le taux doit être compris entre 1 et $maxRateX100',
      );
    }
    final rateRef = _rates(ws).doc();
    final auditId = _audit.newId(ws);
    final batch = _db.batch();
    batch.set(rateRef, {
      'at': FieldValue.serverTimestamp(),
      'rateX100': rateX100,
      'setByUid': by.uid,
      'setByName': by.displayName,
      'note': note,
      'lastAuditId': auditId,
    });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: AuditAction.rateSet,
        targetId: rateRef.id,
        detail: 'Taux : ${formatMoney(rateX100, Currency.cdf)} pour 1 \$',
      ),
    );
    await _pending.track(batch.commit());
  }
}
