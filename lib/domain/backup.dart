import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart' show Blob, Timestamp;
import 'package:crypto/crypto.dart';

const backupFormat = 'livre-de-caisse', backupVersion = 1;

/// Plus gros fichier que l'application relit : 200 Mo.
const backupMaxBytes = 200 * 1024 * 1024;

/// Collections de l'espace toujours copiées. Les invitations n'y sont pas :
/// elles ouvrent un accès (décision D39), et leur code est retiré des fiches
/// membres. Les rapports de plantage non plus : ils s'effacent, et ne disent rien
/// des comptes de la radio. Restent aussi en dehors, hors de l'espace, les fiches publiques de
/// vérification et les coordonnées de la page publique.
const backupCollections = [
  'organization',
  'branding',
  'members',
  'clients',
  'articles',
  'docSettings',
  'numbering',
  'rates',
  'documents',
  'payments',
  'receipts',
  'transfers',
  'audit',
  'alertSettings',
  'books',
];

/// Collections de chaque livre toujours copiées ; dans [Backup.collections],
/// celles de tous les livres sont réunies.
const backupBookCollections = [
  'operations',
  'closures',
  'debts',
  'debtPayments',
  'budgets',
  'goals',
  'goalMoves',
  'recurrences',
];

/// Photos des reçus de chaque livre, copiées sur demande.
const backupPhotos = 'attachments';

/// Un document copié. `path` part de l'espace : `books/b1/operations/o1`.
typedef BackupDoc = ({String path, Map<String, Object?> data});

/// Copie complète de l'espace. Une collection vide y est, sans document ; une
/// collection absente n'a pas été copiée (les photos, sans [withPhotos]).
class Backup {
  const Backup({
    required this.at,
    required this.byName,
    required this.withPhotos,
    required this.collections,
  });

  /// Début de la lecture.
  final DateTime at;
  final String byName;
  final bool withPhotos;
  final Map<String, List<BackupDoc>> collections;
}

/// Fichier refusé ; [messageFr] dit pourquoi.
class BackupException implements Exception {
  const BackupException(this.messageFr);

  final String messageFr;

  @override
  String toString() => messageFr;
}

const backupTooLarge = BackupException(
  "Ce fichier dépasse 200 Mo : l'application ne peut pas le lire.",
);
const _notABackup = BackupException(
  "Ce fichier n'est pas une sauvegarde de Livre de Caisse.",
);
const _newer = BackupException(
  "Cette sauvegarde vient d'une version plus récente de l'application.",
);
const _damaged = BackupException('Ce fichier a été modifié ou est abîmé.');

/// Nom du fichier d'une copie commencée à [at] ; jour de l'appareil.
String backupFileName(DateTime at, String extension) {
  final day = at.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  return 'Sauvegarde-${day.year}-${two(day.month)}-${two(day.day)}.$extension';
}

/// Le fichier : `{format, version, at, by, withPhotos, counts, collections,
/// sha256}`. L'empreinte est celle de [backupChecksum]. [FormatException] si une
/// donnée n'a pas d'écriture sûre : rien n'est laissé de côté en silence.
Uint8List encodeBackup(Backup b) {
  final body = _sortedJson({
    'format': backupFormat,
    'version': backupVersion,
    'at': b.at.toUtc().toIso8601String(),
    'by': b.byName,
    'withPhotos': b.withPhotos,
    'counts': {
      for (final MapEntry(:key, :value) in b.collections.entries)
        key: value.length,
    },
    'collections': {
      for (final MapEntry(:key, :value) in b.collections.entries)
        key: [
          for (final doc in value)
            {'data': encodeBackupValue(doc.data), 'path': doc.path},
        ],
    },
  });
  final bytes = utf8.encode(body);
  // L'empreinte s'ajoute au texte même qu'elle contrôle, à la place de
  // l'accolade finale.
  return (BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(bytes, 0, bytes.length - 1))
        ..add(utf8.encode(',"sha256":"${sha256.convert(bytes)}"}')))
      .takeBytes();
}

/// Relit le fichier d'[encodeBackup], ou lève [BackupException] : tout est
/// contrôlé avant de rendre quoi que ce soit.
///
/// L'empreinte couvre l'en-tête comme les collections. Les comptes et les photos
/// sont en plus comparés à ces dernières.
Backup decodeBackup(Uint8List bytes) {
  if (bytes.length > backupMaxBytes) throw backupTooLarge;
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on Object {
    throw _notABackup;
  }
  if (json is! Map || json['format'] != backupFormat) throw _notABackup;
  // Avant tout le reste : une version suivante peut être faite autrement.
  final version = json['version'];
  if (version is! int || version < 1) throw _notABackup;
  if (version > backupVersion) throw _newer;
  try {
    return _checked(json);
  } on Object {
    throw _damaged;
  }
}

