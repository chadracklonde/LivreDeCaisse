import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/audit_entry.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import '../domain/truncate.dart';

/// Construction et lecture du journal d'audit (`workspaces/{ws}/audit`).
///
/// Une entrée est créée dans le même lot que l'écriture qu'elle trace : les
/// règles de sécurité exigent que le document tracé nomme l'entrée
/// (`lastAuditId`) et que l'entrée vise ce document (`targetId`). Seule
/// exception : le lancement d'un import CashBook, écrit avant ses lignes.
class AuditLog {
  AuditLog(this._db);

  final FirebaseFirestore _db;

  /// Longueur maximale du détail acceptée par les règles.
  static const int maxDetailLength = 300;

  CollectionReference<Map<String, dynamic>> _col(String ws) =>
      _db.collection('workspaces').doc(ws).collection('audit');

  /// Nouvel identifiant d'entrée (aucune lecture, aucune écriture).
  String newId(String ws) => _col(ws).doc().id;

  /// Document de l'entrée [id], pour l'écrire dans une transaction.
  DocumentReference<Map<String, dynamic>> entryRef(String ws, String id) =>
      _col(ws).doc(id);

  /// Vrai si le serveur a l'entrée [id], jamais d'après le cache. Lève une
  /// erreur s'il ne répond pas, ou refuse la lecture (réservée au Directeur).
  Future<bool> existsOnServer(String ws, String id) async {
    final snap = await _col(ws)
        .doc(id)
        .get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Entrée pas encore confirmée : $id');
    }
    return snap.exists;
  }

  /// Contenu d'une entrée, avec exactement les clés que les règles attendent.
  Map<String, Object?> entryMap({
    required Member by,
    required AuditAction action,
    String? bookId,
    String? targetId,
    String detail = '',
  }) => {
    'at': FieldValue.serverTimestamp(),
    'uid': by.uid,
    'name': by.displayName,
    'role': by.role.name,
    'asInterim': by.role == Role.caissierInterim,
    'action': action.name,
    'bookId': bookId,
    'targetId': targetId,
    'detail': truncate(detail, maxDetailLength),
  };

  /// Ajoute l'entrée `id` au lot.
  void addTo(
    WriteBatch batch,
    String ws,
    String id,
    Map<String, Object?> entry,
  ) => batch.set(_col(ws).doc(id), entry);

  /// Dernières entrées lisibles, de la plus récente à la plus ancienne.
  Stream<List<AuditEntry>> watchRecent(String ws, {int limit = 100}) =>
      watchRecentPage(ws, limit: limit).map((page) => page.entries);

  /// Comme [watchRecent], avec le nombre de documents lus. Un document
  /// illisible (action ou rôle inconnu, champ manquant) est ignoré sans
  /// faire échouer l'instantané ; il compte quand même dans `fetched`.
  Stream<RecentAudit> watchRecentPage(String ws, {int limit = 100}) => _col(ws)
      .orderBy('at', descending: true)
      .limit(limit)
      .snapshots()
      .map((snap) {
        final entries = <AuditEntry>[];
        for (final doc in snap.docs) {
          try {
            entries.add(
              AuditEntry.fromMap(doc.id, Map<String, Object?>.from(doc.data())),
            );
          } catch (_) {
            // Entrée illisible (version future, donnée corrompue) : ignorée.
          }
        }
        return RecentAudit(entries, snap.docs.length);
      });
}

/// Entrées lisibles d'un instantané et nombre de documents réellement lus.
class RecentAudit {
  const RecentAudit(this.entries, this.fetched);

  final List<AuditEntry> entries;
  final int fetched;
}
