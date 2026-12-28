// Sans `dart:io`, pour passer aussi dans un navigateur, où l'ordre des clés
// relues change :
// `flutter test --platform chrome test/domain/backup_checksum_test.dart`
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/backup.dart';

void main() {
  /// Un comptage de billets : ses clés ressemblent à des nombres.
  final counted = <String, Object?>{
    'counts': {'5': 1, '100': 2, '20': 3, '10': 4, 'b': 5, '050': 6},
    'at': Timestamp(1798000000, 5),
    'lines': [
      {
        '10': {'9': 1, '10': 2},
        '2': null,
      },
    ],
    'ratio': 2.5,
  };

  Map<String, Object?> file() => jsonDecode(
    utf8.decode(
      encodeBackup(
        Backup(
          at: DateTime.utc(2026, 12, 24),
          byName: 'Awa Essai',
          withPhotos: false,
          collections: {
            'closures': [(path: 'books/b1/closures/c1', data: counted)],
            'clients': const [],
          },
        ),
      ),
    ),
  ) as Map<String, Object?>;

  test(
    "l'empreinte se retrouve après relecture, clés en chiffres comprises",
    () {
      final json = file();
      expect(backupChecksum(json), json['sha256']);
      final docs = (json['collections']! as Map)['closures'] as List;
      expect(decodeBackupValue((docs.single as Map)['data']), counted);
    },
  );

  test('le fichier entier se relit, clés en chiffres comprises', () {
    final back = decodeBackup(utf8.encode(jsonEncode(file())));
    expect(back.collections['closures']!.single.data, counted);
  });

  test("une valeur changée change l'empreinte", () {
    final json = file();
    final doc =
        ((json['collections']! as Map)['closures'] as List).single as Map;
    ((doc['data'] as Map)['counts'] as Map)['100'] = 3;
    expect(backupChecksum(json), isNot(json['sha256']));
  });

  test("un en-tête changé change l'empreinte", () {
    for (final (key, value) in [
      ('at', '2026-12-25T00:00:00.000Z'),
      ('by', 'Autre Essai'),
      ('withPhotos', true),
    ]) {
      final json = file()..[key] = value;
      expect(backupChecksum(json), isNot(json['sha256']), reason: key);
    }
  });

  test("l'empreinte est celle du texte trié, à toute profondeur", () {
    const sorted = '{"a":[{"10":1,"2":2}],"b":null}';
    expect(
      backupChecksum({
        'sha256': 'écartée',
        'b': null,
        'a': [
          {'2': 2, '10': 1},
        ],
      }),
      sha256.convert(utf8.encode(sorted)).toString(),
    );
  });
}
