import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'pending_writes.dart';
import 'team_repository.dart';

/// Livres de caisse (`workspaces/{ws}/books`) et accès par livre.
///
/// Chaque écriture part dans un lot avec son entrée d'audit, et ne contient
/// que les champs que les règles de sécurité acceptent.
class BookRepository {
  BookRepository(this._db, this._audit, {PendingWrites? pending})
    : _pending = pending ?? PendingWrites();

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;

  CollectionReference<Map<String, dynamic>> _books(String ws) =>
      _db.collection('workspaces').doc(ws).collection('books');

  Book _book(String id, Map<String, dynamic> data) =>
      Book.fromMap(id, Map<String, Object?>.from(data));

  /// Livre lisible, ou `null` si le document est illisible (donnée corrompue
  /// ou d'une version future) : il est ignoré au lieu de faire échouer le flux.
  Book? _readable(String id, Map<String, dynamic> data) {
    try {
      return _book(id, data);
    } on ArgumentError catch (_) {
      debugPrint('Livre illisible ignoré : $id');
    } on StateError catch (_) {
      debugPrint('Livre illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('Livre illisible ignoré : $id');
    } on FormatException catch (_) {
      debugPrint('Livre illisible ignoré : $id');
    }
    return null;
  }

  static void _sortByName(List<Book> l) =>
      l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Livres visibles de `me`. Le Directeur lit la collection ; les autres
  /// lisent chaque livre de leur liste par son identifiant (une règle de
  /// liste ne peut pas filtrer). Un livre absent ou refusé est ignoré.
  Stream<List<Book>> watchBooks(String ws, Member me) =>
      watchBooksLoaded(ws, me).map((l) => l.value);

  /// Comme [watchBooks], en disant si la liste vient du cache. Un livre de la
  /// liste du membre absent du cache est inconnu, pas inexistant : le résultat
  /// est alors `incomplete`. Un solde que cet appareil vient de bouger, et que
  /// le serveur n'a pas encore confirmé, est `pending`. Un livre de cette liste
  /// dont la lecture échoue manque, et son identifiant est dans `failed`.
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) {
    if (me.role == Role.directeur) {
      return _books(ws).snapshots(includeMetadataChanges: true).map((snap) {
        final list = [for (final d in snap.docs) ?_readable(d.id, d.data())];
        _sortByName(list);
        return Loaded(
          list,
          fromCache: snap.metadata.isFromCache,
          pending: snap.metadata.hasPendingWrites,
          skipped: snap.docs.length - list.length,
        );
      });
    }
    final ids = me.bookIds.toSet().toList();
    late StreamController<Loaded<List<Book>>> controller;
    final subs = <StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>>[];
    final current = <String, Book?>{};
    final seen = <String>{};
    final unreadable = <String>{}; // vus, mais illisibles : ignorés
    final cached = <String>{}; // réponses du cache, pas encore confirmées
    final sending = <String>{}; // écritures de cet appareil en attente
    final failed = <String>{}; // lectures arrêtées par une erreur

    void emit() {
      if (seen.length < ids.length) return;
      final list = [for (final b in current.values) ?b];
      _sortByName(list);
      controller.add(
        Loaded(
          list,
          fromCache: cached.isNotEmpty,
          pending: sending.isNotEmpty,
          skipped: unreadable.length,
          failed: {...failed},
          incomplete: cached.any(
            (id) => current[id] == null && !unreadable.contains(id),
          ),
        ),
      );
    }

    controller = StreamController<Loaded<List<Book>>>(
      onListen: () {
        if (ids.isEmpty) {
          controller.add(const Loaded([]));
          return;
        }
        for (final id in ids) {
          subs.add(
            _books(ws)
                .doc(id)
                .snapshots(includeMetadataChanges: true)
                .listen(
                  (snap) {
                    final data = snap.data();
                    final book = snap.exists && data != null
                        ? _readable(id, data)
                        : null;
                    current[id] = book;
                    book == null && snap.exists
                        ? unreadable.add(id)
                        : unreadable.remove(id);
                    snap.metadata.isFromCache
                        ? cached.add(id)
                        : cached.remove(id);
                    snap.metadata.hasPendingWrites
                        ? sending.add(id)
                        : sending.remove(id);
                    seen.add(id);
                    emit();
                  },
                  onError: (Object _) {
                    current[id] = null;
                    failed.add(id);
                    cached.remove(id);
                    sending.remove(id);
                    seen.add(id);
                    emit();
                  },
                ),
          );
        }
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
      },
    );
    return controller.stream;
  }

