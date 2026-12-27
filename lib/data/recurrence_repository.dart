import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/book.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/recurrence.dart';
import '../domain/role.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'outbox.dart';
import 'pending_writes.dart';

/// Ce que le serveur a fait d'une échéance validée ici.
enum OccurrenceOutcome {
  /// Enregistrée par cet envoi.
  recorded,

  /// Une autre validation, d'un collègue ou d'un autre appareil, était arrivée
  /// avant : celle-ci ne compte pas.
  alreadyRecorded,

  /// De même, mais l'opération a depuis été supprimée du livre.
  alreadyDeleted;

  /// Ce qu'il faut en dire ; `null` si l'échéance est enregistrée par cet envoi.
  String? get message => switch (this) {
    recorded => null,
    alreadyRecorded => 'Cette échéance était déjà enregistrée.',
    alreadyDeleted =>
      'Cette échéance avait déjà été enregistrée, puis supprimée du livre.',
  };
}

/// Entrées et sorties régulières d'un livre (`books/{b}/recurrences`). Rien ne
/// s'enregistre tout seul et rien n'est écrit au journal : chaque document porte
/// son dernier auteur, et l'opération d'une échéance garde le sien.
///
/// Chaque écriture fait avancer `rev` d'un : partie d'une version dépassée, elle
/// est refusée par les règles au lieu d'écraser l'autre.
class RecurrenceRepository {
  RecurrenceRepository(
    this._db,
    this._pending, {
    required this._operations,
    this._now = DateTime.now,
  });

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final OperationRepository _operations;
  final DateTime Function() _now;

  /// Échéances remises à Firestore, sans réponse encore.
  final _sending = <String>{};

  DocumentReference<Map<String, dynamic>> _book(String ws, String bookId) =>
      _db.collection('workspaces').doc(ws).collection('books').doc(bookId);

  CollectionReference<Map<String, dynamic>> _recurrences(
    String ws,
    String bookId,
  ) => _book(ws, bookId).collection('recurrences');

  /// Corrections, suspensions et reprises remises à Firestore, sans réponse
  /// encore, par récurrence.
  final _changing = <String, Set<Object>>{};

  /// D'après la dernière lecture suivie : récurrences dont le document porte
  /// une telle écriture en attente, même laissée par une exécution précédente.
  final _unconfirmed = <String>{};

  /// Nombre de révisions qui ne sont pas des échéances traitées, dans la dernière
  /// version confirmée de chaque récurrence.
  final _confirmedEdits = <String, int>{};

  /// Les données locales sont effacées : plus aucun envoi n'aura de réponse.
  void forgetSending() {
    _sending.clear();
    _changing.clear();
    _unconfirmed.clear();
    _confirmedEdits.clear();
  }

  /// Vrai si une correction, une suspension ou une reprise de [r] faite sur cet
  /// appareil attend encore le serveur : rien ne peut alors être validé.
  ///
  /// Un collègue a pu écrire la même révision avant elle, pour passer ou
  /// suspendre l'échéance. Notre correction serait refusée, mais la validation
  /// partie derrière elle aurait la révision suivante, et serait acceptée :
  /// l'échéance serait payée malgré lui. Des échéances traitées à la suite n'ont
  /// pas ce défaut : leur rang avance avec la révision.
  bool awaitsServer(String ws, Recurrence r) {
    final path = _recurrences(ws, r.bookId).doc(r.id).path;
    return _changing.containsKey(path) || _unconfirmed.contains(path);
  }

  /// Chaque écriture avance la révision d'un, et le rang seulement si elle traite
  /// une échéance : leur écart compte les corrections, celles en attente
  /// comprises. Il part de 1, la création.
  void _noteWaiting(String path, Recurrence r, {required bool pending}) {
    final edits = r.rev - r.nextIndex;
    if (!pending) _confirmedEdits[path] = edits;
    if (!pending || edits == 1 || edits == _confirmedEdits[path]) {
      _unconfirmed.remove(path);
    } else {
      _unconfirmed.add(path);
    }
  }

  /// Retient [path] parmi les corrections en cours jusqu'à la fin de [write].
  Future<void> _whileChanging(
    String path,
    Future<void> Function() write,
  ) async {
    final mark = Object();
    (_changing[path] ??= {}).add(mark);
    try {
      await write();
    } finally {
      final left = _changing[path];
      if (left != null && left.remove(mark) && left.isEmpty) {
        _changing.remove(path);
      }
    }
  }

