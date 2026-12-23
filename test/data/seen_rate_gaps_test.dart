import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/seen_rate_gaps.dart';

import '../helpers/flaky_prefs.dart';

const _key = 'vu_ecarts_taux_w1_dir';

void main() {
  late FlakyPrefs prefs;
  final d0 = DateTime.utc(2026, 12, 22, 12);
  DateTime after(int days) => d0.add(Duration(days: days));

  setUp(() => prefs = FlakyPrefs());

  SeenRateGaps gaps({String uid = 'dir', String ws = 'w1'}) =>
      SeenRateGaps(uid: uid, workspaceId: ws, prefs: () async => prefs);

  /// Une nouvelle ouverture de l'application.
  Future<SeenRateGaps> reopened({String uid = 'dir', String ws = 'w1'}) async {
    await prefs.reload();
    final s = gaps(uid: uid, ws: ws);
    await s.load();
    return s;
  }

  test('marqué puis démarqué : retenu sur l\'appareil', () async {
    final s = gaps();
    var notified = 0;
    s.addListener(() => notified++);
    expect((s.loaded, s.isSeen('p1')), (false, false));
    await s.load();
    expect((s.loaded, notified), (true, 1));
    await s.mark('p1', d0);
    expect((s.isSeen('p1'), (await reopened()).isSeen('p1')), (true, true));
    expect(notified, 2);
    expect(prefs.device.keys, [_key]);
    expect(jsonDecode(prefs.device[_key]! as String), {
      'p1': d0.millisecondsSinceEpoch,
    });
    await s.unmark('p1');
    expect((s.isSeen('p1'), (await reopened()).isSeen('p1')), (false, false));
    expect(notified, 3);
  });

  test('une liste par personne et par espace', () async {
    await gaps().mark('p1', d0);
    expect((await reopened(uid: 'fin')).isSeen('p1'), isFalse);
    expect((await reopened(ws: 'w2')).isSeen('p1'), isFalse);
    expect((await reopened()).isSeen('p1'), isTrue);
  });

  test(
    'marquer avant la fin du chargement garde ce qui était déjà vu',
    () async {
      await gaps().mark('p1', d0);
      final s = gaps();
      await s.mark('p2', d0);
      expect((s.isSeen('p1'), s.isSeen('p2')), (true, true));
    },
  );

  test('rétention : renouvelé tant que le paiement est là, sinon oublié après '
      '30 jours', () async {
    final s = gaps();
    await s.mark('p1', d0);
    await s.mark('p2', d0);
    await s.keepAlive(['p1'], after(30));
    expect((s.isSeen('p1'), s.isSeen('p2')), (true, true));
    await s.keepAlive(['p1'], after(31));
    expect((s.isSeen('p1'), s.isSeen('p2')), (true, false));
    await s.keepAlive(['p1'], after(62));
    expect(s.isSeen('p1'), isTrue);
    final again = await reopened();
    expect((again.isSeen('p1'), again.isSeen('p2')), (true, false));
  });

  test('un paiement présent mais jamais vu n\'est pas marqué', () async {
    final s = gaps();
    await s.mark('p1', d0);
    await s.keepAlive(['p1', 'p2'], after(31));
    expect((s.isSeen('p1'), s.isSeen('p2')), (true, false));
  });

  test('marque de moins d\'un jour : ni écriture ni avis', () async {
    final s = gaps();
    await s.mark('p1', d0);
    prefs.device.clear();
    var notified = 0;
    s.addListener(() => notified++);
    await s.keepAlive(['p1'], d0.add(const Duration(hours: 23)));
    await s.keepAlive([], d0.add(const Duration(hours: 23)));
    expect((notified, prefs.device.isEmpty), (0, true));
  });

  test(
    'marque datée du futur (horloge corrigée) : elle finit par expirer',
    () async {
      final s = gaps();
      await s.mark('p1', after(1000));
      await s.keepAlive([], d0);
      expect(s.isSeen('p1'), isTrue);
      await s.keepAlive([], after(31));
      expect(s.isSeen('p1'), isFalse);
    },
  );

  test('300 marques au plus : la plus ancienne sort', () async {
    final s = gaps();
    for (var i = 0; i <= 300; i++) {
      await s.mark('m$i', d0.add(Duration(minutes: i)));
    }
    expect(
      (s.isSeen('m0'), s.isSeen('m1'), s.isSeen('m300')),
      (false, true, true),
    );
    // Horloge reculée : ce qu'on vient de marquer n'est pas ce qui sort.
    await s.mark('recule', after(-10));
    expect((s.isSeen('recule'), s.isSeen('m1')), (true, false));
    final again = await reopened();
    expect(
      (again.isSeen('recule'), again.isSeen('m1'), again.isSeen('m2')),
      (true, false, true),
    );
  });

  test('mémoire illisible : rien de vu, sans erreur', () async {
    for (final text in ['{pas un objet', '["p1"]', '{"p1":"hier"}']) {
      prefs.device[_key] = text;
      final s = await reopened();
      expect((s.loaded, s.isSeen('p1')), (true, false), reason: text);
    }
    final none = SeenRateGaps(
      uid: 'dir',
      workspaceId: 'w1',
      prefs: () async => throw StateError('pas de mémoire'),
    );
    await none.load();
    expect((none.loaded, none.isSeen('p1')), (true, false));
    // Sans mémoire durable, « vu » vaut au moins pour cette ouverture.
    await none.mark('p1', d0);
    expect(none.isSeen('p1'), isTrue);
  });

  test('écriture refusée : vu pour cette ouverture, sans erreur', () async {
    prefs.throws = true;
    final s = gaps();
    await s.mark('p1', d0);
    expect(s.isSeen('p1'), isTrue);
    expect((await reopened()).isSeen('p1'), isFalse);
  });

  test('fermée pendant le chargement : aucun avis', () async {
    final s = gaps();
    final loading = s.load();
    s.dispose();
    await loading;
    await s.mark('p1', d0);
    await s.unmark('p1');
  });

  test('avec la vraie mémoire', () async {
    SharedPreferences.setMockInitialValues({});
    await SeenRateGaps(uid: 'u', workspaceId: 'w').mark('p1', d0);
    final again = SeenRateGaps(uid: 'u', workspaceId: 'w');
    await again.load();
    expect(again.isSeen('p1'), isTrue);
  });
}
