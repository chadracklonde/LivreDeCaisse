import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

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
      expect(raw, {'name': 'Étoile ONG', 'address': ''});
      final same = await repo.saveClient(
        _ws,
        Client(id: id, name: 'Étoile', address: 'Kindu'),
      );
      expect(same, id);
      expect(await count('clients'), 1);
      expect(
        (await db.doc('workspaces/$_ws/clients/$id').get()).data()!['address'],
        'Kindu',
      );
    });

    test(
      'watchClients trie sans accents ni majuscules, ignore l\'illisible',
      () async {
        final c = db.collection('workspaces/$_ws/clients');
        await c.doc('a').set({'name': 'zèbre', 'address': ''});
        await c.doc('b').set({'name': 'Étoile', 'address': ''});
        await c.doc('c').set({'name': 'abeille', 'address': ''});
        await c.doc('bad').set({'address': 'sans nom'});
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
      expect(raw, {'name': 'Étoile ONG', 'address': ''});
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
}
