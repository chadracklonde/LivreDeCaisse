import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/debt.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/truncate.dart';
import 'audit_log.dart';
import 'invoices_source.dart' show stableChunks;
import 'loaded.dart';
import 'operation_repository.dart';
import 'outbox.dart';
import 'pending_writes.dart';

/// Dettes et créances sans facture (`books/{b}/debts`) et leurs remboursements
/// (`books/{b}/debtPayments`).
///
/// Un remboursement est une opération ordinaire du livre : elle passe par la
/// file durable des opérations, et la corriger ou la supprimer corrige la dette.
/// Les règles n'empêchent ni de rembourser plus que le reste dû, ni d'annuler
/// une dette déjà remboursée en partie : c'est fait ici.
class DebtRepository {
  DebtRepository(
    this._db,
    this._audit,
    this._pending, {
    required this._operations,
    this._outbox,
    this._now = DateTime.now,
  });

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final PendingWrites _pending;
  final OperationRepository _operations;
  final Outbox? _outbox;
  final DateTime Function() _now;

  /// Remboursements en cours de contrôle ou de remise à Firestore, par dette.
  final _paying = <String, Future<void>>{};

  /// Plafond du titre d'une opération, comme dans les règles.
  static const int _maxTitleLength = 120;

  /// Borne (exclue) des dates acceptées par les règles : 1er janvier 2100 UTC.
  static const int _maxDateMs = 4102444800000;

  DocumentReference<Map<String, dynamic>> _book(String ws, String bookId) =>
      _db.collection('workspaces').doc(ws).collection('books').doc(bookId);

  CollectionReference<Map<String, dynamic>> _debts(String ws, String bookId) =>
      _book(ws, bookId).collection('debts');

  CollectionReference<Map<String, dynamic>> _links(String ws, String bookId) =>
      _book(ws, bookId).collection('debtPayments');

  // ---------------------------------------------------------------- Lecture

  /// Dettes ouvertes du livre, dans l'ordre de [compareDebts] ; si [closed],
  /// les classées et les annulées, de la plus récente à la plus ancienne.
  ///
  /// La liste arrive avant ses remboursements : les états sont alors
  /// incomplets. Une dette illisible est comptée dans [Loaded.skipped].
  Stream<Loaded<List<DebtView>>> watch(
    String ws,
    String bookId, {
    bool closed = false,
  }) {
    final debts = _debts(ws, bookId);
    // Triées ici : un `orderBy` demanderait un index composé.
    final query = closed
        ? debts.where(
            'status',
            whereIn: [DebtStatus.closed.name, DebtStatus.cancelled.name],
          )
        : debts.where('status', isEqualTo: DebtStatus.open.name);
    return _withStates(
      ws,
      bookId,
      query.snapshots(includeMetadataChanges: true).map((snap) {
        final list = [
          for (final d in snap.docs) ?_readable(bookId, d.id, d.data()),
        ]..sort(closed ? _newestFirst : compareDebts);
        return Loaded(
          list,
          fromCache:
              snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
          skipped: snap.docs.length - list.length,
        );
      }),
    );
  }

  static int _newestFirst(Debt a, Debt b) {
    final byDate = b.dateMs.compareTo(a.dateMs);
    return byDate != 0 ? byDate : b.createdAt.compareTo(a.createdAt);
  }

  /// Une seule dette, suivie en direct ; mêmes réponses que
  /// [OperationRepository.watchOne] quand il n'y a rien à montrer.
  Stream<Loaded<DebtView?>> watchOne(String ws, String bookId, String id) =>
      _withStates(
        ws,
        bookId,
        _debts(ws, bookId)
            .doc(id)
            .snapshots(includeMetadataChanges: true)
            .map((snap) {
              final data = snap.data();
              final debt = data == null
                  ? null
                  : _readable(bookId, snap.id, data);
              return Loaded<List<Debt>>(
                [?debt],
                fromCache:
                    snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
                incomplete: data != null && debt == null,
              );
            })
            .transform(
              StreamTransformer.fromHandlers(
                handleError: (_, _, sink) =>
                    sink.add(const Loaded<List<Debt>>([], incomplete: true)),
              ),
            ),
      ).map(
        (l) => Loaded(
          l.value.firstOrNull,
          fromCache: l.fromCache,
          incomplete: l.incomplete,
        ),
      );

