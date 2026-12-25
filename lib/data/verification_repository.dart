import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/verification.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';

/// Fiches publiques des documents (`verifications/{id du document}`), hors de
/// l'espace de la radio : la page ouverte par le code QR les lit sans compte.
///
/// Une fiche part toujours dans le lot de son document : les règles refusent
/// l'un sans l'autre, et comparent chaque champ copié.
class VerificationRepository {
  VerificationRepository(this._db, this._audit, this._pending);

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;

  /// Champs propres à la fiche, à leur valeur de départ ; une copie n'y touche
  /// jamais.
  static const Map<String, Object?> _own = {
    'replacedBy': null,
    'withdrawn': false,
    'withdrawAuditId': null,
  };

  /// Copiés à la création seulement.
  static const _frozen = {'ws', 'kind', 'docNumber'};

  DocumentReference<Map<String, dynamic>> _fiche(String id) =>
      _db.collection('verifications').doc(id);

  /// Ajoute à [batch] la fiche d'un nouveau document ; [projection] vient de
  /// [documentVerification].
  void addCreate(
    WriteBatch batch,
    String id,
    Map<String, Object?> projection,
  ) => batch.set(_fiche(id), {...projection, ..._own});

  /// Ajoute à [batch] la copie d'une nouvelle révision. L'espace, le type, la
  /// facture liée et le retrait de [changes] sont ignorés.
  void addSync(WriteBatch batch, String id, Map<String, Object?> changes) =>
      batch.update(_fiche(id), {
        for (final e in changes.entries)
          if (!_frozen.contains(e.key) && !_own.containsKey(e.key))
            e.key: e.value,
      });

  /// Ajoute à [batch] la mention « remplacé » sur la fiche du reçu annulé [id],
  /// au profit du reçu [by] créé par ce lot. Sa révision ne change pas.
  void addReplace(WriteBatch batch, String id, {required String by}) =>
      batch.update(_fiche(id), {
        'status': VerificationStatus.replaced.name,
        'replacedBy': by,
      });

  /// La fiche [id], suivie en direct, avec sa provenance. `null` avec
  /// `fromCache` : pas encore reçue ; `null` sans `fromCache` : le serveur
  /// confirme son absence. Illisible (état inconnu compris) ou refusée, elle
  /// donne `null` avec [Loaded.incomplete] : jamais « valide » par défaut.
  Stream<Loaded<Verification?>> watch(String id) =>
      _fiche(id)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final fromCache =
                snap.metadata.isFromCache || snap.metadata.hasPendingWrites;
            final data = snap.data();
            if (!snap.exists || data == null) {
              return Loaded<Verification?>(null, fromCache: fromCache);
            }
            try {
              return Loaded<Verification?>(
                Verification.fromMap(Map<String, Object?>.from(data)),
                fromCache: fromCache,
              );
            } catch (_) {
              debugPrint('Fiche publique illisible : $id');
              return Loaded<Verification?>(
                null,
                fromCache: fromCache,
                incomplete: true,
              );
            }
          })
          .transform(
            StreamTransformer.fromHandlers(
              handleData: (v, sink) => sink.add(v),
              handleError: (_, _, sink) =>
                  sink.add(const Loaded<Verification?>(null, incomplete: true)),
            ),
          );

  /// Retire la fiche [id] au public ([withdrawn]) ou la rétablit, avec une
  /// entrée au journal ; [label] y nomme le document. Le futur se termine à la
  /// réponse du serveur, donc reste en suspens hors ligne.
  Future<void> setWithdrawn(
    String ws,
    Member by,
    String id, {
    required bool withdrawn,
    required String label,
  }) async {
    if (!by.can(Permission.manageDocuments, DateTime.now())) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent retirer ou '
        'rétablir un code QR.',
      );
    }
    final auditId = _audit.newId(ws);
    final batch = _db.batch()
      ..update(_fiche(id), {
        'withdrawn': withdrawn,
        'withdrawAuditId': auditId,
      });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: withdrawn
            ? AuditAction.verificationWithdrawn
            : AuditAction.verificationRestored,
        targetId: id,
        detail: label,
      ),
    );
    await _pending.track(batch.commit());
  }
}
