import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/scripted_firestore.dart';

const _ws = 'w1';

void main() {
  late FakeFirebaseFirestore db;
  late DirectoryRepository repo;
  const fin = Member(
    uid: 'fin',
    displayName: 'Fina',
    email: 'f@radio.cd',
    role: Role.chargeFinances,
  );

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = DirectoryRepository(db);
  });

  Future<int> count(String c) async =>
      (await db.collection('workspaces/$_ws/$c').get()).size;

  group('clients', () {
    test('saveClient crée puis met à jour', () async {
      final id = await repo.saveClient(
        _ws,
        const Client(id: '', name: 'Étoile ONG', address: ''),
      );
      expect(id, isNotEmpty);
      final raw = (await db.doc('workspaces/$_ws/clients/$id').get()).data()!;
      expect(raw, {
        'name': 'Étoile ONG',
        'address': '',
        'phone': '',
        'kind': 'customer',
      });
      final same = await repo.saveClient(
        _ws,
        Client(
          id: id,
          name: 'Étoile',
          address: 'Kindu',
          phone: '+243810000000',
          kind: ClientKind.supplier,
        ),
      );
      expect(same, id);
      expect(await count('clients'), 1);
      expect((await db.doc('workspaces/$_ws/clients/$id').get()).data(), {
        'name': 'Étoile',
        'address': 'Kindu',
        'phone': '+243810000000',
        'kind': 'supplier',
      });
    });

    test(
      'watchClients trie sans accents ni majuscules, ignore l\'illisible',
      () async {
        final c = db.collection('workspaces/$_ws/clients');
        const rest = {'address': '', 'phone': '', 'kind': 'customer'};
        await c.doc('a').set({'name': 'zèbre', ...rest});
        await c.doc('b').set({'name': 'Étoile', ...rest});
        await c.doc('c').set({'name': 'abeille', ...rest});
        await c.doc('bad').set({...rest, 'address': 'sans nom'});
        final l = await repo.watchClients(_ws).first;
        expect(l.value.map((e) => e.name), ['abeille', 'Étoile', 'zèbre']);
        expect(l.skipped, 1);
      },
    );

    test('deleteClient supprime', () async {
      final id = await repo.saveClient(
        _ws,
        const Client(id: '', name: 'A', address: ''),
      );
      await repo.deleteClient(_ws, id);
      expect(await count('clients'), 0);
    });

    test('ensureClient réutilise un client au nom équivalent', () async {
      final a = await repo.ensureClient(_ws, 'Étoile ONG');
      final b = await repo.ensureClient(_ws, '  etoile ong ');
      expect(b, a);
      expect(await count('clients'), 1);
      final c = await repo.ensureClient(_ws, 'Autre');
      expect(c, isNot(a));
      expect(await count('clients'), 2);
      final raw = (await db.doc('workspaces/$_ws/clients/$a').get()).data()!;
      expect(raw, {
        'name': 'Étoile ONG',
        'address': '',
        'phone': '',
        'kind': 'customer',
      });
    });

    test('ensureClient refuse un nom vide', () {
      expect(() => repo.ensureClient(_ws, '  '), throwsArgumentError);
    });
  });

  group('articles', () {
    test('save, watch trié, illisible ignoré, delete', () async {
      final id = await repo.saveArticle(
        _ws,
        const Article(
          id: '',
          designation: 'Spot',
          unit: '',
          unitPriceCents: 500,
          currency: Currency.cdf,
        ),
      );
      await repo.saveArticle(
        _ws,
        const Article(
          id: '',
          designation: 'émission',
          unit: 'h',
          unitPriceCents: 100,
          currency: Currency.usd,
        ),
      );
      await db.doc('workspaces/$_ws/articles/bad').set({
        'designation': 'x',
        'unit': null,
      });
      final l = await repo.watchArticles(_ws).first;
      expect(l.value.map((a) => a.designation), ['émission', 'Spot']);
      expect(l.skipped, 1);
      expect((await db.doc('workspaces/$_ws/articles/$id').get()).data(), {
        'designation': 'Spot',
        'unit': '',
        'unitPriceCents': 500,
        'currency': 'CDF',
      });
      await repo.deleteArticle(_ws, id);
      expect(await count('articles'), 2);
    });
  });

  group('réglages', () {
    test('défauts quand le document n\'existe pas', () async {
      final s = await repo.watchSettings(_ws).first;
      expect(s.showWordsDefault, true);
      expect(s.strikeEmptyRows, true);
      expect(s.signOffLabel, 'POUR LA RADIO MALI');
    });

    test(
      'saveSettings se relit ; un document illisible donne les défauts',
      () async {
        await repo.saveSettings(
          _ws,
          const DocSettings(
            showWordsDefault: false,
            strikeEmptyRows: false,
            signOffLabel: 'Z',
          ),
        );
        final s = await repo.watchSettings(_ws).first;
        expect(s.showWordsDefault, false);
        expect(s.signOffLabel, 'Z');
        await db.doc('workspaces/$_ws/docSettings/main').set({
          'signOffLabel': 3,
        });
        expect(
          (await repo.watchSettings(_ws).first).signOffLabel,
          DocSettings.defaults.signOffLabel,
        );
      },
    );
  });

  group('numéro de départ', () {
    test('null tant qu\'il n\'est pas défini, puis se relit', () async {
      expect(await repo.watchSeed(_ws, DocType.invoice).first, isNull);
      await repo.setSeed(_ws, DocType.invoice, '145/DR-RTCMALI/2026', fin);
      expect(
        await repo.watchSeed(_ws, DocType.invoice).first,
        '145/DR-RTCMALI/2026',
      );
      expect(await repo.watchSeed(_ws, DocType.quote).first, isNull);
      final raw = (await db.doc('workspaces/$_ws/numbering/invoice').get())
          .data()!;
      expect(raw.keys.toSet(), {'lastNumber', 'setByUid', 'setAt'});
      expect(raw['setByUid'], 'fin');
      expect(raw['setAt'], isA<int>());
    });

    test('refuse un numéro vide ou de plus de 60 caractères', () async {
      for (final bad in ['', '   ', 'x' * 61]) {
        await expectLater(
          repo.setSeed(_ws, DocType.proforma, bad, fin),
          throwsArgumentError,
        );
      }
      await repo.setSeed(_ws, DocType.proforma, 'x' * 60, fin);
    });
  });

  group('numéro de départ des reçus', () {
    test('à part des documents, sans espaces autour', () async {
      expect(await repo.watchReceiptSeed(_ws).first, isNull);
      await repo.setReceiptSeed(_ws, ' 0150/DR/RTC-MALI/2026 ', fin);
      expect(await repo.watchReceiptSeed(_ws).first, '0150/DR/RTC-MALI/2026');
      final l = await repo.watchReceiptSeedLoaded(_ws).first;
      expect(
        (l.value, l.fromCache, l.incomplete),
        ('0150/DR/RTC-MALI/2026', false, false),
      );
      final raw = (await db.doc('workspaces/$_ws/numbering/receipt').get())
          .data()!;
      expect(raw.keys.toSet(), {'lastNumber', 'setByUid', 'setAt'});
      for (final t in DocType.values) {
        expect(await repo.watchSeed(_ws, t).first, isNull);
      }
      for (final bad in ['   ', 'x' * 61]) {
        await expectLater(
          repo.setReceiptSeed(_ws, bad, fin),
          throwsArgumentError,
        );
      }
    });

    test('absent du cache : inconnu, pas « pas défini »', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<String?>>[];
      final sub = DirectoryRepository(scripted)
          .watchReceiptSeedLoaded(_ws)
          .listen(seen.add);
      scripted.emitDoc('workspaces/$_ws/numbering/receipt', null, cache: true);
      await Future<void>.delayed(Duration.zero);
      expect((seen.single.value, seen.single.fromCache), (null, true));
      await sub.cancel();
    });
  });

  group('numéro de départ lu avec sa provenance', () {
    test('absent du serveur : pas défini ; présent : sa valeur', () async {
      final absent = await repo.watchSeedLoaded(_ws, DocType.invoice).first;
      expect(absent.value, isNull);
      expect(absent.fromCache, isFalse);
      expect(absent.incomplete, isFalse);
      await repo.setSeed(_ws, DocType.invoice, '145/DR-RTCMALI/2026', fin);
      final set = await repo.watchSeedLoaded(_ws, DocType.invoice).first;
      expect(set.value, '145/DR-RTCMALI/2026');
      expect(set.incomplete, isFalse);
    });

    test('absent du cache : inconnu, jamais « pas défini »', () async {
      final scripted = ScriptedFirestore();
      final r = DirectoryRepository(scripted);
      final seen = <Loaded<String?>>[];
      final sub = r.watchSeedLoaded(_ws, DocType.quote).listen(seen.add);
      scripted.emitDoc('workspaces/$_ws/numbering/quote', null, cache: true);
      await Future<void>.delayed(Duration.zero);
      expect(seen.single.value, isNull);
      expect(seen.single.fromCache, isTrue);
      scripted.emitDoc('workspaces/$_ws/numbering/quote', null);
      await Future<void>.delayed(Duration.zero);
      expect(seen.last.fromCache, isFalse);
      await sub.cancel();
    });

    test('lecture refusée : incomplète, pas « pas défini »', () async {
      final scripted = ScriptedFirestore();
      final r = DirectoryRepository(scripted);
      final seen = <Loaded<String?>>[];
      final sub = r.watchSeedLoaded(_ws, DocType.quote).listen(seen.add);
      scripted.emitDocError(
        'workspaces/$_ws/numbering/quote',
        StateError('permission-denied'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(seen.single.value, isNull);
      expect(seen.single.incomplete, isTrue);
      await sub.cancel();
    });

    test('numéro illisible : incomplet', () async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({'lastNumber': 42});
      final l = await repo.watchSeedLoaded(_ws, DocType.invoice).first;
      expect(l.value, isNull);
      expect(l.incomplete, isTrue);
    });
  });

  group('hors ligne et bornes', () {
    test(
      'ensureClient ne bloque pas si l\'écriture reste en suspens',
      () async {
        final never = Completer<void>();
        final r = DirectoryRepository(db, writer: (ref, data) => never.future);
        final id = await r
            .ensureClient(_ws, 'Nouveau')
            .timeout(const Duration(seconds: 5));
        expect(id, isNotEmpty);
      },
    );

    Future<void> refused(Future<void> f) => expectLater(f, throwsArgumentError);

    test('client : nom, adresse et téléphone', () async {
      Client c(String n, [String a = '', String p = '']) =>
          Client(id: '', name: n, address: a, phone: p);
      await refused(repo.saveClient(_ws, c('  ')));
      await refused(repo.saveClient(_ws, c('x' * 121)));
      await refused(repo.saveClient(_ws, c('A', 'x' * 301)));
      await refused(repo.ensureClient(_ws, 'x' * 121));
      await refused(repo.saveClient(_ws, c('A', '', '1' * 33)));
      await repo.saveClient(_ws, c('x' * 120, 'y' * 300, '1' * 32));
      await repo.ensureClient(_ws, 'z' * 120);
    });

    test('article : désignation, unité, prix', () async {
      Article a({String d = 'D', String u = '', int p = 0}) => Article(
        id: '',
        designation: d,
        unit: u,
        unitPriceCents: p,
        currency: Currency.usd,
      );
      await refused(repo.saveArticle(_ws, a(d: ' ')));
      await refused(repo.saveArticle(_ws, a(d: 'x' * 301)));
      await refused(repo.saveArticle(_ws, a(u: 'x' * 21)));
      await refused(repo.saveArticle(_ws, a(u: '500 g')));
      await refused(repo.saveArticle(_ws, a(u: ' 2m')));
      await refused(repo.saveArticle(_ws, a(p: -1)));
      await refused(repo.saveArticle(_ws, a(p: maxAmountCents + 1)));
      await repo.saveArticle(
        _ws,
        a(d: 'x' * 300, u: 'u' * 20, p: maxAmountCents),
      );
      await repo.saveArticle(_ws, a());
    });

    test('réglages : mention de 60 caractères au plus', () async {
      DocSettings s(int n) => DocSettings(
        showWordsDefault: true,
        strikeEmptyRows: true,
        signOffLabel: 'x' * n,
      );
      await refused(repo.saveSettings(_ws, s(61)));
      await repo.saveSettings(_ws, s(60));
      await repo.saveSettings(_ws, s(0));
    });
  });
}