  /// Vrai si l'opération [opId] est le remboursement d'une dette. Une seule
  /// lecture, qui échoue si on ne peut pas le savoir.
  Future<bool> isRepayment(String ws, String bookId, String opId) async =>
      (await _links(ws, bookId).doc(opId).get()).exists;

  /// Ajoute à [debts] l'état de chaque dette, d'après ses rattachements puis
  /// leurs opérations, suivis par groupes de 30 au plus.
  Stream<Loaded<List<DebtView>>> _withStates(
    String ws,
    String bookId,
    Stream<Loaded<List<Debt>>> debts,
  ) => Stream.multi((out) {
    Loaded<List<Debt>>? loaded;
    late final _Groups<DebtPayment> links;
    late final _Groups<Operation> ops;

    void emit() {
      final l = loaded;
      if (l == null) return;
      final byDebt = <String, List<DebtPayment>>{};
      for (final p in links.values) {
        (byDebt[p.debtId] ??= []).add(p);
      }
      final byId = {for (final o in ops.values) o.id: o};
      DebtView view(Debt d) {
        final linked = byDebt[d.id] ?? const <DebtPayment>[];
        return DebtView(
          d,
          debtStateOf(
            d,
            [for (final p in linked) ?byId[p.opId]],
            complete:
                links.isConfirmed(d.id) &&
                linked.every(
                  (p) => byId.containsKey(p.opId) && ops.isConfirmed(p.opId),
                ),
          ),
        );
      }

      out.add(
        Loaded(
          [for (final d in l.value) view(d)],
          fromCache: l.fromCache,
          incomplete: l.incomplete,
          skipped: l.skipped,
        ),
      );
    }

    ops = _Groups((ids) => _operations.watchByIds(ws, bookId, ids), emit);
    links = _Groups(
      (ids) => _linksOf(ws, bookId, ids)
          .snapshots(includeMetadataChanges: true)
          .map(
            (snap) => _linkPage(
              snap,
              fromCache:
                  snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
            ),
          ),
      () {
        ops.follow([for (final p in links.values) p.opId]);
        emit();
      },
    );
    final sub = debts.listen(
      (l) {
        loaded = l;
        links.follow([for (final d in l.value) d.id]);
        emit();
      },
      onError: (Object e, StackTrace stack) {
        // Sans la liste, plus rien n'est sûr : les remboursements qui
        // continueraient d'arriver la remontreraient comme confirmée.
        loaded = null;
        unawaited(links.cancel());
        unawaited(ops.cancel());
        out.addError(e, stack);
      },
    );
    out.onCancel = () async {
      await sub.cancel();
      await links.cancel();
      await ops.cancel();
    };
  });

  Query<Map<String, dynamic>> _linksOf(
    String ws,
    String bookId,
    List<String> debtIds,
  ) => _links(ws, bookId).where('debtId', whereIn: debtIds);

  static Loaded<List<DebtPayment>> _linkPage(
    QuerySnapshot<Map<String, dynamic>> snap, {
    required bool fromCache,
  }) {
    final list = [
      for (final d in snap.docs)
        ?_orNull('Remboursement', d.id, () {
          return DebtPayment.fromMap(d.id, Map<String, Object?>.from(d.data()));
        }),
    ];
    return Loaded(
      list,
      fromCache: fromCache,
      skipped: snap.docs.length - list.length,
    );
  }

  static Debt? _readable(String bookId, String id, Map<String, dynamic> data) =>
      _orNull(
        'Dette',
        id,
        () => Debt.fromMap(bookId, id, Map<String, Object?>.from(data)),
      );

  /// `null` si le document est illisible : il est ignoré au lieu de faire
  /// échouer le flux.
  static T? _orNull<T>(String what, String id, T Function() read) {
    try {
      return read();
    } on ArgumentError catch (_) {
      debugPrint('$what : document illisible ignoré : $id');
    } on TypeError catch (_) {
      debugPrint('$what : document illisible ignoré : $id');
    }
    return null;
  }

