import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/pin_code.dart';

const _msgNotSaved = "Cet appareil ne permet pas d'enregistrer un code.";
const _msgUnreadable = 'Le code enregistré sur cet appareil est illisible.';
const _msgNoCode = "Choisissez d'abord un code.";
const _msgHasCode = 'Un code existe déjà sur cet appareil.';

/// Refus dont le message est à montrer tel quel.
class LockException implements Exception {
  const LockException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Ce que l'appareil sait du code d'une personne.
enum LockStatus {
  off,
  on,

  /// Enregistré mais illisible : seul [AppLock.forget] en sort.
  unreadable,

  /// Mémoire de l'appareil inaccessible : y a-t-il un code, personne ne le sait.
  unavailable,
}

/// Réponse à un code essayé.
sealed class UnlockResult {
  const UnlockResult();
}

class Unlocked extends UnlockResult {
  const Unlocked();
}

/// Mauvais code ; il reste [left] essais avant une attente. 0 : le code
/// enregistré est illisible, aucun essai n'ouvrira ([AppLock.isUnreadable]).
class WrongPin extends UnlockResult {
  const WrongPin(this.left);
  final int left;
}

/// Trop d'erreurs : rien n'est essayé avant [left].
class MustWait extends UnlockResult {
  const MustWait(this.left);
  final Duration left;
}

/// `1 min 30 s`, arrondi à la seconde du dessus.
String waitText(Duration left) {
  final all = (left.inMilliseconds / 1000).ceil();
  final minutes = all ~/ 60, seconds = all % 60;
  return [
    if (minutes > 0) '$minutes min',
    if (seconds > 0 || minutes == 0) '$seconds s',
  ].join(' ');
}

/// Ce qu'il faut dire de [result], ou `null` s'il ouvre.
String? unlockProblem(UnlockResult result) => switch (result) {
  Unlocked() => null,
  WrongPin(left: 0) => _msgUnreadable,
  WrongPin(left: 1) => 'Code incorrect. Encore 1 essai avant une attente.',
  WrongPin(:final left) =>
    'Code incorrect. Encore $left essais avant une attente.',
  MustWait(:final left) => "Trop d'erreurs. Réessayez dans ${waitText(left)}.",
};

typedef PrefsSource = Future<SharedPreferences> Function();
typedef Compute = Future<R> Function<M, R>(
  FutureOr<R> Function(M message) work,
  M message,
);

/// Erreurs de suite, et moment de la dernière en millisecondes.
typedef _Failures = ({int count, int? atMs});
const _Failures _noFailures = (count: 0, atMs: null);

/// Ce que l'appareil garde pour une personne.
class _Entry {
  const _Entry(
    PinHash this.pin, {
    this.failures = _noFailures,
    this.biometrics = false,
  });

  /// Présent mais illisible.
  const _Entry.unreadable()
    : pin = null,
      failures = _noFailures,
      biometrics = false;

  factory _Entry.parse(String text) {
    try {
      if (jsonDecode(text)
          case {
            'pin': final Map<String, Object?> pin,
            'failures': final int count,
            'failedAtMs': final int? atMs,
            'biometrics': final bool biometrics,
          }
          when count >= 0) {
        return _Entry(
          PinHash.fromMap(pin),
          failures: (count: count, atMs: atMs),
          biometrics: biometrics,
        );
      }
    } on FormatException {
      // Illisible, comme une forme inconnue.
    }
    return const _Entry.unreadable();
  }

  final PinHash? pin;
  final _Failures failures;
  final bool biometrics;

  _Entry copyWith({PinHash? pin, _Failures? failures, bool? biometrics}) =>
      _Entry(
        (pin ?? this.pin)!,
        failures: failures ?? this.failures,
        biometrics: biometrics ?? this.biometrics,
      );

  bool sameCode(_Entry other) =>
      pin != null && pin!.hashBase64 == other.pin?.hashBase64;

  String encode() => jsonEncode({
    'pin': pin!.toMap(),
    'failures': failures.count,
    'failedAtMs': failures.atMs,
    'biometrics': biometrics,
  });
}

/// Verrou de l'application, par personne et par appareil.
///
/// Un verrou n'existe que si l'appareil l'a vraiment gardé : une écriture
/// refusée laisse l'état d'avant. Sans aucune mémoire, il n'y a pas de verrou,
/// car personne ne pourrait le retirer. Des données illisibles, elles, tiennent
/// le verrou fermé : seul [forget] en sort.
class AppLock extends ChangeNotifier {
  AppLock({
    this._prefs = SharedPreferences.getInstance,
    this._now = DateTime.now,
    this._rounds = 50000,
    this._compute = foundation.compute,
  });

