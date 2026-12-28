import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/backup.dart';

Backup _backup(
  Map<String, List<BackupDoc>> collections, {
  bool withPhotos = false,
}) => Backup(
  at: DateTime.utc(2026, 12, 24, 9, 5),
  byName: 'Awa Essai',
  withPhotos: withPhotos,
  collections: collections,
);

Map<String, Object?> _json(Backup b) =>
    jsonDecode(utf8.decode(encodeBackup(b))) as Map<String, Object?>;

/// Contenu de l'unique document, relu depuis le fichier.
Map<String, Object?> _roundTrip(Map<String, Object?> data) {
  final file = _json(
    _backup({
      'rates': [(path: 'rates/r1', data: data)],
    }),
  );
  final docs = (file['collections']! as Map)['rates'] as List;
  return decodeBackupValue((docs.single as Map)['data'])!
      as Map<String, Object?>;
}

/// Collections décrites par les règles sous `workspaces/{ws}` : celles du
/// premier niveau, et celles d'un livre.
({Set<String> top, Set<String> book}) _ruleCollections() {
  final lines = File('firestore.rules')
      .readAsLinesSync()
      .where((l) => !l.trimLeft().startsWith('//'))
      .toList();
  final start = lines.indexWhere((l) => l.contains('match /workspaces/{ws} {'));
  final end = lines.indexWhere((l) => l == '    }', start);
  final top = <String>{}, book = <String>{};
  var parent = '';
  for (final line in lines.sublist(start + 1, end)) {
    final m = RegExp(r'^( +)match /(\w+)/\{\w+\} \{$').firstMatch(line);
    if (m == null) {
      // Un chemin écrit autrement échapperait à ce contrôle.
      expect(line, isNot(contains('match /')));
      continue;
    }
    final name = m.group(2)!;
    if (m.group(1)!.length == 6) {
      parent = name;
      top.add(name);
    } else {
      expect((m.group(1)!.length, parent), (8, 'books'), reason: name);
      book.add(name);
    }
  }
  return (top: top, book: book);
}

