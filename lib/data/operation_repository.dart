import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/cashbook_import.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/recurrence.dart' show occurrenceIdPrefix;
import '../domain/role.dart';
import '../domain/truncate.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'outbox.dart';
import 'pending_writes.dart';

/// Taille maximale d'une photo acceptée par les règles, en octets.
const int maxPhotoBytes = 256000;

/// Refus côté client, avant toute écriture.
class OperationException implements Exception {
  const OperationException(this.messageFr);

  final String messageFr;

  @override
  String toString() => messageFr;
}

/// L'envoi d'une création a échoué sans qu'on sache si le serveur l'a : ni
/// enregistrée, ni refusée. La refaire pourrait la compter deux fois.
class OperationUnconfirmedException implements Exception {
  const OperationUnconfirmedException(this.cause);

  /// Erreur de l'envoi.
  final Object cause;

  @override
  String toString() => 'Opération non confirmée : $cause';
}

/// La limite gratuite du jour a arrêté un import ou une restauration.
const importQuotaMessage =
    'Limite gratuite du jour atteinte. Reprenez demain avec le même fichier.';

/// Vrai si [error] dit que la limite gratuite du jour est atteinte.
bool isQuotaError(Object error) => switch (error) {
  OperationUnconfirmedException(:final cause) => isQuotaError(cause),
  FirebaseException(:final code) => code == 'resource-exhausted',
  _ => false,
};

/// Pourquoi l'entrée au journal d'un import ([OperationRepository.logImport]) a
/// échoué. Le Directeur a le droit de l'écrire : un refus vient de règles plus
/// anciennes que l'application.
String importStartFailure(Object error) => switch (error) {
  _ when isQuotaError(error) => importQuotaMessage,
  OperationException(:final messageFr) => messageFr,
  FirebaseException(code: 'permission-denied') =>
    "Le serveur refuse l'import : ses règles ne sont pas à jour. Prévenez la "
        "personne qui gère l'application.",
  _ => "L'import n'a pas pu commencer. Vérifiez la connexion.",
};

/// Codes d'échec sans réponse du serveur : inutile de l'interroger aussitôt.
const _undecided = {'unavailable', 'deadline-exceeded', 'cancelled'};

/// Au-delà, une lecture ponctuelle du serveur est tenue pour sans réponse.
const serverReadLimit = Duration(seconds: 15);

/// Vrai si [error] dit que le serveur n'a pas répondu. Un refus est une réponse :
/// il ne se remplace jamais par le cache.
bool isServerUnreachable(Object error) =>
    error is TimeoutException ||
    error is FirebaseException &&
        const {'unavailable', 'deadline-exceeded'}.contains(error.code);

/// Lit [query] une fois. Sans réponse du serveur, le cache répond ; un refus
/// ressort. `confirmed` est faux pour le cache et tant qu'une écriture de cet
/// appareil attend. [cacheOnly] n'essaie pas le serveur.
Future<({QuerySnapshot<Map<String, dynamic>> snap, bool confirmed})> readOnce(
  Query<Map<String, dynamic>> query, {
  bool cacheOnly = false,
}) async {
  if (!cacheOnly) {
    try {
      final snap = await query
          .get(const GetOptions(source: Source.server))
          .timeout(serverReadLimit);
      return (snap: snap, confirmed: !snap.metadata.hasPendingWrites);
    } catch (e) {
      if (!isServerUnreachable(e)) rethrow;
    }
  }
  final snap = await query.get(const GetOptions(source: Source.cache));
  return (snap: snap, confirmed: false);
}

/// Envoie par [commit] la création [id], déjà en file dans [outbox], et règle
/// son sort après un échec : si [existsOnServer] la trouve, elle est
/// enregistrée ; s'il ne la trouve pas, elle est rangée dans les refus et
/// l'erreur ressort ; sans réponse claire, elle reste en file et
/// [OperationUnconfirmedException] ressort. Acceptée, c'est à l'appelant de la
/// sortir de la file.
///
/// Un échec ne prouve rien seul, « permission-denied » compris : si la
/// confirmation s'est perdue, le lot est renvoyé et refusé parce que la saisie
/// existe déjà.
Future<void> commitQueued(
  Outbox? outbox,
  String id, {
  required Future<void> Function() commit,
  required Future<bool> Function() existsOnServer,
}) async {
  try {
    await commit();
  } catch (e, stack) {
    bool? exists;
    if (e is! FirebaseException || !_undecided.contains(e.code)) {
      try {
        exists = await existsOnServer();
      } catch (_) {
        // On ne peut pas le savoir.
      }
    }
    switch (exists) {
      case true:
        break;
      case false:
        await outbox?.refuse(id);
        rethrow;
      case null:
        // Elle sera vérifiée dès que plus rien n'est en cours d'envoi.
        outbox?.release(id);
        Error.throwWithStackTrace(OperationUnconfirmedException(e), stack);
    }
  }
}

/// Envoie par [commit] la correction [e] d'un document, mise en file d'abord :
/// hors ligne, l'écran est quitté bien avant la réponse, et un refus doit rester
/// visible. [landed] dit si le serveur l'a, comme pour [Outbox.reconcile].
/// Les erreurs de [commit] ressortent telles quelles.
Future<void> commitChange(
  Outbox? outbox,
  OutboxEntry e, {
  required Future<void> Function() commit,
  required Future<bool?> Function() landed,
}) async {
  await outbox?.add(e);
  try {
    await commit();
  } catch (error) {
    final code = error is FirebaseException ? error.code : null;
    bool? done;
    if (code == null || !_undecided.contains(code)) {
      try {
        done = await landed();
      } catch (_) {
        // On ne peut pas le savoir.
      }
    }
    if (done == true) {
      // Confirmation perdue : le lot renvoyé a été refusé, mais il est passé.
      await outbox?.acknowledge(e.opId);
      return;
    }
    if (done == false || code == 'permission-denied') {
      await outbox?.refuse(e.opId);
    } else {
      outbox?.release(e.opId);
    }
    rethrow;
  }
  await outbox?.acknowledge(e.opId);
}

/// Si le serveur porte la correction [change] : voir [Outbox.reconcile]. Lève
/// une erreur s'il ne répond pas ou refuse la lecture.
Future<bool?> changeLanded(FirebaseFirestore db, OutboxChange change) async {
  final snap = await db
      .doc(change.path)
      .get(const GetOptions(source: Source.server));
  if (snap.metadata.hasPendingWrites) {
    throw StateError('Correction pas encore confirmée : ${change.path}');
  }
  final data = snap.data();
  final rev = data?['rev'];
  if (rev is! int) return null;
  if (rev < change.rev) return false;
  final applied =
      rev == change.rev &&
      change.expect.entries.every((f) => data![f.key] == f.value);
  return applied ? true : null;
}

/// Ce que devient l'originale d'un déplacement, d'après le serveur.
enum _Original { deletedByUs, deletedByOther, kept, missing }

