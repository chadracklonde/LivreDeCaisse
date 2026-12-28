import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/update_check.dart';
import 'package:livre_de_caisse/domain/release_info.dart';

import '../helpers/releases.dart';

void main() {
  late FakeSite site;
  setUp(() => site = FakeSite(body: releaseBody()));

  Matcher ready(String version, {bool postponed = false}) => isA<UpdateReady>()
      .having((s) => s.release.version, 'version', version)
      .having((s) => s.postponed, 'postponed', postponed);

  test('plus récente : prête ; même numéro : à jour', () async {
    expect(await site.check().check(), ready('0.9.0'));
    expect(await site.check(build: 9).check(force: true), isA<UpToDate>());
  });

  test(
    'plus récente, mais sans fichier ici : ni « à jour », ni prête',
    () async {
      site.body = releaseBody(platforms: ['macos']);
      Matcher noFile() => isA<UpdateWithoutFile>().having(
        (s) => s.release.version,
        'version',
        '0.9.0',
      );
      final check = site.check();
      expect(await check.check(), noFile());
      // Un échec ne la fait pas oublier non plus.
      site.offline = true;
      expect(await check.check(force: true), isA<UpdateUnknown>());
      expect(await check.check(), noFile());
      // Même numéro, sans fichier : rien ne manque.
      expect(await site.check(build: 9).check(), isA<UpToDate>());
    },
  );

  test('adresse du site, sans rien ajouter à la demande', () async {
    await site.check().check();
    await site.check(platform: AppPlatform.web).check(force: true);
    expect(site.requests.map((r) => '${r.url}'), [
      'https://livredecaissertcmali.web.app/versions.json',
      '/versions.json',
    ]);
    for (final r in site.requests) {
      expect(r.method, 'GET');
      expect(r.headers, isEmpty);
      expect(r.contentLength, 0);
    }
  });

  group('« je ne sais pas » reste « je ne sais pas »', () {
    test('hors ligne', () async {
      site.offline = true;
      expect(await site.check().check(), isA<UpdateUnknown>());
    });

    test('erreur 404, même avec un contenu lisible', () async {
      site.status = 404;
      expect(await site.check().check(), isA<UpdateUnknown>());
    });

    test("la page d'accueil à la place du fichier", () async {
      site.body = '<!DOCTYPE html><html></html>';
      final check = site.check();
      expect(await check.check(), isA<UpdateUnknown>());
      // Encore vrai le même jour, sans nouvelle demande.
      expect(await check.check(), isA<UpdateUnknown>());
      expect(site.requests, hasLength(1));
    });

    test('octets illisibles', () async {
      site.body = '\u0000\uFFFD{';
      expect(await site.check().check(), isA<UpdateUnknown>());
    });

    test("un échec n'est pas masqué par un ancien « à jour »", () async {
      final check = site.check(build: 9);
      expect(await check.check(), isA<UpToDate>());
      site.offline = true;
      expect(await check.check(force: true), isA<UpdateUnknown>());
      expect(await check.check(), isA<UpdateUnknown>());
    });
  });

  test('un échec ne fait pas oublier une version déjà annoncée', () async {
    final check = site.check();
    await check.check();
    site.offline = true;
    expect(await check.check(force: true), isA<UpdateUnknown>());
    expect(await check.check(), ready('0.9.0'));
  });

  testWidgets('dix secondes au plus', (tester) async {
    site.gate = Completer<void>().future;
    UpdateState? state;
    unawaited(site.check().check().then((s) => state = s));
    await tester.pump(const Duration(seconds: 9));
    expect(state, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(state, isA<UpdateUnknown>());
  });

  group('une demande par jour au plus', () {
    test(
      'entre-temps, la dernière réponse, même après un redémarrage',
      () async {
        expect(await site.check().check(), ready('0.9.0'));
        site.now = site.now.add(const Duration(hours: 23));
        expect(await site.check().check(), ready('0.9.0'));
        expect(site.requests, hasLength(1));
        site.now = site.now.add(const Duration(hours: 1));
        await site.check().check();
        expect(site.requests, hasLength(2));
      },
    );

    test('une fois la mise à jour faite, elle ne se dit plus', () async {
      await site.check().check();
      expect(await site.check(build: 9).check(), isA<UpToDate>());
      expect(site.requests, hasLength(1));
    });

    test('un échec compte aussi', () async {
      site.offline = true;
      final check = site.check();
      await check.check();
      await check.check();
      expect(site.requests, hasLength(1));
    });

    test('demandé par la personne : tout de suite', () async {
      final check = site.check();
      await check.check();
      site.body = releaseBody(version: '1.0.0', build: 10);
      expect(await check.check(force: true), ready('1.0.0'));
      expect(await check.check(), ready('1.0.0'));
      expect(site.requests, hasLength(2));
    });

    test('deux demandes en même temps : une seule part', () async {
      final gate = Completer<void>();
      site.gate = gate.future;
      final check = site.check();
      final states = Future.wait([check.check(), check.check(force: true)]);
      await pumpEventQueue();
      final late = check.check();
      gate.complete();
      expect([...await states, await late], everyElement(ready('0.9.0')));
      expect(site.requests, hasLength(1));
    });

    test("horloge reculée : pas d'attente sans fin", () async {
      final check = site.check();
      await check.check();
      site.now = site.now.subtract(const Duration(days: 300));
      await check.check();
      expect(site.requests, hasLength(2));
    });

    test("mémoire refusée : la limite tient jusqu'à la fermeture", () async {
      for (final prefs in <Future<SharedPreferences> Function()>[
        () async => throw StateError('absente'),
        () async => site.prefs..throws = true,
      ]) {
        site.requests.clear();
        final check = site.check(prefs: prefs);
        expect(await check.check(), ready('0.9.0'));
        expect(await check.check(), ready('0.9.0'));
        expect(site.requests, hasLength(1));
      }
    });

    test('mémoire abîmée : comme vide', () async {
      await site.prefs.setString(updateCheckKey, '{"at":"hier"');
      expect(await site.check().check(), ready('0.9.0'));
    });
  });

  group('« Plus tard »', () {
    test('tait cette version sept jours', () async {
      final check = site.check();
      final state = await check.check() as UpdateReady;
      await check.later(state.release);
      expect(await check.check(), ready('0.9.0', postponed: true));
      expect(await site.check().check(), ready('0.9.0', postponed: true));
      site.now = site.now.add(const Duration(days: 6, hours: 23));
      expect(await check.check(), ready('0.9.0', postponed: true));
      site.now = site.now.add(const Duration(hours: 1));
      expect(await check.check(), ready('0.9.0'));
    });

    test('pas la suivante', () async {
      final check = site.check();
      final state = await check.check() as UpdateReady;
      await check.later(state.release);
      site.body = releaseBody(version: '1.0.0', build: 10);
      site.now = site.now.add(const Duration(days: 1));
      expect(await check.check(), ready('1.0.0'));
    });
  });
}
