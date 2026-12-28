import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/role.dart';
import '../domain/verification.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';
import 'seen_cancellations.dart' show cancelledLimit;
import 'verification_repository.dart';

/// Paiements de factures (`workspaces/{ws}/payments`).
///
/// Encaisser et annuler partent chacun dans un seul lot : le paiement, son
/// opération de caisse et le solde du livre. Les règles refusent l'un sans les
/// autres, et ces lots passent par la file durable des opérations. La facture
/// n'est jamais réécrite, et rien n'est ajouté au journal d'audit : le paiement
/// dit lui-même qui, quand et pourquoi. Un paiement qui a un reçu actif ne
/// s'annule qu'avec lui, dans le même lot.
class PaymentRepository {
  PaymentRepository(
    this._db,
    this._pending, {
    required this._operations,
    required this._verifications,
    this._now = DateTime.now,
  });

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final OperationRepository _operations;
  final VerificationRepository _verifications;
  final DateTime Function() _now;

  /// Paiements dont l'annulation est en cours d'envoi, hors ligne compris.
  var _cancelling = <String>{};

  /// Signalé quand une annulation vient d'être remise à Firestore.
  final _handedOver = StreamController<void>.broadcast();

  /// Nombre maximal d'identifiants d'une requête `whereIn`.
  static const int maxDocIds = 30;

  /// Plafond d'un excédent accepté, comme dans les règles.
  static const int _maxExcessCents = 1000000000000000;

  /// Au-delà, on se passe de la vérification locale : les règles tranchent.
  static const _localCheckLimit = Duration(milliseconds: 500);

  /// Attente du serveur pour savoir si un reçu a déjà été annulé.
  static const _receiptCheckLimit = Duration(seconds: 2);

  DocumentReference<Map<String, dynamic>> _workspace(String ws) =>
      _db.collection('workspaces').doc(ws);

  CollectionReference<Map<String, dynamic>> _payments(String ws) =>
      _workspace(ws).collection('payments');

