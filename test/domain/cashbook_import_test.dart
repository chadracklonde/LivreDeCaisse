import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/cashbook_import.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import 'cashbook_fixtures.dart';

const _dir = Member(
  uid: 'dir',
  displayName: 'Nom dir',
  email: 'dir@radio.cd',
  role: Role.directeur,
);

CashbookFile _parse(List<CashRow> rows, {int opening = 0}) =>
    parseCashbook(cashbookBytes(cashbookCsv(rows, opening: opening)));

CashbookLine _line({
  String date = '02 November 2023',
  String time = '10:58 am',
  String remark = 'Achat de stylos',
  String author = 'Auteur A',
  String category = 'Carburant',
  int? cashIn,
  int? cashOut = 1500,
  int opening = 0,
}) => _parse([
  CashRow(
    date,
    time,
    remark,
    author: author,
    category: category,
    cashIn: cashIn,
    cashOut: cashIn == null ? cashOut : null,
  ),
], opening: opening).lines.single;

/// Fichier d'une seule ligne, écrite telle quelle.
Uint8List _raw(String line) => cashbookBytes('$cashbookHeader\n$line');

String _refusal(Uint8List bytes) {
  try {
    parseCashbook(bytes);
  } on CashbookFormatException catch (e) {
    return e.messageFr;
  }
  fail('fichier accepté');
}

const _illegible = 'Ligne illisible : 2. Rien n\'a été importé.';

