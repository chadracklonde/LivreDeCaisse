import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/transfer.dart';
import 'audit_log.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'outbox.dart';
import 'pending_writes.dart';

/// Transferts entre livres (`workspaces/{ws}/transfers`).
///
/// Chaque étape part dans un seul lot, qui ne touche qu'un livre : le
/// transfert, son opération (« jambe ») et le solde du livre. Les règles
/// refusent l'un sans les autres, et une étape faite deux fois.
class TransferRepository {
  /// [outbox] est `null` si l'appareil ne mémorise rien. [operations] envoie
  /// les jambes ; à défaut, un dépôt construit sur les mêmes services.
  TransferRepository(
    this._db,
    this._audit,
    this._pending,
    Outbox? outbox, {
    OperationRepository? operations,
  }) : _operations =
           operations ??
           OperationRepository(_db, _audit, pending: _pending, outbox: outbox);

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;
  final OperationRepository _operations;

  CollectionReference<Map<String, dynamic>> _transfers(String ws) =>
      _db.collection('workspaces').doc(ws).collection('transfers');

  DocumentReference<Map<String, dynamic>> _book(String ws, String bookId) =>
      _db.collection('workspaces').doc(ws).collection('books').doc(bookId);

  DocumentReference<Map<String, dynamic>> _op(
    String ws,
    String bookId,
    String opId,
  ) => _book(ws, bookId).collection('operations').doc(opId);

  // ---------------------------------------------------------------- Lecture

  /// Transferts en transit au départ ou à l'arrivée du livre [bookId], du plus
  /// récent au plus ancien. Ceux qui sont reçus ou annulés ne sont pas lus :
  /// leur nombre ne cesse de croître, et leurs opérations sont dans les livres.
  Stream<Loaded<List<Transfer>>> watchForBook(String ws, String bookId) =>
      _watchBook(ws, bookId).map(_toLoaded);

  /// Transferts en transit que [me] peut voir, chacun une seule fois même s'il
  /// a accès aux deux livres. Un livre dont la lecture échoue rend le résultat
  /// `incomplete`.
  Stream<Loaded<List<Transfer>>> watchInTransit(String ws, Member me) {
    // Le Directeur voit tout ; pour les autres, les règles n'acceptent qu'une
    // liste par livre.
    final found = me.role == Role.directeur
        ? _watchQuery(_waiting(ws))
        : _merge([
            for (final b in me.bookIds.toSet()) _watchBook(ws, b),
          ], tolerant: true);
    return found.map(_toLoaded);
  }

  Query<Map<String, dynamic>> _waiting(String ws) =>
      _transfers(ws).where('status', isEqualTo: TransferStatus.sent.name);

  Stream<_Found> _watchBook(String ws, String bookId) => _merge([
    for (final field in const ['fromBookId', 'toBookId'])
      _watchQuery(_waiting(ws).where(field, isEqualTo: bookId)),
  ], tolerant: false);

  Stream<_Found> _watchQuery(Query<Map<String, dynamic>> query) => query
      .snapshots(includeMetadataChanges: true)
      .map(
        (snap) => _Found({
          for (final d in snap.docs) d.id: _readable(d.id, d.data()),
        }, fromCache: snap.metadata.isFromCache),
      );