  final PrefsSource _prefs;
  final DateTime Function() _now;
  final int _rounds;
  final Compute _compute;

  /// Erreurs que l'appareil n'a pas voulu écrire : elles comptent quand même,
  /// contre le code qui les a reçues.
  final _unsaved = <String, ({String hash, _Failures failures})>{};

  String _key(String uid) => 'lock.$uid';

  // ------------------------------------------------------------------ Lecture

  Future<LockStatus> status(String uid) => _inTurn(() async {
    try {
      await _prefs();
    } catch (_) {
      return LockStatus.unavailable;
    }
    final entry = await _read(uid);
    if (entry == null) return LockStatus.off;
    return entry.pin == null ? LockStatus.unreadable : LockStatus.on;
  });

  Future<bool> isEnabled(String uid) async => switch (await status(uid)) {
    LockStatus.on || LockStatus.unreadable => true,
    LockStatus.off || LockStatus.unavailable => false,
  };

  /// Un code est enregistré, mais illisible : aucun code ne l'ouvrira.
  Future<bool> isUnreadable(String uid) async =>
      await status(uid) == LockStatus.unreadable;

  Future<bool> biometricsWanted(String uid) =>
      _inTurn(() async => (await _read(uid))?.biometrics ?? false);

  /// Attente encore due, sans rien essayer.
  Future<Duration> waitLeft(String uid) => _inTurn(() async {
    final entry = await _read(uid);
    return entry == null ? Duration.zero : _waitLeft(uid, entry);
  });

  // ----------------------------------------------------------------- Écriture

  /// Pose le premier code. Celui en place ne se remplace que par [change].
  Future<void> enable(String uid, String pin) => _inTurn(() async {
    if (pinProblem(pin) case final problem?) throw LockException(problem);
    if (await _readable(uid) != null) throw const LockException(_msgHasCode);
    final hash = await _newHash(pin);
    // Un autre onglet a pu poser le sien pendant le calcul.
    if (await _readable(uid) != null) throw const LockException(_msgHasCode);
    await _replace(uid, null, _Entry(hash), problem: _msgNotSaved);
  });

  /// Remplace [old] par [next], d'un seul tenant : une erreur sur [old] compte
  /// comme à l'ouverture, et rien ne change.
  Future<void> change(String uid, String old, String next) => _inTurn(() async {
    if (pinProblem(next) case final problem?) throw LockException(problem);
    final before = await _readable(uid);
    if (before == null) throw const LockException(_msgNoCode);
    if (unlockProblem(await _try(uid, old)) case final problem?) {
      throw LockException(problem);
    }
    final hash = await _newHash(next);
    final now = await _readable(uid);
    if (now == null || !now.sameCode(before)) {
      throw const LockException(
        "Le code vient d'être changé ailleurs. Réessayez.",
      );
    }
    await _replace(
      uid,
      now,
      _Entry(hash, biometrics: now.biometrics),
      problem: _msgNotSaved,
    );
  });

  Future<PinHash> _newHash(String pin) {
    final random = Random.secure();
    final salt = Uint8List.fromList([
      for (var i = 0; i < pinSaltBytes; i++) random.nextInt(256),
    ]);
    return _compute(_hash, (pin, salt, _rounds));
  }

  Future<void> disable(String uid, String pin) => _inTurn(() async {
    await _readable(uid);
    if (unlockProblem(await _try(uid, pin)) case final problem?) {
      throw LockException(problem);
    }
    await _remove(uid);
  });

  Future<UnlockResult> tryPin(String uid, String pin) =>
      _inTurn(() => _try(uid, pin));

  /// Retire le code sans le demander : « Code oublié », une fois la personne
  /// déconnectée. Lève [LockException] si l'appareil refuse.
  Future<void> forget(String uid) => _inTurn(() => _remove(uid));

  Future<void> setBiometrics(String uid, bool on) => _inTurn(() async {
    final before = await _readable(uid);
    if (before == null) {
      throw const LockException(_msgNoCode);
    }
    await _replace(
      uid,
      before,
      before.copyWith(biometrics: on),
      problem: "Cet appareil n'a pas pu enregistrer ce réglage.",
    );
  });

  // ------------------------------------------------------------------- Détail

  Future<void>? _last;

  /// Un appel à la fois : deux essais lancés ensemble comptent tous les deux.
  Future<T> _inTurn<T>(Future<T> Function() work) {
    final before = _last;
    final result = before == null ? work() : before.then((_) => work());
    late final Future<void> done;
    done = result.then<void>((_) {}, onError: (Object _) {}).then((_) {
      if (identical(_last, done)) _last = null;
    });
    _last = done;
    return result;
  }

