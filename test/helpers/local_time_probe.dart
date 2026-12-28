// Lancé dans un autre fuseau par `reminders_test.dart` : n'importe que du Dart
// sans Flutter. `planReminders` n'y est pas : il dépend de Firestore, par les
// paiements.
// ignore_for_file: avoid_print
import 'package:livre_de_caisse/domain/operation.dart';

void main() {
  final at = localTimeOn(DateTime.utc(2026, 12, 28).millisecondsSinceEpoch, 8);
  int today(DateTime now) =>
      DateTime.fromMillisecondsSinceEpoch(localToday(now), isUtc: true).day;
  print(
    [
      at,
      at.timeZoneOffset.inHours,
      today(DateTime.utc(2026, 12, 27, 23, 30)),
      today(DateTime.utc(2026, 12, 28, 3)),
    ].join('|'),
  );
}