/// Opérations (`books/{b}/operations`) et photos (`books/{b}/attachments`).
///
/// Chaque écriture part dans un seul lot avec le mouvement exact du solde du
/// livre et `lastOpId` : les règles refusent l'un sans l'autre. Le lot le plus
/// lourd atteint déjà leur plafond de lectures : ne pas y ajouter de document.
class OperationRepository {
  OperationRepository(
    this._db,
    this._audit, {
    PendingWrites? pending,
    this._outbox,
  }) : _pending = pending ?? PendingWrites();

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;

  /// File durable des créations ; `null` si l'appareil ne mémorise rien.
  final Outbox? _outbox;

  static const int _maxTitleLength = 120;
  static const int _maxNoteLength = 500;

  /// Borne (exclue) des dates acceptées par les règles : 1er janvier 2100 UTC.
  static const int _maxDateMs = 4102444800000;

  DocumentReference<Map<String, dynamic>> _book(String ws, String bookId) =>
      _db.collection('workspaces').doc(ws).collection('books').doc(bookId);

  CollectionReference<Map<String, dynamic>> _operations(
    String ws,
    String bookId,
  ) => _book(ws, bookId).collection('operations');

  DocumentReference<Map<String, dynamic>> _photo(
    String ws,
    String bookId,
    String opId,
  ) => _book(ws, bookId).collection('attachments').doc(opId);

  /// Opérations du mois, de la plus récente à la plus ancienne,
  /// suppressions comprises. Le même jour, la dernière saisie vient en tête.
  Stream<List<Operation>> watchMonth(
    String ws,
    String bookId,
    int year,
    int month,
  ) => watchMonthLoaded(ws, bookId, year, month).map((l) => l.value);

  /// Comme [watchMonth], en disant si la liste vient du cache et, à part, si une
  /// opération attend encore le serveur ([Loaded.pending]).
  Stream<Loaded<List<Operation>>> watchMonthLoaded(
    String ws,
    String bookId,
    int year,
    int month,
  ) {
    final range = monthRange(year, month);
    return _operations(ws, bookId)
        .where('date', isGreaterThanOrEqualTo: dateToMs(range.from))
        .where('date', isLessThan: dateToMs(range.to))
        .orderBy('date', descending: true)
        .snapshots(includeMetadataChanges: true)
        .map((snap) {
          final list = [
            for (final d in snap.docs) ?_readable(bookId, d.id, d.data()),
          ];
          list.sort((a, b) {
            final byDate = b.date.compareTo(a.date);
            return byDate != 0 ? byDate : b.createdAt.compareTo(a.createdAt);
          });
          return Loaded(
            list,
            fromCache: snap.metadata.isFromCache,
            pending: snap.metadata.hasPendingWrites,
            skipped: snap.docs.length - list.length,
          );
        });
  }

  /// Opérations datées de [from] ou après, lues une fois, par date.
  ///
  /// Sans borne haute et suppressions comprises : un solde passé se calcule en
  /// retirant du solde actuel tout ce qui a suivi (`buildBookReport`).
  ///
  /// Sans réponse du serveur, le cache répond, avec [Loaded.fromCache] ; un
  /// refus ressort. [cacheOnly] n'essaie pas le serveur.
  Future<Loaded<List<Operation>>> readSince(
    String ws,
    String bookId,
    DateTime from, {
    bool cacheOnly = false,
  }) async {
    final (:snap, :confirmed) = await readOnce(
      _since(ws, bookId, from),
      cacheOnly: cacheOnly,
    );
    return _loaded(bookId, snap, fromCache: !confirmed);
  }

  /// Nombre d'opérations que [readSince] lirait, compté par le serveur : une
  /// lecture facturée par millier d'opérations. Toute erreur ressort, hors ligne
  /// compris ; sans réponse après [serverReadLimit], [TimeoutException].
  Future<int> countSince(String ws, String bookId, DateTime from) async {
    final snap = await _since(
      ws,
      bookId,
      from,
    ).count().get().timeout(serverReadLimit);
    return snap.count ?? (throw StateError('Compte absent'));
  }

  Query<Map<String, dynamic>> _since(String ws, String bookId, DateTime from) =>
      _operations(
        ws,
        bookId,
      ).where('date', isGreaterThanOrEqualTo: dateToMs(from)).orderBy('date');

