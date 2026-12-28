import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/numbering.dart';

import 'doc_fixtures.dart';
import 'receipt_fixtures.dart';

void main() {
  group('nextNumber', () {
    test('incrémente la séquence dans la même année', () {
      expect(
        nextNumber('145/DR-RTCMALI/2026', day(2026, 12, 28)),
        '146/DR-RTCMALI/2026',
      );
      expect(
        nextNumber('0150/DR/RTC-MALI/2026', day(2026, 12, 4)),
        '0151/DR/RTC-MALI/2026',
      );
    });

    test('au changement d\'année, toute série repart à 0001', () {
      expect(yearStartWidth, 4);
      const cases = {
        '0150/DR/RTC-MALI/2026': '0001/DR/RTC-MALI/2027',
        '0151/DR/RTC-MALI/2026': '0001/DR/RTC-MALI/2027',
        '145/DR-RTCMALI/2026': '0001/DR-RTCMALI/2027',
        'FA-00012-2026': 'FA-0001-2027',
      };
      cases.forEach(
        (previous, next) => expect(nextNumber(previous, day(2027, 1, 2)), next),
      );
      expect(
        nextNumber('0873/DR/RTC-MALI/2025', day(2026, 12, 4)),
        '0001/DR/RTC-MALI/2026',
      );
    });

    test('le 31 décembre garde l\'année, le 1er janvier la change', () {
      const last = '0163/DR/RTC-MALI/2026';
      expect(nextNumber(last, day(2026, 12, 31)), '0164/DR/RTC-MALI/2026');
      expect(nextNumber(last, day(2027, 1, 1)), '0001/DR/RTC-MALI/2027');
      // Le jour compte en UTC, quelle que soit l'heure de l'appareil.
      expect(nextNumber(last, day(2027, 1, 1) - 1), '0164/DR/RTC-MALI/2026');
    });

    test('la nouvelle année continue sur quatre chiffres', () {
      expect(
        nextNumber('0001/DR/RTC-MALI/2027', day(2027, 1, 2)),
        '0002/DR/RTC-MALI/2027',
      );
      expect(
        nextNumber('0009/DR-RTCMALI/2027', day(2027, 1, 2)),
        '0010/DR-RTCMALI/2027',
      );
    });

    test('la séquence grandit naturellement', () {
      expect(nextNumber('999/X/2026', day(2026, 5, 1)), '1000/X/2026');
      expect(nextNumber('0999', day(2026, 5, 1)), '1000');
    });

    test('autres formats', () {
      expect(nextNumber('FA-0012-2026', day(2026, 3, 1)), 'FA-0013-2026');
      expect(nextNumber('0009', day(2026, 3, 1)), '0010');
    });

    test('une année différente, quelle qu\'elle soit, relance le compteur', () {
      expect(nextNumber('145/DR/2026', day(2025, 6, 1)), '0001/DR/2025');
    });

    test('pas de numéro précédent ou sans chiffre : null', () {
      expect(nextNumber(null, day(2026, 1, 1)), isNull);
      expect(nextNumber('ABC', day(2026, 1, 1)), isNull);
    });
  });

  group('normalizeNumber', () {
    test('réduit les espaces et passe en minuscules', () {
      expect(normalizeNumber('  146/DR   /2026 '), '146/dr /2026');
    });
  });

  group('duplicateIds', () {
    test('espaces et casse ne cachent pas un doublon', () {
      final a = doc(id: 'a', number: '146/DR/2026');
      final b = doc(id: 'b', number: ' 146/dr/2026 ');
      final c = doc(id: 'c', number: '147/DR/2026');
      expect(duplicateIds([a, b, c]), {'a', 'b'});
    });

    test('un autre type ne compte pas', () {
      final a = doc(id: 'a', number: '1/X');
      final q = doc(id: 'q', number: '1/X', type: DocType.quote);
      expect(duplicateIds([a, q]), isEmpty);
    });

    test('les annulés comptent', () {
      final a = doc(id: 'a', number: '1/X', status: DocStatus.cancelled);
      final b = doc(id: 'b', number: '1/X');
      expect(duplicateIds([a, b]), {'a', 'b'});
    });
  });

  group('duplicateReceiptIds', () {
    test('casse, espaces et annulation ne cachent pas un doublon', () {
      final a = receipt(id: 'a', number: '0151/dr/rtc-mali/2026');
      final b = receipt(
        id: 'b',
        number: ' 0151/DR/RTC-MALI/2026',
        cancelled: true,
      );
      final c = receipt(id: 'c', number: '0152/DR/RTC-MALI/2026');
      expect(duplicateReceiptIds([a, b, c]), {a.id, b.id});
    });

    test('un numéro vide n\'est jamais un doublon', () {
      expect(
        duplicateReceiptIds([
          receipt(id: 'a', number: ''),
          receipt(id: 'b', number: ' '),
        ]),
        isEmpty,
      );
    });
  });

  group('previousNumberOf', () {
    test('suit la création et non la date du document', () {
      final jan = doc(
        id: 'jan',
        number: '2/X/2027',
        dateMs: day(2027, 1, 2),
        createdAt: DateTime.utc(2027, 1, 2, 8),
      );
      final dec = doc(
        id: 'dec',
        number: '3/X/2027',
        dateMs: day(2026, 12, 31),
        createdAt: DateTime.utc(2027, 1, 3, 8),
      );
      expect(previousNumberOf(DocType.invoice, [jan, dec]), '3/X/2027');
      expect(previousNumberOf(DocType.invoice, [dec, jan]), '3/X/2027');
    });

    test('un createdAt nul compte comme le plus ancien', () {
      final old = doc(id: 'o', number: '1/X').copyWith(createdAt: null);
      final recent = doc(
        id: 'r',
        number: '2/X',
        createdAt: DateTime.utc(2026, 1, 1),
      );
      expect(previousNumberOf(DocType.invoice, [recent, old]), '2/X');
    });

    test('les annulés comptent, les autres types non', () {
      final cancelled = doc(
        id: 'c',
        number: '5/X',
        status: DocStatus.cancelled,
        createdAt: DateTime.utc(2026, 2, 1),
      );
      final quote = doc(
        id: 'q',
        number: '9/Q',
        type: DocType.quote,
        createdAt: DateTime.utc(2026, 3, 1),
      );
      expect(previousNumberOf(DocType.invoice, [cancelled, quote]), '5/X');
      expect(previousNumberOf(DocType.proforma, [cancelled, quote]), isNull);
    });
  });

  group('modèle officiel', () {
    final d2026 = day(2026, 12, 28), d2027 = day(2027, 1, 2);

    test('la suite est toujours au modèle, quel que soit le précédent', () {
      const next = {
        '145/DR-RTCMALI/2026': '0146/DR-RTC-MALI/2026',
        '0150/DR/RTC-MALI/2026': '0151/DR-RTC-MALI/2026',
        '9999/DR-RTC-MALI/2026': '10000/DR-RTC-MALI/2026',
        '10000/DR-RTC-MALI/2026': '10001/DR-RTC-MALI/2026',
        '00145/X/2026': '0146/DR-RTC-MALI/2026',
        '145': '0146/DR-RTC-MALI/2026',
      };
      next.forEach((previous, wanted) {
        expect(nextOfficialNumber(previous, d2026), wanted, reason: previous);
        expect(isOfficialNumber(wanted), isTrue, reason: wanted);
      });
    });

    test('le compteur repart à 0001 avec l\'année', () {
      for (final previous in [
        '0151/DR-RTC-MALI/2026',
        '10000/DR-RTC-MALI/2026',
        '145/DR-RTCMALI/2026',
      ]) {
        expect(
          nextOfficialNumber(previous, d2027),
          '0001/DR-RTC-MALI/2027',
          reason: previous,
        );
      }
    });

    test('rien à suivre : aucun numéro inventé', () {
      for (final previous in [null, '', 'sans chiffre', '1/${'9' * 40}']) {
        expect(nextOfficialNumber(previous, d2026), isNull, reason: previous);
      }
      // Hors des années 2000, le modèle ne peut pas être suivi.
      expect(nextOfficialNumber('145', day(1999, 1, 1)), isNull);
    });

    test('acceptés et refusés', () {
      for (final n in ['0001/DR-RTC-MALI/2027', '10000/DR-RTC-MALI/2026']) {
        expect(isOfficialNumber(n), isTrue, reason: n);
        expect(officialNumberProblem(n, d2026), isNull, reason: n);
      }
      for (final n in [
        '145/DR-RTC-MALI/2026',
        '0145/DR-RTCMALI/2026',
        '0145/DR/RTC-MALI/2026',
        'N°0145/DR-RTC-MALI/2026',
        '0145/dr-rtc-mali/2026',
        '0145/DR-RTC-MALI/26',
        '0000/DR-RTC-MALI/2026',
        '00145/DR-RTC-MALI/2026',
        '0145/DR-RTC-MALI/2026 ',
        '0145/DR-RTC-MALI/2026\n',
        '',
      ]) {
        expect(isOfficialNumber(n), isFalse, reason: n);
        expect(officialNumberProblem(n, d2026), isNotNull, reason: n);
      }
    });

    test('le message donne un exemple de l\'année du document', () {
      expect(
        officialNumberProblem('145', d2026),
        'Le numéro doit suivre le modèle 0146/DR-RTC-MALI/2026 : quatre '
        'chiffres, /DR-RTC-MALI/, puis l\'année.',
      );
      expect(
        officialNumberProblem('145', d2027),
        contains(' 0146/DR-RTC-MALI/2027 '),
      );
    });

    test('la facture seulement : pro forma et devis gardent leur suite', () {
      expect(DocType.values.where(usesOfficialNumber), [DocType.invoice]);
    });
  });

  test('yearOfNumber : l\'année, jamais la séquence', () {
    expect(yearOfNumber('0150/DR/RTC-MALI/2026'), 2026);
    expect(yearOfNumber('2026/DR'), isNull);
    expect(yearOfNumber('12/DR'), isNull);
    expect(yearOfNumber(''), isNull);
    expect(yearOfNumber('1/${'9' * 40}'), isNull);
  });
}
