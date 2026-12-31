import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/document_math.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/role.dart';
import '../domain/verification.dart';
import 'audit_log.dart';
import 'directory_repository.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'organization_repository.dart';
import 'outbox.dart';
import 'pending_writes.dart';
import 'verification_repository.dart';

/// Reçus (`workspaces/{ws}/receipts/{source}-{rang}`).
///
/// Un reçu part dans son propre lot, avec sa fiche publique et, pour un
/// paiement, le lien que celui-ci garde vers lui. Il ne touche ni la caisse ni
/// le solde. L'identifiant garantit un seul reçu actif par source : si deux
/// appareils hors ligne en émettent un pour le même paiement, le premier arrivé
/// gagne et l'autre reste lisible dans la file durable.
class ReceiptRepository {
  /// [_outbox] est `null` si l'appareil ne mémorise rien.
  ReceiptRepository(
    this._db,
    this._audit,
    this._pending,
    this._outbox, {
    required this._directory,
    required this._verifications,
    required this._organizations,
    this._now = DateTime.now,
  });

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;
  final Outbox? _outbox;
  final DirectoryRepository _directory;
  final VerificationRepository _verifications;
  final OrganizationRepository _organizations;
  final DateTime Function() _now;

  /// File durable des envois, `null` si l'appareil ne mémorise rien.
  Outbox? get outbox => _outbox;

  /// Vrai si le reçu [id], émis ici par [uid], attend encore la réponse du
  /// serveur, même depuis une exécution précédente.
  bool isAwaiting(String id, String uid) =>
      _outbox?.pending.any(
        (e) => e.receipt && e.receiptId == id && e.byUid == uid,
      ) ??
      false;

  /// Attentes maximales : serveur, cache de l'appareil et numéro de départ.
  static const _serverLimit = Duration(seconds: 1);
  static const _cacheLimit = Duration(milliseconds: 500);
  static const _seedLimit = Duration(seconds: 2);

  /// Dernier rang et borne (exclue) des dates acceptés par les règles.
  static const _maxIssue = 99;
  static const _maxDateMs = 4102444800000;

  /// Sources dont le reçu est en préparation : deux appuis rapprochés
  /// calculeraient le même identifiant avant que l'un soit en file.
  final _preparing = <String>{};

  DocumentReference<Map<String, dynamic>> _workspace(String ws) =>
      _db.collection('workspaces').doc(ws);

  CollectionReference<Map<String, dynamic>> _receipts(String ws) =>
      _workspace(ws).collection('receipts');

  // ---------------------------------------------------------------- Lecture

  /// Les [limit] derniers reçus émis, annulés compris, du plus récent au plus
  /// ancien. Un reçu illisible est compté dans `skipped`. `fromCache` est vrai
  /// aussi tant qu'une écriture de cet appareil attend le serveur.
  Stream<Loaded<List<Receipt>>> watch(String ws, {int limit = 150}) =>
      _receipts(ws)
          .orderBy('createdAt', descending: true)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .map(_page);

  /// Reçus datés de [from] compris à [end] exclu, lus une fois, par date,
  /// annulés compris, sans plafond. Sans réponse du serveur, le cache répond,
  /// avec [Loaded.fromCache] ; un refus ressort.
  Future<Loaded<List<Receipt>>> readPeriod(
    String ws,
    DateTime from,
    DateTime end,
  ) async {
    final (:snap, :confirmed) = await readOnce(
      _receipts(ws)
          .where('dateMs', isGreaterThanOrEqualTo: dateToMs(from))
          .where('dateMs', isLessThan: dateToMs(end))
          .orderBy('dateMs'),
    );
    final page = _page(snap);
    return Loaded(page.value, fromCache: !confirmed, skipped: page.skipped);
  }