  /// Réunit [sources], dès que toutes ont répondu. Une source en erreur est
  /// signalée comme telle, ou, si [tolerant], comptée comme manquante.
  static Stream<_Found> _merge(
    List<Stream<_Found>> sources, {
    required bool tolerant,
  }) {
    if (sources.isEmpty) return Stream.value(const _Found({}));
    final latest = List<_Found?>.filled(sources.length, null);
    final subs = <StreamSubscription<_Found>>[];
    late final StreamController<_Found> controller;
    void set(int i, _Found found) {
      latest[i] = found;
      if (latest.contains(null)) return;
      final all = latest.cast<_Found>();
      controller.add(
        _Found(
          {for (final f in all) ...f.byId},
          fromCache: all.any((f) => f.fromCache),
          incomplete: all.any((f) => f.incomplete),
        ),
      );
    }

    controller = StreamController<_Found>(
      onListen: () {
        for (final (i, source) in sources.indexed) {
          subs.add(
            source.listen(
              (found) => set(i, found),
              onError: tolerant
                  ? (Object _) => set(i, const _Found({}, incomplete: true))
                  : controller.addError,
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

  static Loaded<List<Transfer>> _toLoaded(_Found found) {
    final list = [for (final t in found.byId.values) ?t]
      ..sort((a, b) => b.sentAtMs.compareTo(a.sentAtMs));
    return Loaded(
      list,
      fromCache: found.fromCache,
      incomplete: found.incomplete,
      skipped: found.byId.length - list.length,
    );
  }

  /// Transfert lisible, ou `null` si le document est illisible : il est ignoré
  /// au lieu de faire échouer le flux.
  static Transfer? _readable(String id, Map<String, dynamic> data) {
    try {
      return Transfer.fromMap(id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Transfert illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('Transfert illisible ignoré : $id');
    }
    return null;
  }

  // ---------------------------------------------------------------- Étapes

  /// Envoie [amountCents] de [from] vers [to] : le livre source baisse, le
  /// transfert est en transit. Renvoie son id. Mêmes erreurs que
  /// [OperationRepository.record].
  Future<String> send(
    String ws,
    Member by, {
    required Book from,
    required Book to,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    String note = '',
  }) async {
    final t = _draft(ws, by, from, to, currency, amountCents, note);
    await _send(ws, by, t, from, to, rateX100: rateX100, date: date);
    return t.id;
  }

  /// Envoi puis réception par la même personne, qui a accès aux deux livres :
  /// deux lots, remis dans l'ordre sans attendre le serveur, donc aussi hors
  /// ligne. Si le second échoue, l'argent reste en transit.
  ///
  /// Un refus avant toute écriture sort par `sent`. `received` ne signale pas
  /// d'échec quand l'envoi a lui-même échoué : `sent` l'a déjà fait. [onSent]
  /// est appelé quand les deux lots sont en file et remis à Firestore.
  ({Transfer transfer, Future<void> sent, Future<void> received})
  sendAndReceive(
    String ws,
    Member by, {
    required Book from,
    required Book to,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    String note = '',
    void Function()? onSent,
  }) {
    final t = _draft(ws, by, from, to, currency, amountCents, note);
    final handedOver = Completer<void>();
    final sent = () async {
      _checkAccess(by, to);
      await _send(
        ws,
        by,
        t,
        from,
        to,
        rateX100: rateX100,
        date: date,
        onSent: handedOver.complete,
      );
    }();
    final sendFailed = sent.then((_) => false, onError: (Object _) => true);
    final received = () async {
      await Future.any([handedOver.future, sendFailed]);
      if (!handedOver.isCompleted) return;
      try {
        await _receive(
          ws,
          by,
          t,
          to,
          rateX100: rateX100,
          date: date,
          onSent: onSent,
        );
      } catch (e) {
        if (await sendFailed) return;
        if (e is OperationUnconfirmedException) rethrow;
        throw OperationException(
          'L\'argent a quitté le livre « ${from.name} » et reste en transit : '
          'sa réception dans « ${to.name} » n\'a pas abouti. Ouvrez « En '
          'transit » pour le recevoir ou faire annuler le transfert.',
        );
      }
    }();
    return (transfer: t, sent: sent, received: _pending.track(received));
  }

  /// Reçoit [t] dans [to] : le livre destination monte du même montant.
  /// [onSent] est appelé quand la réception est en file et remise à Firestore :
  /// avant, l'écran n'annonce rien.
  Future<void> receive(
    String ws,
    Member by,
    Transfer t, {
    required Book to,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) async {
    _checkWaiting(t.status);
    if (to.id != t.toBookId) {
      throw const OperationException(
        'Ce transfert se reçoit dans un autre livre.',
      );
    }
    _checkAccess(by, to);
    await _pending.track(
      _receive(
        ws,
        by,
        t,
        to,
        rateX100: rateX100,
        date: date,
        localCheck: () => _checkStillWaiting(ws, t),
        onSent: onSent,
      ),
    );
  }

  /// Annule [t], pas encore reçu : le montant revient dans [from], avec une
  /// entrée au journal. Directeur et Chargé des finances seulement. [onSent]
  /// comme pour [receive].
  Future<void> cancel(
    String ws,
    Member by,
    Transfer t, {
    required Book from,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) async {
    _checkWaiting(t.status);
    if (!by.can(Permission.editOrDeleteCash, DateTime.now())) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent annuler un '
        'transfert.',
      );
    }
    if (from.id != t.fromBookId) {
      throw const OperationException(
        'Un transfert annulé revient dans son livre de départ.',
      );
    }
    _checkAccess(by, from);
    await _pending.track(
      _cancel(ws, by, t, from, rateX100: rateX100, date: date, onSent: onSent),
    );
  }

  Transfer _draft(
    String ws,
    Member by,
    Book from,
    Book to,
    Currency currency,
    int amountCents,
    String note,
  ) => Transfer(
    id: _transfers(ws).doc().id,
    fromBookId: from.id,
    fromBookName: from.name,
    toBookId: to.id,
    toBookName: to.name,
    currency: currency,
    amountCents: amountCents,
    note: note,
    status: TransferStatus.sent,
    sentByUid: by.uid,
    sentByName: by.displayName,
    sentAtMs: DateTime.now().millisecondsSinceEpoch,
    sendOpId: _book(ws, from.id).collection('operations').doc().id,
  );

  Future<void> _send(
    String ws,
    Member by,
    Transfer t,
    Book from,
    Book to, {
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) async {
    if (from.id == to.id) {
      throw const OperationException(
        'Choisissez un livre de destination différent du livre de départ.',
      );
    }
    _checkAccess(by, from);
    if (to.archived) throw _archived(to);
    final op = _leg(
      by,
      t,
      opId: t.sendOpId,
      bookId: from.id,
      kind: OpKind.sortie,
      title: t.sendTitle,
      rateX100: rateX100,
      date: date,
    );
    final batch = _db.batch()..set(_transfers(ws).doc(t.id), t.toMap());
    await _pending.track(
      _commitLeg(batch, ws, op, from, label: t.sendLabel, onSent: onSent),
    );
  }

  Future<void> _receive(
    String ws,
    Member by,
    Transfer t,
    Book to, {
    required int rateX100,
    required DateTime date,
    Future<String?> Function()? localCheck,
    void Function()? onSent,
  }) async {
    final op = _leg(
      by,
      t,
      opId: _book(ws, to.id).collection('operations').doc().id,
      bookId: to.id,
      kind: OpKind.entree,
      title: t.receiveTitle,
      rateX100: rateX100,
      date: date,
    );
    final batch = _db.batch()
      ..update(_transfers(ws).doc(t.id), {
        'status': TransferStatus.received.name,
        'receiveOpId': op.id,
        'receivedByUid': by.uid,
        'receivedByName': by.displayName,
        'receivedAtMs': op.createdAt.millisecondsSinceEpoch,
      });
    await _explained(
      _commitLeg(
        batch,
        ws,
        op,
        to,
        label: t.receiveLabel,
        localCheck: localCheck,
        onSent: onSent,
      ),
    );
  }

  Future<void> _cancel(
    String ws,
    Member by,
    Transfer t,
    Book from, {
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) async {
    final op = _leg(
      by,
      t,
      opId: _book(ws, from.id).collection('operations').doc().id,
      bookId: from.id,
      kind: OpKind.entree,
      title: t.cancelTitle,
      rateX100: rateX100,
      date: date,
    );
    final batch = _db.batch()
      ..update(_transfers(ws).doc(t.id), {
        'status': TransferStatus.cancelled.name,
        'cancelOpId': op.id,
        'cancelledByUid': by.uid,
        'cancelledByName': by.displayName,
        'cancelledAtMs': op.createdAt.millisecondsSinceEpoch,
      });
    // L'entrée d'audit porte l'identifiant de l'opération : les règles la
    // retrouvent ainsi sans champ de plus sur le transfert.
    _audit.addTo(
      batch,
      ws,
      op.id,
      _audit.entryMap(
        by: by,
        action: AuditAction.transferCancelled,
        bookId: from.id,
        targetId: t.id,
        detail:
            'Transfert annulé : ${formatMoney(t.amountCents, t.currency)}, '
            'de « ${t.fromBookName} » vers « ${t.toBookName} », '
            'envoyé par ${t.sentByName}',
      ),
    );
    await _explained(
      _commitLeg(
        batch,
        ws,
        op,
        from,
        label: t.cancelLabel,
        localCheck: () => _checkStillWaiting(ws, t),
        onSent: onSent,
      ),
    );
  }

  /// Opération d'une étape de [t] : les règles exigent qu'elle le reprenne tel
  /// quel (montant, devise, note, titre).
  static Operation _leg(
    Member by,
    Transfer t, {
    required String opId,
    required String bookId,
    required OpKind kind,
    required String title,
    required int rateX100,
    required DateTime date,
  }) {
    final op = Operation(
      id: opId,
      bookId: bookId,
      kind: kind,
      title: title,
      currency: t.currency,
      amountCents: t.amountCents,
      rateX100: rateX100,
      date: dayStart(date),
      categoryId: 'autre',
      note: t.note,
      status: OpStatus.active,
      createdByUid: by.uid,
      createdByName: by.displayName,
      createdAt: DateTime.now(),
      createdAsInterim: by.role == Role.caissierInterim,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: false,
      rev: 1,
      transferId: t.id,
      toCurrency: null,
      toAmountCents: null,
    );
    OperationRepository.checkValues(op);
    return op;
  }

  /// Ajoute au lot la jambe et le mouvement de son livre, puis l'envoie comme
  /// toute saisie, par la file durable.
  Future<void> _commitLeg(
    WriteBatch batch,
    String ws,
    Operation op,
    Book book, {
    required String label,
    Future<String?> Function()? localCheck,
    void Function()? onSent,
  }) {
    batch
      ..set(_op(ws, book.id, op.id), op.toMap())
      ..update(_book(ws, book.id), {
        OperationRepository.balanceKey(op.currency): FieldValue.increment(
          op.effectCents(op.currency),
        ),
        'lastOpId': op.id,
      });
    return _operations.commitCreation(
      batch,
      ws,
      op,
      book.name,
      label: label,
      localCheck: localCheck,
      onSent: onSent,
    );
  }

  // --------------------------------------------------------------- Contrôles

  /// Mêmes conditions que `canRecordIn` dans les règles, livre archivé compris.
  static void _checkAccess(Member by, Book book) {
    final now = DateTime.now();
    if (!by.can(Permission.transfers, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas faire de transfert.'
            : 'Vous n\'avez pas le droit de faire un transfert.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(book.id)) {
      throw OperationException(
        'Vous n\'avez pas accès au livre « ${book.name} ».',
      );
    }
    if (book.archived) throw _archived(book);
  }

  static OperationException _archived(Book book) => OperationException(
    'Le livre « ${book.name} » est archivé : on ne peut plus y enregistrer '
    'd\'opération.',
  );

  static void _checkWaiting(TransferStatus status) {
    switch (status) {
      case TransferStatus.sent:
        return;
      case TransferStatus.received:
        throw const OperationException(
          'Ce transfert a déjà été reçu. Pour rendre l\'argent, faites un '
          'transfert dans l\'autre sens.',
        );
      case TransferStatus.cancelled:
        throw const OperationException('Ce transfert a déjà été annulé.');
    }
  }

  /// Relit le statut sur cet appareil, pour un message clair plutôt qu'un
  /// refus. Le serveur n'est pas attendu : les règles tranchent.
  Future<String?> _checkStillWaiting(String ws, Transfer t) async {
    final snap = await _transfers(ws)
        .doc(t.id)
        .get(const GetOptions(source: Source.cache));
    final status = snap.data()?['status'];
    for (final s in TransferStatus.values) {
      if (s.name == status) _checkWaiting(s);
    }
    return null;
  }

  /// Une autre personne a pu recevoir ou annuler le transfert entre-temps : un
  /// refus le dit.
  static Future<void> _explained(Future<void> commit) async {
    try {
      await commit;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw const OperationException(
        'Action refusée : le transfert a peut-être déjà été reçu ou annulé, '
        'ou vos droits sur ce livre ont changé. Vérifiez « En transit ».',
      );
    }
  }
}

/// Transferts trouvés, par identifiant ; `null` pour un document illisible.
class _Found {
  const _Found(this.byId, {this.fromCache = false, this.incomplete = false});

  final Map<String, Transfer?> byId;
  final bool fromCache, incomplete;
}
