// Lancé dans un autre fuseau par `reminders_test.dart` : n'importe que du Dart
// sans Flutter.
// ignore_for_file: avoid_print
import 'package:livre_de_caisse/domain/operation.dart';

void main() {
  final due = DateTime.utc(2026, 12, 28).millisecondsSinceEpoch;
  final at = localTimeOn(due, 8);
  print('$at|${at.timeZoneOffset.inHours}');
}