  /// Dettes du tiers [clientId] dans les livres [bookIds], lues une fois :
  /// ouvertes dans l'ordre de [compareDebts], puis classées et annulées, de la
  /// plus récente à la plus ancienne.
  ///
  /// Sans réponse du serveur, le cache répond, avec [Loaded.fromCache] ; le refus
  /// d'un seul livre ressort. Une dette dont le nom a été saisi à la main n'y est
  /// pas.
  Future<Loaded<List<DebtView>>> readForClient(
    String ws,
    List<String> bookIds,
    String clientId,
  ) async {
    final books = await Future.wait([
      for (final id in bookIds)
        _readStates(
          ws,
          id,
          _debts(ws, id).where('clientId', isEqualTo: clientId),
        ),
    ]);
    final all = [for (final b in books) ...b.value];
    bool isOpen(DebtView v) => v.debt.status == DebtStatus.open;
    return Loaded(
      [
        ...all.where(isOpen).toList()
          ..sort((a, b) => compareDebts(a.debt, b.debt)),
        ...all.where((v) => !isOpen(v)).toList()
          ..sort((a, b) => _newestFirst(a.debt, b.debt)),
      ],
      fromCache: books.any((b) => b.fromCache),
      skipped: books.fold(0, (n, b) => n + b.skipped),
    );
  }

  /// Dettes ouvertes des livres [bookIds] dont l'échéance va de [fromMs] à
  /// [toMs] compris, lues une fois, dans l'ordre de [compareDebts].
  ///
  /// Même provenance que [readForClient]. Seuls les remboursements de celles-là
  /// sont lus.
  Future<Loaded<List<DebtView>>> readDue(
    String ws,
    List<String> bookIds, {
    required int fromMs,
    required int toMs,
  }) async {
    final books = await Future.wait([
      for (final id in bookIds)
        _readStates(
          ws,
          id,
          // L'état se trie après : avec lui, il faudrait un index composé.
          _debts(ws, id)
              .where('dueMs', isGreaterThanOrEqualTo: fromMs)
              .where('dueMs', isLessThanOrEqualTo: toMs),
          keep: (d) => d.status == DebtStatus.open,
        ),
    ]);
    return Loaded(
      [for (final b in books) ...b.value]
        ..sort((a, b) => compareDebts(a.debt, b.debt)),
      fromCache: books.any((b) => b.fromCache),
      skipped: books.fold(0, (n, b) => n + b.skipped),
    );
  }

  /// Dettes de [query], dans le livre [bookId], avec leur état. Celles que
  /// [keep] écarte ne font rien lire de plus.
  Future<Loaded<List<DebtView>>> _readStates(
    String ws,
    String bookId,
    Query<Map<String, dynamic>> query, {
    bool Function(Debt)? keep,
  }) async {
    final (:snap, :confirmed) = await readOnce(query);
    final readable = [
      for (final d in snap.docs) ?_readable(bookId, d.id, d.data()),
    ];
    final debts = keep == null ? readable : readable.where(keep).toList();
    final groups = await Future.wait([
      for (final ids in stableChunks(const [], [
        for (final d in debts) d.id,
      ], size: OperationRepository.maxIds))
        _readGroup(ws, bookId, ids, cacheOnly: !confirmed),
    ]);
    final links = <String, List<DebtPayment>>{};
    final ops = <String, Operation>{};
    for (final g in groups) {
      for (final p in g.links.value) {
        (links[p.debtId] ??= []).add(p);
      }
      for (final o in g.ops) {
        ops[o.id] = o;
      }
    }
    final sure = groups.every((g) => g.confirmed && g.links.skipped == 0);
    DebtView view(Debt d) {
      final linked = links[d.id] ?? const <DebtPayment>[];
      return DebtView(
        d,
        debtStateOf(d, [
          for (final p in linked) ?ops[p.opId],
        ], complete: sure && linked.every((p) => ops.containsKey(p.opId))),
      );
    }

    return Loaded(
      [for (final d in debts) view(d)],
      fromCache: !confirmed,
      skipped: snap.docs.length - readable.length,
    );
  }

