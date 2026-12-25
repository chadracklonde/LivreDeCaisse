import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

const _map = <String, Object?>{
  'expectedUsdCents': 10000,
  'expectedCdfCents': 20000,
  'countedUsdCents': 9500,
  'countedCdfCents': 25000,
  'billsUsd': {'50': 1, '20': 2, '5': 1},
  'billsCdf': <String, Object?>{},
  'note': 'Manque 5 \$',
  'status': 'submitted',
  'submittedByUid': 'cai',
  'submittedByName': 'Awa',
  'submittedAsInterim': true,
  'submittedAtMs': 1700000000000,
  'validatedByUid': null,
  'validatedByName': null,
  'validatedAtMs': null,
  'validatedBalanceUsdCents': null,
  'validatedBalanceCdfCents': null,
  'lastAuditId': null,
  'rev': 1,
};

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

Closure _c([Map<String, Object?> over = const {}]) =>
    Closure.fromMap('b1', 'c1', {..._map, ...over});

void main() {
  test('écart = compté − attendu, dans chaque devise', () {
    final c = _c();
    expect((c.gapUsdCents, c.gapCdfCents), (-500, 5000));
    for (final currency in Currency.values) {
      expect(c.gapIn(currency), c.countedIn(currency) - c.expectedIn(currency));
    }
    // Un attendu négatif (livre à découvert) donne un excédent.
    expect(_c({'expectedUsdCents': -100}).gapUsdCents, 9600);
  });

  test('aller-retour : soumise, validée, supprimée', () {
    final maps = [
      _map,
      {
        ..._map,
        'status': 'validated',
        'validatedByUid': 'fin',
        'validatedByName': 'Ben',
        'validatedAtMs': 1700000000001,
        'validatedBalanceUsdCents': 9000,
        'validatedBalanceCdfCents': -5,
        'lastAuditId': 'a1',
        'rev': 2,
      },
      {..._map, 'status': 'deleted', 'lastAuditId': 'a2', 'rev': 2},
    ];
    for (final (i, map) in maps.indexed) {
      final c = Closure.fromMap('b1', 'c1', map);
      expect((c.id, c.bookId), ('c1', 'b1'));
      expect(c.status, ClosureStatus.values[i]);
      expect(c.toMap(), map);
    }
    expect(_c().billsUsd, {50: 1, 20: 2, 5: 1});
  });

  test('statut inconnu, détail ou champ illisible : illisible', () {
    for (final bad in <Map<String, Object?>>[
      {..._map, 'status': 'autre'},
      {..._map, 'countedUsdCents': '9500'},
      {..._map, 'expectedCdfCents': null},
      {..._map, 'billsUsd': null},
      {
        ..._map,
        'billsUsd': {'5': 'x'},
      },
      {
        ..._map,
        'billsCdf': {'gros': 1},
      },
      {..._map}..remove('submittedByUid'),
      {..._map}..remove('rev'),
    ]) {
      expect(
        () => Closure.fromMap('b1', 'c1', bad),
        throwsA(anyOf(isA<Error>(), isA<FormatException>())),
      );
    }
  });

  test('total des billets', () {
    expect(billsCents(const {}), 0);
    expect(billsCents(const {100: 2, 5: 3, 1: 0}), 21500);
    expect(billsCents(const {20000: 1, 50: 3}), 2015000);
    expect(denominations(Currency.usd), [100, 50, 20, 10, 5, 1]);
    expect(denominations(Currency.cdf), [
      20000,
      10000,
      5000,
      1000,
      500,
      200,
      100,
      50,
    ]);
  });

  test('l\'écart se lit sans la couleur', () {
    expect(gapText(0, Currency.usd), 'aucun');
    expect(_plain(gapText(500, Currency.usd)), '+ 5,00 \$ (excédent)');
    expect(_plain(gapText(-20000, Currency.cdf)), '− 200 FC (manque)');
  });

  test('qui valide, qui supprime', () {
    final now = DateTime.utc(2026, 12, 21);
    Member m(
      String uid,
      Role role, {
      List<String> books = const ['b1'],
      MemberStatus status = MemberStatus.active,
    }) => Member(
      uid: uid,
      displayName: uid,
      email: '$uid@radio.cd',
      role: role,
      status: status,
      interimFrom: DateTime.utc(2026),
      interimUntil: DateTime.utc(2027),
      bookIds: books,
    );
    (bool, bool) rights(Member by, [Map<String, Object?> over = const {}]) =>
        (_c(over).validatableBy(by, now), _c(over).deletableBy(by, now));
    final dir = m('dir', Role.directeur, books: const []);
    final fin = m('fin', Role.chargeFinances);
    expect(rights(dir), (true, true));
    expect(rights(fin), (true, true));
    expect(rights(dir, {'submittedByUid': 'dir'}), (true, true));
    expect(rights(fin, {'submittedByUid': 'fin'}), (false, true));
    for (final by in [
      m('x', Role.caissier),
      m('x', Role.caissierInterim),
      m('x', Role.chargeFinances, books: const ['b2']),
      m('x', Role.chargeFinances, status: MemberStatus.revoked),
    ]) {
      expect(rights(by), (false, false));
    }
    for (final status in ['validated', 'deleted']) {
      expect(rights(dir, {'status': status}), (false, false));
    }
  });
}