void main() {
  group('lecture', () {
    test('le petit fichier : lignes, totaux, solde, doublon', () {
      final f = parseCashbook(smallFile());
      expect(f.lines, hasLength(8));
      expect([for (final l in f.lines) l.row], [2, 3, 4, 5, 6, 7, 8, 9]);
      expect(f.openingCents, 0);
      expect(f.totalInCents, 1850000);
      expect(f.totalOutCents, 1250000);
      expect(f.finalCents, 600000);
      expect(f.repeatedCount, 1);
      final first = f.lines.first;
      expect(first.date, DateTime.utc(2023, 11, 2));
      expect(first.minutes, 545);
      expect(first.remark, "Don de l'association Exemple");
      expect(first.author, 'Auteur A');
      expect(first.category, 'Emprunt');
      expect(first.inCents, 1000000);
      expect(first.outCents, 0);
      expect(first.balanceCents, 1000000);
      expect(f.lines[3].balanceCents, -200000);
      expect(f.lines[3].remark, '');
      expect(f.lines[4].author, '');
    });

    test('date et heure', () {
      final l = _line(date: '01 November 2023');
      expect(l.date, DateTime.utc(2023, 11, 1));
      expect(l.date.isUtc, isTrue);
      expect(l.minutes, 658);
      expect(_line(time: '12:05 am').minutes, 5);
      expect(_line(time: '12:05 pm').minutes, 725);
      expect(_line(time: '11:59 pm').minutes, 1439);
    });

    test('les douze mois', () {
      const months = [
        'January', 'February', 'March', 'April', 'May', 'June', 'July', //
        'August', 'September', 'October', 'November', 'December',
      ];
      for (final (i, m) in months.indexed) {
        expect(_line(date: '15 $m 2024').date, DateTime.utc(2024, i + 1, 15));
      }
      expect(_line(date: '29 February 2024').date, DateTime.utc(2024, 2, 29));
    });

    test('dates et heures impossibles', () {
      for (final date in [
        '31 February 2024',
        '29 February 2023',
        '00 March 2024',
        '12 Mars 2024',
        '2024-03-12',
        '01 January 1970',
        '01 January 2100',
        '',
      ]) {
        expect(_refusal(_raw('$date,9:05 am,R,A,,100,,100')), _illegible);
      }
      for (final time in ['13:05 pm', '0:05 am', '9:60 am', '9:05', '']) {
        expect(
          _refusal(_raw('01 March 2024,$time,R,A,,100,,100')),
          _illegible,
          reason: time,
        );
      }
    });

    test(
      'virgule, guillemet doublé et retour à la ligne dans une remarque',
      () {
        const remark = 'Piles, « AA »\nboîte "neuve"';
        final f = _parse(const [
          CashRow('01 March 2024', '9:05 am', remark, cashIn: 100),
          CashRow('02 March 2024', '9:05 am', 'Suite', cashIn: 100),
        ]);
        expect(f.lines.first.remark, remark);
        expect(f.lines.last.row, 3);
      },
    );

    test('LF ou CRLF, avec ou sans BOM, guillemets ou non, fin de ligne', () {
      final reference = parseCashbook(smallFile());
      for (final eol in ['\n', '\r\n']) {
        for (final bom in [true, false]) {
          for (final quoted in [true, false]) {
            for (final lastEol in [true, false]) {
              final f = parseCashbook(
                cashbookBytes(
                  cashbookCsv(
                    smallRows,
                    eol: eol,
                    bom: bom,
                    quoted: quoted,
                    lastEol: lastEol,
                  ),
                ),
              );
              expect(
                [for (final l in f.lines) cashbookOpId('b1', l)],
                [for (final l in reference.lines) cashbookOpId('b1', l)],
              );
            }
          }
        }
      }
    });

    test('un retour à la ligne CRLF dans une remarque garde la même ligne', () {
      String id(String eol) => cashbookOpId(
        'b1',
        parseCashbook(_raw('01 March 2024,9:05 am,"a${eol}b",A,,100,,100'))
            .lines
            .single,
      );
      expect(id('\r\n'), id('\n'));
    });

    test('montants', () {
      expect(_line(cashIn: 1500).inCents, 150000);
      const max = maxAmountCents ~/ 100;
      expect(_line(cashIn: max).inCents, maxAmountCents);
      for (final (cashIn, cashOut) in [
        ('1500.50', ''),
        ('-5', ''),
        ('"1,500"', ''),
        ('100', '100'),
        ('', ''),
        ('0', ''),
        ('', '0'),
        ('${max + 1}', ''),
        ('99999999999999999999999', ''),
        ('abc', ''),
      ]) {
        expect(
          _refusal(_raw('01 March 2024,9:05 am,R,A,,$cashIn,$cashOut,100')),
          _illegible,
          reason: '$cashIn / $cashOut',
        );
      }
    });

    test('solde illisible, colonne en trop ou en moins, guillemet ouvert', () {
      for (final line in [
        '01 March 2024,9:05 am,R,A,,100,,',
        '01 March 2024,9:05 am,R,A,,100,,1.5',
        '01 March 2024,9:05 am,R,A,,100,,100,',
        '01 March 2024,9:05 am,R,A,,100,',
        '01 March 2024,9:05 am,"R,A,,100,,100',
        '01 March 2024,9:05 am,"R"x,A,,100,,100',
      ]) {
        expect(_refusal(_raw(line)), _illegible, reason: line);
      }
    });

    test('lignes identiques : gardées, avec des rangs différents', () {
      const row = CashRow('01 March 2024', '9:05 am', 'Craies', cashIn: 100);
      final f = _parse(const [
        row,
        row,
        CashRow(
          '01 March 2024',
          '9:05 am',
          'Craies',
          author: 'Auteur B',
          cashIn: 100,
        ),
        CashRow(
          '01 March 2024',
          '9:05 am',
          'Craies',
          category: 'Emprunt',
          cashIn: 100,
        ),
        CashRow('01 March 2024', '9:06 am', 'Craies', cashIn: 100),
      ]);
      expect([for (final l in f.lines) l.rank], [1, 2, 3, 4, 1]);
      expect(f.repeatedCount, 3);
    });

    test('un export partiel ne commence pas à zéro', () {
      final f = _parse(smallRows, opening: 700);
      expect(f.openingCents, 70000);
      expect(f.finalCents, 670000);
    });
  });

  group('refus du fichier entier', () {
    const notCashbook = 'Ce fichier n\'est pas un export CashBook.';

    test('autre en-tête, fichier vide', () {
      expect(_refusal(cashbookBytes('')), notCashbook);
      expect(_refusal(cashbookBytes('Date,Montant\n1,2')), notCashbook);
      expect(_refusal(cashbookBytes('$cashbookHeader,Autre\n')), notCashbook);
    });

    test('aucune ligne', () {
      expect(
        _refusal(cashbookBytes('$cashbookHeader\n')),
        'Ce fichier ne contient aucune ligne. Rien n\'a été importé.',
      );
    });

    test('texte illisible en UTF-8', () {
      expect(
        _refusal(Uint8List.fromList([0xFF, 0xFE, 0x41])),
        'Le texte de ce fichier est illisible. Rien n\'a été importé.',
      );
    });

    test('plus de 5 Mo', () {
      expect(
        _refusal(Uint8List(maxCashbookBytes + 1)),
        'Ce fichier est trop lourd (5 Mo au maximum). Rien n\'a été importé.',
      );
    });

    test('lignes illisibles : cinq numéros au plus', () {
      String file(int bad) =>
          [cashbookHeader, for (var i = 0; i < bad; i++) 'x'].join('\n');
      expect(
        _refusal(cashbookBytes(file(3))),
        'Lignes illisibles : 2, 3, 4. Rien n\'a été importé.',
      );
      expect(
        _refusal(cashbookBytes(file(6))),
        'Lignes illisibles : 2, 3, 4, 5, 6… Rien n\'a été importé.',
      );
    });

    String broken(int row) =>
        'La colonne Balance ne correspond pas à partir de la ligne $row. Le '
        'fichier est incomplet, modifié ou dans un autre ordre. Rien n\'a été '
        'importé.';

    test('Balance : ligne ôtée, montant changé', () {
      final lines = cashbookCsv(smallRows).split('\n');
      expect(
        _refusal(cashbookBytes(([...lines]..removeAt(4)).join('\n'))),
        broken(5),
      );
      lines[2] = lines[2].replaceFirst(',1500,', ',1600,');
      expect(_refusal(cashbookBytes(lines.join('\n'))), broken(3));
    });

    test('Balance : du plus récent au plus ancien', () {
      final lines = cashbookCsv(smallRows).split('\n');
      final reversed = [lines.first, ...lines.skip(1).toList().reversed];
      expect(
        _refusal(cashbookBytes(reversed.join('\n'))),
        startsWith('La colonne Balance ne correspond pas'),
      );
    });
  });

  test('1 325 lignes en moins de deux secondes', () {
    final bytes = cashbookBytes(cashbookCsv(manyRows()));
    final watch = Stopwatch()..start();
    final f = parseCashbook(bytes);
    final ids = {for (final l in f.lines) cashbookOpId('b1', l)};
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(ids, hasLength(1325));
  });

  group('opération', () {
    final at = DateTime.utc(2026, 12, 25, 8);
    Operation op(CashbookLine l) => cashbookOperation(
      l,
      bookId: 'b1',
      by: _dir,
      rateX100: 284550,
      createdAt: at,
    );

    test('champs d\'une sortie et d\'une entrée', () {
      final line = _line(remark: '  Achat de stylos ');
      final o = op(line);
      expect(o.id, cashbookOpId('b1', line));
      expect(o.bookId, 'b1');
      expect(o.title, 'Achat de stylos');
      expect(o.kind, OpKind.sortie);
      expect(o.currency, Currency.cdf);
      expect(o.amountCents, 150000);
      expect(o.rateX100, 284550);
      expect(o.date, DateTime.utc(2023, 11, 2));
      expect(o.status, OpStatus.active);
      expect(o.createdByUid, 'dir');
      expect(o.createdByName, 'Nom dir');
      expect(o.createdAt, at);
      expect(o.createdAsInterim, isFalse);
      expect(o.hasAttachment, isFalse);
      expect(o.rev, 1);
      expect([
        o.updatedAt,
        o.lastAuditId,
        o.transferId,
        o.paymentId,
      ], everyElement(isNull));
      expect([o.toCurrency, o.toAmountCents], everyElement(isNull));

      final entry = op(_line(cashIn: 200));
      expect(entry.kind, OpKind.entree);
      expect(entry.amountCents, 20000);
    });

    test('titre vide ou trop long', () {
      expect(op(_line(remark: '  ')).title, 'Sans libellé');
      final long = 'Fournitures ${'x' * 130}';
      final o = op(_line(remark: long));
      expect(o.title, long.substring(0, 120));
      expect(o.note, endsWith(' Remarque : $long'));
      final huge = op(_line(remark: 'y' * 900));
      expect(huge.note, hasLength(500));
      OperationRepository.checkValues(huge);
    });

    test('catégories', () {
      for (final (from, to) in [
        ('Carburant', 'transportLogistique'),
        (' carburant ', 'transportLogistique'),
        ('Emprunt', 'apportFinancement'),
        ('COUVERTURE MÉDIATIQUE', 'prestations'),
        ('', 'autre'),
        ('Catégorie inventée', 'autre'),
      ]) {
        expect(op(_line(category: from)).categoryId, to, reason: from);
      }
    });

    test('note', () {
      expect(
        op(_line()).note,
        'Repris de CashBook. Saisi par Auteur A à 10:58. Catégorie : '
        'Carburant.',
      );
      expect(
        op(_line(author: '', category: '', time: '9:05 am')).note,
        'Repris de CashBook. Auteur non indiqué, à 09:05. Catégorie : aucune.',
      );
    });

    test('tout le petit fichier est accepté par le dépôt', () {
      for (final l in parseCashbook(smallFile()).lines) {
        OperationRepository.checkValues(op(l));
      }
    });
  });

  group('identifiant', () {
    test('forme acceptée par Firestore, stable', () {
      final id = cashbookOpId('b1', _line());
      expect(id, matches(RegExp(r'^cb_[0-9a-f]{40}$')));
      expect(cashbookOpId('b1', _line()), id);
    });

    test('ne change jamais : une ligne importée doit être reconnue', () {
      // SHA-256 de ["b1",1698883200000,658,"Achat de stylos",0,150000,1].
      expect(
        cashbookOpId('b1', _line()),
        'cb_b5210977f8c3c638646e3a8657a83cdc4725be1c',
      );
    });

    test('autre livre, rang ou contenu : autre identifiant', () {
      final f = parseCashbook(smallFile());
      final ids = {
        for (final b in ['b1', 'b2'])
          for (final l in f.lines) cashbookOpId(b, l),
      };
      expect(ids, hasLength(16));
      expect({
        for (final l in [
          _line(),
          _line(date: '03 November 2023'),
          _line(time: '10:59 am'),
          _line(remark: 'Autre'),
          _line(cashOut: 1501),
          _line(cashIn: 1500),
        ])
          cashbookOpId('b1', l),
      }, hasLength(6));
    });

    test('auteur, catégorie et Balance n\'y comptent pas', () {
      final id = cashbookOpId('b1', _line());
      expect(cashbookOpId('b1', _line(author: 'Auteur B')), id);
      expect(cashbookOpId('b1', _line(category: 'Emprunt')), id);
      expect(cashbookOpId('b1', _line(opening: 900)), id);
    });
  });
}
