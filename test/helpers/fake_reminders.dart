import 'dart:async';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/device_reminders.dart';
import 'package:livre_de_caisse/data/reminder_source.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/reminders.dart';

/// Notifications de l'appareil, pilotées par le test.
class FakeNotifications implements NotificationPlatform {
  ReminderAccess now = ReminderAccess.denied;

  /// Ce que répond la personne à la demande d'autorisation.
  ReminderAccess answer = ReminderAccess.granted;
  int requests = 0, clears = 0;

  /// Listes programmées, dans l'ordre.
  final replaced = <List<Reminder>>[];

  /// Ce qui est programmé sur l'appareil.
  List<Reminder> scheduled = const [];

  bool clearFails = false, replaceFails = false;

  /// Si renseigné, l'effacement ou la programmation attend ce signal.
  Completer<void>? clearGate, replaceGate;

  @override
  Future<ReminderAccess> access() async => now;

  @override
  Future<ReminderAccess> request() async {
    requests++;
    return now = answer;
  }

  @override
  Future<void> replaceAll(List<Reminder> r) async {
    await replaceGate?.future;
    if (replaceFails) {
      // Comme le vrai : les anciens sont déjà retirés, un seul est posé.
      scheduled = r.take(1).toList();
      throw StateError('refusé');
    }
    replaced.add(r);
    scheduled = r;
  }

  @override
  Future<void> clear() async {
    clears++;
    await clearGate?.future;
    if (clearFails) throw StateError('refusé');
    scheduled = const [];
  }
}

Reminder reminder([int id = 1]) => Reminder(
  id: id,
  kind: ReminderKind.debtDue,
  at: DateTime(2027, 1, 4, 8),
  text: "1 dette ou créance arrive à échéance aujourd'hui.",
);

/// Calcul dont le test donne la réponse.
class FakeReminderSource implements ReminderSource {
  /// `null` : rien de sûr.
  List<Reminder>? answer = [reminder()];
  Completer<void>? gate;

  /// Livres de la personne, à chaque lecture.
  final reads = <Member>[];

  @override
  Future<List<Reminder>?> read(String ws, Member me, DateTime now) async {
    reads.add(me);
    final answer = this.answer;
    await gate?.future;
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Rappels d'un appareil qui ne sait pas en programmer.
DeviceReminders noReminders(CashServices cash) => DeviceReminders(
  source: ReminderSource.of(cash),
  platform: FakeNotifications()
    ..now = ReminderAccess.unsupported
    ..answer = ReminderAccess.unsupported,
);