/// Lève une erreur, n'importe laquelle, au premier écart.
Backup _checked(Map<Object?, Object?> json) {
  if (json
      case {
        'at': final String at,
        'by': final String by,
        'withPhotos': final bool withPhotos,
        'counts': final Map<Object?, Object?> counts,
        'collections': final Map<Object?, Object?> written,
        'sha256': final String checksum,
      }
      when backupChecksum(json) == checksum) {
    if (withPhotos != written.containsKey(backupPhotos) ||
        counts.length != written.length) {
      throw _damaged;
    }
    final collections = <String, List<BackupDoc>>{};
    for (final MapEntry(key: name as String, value: docs as List)
        in written.entries) {
      if (!backupCollections.contains(name) && !_isPerBook(name)) {
        throw _damaged;
      }
      if (counts[name] != docs.length) throw _damaged;
      final seen = <String>{};
      collections[name] = [
        for (final doc in docs)
          if (doc
              case {
                'path': final String path,
                'data': final Map<Object?, Object?> data,
              }
              when _isPathIn(name, path) && seen.add(path))
            (path: path, data: decodeBackupValue(data)! as Map<String, Object?>)
          else
            throw _damaged,
      ];
    }
    return Backup(
      at: DateTime.parse(at),
      byName: by,
      withPhotos: withPhotos,
      collections: collections,
    );
  }
  throw _damaged;
}

/// Vrai si [path] mène à un document de la collection [name].
bool _isPathIn(String name, String path) {
  final parts = path.split('/');
  if (parts.contains('')) return false;
  return switch (parts) {
    [final top, _] => top == name && !_isPerBook(name),
    ['books', _, final sub, _] =>
      sub == name && !backupCollections.contains(name),
    _ => false,
  };
}

bool _isPerBook(String name) =>
    name == backupPhotos || backupBookCollections.contains(name);

/// Empreinte du fichier [json], tel que relu par `jsonDecode` : celle de son
/// texte JSON sans `sha256` ni espace, en UTF-8, clés triées à toute profondeur.
/// Date, auteur et photos y sont donc, comme les collections.
///
/// Les clés sont triées de nouveau ici, car un navigateur relit en premier et
/// dans l'ordre des nombres celles qui ressemblent à des entiers (les billets
/// d'une clôture) : comparer le texte relu tel quel échouerait.
String backupChecksum(Map<Object?, Object?> json) => sha256
    .convert(utf8.encode(_sortedJson({...json}..remove('sha256'))))
    .toString();

String _sortedJson(Object? json) => jsonEncode(_sorted(json));

Object? _sorted(Object? json) => switch (json) {
  List() => [for (final v in json) _sorted(v)],
  Map() => {
    for (final key in json.keys.cast<String>().toList()..sort())
      key: _sorted(json[key]),
  },
  _ => json,
};

/// [value] en JSON. Ce que JSON ne sait pas dire porte une clé en
/// `$` : `{"$ts": [secondes, nanosecondes]}`, `{"$b64": octets}` et
/// `{"$num": "1.5"}` pour un nombre à virgule, dont l'écriture change entre le
/// navigateur et les autres appareils.
Object? encodeBackupValue(Object? value) => switch (value) {
  null || bool() || int() || String() => value,
  double() => {r'$num': '$value'},
  Timestamp() => {
    r'$ts': [value.seconds, value.nanoseconds],
  },
  Blob() => {r'$b64': base64Encode(value.bytes)},
  List() => [for (final v in value) encodeBackupValue(v)],
  Map() => {
    for (final MapEntry(:key as String, :value) in value.entries)
      if (key.startsWith(r'$'))
        key: throw FormatException('Clé réservée', key)
      else
        key: encodeBackupValue(value),
  },
  _ => throw FormatException('Valeur sans écriture : ${value.runtimeType}'),
};

/// L'inverse de [encodeBackupValue]. [FormatException] si une clé en `$` est
/// inconnue ou mal remplie, ou pour un nombre à virgule écrit tel quel.
Object? decodeBackupValue(Object? json) => switch (json) {
  // Avant `double` : dans un navigateur, tout entier en est un aussi.
  int() => json,
  double() => throw FormatException('Nombre à virgule', '$json'),
  List() => [for (final v in json) decodeBackupValue(v)],
  {r'$num': final String text} when json.length == 1 => double.parse(text),
  {r'$ts': [final int seconds, final int nanoseconds]} when json.length == 1 =>
    _timestamp(seconds, nanoseconds),
  {r'$b64': final String text} when json.length == 1 => Blob(
    base64Decode(text),
  ),
  Map() => <String, Object?>{
    for (final MapEntry(:key as String, :value) in json.entries)
      if (key.startsWith(r'$'))
        key: throw FormatException('Clé réservée', key)
      else
        key: decodeBackupValue(value),
  },
  _ => json,
};

Timestamp _timestamp(int seconds, int nanoseconds) {
  try {
    return Timestamp(seconds, nanoseconds);
  } on ArgumentError {
    throw FormatException('Date hors limites', '$seconds, $nanoseconds');
  }
}
