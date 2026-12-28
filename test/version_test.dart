import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:yaml/yaml.dart';

import 'package:livre_de_caisse/domain/app_version.dart';
import 'package:livre_de_caisse/domain/release_info.dart';

/// Un seul numéro, celui de `pubspec.yaml`, sur les quatre plateformes.
void main() {
  String read(String path) => File(path).readAsStringSync();

  test("le numéro de l'application est celui de pubspec.yaml", () {
    final pubspec = loadYaml(read('pubspec.yaml')) as YamlMap;
    expect('$appVersion+$appBuild', pubspec['version']);
  });

  test('versions.json porte ce numéro, sans aucun fichier', () {
    // Les liens et les empreintes viennent de tool/versions.dart.
    final release = ReleaseInfo.parse(read('web/versions.json'))!;
    expect(release.version, appVersion);
    expect(release.build, appBuild);
    expect(jsonDecode(read('web/versions.json'))['files'], {
      'android': null,
      'macos': null,
      'windows': null,
    });
  });

  test('Android prend le numéro de Flutter', () {
    final lines = read('android/app/build.gradle.kts')
        .split('\n')
        .map((l) => l.trim());
    expect(lines.where((l) => l.startsWith('versionCode')), [
      'versionCode = flutter.versionCode',
    ]);
    expect(lines.where((l) => l.startsWith('versionName')), [
      'versionName = flutter.versionName',
    ]);
  });

  test('Mac prend le numéro de Flutter', () {
    final dict = XmlDocument.parse(read('macos/Runner/Info.plist'))
        .rootElement
        .childElements
        .single;
    String? value(String key) => dict.childElements
        .firstWhere((e) => e.innerText == key)
        .nextElementSibling
        ?.innerText;
    expect(value('CFBundleShortVersionString'), r'$(FLUTTER_BUILD_NAME)');
    expect(value('CFBundleVersion'), r'$(FLUTTER_BUILD_NUMBER)');
    expect(
      read('macos/Runner/Configs/AppInfo.xcconfig'),
      isNot(
        contains(RegExp('FLUTTER_BUILD|MARKETING_VERSION|PROJECT_VERSION')),
      ),
    );
  });

  test('Windows prend le numéro de Flutter', () {
    final rc = read('windows/runner/Runner.rc');
    for (final line in [
      '#define VERSION_AS_NUMBER FLUTTER_VERSION_MAJOR,FLUTTER_VERSION_MINOR,'
          'FLUTTER_VERSION_PATCH,FLUTTER_VERSION_BUILD',
      '#define VERSION_AS_STRING FLUTTER_VERSION',
      ' FILEVERSION VERSION_AS_NUMBER',
      ' PRODUCTVERSION VERSION_AS_NUMBER',
      '            VALUE "FileVersion", VERSION_AS_STRING "\\0"',
      '            VALUE "ProductVersion", VERSION_AS_STRING "\\0"',
    ]) {
      expect(rc.split(RegExp(r'\r?\n')), contains(line));
    }
    // Sans ces définitions, Runner.rc retombe sur 1.0.0.
    final cmake = read('windows/runner/CMakeLists.txt');
    expect(cmake, contains(r'FLUTTER_VERSION=\"${FLUTTER_VERSION}\"'));
    for (final part in ['MAJOR', 'MINOR', 'PATCH', 'BUILD']) {
      expect(
        cmake,
        contains('FLUTTER_VERSION_$part=\${FLUTTER_VERSION_$part}'),
      );
    }
  });
}
