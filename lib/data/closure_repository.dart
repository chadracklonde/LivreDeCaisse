import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/closure.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'outbox.dart';
import 'pending_writes.dart';

/// Clôtures de caisse (`books/{b}/closures`).
///
/// Aucune écriture ne touche au livre. La soumission part seule : un Caissier
/// ne peut pas créer d'entrée d'audit, et la clôture porte elle-même son
/// auteur. La validation et la suppression sont tracées.
class ClosureRepository {
  /// [_outbox] est `null` si l'appareil ne mémorise rien.
  ClosureRepository(this._db, this._audit, this._pending, [this._outbox]);

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;
  final Outbox? _outbox;

  CollectionReference<Map<String, dynamic>> _closures(
    String ws,
    String bookId,
  ) => _db
      .collection('workspaces')
      .doc(ws)
      .collection('books')
      .doc(bookId)
      .collection('closures');

  /// Clôtures du livre, de la plus récente à la plus ancienne, supprimées
  /// comprises. Leur nombre ne cesse de croître : au plus [limit] sont lues.
  Stream<Loaded<List<Closure>>> watchForBook(
    String ws,
    String bookId, {
    int limit = 50,
  }) => _closures(ws, bookId)
      .orderBy('submittedAtMs', descending: true)
      .limit(limit)
      .snapshots(includeMetadataChanges: true)
      .map((snap) => _page(bookId, snap));

