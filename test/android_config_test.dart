import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'package:livre_de_caisse/data/app_preview.dart';

/// Ce que la lecture d'empreinte exige d'Android : sans cela, elle échoue sans
/// rien dire, ou l'application s'arrête sur les anciens téléphones.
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
