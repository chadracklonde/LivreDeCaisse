import 'debt.dart';
import 'month_labels.dart';
import 'operation.dart';
import 'recurrence.dart';
import 'settlement.dart';

/// Ce dont un rappel parle.
enum ReminderKind {
  invoiceDue,
  invoiceOverdue,
  debtDue,
  recurrenceDue,
  lowBalance,
}

/// Nombre de jours programmés d'avance, et de rappels au plus.
const int reminderDays = 30, maxReminders = 40;

/// Heure des rappels, à l'heure de l'appareil.
const int reminderHour = 8;

/// Un rappel à programmer. [text] se lit sur un écran verrouillé : ni montant,
/// ni nom.
class Reminder {
  const Reminder({
    required this.id,
    required this.kind,
    required this.at,
    required this.text,
  });

  /// De 1 à [maxReminders], dans l'ordre des dates : le même calcul donne les
  /// mêmes. Un nouveau calcul remplace tout.
  final int id;
  final ReminderKind kind;

  /// À l'heure de l'appareil.
  final DateTime at;
  final String text;
}

/// Rappels des [days] prochains jours, du plus proche au plus lointain, [max] au
/// plus ; un seul par genre et par jour. Rien n'est programmé dans le passé.
///
/// Une facture se rappelle le jour de son échéance, le lendemain, puis chaque
/// lundi ; une dette et une récurrence, le jour même ; un solde bas, une fois, au
/// prochain matin. Ce qui est à vérifier (payé ou remboursé dans une autre
/// devise) ou à confirmer n'est pas rappelé, comme dans les alertes.
///
/// [moreInvoices] : d'autres factures n'ont pas été lues ; leur nombre s'écrit
/// alors « Au moins ».
List<Reminder> planReminders({
  required List<Receivable> receivables,
  required List<DebtView> debts,
  required List<Recurrence> recurrences,
  required int lowBooks,
  required DateTime now,
  bool moreInvoices = false,
  int days = reminderDays,
  int max = maxReminders,
}) {
  const dayMs = Duration.millisecondsPerDay;
  final today = localToday(now);
  final last = today + days * dayMs;
  final counts = <(int, ReminderKind), int>{};
  void add(int day, ReminderKind kind, [int n = 1]) =>
      counts.update((day, kind), (c) => c + n, ifAbsent: () => n);

  final invoiceDays = [
    for (final r in receivables)
      if (!r.settlement.mismatched) r.dueMs,
  ];
  for (final due in invoiceDays) {
    add(due, ReminderKind.invoiceDue);
  }
  for (var day = today; day <= last; day += dayMs) {
    final monday =
        DateTime.fromMillisecondsSinceEpoch(day, isUtc: true).weekday ==
        DateTime.monday;
    if (!monday && !invoiceDays.contains(day - dayMs)) continue;
    final late = invoiceDays.where((due) => due < day).length;
    if (late > 0) add(day, ReminderKind.invoiceOverdue, late);
  }

  for (final DebtView(:debt, :state) in debts) {
    final due = debt.dueMs;
    if (due != null &&
        debt.status == DebtStatus.open &&
        state.complete &&
        !state.toReview &&
        !state.settled) {
      add(due, ReminderKind.debtDue);
    }
  }

  for (final r in recurrences) {
    // Sans plafond : des échéances oubliées ne cachent pas les suivantes.
    for (final i in dueIndexes(r, last, max: 1 << 30)) {
      add(occurrenceMs(r.startMs, r.frequency, i), ReminderKind.recurrenceDue);
    }
  }

  if (lowBooks > 0) {
    final passed = !localTimeOn(today, reminderHour).isAfter(now);
    add(passed ? today + dayMs : today, ReminderKind.lowBalance, lowBooks);
  }

  final planned =
      [
        for (final MapEntry(key: (day, kind), value: n) in counts.entries)
          if (day <= last)
            if (localTimeOn(day, reminderHour) case final at
                when at.isAfter(now))
              (at: at, kind: kind, count: n),
      ]..sort((a, b) {
        final byTime = a.at.compareTo(b.at);
        return byTime != 0 ? byTime : a.kind.index.compareTo(b.kind.index);
      });
  return [
    for (final (i, r) in planned.take(max).indexed)
      Reminder(
        id: i + 1,
        kind: r.kind,
        at: r.at,
        text: _text(r.kind, r.count, r.at, atLeast: moreInvoices),
      ),
  ];
}

/// Donne la date, jamais « aujourd'hui » : un téléphone éteint affiche ses rappels
/// au rallumage, parfois des jours plus tard.
String _text(ReminderKind kind, int n, DateTime at, {required bool atLeast}) {
  final one = n == 1;
  final day = '${at.day == 1 ? '1er' : at.day} ${monthNames[at.month - 1]}';
  final invoices =
      '${atLeast ? 'Au moins ' : ''}$n ${one ? 'facture' : 'factures'}';
  return switch (kind) {
    ReminderKind.invoiceDue => '$invoices à échéance le $day.',
    ReminderKind.invoiceOverdue => '$invoices en retard au $day.',
    ReminderKind.debtDue =>
      '$n ${one ? 'dette ou créance' : 'dettes ou créances'} à échéance le '
          '$day.',
    ReminderKind.recurrenceDue =>
      '$n ${one ? 'récurrence' : 'récurrences'} à échéance le $day.',
    ReminderKind.lowBalance =>
      one ? '1 livre a un solde bas.' : '$n livres ont un solde bas.',
  };
}
