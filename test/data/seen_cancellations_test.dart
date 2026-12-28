import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/seen_cancellations.dart';

import '../domain/payment_fixtures.dart';
import '../helpers/flaky_prefs.dart';

void main() {
  late FlakyPrefs prefs;

  setUp(() => prefs = FlakyPrefs());

  SeenCancellations seen({String uid = 'dir', String ws = 'w1'}) =>
      SeenCancellations(uid: uid, workspaceId: ws, prefs: () async => prefs);

  test('300 annulations lues au plus', () => expect(cancelledLimit, 300));

  test('vu : retenu sur l\'appareil, y compris après un redémarrage', () async {
    final s = seen();
    var notified = 0;
    s.addListener(() => notified++);
    expect(s.loaded, isFalse);
    await s.load();
    expect((s.loaded, s.isSeen('a'), notified), (true, false, 1));
    await s.markSeen(['a'], keep: ['a', 'b']);
    expect((s.isSeen('a'), s.isSeen('b'), notified), (true, false, 2));
    expect(prefs.device.keys, ['vu_annulations_w1_dir']);

    await prefs.reload();
    final again = seen();
    await again.load();
    expect((again.isSeen('a'), again.isSeen('b')), (true, false));
  });

  test('une liste par personne et par espace', () async {
    await seen().markSeen(['a'], keep: ['a']);
    for (final other in [seen(uid: 'fin'), seen(ws: 'w2')]) {
      await other.load();
      expect(other.isSeen('a'), isFalse);
    }
  });

  test(
    'marquer avant la fin du chargement garde ce qui était déjà vu',
    () async {
      await seen().markSeen(['a'], keep: ['a']);
      final s = seen();
      await s.markSeen(['b'], keep: ['a', 'b']);
      expect((s.isSeen('a'), s.isSeen('b')), (true, true));
    },
  );

  test('sorties de la fenêtre : oubliées', () async {
    final s = seen();
    await s.markSeen(['a', 'b'], keep: ['a', 'b']);
    await s.markSeen(['c'], keep: ['b', 'c']);
    expect(s.ids, unorderedEquals(['b', 'c']));
    final again = seen();
    await again.load();
    expect(again.ids, unorderedEquals(['b', 'c']));
  });

  test('rien de nouveau : ni écriture ni avis', () async {
    final s = seen();
    await s.markSeen(['a'], keep: ['a']);
    prefs.device.clear();
    var notified = 0;
    s.addListener(() => notified++);
    await s.markSeen(['a'], keep: ['a']);
    expect((notified, prefs.device.isEmpty), (0, true));
  });

  test('mémoire illisible : tout est à voir, sans erreur', () async {
    prefs.device['vu_annulations_w1_dir'] = '{pas une liste';
    await prefs.reload();
    final corrupt = seen();
    await corrupt.load();
    expect((corrupt.loaded, corrupt.isSeen('a')), (true, false));

    final none = SeenCancellations(
      uid: 'dir',
      workspaceId: 'w1',
      prefs: () async => throw StateError('pas de mémoire'),
    );
    await none.load();
    expect((none.loaded, none.isSeen('a')), (true, false));
    // Sans mémoire durable, « vu » vaut au moins pour cette ouverture.
    await none.markSeen(['a'], keep: ['a']);
    expect(none.isSeen('a'), isTrue);
  });

  test('écriture refusée : vu pour cette ouverture, sans erreur', () async {
    prefs.throws = true;
    final s = seen();
    await s.markSeen(['a'], keep: ['a']);
    expect(s.isSeen('a'), isTrue);
  });

  test('fermée pendant le chargement : aucun avis', () async {
    final s = seen();
    final loading = s.load();
    s.dispose();
    await loading;
    await s.markSeen(['a'], keep: ['a']);
  });

  test('à voir : ni les siennes, ni celles d\'avant la fenêtre', () async {
    final now = DateTime.utc(2026, 12, 22, 12);
    final s = seen();
    final list = [
      pay(id: 'autre', cancelled: true),
      pay(id: 'sienne', cancelled: true, cancelledByUid: 'dir'),
      pay(
        id: 'vieille',
        cancelled: true,
        // L'appareil dit hier, le serveur il y a plus de 30 jours.
        cancelledAtMs: now.millisecondsSinceEpoch,
        cancelStampedAt: now.subtract(const Duration(days: 31)),
      ),
      pay(
        id: 'reculee',
        cancelled: true,
        // Horloge reculée : c'est l'heure du serveur qui compte.
        cancelledAtMs: 0,
        cancelStampedAt: now.subtract(const Duration(days: 1)),
      ),
    ];
    expect(s.unseenCount(list, now), 0, reason: 'pas encore chargé');
    await s.load();
    expect(s.unseenCount(list, now), 2);
    await s.markSeen(['autre'], keep: [for (final p in list) p.id]);
    expect(s.unseenCount(list, now), 1);
  });

  test('avec la vraie mémoire', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SeenCancellations(uid: 'u', workspaceId: 'w');
    await s.markSeen(['a'], keep: ['a']);
    final again = SeenCancellations(uid: 'u', workspaceId: 'w');
    await again.load();
    expect(again.isSeen('a'), isTrue);
  });
}
