import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/alert_settings.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import 'loaded.dart';
import 'operation_repository.dart' show OperationException;
import 'pending_writes.dart';

/// Seuils de solde bas (`workspaces/{ws}/alertSettings/{livre}`) : lus par qui a
/// le livre, écrits par le Directeur.
class AlertSettingsRepository {
  AlertSettingsRepository(this._db, this._pending, {this._now = DateTime.now});

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final DateTime Function() _now;

  DocumentReference<Map<String, dynamic>> _doc(String ws, String bookId) => _db
      .collection('workspaces')
      .doc(ws)
      .collection('alertSettings')
      .doc(bookId);

  /// Seuils de chaque livre de [bookIds], une lecture suivie par livre.
  ///
  /// Un livre n'est dans le résultat que si ses seuils sont connus : le serveur a
  /// confirmé qu'il n'en a pas, ou un document a été lu. Pas encore reçu, ou en
  /// échec, il manque et le résultat est [Loaded.incomplete] ; illisible, il
  /// manque et compte dans [Loaded.skipped].
  ///
  /// L'échec d'un livre ressort en erreur et sa lecture s'arrête ; les autres
  /// continuent. Il faut écouter de nouveau pour la reprendre.
  Stream<Loaded<Map<String, BookThresholds>>> watch(
    String ws,
    List<String> bookIds,
  ) => Stream.multi((out) {
    final ids = bookIds.toSet();
    final known = <String, BookThresholds>{};
    final unreadable = <String>{}, cached = <String>{}, sending = <String>{};
    final subs = <StreamSubscription<Object?>>[];

    void emit() => out.add(
      Loaded(
        Map.of(known),
        fromCache: cached.isNotEmpty,
        pending: sending.isNotEmpty,
        incomplete: known.length + unreadable.length < ids.length,
        skipped: unreadable.length,
      ),
    );

    void forget(String id) {
      known.remove(id);
      for (final set in [unreadable, cached, sending]) {
        set.remove(id);
      }
    }

    if (ids.isEmpty) emit();
    for (final id in ids) {
      subs.add(
        _doc(ws, id)
            .snapshots(includeMetadataChanges: true)
            .listen(
              (snap) {
                forget(id);
                final data = snap.data();
                if (snap.metadata.isFromCache) cached.add(id);
                if (snap.metadata.hasPendingWrites) sending.add(id);
                if (data != null) {
                  final read = _readable(id, data);
                  read == null ? unreadable.add(id) : known[id] = read;
                } else if (!snap.metadata.isFromCache) {
                  known[id] = BookThresholds(bookId: id);
                }
                emit();
              },
              onError: (Object error, StackTrace stack) {
                forget(id);
                out.addError(error, stack);
              },
            ),
      );
    }
    out.onCancel = () => Future.wait([for (final s in subs) s.cancel()]);
  });

  static BookThresholds? _readable(String id, Map<String, dynamic> data) {
    try {
      return BookThresholds.fromMap(id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Seuils illisibles ignorés : $id');
      return null;
    }
  }

  /// Fixe les seuils [t]. L'auteur et l'heure viennent d'ici.
  ///
  /// [before] : les seuils d'où part la correction. Seule la devise qui en
  /// diffère est écrite, donc le changement d'un autre appareil sur l'autre
  /// devise reste ; sans différence, rien n'est écrit. Sans [before], les deux
  /// devises sont écrites.
  ///
  /// [OperationException] si c'est refusé. Hors ligne, le futur attend le
  /// serveur ; [onSent] est appelé dès que l'écriture est remise à Firestore.
  Future<void> save(
    String ws,
    Member by,
    BookThresholds t, {
    BookThresholds? before,
    void Function()? onSent,
  }) async {
    final now = _now();
    if (!by.can(Permission.manageBooks, now)) {
      throw const OperationException('Les seuils sont fixés par le Directeur.');
    }
    for (final c in Currency.values) {
      if (t.lowIn(c) case final low? when low < 0 || low > maxAmountCents) {
        throw const OperationException(
          'Un seuil va de zéro au maximum autorisé.',
        );
      }
    }
    final map = t.toMap(
      updatedByUid: by.uid,
      updatedByName: by.displayName,
      updatedAt: now.millisecondsSinceEpoch,
    );
    if (before != null) {
      final sameUsd = t.lowUsdCents == before.lowUsdCents;
      final sameCdf = t.lowCdfCents == before.lowCdfCents;
      if (sameUsd && sameCdf) return;
      if (sameUsd) map.remove('lowUsdCents');
      if (sameCdf) map.remove('lowCdfCents');
    }
    final batch = _db.batch()
      ..set(_doc(ws, t.bookId), map, SetOptions(merge: true));
    final sent = _pending.track(batch.commit());
    onSent?.call();
    try {
      await sent;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw const OperationException(
        'Seuils refusés : vos droits ont changé. Vérifiez aussi la date et '
        'l\'heure de cet appareil.',
      );
    }
  }
}