  /// Clôtures du livre qui attendent une validation, de la plus récente à la
  /// plus ancienne, [limit] au plus.
  Stream<Loaded<List<Closure>>> watchSubmitted(
    String ws,
    String bookId, {
    int limit = 20,
  }) =>
      // Triées ici : un `orderBy` demanderait un index composé.
      _closures(ws, bookId)
          .where('status', isEqualTo: ClosureStatus.submitted.name)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final page = _page(bookId, snap);
            page.value.sort(
              (a, b) => b.submittedAtMs.compareTo(a.submittedAtMs),
            );
            return page;
          });

  static Loaded<List<Closure>> _page(
    String bookId,
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    final list = [
      for (final d in snap.docs) ?_readable(bookId, d.id, d.data()),
    ];
    return Loaded(
      list,
      fromCache: snap.metadata.isFromCache,
      skipped: snap.docs.length - list.length,
    );
  }

  /// Clôture lisible, ou `null` si le document est illisible : il est ignoré au
  /// lieu de faire échouer le flux.
  static Closure? _readable(
    String bookId,
    String id,
    Map<String, dynamic> data,
  ) {
    try {
      return Closure.fromMap(bookId, id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Clôture illisible ignorée : $id');
    } on TypeError catch (_) {
      debugPrint('Clôture illisible ignorée : $id');
    } on FormatException catch (_) {
      debugPrint('Clôture illisible ignorée : $id');
    }
    return null;
  }

  /// Soumet l'argent compté dans [book], dont le solde affiché devient
  /// l'attendu. Renvoie l'id de la clôture. Un détail de billets, s'il y en a
  /// un, doit valoir le total compté de sa devise.
  ///
  /// La clôture entre dans la file durable avant tout le reste, et rien n'est
  /// lu : hors ligne, elle attend le réseau. Lève [OperationException] si elle
  /// n'est pas enregistrée, [OperationUnconfirmedException] si on ne sait pas.
  /// [onSent] est appelé quand elle est en file et remise à Firestore : avant,
  /// l'écran n'annonce rien.
  Future<String> submit(
    String ws,
    Member by, {
    required Book book,
    required int countedUsdCents,
    required int countedCdfCents,
    Map<int, int> billsUsd = const {},
    Map<int, int> billsCdf = const {},
    String note = '',
    void Function()? onSent,
  }) async {
    final now = DateTime.now();
    _checkSubmit(by, book, now);
    final ref = _closures(ws, book.id).doc();
    final closure = Closure(
      id: ref.id,
      bookId: book.id,
      expectedUsdCents: book.balanceUsdCents,
      expectedCdfCents: book.balanceCdfCents,
      countedUsdCents: countedUsdCents,
      countedCdfCents: countedCdfCents,
      billsUsd: _withoutZeros(billsUsd),
      billsCdf: _withoutZeros(billsCdf),
      note: note.trim(),
      status: ClosureStatus.submitted,
      submittedByUid: by.uid,
      submittedByName: by.displayName,
      submittedAsInterim: by.role == Role.caissierInterim,
      submittedAtMs: now.millisecondsSinceEpoch,
      rev: 1,
    );
    _checkValues(closure);
    await _pending.track(_submit(ws, ref, closure, book, now, onSent));
    return ref.id;
  }

  Future<void> _submit(
    String ws,
    DocumentReference<Map<String, dynamic>> ref,
    Closure c,
    Book book,
    DateTime now,
    void Function()? onSent,
  ) async {
    await _outbox?.add(
      OutboxEntry(
        opId: c.id,
        bookId: book.id,
        bookName: book.name,
        label: c.label,
        dateLabel: formatDay(now),
        firedAtMs: c.submittedAtMs,
        byUid: c.submittedByUid,
        closure: true,
      ),
    );
    final batch = _db.batch()..set(ref, c.toMap());
    await _explained(
      commitQueued(
        _outbox,
        c.id,
        commit: () {
          final sent = batch.commit();
          onSent?.call();
          return sent;
        },
        existsOnServer: () => existsOnServer(ws, book.id, c.id),
      ),
      'Clôture refusée : vos droits sur ce livre ont changé, le livre a été '
      'archivé, ou la date de cet appareil est fausse.',
    );
    await _outbox?.acknowledge(c.id);
  }

  /// Vrai si le serveur a la clôture, jamais d'après le cache. Lève une erreur
  /// s'il ne répond pas, refuse la lecture, ou si le document porte encore une
  /// écriture de cet appareil.
  Future<bool> existsOnServer(String ws, String bookId, String id) async {
    final snap = await _closures(
      ws,
      bookId,
    ).doc(id).get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Clôture pas encore confirmée : $id');
    }
    return snap.exists;
  }

  /// Valide [c] en notant le solde de [book], celui que [by] a sous les yeux,
  /// et le trace. Les règles le comparent au solde réel : s'il a bougé
  /// entre-temps, la validation est refusée.
  Future<void> validate(
    String ws,
    Member by,
    Closure c, {
    required Book book,
  }) async {
    final now = DateTime.now();
    _checkStep(by, c, now);
    if (book.id != c.bookId) {
      throw const OperationException(
        'Cette clôture est celle d\'un autre livre.',
      );
    }
    if (!c.validatableBy(by, now)) {
      throw const OperationException(
        'Vous avez soumis cette clôture : un autre responsable doit la '
        'valider.',
      );
    }
    String gap(Currency currency) =>
        gapText(c.countedIn(currency) - book.balanceIn(currency), currency);
    await _step(
      ws,
      by,
      c,
      action: AuditAction.closureValidated,
      verb: 'Validation de clôture',
      changes: {
        'status': ClosureStatus.validated.name,
        'validatedByUid': by.uid,
        'validatedByName': by.displayName,
        'validatedAtMs': now.millisecondsSinceEpoch,
        'validatedBalanceUsdCents': book.balanceUsdCents,
        'validatedBalanceCdfCents': book.balanceCdfCents,
      },
      detail:
          // Le nom en dernier : c'est lui qu'un détail trop long couperait.
          'Clôture validée : ${_amounts(c)} ; attendu déclaré : '
          '${formatMoney(c.expectedUsdCents, Currency.usd)} et '
          '${formatMoney(c.expectedCdfCents, Currency.cdf)} ; '
          'écart avec le solde : ${gap(Currency.usd)} et '
          '${gap(Currency.cdf)} ; soumise par ${c.submittedByName}',
      refused:
          'Validation refusée : le solde du livre a bougé, la clôture a déjà '
          'été validée ou supprimée, ou vos droits ont changé. Relisez-la avant '
          'de recommencer.',
    );
  }

  /// Supprime [c], pas encore validée, et le trace. Le document reste, avec le
  /// statut « supprimée ».
  Future<void> delete(String ws, Member by, Closure c) async {
    _checkStep(by, c, DateTime.now());
    await _step(
      ws,
      by,
      c,
      action: AuditAction.closureDeleted,
      changes: {'status': ClosureStatus.deleted.name},
      verb: 'Suppression de clôture',
      detail:
          'Clôture supprimée : ${_amounts(c)}, soumise par '
          '${c.submittedByName}',
      refused:
          'Suppression refusée : la clôture a déjà été validée ou supprimée, '
          'ou vos droits ont changé.',
    );
  }

  /// Fait avancer [c] d'une révision, avec son entrée d'audit.
  Future<void> _step(
    String ws,
    Member by,
    Closure c, {
    required AuditAction action,
    required String verb,
    required Map<String, Object?> changes,
    required String detail,
    required String refused,
  }) {
    final auditId = _audit.newId(ws);
    final batch = _db.batch()
      ..update(_closures(ws, c.bookId).doc(c.id), {
        ...changes,
        'lastAuditId': auditId,
        'rev': c.rev + 1,
      });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: action,
        bookId: c.bookId,
        targetId: c.id,
        detail: detail,
      ),
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final entry = OutboxEntry(
      opId: OutboxEntry.changeKey(c.id, by.uid, now),
      bookId: c.bookId,
      bookName: '',
      label: '$verb : ${_amounts(c)}',
      dateLabel: formatDay(
        DateTime.fromMillisecondsSinceEpoch(c.submittedAtMs),
      ),
      firedAtMs: now,
      byUid: by.uid,
      change: OutboxChange(
        path: _closures(ws, c.bookId).doc(c.id).path,
        rev: c.rev + 1,
        expect: {'lastAuditId': auditId},
      ),
    );
    return _explained(
      _pending.track(
        commitChange(
          _outbox,
          entry,
          commit: batch.commit,
          landed: () => changeLanded(_db, entry.change!),
        ),
      ),
      refused,
    );
  }

  static String _amounts(Closure c) =>
      '${formatMoney(c.countedUsdCents, Currency.usd)} et '
      '${formatMoney(c.countedCdfCents, Currency.cdf)} comptés';

  // --------------------------------------------------------------- Contrôles

  static void _checkSubmit(Member by, Book book, DateTime now) {
    if (!by.can(Permission.closingSubmit, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas soumettre de clôture.'
            : 'Vous n\'avez pas le droit de soumettre une clôture.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(book.id)) {
      throw OperationException(
        'Vous n\'avez pas accès au livre « ${book.name} ».',
      );
    }
    if (book.archived) {
      throw OperationException(
        'Le livre « ${book.name} » est archivé : on ne peut plus y soumettre '
        'de clôture.',
      );
    }
  }

  static void _checkValues(Closure c) {
    for (final currency in Currency.values) {
      final counted = c.countedIn(currency);
      final bills = c.billsIn(currency);
      if (counted < 0 || counted > maxAmountCents) {
        throw const OperationException('Montant compté invalide.');
      }
      final known = denominations(currency);
      if (bills.entries.any(
        (b) => !known.contains(b.key) || b.value < 0 || b.value > maxBillCount,
      )) {
        throw const OperationException('Détail des billets invalide.');
      }
      if (bills.isNotEmpty && billsCents(bills) != counted) {
        throw const OperationException(
          'Le détail des billets ne correspond pas au montant compté.',
        );
      }
    }
    if (c.note.length > maxClosureNoteLength) {
      throw const OperationException(
        'La note ne peut pas dépasser $maxClosureNoteLength caractères.',
      );
    }
  }

  /// Conditions communes à la validation et à la suppression.
  static void _checkStep(Member by, Closure c, DateTime now) {
    switch (c.status) {
      case ClosureStatus.submitted:
        break;
      case ClosureStatus.validated:
        throw const OperationException(
          'Cette clôture est déjà validée : elle ne change plus.',
        );
      case ClosureStatus.deleted:
        throw const OperationException('Cette clôture a déjà été supprimée.');
    }
    if (!by.can(Permission.closingValidate, now)) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent valider ou '
        'supprimer une clôture.',
      );
    }
    if (!c.deletableBy(by, now)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
  }

  static Map<int, int> _withoutZeros(Map<int, int> bills) => {
    for (final e in bills.entries)
      if (e.value != 0) e.key: e.value,
  };

  /// Un refus des règles devient [refused], qui en dit les causes possibles.
  static Future<void> _explained(Future<void> write, String refused) async {
    try {
      await write;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw OperationException(refused);
    }
  }
}