  /// Une seule opération, suivie en direct. `null` avec `fromCache` : pas encore
  /// reçue ; `null` sans `fromCache` : le serveur confirme son absence ;
  /// illisible ou refusée, `null` avec [Loaded.incomplete].
  Stream<Loaded<Operation?>> watchOne(String ws, String bookId, String opId) =>
      _operations(ws, bookId)
          .doc(opId)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final data = snap.data();
            final op = data == null ? null : _readable(bookId, snap.id, data);
            return Loaded<Operation?>(
              op,
              fromCache:
                  snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
              incomplete: data != null && op == null,
            );
          })
          .transform(
            StreamTransformer.fromHandlers(
              handleError: (_, _, sink) =>
                  sink.add(const Loaded<Operation?>(null, incomplete: true)),
            ),
          );

  /// Nombre maximal d'identifiants de [watchByIds] et de [readByIds].
  static const int maxIds = 30;

  /// Opérations [ids] du livre (1 à [maxIds]), supprimées comprises, suivies en
  /// direct. Une opération pas encore reçue manque, sans être signalée ici ;
  /// une écriture de cet appareil en attente compte comme non confirmée.
  Stream<Loaded<List<Operation>>> watchByIds(
    String ws,
    String bookId,
    List<String> ids,
  ) => _byIds(ws, bookId, ids)
      .snapshots(includeMetadataChanges: true)
      .map(
        (snap) => _loaded(
          bookId,
          snap,
          fromCache:
              snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
        ),
      );

  /// Comme [watchByIds], lues une fois, avec les réponses de [readSince].
  Future<Loaded<List<Operation>>> readByIds(
    String ws,
    String bookId,
    List<String> ids, {
    bool cacheOnly = false,
  }) async {
    final (:snap, :confirmed) = await readOnce(
      _byIds(ws, bookId, ids),
      cacheOnly: cacheOnly,
    );
    return _loaded(bookId, snap, fromCache: !confirmed);
  }

  Query<Map<String, dynamic>> _byIds(
    String ws,
    String bookId,
    List<String> ids,
  ) {
    if (ids.isEmpty || ids.length > maxIds) {
      throw ArgumentError.value(ids.length, 'ids', 'De 1 à $maxIds opérations');
    }
    return _operations(ws, bookId).where(FieldPath.documentId, whereIn: ids);
  }

  static Loaded<List<Operation>> _loaded(
    String bookId,
    QuerySnapshot<Map<String, dynamic>> snap, {
    required bool fromCache,
  }) {
    final list = [
      for (final d in snap.docs) ?_readable(bookId, d.id, d.data()),
    ];
    return Loaded(
      list,
      fromCache: fromCache,
      skipped: snap.docs.length - list.length,
    );
  }

  /// Enregistre une opération et le mouvement du solde. Renvoie son id.
  /// [bookName] nomme le livre si la saisie est refusée plus tard.
  ///
  /// Lève [OperationUnconfirmedException] si l'issue de l'envoi est inconnue ;
  /// toute autre erreur veut dire que l'opération n'est pas enregistrée.
  Future<String> record(
    String ws,
    Member by, {
    required String bookId,
    required String bookName,
    required OpKind kind,
    required String title,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    required String categoryId,
    String note = '',
    Uint8List? photo,
  }) async {
    final now = DateTime.now();
    if (!by.can(Permission.recordCash, now)) {
      throw const OperationException(
        'Vous n\'avez pas le droit d\'enregistrer une opération.',
      );
    }
    final ref = _operations(ws, bookId).doc();
    final op = Operation(
      id: ref.id,
      bookId: bookId,
      kind: kind,
      title: title.trim(),
      currency: currency,
      amountCents: amountCents,
      rateX100: rateX100,
      date: dayStart(date),
      categoryId: categoryId,
      note: note,
      status: OpStatus.active,
      createdByUid: by.uid,
      createdByName: by.displayName,
      createdAt: now,
      createdAsInterim: by.role == Role.caissierInterim,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: photo != null,
      rev: 1,
      transferId: null,
      toCurrency: null,
      toAmountCents: null,
    );
    checkValues(op);
    _checkPhoto(photo);

    await _pending.track(
      commitCreation(_creation(ws, op, photo), ws, op, bookName),
    );
    return ref.id;
  }

  /// Enregistre un change USD↔CDF : une seule opération `exchange` et le
  /// mouvement des deux soldes (−[fromAmountCents] en [from], +[toAmountCents]
  /// en [to]) dans un seul lot. Renvoie son id. [rateX100] est le taux du jour,
  /// figé dans l'opération ; le taux effectif se déduit des deux montants.
  ///
  /// [bookName] nomme le livre si la saisie est refusée plus tard ; sans lui,
  /// le nom est relu dans le livre. Mêmes erreurs que [record], et
  /// [OperationException] aussi si le livre est archivé ou fermé à [by].
  /// [onSent] est appelé quand le change est en file et remis à Firestore :
  /// avant, l'écran n'annonce rien.
  Future<String> recordExchange(
    String ws,
    Member by, {
    required String bookId,
    required Currency from,
    required int fromAmountCents,
    required Currency to,
    required int toAmountCents,
    required int rateX100,
    required DateTime date,
    String note = '',
    String? bookName,
    void Function()? onSent,
  }) async {
    final now = DateTime.now();
    if (!by.can(Permission.transfers, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas faire de change.'
            : 'Vous n\'avez pas le droit de faire un change.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
    final ref = _operations(ws, bookId).doc();
    final op = Operation(
      id: ref.id,
      bookId: bookId,
      kind: OpKind.change,
      title: 'Change ${from.code} → ${to.code}',
      currency: from,
      amountCents: fromAmountCents,
      rateX100: rateX100,
      date: dayStart(date),
      categoryId: 'autre',
      note: note,
      status: OpStatus.active,
      createdByUid: by.uid,
      createdByName: by.displayName,
      createdAt: now,
      createdAsInterim: by.role == Role.caissierInterim,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: false,
      rev: 1,
      transferId: null,
      toCurrency: to,
      toAmountCents: toAmountCents,
    );
    checkValues(op);
    final batch = _db.batch();
    batch.set(_operations(ws, op.bookId).doc(op.id), op.toMap());
    batch.update(_book(ws, op.bookId), {
      for (final c in Currency.values)
        balanceKey(c): FieldValue.increment(op.effectCents(c)),
      'lastOpId': op.id,
    });
    await _pending.track(
      commitCreation(
        batch,
        ws,
        op,
        bookName,
        localCheck: () => _openBookName(ws, op.bookId),
        onSent: onSent,
      ),
    );
    return op.id;
  }

  /// Nom du livre, d'après cet appareil ; [OperationException] s'il est
  /// archivé ou introuvable.
  Future<String?> _openBookName(
    String ws,
    String bookId, {
    String archived =
        'Ce livre est archivé : on ne peut plus y enregistrer d\'opération.',
  }) async {
    final snap = await _book(
      ws,
      bookId,
    ).get(const GetOptions(source: Source.cache));
    final data = snap.data();
    if (data == null) {
      throw const OperationException('Ce livre est introuvable.');
    }
    if (data['archived'] == true) {
      throw OperationException(archived);
    }
    return data['name'] as String?;
  }

  /// Au-delà, on se passe de la vérification locale : les règles tranchent.
  static const _localCheckLimit = Duration(milliseconds: 500);

  /// Envoie la création de [op] en la gardant dans la file durable jusqu'à la
  /// réponse du serveur. Hors ligne, l'envoi reste en suspens, donc en file.
  ///
  /// Sert aussi aux jambes de transfert (`TransferRepository`) : [label] y
  /// remplace le libellé tiré de l'opération, et [onSent] est appelé dès que le
  /// lot est remis à Firestore, qui envoie les lots dans l'ordre reçu.
  ///
  /// [localCheck] lit le cache de l'appareil, une fois la saisie en file : une
  /// [OperationException] l'en retire sans rien envoyer ; toute autre erreur,
  /// ou un cache trop lent, laisse les règles décider. Il peut rendre le nom du
  /// livre, utilisé si [bookName] manque.
  ///
  /// [move] : l'opération est la copie d'un déplacement. Acceptée, elle reste
  /// en file : c'est la suppression de l'originale qui l'en sort.
  ///
  /// [docId] : facture que l'opération encaisse ou rembourse
  /// (`PaymentRepository`), pour l'ouvrir depuis un refus. [details] : ce qu'il
  /// faudrait ressaisir en plus du libellé.
  ///
  /// [exists] remplace [existsOnServer] après un échec, pour qui doit savoir
  /// **quelle** opération le serveur a sous un identifiant prévisible. Mêmes
  /// promesses : jamais d'après le cache, une erreur si l'on ne peut pas savoir.
  Future<void> commitCreation(
    WriteBatch batch,
    String ws,
    Operation op,
    String? bookName, {
    String? label,
    Future<String?> Function()? localCheck,
    void Function()? onSent,
    OutboxMove? move,
    String? docId,
    String? details,
    Future<bool> Function()? exists,
  }) async {
    final outbox = _outbox;
    Future<void> enqueue(String name) async {
      await outbox?.add(
        OutboxEntry(
          opId: op.id,
          bookId: op.bookId,
          bookName: name,
          label:
              label ??
              operationLabel(
                op.kind,
                op.title,
                op.amountCents,
                op.currency,
                toCurrency: op.toCurrency,
                toAmountCents: op.toAmountCents,
              ),
          dateLabel: formatDay(op.date),
          firedAtMs: op.createdAt.millisecondsSinceEpoch,
          byUid: op.createdByUid,
          move: move,
          docId: docId,
          details: details,
        ),
      );
    }

    await enqueue(bookName ?? op.bookId);
    if (localCheck != null) {
      String? name;
      try {
        name = await localCheck().timeout(_localCheckLimit);
      } on OperationException {
        // Rien n'est parti : la saisie quitte la file, l'écran dit pourquoi.
        await outbox?.acknowledge(op.id);
        rethrow;
      } catch (_) {
        // Cache vide, illisible ou trop lent.
      }
      if (bookName == null && name != null) await enqueue(name);
    }
    await commitQueued(
      outbox,
      op.id,
      commit: () {
        final sent = batch.commit();
        onSent?.call();
        return sent;
      },
      existsOnServer: exists ?? () => existsOnServer(ws, op.bookId, op.id),
    );
    if (move == null) await outbox?.acknowledge(op.id);
  }

  Future<bool?> changeOnServer(OutboxEntry e) => changeLanded(_db, e.change!);

  /// Entrée de file d'une correction de [op], nommée [verb] à l'écran.
  OutboxEntry _changeEntry(
    String ws,
    Member by,
    Operation op,
    String verb, {
    required Map<String, Object?> expect,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return OutboxEntry(
      opId: OutboxEntry.changeKey(op.id, by.uid, now),
      bookId: op.bookId,
      // Sans lecture du livre : elle retarderait l'envoi.
      bookName: '',
      label:
          '$verb : ${operationLabel(op.kind, op.title, op.amountCents, op.currency, toCurrency: op.toCurrency, toAmountCents: op.toAmountCents)}',
      dateLabel: formatDay(op.date),
      firedAtMs: now,
      byUid: by.uid,
      change: OutboxChange(
        path: _operations(ws, op.bookId).doc(op.id).path,
        rev: op.rev + 1,
        expect: expect,
      ),
    );
  }

  /// Vrai si le serveur a l'opération, jamais d'après le cache. Lève une
  /// erreur s'il ne répond pas, refuse la lecture, ou si le document porte
  /// encore une écriture de cet appareil (il ne prouve alors rien).
  Future<bool> existsOnServer(String ws, String bookId, String opId) async {
    final snap = await _operations(
      ws,
      bookId,
    ).doc(opId).get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Opération pas encore confirmée : $opId');
    }
    return snap.exists;
  }

  /// Pourquoi [op], échéance d'une récurrence, ne peut encore être ni modifiée,
  /// ni déplacée, ni supprimée par [by] ; `null` si elle le peut, ou si c'est une
  /// autre opération.
  ///
  /// Son identifiant est commun à tous les appareils. Tant que sa création
  /// attend le serveur, un collègue a pu enregistrer la même échéance avant :
  /// notre création serait refusée, mais l'écriture partie derrière elle
  /// toucherait la sienne. Vaut aussi après un redémarrage, d'après la file
  /// durable et la copie de l'appareil ; illisible, celle-ci ne prouve rien.
  Future<String?> occurrenceRefusal(String ws, Member by, Operation op) async {
    if (!op.id.startsWith(occurrenceIdPrefix)) return null;
    // L'entrée d'une autre personne attend son retour, peut-être longtemps : ses
    // écritures ne sont pas les nôtres.
    final queued =
        _outbox?.pending.any(
          (e) =>
              e.isOccurrence &&
              e.opId == op.id &&
              e.bookId == op.bookId &&
              e.byUid == by.uid,
        ) ??
        false;
    if (queued) return _msgOccurrenceWaiting;
    try {
      final snap = await _operations(ws, op.bookId)
          .doc(op.id)
          .get(const GetOptions(source: Source.cache))
          .timeout(_localCheckLimit);
      // Au-delà de la première révision, c'est une correction qui attend, faite
      // sur une création déjà confirmée.
      return snap.metadata.hasPendingWrites && snap.data()?['rev'] == 1
          ? _msgOccurrenceWaiting
          : null;
    } catch (_) {
      return 'Cette échéance n\'a pas pu être vérifiée sur cet appareil. '
          'Réessayez dans un instant.';
    }
  }

  static const _msgOccurrenceWaiting =
      'Cette échéance n\'est pas encore confirmée par le serveur : un collègue a '
      'pu enregistrer la même. Vous pourrez la modifier, la déplacer ou la '
      'supprimer une fois connecté.';

  Future<void> _checkOccurrence(String ws, Member by, Operation op) async {
    final refusal = await occurrenceRefusal(ws, by, op);
    if (refusal != null) throw OperationException(refusal);
  }

  /// Remplace [before] par [after] (montant, titre, date…), corrige le solde
  /// de l'écart et trace `operationEdited`. L'auteur et la date de saisie ne
  /// changent jamais. Sans aucun changement ni photo, rien n'est écrit.
  ///
  /// Une modification n'entre pas dans la file durable : [onSent] est appelé
  /// quand le lot est remis à Firestore, et l'écran n'annonce rien avant.
  ///
  /// Refusée, comme [delete] et [moveTo], pour [occurrenceRefusal].
  Future<void> edit(
    String ws,
    Member by, {
    required Operation before,
    required Operation after,
    Uint8List? newPhoto,
    void Function()? onSent,
  }) async {
    _checkCanChange(by);
    if (after.id != before.id || after.bookId != before.bookId) {
      throw const OperationException(
        'Une opération ne peut pas être remplacée par une autre.',
      );
    }
    if (before.status == OpStatus.deleted) throw _alreadyDeleted;
    if (before.transferId != null) throw _linkedToTransfer;
    if (before.paymentId != null) throw _linkedToPayment;
    if (before.kind == OpKind.change || after.kind == OpKind.change) {
      throw const OperationException(
        'Un change ne se modifie pas. Supprimez-le, puis refaites-le.',
      );
    }
    if (after.status == OpStatus.deleted) {
      throw const OperationException(
        'Une modification ne peut pas supprimer l\'opération.',
      );
    }
    checkValues(after);
    _checkPhoto(newPhoto);
    // La relecture du cache compte aussi comme écriture en attente.
    await _pending.track(_commitEdit(ws, by, before, after, newPhoto, onSent));
  }

  Future<void> _commitEdit(
    String ws,
    Member by,
    Operation before,
    Operation after,
    Uint8List? newPhoto,
    void Function()? onSent,
  ) async {
    await _checkOccurrence(ws, by, before);
    final current = await _cachedOr(ws, before);
    final old = current.toMap();
    final wanted = <String, Object?>{
      'kind': after.kind.code,
      'title': after.title.trim(),
      'currency': after.currency.code,
      'amountCents': after.amountCents,
      'rateX100': after.rateX100,
      'date': dateToMs(dayStart(after.date)),
      'categoryId': after.categoryId,
      'note': after.note,
      'hasAttachment': current.hasAttachment || newPhoto != null,
    };
    final changes = {
      for (final e in wanted.entries)
        if (old[e.key] != e.value) e.key: e.value,
    };
    if (changes.isEmpty && newPhoto == null) return;

    final batch = _db.batch();
    final auditId = _audit.newId(ws);
    _addTracedChange(
      batch,
      ws,
      by,
      current,
      auditId: auditId,
      changes: changes,
      effectAfter: after.effectCents,
      action: AuditAction.operationEdited,
      detail: _editDetail(current, after, changes.keys.toSet(), newPhoto),
    );
    if (newPhoto != null) {
      _addPhoto(batch, ws, current.bookId, current.id, newPhoto);
    }
    final entry = _changeEntry(
      ws,
      by,
      current,
      'Modification',
      expect: {'lastAuditId': auditId},
    );
    await commitChange(
      _outbox,
      entry,
      commit: () {
        final sent = batch.commit();
        onSent?.call();
        return sent;
      },
      landed: () => changeLanded(_db, entry.change!),
    );
  }

  /// Suppression logique : la ligne reste, le solde est restitué et
  /// `operationDeleted` est tracé. Une opération supprimée ne revient pas.
  Future<void> delete(String ws, Member by, Operation op) async {
    _checkCanChange(by);
    if (op.status == OpStatus.deleted) throw _alreadyDeleted;
    if (op.transferId != null) throw _linkedToTransfer;
    if (op.paymentId != null) throw _linkedToPayment;
    await _pending.track(
      _checkOccurrence(ws, by, op).then((_) => _commitDelete(ws, by, op)),
    );
  }

  /// [movedTo] : livre où l'opération vient d'être copiée, nommé au journal ;
  /// [auditId] : entrée d'audit réservée d'avance.
  Future<void> _commitDelete(
    String ws,
    Member by,
    Operation op, {
    Book? movedTo,
    String? auditId,
  }) async {
    final current = await _cachedOr(ws, op);
    final what = movedTo == null
        ? 'Opération supprimée'
        : 'Déplacée vers « ${movedTo.name} »';
    final batch = _db.batch();
    final traceId = auditId ?? _audit.newId(ws);
    _addTracedChange(
      batch,
      ws,
      by,
      current,
      auditId: traceId,
      changes: {'status': OpStatus.deleted.name},
      effectAfter: (_) => 0,
      action: AuditAction.operationDeleted,
      detail:
          '$what : « ${current.title} » '
          '(${_kindFr(current.kind)}, '
          '${current.amountText})',
    );
    if (movedTo != null) {
      await batch.commit();
      return;
    }
    final entry = _changeEntry(
      ws,
      by,
      current,
      'Suppression',
      expect: {'lastAuditId': traceId},
    );
    await commitChange(
      _outbox,
      entry,
      commit: batch.commit,
      landed: () => changeLanded(_db, entry.change!),
    );
  }

  // --------------------------------------------- Import : CashBook, sauvegarde

  /// Au-delà, l'issue d'une ligne est tenue pour inconnue.
  static const _importCheckLimit = Duration(seconds: 15);

  /// Identifiants des lignes importées déjà dans le livre, lus sur le serveur :
  /// ceux qui commencent par [prefix], terminé par `_` (CashBook par défaut).
  /// Une ligne importée puis supprimée en fait partie : elle ne revient pas.
  Future<Set<String>> importedIds(
    String ws,
    String bookId, {
    String prefix = cashbookIdPrefix,
  }) async {
    assert(prefix.endsWith('_'), prefix);
    // « ` » suit « _ » dans l'ordre des identifiants.
    final end = '${prefix.substring(0, prefix.length - 1)}`';
    final snap = await _operations(ws, bookId)
        .where(FieldPath.documentId, isGreaterThanOrEqualTo: prefix)
        .where(FieldPath.documentId, isLessThan: end)
        .get(const GetOptions(source: Source.server));
    return {for (final d in snap.docs) d.id};
  }

  /// Enregistre [op], tirée d'une ligne de CashBook (`cashbookOperation`) ou
  /// d'une sauvegarde (`restoredOperation`), et le mouvement du solde. Faux si le
  /// serveur l'avait déjà.
  ///
  /// Une transaction, et non un lot : hors ligne elle échoue au lieu d'attendre
  /// en file, donc rien ne part plus tard sans qu'on le sache. Rien n'entre dans
  /// la file durable non plus : le fichier est la copie, le relancer suffit.
  ///
  /// Un échec ne prouve rien seul : la ligne est relue sur le serveur. Absente,
  /// l'erreur ressort ; relecture impossible, [OperationUnconfirmedException].
  Future<bool> importLine(String ws, Member by, Operation op) async {
    _checkCanImport(by);
    checkValues(op);
    return _pending.track(_importLine(ws, op));
  }

  Future<bool> _importLine(String ws, Operation op) async {
    try {
      await _db.runTransaction<void>((tx) async {
        tx.set(_operations(ws, op.bookId).doc(op.id), op.toMap());
        tx.update(_book(ws, op.bookId), _creationMove(op));
      });
      return true;
    } catch (e, stack) {
      final bool exists;
      try {
        exists = await existsOnServer(
          ws,
          op.bookId,
          op.id,
        ).timeout(_importCheckLimit);
      } catch (_) {
        Error.throwWithStackTrace(OperationUnconfirmedException(e), stack);
      }
      if (!exists) rethrow;
      return false;
    }
  }

  /// Trace le lancement d'un import dans le livre [bookId]. Échoue hors ligne,
  /// comme [importLine].
  Future<void> logImport(
    String ws,
    Member by, {
    required String bookId,
    required String detail,
  }) async {
    _checkCanImport(by);
    final entry = _audit.entryMap(
      by: by,
      action: AuditAction.operationsImported,
      bookId: bookId,
      targetId: bookId,
      detail: detail,
    );
    final ref = _audit.entryRef(ws, _audit.newId(ws));
    await _pending.track(
      _db.runTransaction<void>((tx) async => tx.set(ref, entry)),
    );
  }

  static void _checkCanImport(Member by) {
    if (by.role != Role.directeur || by.status != MemberStatus.active) {
      throw const OperationException(
        'Seul le Directeur peut importer des opérations.',
      );
    }
  }

  // ------------------------------------------------------ Copie, déplacement

  /// Au-delà, la photo est tenue pour illisible : rien n'est encore parti.
  static const _photoReadLimit = Duration(seconds: 15);

  /// Opérations en cours de déplacement : hors ligne, l'originale reste à
  /// l'écran, et un second déplacement en ferait une seconde copie.
  final _moving = <String>{};

  /// Copie [op] dans [target] comme une nouvelle opération de [by], photo
  /// comprise ; l'originale ne change pas. Renvoie l'id de la copie.
  ///
  /// [sourceName] nomme le livre d'origine dans la note ; sans lui, le nom est
  /// relu. Mêmes erreurs que [record]. [onSent] est appelé quand la copie est
  /// en file et remise à Firestore : avant, l'écran n'annonce rien.
  Future<String> copyTo(
    String ws,
    Member by,
    Operation op, {
    required Book target,
    String? sourceName,
    void Function()? onSent,
  }) async {
    _checkCanMove(by, op, target);
    return _pending.track(_copy(ws, by, op, target, sourceName, onSent));
  }

  /// Copie [op] dans [target], puis supprime l'originale en le traçant.
  ///
  /// Les deux lots ne sont pas atomiques. La suppression n'est lancée qu'une
  /// fois la copie acceptée par le serveur : hors ligne, le futur attend, et si
  /// l'application se ferme entre-temps l'originale reste. Au pire l'opération
  /// est en double, jamais perdue.
  ///
  /// Tout échec est une [OperationException] qui dit où en est l'opération,
  /// y compris quand la copie existe et que l'originale n'a pas été supprimée.
  /// [sourceName] et [onSent] (pour la copie) comme pour [copyTo].
  Future<void> moveTo(
    String ws,
    Member by,
    Operation op, {
    required Book target,
    String? sourceName,
    void Function()? onSent,
  }) async {
    _checkCanMove(by, op, target);
    final key = _operations(ws, op.bookId).doc(op.id).path;
    if (!_moving.add(key)) {
      throw const OperationException(
        'Cette opération est déjà en cours de déplacement. Attendez la réponse '
        'du serveur.',
      );
    }
    final open = _outbox?.openMove(op.bookId, op.id);
    if (open != null) {
      _moving.remove(key);
      throw OperationException(
        'Un déplacement de cette opération vers « ${open.bookName} » est déjà '
        'parti de cet appareil. Vérifiez les deux livres : un second '
        'déplacement la compterait deux fois.',
      );
    }
    try {
      await _pending.track(_move(ws, by, op, target, sourceName, onSent));
    } finally {
      _moving.remove(key);
    }
  }

  Future<void> _move(
    String ws,
    Member by,
    Operation op,
    Book target,
    String? sourceName,
    void Function()? onSent,
  ) async {
    // Une fois ici, l'échéance est confirmée, et son identifiant ne sert plus à
    // une autre : la suppression différée ne vise qu'elle.
    await _checkOccurrence(ws, by, op);
    final move = OutboxMove(
      bookId: op.bookId,
      opId: op.id,
      auditId: _audit.newId(ws),
    );
    final String copyId;
    try {
      // Rend la main seulement quand le serveur a la copie.
      copyId = await _copy(ws, by, op, target, sourceName, onSent, move: move);
    } on OperationException {
      rethrow;
    } on OperationUnconfirmedException {
      throw OperationException(
        'La copie dans « ${target.name} » n\'a pas pu être confirmée. '
        'L\'originale n\'a pas été supprimée. Vérifiez « ${target.name} » avant '
        'de refaire le déplacement.',
      );
    } catch (_) {
      throw OperationException(
        'La copie dans « ${target.name} » a été refusée. L\'opération n\'a pas '
        'été déplacée : l\'originale est intacte.',
      );
    }
    try {
      await _commitDelete(ws, by, op, movedTo: target, auditId: move.auditId);
    } catch (e) {
      final original = await _originalAfter(ws, move, e);
      if (original != _Original.deletedByUs) {
        await _keepMoveOpen(copyId, target.name, original);
        throw OperationException(_moveFailure(original));
      }
    }
    await _outbox?.acknowledge(copyId);
  }

  /// La copie existe, l'originale n'a pas été supprimée par ce déplacement :
  /// la saisie reste signalée, même après un redémarrage. Sans réponse claire,
  /// elle attend d'être jugée ([Outbox.reconcile]).
  Future<void> _keepMoveOpen(
    String copyId,
    String targetName,
    _Original? original,
  ) async {
    final outbox = _outbox;
    if (original == null) {
      outbox?.release(copyId);
    } else {
      await outbox?.refuse(
        copyId,
        toVerify: true,
        notice: _notice(targetName, original),
      );
    }
  }

  static String _moveFailure(_Original? original) {
    const kept =
        'L\'opération a été copiée, mais l\'originale n\'a pas pu être '
        'supprimée';
    return switch (original) {
      null =>
        'L\'opération a été copiée, mais la suppression de l\'originale n\'a '
            'pas pu être confirmée. Elle est peut-être comptée deux fois : '
            'vérifiez les deux livres, sans refaire le déplacement.',
      _Original.deletedByOther =>
        '$kept par ce déplacement — vérifiez les deux livres : elle a déjà été '
            'supprimée ou déplacée autrement. La copie est peut-être en trop.',
      _Original.missing =>
        '$kept : elle est introuvable. Vérifiez les deux livres.',
      _ =>
        '$kept. Elle est comptée deux fois : vérifiez les deux livres et '
            'supprimez celle qui est en trop, sans refaire le déplacement.',
    };
  }

  static String _notice(String target, _Original original) =>
      switch (original) {
        _Original.deletedByOther =>
          'Copiée dans « $target », mais l\'originale a été supprimée ou '
              'déplacée autrement : la copie est peut-être en trop. Vérifiez '
              'les deux livres.',
        _Original.missing =>
          'Copiée dans « $target », mais l\'originale est introuvable : '
              'vérifiez les deux livres.',
        _ => originalKeptNotice(target),
      };

  /// Pour [Outbox.reconcile] : `null` si le déplacement [e], dont la copie est
  /// sur le serveur, a bien supprimé l'originale ; sinon, ce qu'il faut dire.
  /// Lève une erreur si le serveur ne répond pas ou refuse la lecture.
  Future<String?> moveNotice(String ws, OutboxEntry e) async {
    final move = e.move;
    if (move == null) return null;
    final original = await _originalOnServer(ws, move);
    return original == _Original.deletedByUs
        ? null
        : _notice(e.bookName, original);
  }

  /// État de l'originale après l'échec [error] de sa suppression ; `null` si
  /// on ne peut pas le savoir. Comme pour une création, un refus peut suivre
  /// une confirmation perdue.
  Future<_Original?> _originalAfter(
    String ws,
    OutboxMove move,
    Object error,
  ) async {
    if (error is FirebaseException && _undecided.contains(error.code)) {
      return null;
    }
    try {
      return await _originalOnServer(ws, move);
    } catch (_) {
      if (error is! OperationException) return null;
      // Refus de cet appareil : rien n'est parti.
      return identical(error, _alreadyDeleted)
          ? _Original.deletedByOther
          : identical(error, _notFound)
          ? _Original.missing
          : _Original.kept;
    }
  }

  /// « Supprimée » ne suffit pas : un autre déplacement, ou un collègue, a pu
  /// le faire. Seule l'entrée d'audit réservée par [move] prouve que c'est lui.
  Future<_Original> _originalOnServer(String ws, OutboxMove move) async {
    final snap = await _operations(
      ws,
      move.bookId,
    ).doc(move.opId).get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Suppression pas encore confirmée : ${move.opId}');
    }
    final data = snap.data();
    if (data == null) return _Original.missing;
    if (data['status'] != OpStatus.deleted.name) return _Original.kept;
    return data['lastAuditId'] == move.auditId
        ? _Original.deletedByUs
        : _Original.deletedByOther;
  }

  /// Contrôles d'après cet appareil, lecture de la photo, puis envoi de la
  /// copie ; [move] si l'originale doit être supprimée ensuite.
  Future<String> _copy(
    String ws,
    Member by,
    Operation op,
    Book target,
    String? sourceName,
    void Function()? onSent, {
    OutboxMove? move,
  }) async {
    await _fromCache(
      () => _openBookName(ws, target.id, archived: _targetArchived(target)),
    );
    final cachedName = await _fromCache(
      () => _openBookName(
        ws,
        op.bookId,
        archived:
            'Le livre d\'origine est archivé : ses opérations ne se déplacent '
            'ni ne se copient.',
      ),
    );
    // Une ligne périmée à l'écran serait copiée avec l'ancien montant.
    await _fromCache(() => _current(ws, op));
    final from = sourceName ?? cachedName;
    if (from == null) {
      throw const OperationException(
        'Le livre d\'origine n\'a pas pu être lu. Rien n\'a été copié.',
      );
    }
    final photo = op.hasAttachment ? await _photoToCopy(ws, op) : null;

    final ref = _operations(ws, target.id).doc();
    final copy = Operation(
      id: ref.id,
      bookId: target.id,
      kind: op.kind,
      title: op.title,
      currency: op.currency,
      amountCents: op.amountCents,
      rateX100: op.rateX100,
      date: op.date,
      categoryId: op.categoryId,
      note: _copyNote(op, from),
      status: OpStatus.active,
      createdByUid: by.uid,
      createdByName: by.displayName,
      createdAt: DateTime.now(),
      createdAsInterim: by.role == Role.caissierInterim,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: photo != null,
      rev: 1,
      transferId: null,
      toCurrency: null,
      toAmountCents: null,
    );
    checkValues(copy);
    _checkPhoto(photo);
    final label = operationLabel(
      copy.kind,
      copy.title,
      copy.amountCents,
      copy.currency,
    );
    await commitCreation(
      _creation(ws, copy, photo),
      ws,
      copy,
      target.name,
      label: '${move == null ? 'Copie' : 'Déplacement'} : $label',
      onSent: onSent,
      move: move,
    );
    return ref.id;
  }

  /// Origine de la copie, puis la note d'origine, coupée à la limite.
  static String _copyNote(Operation op, String from) {
    final origin =
        'Copie de « ${op.title} » (livre $from, ${formatDay(op.date)})';
    final note = op.note.trim();
    return truncate(note.isEmpty ? origin : '$origin — $note', _maxNoteLength);
  }

  Future<Uint8List> _photoToCopy(String ws, Operation op) async {
    final Uint8List? photo;
    try {
      photo = await loadPhoto(ws, op.bookId, op.id).timeout(_photoReadLimit);
    } catch (_) {
      // Hors ligne et jamais ouverte ici, ou réseau trop lent.
      throw const OperationException(
        'La photo de cette opération n\'a pas pu être lue. Rien n\'a été '
        'copié : réessayez avec une bonne connexion.',
      );
    }
    if (photo == null) {
      throw const OperationException(
        'La pièce jointe est introuvable : l\'opération ne peut pas être '
        'copiée.',
      );
    }
    return photo;
  }

  /// Contrôle [read] du cache : une [OperationException] passe ; un cache vide,
  /// illisible ou trop lent rend `null`, et les règles tranchent.
  static Future<T?> _fromCache<T>(Future<T> Function() read) async {
    try {
      return await read().timeout(_localCheckLimit);
    } on OperationException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Photo d'une opération, ou `null` si elle n'en a pas.
  Future<Uint8List?> loadPhoto(String ws, String bookId, String opId) async {
    final data = (await _photo(ws, bookId, opId).get()).data();
    final bytes = data?['bytes'];
    return bytes is Blob ? bytes.bytes : null;
  }

  // ------------------------------------------------------------------ Lots

  /// Lot d'une entrée ou d'une sortie : l'opération, le solde et la photo.
  WriteBatch _creation(String ws, Operation op, Uint8List? photo) {
    final batch = _db.batch();
    batch.set(_operations(ws, op.bookId).doc(op.id), op.toMap());
    batch.update(_book(ws, op.bookId), _creationMove(op));
    if (photo != null) _addPhoto(batch, ws, op.bookId, op.id, photo);
    return batch;
  }

  /// Mouvement du livre pour une opération nouvelle ; un change en bouge les
  /// deux soldes.
  static Map<String, Object?> _creationMove(Operation op) => {
    for (final c in Currency.values)
      if (c == op.currency || c == op.toCurrency)
        balanceKey(c): FieldValue.increment(op.effectCents(c)),
    'lastOpId': op.id,
  };

  /// Ajoute au lot l'opération avancée d'une révision, l'écart de solde et
  /// l'entrée d'audit.
  void _addTracedChange(
    WriteBatch batch,
    String ws,
    Member by,
    Operation current, {
    required Map<String, Object?> changes,
    required int Function(Currency) effectAfter,
    required AuditAction action,
    required String detail,
    String? auditId,
  }) {
    auditId ??= _audit.newId(ws);
    batch.update(_operations(ws, current.bookId).doc(current.id), {
      ...changes,
      'updatedAt': dateToMs(DateTime.now()),
      'lastAuditId': auditId,
      'rev': current.rev + 1,
    });
    // Toujours écrit, même sans effet sur le solde : les règles exigent que
    // le livre nomme l'opération.
    batch.update(_book(ws, current.bookId), {
      for (final c in Currency.values)
        balanceKey(c): FieldValue.increment(
          effectAfter(c) - current.effectCents(c),
        ),
      'lastOpId': current.id,
    });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: action,
        bookId: current.bookId,
        targetId: current.id,
        detail: detail,
      ),
    );
  }

  void _addPhoto(
    WriteBatch batch,
    String ws,
    String bookId,
    String opId,
    Uint8List bytes,
  ) => batch.set(_photo(ws, bookId, opId), {
    'bytes': Blob(bytes),
    'contentType': 'image/jpeg',
  });

  // --------------------------------------------------------------- Contrôles

  static const _alreadyDeleted = OperationException(
    'Cette opération est déjà supprimée.',
  );

  static const _notFound = OperationException(
    'Cette opération est introuvable.',
  );

  static String _targetArchived(Book target) =>
      'Le livre de destination « ${target.name} » est archivé : on ne peut plus '
      'y enregistrer d\'opération.';

  static const _linkedToTransfer = OperationException(
    'Cette opération fait partie d\'un transfert : elle ne se modifie ni ne '
    'se supprime seule.',
  );

  static const _linkedToPayment = OperationException(
    'Cette opération est liée à une facture : annulez le paiement depuis la '
    'facture.',
  );

  /// [seen] relue dans le cache, ou telle quelle si le cache est vide ou trop
  /// lent. Jamais d'attente du serveur : l'application peut se fermer avant que
  /// le lot existe. Une révision périmée est refusée par les règles.
  Future<Operation> _cachedOr(String ws, Operation seen) async =>
      await _fromCache(() => _current(ws, seen)) ?? seen;

  /// Relit l'opération dans le cache : l'écart de solde se calcule sur ce qui
  /// est stocké, et une version périmée est refusée plutôt que d'écraser
  /// l'autre. L'auteur et l'heure comptent aussi : sous l'identifiant d'une
  /// échéance, l'opération d'un collègue a pu remplacer celle de l'écran, à la
  /// même révision.
  Future<Operation> _current(String ws, Operation seen) async {
    final snap = await _operations(
      ws,
      seen.bookId,
    ).doc(seen.id).get(const GetOptions(source: Source.cache));
    final data = snap.data();
    if (data == null) throw _notFound;
    final current = _operation(seen.bookId, seen.id, data);
    if (current.status == OpStatus.deleted) throw _alreadyDeleted;
    if (current.rev != seen.rev ||
        current.createdByUid != seen.createdByUid ||
        dateToMs(current.createdAt) != dateToMs(seen.createdAt)) {
      throw const OperationException(
        'Cette opération a été modifiée entre-temps. Rouvrez-la et '
        'recommencez.',
      );
    }
    return current;
  }

  static void _checkCanChange(Member by) {
    if (!by.can(Permission.editOrDeleteCash, DateTime.now())) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent modifier ou '
        'supprimer une opération.',
      );
    }
  }

  static void _checkCanMove(Member by, Operation op, Book target) {
    if (!by.can(Permission.editOrDeleteCash, DateTime.now())) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent déplacer ou '
        'copier une opération.',
      );
    }
    if (op.status == OpStatus.deleted) throw _alreadyDeleted;
    if (op.transferId != null) {
      throw const OperationException(
        'Cette opération fait partie d\'un transfert : elle ne se déplace ni ne '
        'se copie.',
      );
    }
    if (op.paymentId != null) throw _linkedToPayment;
    if (op.kind == OpKind.change) {
      throw const OperationException('Un change ne se déplace ni ne se copie.');
    }
    if (target.id == op.bookId) {
      throw const OperationException('Choisissez un autre livre.');
    }
    if (by.role != Role.directeur &&
        !(by.bookIds.contains(op.bookId) && by.bookIds.contains(target.id))) {
      throw const OperationException('Vous n\'avez pas accès aux deux livres.');
    }
    if (target.archived) {
      throw OperationException(_targetArchived(target));
    }
  }

  /// Mêmes bornes que `isOperationShape` dans les règles.
  static void checkValues(Operation op) {
    final to = op.toCurrency, toAmount = op.toAmountCents;
    final valid = op.kind == OpKind.change
        ? to != null &&
              to != op.currency &&
              toAmount != null &&
              toAmount >= 1 &&
              toAmount <= maxAmountCents
        : to == null && toAmount == null;
    if (!valid) {
      throw const OperationException(
        'Un change demande deux devises différentes et deux montants valides.',
      );
    }
    if (op.amountCents < 1) {
      throw const OperationException('Le montant doit être supérieur à zéro.');
    }
    if (op.amountCents > maxAmountCents) {
      throw OperationException(
        'Le montant dépasse le maximum autorisé '
        '(${formatMoney(maxAmountCents, op.currency)}).',
      );
    }
    if (op.rateX100 < 1) {
      throw const OperationException(
        'Aucun taux de change n\'est fixé. Le Directeur ou le Chargé des '
        'finances doit d\'abord en fixer un.',
      );
    }
    if (op.rateX100 > maxRateX100) {
      throw const OperationException('Le taux de change est trop élevé.');
    }
    final title = op.title.trim();
    if (title.isEmpty) {
      throw const OperationException('Le titre est obligatoire.');
    }
    if (title.length > _maxTitleLength) {
      throw const OperationException(
        'Le titre ne peut pas dépasser $_maxTitleLength caractères.',
      );
    }
    if (op.note.length > _maxNoteLength) {
      throw const OperationException(
        'La note ne peut pas dépasser $_maxNoteLength caractères.',
      );
    }
    if (!categories.any((c) => c.id == op.categoryId)) {
      throw const OperationException('Choisissez une catégorie de la liste.');
    }
    final day = dayStart(op.date);
    final ms = day.millisecondsSinceEpoch;
    if (day.year < 1970 || day.year > 2099 || ms <= 0 || ms >= _maxDateMs) {
      throw const OperationException(
        'La date doit être comprise entre 1970 et 2099.',
      );
    }
  }

  static void _checkPhoto(Uint8List? photo) {
    if (photo == null) return;
    if (photo.isEmpty) {
      throw const OperationException('La photo est vide.');
    }
    if (photo.length > maxPhotoBytes) {
      throw const OperationException(
        'La photo est trop lourde (250 Ko au maximum).',
      );
    }
  }

  // ------------------------------------------------------------------ Aides

  static Operation _operation(
    String bookId,
    String id,
    Map<String, dynamic> data,
  ) => Operation.fromMap(bookId, id, Map<String, Object?>.from(data));

  /// Opération lisible, ou `null` si le document est illisible : il est
  /// ignoré au lieu de faire échouer le flux.
  static Operation? _readable(
    String bookId,
    String id,
    Map<String, dynamic> data,
  ) {
    try {
      return _operation(bookId, id, data);
    } on ArgumentError catch (_) {
      debugPrint('Opération illisible ignorée : $id');
    } on StateError catch (_) {
      debugPrint('Opération illisible ignorée : $id');
    } on TypeError catch (_) {
      debugPrint('Opération illisible ignorée : $id');
    } on FormatException catch (_) {
      debugPrint('Opération illisible ignorée : $id');
    }
    return null;
  }

  /// Champ du livre qui porte le solde en [c].
  static String balanceKey(Currency c) => switch (c) {
    Currency.usd => 'balanceUsdCents',
    Currency.cdf => 'balanceCdfCents',
  };

  static String _kindFr(OpKind k) => switch (k) {
    OpKind.entree => 'entrée',
    OpKind.sortie => 'sortie',
    OpKind.change => 'change',
  };

  /// Titre raccourci pour que l'ancien et le nouveau tiennent dans le détail
  /// d'audit ([AuditLog.maxDetailLength]).
  static String _shortTitle(String title) {
    const max = 50;
    if (title.length <= max) return title;
    final out = StringBuffer();
    for (final rune in title.runes) {
      final c = String.fromCharCode(rune);
      if (out.length + c.length >= max) break;
      out.write(c);
    }
    return '$out…';
  }

  static String _editDetail(
    Operation old,
    Operation now,
    Set<String> changed,
    Uint8List? newPhoto,
  ) {
    final newTitle = changed.contains('title');
    final parts = [
      if (changed.contains('kind'))
        'sens : ${_kindFr(old.kind)} → ${_kindFr(now.kind)}',
      if (changed.contains('amountCents') || changed.contains('currency'))
        'montant : ${formatMoney(old.amountCents, old.currency)} → '
            '${formatMoney(now.amountCents, now.currency)}',
      if (newTitle)
        'titre : « ${_shortTitle(old.title)} » → '
            '« ${_shortTitle(now.title.trim())} »',
      if (changed.contains('rateX100')) 'taux',
      if (changed.contains('date'))
        'date : ${formatDay(old.date)} → ${formatDay(now.date)}',
      if (changed.contains('categoryId')) 'catégorie',
      if (changed.contains('note')) 'note',
      if (newPhoto != null) 'photo',
    ];
    final name = newTitle ? '' : ' : « ${old.title} »';
    return 'Opération modifiée$name (${parts.join(', ')})';
  }
}