  Future<UnlockResult> _try(String uid, String pin) async {
    final entry = await _read(uid);
    if (entry == null) return const Unlocked();
    final hash = entry.pin;
    if (hash == null) return const WrongPin(0);
    final left = await _waitLeft(uid, entry);
    if (left > Duration.zero) return MustWait(left);

    final right = await _compute(_verify, (pin, hash));
    // Un autre onglet a pu, pendant le calcul, compter une erreur, ou changer
    // le code : la réponse vaut alors pour le code maintenant en place.
    final now = await _read(uid);
    if (now == null || !now.sameCode(entry)) return _try(uid, pin);
    if (right) {
      if (now.failures.count > 0) await _saveFailures(uid, now, _noFailures);
      return const Unlocked();
    }
    final count = now.failures.count + 1;
    await _saveFailures(uid, now, (
      count: count,
      atMs: _now().millisecondsSinceEpoch,
    ));
    final wait = waitAfter(count);
    return wait > Duration.zero
        ? MustWait(wait)
        : WrongPin(pinFreeFailures - count);
  }

  /// Horloge reculée depuis la dernière erreur : l'attente repart en entier, à
  /// compter de maintenant. Elle finit donc toujours, même si l'horloge était
  /// en avance au moment de l'erreur.
  Future<Duration> _waitLeft(String uid, _Entry entry) async {
    final (:count, :atMs) = entry.failures;
    final wait = waitAfter(count);
    if (wait == Duration.zero) return wait;
    final nowMs = _now().millisecondsSinceEpoch;
    if (atMs == null || nowMs < atMs) {
      await _saveFailures(uid, entry, (count: count, atMs: nowMs));
      return wait;
    }
    final left = wait - Duration(milliseconds: nowMs - atMs);
    return left > Duration.zero ? left : Duration.zero;
  }

  /// [entry] vient d'être relue : rien d'un autre onglet n'est écrasé.
  Future<void> _saveFailures(String uid, _Entry entry, _Failures next) async {
    if (await _write(uid, entry.copyWith(failures: next).encode())) {
      _unsaved.remove(uid);
    } else {
      _unsaved[uid] = (hash: entry.pin!.hashBase64, failures: next);
    }
  }

  /// `null` sans code, ou si l'appareil n'a aucune mémoire.
  Future<_Entry?> _read(String uid) async {
    final SharedPreferences prefs;
    try {
      prefs = await _prefs();
    } catch (_) {
      return null;
    }
    try {
      // Un autre onglet a pu changer le code ou compter une erreur.
      await prefs.reload();
    } catch (_) {
      // Reste ce qui a été lu à l'ouverture.
    }
    final String? text;
    try {
      text = prefs.getString(_key(uid));
    } catch (_) {
      return const _Entry.unreadable();
    }
    if (text == null) return null;
    final entry = _Entry.parse(text);
    final unsaved = _unsaved[uid];
    return unsaved == null || entry.pin?.hashBase64 != unsaved.hash
        ? entry
        : entry.copyWith(failures: unsaved.failures);
  }

  /// Comme [_read], mais refuse un code illisible.
  Future<_Entry?> _readable(String uid) async {
    final entry = await _read(uid);
    if (entry != null && entry.pin == null) {
      throw const LockException(_msgUnreadable);
    }
    return entry;
  }

  /// Écrit [next] ; si l'appareil refuse, remet [before] et lève [problem].
  Future<void> _replace(
    String uid,
    _Entry? before,
    _Entry next, {
    required String problem,
  }) async {
    if (!await _write(uid, next.encode())) {
      await _write(uid, before?.encode());
      throw LockException(problem);
    }
    _unsaved.remove(uid);
    notifyListeners();
  }

  Future<void> _remove(String uid) async {
    if (!await _write(uid, null)) {
      throw const LockException("Cet appareil n'a pas pu retirer le code.");
    }
    _unsaved.remove(uid);
    notifyListeners();
  }

  /// Écrit [text], ou efface s'il est `null`. Vrai si l'appareil l'a gardé :
  /// la valeur est relue, car la mémoire vive retient même ce qui est refusé.
  Future<bool> _write(String uid, String? text) async {
    final key = _key(uid);
    try {
      final prefs = await _prefs();
      var done = false;
      try {
        done = text == null
            ? await prefs.remove(key)
            : await prefs.setString(key, text);
      } finally {
        await prefs.reload();
      }
      return done && prefs.getString(key) == text;
    } catch (_) {
      return false;
    }
  }
}

PinHash _hash((String pin, Uint8List salt, int rounds) m) =>
    hashPin(m.$1, m.$2, rounds: m.$3);

bool _verify((String pin, PinHash hash) m) => verifyPin(m.$1, m.$2);