  /// Opérations rattachées à [d], supprimées comprises, lues une fois.
  /// [cacheOnly] n'essaie pas le serveur.
  Future<Loaded<List<Operation>>> _readLinked(
    String ws,
    Debt d, {
    bool cacheOnly = false,
  }) async {
    final (:links, :ops, :confirmed) = await _readGroup(ws, d.bookId, [
      d.id,
    ], cacheOnly: cacheOnly);
    return Loaded(
      ops,
      fromCache: !confirmed,
      incomplete: ops.length < links.value.length,
      skipped: links.skipped,
    );
  }

  /// Rattachements des dettes [debtIds], 30 au plus, et leurs opérations.
  Future<
    ({Loaded<List<DebtPayment>> links, List<Operation> ops, bool confirmed})
  >
  _readGroup(
    String ws,
    String bookId,
    List<String> debtIds, {
    required bool cacheOnly,
  }) async {
    final (:snap, :confirmed) = await readOnce(
      _linksOf(ws, bookId, debtIds),
      cacheOnly: cacheOnly,
    );
    final links = _linkPage(snap, fromCache: !confirmed);
    final pages = await Future.wait([
      for (final ids in stableChunks(const [], [
        for (final p in links.value) p.opId,
      ], size: OperationRepository.maxIds))
        // Inutile d'attendre une seconde fois un serveur muet.
        _operations.readByIds(
          ws,
          bookId,
          ids,
          cacheOnly: cacheOnly || !confirmed,
        ),
    ]);
    return (
      links: links,
      ops: [for (final p in pages) ...p.value],
      confirmed: confirmed && !pages.any((p) => p.fromCache),
    );
  }

  // --------------------------------------------------------------- Écritures

