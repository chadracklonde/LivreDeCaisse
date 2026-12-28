import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;

import 'package:livre_de_caisse/domain/app_version.dart';
import 'package:livre_de_caisse/domain/crash_report.dart';
import 'package:livre_de_caisse/domain/release_info.dart';

final _now = DateTime.utc(2026, 12, 28, 9);

CrashReport? _of(
  Object error, [
  String stack = '',
  AppPlatform platform = AppPlatform.android,
]) => crashReportOf(
  error,
  StackTrace.fromString(stack),
  now: _now,
  platform: platform,
);

/// Erreur dont tout ce qui peut parler parle.
class _Talkative implements Exception {
  @override
  String toString() => 'Client Dupont, 1 500 \$';
}

void main() {
  test('le type et la version, jamais le message', () {
    final r = _of(Exception('Client Dupont, 1 500 \$'))!;
    expect(r.toMap(), {
      'at': _now.millisecondsSinceEpoch,
      'version': appVersion,
      'platform': 'android',
      'type': '_Exception',
      'stack': '',
      'count': 1,
    });
    expect(_of(_Talkative())!.type, '_Talkative');
    expect(_of('Client Dupont')!.type, 'String');
    expect(_of(StateError('1 500 \$'))!.type, 'StateError');
  });

  test('pile de Dart : les endroits du programme, rien autour', () {
    final r = _of(StateError('x'), r'''
Bad state: Client Dupont, 1 500 $
#0      PaymentForm._save (package:livre_de_caisse/ui/payment_form.dart:120:7)
#1      Client Dupont (package:livre_de_caisse/ui/a.dart:3)
#2      main (file:///C:/Users/Jeanne/app/lib/main.dart:10:3)
#3      lire (C:\Users\Jeanne\package:rien)
<asynchronous suspension>
#4      _rootRun (dart:async/zone.dart:1399:13)
#5      _dispatch (dart:ui/platform_dispatcher.dart:88)
#6      x (/home/jeanne/.pub-cache/hosted/pub.dev/http/lib/a.dart:1:2)
package:Dupont 1500
''')!;
    expect(r.stack.split('\n'), [
      'package:livre_de_caisse/ui/payment_form.dart:120:7',
      'package:livre_de_caisse/ui/a.dart:3',
      'dart:async/zone.dart:1399:13',
      'dart:ui/platform_dispatcher.dart:88',
    ]);
    final sent = jsonEncode(r.toMap());
    for (final word in ['Dupont', '500', 'Jeanne', 'jeanne', 'Users']) {
      expect(sent, isNot(contains(word)));
    }
  });

  test('pile du site, dans chaque navigateur', () {
    final r = _of(StateError('x'), '''
Error: Client Dupont
    at Object.a (https://livredecaissertcmali.web.app/main.dart.js:1234:56)
    at https://livredecaissertcmali.web.app/main.dart.js:7:8
b@https://livredecaissertcmali.web.app/main.dart.js:9:10
c@https://livredecaissertcmali.web.app/autre.js?nom=Dupont:1:2
''', AppPlatform.web)!;
    expect(r.stack.split('\n'), [
      'main.dart.js:1234:56',
      'main.dart.js:7:8',
      'main.dart.js:9:10',
    ]);
  });

  test('30 lignes et 4 000 caractères au plus', () {
    final short = [
      for (var i = 1; i <= 50; i++) '#$i f (package:a/b.dart:$i:1)',
    ].join('\n');
    expect(_of(StateError(''), short)!.stack.split('\n'), hasLength(30));
    final long = [
      for (var i = 1; i <= 50; i++) '#$i f (package:a/${'b' * 300}.dart:$i:1)',
    ].join('\n');
    final stack = _of(StateError(''), long)!.stack;
    expect(stack.length, lessThanOrEqualTo(4000));
    // Aucune ligne coupée au milieu.
    for (final line in stack.split('\n')) {
      expect(line, endsWith(':1'));
    }
  });

  test('type trop long, vide ou aux signes inattendus', () {
    expect(crashTypeName('x' * 300), hasLength(100));
    expect(crashTypeName(''), 'inconnu');
    expect(crashTypeName('minified:aB<int>'), 'minified:aB<int>');
    expect(crashTypeName('A é @ "B"'), isNot(matches('[é@"]')));
  });

  group('panne attendue : pas un plantage', () {
    for (final code in [
      'unavailable',
      'network-request-failed',
      'deadline-exceeded',
      'permission-denied',
      'unauthenticated',
      'resource-exhausted',
      'quota-exceeded',
      'too-many-requests',
    ]) {
      test(code, () {
        expect(_of(FirebaseException(plugin: 'p', code: code)), isNull);
        expect(_of(PlatformException(code: code)), isNull);
      });
    }

    test('réseau et délai', () {
      expect(_of(TimeoutException('x')), isNull);
      expect(_of(const SocketException('x')), isNull);
      expect(_of(ClientException('x')), isNull);
    });

    test('une autre erreur du service en est un', () {
      final e = FirebaseException(plugin: 'p', code: 'invalid-argument');
      expect(_of(e)!.type, 'FirebaseException');
      expect(_of(PlatformException(code: 'x')), isNotNull);
    });
  });

  test('signature : le type et le haut de la pile, pas la version', () {
    const top = '#0 f (package:a/b.dart:1:1)';
    final r = _of(StateError('a'), top)!;
    expect(_of(StateError('b'), top)!.signature, r.signature);
    expect(_of(ArgumentError('a'), top)!.signature, isNot(r.signature));
    expect(
      _of(StateError('a'), '#0 f (package:a/b.dart:2:1)')!.signature,
      isNot(r.signature),
    );
    String deep(int last) => [
      for (var i = 0; i < 5; i++) '#$i f (package:a/b.dart:$i:1)',
      '#5 f (package:a/b.dart:$last:1)',
    ].join('\n');
    expect(
      _of(StateError('a'), deep(8))!.signature,
      _of(StateError('a'), deep(9))!.signature,
    );
  });

  group('relecture', () {
    final map = _of(StateError('a'), '#0 f (package:a/b.dart:1:1)')!.toMap();

    test('tout revient, avec la personne', () {
      final r = CrashReport.tryParse('awa_7_3', map)!;
      expect(r.toMap(), map);
      expect(r.id, 'awa_7_3');
      expect(r.uid, 'awa_7');
    });

    test('illisible : rien', () {
      for (final key in map.keys) {
        expect(CrashReport.tryParse('awa_0', {...map}..remove(key)), isNull);
      }
      expect(CrashReport.tryParse('awa_0', {...map, 'count': 1.5}), isNull);
      expect(CrashReport.tryParse('awa_0', {...map, 'at': 1e300}), isNull);
    });
  });

  test('groupes : signature et version, le plus récent en premier', () {
    CrashReport r(String id, int at, {String v = '1', String t = 'A'}) =>
        CrashReport(
          id: id,
          atMs: at,
          version: v,
          platform: 'web',
          type: t,
          stack: 's',
          count: at,
        );
    final groups = groupCrashReports([
      r('a_0', 1),
      r('b_0', 3),
      r('a_1', 5, v: '2'),
      r('a_2', 4, t: 'B'),
    ]);
    expect(
      [
        for (final g in groups) [for (final r in g) r.id],
      ],
      [
        ['a_1'],
        ['a_2'],
        ['b_0', 'a_0'],
      ],
    );
  });
}
