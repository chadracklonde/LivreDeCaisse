import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';

/// Paiements de factures (`workspaces/{ws}/payments`).
///
/// Encaisser et annuler partent chacun dans un seul lot : le paiement, son
/// opération de caisse et le solde du livre. Les règles refusent l'un sans les
/// autres, et ces lots passent par la file durable des opérations. La facture
/// n'est jamais réécrite, et rien n'est ajouté au journal d'audit : le paiement
/// dit lui-même qui, quand et pourquoi.
class PaymentRepository {
  PaymentRepository(
    this._db,
    this._pending, {
    required this._operations,
    this._now = DateTime.now,
  });

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final OperationRepository _operations;
  final DateTime Function() _now;

  /// Nombre maximal d'identifiants d'une requête `whereIn`.
  static const int maxDocIds = 30;

  /// Plafond d'un excédent accepté, comme dans les règles.
  static const int _maxExcessCents = 1000000000000000;

  /// Au-delà, on se passe de la vérification locale : les règles tranchent.
  static const _localCheckLimit = Duration(milliseconds: 500);

  DocumentReference<Map<String, dynamic>> _workspace(String ws) =>
      _db.collection('workspaces').doc(ws);

  CollectionReference<Map<String, dynamic>> _payments(String ws) =>
      _workspace(ws).collection('payments');

  DocumentReference<Map<String, dynamic>> _book(String ws, String bookId) =>
      _workspace(ws).collection('books').doc(bookId);

  CollectionReference<Map<String, dynamic>> _ops(String ws, String bookId) =>
      _book(ws, bookId).collection('operations');

  // ---------------------------------------------------------------- Lecture

  /// Paiements annulés depuis [sinceMs], tous livres confondus, de l'annulation
  /// la plus récente à la plus ancienne, [limit] au plus.
  ///
  /// La recherche porte sur `cancelStampedAt`, l'heure du serveur, et jamais sur
  /// `cancelledAtMs` : celle-ci vient de l'appareil, et reculer son horloge
  /// suffirait à cacher une annulation au Directeur et au Chargé.
  ///
  /// Une annulation que cet appareil n'a pas encore envoyée n'a pas d'heure du
  /// serveur, et la première requête ne la trouve pas. Une seconde, sur le cache
  /// seulement (aucune lecture facturée), l'ajoute en tête de liste, quel que
  /// soit [sinceMs] : `cancelStampedAt` y est `null`.
  Stream<Loaded<List<Payment>>> watchCancelled(
    String ws, {
    required int sinceMs,
    int limit = 50,
  }) => Stream.multi((out) {
    _Page? stamped;
    var waiting = const _Page([]);
    void emit() {
      final found = stamped;
      if (found == null) return;
      final known = {for (final p in found.list) p.id};
      out.add(
        Loaded(
          [
            ...waiting.list.where((p) => !known.contains(p.id)),
            ...found.list,
          ].take(limit).toList(),
          fromCache: found.fromCache,
          skipped: found.skipped + waiting.skipped,
        ),
      );
    }

    final subs = [
      _cancelledInCache(ws).listen(
        (snap) {
          waiting = _page(
            snap,
            where: (data) => data['cancelStampedAt'] == null,
          );
          waiting.list.sort(
            (a, b) => (b.cancelledAtMs ?? 0).compareTo(a.cancelledAtMs ?? 0),
          );
          emit();
        },
        // Le cache n'est qu'un complément : sans lui, l'alerte reste juste.
        onError: (Object _) =>
            debugPrint('Annulations en attente : cache illisible'),
      ),
      _payments(ws)
          .where(
            'cancelStampedAt',
            isGreaterThanOrEqualTo: Timestamp.fromMillisecondsSinceEpoch(
              sinceMs,
            ),
          )
          .orderBy('cancelStampedAt', descending: true)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .listen((snap) {
            stamped = _page(snap);
            emit();
          }, onError: out.addError),
    ];
    out.onCancel = () async {
      for (final s in subs) {
        await s.cancel();
      }
    };
  });