  /// Récurrences du livre, les actives d'abord, par prochaine échéance. Une
  /// illisible est comptée dans [Loaded.skipped].
  Stream<Loaded<List<Recurrence>>> watch(String ws, String bookId) =>
      _recurrences(ws, bookId).snapshots(includeMetadataChanges: true).map((
        snap,
      ) {
        final list = <Recurrence>[];
        for (final d in snap.docs) {
          try {
            final r = Recurrence.fromMap(
              bookId,
              d.id,
              Map<String, Object?>.from(d.data()),
            );
            list.add(r);
            _noteWaiting(
              _recurrences(ws, bookId).doc(d.id).path,
              r,
              pending: d.metadata.hasPendingWrites,
            );
          } on ArgumentError catch (_) {
            debugPrint('Récurrence illisible ignorée : ${d.id}');
          } on TypeError catch (_) {
            debugPrint('Récurrence illisible ignorée : ${d.id}');
          }
        }
        list.sort(_byDue);
        return Loaded(
          list,
          fromCache: snap.metadata.isFromCache,
          pending: snap.metadata.hasPendingWrites,
          skipped: snap.docs.length - list.length,
        );
      });

  static int _byDue(Recurrence a, Recurrence b) {
    if (a.active != b.active) return a.active ? -1 : 1;
    final byDue = a.nextDueMs.compareTo(b.nextDueMs);
    return byDue != 0
        ? byDue
        : a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }

  /// Crée [r] si son identifiant est vide, au rang 0 et active ; sinon corrige
  /// celle qui est en place. Rend l'identifiant. Ni le rang ni l'état ne passent
  /// par ici.
  ///
  /// [before] : la récurrence d'où part la correction. Seul ce qui en diffère
  /// est écrit ; sans différence, rien.
  ///
  /// [OperationException] si c'est refusé. Hors ligne, le futur attend le
  /// serveur ; [onSent] est appelé dès que l'écriture est remise à Firestore.
  Future<String> save(
    String ws,
    Member by,
    Recurrence r, {
    Recurrence? before,
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, r.bookId, now);
    _checkValues(r);
    if (before != null &&
        before.nextIndex > 0 &&
        (r.startMs != before.startMs || r.frequency != before.frequency)) {
      throw const OperationException(
        'Une échéance a déjà été traitée : la date de départ et la fréquence '
        'ne changent plus.',
      );
    }
    final all = _recurrences(ws, r.bookId);
    final ref = r.id.isEmpty ? all.doc() : all.doc(r.id);
    final wanted = <String, Object?>{
      'title': r.title.trim(),
      'kind': r.kind.code,
      'categoryId': r.categoryId,
      'currency': r.currency.code,
      'amountCents': r.amountCents,
      'note': r.note.trim(),
      'frequency': r.frequency.name,
      'startMs': r.startMs,
    };
    final batch = _db.batch();
    if (r.id.isEmpty) {
      batch.set(ref, {
        ...wanted,
        'nextIndex': 0,
        'active': true,
        'rev': 1,
        ..._author(by, now),
      });
    } else {
      final old = before?.toMap() ?? const {};
      final changed = {
        for (final e in wanted.entries)
          if (old[e.key] != e.value) e.key: e.value,
      };
      if (changed.isEmpty) return ref.id;
      batch.update(ref, {...changed, 'rev': r.rev + 1, ..._author(by, now)});
    }
    Future<void> send() =>
        _send(batch, onSent, 'Récurrence refusée : $_changed');
    // Personne d'autre ne peut écrire une récurrence qui n'existe pas encore.
    await (r.id.isEmpty ? send() : _whileChanging(ref.path, send));
    return ref.id;
  }

  /// Suspend ou reprend [r] ; rien si c'est déjà fait. Mêmes erreurs et même
  /// [onSent] que [save].
  Future<void> setActive(
    String ws,
    Member by,
    Recurrence r,
    bool active, {
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, r.bookId, now);
    if (r.active == active) return;
    await _whileChanging(
      _recurrences(ws, r.bookId).doc(r.id).path,
      () => _change(ws, by, r, {'active': active}, now, onSent),
    );
  }

  /// Passe la prochaine échéance de [r], suspendue ou non : elle ne sera pas
  /// enregistrée, la caisse ne bouge pas. Mêmes erreurs et même [onSent] que
  /// [save].
  ///
  /// L'écriture est remise à Firestore avant de rendre la main : plusieurs
  /// appels de suite partent dans l'ordre, sans attendre le serveur.
  Future<void> skip(
    String ws,
    Member by,
    Recurrence r, {
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, r.bookId, now);
    await _change(ws, by, r, {'nextIndex': r.nextIndex + 1}, now, onSent);
  }

  /// Supprime [r] ; ses opérations restent. Mêmes erreurs et même [onSent] que
  /// [save].
  Future<void> delete(
    String ws,
    Member by,
    Recurrence r, {
    void Function()? onSent,
  }) async {
    _checkPlanner(by, r.bookId, _now());
    final batch = _db.batch()..delete(_recurrences(ws, r.bookId).doc(r.id));
    await _send(batch, onSent, 'Suppression refusée : $_changed');
  }

