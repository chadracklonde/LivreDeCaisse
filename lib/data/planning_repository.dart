import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/budget.dart';
import '../domain/categories.dart';
import '../domain/goal.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/month_labels.dart' show monthNames;
import '../domain/permission.dart';
import '../domain/role.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';

/// Ce qui est prévu dans un livre, sans effet sur son solde : budgets
/// (`books/{b}/budgets`), objectifs d'épargne (`books/{b}/goals`) et leurs
/// apports et retraits (`books/{b}/goalMoves`). Rien n'est écrit au journal :
/// chaque document porte son dernier auteur.
class PlanningRepository {
  PlanningRepository(this._db, this._pending, {this._now = DateTime.now});

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final DateTime Function() _now;

  CollectionReference<Map<String, dynamic>> _in(
    String ws,
    String bookId,
    String name,
  ) => _db
      .collection('workspaces')
      .doc(ws)
      .collection('books')
      .doc(bookId)
      .collection(name);

  CollectionReference<Map<String, dynamic>> _budgets(
    String ws,
    String bookId,
  ) => _in(ws, bookId, 'budgets');

  CollectionReference<Map<String, dynamic>> _goals(String ws, String bookId) =>
      _in(ws, bookId, 'goals');

  CollectionReference<Map<String, dynamic>> _moves(String ws, String bookId) =>
      _in(ws, bookId, 'goalMoves');

  Query<Map<String, dynamic>> _month(
    String ws,
    String bookId,
    int year,
    int month,
  ) => _budgets(
    ws,
    bookId,
  ).where('year', isEqualTo: year).where('month', isEqualTo: month);

