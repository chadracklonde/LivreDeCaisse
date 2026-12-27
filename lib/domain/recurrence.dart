import 'categories.dart';
import 'money.dart';
import 'month_labels.dart';
import 'operation.dart';
import 'strict_reader.dart';
import 'truncate.dart';

/// Longueurs maximales du titre et de la note (celles d'une opération).
const int maxRecurrenceTitleLength = 120, maxRecurrenceNoteLength = 500;

/// Rythme d'une récurrence (son nom dans les documents).
enum Frequency {
  weekly('Chaque semaine'),
  monthly('Chaque mois'),
  quarterly('Chaque trimestre');

  const Frequency(this.label);

  final String label;
}

/// Entrée ou sortie régulière d'un livre (`books/{b}/recurrences/{id}`). Rien
/// ne s'enregistre tout seul : chaque échéance se valide ou se passe, dans
/// l'ordre.
class Recurrence {
  const Recurrence({
    required this.id,
    required this.bookId,
    required this.title,
    required this.kind,
    required this.categoryId,
    required this.currency,
    required this.amountCents,
    required this.note,
    required this.frequency,
    required this.startMs,
    required this.nextIndex,
    required this.active,
    required this.updatedByUid,
    required this.updatedByName,
    required this.updatedAt,
    required this.rev,
  });

  final String id, bookId, title, categoryId, note;

  /// Entrée ou sortie, jamais un change.
  final OpKind kind;
  final Currency currency;
  final int amountCents;
  final Frequency frequency;

  /// Première échéance : jour du calendrier à minuit UTC, en millisecondes. Ne
  /// jamais lui appliquer `toLocal()`.
  final int startMs;

  /// Rang de la prochaine échéance à traiter, la première étant 0. Il ne recule
  /// jamais.
  final int nextIndex;

  /// Fausse : suspendue, plus rien n'est à valider.
  final bool active;

  /// Dernier auteur, et l'heure de son appareil en millisecondes : une
  /// récurrence n'écrit pas au journal.
  final String updatedByUid, updatedByName;
  final int updatedAt;
  final int rev;

  /// Jour de la prochaine échéance à traiter, même suspendue.
  int get nextDueMs => occurrenceMs(startMs, frequency, nextIndex);

  /// La même, avec un autre rang, état ou révision ; sert à suivre plusieurs écritures
  /// de suite sans attendre le serveur.
  Recurrence copyWith({int? nextIndex, bool? active, int? rev}) => Recurrence(
    id: id,
    bookId: bookId,
    title: title,
    kind: kind,
    categoryId: categoryId,
    currency: currency,
    amountCents: amountCents,
    note: note,
    frequency: frequency,
    startMs: startMs,
    nextIndex: nextIndex ?? this.nextIndex,
    active: active ?? this.active,
    updatedByUid: updatedByUid,
    updatedByName: updatedByName,
    updatedAt: updatedAt,
    rev: rev ?? this.rev,
  );

  /// Document Firestore (sans `id` ni `bookId`, portés par le chemin).
  Map<String, Object?> toMap() => {
    'title': title,
    'kind': kind.code,
    'categoryId': categoryId,
    'currency': currency.code,
    'amountCents': amountCents,
    'note': note,
    'frequency': frequency.name,
    'startMs': startMs,
    'nextIndex': nextIndex,
    'active': active,
    'updatedByUid': updatedByUid,
    'updatedByName': updatedByName,
    'updatedAt': updatedAt,
    'rev': rev,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Recurrence.fromMap(
    String bookId,
    String id,
    Map<String, Object?> map,
  ) {
    final r = StrictReader(map, 'récurrence');
    final recurrence = Recurrence(
      id: id,
      bookId: bookId,
      title: r.read('title'),
      kind: OpKind.fromCode(r.read('kind')),
      categoryId: categoryById(r.read('categoryId')).id,
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      note: r.read('note'),
      frequency: Frequency.values.byName(r.read('frequency')),
      startMs: r.read('startMs'),
      nextIndex: r.read('nextIndex'),
      active: r.read('active'),
      updatedByUid: r.read('updatedByUid'),
      updatedByName: r.read('updatedByName'),
      updatedAt: r.read('updatedAt'),
      rev: r.read('rev'),
    );
    r.done();
    if (recurrence.kind == OpKind.change) {
      throw ArgumentError.value(map['kind'], 'kind', 'récurrence');
    }
    if (recurrence.nextIndex < 0) {
      throw ArgumentError.value(
        recurrence.nextIndex,
        'nextIndex',
        'récurrence',
      );
    }
    return recurrence;
  }
}

/// Jour de l'échéance de rang [index]. Compté depuis le départ, jamais depuis
/// l'échéance d'avant : le 31 donne le 28 février, puis le 31 mars.
int occurrenceMs(int startMs, Frequency f, int index) => switch (f) {
  Frequency.weekly => startMs + index * 7 * Duration.millisecondsPerDay,
  Frequency.monthly => addMonthsUtc(startMs, index),
  Frequency.quarterly => addMonthsUtc(startMs, 3 * index),
};

/// Nombre d'échéances au-delà duquel [dueIndexes] ne compte plus.
const int maxDueIndexes = 24;

/// Rangs à traiter au jour [todayMs] (minuit UTC, compris), du plus ancien au
/// plus récent, [max] au plus. Vide si [r] est suspendue.
List<int> dueIndexes(Recurrence r, int todayMs, {int max = maxDueIndexes}) => [
  if (r.active)
    for (
      var i = r.nextIndex;
      i < r.nextIndex + max &&
          occurrenceMs(r.startMs, r.frequency, i) <= todayMs;
      i++
    )
      i,
];

/// Note de l'opération d'une échéance : celle de la récurrence, raccourcie s'il
/// le faut, puis `Échéance du 31/01/2027`.
String occurrenceNote(String note, int dueMs) {
  final day = DateTime.fromMillisecondsSinceEpoch(dueMs, isUtc: true);
  final end = 'Échéance du ${formatDay(day)}';
  final text = note.trim();
  if (text.isEmpty) return end;
  final room = maxRecurrenceNoteLength - end.length - 1;
  final head = text.length <= room
      ? text
      : '${truncate(text, room - 1).trimRight()}…';
  return '$head\n$end';
}

/// Début des identifiants d'opération d'une échéance ; aucun autre n'en a un
/// pareil (ceux de Firestore n'ont pas de `_`).
const String occurrenceIdPrefix = 'rec_';

/// Identifiant de l'opération d'une échéance : le même sur tous les appareils,
/// donc une échéance ne s'enregistre pas deux fois.
String occurrenceOpId(String recurrenceId, int index) =>
    '$occurrenceIdPrefix${recurrenceId}_$index';
