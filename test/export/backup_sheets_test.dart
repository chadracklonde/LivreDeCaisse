import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/backup.dart';
import 'package:livre_de_caisse/export/backup_sheets.dart';
import 'package:livre_de_caisse/export/xlsx.dart';

final _day = DateTime.utc(2026, 12, 24).millisecondsSinceEpoch;

/// 9 h 05 à l'heure de l'appareil, quelle qu'elle soit.
final _moment = DateTime(2026, 12, 24, 9, 5);

List<Sheet> _sheets(Map<String, List<BackupDoc>> collections) => backupSheets(
  Backup(
    at: DateTime.utc(2026, 12, 24),
    byName: 'Awa Essai',
    withPhotos: collections.containsKey(backupPhotos),
    collections: collections,
  ),
);

/// Lignes de l'unique feuille, chaque case lisible d'un coup d'œil.
List<List<String>> _table(Sheet sheet) => [
  for (final row in sheet.rows)
    [
      for (final cell in row)
        switch (cell) {
          TextCell(:final text) => text,
          MoneyCell(:final cents) => 'M$cents',
          DateCell(:final dayMs) => 'D$dayMs',
          EmptyCell() => '',
        },
    ],
];

BackupDoc _op(String id, Map<String, Object?> data) =>
    (path: 'books/b1/operations/$id', data: data);

