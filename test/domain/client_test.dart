import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/money.dart';

void main() {
  group('Client', () {
    const full = {
      'name': 'Étoile',
      'address': 'Kindu',
      'phone': '+243 810 000 000',
      'kind': 'both',
    };

    test('toMap a exactement name, address, phone et kind', () {
      const c = Client(id: 'c1', name: 'Étoile ONG');
      expect(c.toMap(), {
        'name': 'Étoile ONG',
        'address': '',
        'phone': '',
        'kind': 'customer',
      });
    });

    test('fromMap relit un tiers, aller-retour exact', () {
      final c = Client.fromMap('c1', full);
      expect((c.id, c.name, c.address), ('c1', 'Étoile', 'Kindu'));
      expect((c.phone, c.kind), ('+243 810 000 000', ClientKind.both));
      expect(c.toMap(), full);
    });

    test('libellés des sortes de tiers', () {
      expect(
        [for (final k in ClientKind.values) (k.name, k.labelFr)],
        [
          ('customer', 'Client'),
          ('supplier', 'Fournisseur'),
          ('both', 'Client et fournisseur'),
        ],
      );
    });

    test('fromMap est strict', () {
      for (final key in full.keys) {
        expect(
          () => Client.fromMap('c', {...full}..remove(key)),
          throwsArgumentError,
          reason: '$key absente',
        );
        expect(
          () => Client.fromMap('c', {...full, key: null}),
          throwsArgumentError,
          reason: '$key nulle',
        );
        expect(
          () => Client.fromMap('c', {...full, key: 3}),
          throwsArgumentError,
          reason: '$key entière',
        );
      }
      expect(
        () => Client.fromMap('c', {...full, 'kind': 'x'}),
        throwsArgumentError,
      );
      expect(() => Client.fromMap('c', {...full, 'x': 1}), throwsArgumentError);
    });
  });

  group('Article', () {
    const a = Article(
      id: 'a1',
      designation: 'Spot radio',
      unit: 'spot',
      unitPriceCents: 1500,
      currency: Currency.usd,
    );

    test('toMap et fromMap font l\'aller-retour', () {
      expect(a.toMap(), {
        'designation': 'Spot radio',
        'unit': 'spot',
        'unitPriceCents': 1500,
        'currency': 'USD',
      });
      final b = Article.fromMap('a1', a.toMap());
      expect(b.designation, 'Spot radio');
      expect(b.unit, 'spot');
      expect(b.unitPriceCents, 1500);
      expect(b.currency, Currency.usd);
    });

    test('fromMap est strict', () {
      final ok = a.toMap();
      expect(
        () => Article.fromMap('a', {...ok, 'unit': null}),
        throwsArgumentError,
      );
      expect(
        () => Article.fromMap('a', {...ok, 'unitPriceCents': 1.5}),
        throwsArgumentError,
      );
      expect(
        () => Article.fromMap('a', {...ok, 'currency': 'EUR'}),
        throwsArgumentError,
      );
      expect(
        () => Article.fromMap('a', {...ok, 'extra': 1}),
        throwsArgumentError,
      );
      expect(
        () => Article.fromMap('a', {...ok}..remove('designation')),
        throwsArgumentError,
      );
    });
  });

  group('DocSettings', () {
    test('valeurs par défaut', () {
      expect(DocSettings.defaults.showWordsDefault, true);
      expect(DocSettings.defaults.strikeEmptyRows, true);
      expect(DocSettings.defaults.signOffLabel, 'POUR LA RADIO MALI');
    });

    test('toMap et fromMap', () {
      const s = DocSettings(
        showWordsDefault: false,
        strikeEmptyRows: true,
        signOffLabel: 'X',
      );
      expect(s.toMap(), {
        'showWordsDefault': false,
        'strikeEmptyRows': true,
        'signOffLabel': 'X',
      });
      final t = DocSettings.fromMap(s.toMap());
      expect(t.showWordsDefault, false);
      expect(t.signOffLabel, 'X');
    });

    test('fromMap est strict', () {
      final ok = DocSettings.defaults.toMap();
      expect(
        () => DocSettings.fromMap({...ok, 'strikeEmptyRows': 1}),
        throwsArgumentError,
      );
      expect(
        () => DocSettings.fromMap({...ok}..remove('signOffLabel')),
        throwsArgumentError,
      );
      expect(() => DocSettings.fromMap({...ok, 'z': 1}), throwsArgumentError);
    });
  });
}