  /// Budgets du mois, dans l'ordre des catégories puis des devises. Un budget
  /// illisible est compté dans [Loaded.skipped].
  Stream<Loaded<List<Budget>>> watchBudgets(
    String ws,
    String bookId,
    int year,
    int month,
  ) => _month(ws, bookId, year, month)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final list = _readable(bookId, snap)..sort(_byCategory);
        return Loaded(
          list,
          fromCache:
              snap.metadata.isFromCache || snap.metadata.hasPendingWrites,
          skipped: snap.docs.length - list.length,
        );
      });

  /// Comme [watchBudgets], lus une fois. Sans réponse du serveur, le cache
  /// répond, avec [Loaded.fromCache] ; un refus ressort.
  Future<Loaded<List<Budget>>> readBudgets(
    String ws,
    String bookId,
    int year,
    int month,
  ) async {
    final (:snap, :confirmed) = await readOnce(_month(ws, bookId, year, month));
    final list = _readable(bookId, snap)..sort(_byCategory);
    return Loaded(
      list,
      fromCache: !confirmed,
      skipped: snap.docs.length - list.length,
    );
  }

  static int _byCategory(Budget a, Budget b) {
    int rank(Budget x) => categories.indexWhere((c) => c.id == x.categoryId);
    final byCategory = rank(a).compareTo(rank(b));
    return byCategory != 0
        ? byCategory
        : a.currency.index.compareTo(b.currency.index);
  }

  static List<Budget> _readable(
    String bookId,
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    return _parsed(snap, 'Budget', (_, data) => Budget.fromMap(bookId, data));
  }

  /// Documents de [snap] lus par [read] ; un illisible est laissé de côté.
  static List<T> _parsed<T>(
    QuerySnapshot<Map<String, dynamic>> snap,
    String what,
    T Function(String id, Map<String, Object?> data) read,
  ) {
    final list = <T>[];
    for (final d in snap.docs) {
      try {
        list.add(read(d.id, Map<String, Object?>.from(d.data())));
      } on ArgumentError catch (_) {
        debugPrint('$what : document illisible ignoré : ${d.id}');
      } on TypeError catch (_) {
        debugPrint('$what : document illisible ignoré : ${d.id}');
      }
    }
    return list;
  }

  /// Fixe [b], et remplace celui du même livre, mois, catégorie et devise s'il
  /// existe. L'auteur et l'heure viennent d'ici.
  ///
  /// [OperationException] si c'est refusé. Hors ligne, le futur attend le
  /// serveur ; [onSent] est appelé dès que l'écriture est remise à Firestore.
  Future<void> saveBudget(
    String ws,
    Member by,
    Budget b, {
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, b.bookId, now);
    _check(b);
    final batch = _db.batch()
      ..set(_budgets(ws, b.bookId).doc(b.id), _signed(b, by, now).toMap());
    await _send(batch, onSent, 'Budget refusé : $_refused');
  }

  /// Supprime [b]. Mêmes erreurs et même [onSent] que [saveBudget].
  Future<void> deleteBudget(
    String ws,
    Member by,
    Budget b, {
    void Function()? onSent,
  }) async {
    _checkPlanner(by, b.bookId, _now());
    final batch = _db.batch()..delete(_budgets(ws, b.bookId).doc(b.id));
    await _send(batch, onSent, 'Suppression refusée : $_refused');
  }

  /// Recopie dans ce mois les budgets du mois d'avant qui y manquent, et rend
  /// leur nombre. Un budget déjà fixé n'est jamais écrasé : c'est le serveur qui
  /// dit ce qui existe, donc il faut une connexion.
  ///
  /// Un envoi par budget : ensemble, ils dépasseraient les lectures permises aux
  /// règles pour un lot. Coupée en route, la reprise peut être relancée. Un
  /// budget illisible le mois d'avant est dit par une [OperationException], une
  /// fois les autres repris.
  Future<int> copyPreviousMonth(
    String ws,
    Member by,
    String bookId,
    int year,
    int month,
  ) async {
    final now = _now();
    _checkPlanner(by, bookId, now);
    final from = DateTime.utc(year, month - 1);
    final List<QuerySnapshot<Map<String, dynamic>>> snaps;
    try {
      snaps = await Future.wait([
        for (final (y, m) in [(from.year, from.month), (year, month)])
          _month(ws, bookId, y, m)
              .get(const GetOptions(source: Source.server))
              .timeout(serverReadLimit),
      ]);
    } catch (e) {
      throw _copyFailure(e, 0, 0);
    }
    final taken = {for (final d in snaps[1].docs) d.id};
    final previous = _readable(bookId, snaps[0]);
    final missing = [
      for (final b in previous) _signed(b, by, now, year: year, month: month),
    ]..removeWhere((b) => taken.contains(b.id));
    missing.forEach(_check);

    var copied = 0;
    Object? failure;
    await _pending.track(
      Future.wait([
        for (final b in missing)
          _createIfAbsent(_budgets(ws, bookId).doc(b.id), b).then(
            (created) => copied += created ? 1 : 0,
            onError: (Object e) {
              failure ??= e;
              return 0;
            },
          ),
      ]),
    );
    if (failure case final e?) throw _copyFailure(e, copied, missing.length);
    final unreadable = snaps[0].docs.length - previous.length;
    if (unreadable > 0) {
      final one = unreadable == 1;
      throw OperationException(
        '$unreadable ${one ? 'budget illisible' : 'budgets illisibles'} en '
        '${monthNames[from.month - 1]} ${from.year} : '
        'pas repris.${_done(copied, missing.length)}',
      );
    }
    return copied;
  }

  /// Faux si le budget existe déjà, même créé à l'instant par un collègue.
  Future<bool> _createIfAbsent(
    DocumentReference<Map<String, dynamic>> ref,
    Budget b,
  ) => _db.runTransaction<bool>((tx) async {
    if ((await tx.get(ref)).exists) return false;
    tx.set(ref, b.toMap());
    return true;
  }, timeout: serverReadLimit);

  static String _done(int copied, int wanted) => copied == 0
      ? ''
      : ' $copied ${copied == 1 ? 'budget repris' : 'budgets repris'} sur '
            '$wanted.';

  static Object _copyFailure(Object error, int copied, int wanted) {
    final done = _done(copied, wanted);
    if (error is FirebaseException && error.code == 'permission-denied') {
      return OperationException('Reprise refusée : $_refused$done');
    }
    return isServerUnreachable(error)
        ? OperationException(
            'Reprendre le mois précédent demande une connexion.$done '
            'Recommencez au retour du réseau : rien n\'est écrasé.',
          )
        : OperationException(
            'La reprise n\'a pas abouti.$done Recommencez : rien n\'est '
            'écrasé.',
          );
  }

  // -------------------------------------------------------------- Objectifs

  /// Objectifs du livre, archivés compris, dans l'ordre de [compareGoals], avec
  /// leur état. Un objectif illisible est compté dans [Loaded.skipped].
  ///
  /// La liste arrive avant ses mouvements : les états sont alors incomplets. Ils
  /// le restent tant que les mouvements viennent du cache, qu'un envoi attend, ou
  /// que l'un d'eux est illisible. Si l'une des deux lectures échoue, l'erreur
  /// ressort et plus rien ne suit : il faut écouter de nouveau.
  Stream<Loaded<List<GoalView>>> watchGoals(
    String ws,
    String bookId,
  ) => Stream.multi((out) {
    QuerySnapshot<Map<String, dynamic>>? goals, moves;
    final subs = <StreamSubscription<Object?>>[];

    Future<void> cancel() => Future.wait([for (final s in subs) s.cancel()]);

    void emit() {
      final g = goals, m = moves;
      if (g == null) return;
      final list = _parsed(
        g,
        'Objectif',
        (id, data) => Goal.fromMap(bookId, id, data),
      )..sort(compareGoals);
      final known = m == null
          ? const <GoalMove>[]
          : _parsed(m, 'Mouvement d\'objectif', GoalMove.fromMap);
      final complete =
          m != null &&
          !m.metadata.isFromCache &&
          !m.metadata.hasPendingWrites &&
          known.length == m.docs.length;
      out.add(
        Loaded(
          [
            for (final goal in list)
              (goal: goal, state: goalStateOf(goal, known, complete: complete)),
          ],
          fromCache: g.metadata.isFromCache,
          pending: g.metadata.hasPendingWrites,
          skipped: g.docs.length - list.length,
        ),
      );
    }

    void fail(Object error, StackTrace stack) {
      unawaited(cancel());
      out.addError(error, stack);
    }

    // Tous les mouvements du livre : une seule requête, sans index composé.
    subs
      ..add(
        _goals(ws, bookId).snapshots(includeMetadataChanges: true).listen((s) {
          goals = s;
          emit();
        }, onError: fail),
      )
      ..add(
        _moves(ws, bookId).snapshots(includeMetadataChanges: true).listen((s) {
          moves = s;
          emit();
        }, onError: fail),
      );
    out.onCancel = cancel;
  });

  /// Crée [g] si son identifiant est vide, sinon corrige celui qui est en place
  /// (archiver et rouvrir compris). Rend l'identifiant. La devise d'un objectif
  /// en place ne change pas : les règles le refusent.
  ///
  /// [before] : l'objectif d'où part la correction. Seul ce qui en diffère est
  /// écrit, donc le changement d'un collègue sur un autre champ reste ; sans
  /// différence, rien n'est écrit. Sans [before], tout est remplacé.
  ///
  /// Mêmes erreurs et même [onSent] que [saveBudget].
  Future<String> saveGoal(
    String ws,
    Member by,
    Goal g, {
    Goal? before,
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, g.bookId, now, 'Les objectifs');
    final signed = Goal(
      id: g.id,
      bookId: g.bookId,
      name: g.name.trim(),
      currency: g.currency,
      targetCents: g.targetCents,
      dueMs: g.dueMs,
      archived: g.archived,
      updatedByUid: by.uid,
      updatedByName: by.displayName,
      updatedAt: now.millisecondsSinceEpoch,
    );
    _checkGoal(signed);
    final goals = _goals(ws, g.bookId);
    final ref = g.id.isEmpty ? goals.doc() : goals.doc(g.id);
    final batch = _db.batch();
    if (before == null) {
      batch.set(ref, signed.toMap());
    } else {
      final map = signed.toMap(), old = before.toMap();
      const author = {'updatedByUid', 'updatedByName', 'updatedAt'};
      final changed = {
        for (final e in map.entries)
          if (!author.contains(e.key) && old[e.key] != e.value) e.key: e.value,
      };
      if (changed.isEmpty) return ref.id;
      batch.update(ref, {...changed, for (final key in author) key: map[key]});
    }
    await _send(batch, onSent, 'Objectif refusé : $_refused');
    return ref.id;
  }

  /// Met [amountCents] de côté pour [g], ou le retire s'il est négatif. La
  /// caisse ne bouge pas.
  ///
  /// Un retrait ne dépasse pas ce que cet appareil sait mis de côté ; les règles
  /// ne peuvent pas le vérifier. Mêmes erreurs et même [onSent] que
  /// [saveBudget].
  Future<void> moveGoal(
    String ws,
    Member by,
    Goal g,
    int amountCents, {
    void Function()? onSent,
  }) async {
    final now = _now();
    _checkPlanner(by, g.bookId, now, 'Les objectifs');
    if (g.archived) {
      throw const OperationException(
        'Cet objectif est archivé : rouvrez-le d\'abord.',
      );
    }
    _checkAmount(amountCents.abs());
    final moves = _moves(ws, g.bookId);
    if (amountCents < 0) {
      // Dans le cache, donc avec les mouvements pas encore envoyés.
      final snap = await moves
          .where('goalId', isEqualTo: g.id)
          .get(const GetOptions(source: Source.cache));
      final saved = goalStateOf(
        g,
        _parsed(snap, 'Mouvement d\'objectif', GoalMove.fromMap),
        complete: false,
      ).savedCents;
      if (saved + amountCents < 0) {
        throw OperationException(
          'D\'après cet appareil, il n\'y a que '
          '${formatMoney(saved, g.currency)} mis de côté.',
        );
      }
    }
    final ref = moves.doc();
    final move = GoalMove(
      id: ref.id,
      goalId: g.id,
      amountCents: amountCents,
      byUid: by.uid,
      byName: by.displayName,
      at: now.millisecondsSinceEpoch,
    );
    await _send(
      _db.batch()..set(ref, move.toMap()),
      onSent,
      '${amountCents > 0 ? 'Apport' : 'Retrait'} refusé : le livre ou '
      'l\'objectif a été archivé, ou vos droits ont changé. Vérifiez aussi la '
      'date et l\'heure de cet appareil.',
    );
  }

  /// Mêmes bornes que `isGoalShape` dans les règles.
  static void _checkGoal(Goal g) {
    if (g.name.isEmpty) {
      throw const OperationException('Donnez un nom à l\'objectif.');
    }
    if (g.name.length > maxGoalNameLength) {
      throw const OperationException(
        'Le nom ne peut pas dépasser $maxGoalNameLength caractères.',
      );
    }
    _checkAmount(g.targetCents);
    final due = g.dueMs;
    if (due != null &&
        (due < 1 ||
            due >= _maxDateMs ||
            due % Duration.millisecondsPerDay != 0)) {
      throw const OperationException(
        'La date d\'échéance doit être comprise entre 1970 et 2099.',
      );
    }
  }

  /// Borne (exclue) des dates acceptées par les règles : 1er janvier 2100 UTC.
  static const int _maxDateMs = 4102444800000;

  static void _checkAmount(int cents) {
    if (cents < 1) {
      throw const OperationException('Le montant doit être supérieur à zéro.');
    }
    if (cents > maxAmountCents) {
      throw const OperationException('Le montant dépasse le maximum autorisé.');
    }
  }

  // --------------------------------------------------------------- Communs

  /// [b] au nom de [by], dans un autre mois s'il est donné.
  static Budget _signed(
    Budget b,
    Member by,
    DateTime now, {
    int? year,
    int? month,
  }) => Budget(
    bookId: b.bookId,
    year: year ?? b.year,
    month: month ?? b.month,
    categoryId: b.categoryId,
    currency: b.currency,
    amountCents: b.amountCents,
    updatedByUid: by.uid,
    updatedByName: by.displayName,
    updatedAt: now.millisecondsSinceEpoch,
  );

  /// Un refus des règles devient [refused], qui en dit les causes possibles.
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
      if (e.code != 'permission-denied') rethrow;
      throw OperationException(refused);
    }
  }

  static const _refused =
      'le livre a été archivé, ou vos droits ont changé. Vérifiez aussi la date '
      'et l\'heure de cet appareil.';

  static void _checkPlanner(
    Member by,
    String bookId,
    DateTime now, [
    String what = 'Les budgets',
  ]) {
    if (!by.can(Permission.manageBudgets, now)) {
      throw OperationException(
        '$what sont tenus par le Directeur et le Chargé des finances.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
  }

  /// Mêmes bornes que `isBudgetShape` dans les règles.
  static void _check(Budget b) {
    _checkAmount(b.amountCents);
    if (b.month < 1 ||
        b.month > 12 ||
        b.year < minBudgetYear ||
        b.year > maxBudgetYear) {
      throw const OperationException(
        'Le mois doit être compris entre $minBudgetYear et $maxBudgetYear.',
      );
    }
    if (!categories.any((c) => c.id == b.categoryId)) {
      throw const OperationException('Choisissez une catégorie.');
    }
  }
}
