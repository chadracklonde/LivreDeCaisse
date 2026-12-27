import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/budget.dart';
import '../domain/categories.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/month_labels.dart' show monthNames;
import '../domain/permission.dart';
import '../domain/role.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'pending_writes.dart';

/// Ce qui est prévu dans un livre, sans effet sur son solde : budgets
/// (`books/{b}/budgets`). Rien n'est écrit au journal : chaque document porte
/// son dernier auteur.
class PlanningRepository {
  PlanningRepository(this._db, this._pending, {this._now = DateTime.now});

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final DateTime Function() _now;

  CollectionReference<Map<String, dynamic>> _budgets(
    String ws,
    String bookId,
  ) => _db
      .collection('workspaces')
      .doc(ws)
      .collection('books')
      .doc(bookId)
      .collection('budgets');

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
    final list = <Budget>[];
    for (final d in snap.docs) {
      try {
        list.add(Budget.fromMap(bookId, Map<String, Object?>.from(d.data())));
      } on ArgumentError catch (_) {
        debugPrint('Budget : document illisible ignoré : ${d.id}');
      } on TypeError catch (_) {
        debugPrint('Budget : document illisible ignoré : ${d.id}');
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

  static void _checkPlanner(Member by, String bookId, DateTime now) {
    if (!by.can(Permission.manageBudgets, now)) {
      throw const OperationException(
        'Les budgets sont tenus par le Directeur et le Chargé des finances.',
      );
    }
    if (by.role != Role.directeur && !by.bookIds.contains(bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }
  }

  /// Mêmes bornes que `isBudgetShape` dans les règles.
  static void _check(Budget b) {
    if (b.amountCents < 1) {
      throw const OperationException('Le montant doit être supérieur à zéro.');
    }
    if (b.amountCents > maxAmountCents) {
      throw const OperationException('Le montant dépasse le maximum autorisé.');
    }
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
