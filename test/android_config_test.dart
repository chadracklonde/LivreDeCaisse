import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'package:livre_de_caisse/data/app_preview.dart';
import 'package:livre_de_caisse/data/device_reminders.dart'
    show notificationIcon;

/// Ce que l'empreinte et les rappels exigent d'Android : sans cela, ils échouent
/// sans rien dire, ou l'application s'arrête sur les anciens téléphones.
void main() {
  const main = 'android/app/src/main';

  test("l'activité accepte la fenêtre d'empreinte", () {
    final code = File(
      '$main/kotlin/cd/maniemalibertes/livredecaisse/MainActivity.kt',
    ).readAsStringSync();
    expect(code, contains('class MainActivity : FlutterFragmentActivity()'));
  });

  test("l'aperçu des applications ouvertes peut être caché", () {
    final code = File(
      '$main/kotlin/cd/maniemalibertes/livredecaisse/MainActivity.kt',
    ).readAsStringSync();
    // Le même canal que côté Dart, sinon l'appel se perd sans rien dire.
    expect(code, contains('"${appPreviewChannel.name}"'));
    expect(code, contains('"hide" ->'));
    expect(code, contains('Build.VERSION_CODES.TIRAMISU'));
    expect(code, contains('setRecentsScreenshotEnabled(!hidden)'));
    expect(code, contains('addFlags(WindowManager.LayoutParams.FLAG_SECURE)'));
    expect(
      code,
      contains('clearFlags(WindowManager.LayoutParams.FLAG_SECURE)'),
    );
  });

  test('le manifeste demande USE_BIOMETRIC', () {
    final manifest = XmlDocument.parse(
      File('$main/AndroidManifest.xml').readAsStringSync(),
    );
    expect(
      manifest.rootElement
          .findElements('uses-permission')
          .map((e) => e.getAttribute('android:name')),
      contains('android.permission.USE_BIOMETRIC'),
    );
  });

  group('rappels', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final manifest = XmlDocument.parse(
      File('$main/AndroidManifest.xml').readAsStringSync(),
    ).rootElement;

    test('compileSdk 37 et « desugaring »', () {
      expect(
        gradle,
        contains(RegExp(r'^\s*compileSdk = 37$', multiLine: true)),
      );
      expect(gradle, contains('isCoreLibraryDesugaringEnabled = true'));
      expect(
        gradle,
        contains(
          'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")',
        ),
      );
    });

    test("autorisations : pas d'alarme exacte", () {
      final asked = [
        for (final e in manifest.findElements('uses-permission'))
          e.getAttribute('android:name'),
      ];
      expect(
        asked,
        containsAll([
          'android.permission.POST_NOTIFICATIONS',
          'android.permission.RECEIVE_BOOT_COMPLETED',
        ]),
      );
      expect(asked, isNot(contains('android.permission.SCHEDULE_EXACT_ALARM')));
      expect(asked, isNot(contains('android.permission.USE_EXACT_ALARM')));
    });

    test('les deux récepteurs du paquet, non exportés', () {
      final receivers = {
        for (final e
            in manifest.getElement('application')!.findElements('receiver'))
          e.getAttribute('android:name')!.split('.').last: e,
      };
      expect(receivers.keys, {
        'ScheduledNotificationReceiver',
        'ScheduledNotificationBootReceiver',
      });
      for (final MapEntry(key: name, value: e) in receivers.entries) {
        expect(
          e.getAttribute('android:name'),
          'com.dexterous.flutterlocalnotifications.$name',
        );
        expect(e.getAttribute('android:exported'), 'false');
      }
      // Sans eux, un redémarrage ou une mise à jour perd tous les rappels.
      expect(
        [
          for (final a
              in receivers['ScheduledNotificationBootReceiver']!
                  .findAllElements('action'))
            a.getAttribute('android:name'),
        ],
        containsAll([
          'android.intent.action.BOOT_COMPLETED',
          'android.intent.action.MY_PACKAGE_REPLACED',
        ]),
      );
    });

    test("l'icône existe et survit à la version « release »", () {
      expect(
        File('$main/res/drawable/$notificationIcon.xml').existsSync(),
        isTrue,
      );
      // Citée seulement côté Dart : Android la croirait inutile.
      final keep = XmlDocument.parse(
        File('$main/res/raw/keep.xml').readAsStringSync(),
      ).rootElement;
      expect(keep.getAttribute('tools:keep'), '@drawable/$notificationIcon');
    });
  });

  for (final folder in ['values', 'values-night']) {
    test('$folder : thèmes AppCompat', () {
      final styles = XmlDocument.parse(
        File('$main/res/$folder/styles.xml').readAsStringSync(),
      ).rootElement.findElements('style');
      expect({
        for (final s in styles) s.getAttribute('name'),
      }, containsAll(['LaunchTheme', 'NormalTheme']));
      for (final s in styles) {
        expect(s.getAttribute('parent'), startsWith('Theme.AppCompat'));
      }
    });
  }
}