void main() {
  const book = (path: 'books/b1', data: {'name': 'Caisse Essai'});

  test('une feuille par collection, vide comprise, absente omise', () {
    final sheets = _sheets({
      'operations': const [],
      'books': const [book],
      'clients': const [],
    });
    expect(
      [for (final s in sheets) s.name],
      ['Clients', 'Livres', 'Opérations'],
    );
    expect(_table(sheets.first), [
      ['Aucun élément'],
    ]);
  });

  test('une colonne par champ, et une par devise pour un montant', () {
    final sheets = _sheets({
      'books': const [book],
      'operations': [
        _op('o1', {
          'amountCents': 2500,
          'currency': 'USD',
          'date': _day,
          'title': 'Vente',
          'hasAttachment': true,
          'rateX100': 280000,
          'toAmountCents': 7000000,
          'toCurrency': 'CDF',
          'createdAt': _moment.millisecondsSinceEpoch,
        }),
        _op('o2', {
          'amountCents': 500000,
          'currency': 'CDF',
          'title': 'Achat',
          'toAmountCents': null,
          'inconnu': 7,
        }),
      ],
    });
    expect(_table(sheets.last), [
      [
        'Emplacement',
        'Livre',
        'Date',
        'Titre',
        'Devise',
        'Montant (USD)',
        'Montant (CDF)',
        'Devise reçue',
        'Montant reçu (CDF)',
        'Taux (FC pour 1 USD)',
        'Photo jointe',
        'Créé le',
        'inconnu',
      ],
      [
        'books/b1/operations/o1',
        'Caisse Essai',
        'D$_day',
        'Vente',
        'USD',
        'M2500',
        '',
        'CDF',
        'M7000000',
        'M280000',
        'Oui',
        '24/12/2026 à 09:05',
        '',
      ],
      [
        'books/b1/operations/o2',
        'Caisse Essai',
        '',
        'Achat',
        'CDF',
        '',
        'M500000',
        '',
        '',
        '',
        '',
        '',
        '7',
      ],
    ]);
  });

  test("devise de la facture, de l'objectif, ou inconnue", () {
    final sheets = _sheets({
      'payments': [
        (
          path: 'payments/p1',
          data: const {
            'amountCents': 1,
            'currency': 'CDF',
            'creditCents': 2,
            'excessAcceptedCents': 3,
            'creditCurrency': 'USD',
          },
        ),
      ],
      'goals': [
        (path: 'books/b1/goals/g1', data: const {'currency': 'CDF'}),
      ],
      'goalMoves': [
        (
          path: 'books/b1/goalMoves/m1',
          data: const {'goalId': 'g1', 'amountCents': -400},
        ),
        (
          path: 'books/b1/goalMoves/m2',
          data: const {'goalId': 'perdu', 'amountCents': 5},
        ),
      ],
    });
    expect(
      _table(sheets.first).first,
      containsAll([
        'Montant (CDF)',
        'Retiré de la facture (USD)',
        'Excédent accepté (USD)',
      ]),
    );
    final moves = _table(sheets.last);
    expect(moves.first.sublist(2, 4), [
      'Montant (devise inconnue)',
      'Montant (CDF)',
    ]);
    expect(moves[1].sublist(2, 4), ['', 'M-400']);
    expect(moves[2].sublist(2, 4), ['M5', '']);
  });

  test('objets imbriqués en JSON, images nommées et jamais recopiées', () {
    final sheets = _sheets({
      'branding': [
        (path: 'branding/logo', data: {'data': 'A' * 4096}),
      ],
      'documents': [
        (
          path: 'documents/d1',
          data: {
            'lines': [
              {
                'qtyHundredths': 250,
                'unit': 'm',
                'designation': 'Câble',
                'unitPriceCents': 1205,
                'ok': true,
              },
            ],
            'sections': [
              {
                'name': 'Son',
                'items': [
                  {'qtyHundredths': 100, 'unitPriceCents': -5},
                ],
              },
            ],
            'cancelStampedAt': Timestamp.fromDate(_moment),
            'ratio': 1.5,
          },
        ),
      ],
      'attachments': [
        (
          path: 'books/b1/attachments/o1',
          data: {'bytes': Blob(Uint8List(2048))},
        ),
      ],
    });
    final [logo, doc, photo] = [for (final s in sheets) _table(s)[1]];
    expect(logo[1], 'Image de 3 Ko, gardée dans la sauvegarde');
    expect(doc.sublist(1), [
      '[{"Quantité":"2,50","unit":"m","designation":"Câble",'
          '"Prix unitaire":"12,05","ok":"Oui"}]',
      '[{"name":"Son","items":[{"Quantité":"1,00","Prix unitaire":"-0,05"}]}]',
      '24/12/2026 à 09:05',
      '1.5',
    ]);
    expect(photo.last, 'Image de 2 Ko, gardée dans la sauvegarde');
  });

  test('texte trop long pour Excel : coupé, et dit', () {
    final sheets = _sheets({
      'audit': [
        (path: 'audit/a1', data: {'detail': 'x' * (maxCellText + 1)}),
        (path: 'audit/a2', data: {'detail': 'x' * maxCellText}),
      ],
    });
    final table = _table(sheets.single);
    expect(table[1][1], hasLength(maxCellText));
    expect(table[1][1], endsWith('(texte coupé : trop long pour Excel)'));
    expect(table[2][1], 'x' * maxCellText);
  });

  test("date hors du calendrier d'Excel : le nombre, sans erreur", () {
    final sheets = _sheets({
      'debts': [
        (
          path: 'books/b1/debts/d1',
          data: const {'dueMs': 9000000000000000, 'createdAt': -1},
        ),
      ],
    });
    expect(_table(sheets.single)[1].sublist(2), ['9000000000000000', '-1']);
  });

  test('beaucoup de colonnes : sans attente, et refusées au-delà de la limite '
      "d'Excel", () {
    List<BackupDoc> docs(int fields) => [
      for (var d = 0; d < 20; d++)
        (
          path: 'clients/c$d',
          data: {for (var i = 0; i < fields; i++) 'x$i': 'v'},
        ),
    ];
    final watch = Stopwatch()..start();
    final rows = _sheets({'clients': docs(maxSheetColumns - 1)}).single.rows;
    expect(rows.last, hasLength(maxSheetColumns));
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(
      () => _sheets({'clients': docs(maxSheetColumns)}),
      throwsA(isA<SheetTooLarge>()),
    );
  });

  test('chaque collection et chaque champ des règles a un titre français', () {
    for (final name in [
      ...backupCollections,
      ...backupBookCollections,
      backupPhotos,
    ]) {
      expect(backupLabel(name), isNot(name));
    }
    // Les listes de champs des règles : `return ['a', 'b', …];`.
    final rules = File('firestore.rules').readAsStringSync();
    final lists = RegExp(r"function (\w+)\([^)]*\) \{\s+return \[('[^\]]+)\];")
        .allMatches(rules)
        .where((m) => m[1]!.endsWith('Keys'))
        .toList();
    expect(
      lists,
      hasLength(RegExp(r'function \w+Keys\(').allMatches(rules).length),
    );
    for (final list in lists) {
      // Ni les invitations, ni les plantages, ni ce qui est hors de l'espace ne sont copiés.
      if (list[1]!.contains(
        RegExp('verif|public|invite|crash', caseSensitive: false),
      )) {
        continue;
      }
      final fields = [
        for (final m in RegExp(r"'(\w+)'").allMatches(list[2]!)) m[1]!,
      ];
      final sheet = _sheets({
        'clients': [
          (path: 'clients/c1', data: {for (final f in fields) f: null}),
        ],
      }).single;
      final titles = _table(sheet).first.sublist(1);
      expect(titles.toSet(), hasLength(fields.length), reason: list[1]);
      expect(
        titles.where(fields.contains),
        isEmpty,
        reason: '${list[1]} : champ sans titre',
      );
    }
  });
}