  /// Annulations connues de cet appareil. Windows ne sait pas suivre le cache
  /// seul : l'annulation n'y paraît dans l'alerte qu'une fois envoyée.
  Stream<QuerySnapshot<Map<String, dynamic>>> _cancelledInCache(String ws) {
    try {
      return _payments(ws)
          .where('status', isEqualTo: PaymentStatus.cancelled.name)
          .snapshots(includeMetadataChanges: true, source: ListenSource.cache);
    } on UnimplementedError catch (_) {
      return const Stream.empty();
    }
  }

  /// Paiements des factures [docIds] (1 à [maxDocIds]), annulés compris, du plus
  /// ancien au plus récent. Un paiement illisible est compté dans `skipped`.
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    if (docIds.isEmpty || docIds.length > maxDocIds) {
      throw ArgumentError.value(
        docIds.length,
        'docIds',
        'De 1 à $maxDocIds factures',
      );
    }
    // Trié ici : un `orderBy` demanderait un index composé.
    return _payments(ws)
        .where('docId', whereIn: docIds)
        .snapshots(includeMetadataChanges: true)
        .map((snap) {
          final page = _page(snap);
          page.list.sort((a, b) {
            final byDay = a.dateMs.compareTo(b.dateMs);
            return byDay != 0 ? byDay : a.createdAt.compareTo(b.createdAt);
          });
          return Loaded(
            page.list,
            fromCache: page.fromCache,
            skipped: page.skipped,
          );
        });
  }

  static _Page _page(
    QuerySnapshot<Map<String, dynamic>> snap, {
    bool Function(Map<String, dynamic> data)? where,
  }) {
    final docs = [
      for (final d in snap.docs)
        if (where == null || where(d.data())) d,
    ];
    final list = [for (final d in docs) ?_readable(d.id, d.data())];
    return _Page(
      list,
      fromCache: snap.metadata.isFromCache,
      skipped: docs.length - list.length,
    );
  }

  /// Paiement lisible, ou `null` si le document est illisible : il est ignoré
  /// au lieu de faire échouer le flux.
  static Payment? _readable(String id, Map<String, dynamic> data) {
    try {
      return Payment.fromMap(id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Paiement illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('Paiement illisible ignoré : $id');
    }
    return null;
  }

  // --------------------------------------------------------------- Écritures

  /// Encaisse [amountCents] en [currency] dans [book] pour [invoice], dont
  /// [creditCents] sont retirés dans sa propre devise. Renvoie l'id du
  /// paiement. Un trop-perçu est accepté : l'argent est dans la caisse.
  ///
  /// Mêmes erreurs que [OperationRepository.record]. [onSent] est appelé quand
  /// le paiement est en file et remis à Firestore : avant, l'écran n'annonce
  /// rien.
  Future<String> record(
    String ws,
    Member by, {
    required Document invoice,
    required Book book,
    required PaymentMethod method,
    required Currency currency,
    required int amountCents,
    required int creditCents,
    required int rateX100,
    required DateTime date,
    String payer = '',
    String note = '',
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkAccess(
      by,
      book,
      now,
      Permission.collectPayment,
      action: 'encaisser une facture',
      archived:
          'Le livre « ${book.name} » est archivé : on ne peut plus y '
          'enregistrer d\'opération.',
    );
    if (invoice.type != DocType.invoice) {
      throw const OperationException('Seule une facture peut être encaissée.');
    }
    if (invoice.status == DocStatus.cancelled) throw _invoiceCancelled;

    final p = Payment(
      id: _payments(ws).doc().id,
      docId: invoice.id,
      docNumber: invoice.number,
      clientId: invoice.clientId,
      payer: payer.trim(),
      bookId: book.id,
      method: method,
      currency: currency,
      amountCents: amountCents,
      creditCurrency: invoice.currency,
      creditCents: creditCents,
      rateX100: rateX100,
      dateMs: dayStart(date).millisecondsSinceEpoch,
      note: note.trim(),
      opId: _ops(ws, book.id).doc().id,
      createdByUid: by.uid,
      createdByName: by.displayName,
      createdAsInterim: by.role == Role.caissierInterim,
      createdAt: now.millisecondsSinceEpoch,
      status: PaymentStatus.active,
    );
    final op = _leg(
      by,
      p,
      opId: p.opId,
      kind: OpKind.entree,
      title: p.title,
      date: dayStart(date),
      now: now,
    );
    _checkCredit(p);
    final batch = _db.batch()..set(_payments(ws).doc(p.id), p.toMap());
    await _pending.track(
      _commitLeg(
        batch,
        ws,
        op,
        book,
        p,
        label: 'Paiement de ${_what(p)}',
        localCheck: () => _checkInvoice(ws, invoice),
        onSent: onSent,
      ),
    );
    return p.id;
  }

  /// Annule [p], encaissé dans [book] : une sortie du même montant, datée du
  /// jour, rend l'argent, et les deux lignes restent. [reason] est obligatoire.
  /// [onSent] et erreurs comme pour [record].
  Future<void> cancel(
    String ws,
    Member by,
    Payment p, {
    required Book book,
    required String reason,
    void Function()? onSent,
  }) async {
    final now = _now();
    if (!p.isActive) throw _alreadyCancelled;
    if (book.id != p.bookId) {
      throw const OperationException(
        'Un paiement s\'annule dans le livre où il a été encaissé.',
      );
    }
    _checkAccess(
      by,
      book,
      now,
      Permission.cancelPayment,
      action: 'annuler un paiement',
      archived:
          'Le livre « ${book.name} » est archivé : le Directeur doit le '
          'désarchiver avant d\'annuler ce paiement.',
    );
    // `trim` de Dart ôte aussi les espaces insécables, que les règles
    // laisseraient passer pour un motif.
    final why = reason.trim();
    if (why.isEmpty) {
      throw const OperationException('Le motif de l\'annulation est requis.');
    }
    if (why.length > maxCancelReasonLength) {
      throw const OperationException(
        'Le motif ne peut pas dépasser $maxCancelReasonLength caractères.',
      );
    }
    final op = _leg(
      by,
      p,
      opId: _ops(ws, book.id).doc().id,
      kind: OpKind.sortie,
      title: p.cancelTitle,
      date: dayStart(now.toLocal()),
      now: now,
    );
    final batch = _db.batch()
      ..update(_payments(ws).doc(p.id), {
        'status': PaymentStatus.cancelled.name,
        'cancelOpId': op.id,
        'cancelReason': why,
        'cancelledByUid': by.uid,
        'cancelledByName': by.displayName,
        'cancelledAtMs': now.millisecondsSinceEpoch,
        'cancelledAsInterim': by.role == Role.caissierInterim,
        // Exigée par les règles ; voir [watchCancelled].
        'cancelStampedAt': FieldValue.serverTimestamp(),
      });
    await _pending.track(
      _commitLeg(
        batch,
        ws,
        op,
        book,
        p,
        label: 'Annulation du paiement de ${_what(p)}',
        localCheck: () async {
          _checkStillActive(await _cached(_payments(ws).doc(p.id)));
          return null;
        },
        onSent: onSent,
      ),
    );
  }

  /// Accepte l'excédent total [excessCents] de la facture, dans la devise de
  /// celle-ci ; l'accord est posé sur [p], sans toucher à la caisse. Directeur
  /// et Chargé des finances seulement ; un accord ne peut être que relevé.
  ///
  /// [p] est le paiement actif le plus récent **imputé dans la devise de la
  /// facture** : un accord porté par un autre ne serait pas compté
  /// (`settlementOf`). Comme une validation de clôture, l'accord n'entre pas
  /// dans la file durable ; [onSent] est appelé quand il est remis à Firestore.
  Future<void> acceptExcess(
    String ws,
    Member by,
    Payment p, {
    required int excessCents,
    void Function()? onSent,
  }) async {
    final now = _now();
    if (!by.can(Permission.editOrDeleteCash, now)) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent accepter un '
        'excédent.',
      );
    }
    if (!p.isActive) throw _alreadyCancelled;
    if (excessCents < 1) {
      throw const OperationException('Il n\'y a aucun excédent à accepter.');
    }
    if (excessCents > _maxExcessCents) {
      throw const OperationException('L\'excédent est trop élevé.');
    }
    _checkRaised(p.excessAcceptedCents, excessCents);
    await _pending.track(_accept(ws, by, p, excessCents, now, onSent));
  }

  Future<void> _accept(
    String ws,
    Member by,
    Payment p,
    int excessCents,
    DateTime now,
    void Function()? onSent,
  ) async {
    try {
      await _checkAcceptable(ws, p, excessCents).timeout(_localCheckLimit);
    } on OperationException {
      rethrow;
    } catch (_) {
      // Cache vide, illisible ou trop lent : les règles tranchent.
    }
    final batch = _db.batch()
      ..update(_payments(ws).doc(p.id), {
        'excessAcceptedCents': excessCents,
        'excessAcceptedByUid': by.uid,
        'excessAcceptedByName': by.displayName,
        'excessAcceptedAtMs': now.millisecondsSinceEpoch,
      });
    await _explained(() {
      final sent = batch.commit();
      onSent?.call();
      return sent;
    }());
  }

  /// Opération de caisse de [p] : les règles exigent qu'elle le reprenne tel
  /// quel (montant, devise, taux, note, titre).
  static Operation _leg(
    Member by,
    Payment p, {
    required String opId,
    required OpKind kind,
    required String title,
    required DateTime date,
    required DateTime now,
  }) {
    final op = Operation(
      id: opId,
      bookId: p.bookId,
      kind: kind,
      title: title,
      currency: p.currency,
      amountCents: p.amountCents,
      rateX100: p.rateX100,
      date: date,
      categoryId: 'ventesRecettes',
      note: p.note,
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
      paymentId: p.id,
      toCurrency: null,
      toAmountCents: null,
    );
    OperationRepository.checkValues(op);
    return op;
  }

  /// Ajoute au lot l'opération et le mouvement de son livre, puis l'envoie comme
  /// toute saisie, par la file durable.
  Future<void> _commitLeg(
    WriteBatch batch,
    String ws,
    Operation op,
    Book book,
    Payment p, {
    required String label,
    required Future<String?> Function() localCheck,
    void Function()? onSent,
  }) {
    batch
      ..set(_ops(ws, book.id).doc(op.id), op.toMap())
      ..update(_book(ws, book.id), {
        OperationRepository.balanceKey(op.currency): FieldValue.increment(
          op.effectCents(op.currency),
        ),
        'lastOpId': op.id,
      });
    return _explained(
      _operations.commitCreation(
        batch,
        ws,
        op,
        book.name,
        label: label,
        docId: p.docId,
        localCheck: localCheck,
        onSent: onSent,
      ),
    );
  }

  /// `180,00 $ sur la facture 145/DR/2026`.
  static String _what(Payment p) =>
      '${formatMoney(p.amountCents, p.currency)} sur la facture ${p.docNumber}';

  // --------------------------------------------------------------- Contrôles

  static const _invoiceCancelled = OperationException(
    'Cette facture est annulée : elle ne reçoit plus de paiement.',
  );

  static const _alreadyCancelled = OperationException(
    'Ce paiement est déjà annulé.',
  );

  /// Mêmes conditions que `canRecordIn` dans les règles, livre archivé compris.
  /// Le délai d'envoi d'un intérim terminé n'ouvre pas de nouvelle saisie.
  static void _checkAccess(
    Member by,
    Book book,
    DateTime now,
    Permission permission, {
    required String action,
    required String archived,
  }) {
    if (!by.can(permission, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas $action.'
            : 'Vous n\'avez pas le droit d\'$action.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(book.id)) {
      throw OperationException(
        'Vous n\'avez pas accès au livre « ${book.name} ».',
      );
    }
    if (book.archived) throw OperationException(archived);
  }

  /// Ce que l'opération ne porte pas : payeur et montant imputé.
  static void _checkCredit(Payment p) {
    if (p.payer.length > maxPayerLength) {
      throw const OperationException(
        'Le nom du payeur ne peut pas dépasser $maxPayerLength caractères.',
      );
    }
    if (p.creditCents < 1) {
      throw const OperationException(
        'Ce montant est trop petit : il ne retire rien de la facture.',
      );
    }
    if (p.creditCents > maxAmountCents) {
      throw OperationException(
        'Le montant imputé à la facture dépasse le maximum autorisé '
        '(${formatMoney(maxAmountCents, p.creditCurrency)}).',
      );
    }
    if (p.currency == p.creditCurrency && p.creditCents != p.amountCents) {
      throw const OperationException(
        'Dans la devise de la facture, le montant imputé doit être égal au '
        'montant encaissé.',
      );
    }
  }

  static void _checkRaised(Object? accepted, int excessCents) {
    if (accepted is int && excessCents <= accepted) {
      throw const OperationException('Cet excédent a déjà été accepté.');
    }
  }

  /// Document d'après cet appareil seulement, sans attendre le serveur ; `null`
  /// s'il n'y est pas.
  static Future<Map<String, dynamic>?> _cached(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      return (await ref.get(const GetOptions(source: Source.cache))).data();
    } on FirebaseException catch (_) {
      return null;
    }
  }

  /// Relit la facture sur cet appareil, pour un message clair plutôt qu'un
  /// refus : les règles exigent qu'elle soit vivante et que le paiement en
  /// reprenne le numéro, le client et la devise.
  Future<String?> _checkInvoice(String ws, Document invoice) async {
    final data = await _cached(_document(ws, invoice.id));
    if (data == null) return null;
    if (data['status'] == DocStatus.cancelled.code) throw _invoiceCancelled;
    if (data['number'] != invoice.number ||
        data['clientId'] != invoice.clientId ||
        data['currency'] != invoice.currency.code) {
      throw const OperationException(
        'Cette facture a été modifiée entre-temps. Rouvrez-la et '
        'recommencez.',
      );
    }
    return null;
  }

  static void _checkStillActive(Map<String, dynamic>? data) {
    if (data?['status'] == PaymentStatus.cancelled.name) {
      throw _alreadyCancelled;
    }
  }

  Future<void> _checkAcceptable(String ws, Payment p, int excessCents) async {
    final (payment, invoice) = await (
      _cached(_payments(ws).doc(p.id)),
      _cached(_document(ws, p.docId)),
    ).wait;
    _checkStillActive(payment);
    _checkRaised(payment?['excessAcceptedCents'], excessCents);
    if (invoice != null && invoice['currency'] != p.creditCurrency.code) {
      throw const OperationException(
        'Ce paiement est imputé dans une autre devise que la facture : il ne '
        'peut pas porter l\'accord sur l\'excédent.',
      );
    }
  }

  DocumentReference<Map<String, dynamic>> _document(String ws, String id) =>
      _workspace(ws).collection('documents').doc(id);

  /// Une autre personne a pu changer la facture ou le paiement entre-temps : un
  /// refus le dit. Les règles refusent aussi un appareil en avance de plus d'un
  /// jour, sans que le refus permette de le distinguer.
  static Future<void> _explained(Future<void> commit) async {
    try {
      await commit;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw const OperationException(
        'Action refusée : la facture a peut-être été annulée, le paiement déjà '
        'annulé, ou vos droits sur ce livre ont changé. Vérifiez aussi la date '
        'et l\'heure de cet appareil.',
      );
    }
  }
}

/// Paiements lisibles d'une réponse, et nombre de documents illisibles.
class _Page {
  const _Page(this.list, {this.fromCache = false, this.skipped = 0});

  final List<Payment> list;
  final bool fromCache;
  final int skipped;
}
