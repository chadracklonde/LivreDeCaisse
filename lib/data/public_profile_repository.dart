import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/public_profile.dart';
import 'directory_repository.dart' show WriteFn;
import 'loaded.dart';
import 'operation_repository.dart' show OperationException;
import 'pending_writes.dart';

/// Coordonnées publiques de la radio (`publicProfiles/{ws}`), hors de
/// l'espace : la page de vérification les lit sans compte.
class PublicProfileRepository {
  PublicProfileRepository(this._db, {PendingWrites? pending, WriteFn? writer})
    : _pending = pending ?? PendingWrites(),
      _write = writer ?? ((ref, data) => ref.set(data));

  final FirebaseFirestore _db;
  final PendingWrites _pending;

  /// Écriture d'un document (remplaçable dans les tests).
  final WriteFn _write;

  DocumentReference<Map<String, dynamic>> _profile(String ws) =>
      _db.collection('publicProfiles').doc(ws);

  /// Coordonnées publiées, suivies en direct. `null` avec `fromCache` : pas
  /// encore reçues ; `null` sans `fromCache` : le serveur confirme que rien
  /// n'est publié. Illisibles ou refusées : `null` avec [Loaded.incomplete].
  /// Une publication qui attend encore le serveur garde `fromCache` à vrai.
  Stream<Loaded<PublicProfile?>> watch(String ws) => _profile(ws)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final fromCache =
            snap.metadata.isFromCache || snap.metadata.hasPendingWrites;
        final data = snap.data();
        if (!snap.exists || data == null) {
          return Loaded<PublicProfile?>(null, fromCache: fromCache);
        }
        try {
          return Loaded<PublicProfile?>(
            PublicProfile.fromMap(Map<String, Object?>.from(data)),
            fromCache: fromCache,
          );
        } on ArgumentError catch (_) {
          debugPrint('Coordonnées publiques illisibles : $ws');
          return Loaded<PublicProfile?>(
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
              sink.add(const Loaded<PublicProfile?>(null, incomplete: true)),
        ),
      );

  /// Publie [p], pour quiconque scanne un code QR. Le futur se termine à la
  /// réponse du serveur, donc reste en suspens hors ligne. Lève une
  /// [OperationException] si [by] n'est pas Directeur, un [ArgumentError] si
  /// [p] n'est pas publiable.
  Future<void> save(String ws, Member by, PublicProfile p) async {
    if (!by.can(Permission.editOrganization, DateTime.now())) {
      throw const OperationException(
        'Seul le Directeur peut publier les coordonnées de la radio.',
      );
    }
    final problem = publicProfileProblem(p);
    if (problem != null) throw ArgumentError(problem);
    await _pending.track(_write(_profile(ws), p.toMap()));
  }
}