  CollectionReference<Map<String, dynamic>> _receipts(String ws) =>
      _workspace(ws).collection('receipts');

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
  /// soit [sinceMs] : `cancelStampedAt` y est `null`. Windows ne sait pas suivre
  /// le cache seul : il y est relu à chaque changement qui peut le concerner.
  Stream<Loaded<List<Payment>>> watchCancelled(
    String ws, {
    required int sinceMs,
    int limit = cancelledLimit,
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

    void setWaiting(QuerySnapshot<Map<String, dynamic>> snap) {
      waiting = _page(snap, where: (data) => data['cancelStampedAt'] == null);
      waiting.list.sort(
        (a, b) => (b.cancelledAtMs ?? 0).compareTo(a.cancelledAtMs ?? 0),
      );
      emit();
    }

    // Le cache n'est qu'un complément : une erreur n'arrête pas l'alerte.
    void unreadable(Object _) =>
        debugPrint('Annulations en attente : cache illisible');

    final cancelled = _payments(ws)
        .where('status', isEqualTo: PaymentStatus.cancelled.name);
    var lastRead = 0;
    Future<void> readCache() async {
      final read = ++lastRead;
      try {
        final snap = await cancelled.get(
          const GetOptions(source: Source.cache),
        );
        // Une lecture plus récente remplace celle-ci.
        if (read == lastRead) setWaiting(snap);
      } catch (e) {
        unreadable(e);
      }
    }

    Stream<QuerySnapshot<Map<String, dynamic>>>? cache;
    try {
      cache = cancelled.snapshots(
        includeMetadataChanges: true,
        source: ListenSource.cache,
      );
    } on UnimplementedError catch (_) {
      // Windows.
    }
    final subs = <StreamSubscription<Object?>>[
      if (cache != null)
        cache.listen(setWaiting, onError: unreadable)
      else ...[
        // `count` donne aussi sa valeur actuelle : c'est la première lecture.
        // Quand il monte, le lot n'est pas encore remis : [_handedOver] suit.
        _pending.count.listen((_) => readCache()),
        _handedOver.stream.listen((_) => readCache()),
      ],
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
            if (cache == null) readCache();
          }, onError: out.addError),
    ];
    out.onCancel = () async {
      for (final s in subs) {
        await s.cancel();
      }
    };
  });

  /// Paiements des factures [docIds] (1 à [maxDocIds]), annulés compris, du plus
  /// ancien au plus récent. Un paiement illisible est compté dans `skipped`.
  ///
  /// Un paiement ou une annulation de cet appareil que le serveur n'a pas encore
  /// accepté compte comme non confirmé : `isFromCache` seul est alors faux, et
  /// un refus ferait mentir un PDF déjà remis au client.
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
          page.list.sort(_byDate);
          return Loaded(
            page.list,
            fromCache: page.fromCache || snap.metadata.hasPendingWrites,
            skipped: page.skipped,
          );
        });
  }

  /// Paiements des factures [docIds], sans limite de nombre, annulés compris,
  /// lus une fois, du plus ancien au plus récent. Sans réponse du serveur, le
  /// cache répond, avec [Loaded.fromCache] ; un refus ressort.
  Future<Loaded<List<Payment>>> readForDocs(
    String ws,
    List<String> docIds,
  ) async {
    final reads = await Future.wait([
      for (var i = 0; i < docIds.length; i += maxDocIds)
        readOnce(
          _payments(ws).where(
            'docId',
            whereIn: docIds.sublist(i, math.min(i + maxDocIds, docIds.length)),
          ),
        ),
    ]);
    final pages = [for (final r in reads) _page(r.snap)];
    return Loaded(
      [for (final p in pages) ...p.list]..sort(_byDate),
      fromCache: reads.any((r) => !r.confirmed),
      skipped: pages.fold(0, (n, p) => n + p.skipped),
    );
  }

  /// Par jour de paiement, puis par heure de saisie.
  static int _byDate(Payment a, Payment b) {
    final byDay = a.dateMs.compareTo(b.dateMs);
    return byDay != 0 ? byDay : a.createdAt.compareTo(b.createdAt);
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
  /// rien. [onRecorded] suit et donne le paiement, pour lui proposer un reçu
  /// sans attendre le serveur.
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
    void Function(Payment sent)? onRecorded,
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
        details: _details(p),
        localCheck: () => _checkInvoice(ws, invoice),
        onSent: () {
          onSent?.call();
          onRecorded?.call(p);
        },
      ),
    );
    return p.id;
  }

  /// Annule [p], encaissé dans [book] : une sortie du même montant, datée du
  /// jour, rend l'argent, et les deux lignes restent. Son reçu et la fiche
  /// publique de celui-ci sont annulés avec lui. [reason] est obligatoire.
  /// [onSent] et erreurs comme pour [record]. Un second appel pendant l'envoi
  /// est refusé : le serveur le refuserait, et l'écran montrerait un refus pour
  /// un paiement bien annulé.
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
    // La même sur le paiement et sur son reçu : les règles les comparent.
    final trace = <String, Object?>{
      'status': PaymentStatus.cancelled.name,
      'cancelReason': why,
      'cancelledByUid': by.uid,
      'cancelledByName': by.displayName,
      'cancelledAtMs': now.millisecondsSinceEpoch,
      'cancelledAsInterim': by.role == Role.caissierInterim,
      // Exigée par les règles ; voir [watchCancelled].
      'cancelStampedAt': FieldValue.serverTimestamp(),
    };
    final batch = _db.batch()
      ..update(_payments(ws).doc(p.id), {...trace, 'cancelOpId': op.id});
    final key = '$ws/${p.id}';
    final cancelling = _cancelling;
    if (!cancelling.add(key)) {
      throw const OperationException(
        'L\'annulation de ce paiement est déjà en cours d\'envoi.',
      );
    }
    try {
      // Suivi dès la lecture du reçu : une déconnexion attend l'envoi.
      await _pending.track(() async {
        await _addReceiptCancel(batch, ws, p.receiptId, trace);
        await _commitLeg(
          batch,
          ws,
          op,
          book,
          p,
          label: 'Annulation du paiement de ${_what(p)}',
          details: 'Motif : $why\n$_receiptHint',
          hint: _receiptHint,
          localCheck: () async {
            _checkStillActive(await _cached(_payments(ws).doc(p.id)));
            return null;
          },
          onSent: () {
            _handedOver.add(null);
            onSent?.call();
          },
        );
      }());
    } finally {
      cancelling.remove(key);
    }
  }

  /// Ajoute au lot l'annulation du reçu [receiptId] et de sa fiche. Les
  /// révisions avancent d'un sans être lues : un numéro corrigé entre-temps ne
  /// fait pas refuser l'annulation.
  ///
  /// Un reçu que le Directeur a déjà annulé seul reste tel quel : les règles
  /// refuseraient de l'annuler deux fois, et le paiement avec.
  Future<void> _addReceiptCancel(
    WriteBatch batch,
    String ws,
    String? receiptId,
    Map<String, Object?> trace,
  ) async {
    if (receiptId == null) return;
    final ref = _receipts(ws).doc(receiptId);
    if (await _isReceiptCancelled(ref)) return;
    final rev = FieldValue.increment(1);
    batch.update(ref, {...trace, 'rev': rev});
    _verifications.addSync(batch, receiptId, {
      'status': VerificationStatus.cancelled.name,
      'rev': rev,
    });
  }

  /// D'après cet appareil, sinon d'après le serveur. Sans réponse, le reçu
  /// compte comme actif : les règles tranchent.
  static Future<bool> _isReceiptCancelled(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    for (final (source, limit) in [
      (Source.cache, _localCheckLimit),
      (Source.server, _receiptCheckLimit),
    ]) {
      try {
        final snap = await ref.get(GetOptions(source: source)).timeout(limit);
        // Un reçu annulé ne redevient jamais actif.
        if (snap.data()?['status'] == ReceiptStatus.cancelled.name) return true;
      } on Exception catch (_) {
        // Absent, illisible ou trop lent.
      }
    }
    return false;
  }

  /// À appeler quand la base locale est effacée : les annulations en attente
  /// sont perdues avec elle, et doivent pouvoir être refaites. Une réponse
  /// tardive ne touche que l'ancienne liste.
  void forgetCancellations() => _cancelling = {};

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
    await _explained(
      () {
        final sent = batch.commit();
        onSent?.call();
        return sent;
      }(),
      'Accord refusé : un autre responsable a peut-être déjà accepté cet '
      'excédent ou un plus grand, le paiement a été annulé, ou vos droits ont '
      'changé. $_checkClock',
    );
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
  /// toute saisie, par la file durable. [hint] complète le message d'un refus.
  Future<void> _commitLeg(
    WriteBatch batch,
    String ws,
    Operation op,
    Book book,
    Payment p, {
    required String label,
    String? details,
    String? hint,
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
        details: details,
        localCheck: localCheck,
        onSent: onSent,
      ),
      'Action refusée : la facture a peut-être été annulée, le paiement déjà '
      'annulé, ou vos droits sur ce livre ont changé. '
      '${hint == null ? '' : '$hint '}$_checkClock',
    );
  }

  /// `180,00 $ sur la facture 145/DR/2026`.
  static String _what(Payment p) =>
      '${formatMoney(p.amountCents, p.currency)} sur la facture ${p.docNumber}';

  /// Ce que le libellé et la date ne disent pas, avec les mots de la fiche.
  static String _details(Payment p) => [
    if (p.currency != p.creditCurrency)
      'Retiré de la facture : ${formatMoney(p.creditCents, p.creditCurrency)}',
    'Mode : ${p.method.labelFr}',
    if (p.payer.isNotEmpty) 'Payeur : ${p.payer}',
    if (p.note.isNotEmpty) 'Note : ${p.note}',
  ].join('\n');

  // --------------------------------------------------------------- Contrôles

  /// Les règles refusent un appareil en avance de plus d'un jour, sans que le
  /// refus permette de le distinguer d'un autre.
  static const _checkClock =
      'Vérifiez aussi la date et l\'heure de cet appareil.';

  /// Les règles refusent d'annuler un paiement en laissant son reçu actif, et
  /// cet appareil peut ignorer ce reçu.
  static const _receiptHint =
      'Un reçu a peut-être été émis entre-temps : rouvrez la facture et '
      'annulez de nouveau.';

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
    // Un accord posé sur un paiement plus ancien survivrait à l'annulation du
    // dernier, et cacherait un nouvel excédent. Seuls les paiements déjà sur cet
    // appareil sont comparés ; s'il n'en a aucun, l'accord part tel quel : les
    // règles ne savent pas le vérifier, et l'écran a choisi [p].
    final known = _page(
      await _payments(ws)
          .where('docId', isEqualTo: p.docId)
          .get(const GetOptions(source: Source.cache)),
    );
    if (known.list.any(
      (o) =>
          o.id != p.id &&
          o.isActive &&
          o.creditCurrency == p.creditCurrency &&
          _byDate(o, p) > 0,
    )) {
      throw const OperationException(
        'Cette facture a un paiement plus récent, qui doit porter l\'accord. '
        'Rouvrez-la et recommencez.',
      );
    }
  }

  DocumentReference<Map<String, dynamic>> _document(String ws, String id) =>
      _workspace(ws).collection('documents').doc(id);

  /// Une autre personne a pu changer la facture ou le paiement entre-temps :
  /// [refused] le dit.
  static Future<void> _explained(Future<void> commit, String refused) async {
    try {
      await commit;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw OperationException(refused);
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