  /// Enregistre dans [book] la prochaine échéance de [r], et fait avancer son
  /// rang, dans un seul lot. L'opération est datée de [date] ; [amountCents] ne
  /// change pas le montant habituel.
  ///
  /// Son identifiant est calculé : validée aussi ailleurs, elle n'est
  /// enregistrée qu'une fois, et ce n'est pas une erreur. Le résultat le dit.
  ///
  /// Refusée tant que [awaitsServer].
  ///
  /// Lève [OperationException] si elle n'est pas enregistrée : la récurrence a pu
  /// changer entre-temps, et l'échéance reste alors à valider de nouveau.
  /// [OperationUnconfirmedException] si on ne le sait pas. [onSent] est appelé
  /// quand elle est en file et remise à Firestore.
  Future<OccurrenceOutcome> validate(
    String ws,
    Member by,
    Recurrence r, {
    required Book book,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, r.bookId, now);
    if (book.id != r.bookId) {
      throw const OperationException('Cette récurrence est d\'un autre livre.');
    }
    if (book.archived) {
      throw const OperationException(
        'Ce livre est archivé : on ne peut plus y enregistrer d\'opération.',
      );
    }
    if (!r.active) {
      throw const OperationException(
        'Cette récurrence est suspendue : reprenez-la d\'abord.',
      );
    }
    if (awaitsServer(ws, r)) {
      throw const OperationException(
        'Votre dernière modification de cette récurrence n\'est pas encore '
        'confirmée par le serveur : validez l\'échéance une fois connecté.',
      );
    }
    final today = dayStart(now.toLocal()).millisecondsSinceEpoch;
    if (dueIndexes(r, today, max: 1).isEmpty) {
      throw const OperationException('Aucune échéance n\'est à valider.');
    }
    final op = Operation(
      id: occurrenceOpId(r.id, r.nextIndex),
      bookId: r.bookId,
      kind: r.kind,
      title: r.title,
      currency: r.currency,
      amountCents: amountCents,
      rateX100: rateX100,
      date: dayStart(date),
      categoryId: r.categoryId,
      note: occurrenceNote(r.note, r.nextDueMs),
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
    final ref = _book(ws, r.bookId).collection('operations').doc(op.id);
    // Deux envois de la même échéance partageraient leur place dans la file.
    if (!_sending.add(ref.path)) {
      throw const OperationException(
        'Cette échéance est déjà en cours d\'envoi.',
      );
    }
    final batch = _db.batch()
      ..set(ref, op.toMap())
      ..update(_book(ws, r.bookId), {
        OperationRepository.balanceKey(op.currency): FieldValue.increment(
          op.effectCents(op.currency),
        ),
        'lastOpId': op.id,
      })
      ..update(_recurrences(ws, r.bookId).doc(r.id), {
        'nextIndex': r.nextIndex + 1,
        'rev': r.rev + 1,
        ..._author(by, now),
      });
    var outcome = OccurrenceOutcome.recorded;
    try {
      await _pending.track(
        _operations.commitCreation(
          batch,
          ws,
          op,
          book.name,
          details: 'Échéance du ${formatDay(dateFromMs(r.nextDueMs)!)}',
          onSent: onSent,
          exists: () async {
            final found = await _onServer(
              ref,
              byUid: op.createdByUid,
              createdAtMs: dateToMs(op.createdAt)!,
            );
            if (found != null) outcome = found.$1;
            return found != null;
          },
        ),
      );
    } on FirebaseException catch (e) {
      if (!_refusals.contains(e.code)) rethrow;
      throw const OperationException(
        'Échéance refusée : $_changed Si elle est encore à traiter, validez-la '
        'de nouveau.',
      );
    } finally {
      _sending.remove(ref.path);
    }
    return outcome;
  }

  /// Pour [Outbox.reconcile] : ce que le serveur a sous l'identifiant de
  /// l'échéance [e], jamais d'après le cache. Lève une erreur si l'on ne peut pas
  /// savoir.
  Future<OccurrenceFound> findOccurrence(String ws, OutboxEntry e) async {
    final found = await _onServer(
      _book(ws, e.bookId).collection('operations').doc(e.opId),
      byUid: e.byUid,
      createdAtMs: e.firedAtMs,
    );
    if (found == null) return (exists: false, notice: null);
    final (outcome, data) = found;
    final said = outcome.message;
    if (said == null) return (exists: true, notice: null);
    // Le montant de cette personne est dans le libellé de l'entrée.
    final cents = data['amountCents'];
    final amount = cents is int
        ? switch (data['currency']) {
            'USD' => formatMoney(cents, Currency.usd),
            'CDF' => formatMoney(cents, Currency.cdf),
            _ => null,
          }
        : null;
    final name = data['createdByName'];
    return (
      exists: true,
      notice: [
        said,
        if (amount != null)
          'Celle du livre : $amount${name is String ? ', par $name' : ''}.',
        'La vôtre ne compte pas : si vous avez aussi payé, prévenez un '
            'responsable.',
      ].join(' '),
    );
  }

  /// L'opération [ref] sur le serveur, jamais d'après le cache ; `null` s'il n'a
  /// rien. Seuls l'auteur et l'heure disent si c'est l'envoi attendu, dont la
  /// confirmation s'est perdue, ou une autre validation.
  static Future<(OccurrenceOutcome, Map<String, dynamic>)?> _onServer(
    DocumentReference<Map<String, dynamic>> ref, {
    required String byUid,
    required int createdAtMs,
  }) async {
    final snap = await ref.get(const GetOptions(source: Source.server));
    if (snap.metadata.hasPendingWrites) {
      throw StateError('Opération pas encore confirmée : ${ref.id}');
    }
    final data = snap.data();
    if (data == null) return null;
    final outcome =
        data['createdByUid'] == byUid && data['createdAt'] == createdAtMs
        ? OccurrenceOutcome.recorded
        : data['status'] == OpStatus.deleted.name
        ? OccurrenceOutcome.alreadyDeleted
        : OccurrenceOutcome.alreadyRecorded;
    return (outcome, data);
  }

  // --------------------------------------------------------------- Communs

  static Map<String, Object?> _author(Member by, DateTime now) => {
    'updatedByUid': by.uid,
    'updatedByName': by.displayName,
    'updatedAt': now.millisecondsSinceEpoch,
  };

  Future<void> _change(
    String ws,
    Member by,
    Recurrence r,
    Map<String, Object?> changes,
    DateTime now,
    void Function()? onSent,
  ) {
    final batch = _db.batch()
      ..update(_recurrences(ws, r.bookId).doc(r.id), {
        ...changes,
        'rev': r.rev + 1,
        ..._author(by, now),
      });
    return _send(batch, onSent, 'Changement refusé : $_changed');
  }

  /// Un refus devient [refused], qui en dit les causes possibles.
  Future<void> _send(
    WriteBatch batch,
    void Function()? onSent,
    String refused,
  ) async {
    final sent = _pending.track(batch.commit());
    onSent?.call();
    try {
      await sent;
    } on FirebaseException catch (e) {
      if (!_refusals.contains(e.code)) rethrow;
      throw OperationException(refused);
    }
  }

  /// `not-found` : la récurrence a été supprimée par un collègue.
  static const _refusals = {'permission-denied', 'not-found'};

  static const _changed =
      'la récurrence a changé entre-temps, le livre a été archivé, ou vos '
      'droits ont changé. Vérifiez aussi la date et l\'heure de cet appareil.';

  static void _checkPlanner(Member by, String bookId, DateTime now) {
    if (!by.can(Permission.manageBudgets, now)) {
      throw const OperationException(
        'Les récurrences sont tenues par le Directeur et le Chargé des '
        'finances.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
  }

  /// Borne (exclue) des dates acceptées par les règles : 1er janvier 2100 UTC.
  static const int _maxDateMs = 4102444800000;

  /// Mêmes bornes que `isRecurrenceShape` dans les règles.
  static void _checkValues(Recurrence r) {
    if (r.kind == OpKind.change) {
      throw const OperationException(
        'Une récurrence est une entrée ou une sortie.',
      );
    }
    final title = r.title.trim();
    if (title.isEmpty) {
      throw const OperationException('Le titre est obligatoire.');
    }
    if (title.length > maxRecurrenceTitleLength) {
      throw const OperationException(
        'Le titre ne peut pas dépasser $maxRecurrenceTitleLength caractères.',
      );
    }
    if (r.note.trim().length > maxRecurrenceNoteLength) {
      throw const OperationException(
        'La note ne peut pas dépasser $maxRecurrenceNoteLength caractères.',
      );
    }
    if (r.amountCents < 1) {
      throw const OperationException('Le montant doit être supérieur à zéro.');
    }
    if (r.amountCents > maxAmountCents) {
      throw const OperationException('Le montant dépasse le maximum autorisé.');
    }
    if (!categories.any((c) => c.id == r.categoryId)) {
      throw const OperationException('Choisissez une catégorie de la liste.');
    }
    if (r.startMs < 1 ||
        r.startMs >= _maxDateMs ||
        r.startMs % Duration.millisecondsPerDay != 0) {
      throw const OperationException(
        'La date de départ doit être comprise entre 1970 et 2099.',
      );
    }
  }
}
