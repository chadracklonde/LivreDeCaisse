import 'dart:math';

import 'book.dart';
import 'money.dart';
import 'strict_reader.dart';

/// Longueur maximale du nom d'un objectif (celle des règles).
const int maxGoalNameLength = 80;

/// Objectif d'épargne d'un livre (`books/{b}/goals/{id}`). Mettre de côté ne
/// bouge pas la caisse : c'est réserver une part de son solde.
class Goal {
  const Goal({
    required this.id,
    required this.bookId,
    required this.name,
    required this.currency,
    required this.targetCents,
    required this.dueMs,
    required this.archived,
    required this.updatedByUid,
    required this.updatedByName,
    required this.updatedAt,
  });

  final String id, bookId, name;

  /// Figée à la création : les apports sont dans cette devise.
  final Currency currency;
  final int targetCents;

  /// Jour du calendrier à minuit UTC, en millisecondes ; `null` sans échéance.
  /// Ne jamais lui appliquer `toLocal()`.
  final int? dueMs;

  /// Un objectif archivé ne réserve plus rien, et ne reçoit plus d'apport.
  final bool archived;

  /// Dernier auteur, et l'heure de son appareil en millisecondes : un objectif
  /// n'écrit pas au journal.
  final String updatedByUid, updatedByName;
  final int updatedAt;

  /// Document Firestore (sans `id` ni `bookId`, portés par le chemin).
  Map<String, Object?> toMap() => {
    'name': name,
    'currency': currency.code,
    'targetCents': targetCents,
    'dueMs': dueMs,
    'archived': archived,
    'updatedByUid': updatedByUid,
    'updatedByName': updatedByName,
    'updatedAt': updatedAt,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Goal.fromMap(String bookId, String id, Map<String, Object?> map) {
    final r = StrictReader(map, 'objectif');
    final goal = Goal(
      id: id,
      bookId: bookId,
      name: r.read('name'),
      currency: Currency.fromCode(r.read('currency')),
      targetCents: r.read('targetCents'),
      dueMs: r.read('dueMs'),
      archived: r.read('archived'),
      updatedByUid: r.read('updatedByUid'),
      updatedByName: r.read('updatedByName'),
      updatedAt: r.read('updatedAt'),
    );
    r.done();
    // Le pourcentage divise par la cible.
    if (goal.targetCents < 1) {
      throw ArgumentError.value(goal.targetCents, 'targetCents', 'objectif');
    }
    return goal;
  }
}

/// Apport ([amountCents] positif) ou retrait (négatif), dans la devise de
/// l'objectif (`books/{b}/goalMoves/{id}`). Il ne se corrige pas : un mouvement
/// inverse l'annule.
class GoalMove {
  const GoalMove({
    required this.id,
    required this.goalId,
    required this.amountCents,
    required this.byUid,
    required this.byName,
    required this.at,
  });

  final String id, goalId, byUid, byName;
  final int amountCents;

  /// Heure de saisie de l'appareil, en millisecondes.
  final int at;

  /// Document Firestore (sans [id], porté par le chemin).
  Map<String, Object?> toMap() => {
    'goalId': goalId,
    'amountCents': amountCents,
    'byUid': byUid,
    'byName': byName,
    'at': at,
  };

  /// Lecture stricte, comme [Goal.fromMap].
  factory GoalMove.fromMap(String id, Map<String, Object?> map) {
    final r = StrictReader(map, 'mouvement d\'objectif');
    final move = GoalMove(
      id: id,
      goalId: r.read('goalId'),
      amountCents: r.read('amountCents'),
      byUid: r.read('byUid'),
      byName: r.read('byName'),
      at: r.read('at'),
    );
    r.done();
    return move;
  }
}

/// Où en est un objectif, d'après ses mouvements.
class GoalState {
  const GoalState({
    required this.savedCents,
    required this.leftCents,
    required this.percent,
    required this.reached,
    required this.complete,
  });

  /// Apports moins retraits. Négatif si deux appareils hors ligne ont retiré
  /// chacun de leur côté : une règle ne peut pas additionner les mouvements.
  final int savedCents;

  /// Ce qui manque pour la cible ; jamais négatif.
  final int leftCents;

  /// Arrondi vers zéro : 99,99 % n'affiche pas 100. Peut dépasser 100.
  final int percent;

  /// Cible atteinte ; toujours faux si [complete] est faux.
  final bool reached;

  /// Faux tant que le serveur n'a pas confirmé tous les mouvements, ou si l'un
  /// d'eux est illisible : le montant est alors à confirmer.
  final bool complete;
}

/// Un objectif et où il en est.
typedef GoalView = ({Goal goal, GoalState state});

/// État de [g]. [moves] peut contenir ceux d'autres objectifs, ignorés ;
/// [complete] : tous ceux de [g] y sont, confirmés.
GoalState goalStateOf(Goal g, List<GoalMove> moves, {required bool complete}) {
  final saved = moves
      .where((m) => m.goalId == g.id)
      .fold(0, (sum, m) => sum + m.amountCents);
  return GoalState(
    savedCents: saved,
    leftCents: max(0, g.targetCents - saved),
    percent: saved * 100 ~/ g.targetCents,
    reached: complete && saved >= g.targetCents,
    complete: complete,
  );
}

/// Ce que les objectifs en cours réservent en [c]. Un objectif trop retiré ne
/// réserve rien, et ne rend pas disponible plus que le solde.
int asideCents(Currency c, Iterable<GoalView> goals) => goals
    .where((v) => !v.goal.archived && v.goal.currency == c)
    .fold(0, (sum, v) => sum + max(0, v.state.savedCents));

/// Solde de [b] en [c], moins ce qui est mis de côté. Négatif si l'on a mis de
/// côté plus que le solde.
int availableCents(Book b, Currency c, Iterable<GoalView> goals) =>
    b.balanceIn(c) - asideCents(c, goals);

/// En cours d'abord, par échéance (sans échéance en dernier) puis par nom ; les
/// archivés ensuite.
int compareGoals(Goal a, Goal b) {
  if (a.archived != b.archived) return a.archived ? 1 : -1;
  final da = a.dueMs, db = b.dueMs;
  if (da != db) {
    if (da == null) return 1;
    if (db == null) return -1;
    return da.compareTo(db);
  }
  final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
  return byName != 0 ? byName : a.id.compareTo(b.id);
}