  /// Un seul reçu, suivi en direct. `null` avec `fromCache` : pas encore reçu ;
  /// `null` sans `fromCache` : le serveur confirme qu'il n'existe pas ;
  /// illisible ou refusé, `null` avec [Loaded.incomplete]. `fromCache` est vrai
  /// aussi tant qu'une écriture locale attend : ce reçu n'est pas confirmé.
  Stream<Loaded<Receipt?>> watchOne(String ws, String id) => _receipts(ws)
      .doc(id)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final fromCache =
            snap.metadata.isFromCache || snap.metadata.hasPendingWrites;
        final data = snap.data();
        if (!snap.exists || data == null) {
          return Loaded<Receipt?>(null, fromCache: fromCache);
        }
        final r = _readable(snap.id, data);
        return Loaded<Receipt?>(r, fromCache: fromCache, incomplete: r == null);
      })
      .transform(
        StreamTransformer<Loaded<Receipt?>, Loaded<Receipt?>>.fromHandlers(
          handleData: (v, sink) => sink.add(v),
          handleError: (_, _, sink) =>
              sink.add(const Loaded<Receipt?>(null, incomplete: true)),
        ),
      );

  /// Identifiants acceptés par une requête `whereIn`.
  static const _maxSources = 30;

  /// Tous les reçus des sources [sourceIds] (paiements ou entrées), annulés
  /// compris, suivis en direct : une lecture par reçu trouvé, et non toute la
  /// série. Rien n'arrive avant que toutes les requêtes aient répondu.
  Stream<Loaded<List<Receipt>>> watchForSources(
    String ws,
    List<String> sourceIds,
  ) {
    if (sourceIds.isEmpty) return Stream.value(const Loaded([]));
    final parts = <List<String>>[
      for (var i = 0; i < sourceIds.length; i += _maxSources)
        sourceIds.sublist(i, math.min(i + _maxSources, sourceIds.length)),
    ];
    return Stream.multi((out) {
      final last = List<Loaded<List<Receipt>>?>.filled(parts.length, null);
      final subs = <StreamSubscription<Object?>>[
        for (final (i, ids) in parts.indexed)
          _receipts(ws)
              .where('sourceId', whereIn: ids)
              .snapshots(includeMetadataChanges: true)
              .listen((snap) {
                last[i] = _page(snap);
                final all = last.nonNulls.toList();
                if (all.length < parts.length) return;
                out.add(
                  Loaded(
                    [for (final l in all) ...l.value],
                    fromCache: all.any((l) => l.fromCache),
                    skipped: all.fold(0, (n, l) => n + l.skipped),
                  ),
                );
              }, onError: out.addError),
      ];
      out.onCancel = () async {
        for (final s in subs) {
          await s.cancel();
        }
      };
    });
  }

  static Loaded<List<Receipt>> _page(QuerySnapshot<Map<String, dynamic>> snap) {
    final list = [for (final d in snap.docs) ?_readable(d.id, d.data())];
    return Loaded(
      list,
      fromCache: snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
      skipped: snap.docs.length - list.length,
    );
  }

  /// Reçu lisible, ou `null` si le document est illisible : il est ignoré au
  /// lieu de faire échouer le flux.
  static Receipt? _readable(String id, Map<String, dynamic> data) {
    try {
      return Receipt.fromMap(id, Map<String, Object?>.from(data));
    } on ArgumentError catch (_) {
      debugPrint('Reçu illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('Reçu illisible ignoré : $id');
    }
    return null;
  }

  /// Reçu actif de l'entrée de caisse [opId], ou `null`. Hors ligne, d'après ce
  /// que cet appareil a déjà reçu. Lève [OperationException] si rien n'a pu
  /// être lu : « je ne sais pas » n'est pas « aucun ».
  Future<Receipt?> activeForEntry(String ws, String opId) async {
    final snap = await _serverThenCache(_ofSource(ws, opId));
    if (snap == null) throw _unknownReceipt;
    for (final d in snap.docs) {
      final data = d.data();
      if (data['sourceKind'] == ReceiptSource.payment.name ||
          data['status'] == ReceiptStatus.cancelled.name) {
        continue;
      }
      return _readable(d.id, data) ?? (throw _unknownReceipt);
    }
    return null;
  }

  Query<Map<String, dynamic>> _ofSource(String ws, String sourceId) =>
      _receipts(ws).where('sourceId', isEqualTo: sourceId);

  /// Numéro à proposer pour un reçu daté de [dateMs], au modèle officiel : la
  /// suite du dernier **créé**, même annulé ; sans aucun reçu, la suite du
  /// numéro de départ. `null` si rien n'est exploitable ou n'a pu être lu :
  /// c'est à l'utilisateur de saisir le numéro.
  Future<String?> suggestNumber(String ws, int dateMs) async {
    final snap = await _serverThenCache(
      _receipts(ws).orderBy('createdAt', descending: true).limit(1),
    );
    if (snap == null) return null;
    final Object? previous;
    if (snap.docs.isNotEmpty) {
      previous = snap.docs.first.data()['number'];
    } else {
      // `Stream.timeout` libère aussi l'abonnement si rien n'arrive.
      previous = await _directory
          .watchReceiptSeed(ws)
          .timeout(
            _seedLimit,
            onTimeout: (sink) => sink
              ..add(null)
              ..close(),
          )
          .first;
    }
    return previous is String ? nextOfficialNumber(previous, dateMs) : null;
  }

  /// Vrai si un reçu autre que [exceptId], annulé ou non, porte déjà [number].
  ///
  /// Le serveur ne cherche que le numéro exact ; une variante de casse ou
  /// d'espaces n'est trouvée que parmi les reçus en cache. Un doublon né sur
  /// deux appareils hors ligne est signalé après coup ([duplicateReceiptIds]).
  Future<bool> _isNumberTaken(
    String ws,
    String number, {
    String? exceptId,
  }) async {
    final (exact, cached) = await (
      _tryGet(_receipts(ws).where('number', isEqualTo: number), Source.server),
      _tryGet(_receipts(ws), Source.cache),
    ).wait;
    if (exact != null && exact.docs.any((d) => d.id != exceptId)) return true;
    final wanted = normalizeNumber(number);
    return cached != null &&
        cached.docs.any((d) {
          final n = d.data()['number'];
          return d.id != exceptId &&
              n is String &&
              normalizeNumber(n) == wanted;
        });
  }

  /// Réponse du serveur s'il répond vite, sinon celle du cache ; `null` si aucun
  /// des deux ne répond. Les écritures en attente y sont comprises.
  static Future<QuerySnapshot<Map<String, dynamic>>?> _serverThenCache(
    Query<Map<String, dynamic>> query,
  ) async =>
      await _tryGet(query, Source.server) ?? await _tryGet(query, Source.cache);

  /// `null` si [source] est injoignable, refuse la lecture ou tarde trop.
  static Future<QuerySnapshot<Map<String, dynamic>>?> _tryGet(
    Query<Map<String, dynamic>> query,
    Source source,
  ) async {
    try {
      return await query
          .get(GetOptions(source: source))
          .timeout(source == Source.server ? _serverLimit : _cacheLimit);
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------- Émission

  /// Émet le reçu du paiement [p], encaissé dans [book]. Renvoie l'id du reçu.
  ///
  /// Le reçu entre dans la file durable avant l'envoi. Lève
  /// [OperationException] s'il n'est pas émis, [OperationUnconfirmedException]
  /// si on ne sait pas. [onSent] est appelé quand il est en file et remis à
  /// Firestore : avant, l'écran n'annonce rien ; hors ligne, le futur ne se
  /// termine qu'au retour du réseau. [onIssued] suit et donne l'id du
  /// reçu.
  Future<String> issueForPayment(
    String ws,
    Member by,
    Payment p, {
    required Book book,
    required ReceiptDraft draft,
    void Function()? onSent,
    void Function(String id)? onIssued,
  }) async {
    if (!p.isActive) throw _paymentCancelled;
    return _issue(
      ws,
      by,
      book,
      draft,
      kind: ReceiptSource.payment,
      sourceId: p.id,
      bookId: p.bookId,
      docId: p.docId,
      docNumber: p.docNumber,
      sourceDateMs: p.dateMs,
      method: p.method,
      currency: p.currency,
      amountCents: p.amountCents,
      collectedByName: p.createdByName,
      collectedAsInterim: p.createdAsInterim,
      namedReceipt: () async {
        final data = await _cached(_payment(ws, p.id));
        if (data?['status'] == PaymentStatus.cancelled.name) {
          throw _paymentCancelled;
        }
        final named = data?['receiptId'] ?? p.receiptId;
        return named is String ? named : null;
      },
      onSent: onSent,
      onIssued: onIssued,
    );
  }

  /// Émet le reçu de l'entrée de caisse [op], inscrite dans [book]. Un paiement
  /// de facture ou un transfert n'en a pas ici. Pour le reste, comme
  /// [issueForPayment].
  Future<String> issueForEntry(
    String ws,
    Member by,
    Operation op, {
    required Book book,
    required ReceiptDraft draft,
    void Function()? onSent,
    void Function(String id)? onIssued,
  }) async {
    if (op.kind != OpKind.entree) {
      throw const OperationException(
        'Seule une entrée de caisse peut avoir un reçu.',
      );
    }
    if (op.paymentId != null) {
      throw const OperationException(
        'Cette entrée vient d\'une facture : émettez le reçu depuis la '
        'facture.',
      );
    }
    if (op.transferId != null) {
      throw const OperationException('Un transfert n\'a pas de reçu.');
    }
    if (op.status != OpStatus.active) throw _entryChanged;
    return _issue(
      ws,
      by,
      book,
      draft,
      kind: ReceiptSource.entry,
      sourceId: op.id,
      bookId: op.bookId,
      sourceDateMs: dateToMs(op.date)!,
      currency: op.currency,
      amountCents: op.amountCents,
      collectedByName: op.createdByName,
      collectedAsInterim: op.createdAsInterim,
      namedReceipt: () async {
        final data = await _cached(
          _workspace(ws)
              .collection('books')
              .doc(op.bookId)
              .collection('operations')
              .doc(op.id),
        );
        final seen = op.toMap();
        if (data != null &&
            [
              'status',
              'currency',
              'amountCents',
              'date',
            ].any((key) => data[key] != seen[key])) {
          throw _entryChanged;
        }
        return null;
      },
      onSent: onSent,
      onIssued: onIssued,
    );
  }

  /// [namedReceipt] relit la source sur cet appareil : une [OperationException]
  /// arrête l'émission, sinon il rend le dernier reçu que la source nomme.
  Future<String> _issue(
    String ws,
    Member by,
    Book book,
    ReceiptDraft draft, {
    required ReceiptSource kind,
    required String sourceId,
    required String bookId,
    String? docId,
    String? docNumber,
    required int sourceDateMs,
    PaymentMethod? method,
    required Currency currency,
    required int amountCents,
    required String collectedByName,
    required bool collectedAsInterim,
    required Future<String?> Function() namedReceipt,
    void Function()? onSent,
    void Function(String id)? onIssued,
  }) async {
    final now = _now();
    _checkIssue(by, book, bookId, now);
    final d = _checked(draft, sourceDateMs: sourceDateMs);
    final key = '$ws/$sourceId';
    if (!_preparing.add(key)) throw _alreadySending;

    return _pending.track(() async {
      final Receipt r;
      final WriteBatch batch;
      try {
        // Lus ensemble : hors ligne, les attentes ne s'ajoutent pas.
        final signing = _signer(ws);
        final numbering = _isNumberTaken(ws, d.number);
        final issue = await _nextIssue(ws, kind, sourceId, namedReceipt);
        if (await numbering) throw _numberTaken(d.number);
        r = Receipt(
          id: receiptId(sourceId, issue),
          number: d.number,
          dateMs: d.dateMs,
          sourceKind: kind,
          sourceId: sourceId,
          issue: issue,
          bookId: bookId,
          docId: docId,
          docNumber: docNumber,
          sourceDateMs: sourceDateMs,
          method: method,
          payer: d.payer,
          purpose: d.purpose,
          currency: currency,
          amountCents: amountCents,
          amountWords: d.amountWords,
          collectedByName: collectedByName,
          collectedAsInterim: collectedAsInterim,
          createdByUid: by.uid,
          createdByName: by.displayName,
          createdAsInterim: by.role == Role.caissierInterim,
          createdAt: now.millisecondsSinceEpoch,
          status: ReceiptStatus.active,
          rev: 1,
        );
        if (_outbox?.isSendingReceipt(r.id, by.uid) ?? false) {
          throw _alreadySending;
        }
        batch = _issueBatch(ws, r, signer: await signing);
        await _outbox?.add(_entry(r, book));
      } finally {
        _preparing.remove(key);
      }
      await _commit(ws, r, batch, () {
        onSent?.call();
        onIssued?.call(r.id);
      });
      return r.id;
    }());
  }

  /// Rang du prochain reçu de la source : 1, ou le suivant du dernier annulé.
  Future<int> _nextIssue(
    String ws,
    ReceiptSource kind,
    String sourceId,
    Future<String?> Function() namedReceipt,
  ) async {
    final reading = _serverThenCache(_ofSource(ws, sourceId));
    final named = await namedReceipt();
    final known = (await reading)?.docs ?? const [];
    // La source nomme un reçu que cet appareil n'a pas : ni son état ni son
    // rang ne se devinent. Sans nom, les règles tranchent.
    if (named != null && !known.any((d) => d.id == named)) {
      throw _unknownReceipt;
    }
    var last = 0;
    for (final d in known) {
      final data = d.data();
      final issue = data['issue'];
      if (issue is! int) throw _unknownReceipt;
      if (data['status'] != ReceiptStatus.cancelled.name) {
        throw OperationException(
          '${kind == ReceiptSource.payment ? 'Ce paiement' : 'Cette entrée'} a '
          'déjà un reçu actif. Il faut l\'annuler avant d\'en émettre un autre.',
        );
      }
      last = math.max(last, issue);
    }
    if (last >= _maxIssue) {
      throw const OperationException(
        'Trop de reçus ont été émis et annulés pour cet argent.',
      );
    }
    return last + 1;
  }

  /// Le reçu, le lien de son paiement, sa fiche publique et, s'il en remplace
  /// un, la mention sur l'ancienne : les règles exigent les trois premiers.
  WriteBatch _issueBatch(String ws, Receipt r, {required String signer}) {
    final batch = _db.batch()..set(_receipts(ws).doc(r.id), r.toMap());
    if (r.sourceKind == ReceiptSource.payment) {
      batch.update(_payment(ws, r.sourceId), {'receiptId': r.id});
    }
    _verifications.addCreate(
      batch,
      r.id,
      receiptVerification(ws, r.toMap(), signer: signer),
    );
    if (r.issue > 1) {
      _verifications.addReplace(
        batch,
        receiptId(r.sourceId, r.issue - 1),
        by: r.id,
      );
    }
    return batch;
  }

  Future<void> _commit(
    String ws,
    Receipt r,
    WriteBatch batch,
    void Function()? onSent,
  ) async {
    final key = _key(r);
    final source = r.sourceKind == ReceiptSource.payment
        ? 'ce paiement, le paiement a été annulé ou refusé'
        : 'cette entrée, l\'entrée a été modifiée ou supprimée';
    await _explained(
      commitQueued(
        _outbox,
        key,
        commit: () {
          final sent = batch.commit();
          onSent?.call();
          return sent;
        },
        existsOnServer: () => _isOnServer(
          ws,
          r.id,
          byUid: r.createdByUid,
          createdAt: r.createdAt,
        ),
      ),
      'Reçu refusé : un autre reçu a peut-être déjà été émis pour $source, ou '
      'vos droits sur ce livre ont changé. Vérifiez aussi la date et l\'heure '
      'de cet appareil.',
    );
    await _outbox?.acknowledge(key);
  }

  static String _key(Receipt r) =>
      OutboxEntry.receiptKey(r.id, r.createdByUid, r.createdAt);

  /// Le reçu en clair, un champ par ligne : refusé, il n'existe plus nulle part.
  static OutboxEntry _entry(Receipt r, Book book) {
    final amount = formatMoney(r.amountCents, r.currency);
    final date = formatDay(dateFromMs(r.dateMs)!);
    return OutboxEntry(
      opId: _key(r),
      bookId: r.bookId,
      bookName: book.name,
      label: 'Reçu n° ${r.number} de $amount',
      dateLabel: date,
      // Compare le reçu du serveur à celui-ci : voir [existsOnServer].
      firedAtMs: r.createdAt,
      byUid: r.createdByUid,
      receipt: true,
      docId: r.docId,
      details: [
        'Reçu n° ${r.number}',
        'Reçu de : ${r.payer}',
        'La somme de : $amount (${r.amountWords})',
        'Pour : ${r.purpose}',
        'Date : $date',
      ].join('\n'),
    );
  }

  /// Vrai si le serveur a le reçu [e] **de cet appareil**, jamais d'après le
  /// cache : l'identifiant étant prévisible, le reçu présent peut être celui
  /// d'un autre. Lève une erreur si le serveur ne répond pas, refuse la lecture,
  /// ou si le document porte encore une écriture de cet appareil.
  Future<bool> existsOnServer(String ws, OutboxEntry e) =>
      _isOnServer(ws, e.receiptId, byUid: e.byUid, createdAt: e.firedAtMs);

  Future<bool> _isOnServer(
    String ws,
    String id, {
    required String byUid,
    required int createdAt,
  }) async {
    final snap = await _receipts(ws)
        .doc(id)
        .get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Reçu pas encore confirmé : $id');
    }
    final data = snap.data();
    return data != null &&
        data['createdByUid'] == byUid &&
        data['createdAt'] == createdAt;
  }

  // ------------------------------------------------- Annulation et correction

  /// Annule [r] sans toucher à son paiement : Directeur seulement, avec
  /// [reason], sa fiche publique et une entrée au journal. Le résultat est
  /// attendu à l'écran : l'annulation n'entre pas dans la file durable.
  Future<void> cancel(
    String ws,
    Member by,
    Receipt r, {
    required String reason,
  }) async {
    final now = _now();
    if (!by.can(Permission.cancelReceipt, now)) {
      throw const OperationException(
        'Seul le Directeur peut annuler un reçu sans annuler le paiement.',
      );
    }
    if (!r.isActive) throw _alreadyCancelled;
    final why = reason.trim();
    if (why.isEmpty) {
      throw const OperationException('Le motif de l\'annulation est requis.');
    }
    if (why.length > maxCancelReasonLength) {
      throw const OperationException(
        'Le motif ne peut pas dépasser $maxCancelReasonLength caractères.',
      );
    }
    await _pending.track(
      _step(
        ws,
        by,
        r,
        action: AuditAction.receiptCancelled,
        changes: {
          'status': ReceiptStatus.cancelled.name,
          'cancelReason': why,
          'cancelledByUid': by.uid,
          'cancelledByName': by.displayName,
          'cancelledAtMs': now.millisecondsSinceEpoch,
          'cancelledAsInterim': false,
          // Exigée par les règles.
          'cancelStampedAt': FieldValue.serverTimestamp(),
        },
        fiche: {'status': VerificationStatus.cancelled.name},
        detail: 'Reçu n° ${r.number} : $why',
        refused:
            'Annulation refusée : le reçu a déjà été annulé ou corrigé, ou vos '
            'droits ont changé. Rouvrez-le avant de recommencer.',
      ),
    );
  }

  /// Corrige le numéro de [r], et rien d'autre : Directeur ou Chargé des
  /// finances, avec trace au journal. Un numéro déjà pris ou hors du modèle est
  /// refusé.
  Future<void> renumber(String ws, Member by, Receipt r, String number) async {
    if (!by.can(Permission.manageDocuments, _now())) {
      throw const OperationException(
        'Seuls le Directeur et le Chargé des finances peuvent corriger le '
        'numéro d\'un reçu.',
      );
    }
    if (!r.isActive) throw _alreadyCancelled;
    final n = number.trim();
    if (n.isEmpty) {
      throw const OperationException('Saisissez le numéro du reçu.');
    }
    if (n.length > maxNumberLength) {
      throw const OperationException(
        'Le numéro du reçu ne peut pas dépasser $maxNumberLength caractères.',
      );
    }
    if (n == r.number) {
      throw const OperationException('Ce reçu porte déjà ce numéro.');
    }
    final problem = officialNumberProblem(n, r.dateMs);
    if (problem != null) throw OperationException(problem);
    await _pending.track(() async {
      if (await _isNumberTaken(ws, n, exceptId: r.id)) throw _numberTaken(n);
      await _step(
        ws,
        by,
        r,
        action: AuditAction.receiptRenumbered,
        changes: {'number': n},
        fiche: {'number': n},
        detail: 'Reçu n° ${r.number} → $n',
        refused:
            'Correction refusée : le reçu a déjà été annulé ou corrigé, ou vos '
            'droits ont changé. Rouvrez-le avant de recommencer.',
      );
    }());
  }

  /// Fait avancer [r] et sa fiche d'une révision, avec son entrée d'audit.
  Future<void> _step(
    String ws,
    Member by,
    Receipt r, {
    required AuditAction action,
    required Map<String, Object?> changes,
    required Map<String, Object?> fiche,
    required String detail,
    required String refused,
  }) {
    final auditId = _audit.newId(ws);
    final rev = r.rev + 1;
    final batch = _db.batch()
      ..update(_receipts(ws).doc(r.id), {
        ...changes,
        'lastAuditId': auditId,
        'rev': rev,
      });
    _verifications.addSync(batch, r.id, {...fiche, 'rev': rev});
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: action,
        bookId: r.bookId,
        targetId: r.id,
        detail: detail,
      ),
    );
    final now = _now().millisecondsSinceEpoch;
    final entry = OutboxEntry(
      opId: OutboxEntry.changeKey(r.id, by.uid, now),
      bookId: r.bookId,
      bookName: '',
      label: action == AuditAction.receiptCancelled
          ? 'Annulation du reçu n° ${r.number}'
          : 'Correction du numéro du reçu n° ${r.number}',
      dateLabel: formatDay(dateFromMs(r.dateMs)!),
      firedAtMs: now,
      byUid: by.uid,
      change: OutboxChange(
        path: _receipts(ws).doc(r.id).path,
        rev: rev,
        expect: {'lastAuditId': auditId},
      ),
    );
    return _explained(
      commitChange(
        _outbox,
        entry,
        commit: batch.commit,
        landed: () => changeLanded(_db, entry.change!),
      ),
      refused,
    );
  }

  // --------------------------------------------------------------- Contrôles

  static const _paymentCancelled = OperationException(
    'Ce paiement est annulé : il n\'a plus droit à un reçu.',
  );

  static const _entryChanged = OperationException(
    'Cette entrée a été modifiée ou supprimée entre-temps. Rouvrez-la avant '
    'd\'émettre un reçu.',
  );

  static const _alreadyCancelled = OperationException(
    'Ce reçu est déjà annulé.',
  );

  static const _alreadySending = OperationException(
    'Un reçu est déjà en cours d\'envoi pour cet argent.',
  );

  static const _unknownReceipt = OperationException(
    'Un reçu a peut-être déjà été émis pour cet argent, mais cet appareil ne '
    'peut pas le lire. Connectez-vous et recommencez.',
  );

  static OperationException _numberTaken(String number) => OperationException(
    'Le numéro $number est déjà utilisé par un autre reçu.',
  );

  /// Mêmes conditions que `canRecordIn` dans les règles. Un livre archivé
  /// n'empêche pas de prouver un encaissement passé. Le délai d'envoi d'un
  /// intérim terminé n'ouvre pas de nouvelle saisie.
  static void _checkIssue(Member by, Book book, String bookId, DateTime now) {
    if (book.id != bookId) {
      throw const OperationException(
        'Un reçu s\'émet dans le livre où l\'argent a été encaissé.',
      );
    }
    if (!by.can(Permission.issueReceipt, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas émettre de reçu.'
            : 'Vous n\'avez pas le droit d\'émettre un reçu.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(book.id)) {
      throw OperationException(
        'Vous n\'avez pas accès au livre « ${book.name} ».',
      );
    }
  }

  /// [draft] sans espaces autour des textes, à minuit UTC ; lève une
  /// [OperationException] au premier défaut.
  static ReceiptDraft _checked(
    ReceiptDraft draft, {
    required int sourceDateMs,
  }) {
    if (draft.dateMs <= 0 || draft.dateMs >= _maxDateMs) {
      throw const OperationException('La date du reçu est hors limites.');
    }
    final d = ReceiptDraft(
      number: draft.number.trim(),
      dateMs: dayStart(dateFromMs(draft.dateMs)!).millisecondsSinceEpoch,
      payer: draft.payer.trim(),
      purpose: draft.purpose.trim(),
      amountWords: draft.amountWords.trim(),
    );
    final problem = receiptProblem(d, sourceDateMs: sourceDateMs);
    if (problem != null) throw OperationException(problem);
    return d;
  }

  DocumentReference<Map<String, dynamic>> _payment(String ws, String id) =>
      _workspace(ws).collection('payments').doc(id);

  /// Document d'après cet appareil seulement ; `null` s'il n'y est pas ou tarde.
  static Future<Map<String, dynamic>?> _cached(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      final snap = await ref
          .get(const GetOptions(source: Source.cache))
          .timeout(_cacheLimit);
      return snap.data();
    } catch (_) {
      return null;
    }
  }

  /// Signataire du profil, pour la fiche publique ; vide si le profil n'est pas
  /// dans le cache, est illisible ou tarde : il ne retient pas l'émission.
  Future<String> _signer(String ws) async {
    try {
      final profile = await _organizations
          .watchLoaded(ws)
          .timeout(_cacheLimit, onTimeout: (sink) => sink.close())
          .first;
      return signerLine(profile.value, receipt: true);
    } catch (_) {
      return '';
    }
  }

  /// Un refus des règles devient [refused], qui en dit les causes possibles.
  /// `not-found` : le document à compléter a lui-même été refusé.
  static Future<void> _explained(Future<void> write, String refused) async {
    try {
      await write;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied' && e.code != 'not-found') rethrow;
      throw OperationException(refused);
    }
  }
}