  /// Crée la dette [draft] dans son livre et renvoie son id. L'auteur, l'heure,
  /// le statut et la révision de [draft] sont ignorés. La caisse ne bouge pas.
  ///
  /// Lève [OperationException] si elle est refusée. Comme une correction, elle
  /// n'entre pas dans la file durable : hors ligne, le futur attend le réseau,
  /// et [onSent] est appelé dès qu'elle est remise à Firestore.
  Future<String> create(
    String ws,
    Member by,
    Debt draft, {
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkManager(by, draft.bookId, now);
    final fields = _fields(draft);
    _checkFields(fields);
    final ref = _debts(ws, draft.bookId).doc();
    final batch = _db.batch()
      ..set(ref, {
        ...draft.toMap(),
        ...fields,
        'status': DebtStatus.open.name,
        'createdByUid': by.uid,
        'createdByName': by.displayName,
        'createdAt': now.millisecondsSinceEpoch,
        'lastAuditId': null,
        'rev': 1,
      });
    await _send(
      batch,
      onSent,
      'Dette refusée : le livre a été archivé, ou vos droits ont changé. '
      '$_checkClock',
    );
    return ref.id;
  }

  /// Corrige [before] en [after] et le trace. Le côté, la devise et le statut ne
  /// changent pas ; sans aucun changement, rien n'est écrit. Mêmes erreurs et
  /// même [onSent] que [create].
  Future<void> edit(
    String ws,
    Member by,
    Debt before,
    Debt after, {
    void Function()? onSent,
  }) async {
    _checkManager(by, before.bookId, _now());
    if (before.status == DebtStatus.cancelled) throw _isCancelled;
    if (after.id != before.id ||
        after.bookId != before.bookId ||
        after.status != before.status) {
      throw const OperationException(
        'Une correction ne change ni le livre ni le statut d\'une dette.',
      );
    }
    if (after.side != before.side || after.currency != before.currency) {
      throw const OperationException(
        'Le sens et la devise d\'une dette ne changent pas : annulez-la, puis '
        'refaites-la.',
      );
    }
    final wanted = _fields(after);
    _checkFields(wanted);
    final old = before.toMap();
    final changes = {
      for (final e in wanted.entries)
        if (old[e.key] != e.value) e.key: e.value,
    };
    if (changes.isEmpty) return;
    await _tracedChange(
      ws,
      by,
      before,
      changes,
      'Correction de dette',
      AuditAction.debtEdited,
      _editDetail(before, changes),
      'Correction refusée : $_changedMeanwhile',
      onSent,
    );
  }

  /// Classe, rouvre ou annule [d]. Seule l'annulation est tracée, et elle est
  /// définitive : elle demande de savoir, par le serveur, qu'aucun
  /// remboursement n'est actif. Mêmes erreurs et même [onSent] que [create].
  Future<void> setStatus(
    String ws,
    Member by,
    Debt d,
    DebtStatus to, {
    void Function()? onSent,
  }) async {
    _checkManager(by, d.bookId, _now());
    if (d.status == DebtStatus.cancelled) throw _isCancelled;
    if (to == d.status) {
      throw OperationException(
        to == DebtStatus.open
            ? 'Cette dette est déjà ouverte.'
            : 'Cette dette est déjà classée.',
      );
    }
    const refused = 'Changement refusé : $_changedMeanwhile';
    if (to != DebtStatus.cancelled) {
      final batch = _db.batch()
        ..update(_debts(ws, d.bookId).doc(d.id), {
          'status': to.name,
          'rev': d.rev + 1,
        });
      return _sendChange(
        ws,
        by,
        d,
        to == DebtStatus.open ? 'Réouverture de dette' : 'Classement de dette',
        {'status': to.name},
        batch,
        onSent,
        refused,
      );
    }
    await _checkUnpaid(ws, d);
    await _tracedChange(
      ws,
      by,
      d,
      {'status': to.name},
      'Annulation de dette',
      AuditAction.debtCancelled,
      'Dette annulée : ${formatMoney(d.amountCents, d.currency)}, '
          '${d.side.labelFr.toLowerCase()} — ${d.party}',
      refused,
      onSent,
    );
  }

  /// Une opération passée dans une autre devise ou dans l'autre sens compte
  /// aussi : elle reste rattachée.
  Future<void> _checkUnpaid(String ws, Debt d) async {
    const unknown = OperationException(
      'Les remboursements de cette dette n\'ont pas pu être vérifiés. Réessayez '
      'avec une bonne connexion.',
    );
    final Loaded<List<Operation>> linked;
    try {
      linked = await _readLinked(ws, d);
    } on Exception catch (_) {
      throw unknown;
    }
    if (linked.value.any((o) => o.status == OpStatus.active)) {
      throw const OperationException(
        'Cette dette a déjà des remboursements : supprimez-les d\'abord dans le '
        'livre.',
      );
    }
    if (linked.fromCache || linked.incomplete || linked.skipped > 0) {
      throw unknown;
    }
  }

  /// Rembourse [amountCents] de la dette [v], dans sa devise, par une opération
  /// de [book]. Renvoie l'id de l'opération. Seul un état complet a un plafond :
  /// sinon, le reste dû n'est pas connu.
  ///
  /// Mêmes erreurs que [OperationRepository.record]. [onSent] est appelé quand
  /// le remboursement est en file et remis à Firestore.
  Future<String> pay(
    String ws,
    Member by,
    DebtView v, {
    required Book book,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    required String categoryId,
    String note = '',
    void Function()? onSent,
  }) async {
    final now = _now();
    final d = v.debt;
    _checkCanPay(by, d, book, now);
    final op = Operation(
      id: _book(ws, book.id).collection('operations').doc().id,
      bookId: book.id,
      kind: d.side.paymentKind,
      title: truncate('Remboursement — ${d.party}', _maxTitleLength).trim(),
      currency: d.currency,
      amountCents: amountCents,
      rateX100: rateX100,
      date: dayStart(date),
      categoryId: categoryId,
      note: note.trim(),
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
      toCurrency: null,
      toAmountCents: null,
    );
    OperationRepository.checkValues(op);
    if (v.state.complete) _checkCeiling(d, v.state, amountCents);

    final link = DebtPayment(
      opId: op.id,
      debtId: d.id,
      createdByUid: by.uid,
      // Les règles exigent l'heure exacte de l'opération.
      createdAt: now.millisecondsSinceEpoch,
    );
    final batch = _db.batch()
      ..set(_book(ws, book.id).collection('operations').doc(op.id), op.toMap())
      ..set(_links(ws, book.id).doc(op.id), link.toMap())
      ..update(_book(ws, book.id), {
        OperationRepository.balanceKey(op.currency): FieldValue.increment(
          op.effectCents(op.currency),
        ),
        'lastOpId': op.id,
      });
    await _pending.track(
      _explained(
        _oneAtATime(
          _debts(ws, d.bookId).doc(d.id).path,
          (handedOver) => _operations.commitCreation(
            batch,
            ws,
            op,
            book.name,
            label:
                'Remboursement de ${formatMoney(amountCents, d.currency)} — '
                '${d.party}',
            details: op.note.isEmpty ? null : 'Note : ${op.note}',
            localCheck: () async {
              await _checkFresh(ws, v, amountCents);
              return null;
            },
            onSent: () {
              handedOver();
              onSent?.call();
            },
          ),
        ),
        'Remboursement refusé : la dette a peut-être été classée ou annulée, le '
        'livre archivé, ou vos droits sur ce livre ont changé. $_checkClock',
      ),
    );
    return op.id;
  }

  /// Lance [send] quand les remboursements précédents de la dette [key] sont
  /// remis à Firestore, donc visibles dans le cache : un double appui ne passe
  /// pas deux fois le même contrôle. [send] appelle `handedOver` à la remise ; la
  /// réponse du serveur, elle, ne fait attendre personne.
  Future<void> _oneAtATime(
    String key,
    Future<void> Function(void Function() handedOver) send,
  ) async {
    final previous = _paying[key];
    final turn = Completer<void>();
    _paying[key] = turn.future;
    void release() {
      if (turn.isCompleted) return;
      turn.complete();
      if (identical(_paying[key], turn.future)) _paying.remove(key);
    }

    try {
      await previous;
      await send(release);
    } finally {
      release();
    }
  }

  /// Relit la dette dans le cache : [v] peut dater d'avant un autre
  /// remboursement, d'un collègue ou de cet appareil.
  Future<void> _checkFresh(String ws, DebtView v, int amountCents) async {
    final d = v.debt;
    final snap = await _debts(
      ws,
      d.bookId,
    ).doc(d.id).get(const GetOptions(source: Source.cache));
    final data = snap.data();
    final fresh = data == null ? null : _readable(d.bookId, d.id, data);
    if (fresh == null) return;
    _checkOpen(fresh);
    if (!v.state.complete) return;
    final linked = await _readLinked(ws, fresh, cacheOnly: true);
    _checkCeiling(
      fresh,
      debtStateOf(fresh, linked.value, complete: true),
      amountCents,
    );
  }

  /// Fait avancer [d] d'une révision, avec son entrée d'audit.
  Future<void> _tracedChange(
    String ws,
    Member by,
    Debt d,
    Map<String, Object?> changes,
    String verb,
    AuditAction action,
    String detail,
    String refused,
    void Function()? onSent,
  ) {
    final auditId = _audit.newId(ws);
    final batch = _db.batch()
      ..update(_debts(ws, d.bookId).doc(d.id), {
        ...changes,
        'lastAuditId': auditId,
        'rev': d.rev + 1,
      });
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: action,
        bookId: d.bookId,
        targetId: d.id,
        detail: detail,
      ),
    );
    return _sendChange(
      ws,
      by,
      d,
      verb,
      {'lastAuditId': auditId},
      batch,
      onSent,
      refused,
    );
  }

  /// Comme [_send], pour une correction : elle reste en file jusqu'à la réponse.
  Future<void> _sendChange(
    String ws,
    Member by,
    Debt d,
    String verb,
    Map<String, Object?> expect,
    WriteBatch batch,
    void Function()? onSent,
    String refused,
  ) {
    final now = _now().millisecondsSinceEpoch;
    final entry = OutboxEntry(
      opId: OutboxEntry.changeKey(d.id, by.uid, now),
      bookId: d.bookId,
      bookName: '',
      label: '$verb : ${d.party} (${formatMoney(d.amountCents, d.currency)})',
      dateLabel: formatDay(dateFromMs(d.dateMs)!),
      firedAtMs: now,
      byUid: by.uid,
      change: OutboxChange(
        path: _debts(ws, d.bookId).doc(d.id).path,
        rev: d.rev + 1,
        expect: expect,
      ),
    );
    return _explained(
      _pending.track(
        commitChange(
          _outbox,
          entry,
          commit: () {
            final sent = batch.commit();
            onSent?.call();
            return sent;
          },
          landed: () => changeLanded(_db, entry.change!),
        ),
      ),
      refused,
    );
  }

  Future<void> _send(
    WriteBatch batch,
    void Function()? onSent,
    String refused,
  ) {
    final sent = _pending.track(batch.commit());
    onSent?.call();
    return _explained(sent, refused);
  }

  /// Un refus des règles devient [refused], qui en dit les causes possibles.
  static Future<void> _explained(Future<void> write, String refused) async {
    try {
      await write;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      throw OperationException(refused);
    }
  }

  /// Ce qu'une correction peut changer, tel qu'il est stocké.
  static Map<String, Object?> _fields(Debt d) => {
    'party': d.party.trim(),
    'clientId': d.clientId,
    'phone': d.phone.trim(),
    'description': d.description.trim(),
    'amountCents': d.amountCents,
    'dateMs': d.dateMs,
    'dueMs': d.dueMs,
  };

  /// Le montant et les dates d'abord : un détail trop long est coupé à la fin.
  static String _editDetail(Debt old, Map<String, Object?> changes) {
    String day(Object? ms) =>
        ms == null ? 'aucune' : formatDay(dateFromMs(ms)!);
    final parts = [
      if (changes['amountCents'] case final int cents)
        'montant : ${formatMoney(old.amountCents, old.currency)} → '
            '${formatMoney(cents, old.currency)}',
      if (changes.containsKey('dateMs'))
        'date : ${day(old.dateMs)} → ${day(changes['dateMs'])}',
      if (changes.containsKey('dueMs'))
        'échéance : ${day(old.dueMs)} → ${day(changes['dueMs'])}',
      if (changes['party'] case final String party)
        'tiers : « $party »'
      else if (changes.containsKey('clientId'))
        'fiche du répertoire',
      if (changes.containsKey('phone')) 'téléphone',
      if (changes.containsKey('description')) 'description',
    ];
    return 'Dette modifiée : « ${old.party} » (${parts.join(', ')})';
  }

  // --------------------------------------------------------------- Contrôles

  static const _checkClock =
      'Vérifiez aussi la date et l\'heure de cet appareil.';

  static const _changedMeanwhile =
      'la dette a été modifiée entre-temps, ou vos droits ont changé. '
      'Rouvrez-la avant de recommencer.';

  static const _isCancelled = OperationException(
    'Cette dette est annulée : elle ne change plus.',
  );

  static void _checkManager(Member by, String bookId, DateTime now) {
    if (!by.can(Permission.manageDebts, now)) {
      throw const OperationException(
        'Les dettes sont tenues par le Directeur et le Chargé des finances.',
      );
    }
    if (!_hasBook(by, bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
  }

  static bool _hasBook(Member by, String bookId) =>
      by.role == Role.directeur || by.bookIds.contains(bookId);

  static void _checkCanPay(Member by, Debt d, Book book, DateTime now) {
    if (!by.can(Permission.payDebts, now)) {
      throw OperationException(
        by.role == Role.caissierInterim &&
                by.status == MemberStatus.active &&
                !by.interimActiveAt(now)
            ? 'Votre période d\'intérim n\'est pas en cours : vous ne pouvez '
                  'pas enregistrer de remboursement.'
            : 'Vous n\'avez pas le droit d\'enregistrer un remboursement.',
      );
    }
    if (book.id != d.bookId) {
      throw const OperationException(
        'Une dette se rembourse dans le livre où elle est tenue.',
      );
    }
    if (!_hasBook(by, book.id)) {
      throw OperationException(
        'Vous n\'avez pas accès au livre « ${book.name} ».',
      );
    }
    if (book.archived) {
      throw OperationException(
        'Le livre « ${book.name} » est archivé : on ne peut plus y enregistrer '
        'd\'opération.',
      );
    }
    _checkOpen(d);
  }

  static void _checkOpen(Debt d) {
    if (d.status == DebtStatus.open) return;
    throw OperationException(
      'Cette dette est ${d.status == DebtStatus.closed ? 'classée' : 'annulée'}'
      ' : elle ne reçoit plus de remboursement.',
    );
  }

  static void _checkCeiling(Debt d, DebtState s, int amountCents) {
    if (amountCents <= s.dueCents) return;
    throw OperationException(
      s.dueCents == 0
          ? 'Cette dette est déjà entièrement remboursée.'
          : 'Il ne reste que ${formatMoney(s.dueCents, d.currency)} à '
                'rembourser.',
    );
  }

  /// Mêmes bornes que `isDebtShape` dans les règles.
  static void _checkFields(Map<String, Object?> f) {
    final party = f['party']! as String;
    if (party.isEmpty) {
      throw const OperationException('Le nom du tiers est obligatoire.');
    }
    if (party.length > maxDebtPartyLength) {
      throw const OperationException(
        'Le nom du tiers ne peut pas dépasser $maxDebtPartyLength caractères.',
      );
    }
    if ((f['phone']! as String).length > maxClientPhoneLength) {
      throw const OperationException(
        'Le téléphone ne peut pas dépasser $maxClientPhoneLength caractères.',
      );
    }
    if ((f['description']! as String).length > maxDebtDescriptionLength) {
      throw const OperationException(
        'La description ne peut pas dépasser $maxDebtDescriptionLength '
        'caractères.',
      );
    }
    final cents = f['amountCents']! as int;
    if (cents < 1) {
      throw const OperationException('Le montant doit être supérieur à zéro.');
    }
    if (cents > maxAmountCents) {
      throw const OperationException('Le montant dépasse le maximum autorisé.');
    }
    final date = f['dateMs']! as int, due = f['dueMs'] as int?;
    if (!_isDay(date) || (due != null && !_isDay(due))) {
      throw const OperationException(
        'La date doit être comprise entre 1970 et 2099.',
      );
    }
    if (due != null && due < date) {
      throw const OperationException(
        'L\'échéance ne peut pas être avant la date de la dette.',
      );
    }
  }

  static bool _isDay(int ms) =>
      ms > 0 && ms < _maxDateMs && ms % Duration.millisecondsPerDay == 0;
}

/// Documents suivis par groupes d'identifiants, sans relire un groupe inchangé.
class _Groups<T> {
  _Groups(this._watch, this._changed);

  final Stream<Loaded<List<T>>> Function(List<String> ids) _watch;
  final void Function() _changed;
  final _groups = <_Group<T>>[];

  /// Suit aussi [ids] ; un groupe complété, ou dont la lecture a échoué, est
  /// relu en entier.
  void follow(Iterable<String> ids) {
    final chunks = stableChunks(
      [for (final g in _groups) g.ids],
      ids,
      size: OperationRepository.maxIds,
    );
    for (final (i, chunk) in chunks.indexed) {
      final old = i < _groups.length ? _groups[i] : null;
      if (old != null && !old.failed && old.ids.length == chunk.length) {
        continue;
      }
      unawaited(old?.sub?.cancel());
      // Ce qui est connu reste, non confirmé : un remboursement ne disparaît pas
      // un instant.
      final group = _Group<T>(chunk, old?.values ?? const []);
      if (old == null) {
        _groups.add(group);
      } else {
        _groups[i] = group;
      }
      group.sub = _watch(chunk).listen(
        (l) {
          group
            ..values = l.value
            ..confirmed = !l.fromCache && !l.incomplete && l.skipped == 0
            ..failed = false;
          _changed();
        },
        onError: (Object _) {
          group
            ..confirmed = false
            ..failed = true;
          _changed();
        },
      );
    }
  }

  Iterable<T> get values => _groups.expand((g) => g.values);

  /// Vrai si le serveur a confirmé le groupe de [id], sans document illisible.
  bool isConfirmed(String id) =>
      _groups.any((g) => g.confirmed && g.ids.contains(id));

  /// Oublie tout ; [follow] peut reprendre ensuite.
  Future<void> cancel() async {
    final groups = [..._groups];
    _groups.clear();
    await Future.wait([for (final g in groups) ?g.sub?.cancel()]);
  }
}

class _Group<T> {
  _Group(this.ids, this.values);

  final List<String> ids;
  StreamSubscription<Loaded<List<T>>>? sub;
  List<T> values;
  bool confirmed = false, failed = false;
}
