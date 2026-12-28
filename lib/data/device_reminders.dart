import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../domain/member.dart';
import '../domain/reminders.dart';
import 'reminder_source.dart';

/// Ce que l'appareil permet.
enum ReminderAccess {
  granted,

  /// Coupées, refusées, ou jamais demandées.
  denied,

  /// Un navigateur, par exemple, ne sait pas programmer une notification.
  unsupported,
}

/// Refus dont le message est à montrer tel quel.
class RemindersException implements Exception {
  const RemindersException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Notifications programmées sur l'appareil, sans serveur.
abstract class NotificationPlatform {
  /// Ce que le système permet à l'instant, sans rien demander à la personne.
  Future<ReminderAccess> access();

  /// Demande l'autorisation, puis dit ce qui est permis.
  Future<ReminderAccess> request();

  /// Programme [r] à la place de tout ce qui l'était. Une erreur peut laisser la
  /// liste incomplète ou vide.
  Future<void> replaceAll(List<Reminder> r);

  /// Retire tout, y compris ce qui est affiché.
  Future<void> clear();
}

/// Icône de `android/app/src/main/res/drawable/`.
const notificationIcon = 'ic_notification';

class LocalNotifications implements NotificationPlatform {
  const LocalNotifications();

  static const _channel = AndroidNotificationDetails(
    'reminders',
    'Rappels',
    channelDescription: 'Échéances à venir et soldes bas',
  );

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get _mac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
  static bool get _supported => _android || _mac;

  static FlutterLocalNotificationsPlugin get _plugin =>
      FlutterLocalNotificationsPlugin();
  static AndroidFlutterLocalNotificationsPlugin? get _androidPlugin =>
      _plugin.resolvePlatformSpecificImplementation();
  static MacOSFlutterLocalNotificationsPlugin? get _macPlugin =>
      _plugin.resolvePlatformSpecificImplementation();

  @override
  Future<ReminderAccess> access() async {
    if (!_supported) return ReminderAccess.unsupported;
    try {
      final on = _android ? await _androidOn() : await _macOn();
      return on ? ReminderAccess.granted : ReminderAccess.denied;
    } catch (e) {
      debugPrint('Notifications : $e');
      return ReminderAccess.denied;
    }
  }

  static Future<bool> _androidOn() async {
    if (await _androidPlugin?.areNotificationsEnabled() != true) return false;
    // Android laisse aussi couper une seule catégorie de l'application.
    final channels = await _androidPlugin?.getNotificationChannels() ?? [];
    return !channels.any(
      (c) => c.id == _channel.channelId && c.importance == Importance.none,
    );
  }

  static Future<bool> _macOn() async {
    final s = await _macPlugin?.checkPermissions();
    return s != null && (s.isEnabled || s.isProvisionalEnabled);
  }

  @override
  Future<ReminderAccess> request() async {
    if (!_supported) return ReminderAccess.unsupported;
    try {
      await _androidPlugin?.requestNotificationsPermission();
      await _macPlugin?.requestPermissions(alert: true, sound: true);
    } catch (e) {
      debugPrint('Autorisation des notifications : $e');
    }
    // Relu : le paquet ne dit pas les erreurs de macOS.
    return access();
  }

