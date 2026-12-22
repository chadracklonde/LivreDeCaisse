import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/money.dart';

void main() {
  group('Client', () {
    test('toMap n\'a que name et address', () {
      const c = Client(id: 'c1', name: 'Étoile ONG', address: '');
      expect(c.toMap(), {'name': 'Étoile ONG', 'address': ''});
    });

    test('fromMap relit un client', () {
      final c = Client.fromMap('c1', {'name': 'Étoile', 'address': 'Kindu'});
      expect(c.id, 'c1');
      expect(c.name, 'Étoile');
      expect(c.address, 'Kindu');
    });

    test('fromMap est strict', () {
      expect(() => Client.fromMap('c', {'address': ''}), throwsArgumentError);
      expect(
        () => Client.fromMap('c', {'name': 'A', 'address': null}),
        throwsArgumentError,
      );
      expect(() => Client.fromMap('c', {'name': 'A'}), throwsArgumentError);
      expect(
        () => Client.fromMap('c', {'name': 'A', 'address': '', 'x': 1}),
        throwsArgumentError,
      );
      expect(
        () => Client.fromMap('c', {'name': 3, 'address': ''}),
        throwsArgumentError,
      );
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
