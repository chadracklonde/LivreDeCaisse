import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/app_preview.dart';
import 'package:livre_de_caisse/ui/brand_logo.dart';
import 'package:livre_de_caisse/ui/lock_gate.dart';

import '../helpers/fake_biometrics.dart';
import '../helpers/flaky_prefs.dart';

const _pin = '482915', _bad = '905731';
const _amount = '1 250,00 USD';

Future<R> _here<M, R>(FutureOr<R> Function(M) work, M message) async =>
    work(message);

/// Une page avec un montant, et une fenêtre de saisie.
class _Home extends StatelessWidget {
  const _Home();

  static int backs = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        const Text(_amount),
        const TextField(key: Key('home-field')),
        TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => PopScope(
              canPop: false,
              onPopInvokedWithResult: (_, _) => backs++,
              child: const AlertDialog(
                title: Text('Nouvelle recette'),
                content: TextField(key: Key('entry')),
              ),
            ),
          ),
          child: const Text('Saisir'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Page du livre')),
            ),
          ),
          child: const Text('Livre'),
        ),
      ],
    ),
  );
}

void main() {
  late FlakyPrefs prefs;
  late AppLock lock;
  late FakeBiometrics biometrics;
  late DateTime now;
  late List<String> forgotten;
  late Future<void> Function(BuildContext) onForgotten;

  setUp(() {
    prefs = FlakyPrefs();
    now = DateTime(2026, 12, 27, 9);
    lock = AppLock(
      prefs: () async => prefs,
      now: () => now,
      rounds: 2,
      compute: _here,
    );
    biometrics = FakeBiometrics()..isAvailable = false;
    forgotten = [];
    onForgotten = (_) async => forgotten.add('oui');
    _Home.backs = 0;
  });

  Future<void> pumpGate(
    WidgetTester tester, {
    String? uid = 'awa',
    bool ready = true,
    bool justSignedIn = false,
    bool isWeb = false,
    Size size = const Size(400, 800),
    double textScale = 1.6,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      LivreDeCaisseApp(
        guard: (child) => LockGate(
          uid: uid,
          ready: ready,
          justSignedIn: justSignedIn,
          isWeb: isWeb,
          lock: lock,
          biometrics: biometrics,
          onForgotten: (context) => onForgotten(context),
          now: () => now,
          child: child,
        ),
        home: const _Home(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Finder k(String key) => find.byKey(Key(key));

  void go(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  Future<void> leave(WidgetTester tester) async {
    go(tester, [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await tester.pump();
  }

  Future<void> comeBack(WidgetTester tester) async {
    go(tester, [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  /// Absence de [away], puis retour.
  Future<void> awayFor(WidgetTester tester, Duration away) async {
    await leave(tester);
    now = now.add(away);
    await comeBack(tester);
  }

  Future<void> tryCode(WidgetTester tester, String pin) async {
    await tester.enterText(k('lock-pin'), pin);
    await tester.ensureVisible(k('lock-open'));
    await tester.tap(k('lock-open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  void expectLocked(WidgetTester tester) {
    expect(k('lock-screen'), findsOneWidget);
    expect(find.text(_amount), findsNothing);
    expect(find.bySemanticsLabel(RegExp('1 250')), findsNothing);
    expect(find.text(_amount).hitTestable(), findsNothing);
  }

  void expectOpen(WidgetTester tester) {
    expect(k('lock-screen'), findsNothing);
    expect(k('lock-cover'), findsNothing);
    expect(find.text(_amount), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('1 250')), findsOneWidget);
  }

  group("à l'ouverture", () {
    testWidgets("rien de l'accueil avant le bon code", (tester) async {
      final semantics = tester.ensureSemantics();
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      expectLocked(tester);
      expect(find.byType(BrandLogo), findsOneWidget);

      await tryCode(tester, _bad);
      expectLocked(tester);
      expect(
        find.text('Code incorrect. Encore 4 essais avant une attente.'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(k('lock-pin')).controller!.text, '');

      await tryCode(tester, _pin);
      expectOpen(tester);
      semantics.dispose();
    });

    testWidgets("jamais l'accueil, même une image, avant la réponse", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      final gate = Completer<void>();
      final slow = AppLock(
        prefs: () async {
          await gate.future;
          return prefs;
        },
      );
      lock = slow;
      await pumpGate(tester);
      expect(k('lock-cover'), findsOneWidget);
      expect(find.text(_amount), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expectLocked(tester);
    });

    testWidgets('sans code : aucun changement', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpGate(tester);
      expectOpen(tester);
      go(tester, [AppLifecycleState.inactive]);
      await tester.pump();
      expectOpen(tester);
      go(tester, [AppLifecycleState.resumed]);
      await awayFor(tester, const Duration(hours: 2));
      expectOpen(tester);
      semantics.dispose();
    });

    testWidgets('personne de connecté : jamais de verrou', (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester, uid: null);
      expect(find.text(_amount), findsOneWidget);
      await awayFor(tester, const Duration(hours: 2));
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets("connexion pas encore connue : le logo, puis l'état", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester, uid: null, ready: false);
      expect(k('lock-cover'), findsOneWidget);
      expect(find.text(_amount), findsNothing);
      await pumpGate(tester);
      expectLocked(tester);
    });

    testWidgets('mot de passe donné à l\'instant : ouvert, puis verrouillé '
        'après une absence', (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester, uid: null);
      await pumpGate(tester, justSignedIn: true);
      expect(find.text(_amount), findsOneWidget);
      await awayFor(tester, const Duration(seconds: 61));
      expectLocked(tester);
    });

    testWidgets("une autre personne : son code à elle", (tester) async {
      await lock.enable('bob', _pin);
      await pumpGate(tester);
      expect(find.text(_amount), findsOneWidget);
      await pumpGate(tester, uid: 'bob');
      expectLocked(tester);
    });

    testWidgets("mémoire de l'appareil inaccessible : personne d'enfermé", (
      tester,
    ) async {
      lock = AppLock(prefs: () async => throw StateError('refusé'));
      await pumpGate(tester);
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets("code incomplet : dit, sans compter d'erreur", (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, '4829');
      expect(find.text('Le code a 6 chiffres.'), findsOneWidget);
      await tryCode(tester, _bad);
      expect(find.textContaining('Encore 4 essais'), findsOneWidget);
    });

    testWidgets('code illisible : seul « Code oublié » reste', (tester) async {
      prefs.device['lock.awa'] = 'abîmé';
      await prefs.reload();
      await pumpGate(tester);
      expectLocked(tester);
      expect(find.textContaining('illisible'), findsOneWidget);
      expect(k('lock-pin'), findsNothing);
      expect(k('lock-forgotten'), findsOneWidget);
    });
  });

  group("après une absence", () {
    for (final (seconds, locked) in [(59, false), (61, true)]) {
      testWidgets('$seconds s : ${locked ? 'verrou' : 'ouvert'}', (
        tester,
      ) async {
        await lock.enable('awa', _pin);
        await pumpGate(tester);
        await tryCode(tester, _pin);
        await awayFor(tester, Duration(seconds: seconds));
        expect(k('lock-screen'), locked ? findsOneWidget : findsNothing);
        expect(find.text(_amount), locked ? findsNothing : findsOneWidget);
      });
    }

    testWidgets("horloge reculée pendant l'absence : verrou", (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      await awayFor(tester, const Duration(hours: -3));
      expectLocked(tester);
    });

    testWidgets("dès « inactive », le logo cache tout", (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      go(tester, [AppLifecycleState.inactive]);
      await tester.pump();
      expect(k('lock-cover'), findsOneWidget);
      expect(find.byType(BrandLogo), findsOneWidget);
      expect(find.text(_amount), findsNothing);
      go(tester, [AppLifecycleState.resumed]);
      await tester.pump();
      expect(k('lock-cover'), findsNothing);
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets('code choisi pendant la session : verrou au retour', (
      tester,
    ) async {
      await pumpGate(tester);
      await lock.enable('awa', _pin);
      await tester.pumpAndSettle();
      expect(find.text(_amount), findsOneWidget);
      await awayFor(tester, const Duration(seconds: 61));
      expectLocked(tester);
    });

    testWidgets('code retiré pendant la session : plus rien', (tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      await lock.disable('awa', _pin);
      await tester.pumpAndSettle();
      await awayFor(tester, const Duration(seconds: 61));
      expect(find.text(_amount), findsOneWidget);
    });
  });

  group('ordinateur et navigateur', () {
    Future<void> check(WidgetTester tester, {bool isWeb = false}) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester, isWeb: isWeb);
      await tryCode(tester, _pin);

      // Une autre fenêtre devant : rien ne se cache, rien ne se compte.
      go(tester, [AppLifecycleState.inactive]);
      await tester.pump();
      expect(find.text(_amount), findsOneWidget);
      now = now.add(const Duration(hours: 1));
      go(tester, [AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
      expect(find.text(_amount), findsOneWidget);

      // Cachée : le logo, et la minute part de là.
      go(tester, [AppLifecycleState.inactive]);
      now = now.add(const Duration(hours: 1));
      go(tester, [AppLifecycleState.hidden]);
      await tester.pump();
      expect(find.text(_amount), findsNothing);
      now = now.add(const Duration(seconds: 59));
      // De nouveau visible, sans être au premier plan.
      go(tester, [AppLifecycleState.inactive]);
      await tester.pumpAndSettle();
      expect(find.text(_amount), findsOneWidget);

      go(tester, [AppLifecycleState.hidden]);
      now = now.add(const Duration(seconds: 61));
      go(tester, [AppLifecycleState.inactive]);
      await tester.pumpAndSettle();
      expectLocked(tester);
    }

    testWidgets(
      'fenêtre sans le focus : ni logo ni minute',
      check,
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    );

    testWidgets(
      'navigateur, même sur Android : pareil',
      (tester) => check(tester, isWeb: true),
    );
  });

  group('aperçu des applications ouvertes', () {
    late List<Object?> hidden;

    void listen(WidgetTester tester, {bool fails = false}) {
      hidden = [];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(appPreviewChannel, (call) async {
        hidden.add(call.method == 'hide' ? call.arguments : call.method);
        if (fails) throw PlatformException(code: 'non');
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(appPreviewChannel, null),
      );
    }

    testWidgets('caché tant que le code existe, et seulement alors', (
      tester,
    ) async {
      listen(tester);
      await pumpGate(tester);
      expect(hidden, isEmpty);
      await lock.enable('awa', _pin);
      await tester.pumpAndSettle();
      expect(hidden, [true]);
      await awayFor(tester, const Duration(seconds: 61));
      await tryCode(tester, _pin);
      expect(hidden, [true]);
      await lock.disable('awa', _pin);
      await tester.pumpAndSettle();
      expect(hidden, [true, false]);
    });

    testWidgets("rendu à la déconnexion", (tester) async {
      listen(tester);
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      expect(hidden, [true]);
      await pumpGate(tester, uid: null);
      expect(hidden, [true, false]);
    });

    testWidgets("refus d'Android : sans effet sur le verrou, et retenté", (
      tester,
    ) async {
      listen(tester, fails: true);
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      expect(find.text(_amount), findsOneWidget);
      await awayFor(tester, const Duration(seconds: 61));
      expect(hidden, [true, true]);
    });

    testWidgets('Mac : rien à demander', (tester) async {
      listen(tester);
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      expect(hidden, isEmpty);
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));
  });

  group('saisie en cours', () {
    Future<void> startEntry(WidgetTester tester) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      await tester.enterText(k('home-field'), 'Client');
      await tester.tap(find.text('Saisir'));
      await tester.pumpAndSettle();
      await tester.enterText(k('entry'), 'Vente du matin');
      await awayFor(tester, const Duration(minutes: 5));
      expect(k('lock-screen'), findsOneWidget);
    }

    testWidgets('intacte après déverrouillage', (tester) async {
      await startEntry(tester);
      expect(find.text('Nouvelle recette'), findsNothing);
      await tryCode(tester, _pin);
      expect(find.text('Nouvelle recette'), findsOneWidget);
      expect(find.text('Vente du matin'), findsOneWidget);
      expect(find.text('Client'), findsOneWidget);
    });

    testWidgets("ni tabulation, ni Retour, ni lecteur d'écran dessous", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await startEntry(tester);
      expect(find.bySemanticsLabel(RegExp('Nouvelle recette')), findsNothing);
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(
          focused.findAncestorWidgetOfExactType<LockScreen>(),
          isNotNull,
          reason: 'tabulation $i',
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(_Home.backs, 0);
      expect(k('lock-screen'), findsOneWidget);
      await tryCode(tester, _pin);
      expect(find.text('Vente du matin'), findsOneWidget);
      // Le verrou levé, Retour revient à la page.
      await tester.binding.handlePopRoute();
      expect(_Home.backs, 1);
      semantics.dispose();
    });

    testWidgets('geste Retour d\'Android : la page dessous ne bouge pas', (
      tester,
    ) async {
      final frameworkBack = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
            frameworkBack.add(call.arguments);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      Future<void> gesture() async {
        for (final call in [
          const MethodCall('startBackGesture', {
            'touchOffset': [5.0, 300.0],
            'progress': 0.0,
            'swipeEdge': 0,
          }),
          const MethodCall('commitBackGesture'),
        ]) {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/backgesture',
            const StandardMethodCodec().encodeMethodCall(call),
            (_) {},
          );
        }
        await tester.pumpAndSettle();
      }

      await lock.enable('awa', _pin);
      go(tester, [AppLifecycleState.resumed]);
      await pumpGate(tester);
      // L'accueil seul rendrait Retour au système, qui fermerait tout.
      expect(frameworkBack.last, isTrue);
      await tryCode(tester, _pin);
      expect(frameworkBack.last, isFalse);
      await tester.tap(find.text('Livre'));
      await tester.pumpAndSettle();
      expect(frameworkBack.last, isTrue);
      await awayFor(tester, const Duration(minutes: 5));
      await gesture();
      expect(k('lock-screen'), findsOneWidget);
      await tryCode(tester, _pin);
      expect(find.text('Page du livre'), findsOneWidget);
      expect(frameworkBack.last, isTrue);
      await gesture();
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets("un message de la page n'apparaît pas sur le verrou", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tryCode(tester, _pin);
      final messenger = ScaffoldMessenger.of(
        tester.element(find.text(_amount)),
      );
      await awayFor(tester, const Duration(minutes: 5));
      messenger.showSnackBar(
        const SnackBar(content: Text('Recette de 40,00 USD ajoutée.')),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('40,00'), findsNothing);
      await tester.pumpAndSettle();
    });
  });

  group('attente', () {
    testWidgets('compte à rebours, champ inactif, puis de nouveau actif', (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      for (var i = 0; i < 5; i++) {
        await tryCode(tester, _bad);
      }
      expect(find.text('Réessayez dans 30 s'), findsOneWidget);
      expect(tester.widget<TextField>(k('lock-pin')).enabled, isFalse);
      expect(tester.widget<FilledButton>(k('lock-open')).onPressed, isNull);
      // « Code oublié » reste possible.
      expect(
        tester.widget<TextButton>(k('lock-forgotten')).onPressed,
        isNotNull,
      );
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('Réessayez dans 29 s'), findsOneWidget);

      now = now.add(const Duration(seconds: 29));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.textContaining('Réessayez dans'), findsNothing);
      expect(tester.widget<TextField>(k('lock-pin')).enabled, isTrue);
      await tryCode(tester, _pin);
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets("due d'avant l'ouverture : montrée tout de suite", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      for (var i = 0; i < 5; i++) {
        await lock.tryPin('awa', _bad);
      }
      await pumpGate(tester);
      expect(find.text('Réessayez dans 30 s'), findsOneWidget);
    });
  });

  group('empreinte', () {
    setUp(() async {
      biometrics.isAvailable = true;
      await lock.enable('awa', _pin);
      await lock.setBiometrics('awa', true);
    });

    testWidgets('proposée une fois, reconnue : ouvert', (tester) async {
      biometrics.answers = [true];
      await pumpGate(tester);
      expect(biometrics.asked, 1);
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets('refusée : le code, et le bouton pour réessayer', (
      tester,
    ) async {
      await pumpGate(tester);
      expect(biometrics.asked, 1);
      expectLocked(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(biometrics.asked, 1);
      biometrics.answers = [true];
      await tester.ensureVisible(k('lock-biometrics'));
      await tester.tap(k('lock-biometrics'));
      await tester.pumpAndSettle();
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets('indisponible, ou pas voulue : pas de bouton', (tester) async {
      biometrics.isAvailable = false;
      await pumpGate(tester);
      expect(biometrics.asked, 0);
      expect(k('lock-biometrics'), findsNothing);

      biometrics.isAvailable = true;
      await lock.setBiometrics('awa', false);
      await tester.pumpWidget(const SizedBox());
      await pumpGate(tester);
      expect(biometrics.asked, 0);
      expect(k('lock-biometrics'), findsNothing);
    });

    testWidgets("ne lève pas une attente", (tester) async {
      for (var i = 0; i < 5; i++) {
        await lock.tryPin('awa', _bad);
      }
      biometrics.answers = [true];
      await pumpGate(tester);
      expect(biometrics.asked, 0);
      expect(k('lock-biometrics'), findsNothing);
      expectLocked(tester);
    });

    testWidgets("attente née pendant la demande : elle reste due", (
      tester,
    ) async {
      biometrics
        ..answers = [true]
        ..gate = Completer<void>();
      await pumpGate(tester);
      expect(biometrics.asked, 1);
      for (var i = 0; i < 5; i++) {
        await lock.tryPin('awa', _bad);
      }
      biometrics.gate!.complete();
      await tester.pumpAndSettle();
      expectLocked(tester);
      expect(find.text('Réessayez dans 30 s'), findsOneWidget);
    });

    testWidgets('la fenêtre du système, même longue, ne reverrouille pas', (
      tester,
    ) async {
      biometrics
        ..answers = [true]
        ..gate = Completer<void>();
      await pumpGate(tester);
      go(tester, [AppLifecycleState.inactive]);
      now = now.add(const Duration(minutes: 3));
      biometrics.gate!.complete();
      await tester.pump();
      go(tester, [AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
      expect(find.text(_amount), findsOneWidget);
    });

    testWidgets("pas demandée tant que l'application n'est pas devant", (
      tester,
    ) async {
      await tester.pumpWidget(const SizedBox());
      await leave(tester);
      await pumpGate(tester);
      expect(biometrics.asked, 0);
      await comeBack(tester);
      expect(biometrics.asked, 1);
    });
  });

  group('« Code oublié »', () {
    Future<void> tapForgotten(WidgetTester tester) async {
      await tester.ensureVisible(k('lock-forgotten'));
      await tester.tap(k('lock-forgotten'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    testWidgets("explique d'abord ; « Annuler » ne change rien", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpGate(tester);
      await tapForgotten(tester);
      expect(find.text('Code oublié ?'), findsOneWidget);
      expect(find.textContaining('mot de passe'), findsOneWidget);
      expect(
        find.textContaining('Un formulaire en cours de saisie sera perdu.'),
        findsOneWidget,
      );
      await tester.tap(k('forgotten-no'));
      await tester.pumpAndSettle();
      expect(forgotten, isEmpty);
      expect(k('lock-screen'), findsOneWidget);

      // Retour ferme la question, pas la page dessous.
      await tapForgotten(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Code oublié ?'), findsNothing);
      expect(k('lock-screen'), findsOneWidget);

      await tapForgotten(tester);
      await tester.tap(k('forgotten-yes'));
      await tester.pumpAndSettle();
      expect(forgotten, ['oui']);
    });

    testWidgets("déconnexion manquée : dite, et à refaire", (tester) async {
      await lock.enable('awa', _pin);
      onForgotten = (_) async =>
          throw const LockException("La déconnexion n'a pas abouti.");
      await pumpGate(tester);
      await tapForgotten(tester);
      await tester.tap(k('forgotten-yes'));
      await tester.pumpAndSettle();
      expect(find.text("La déconnexion n'a pas abouti."), findsOneWidget);
      expectLocked(tester);
      expect(
        tester.widget<TextButton>(k('lock-forgotten')).onPressed,
        isNotNull,
      );
    });
  });

  for (final (size, scale) in [
    (const Size(400, 800), 1.6),
    (const Size(400, 400), 1.6),
    (const Size(1200, 800), 1.0),
  ]) {
    testWidgets('$size, texte $scale : tout tient, cibles de 48 px', (
      tester,
    ) async {
      biometrics.isAvailable = true;
      await lock.enable('awa', _pin);
      await lock.setBiometrics('awa', true);
      await pumpGate(tester, size: size, textScale: scale);
      for (final key in ['lock-open', 'lock-biometrics', 'lock-forgotten']) {
        await tester.ensureVisible(k(key));
        expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(k('lock-forgotten'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(k('forgotten-yes')).height,
        greaterThanOrEqualTo(48),
      );
    });
  }
}