  /// Livre [id] lu à l'instant sur le serveur, jamais dans le cache ; `null` s'il
  /// n'existe pas. Lève une erreur si le serveur ne répond pas ou refuse, ou si
  /// une écriture de cet appareil fausse encore le solde.
  Future<Book?> fromServer(String ws, String id) async {
    final snap = await _books(ws)
        .doc(id)
        .get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Livre pas encore confirmé : $id');
    }
    final data = snap.data();
    return data == null ? null : _book(id, data);
  }

  /// Livre [id] d'après cet appareil, écritures en attente comprises ; `null`
  /// s'il ne l'a jamais reçu.
  Future<Book?> fromCache(String ws, String id) async {
    try {
      final snap = await _books(ws)
          .doc(id)
          .get(const GetOptions(source: Source.cache));
      final data = snap.data();
      return data == null ? null : _book(id, data);
    } on FirebaseException catch (e) {
      // Réponse de Firestore pour un document absent du cache.
      if (e.code == 'unavailable') return null;
      rethrow;
    }
  }

  /// Crée un livre et l'audit `bookCreated` dans un lot. Renvoie son id une fois
  /// le serveur d'accord ; [onSent] le reçoit dès que le lot est remis à
  /// Firestore, pour ce qui doit partir juste après.
  Future<String> createBook(
    String ws,
    Member by, {
    required String name,
    required BookType type,
    required int color,
    int openingUsdCents = 0,
    int openingCdfCents = 0,
    void Function(String id)? onSent,
  }) async {
    final ref = _books(ws).doc();
    final auditId = _audit.newId(ws);
    final book = Book(
      id: ref.id,
      name: name,
      type: type,
      color: color,
      archived: false,
      openingUsdCents: openingUsdCents,
      openingCdfCents: openingCdfCents,
      balanceUsdCents: openingUsdCents,
      balanceCdfCents: openingCdfCents,
      createdAt: DateTime.now().toUtc(),
    );
    final batch = _db.batch();
    batch.set(ref, book.toCreateMap(lastAuditId: auditId));
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: AuditAction.bookCreated,
        bookId: ref.id,
        targetId: ref.id,
        detail: 'Livre créé : $name',
      ),
    );
    final sent = _pending.track(batch.commit());
    onSent?.call(ref.id);
    await sent;
    return ref.id;
  }

  /// Modifie nom, couleur ou archivage (seuls champs donnés) et trace
  /// `bookUpdated` ; `lastAuditId` change à chaque fois.
  Future<void> updateBook(
    String ws,
    Member by,
    String bookId, {
    String? name,
    int? color,
    bool? archived,
  }) async {
    final auditId = _audit.newId(ws);
    final changes = [
      if (name != null) 'nom',
      if (color != null) 'couleur',
      if (archived != null) (archived ? 'archivé' : 'désarchivé'),
    ];
    final batch = _db.batch();
    batch.update(_books(ws).doc(bookId), {
      'name': ?name,
      'color': ?color,
      'archived': ?archived,
      'lastAuditId': auditId,
    });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: AuditAction.bookUpdated,
        bookId: bookId,
        targetId: bookId,
        detail: changes.isEmpty
            ? 'Livre modifié'
            : 'Livre modifié : ${changes.join(', ')}',
      ),
    );
    await _pending.track(batch.commit());
  }

  /// Remplace la liste des livres ouverts à `uid` et trace
  /// `bookAccessChanged`, dans un seul lot. Refuse le Directeur. [previous] :
  /// la liste remplacée, pour dire dans le journal ce qui change.
  Future<void> setAccess(
    String ws,
    Member by,
    String uid,
    List<String> bookIds, {
    required List<String> previous,
  }) async {
    if (uid == by.uid && by.role == Role.directeur) {
      throw const CannotModifyDirector();
    }
    final memberRef = _db
        .collection('workspaces')
        .doc(ws)
        .collection('members')
        .doc(uid);
    final auditId = _audit.newId(ws);
    final batch = _db.batch();
    batch.update(memberRef, {'bookIds': List<String>.of(bookIds)});
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: AuditAction.bookAccessChanged,
        targetId: uid,
        detail: _accessDetail(previous.toSet(), bookIds.toSet()),
      ),
    );
    await _pending.track(batch.commit());
  }

  /// `Accès : +2 livres, −1 livre (3 au total)`.
  static String _accessDetail(Set<String> before, Set<String> after) {
    if (after.isEmpty) return 'Accès retiré : aucun livre';
    String books(int n) => '$n ${n == 1 ? 'livre' : 'livres'}';
    final added = after.difference(before).length;
    final removed = before.difference(after).length;
    final parts = [
      if (added > 0) '+${books(added)}',
      if (removed > 0) '−${books(removed)}',
    ];
    final change = parts.isEmpty ? 'inchangé' : parts.join(', ');
    return 'Accès : $change (${after.length} au total)';
  }
}