void main() {
  test('dates, images, nombres et imbrications survivent', () {
    final data = <String, Object?>{
      'at': Timestamp(1798000000, 123456789),
      'before': Timestamp(-1, 999999999),
      'photo': Blob(Uint8List.fromList([0, 1, 254, 255])),
      'cents': 2500,
      'zero': 0,
      'big': 9007199254740991,
      'ratio': 1.5,
      'whole': 2.0,
      'ok': true,
      'nothing': null,
      'text': 'Émission « spéciale »\n',
      'lines': [
        {'label': 'Micro', 'priceCents': 100, 'seen': Timestamp(5, 0)},
        [1, 'deux'],
      ],
    };
    final back = _roundTrip(data);
    expect(back, data);
    expect(back['cents'], isA<int>());
    expect(back['whole'], isA<double>());
    expect((back['at']! as Timestamp).nanoseconds, 123456789);
  });

  test('un entier reste écrit sans virgule', () {
    final text = utf8.decode(
      encodeBackup(
        _backup({
          'rates': [
            (path: 'rates/r1', data: {'cents': 2500}),
          ],
        }),
      ),
    );
    expect(text, contains('"cents":2500}'));
  });

  test(r'une clé commençant par $ est refusée, même imbriquée', () {
    for (final data in <Map<String, Object?>>[
      {r'$ts': 1},
      {
        'a': [
          {r'$x': 1},
        ],
      },
    ]) {
      expect(() => _roundTrip(data), throwsFormatException);
    }
  });

  test('un genre de valeur inconnu est refusé, jamais laissé de côté', () {
    expect(
      () => _roundTrip({'place': const GeoPoint(1, 2)}),
      throwsFormatException,
    );
  });

  test('en-tête, comptes et empreinte', () {
    final file = _json(
      _backup({
        'rates': [
          (path: 'rates/r1', data: {'b': 1, 'a': 2}),
          (path: 'rates/r2', data: const {}),
        ],
        'clients': const [],
      }),
    );
    expect(file.keys, {
      'format',
      'version',
      'at',
      'by',
      'withPhotos',
      'counts',
      'collections',
      'sha256',
    });
    expect(file['format'], 'livre-de-caisse');
    expect(file['version'], 1);
    expect(file['at'], '2026-12-24T09:05:00.000Z');
    expect(file['by'], 'Awa Essai');
    expect(file['withPhotos'], isFalse);
    expect(file['counts'], {'clients': 0, 'rates': 2});
    const sorted =
        '{"clients":[],"rates":['
        '{"data":{"a":2,"b":1},"path":"rates/r1"},'
        '{"data":{},"path":"rates/r2"}]}';
    expect(jsonEncode(file['collections']), sorted);
    // Tout le fichier, en-tête compris, sauf l'empreinte elle-même.
    const whole =
        '{"at":"2026-12-24T09:05:00.000Z","by":"Awa Essai",'
        '"collections":$sorted,"counts":{"clients":0,"rates":2},'
        '"format":"livre-de-caisse","version":1,"withPhotos":false}';
    expect(file['sha256'], sha256.convert(utf8.encode(whole)).toString());
  });

  test("l'empreinte ne dépend pas de l'ordre des clés", () {
    Object? hash(Map<String, Object?> data) => _json(
      _backup({
        'rates': [(path: 'rates/r1', data: data)],
      }),
    )['sha256'];
    expect(hash({'a': 1, 'b': 2}), hash({'b': 2, 'a': 1}));
    expect(hash({'a': 1, 'b': 2}), isNot(hash({'a': 1, 'b': 3})));
  });

  test('les collections copiées sont celles des règles', () {
    final rules = _ruleCollections();
    // Une invitation ouvre un accès : elle n'est jamais copiée.
    // Un rapport de plantage n'est pas une donnée de la radio, et s'efface.
    const left = ['invites', 'crashReports'];
    expect(rules.top, {...backupCollections, ...left});
    for (final name in left) {
      expect(backupCollections, isNot(contains(name)));
    }
    expect(rules.book, {...backupBookCollections, backupPhotos});
    expect(backupBookCollections, isNot(contains(backupPhotos)));
  });

  group('relecture', () {
    const notABackup =
        "Ce fichier n'est pas une sauvegarde de Livre de Caisse.";
    const damaged = 'Ce fichier a été modifié ou est abîmé.';
    const newer =
        "Cette sauvegarde vient d'une version plus récente de l'application.";

    Matcher refused(String message) => throwsA(
      isA<BackupException>().having((e) => e.messageFr, 'message', message),
    );

    final good = _backup({
      'books': [
        (path: 'books/b1', data: const {'name': 'Caisse Essai'}),
      ],
      'operations': [
        (
          path: 'books/b1/operations/o1',
          data: {
            'amountCents': 2500,
            'ratio': 1.5,
            'at': Timestamp(1798000000, 5),
          },
        ),
      ],
      'clients': const [],
    });

    Uint8List bytes(Object? json) => utf8.encode(jsonEncode(json));

    /// La sauvegarde changée par [edit] ; avec [sign], l'empreinte est refaite.
    Uint8List edited(
      void Function(Map<String, Object?> json) edit, {
      bool sign = false,
    }) {
      final json = _json(good);
      edit(json);
      if (sign) json['sha256'] = backupChecksum(json);
      return bytes(json);
    }

    Map<String, Object?> operation(Map<String, Object?> json) =>
        ((json['collections']! as Map)['operations'] as List).single
            as Map<String, Object?>;

    test('tout revient, vide compris', () {
      final back = decodeBackup(encodeBackup(good));
      expect(back.at, good.at);
      expect(back.byName, 'Awa Essai');
      expect(back.withPhotos, isFalse);
      expect(back.collections.keys, unorderedEquals(good.collections.keys));
      expect(back.collections['clients'], isEmpty);
      final op = back.collections['operations']!.single;
      expect(op.path, 'books/b1/operations/o1');
      expect(op.data, good.collections['operations']!.single.data);
    });

    test('avec les photos', () {
      final photos = _backup({
        'attachments': [
          (
            path: 'books/b1/attachments/o1',
            data: {
              'bytes': Blob(Uint8List.fromList([1, 2])),
            },
          ),
        ],
      }, withPhotos: true);
      final back = decodeBackup(encodeBackup(photos));
      expect(back.withPhotos, isTrue);
      expect(back.collections['attachments'], hasLength(1));
    });

    test("autre chose qu'une sauvegarde", () {
      final whole = encodeBackup(good);
      for (final file in [
        Uint8List(0),
        Uint8List.sublistView(whole, 0, whole.length ~/ 2),
        Uint8List.sublistView(whole, 0, whole.length - 1),
        Uint8List.fromList([0x50, 0x4b, 3, 4, 0xff, 0xfe]),
        bytes(null),
        bytes([1]),
        bytes({'format': 'autre', 'version': 1}),
        bytes({'version': 1}),
        edited((j) => j.remove('version')),
        edited((j) => j['version'] = 0),
      ]) {
        expect(() => decodeBackup(file), refused(notABackup));
      }
    });

    test('version suivante : dite avant tout autre contrôle', () {
      expect(
        () => decodeBackup(edited((j) => j['version'] = 2)),
        refused(newer),
      );
      expect(
        () => decodeBackup(bytes({'format': 'livre-de-caisse', 'version': 2})),
        refused(newer),
      );
    });

    test('contenu ou empreinte changés', () {
      for (final edit in <void Function(Map<String, Object?>)>[
        (j) => (operation(j)['data']! as Map)['amountCents'] = 2501,
        (j) => (j['collections']! as Map).remove('operations'),
        (j) => ((j['collections']! as Map)['operations'] as List).clear(),
        (j) => j['sha256'] = '0' * 64,
        (j) => j.remove('sha256'),
        (j) => j.remove('collections'),
      ]) {
        expect(() => decodeBackup(edited(edit)), refused(damaged));
      }
    });

    test("date, auteur ou photos de l'en-tête changés", () {
      for (final edit in <void Function(Map<String, Object?>)>[
        (j) => j['at'] = '2026-12-25T09:05:00.000Z',
        (j) => j['by'] = 'Autre Essai',
        (j) => j['withPhotos'] = true,
      ]) {
        expect(() => decodeBackup(edited(edit)), refused(damaged));
      }
    });

    test('en-tête en désaccord avec le contenu, même avec une empreinte '
        'refaite', () {
      for (final edit in <void Function(Map<String, Object?>)>[
        (j) => (j['counts']! as Map)['operations'] = 2,
        (j) => (j['counts']! as Map).remove('clients'),
        (j) => (j['counts']! as Map)['rates'] = 0,
        (j) => j.remove('counts'),
        (j) => j['withPhotos'] = true,
        (j) => j['withPhotos'] = 'non',
        (j) => j['at'] = 'hier',
        (j) => j['by'] = null,
        // Une collection que l'application ne connaît pas.
        for (final (name, path) in [
          ('invites', 'invites/i1'),
          ('autres', 'books/b1/autres/x1'),
        ])
          (j) {
            (j['collections']! as Map)[name] = [
              {'path': path, 'data': <String, Object?>{}},
            ];
            (j['counts']! as Map)[name] = 1;
          },
      ]) {
        expect(() => decodeBackup(edited(edit, sign: true)), refused(damaged));
      }
    });

    test("contenu impossible, même avec une empreinte refaite", () {
      for (final edit in <void Function(Map<String, Object?>)>[
        for (final value in <Object?>[
          {
            r'$ts': [999999999999, 0],
          },
          {
            r'$ts': [0, -1],
          },
          {r'$ts': 'x'},
          {r'$b64': '***'},
          {r'$num': 'x'},
          {r'$autre': 1},
          1.5,
        ])
          (j) => (operation(j)['data']! as Map)['at'] = value,
        (j) => operation(j)['data'] = 3,
        (j) => operation(j)['data'] = {
          r'$ts': [1, 0],
        },
        (j) => operation(j).remove('path'),
        for (final path in [
          'operations/o1',
          'books/b1/debts/o1',
          'books/b1/operations/',
          'autre/b1/operations/o1',
          'books/b1/operations/o1/x/y',
        ])
          (j) => operation(j)['path'] = path,
        (j) {
          final docs = (j['collections']! as Map)['operations'] as List;
          docs.add(docs.single);
          (j['counts']! as Map)['operations'] = 2;
        },
      ]) {
        expect(() => decodeBackup(edited(edit, sign: true)), refused(damaged));
      }
    });

    test('plus de 200 Mo : refusé sans être lu', () {
      expect(
        () => decodeBackup(Uint8List(backupMaxBytes + 1)),
        refused(
          "Ce fichier dépasse 200 Mo : l'application ne peut pas le lire.",
        ),
      );
    });
  });
}
