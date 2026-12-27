import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/app_lock.dart';

import '../helpers/flaky_prefs.dart';

const _pin = '482915', _bad = '905731', _other = '730264';
const _msgRefused = "Cet appareil ne permet pas d'enregistrer un code.";

Matcher _lockError(String message) =>
    throwsA(isA<LockException>().having((e) => e.message, 'message', message));

void main() {
  late FlakyPrefs prefs;
  late DateTime now;

  /// L'application rouverte sur le même appareil.
  AppLock open() =>
      AppLock(prefs: () async => prefs, now: () => now, rounds: 2);

  setUp(() {
    prefs = FlakyPrefs();
    now = DateTime(2026, 12, 27, 9);
  });

  Future<UnlockResult> fail(AppLock lock, int times) async {
    late UnlockResult last;
    for (var i = 0; i < times; i++) {
      last = await lock.tryPin('awa', _bad);
    }
    return last;
  }

  Matcher mustWait(Duration left) =>
      isA<MustWait>().having((r) => r.left, 'left', left);
  Matcher wrong(int left) =>
      isA<WrongPin>().having((r) => r.left, 'left', left);

  test('sans code : inactif, et rien à ouvrir', () async {
    final lock = open();
    expect(await lock.isEnabled('awa'), isFalse);
    expect(await lock.tryPin('awa', _bad), isA<Unlocked>());
  });

  test('activé, il survit au redémarrage ; le code n\'est pas écrit', () async {
    var told = 0;
    final lock = open()..addListener(() => told++);
    await lock.enable('awa', _pin);
    expect(told, 1);
    expect(prefs.device.keys, ['lock.awa']);
    expect('${prefs.device}', isNot(contains(_pin)));
    expect(await open().isEnabled('awa'), isTrue);
    expect(await open().tryPin('awa', _pin), isA<Unlocked>());
  });

  test('un code trop simple est refusé', () async {
    await expectLater(
      open().enable('awa', '123456'),
      _lockError('Ce code est trop facile à deviner.'),
    );
    expect(await open().isEnabled('awa'), isFalse);
  });

  test('avec les vrais tours, dans un autre isolat', () async {
    final lock = AppLock(prefs: () async => prefs);
    await lock.enable('awa', _pin);
    expect(prefs.device['lock.awa'], contains('50000'));
    expect(await lock.tryPin('awa', _bad), wrong(4));
    expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
  });

  test('cinq erreurs : attente de 30 s, puis doublée', () async {
    final lock = open();
    await lock.enable('awa', _pin);
    expect(await fail(lock, 1), wrong(4));
    expect(await fail(lock, 3), wrong(1));
    expect(await fail(lock, 1), mustWait(const Duration(seconds: 30)));

    now = now.add(const Duration(seconds: 10));
    // Même le bon code attend, et l'essai ne compte pas.
    expect(
      await lock.tryPin('awa', _pin),
      mustWait(const Duration(seconds: 20)),
    );
    expect(await lock.waitLeft('awa'), const Duration(seconds: 20));

    now = now.add(const Duration(seconds: 20));
    expect(await lock.waitLeft('awa'), Duration.zero);
    expect(await fail(lock, 1), mustWait(const Duration(minutes: 1)));
  });

  test('erreurs et attente survivent au redémarrage', () async {
    await open().enable('awa', _pin);
    await fail(open(), 3);
    expect(await fail(open(), 1), wrong(1));
    await fail(open(), 1);
    now = now.add(const Duration(seconds: 5));
    expect(
      await open().tryPin('awa', _pin),
      mustWait(const Duration(seconds: 25)),
    );
  });

  test("horloge reculée : l'attente repart en entier", () async {
    final lock = open();
    await lock.enable('awa', _pin);
    await fail(lock, 5);
    now = now.subtract(const Duration(days: 1));
    expect(
      await open().tryPin('awa', _pin),
      mustWait(const Duration(seconds: 30)),
    );
    // Elle finit : une horloge corrigée n'enferme personne.
    now = now.add(const Duration(seconds: 30));
    expect(await open().tryPin('awa', _pin), isA<Unlocked>());
  });

  test('un succès remet à zéro', () async {
    final lock = open();
    await lock.enable('awa', _pin);
    await fail(lock, 4);
    expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
    expect(await fail(open(), 1), wrong(4));
  });

  test('des essais lancés ensemble comptent tous', () async {
    final lock = open();
    await lock.enable('awa', _pin);
    final all = await Future.wait([
      for (var i = 0; i < 6; i++) lock.tryPin('awa', _bad),
    ]);
    expect(all.whereType<WrongPin>(), hasLength(4));
    expect(all.last, isA<MustWait>());
  });

  test(
    "erreurs que l'appareil refuse d'écrire : comptées quand même",
    () async {
      final lock = open();
      await lock.enable('awa', _pin);
      prefs.refuses = true;
      expect(await fail(lock, 5), mustWait(const Duration(seconds: 30)));
      now = now.add(const Duration(seconds: 30));
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
      expect(await fail(lock, 1), wrong(4));
    },
  );

  test('deux personnes sont indépendantes', () async {
    final lock = open();
    await lock.enable('awa', _pin);
    await fail(lock, 5);
    expect(await lock.isEnabled('bob'), isFalse);
    await lock.enable('bob', _other);
    expect(await lock.tryPin('bob', _pin), wrong(4));
    expect(await lock.tryPin('bob', _other), isA<Unlocked>());
    await lock.forget('awa');
    expect(await lock.isEnabled('bob'), isTrue);
  });

  group('stockage refusé', () {
    for (final (name, spoil) in <(String, void Function(FlakyPrefs))>[
      ('répond non', (p) => p.refuses = true),
      ('lève une erreur', (p) => p.throws = true),
    ]) {
      test('$name : pas de verrou', () async {
        spoil(prefs);
        final lock = open();
        await expectLater(lock.enable('awa', _pin), _lockError(_msgRefused));
        expect(await lock.isEnabled('awa'), isFalse);
        expect(await open().isEnabled('awa'), isFalse);
      });

      test('$name au changement : l\'ancien code reste', () async {
        final lock = open();
        await lock.enable('awa', _pin);
        spoil(prefs);
        await expectLater(
          lock.change('awa', _pin, _other),
          _lockError(_msgRefused),
        );
        expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
        expect(await open().tryPin('awa', _pin), isA<Unlocked>());
      });
    }

    test('aucune mémoire : pas de verrou, et personne enfermé', () async {
      final lock = AppLock(prefs: () async => throw StateError('refusé'));
      expect(await lock.isEnabled('awa'), isFalse);
      expect(await lock.isUnreadable('awa'), isFalse);
      await expectLater(lock.enable('awa', _pin), _lockError(_msgRefused));
      expect(await lock.isEnabled('awa'), isFalse);
    });
  });

  group('retirer', () {
    test('avec le bon code', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      await lock.disable('awa', _pin);
      expect(await open().isEnabled('awa'), isFalse);
      expect(prefs.device, isEmpty);
    });

    test('un mauvais code est refusé et compté', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      await expectLater(
        lock.disable('awa', _bad),
        _lockError('Code incorrect. Encore 4 essais avant une attente.'),
      );
      await fail(lock, 2);
      await expectLater(
        lock.disable('awa', _bad),
        _lockError('Code incorrect. Encore 1 essai avant une attente.'),
      );
      await expectLater(
        lock.disable('awa', _bad),
        _lockError("Trop d'erreurs. Réessayez dans 30 s."),
      );
      expect(await lock.isEnabled('awa'), isTrue);
    });

    test("l'appareil refuse : le verrou reste, et c'est dit", () async {
      final lock = open();
      await lock.enable('awa', _pin);
      prefs.keeps = true;
      await expectLater(
        lock.disable('awa', _pin),
        _lockError("Cet appareil n'a pas pu retirer le code."),
      );
      expect(await lock.isEnabled('awa'), isTrue);
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
    });
  });

  group('données illisibles', () {
    for (final text in [
      'pas du json',
      '[]',
      '{}',
      '{"pin":{"salt":"AA==","hash":"AAAA","rounds":2}}',
    ]) {
      test('$text : actif, seul « code oublié » ouvre', () async {
        prefs.device['lock.awa'] = text;
        final lock = open();
        await prefs.reload();
        expect(await lock.isEnabled('awa'), isTrue);
        expect(await lock.isUnreadable('awa'), isTrue);
        expect(await lock.tryPin('awa', _pin), wrong(0));
        expect(await lock.biometricsWanted('awa'), isFalse);
        const message = "Le code enregistré sur cet appareil est illisible.";
        await expectLater(lock.disable('awa', _pin), _lockError(message));
        await expectLater(lock.enable('awa', _pin), _lockError(message));
        expect(prefs.device['lock.awa'], text);

        await lock.forget('awa');
        expect(await lock.isEnabled('awa'), isFalse);
        await lock.enable('awa', _pin);
        expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
      });
    }

    test('compteur abîmé : illisible, jamais remis à zéro', () async {
      await open().enable('awa', _pin);
      prefs.device['lock.awa'] = (prefs.device['lock.awa']! as String)
          .replaceFirst('"failures":0', '"failures":-3');
      expect(await open().isUnreadable('awa'), isTrue);
    });
  });

  group('empreinte', () {
    test('éteinte par défaut, gardée au changement de code', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      expect(await lock.biometricsWanted('awa'), isFalse);
      await lock.setBiometrics('awa', true);
      expect(await open().biometricsWanted('awa'), isTrue);
      await lock.change('awa', _pin, _other);
      expect(await lock.biometricsWanted('awa'), isTrue);
      await lock.setBiometrics('awa', false);
      expect(await open().biometricsWanted('awa'), isFalse);
    });

    test('ne touche pas aux erreurs comptées', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      await fail(lock, 3);
      await lock.setBiometrics('awa', true);
      expect(await fail(lock, 1), wrong(1));
    });

    test('impossible sans code ; retirée avec lui', () async {
      final lock = open();
      await expectLater(
        lock.setBiometrics('awa', true),
        _lockError("Choisissez d'abord un code."),
      );
      await lock.enable('awa', _pin);
      await lock.setBiometrics('awa', true);
      await lock.disable('awa', _pin);
      expect(await lock.biometricsWanted('awa'), isFalse);
    });

    test('écriture refusée : dite, réglage inchangé', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      prefs.refuses = true;
      await expectLater(
        lock.setBiometrics('awa', true),
        _lockError("Cet appareil n'a pas pu enregistrer ce réglage."),
      );
      expect(await lock.biometricsWanted('awa'), isFalse);
    });
  });

  group('code déjà en place', () {
    test('activer ne le remplace jamais', () async {
      final lock = open();
      await lock.enable('awa', _pin);
      await expectLater(
        lock.enable('awa', _other),
        _lockError('Un code existe déjà sur cet appareil.'),
      );
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
    });

    test("deux activations ensemble : la première l'emporte", () async {
      final lock = open();
      final first = lock.enable('awa', _pin);
      await expectLater(
        lock.enable('awa', _other),
        _lockError('Un code existe déjà sur cet appareil.'),
      );
      await first;
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
    });

    test("changer demande l'ancien, et compte les erreurs", () async {
      final lock = open();
      await lock.enable('awa', _pin);
      await expectLater(
        lock.change('awa', _bad, _other),
        _lockError('Code incorrect. Encore 4 essais avant une attente.'),
      );
      await expectLater(
        lock.change('awa', _pin, '111111'),
        _lockError('Ce code est trop facile à deviner.'),
      );
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
      await lock.change('awa', _pin, _other);
      expect(await open().tryPin('awa', _pin), wrong(4));
      expect(await open().tryPin('awa', _other), isA<Unlocked>());
    });

    test('changer sans code : refusé', () async {
      await expectLater(
        open().change('awa', _pin, _other),
        _lockError("Choisissez d'abord un code."),
      );
      expect(prefs.device, isEmpty);
    });
  });

  group("un autre onglet agit pendant le calcul", () {
    late void Function() meanwhile;
    late String others;

    /// Un verrou dont le calcul laisse le temps à [meanwhile].
    AppLock slow() => AppLock(
      prefs: () async => prefs,
      now: () => now,
      rounds: 2,
      compute: <M, R>(work, message) async {
        final result = await work(message);
        meanwhile();
        return result;
      },
    );

    setUp(() async {
      meanwhile = () {};
      await open().enable('awa', _other);
      others = prefs.device.remove('lock.awa')! as String;
      await prefs.reload();
    });

    /// L'autre onglet, une seule fois.
    void once(void Function() work) => meanwhile = () {
      meanwhile = () {};
      work();
    };

    test(
      'il change le code : son code reste, avec ses propres erreurs',
      () async {
        await open().enable('awa', _pin);
        once(() => prefs.device['lock.awa'] = others);
        expect(await slow().tryPin('awa', _bad), wrong(4));
        expect(await open().tryPin('awa', _other), isA<Unlocked>());
      },
    );

    test("il change le code : l'ancien n'ouvre plus", () async {
      await open().enable('awa', _pin);
      once(() => prefs.device['lock.awa'] = others);
      expect(await slow().tryPin('awa', _pin), wrong(4));
    });

    test('il retire le code : il ne revient pas', () async {
      await open().enable('awa', _pin);
      once(() => prefs.device.remove('lock.awa'));
      expect(await slow().tryPin('awa', _bad), isA<Unlocked>());
      expect(prefs.device, isEmpty);
    });

    test('il compte une erreur : les deux comptent', () async {
      await open().enable('awa', _pin);
      final one = open();
      await one.tryPin('awa', _bad);
      final counted = prefs.device['lock.awa']!;
      await one.tryPin('awa', _pin);
      once(() => prefs.device['lock.awa'] = counted);
      expect(await slow().tryPin('awa', _bad), wrong(3));
    });

    test("il active d'abord : son code reste", () async {
      once(() => prefs.device['lock.awa'] = others);
      await expectLater(
        slow().enable('awa', _pin),
        _lockError('Un code existe déjà sur cet appareil.'),
      );
      expect(prefs.device['lock.awa'], others);
    });

    test('il change le code pendant un changement : refusé', () async {
      await open().enable('awa', _pin);
      var calls = 0;
      meanwhile = () {
        // Le premier calcul vérifie l'ancien code, le second prépare le nouveau.
        if (++calls == 2) prefs.device['lock.awa'] = others;
      };
      await expectLater(
        slow().change('awa', _pin, '518306'),
        _lockError("Le code vient d'être changé ailleurs. Réessayez."),
      );
      expect(prefs.device['lock.awa'], others);
    });
  });

  test('état : sans code, actif, illisible, invérifiable', () async {
    final lock = open();
    expect(await lock.status('awa'), LockStatus.off);
    await lock.enable('awa', _pin);
    expect(await lock.status('awa'), LockStatus.on);
    prefs.device['lock.awa'] = 'abîmé';
    expect(await lock.status('awa'), LockStatus.unreadable);
    final none = AppLock(prefs: () async => throw StateError('refusé'));
    expect(await none.status('awa'), LockStatus.unavailable);
  });

  test('waitText', () {
    expect(waitText(const Duration(milliseconds: 1)), '1 s');
    expect(waitText(const Duration(seconds: 30)), '30 s');
    expect(waitText(const Duration(seconds: 60)), '1 min');
    expect(waitText(const Duration(seconds: 61)), '1 min 1 s');
    expect(waitText(const Duration(minutes: 15)), '15 min');
  });
}
