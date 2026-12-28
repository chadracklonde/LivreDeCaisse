import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/biometrics.dart';
import 'package:livre_de_caisse/data/device_reminders.dart';

/// Ce que l'installateur et le programme Windows promettent : une mise à jour
/// reconnue, sans administrateur, et des saisies jamais effacées.
void main() {
  String read(String path) => File(path).readAsStringSync();
  final iss = read('windows/installateur.iss');
  final code = [
    for (final line in iss.split(RegExp(r'\r?\n')))
      if (!line.startsWith(';')) line,
  ].join('\n');

  String setting(String key) {
    final found = RegExp('^$key=(.*)\$', multiLine: true).allMatches(code);
    expect(found, hasLength(1), reason: key);
    return found.single[1]!;
  }

  test("l'installateur garde son identité", () {
    // Changé, l'ancienne version resterait à côté de la nouvelle.
    expect(setting('AppId'), '{{BD6F7BA2-2FD3-49EC-8EC4-82627D9DB669}');
  });

  test('par personne, sans administrateur, 64 bits, en français', () {
    expect(setting('PrivilegesRequired'), 'lowest');
    expect(code, isNot(contains('PrivilegesRequiredOverridesAllowed')));
    expect(setting('ArchitecturesAllowed'), 'x64compatible');
    expect(setting('ArchitecturesInstallIn64BitMode'), 'x64compatible');
    expect('MessagesFile:'.allMatches(code), hasLength(1));
    expect(code, contains(r'MessagesFile: "compiler:Languages\French.isl"'));
    expect(setting('AppPublisher'), 'Radio Maniema Libertés');
  });

  test('version reçue, jamais écrite', () {
    expect(code, contains('#ifndef Version\n  #error'));
    expect(setting('AppVersion'), '{#Version}');
    expect(setting('VersionInfoVersion'), '{#Version}');
    expect(setting('OutputBaseFilename'), 'Livre-de-Caisse-{#Version}-Setup');
    expect(code, isNot(contains(RegExp(r'\d+\.\d+\.\d+'))));
    expect(code, isNot(contains('#define')));
  });

  test("verrou commun avec le programme, posé avant d'ouvrir", () {
    final cpp = read('windows/runner/main.cpp');
    expect(cpp, contains('kMutexName[] = L"${setting('AppMutex')}"'));
    expect(cpp, contains('CreateMutexW(nullptr, FALSE, kMutexName)'));
    expect(
      cpp.indexOf('if (!TakeOverOrShowExisting())'),
      allOf(isPositive, lessThan(cpp.indexOf('CoInitializeEx'))),
    );
    // La fenêtre cherchée est bien la nôtre.
    expect(cpp, contains('window.Create(kWindowTitle,'));
    final window = RegExp(r'kWindowClass(?:Name)?\[\] = (L"\w+")');
    expect(
      window.firstMatch(cpp)![1],
      window.firstMatch(read('windows/runner/win32_window.cpp'))![1],
    );
  });

  test('installateur lu en UTF-8 : il commence par sa marque', () {
    // Sans elle, Inno Setup lit les accents dans la langue de la machine.
    expect(File('windows/installateur.iss').readAsBytesSync().take(3), [
      0xEF,
      0xBB,
      0xBF,
    ]);
  });

  test('un essai fermé sans rien essayer ne passe pas pour réussi', () {
    // La seconde copie de l'application se ferme avec le code 0.
    expect(
      read('tool/essai_hors_ligne.dart'),
      contains(r"_say('ESSAI REUSSI : $mode');"),
    );
    final offline = read('tool/essai_hors_ligne.ps1');
    for (final line in [
      'ESSAI REUSSI : ecrire',
      'ESSAI REUSSI : rouvrir',
      'ESSAI REUSSI : relire',
      'HORS LIGNE REUSSI',
      'DECONNEXION REUSSIE',
    ]) {
      expect(offline, contains("'$line'"));
    }
    expect(offline, contains(r'$lignes -cnotcontains $ligne'));
    final setup = read('tool/essai_installateur.ps1');
    expect(setup, contains(r'-ccontains "ESSAI REUSSI : $mode"'));
    for (final mode in ['laisser', 'retrouver']) {
      expect(setup, contains("Essai '$mode'"));
    }
  });

  test("les données de l'application ne sont jamais effacées", () {
    expect(code, isNot(contains('[UninstallDelete]')));
    expect(code, isNot(contains('[UninstallRun]')));
    expect(code, isNot(contains('[Code]')));
    expect(code.toLowerCase(), isNot(contains('appdata')));
    final deleted = RegExp(
      r'^\[InstallDelete\]\n((?:[^\[\n].*\n|\n)*)',
      multiLine: true,
    ).firstMatch(code)![1]!;
    expect(deleted.trim(), r'Type: filesandordirs; Name: "{app}\data"');
  });

  test('Windows nomme la radio, pas un identifiant technique', () {
    final rc = read('windows/runner/Runner.rc');
    // Nomme aussi le dossier des données : ne plus le changer.
    expect(rc, contains(r'VALUE "CompanyName", "Radio Maniema Libertés" "\0"'));
    expect(rc, contains('#pragma code_page(65001)'));
    expect(rc, isNot(contains('cd.maniemalibertes')));
  });

  test('avertissements bloquants, sauf un paquet nommé', () {
    final cmake = read('windows/CMakeLists.txt');
    expect(cmake, contains('/W4 /WX /wd4100)'));
    expect('_SILENCE_'.allMatches(cmake), hasLength(1));
    expect(
      cmake,
      contains(
        'target_compile_definitions(local_auth_windows_plugin PRIVATE\n'
        '  _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)',
      ),
    );
  });

  group('sans empreinte ni rappel (cahier, §4.15)', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('empreinte : jamais proposée', () async {
      const biometrics = LocalAuthBiometrics();
      expect(await biometrics.available(), isFalse);
      expect(await biometrics.ask(), isFalse);
    });

    test('rappels : non pris en charge', () async {
      const reminders = LocalNotifications();
      expect(await reminders.access(), ReminderAccess.unsupported);
      expect(await reminders.request(), ReminderAccess.unsupported);
    });
  });
}