  @override
  Future<void> replaceAll(List<Reminder> r) async {
    if (!_supported) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings(notificationIcon),
        // Sinon macOS demanderait l'autorisation dès maintenant.
        macOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestSoundPermission: false,
          requestBadgePermission: false,
        ),
      ),
    );
    await _plugin.cancelAllPendingNotifications();
    for (final reminder in r) {
      // L'heure a pu passer pendant la lecture ; le paquet la refuserait.
      if (!reminder.at.isAfter(DateTime.now())) continue;
      await _plugin.zonedSchedule(
        id: reminder.id,
        title: 'Livre de Caisse',
        body: reminder.text,
        // `at` est un instant : le fuseau de l'appareil y est déjà.
        scheduledDate: tz.TZDateTime.from(reminder.at, tz.UTC),
        notificationDetails: const NotificationDetails(
          android: _channel,
          macOS: DarwinNotificationDetails(),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }

  @override
  Future<void> clear() async {
    if (_supported) await _plugin.cancelAll();
  }
}

/// Où en sont les rappels d'une personne.
class ReminderStatus {
  const ReminderStatus({
    required this.on,
    required this.access,
    this.computedAt,
    this.failedAt,
    this.computing = false,
  });

  /// La personne les a activés ; [access] peut quand même les empêcher.
  final bool on;
  final ReminderAccess access;

  /// Dernier calcul réussi ; `null` : aucun rappel n'est programmé.
  final DateTime? computedAt;

  /// Dernier essai, s'il a échoué.
  final DateTime? failedAt;
  final bool computing;
}

/// À qui sont les rappels programmés, et leur dernier calcul.
class _Plan {
  const _Plan({this.uid, this.rights = '', this.computedMs, this.failedMs});

  static const none = _Plan();

  /// Illisible : peut-être ceux de quelqu'un, donc à effacer.
  static const unknown = _Plan(uid: '');

  factory _Plan.parse(String text) {
    try {
      if (jsonDecode(text) case {
        'uid': final String uid,
        'rights': final String rights,
        'computedMs': final int? computedMs,
        'failedMs': final int? failedMs,
      }) {
        return _Plan(
          uid: uid,
          rights: rights,
          computedMs: computedMs,
          failedMs: failedMs,
        );
      }
    } on FormatException {
      // Comme une forme inconnue.
    }
    return unknown;
  }

  /// `null` : rien n'est programmé.
  final String? uid;

  /// Droits et livres d'après lesquels le calcul a été fait.
  final String rights;
  final int? computedMs, failedMs;

  String encode() => jsonEncode({
    'uid': uid,
    'rights': rights,
    'computedMs': computedMs,
    'failedMs': failedMs,
  });
}

typedef _Run = ({String rights, bool force, Future<void> done});

/// Rappels programmés sur cet appareil, pour une personne à la fois et seulement
/// si elle les a activés.
///
/// Chaque calcul les remplace en entier. Ce qui est programmé porte toujours le
/// nom de son propriétaire dans la mémoire de l'appareil : un effacement manqué
/// se refait à l'ouverture suivante ([keepOnlyFor]).
class DeviceReminders extends ChangeNotifier {
  DeviceReminders({
    required this._source,
    required this._platform,
    this._prefs = SharedPreferences.getInstance,
    this._clearLimit = const Duration(seconds: 5),
  });

  /// Délai entre deux calculs réussis, puis après un échec.
  static const interval = Duration(hours: 6);
  static const retryInterval = Duration(minutes: 15);

  static const _planKey = 'reminders.state';
  static String _onKey(String uid) => 'reminders.on.$uid';

  final ReminderSource _source;
  final NotificationPlatform _platform;
  final Future<SharedPreferences> Function() _prefs;

  /// Au-delà, [clear] n'est plus attendu ; il continue quand même.
  final Duration _clearLimit;

  // ------------------------------------------------------------------ Réglage

  /// Faux aussi si la mémoire de l'appareil est inaccessible.
  Future<bool> isOn(String uid) async {
    try {
      return (await _prefs()).getString(_onKey(uid)) != null;
    } catch (_) {
      return false;
    }
  }

  /// Demande l'autorisation ; refusée, rien ne change. Le premier calcul reste à
  /// demander ([refresh]). Lève [RemindersException] si l'appareil ne garde pas
  /// le choix.
  Future<ReminderAccess> turnOn(String uid) async {
    final access = await _platform.request();
    if (access == ReminderAccess.granted && !await _write(_onKey(uid), 'oui')) {
      await _write(_onKey(uid), null);
      throw const RemindersException(
        "Cet appareil n'a pas pu enregistrer ce réglage.",
      );
    }
    notifyListeners();
    return access;
  }

  Future<void> turnOff(String uid) async {
    if (!await _write(_onKey(uid), null)) {
      throw const RemindersException(
        "Cet appareil n'a pas pu enregistrer ce réglage.",
      );
    }
    await clear();
  }

  Future<ReminderStatus> status(String uid) async {
    final on = await isOn(uid);
    final access = await _platform.access();
    final plan = await _load();
    final mine = plan.uid == uid ? plan : _Plan.none;
    return ReminderStatus(
      on: on,
      access: access,
      computedAt: _date(mine.computedMs),
      failedAt: _date(mine.failedMs),
      computing: _reading,
    );
  }

  static DateTime? _date(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);

  // ------------------------------------------------------------------- Calcul

  _Run? _current;

  /// Rend caduc ce qui a commencé avant.
  int _run = 0;
  bool _reading = false;

  /// Recalcule les rappels de [me] s'il les a activés et si le dernier calcul
  /// date assez ; [force] n'attend pas. Peut durer : ne rien faire attendre
  /// dessus. Aucune erreur n'en sort, [status] la dit.
  ///
  /// À appeler de nouveau dès que les droits ou les livres changent : une lecture
  /// en cours est alors jetée, et les rappels d'avant retirés.
  Future<void> refresh(
    String ws,
    Member me,
    DateTime now, {
    bool force = false,
  }) {
    final rights = _rightsOf(ws, me);
    // Déjà en cours : la même réponse sert, sauf si cet autre calcul risque de
    // conclure qu'il n'y a rien à refaire.
    if (_current case final c?
        when c.rights == rights && (!force || c.force || _reading)) {
      return c.done;
    }
    final run = ++_run;
    final done = _refresh(run, ws, me, now, rights, force).whenComplete(() {
      if (run != _run) return;
      _current = null;
      _setReading(false);
    });
    _current = (rights: rights, force: force, done: done);
    return done;
  }

  static String _rightsOf(String ws, Member me) => jsonEncode([
    ws,
    me.uid,
    me.role.name,
    me.interimFrom?.millisecondsSinceEpoch,
    me.interimUntil?.millisecondsSinceEpoch,
    [...me.bookIds]..sort(),
  ]);

  Future<void> _refresh(
    int run,
    String ws,
    Member me,
    DateTime now,
    String rights,
    bool force,
  ) async {
    bool stale() => run != _run;
    final plan = await _load();
    if (stale()) return;
    final changed = plan.uid != null && plan.rights != rights;
    if (changed) await _inTurn(_clearNow);
    if (stale() || !await isOn(me.uid) || stale()) return;
    if (!changed && !force && !_isDue(plan, now)) return;
    if (await _platform.access() != ReminderAccess.granted || stale()) return;

    _setReading(true);
    final list = await _source.read(ws, me, now);
    if (stale()) return;
    await _inTurn(() async {
      if (stale()) return;
      final before = await _load();
      _Plan next({int? computedMs, bool failed = false}) => _Plan(
        uid: me.uid,
        rights: rights,
        computedMs: computedMs,
        failedMs: failed ? now.millisecondsSinceEpoch : null,
      );
      // D'abord le nom de leur propriétaire : sans lui, une autre personne
      // pourrait les recevoir.
      if (list == null || !await _save(next())) {
        await _save(next(computedMs: before.computedMs, failed: true));
        return;
      }
      try {
        await _platform.replaceAll(list);
        await _save(next(computedMs: now.millisecondsSinceEpoch));
      } catch (e) {
        debugPrint('Rappels non programmés : $e');
        // Une liste incomplète ne dirait pas ce qui y manque.
        try {
          await _platform.clear();
        } catch (_) {}
        await _save(next(failed: true));
      }
    });
  }

  static bool _isDue(_Plan plan, DateTime now) {
    final (last, wait) = plan.failedMs != null
        ? (plan.failedMs, retryInterval)
        : (plan.computedMs, interval);
    if (last == null) return true;
    final since = now.millisecondsSinceEpoch - last;
    // Horloge reculée : la durée est inconnue.
    return since < 0 || since >= wait.inMilliseconds;
  }

  void _setReading(bool reading) {
    if (_reading == reading) return;
    _reading = reading;
    notifyListeners();
  }

  // --------------------------------------------------------------- Effacement

  /// Retire tous les rappels de l'appareil, et jette le calcul en cours. Le choix
  /// de la personne reste, pour son retour. N'échoue jamais : ce qui n'a pas pu
  /// être retiré le sera à l'ouverture suivante.
  Future<void> clear() {
    _run++;
    _current = null;
    _setReading(false);
    return _inTurn(_clearNow).timeout(_clearLimit, onTimeout: () {});
  }

  /// Ne laisse que les rappels de [uid] ; aucun, si personne n'est connecté.
  Future<void> keepOnlyFor(String? uid) async {
    final owner = (await _load()).uid;
    if (owner != null && owner != uid) await clear();
  }

  Future<void> _clearNow() async {
    final owner = (await _load()).uid;
    try {
      await _platform.clear();
      await _save(_Plan.none);
    } catch (e) {
      debugPrint('Rappels non effacés : $e');
      if (owner != null) await _save(_Plan(uid: owner));
    }
    notifyListeners();
  }

  // ------------------------------------------------------------------ Mémoire

  /// Fait foi une fois lu, même si l'appareil refuse de l'écrire.
  _Plan? _plan;

  Future<_Plan> _load() async {
    if (_plan case final plan?) return plan;
    _Plan read;
    try {
      final text = (await _prefs()).getString(_planKey);
      read = text == null ? _Plan.none : _Plan.parse(text);
    } catch (_) {
      read = _Plan.unknown;
    }
    return _plan ??= read;
  }

  Future<bool> _save(_Plan plan) {
    _plan = plan;
    return _write(_planKey, plan.uid == null ? null : plan.encode());
  }

  /// Écrit [text], ou efface s'il est `null`. Vrai si l'appareil l'a gardé.
  Future<bool> _write(String key, String? text) async {
    try {
      final prefs = await _prefs();
      return text == null
          ? await prefs.remove(key)
          : await prefs.setString(key, text);
    } catch (_) {
      return false;
    }
  }

  /// Le dernier changement demandé, s'il n'est pas fini.
  Future<void>? _last;

  /// Un seul changement à la fois : un effacement demandé pendant une
  /// programmation passe après elle.
  Future<void> _inTurn(Future<void> Function() work) {
    final before = _last;
    late final Future<void> mine;
    mine = (before == null ? work() : before.then((_) => work())).whenComplete(
      () {
        if (identical(_last, mine)) _last = null;
      },
    );
    return _last = mine;
  }
}
