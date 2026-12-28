import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/backup.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import 'operation_repository.dart' show OperationException, serverReadLimit;

const _pageSize = 500;

/// Une photo pèse jusqu'à 250 Ko : une page de 500 ne passerait pas sur un
/// réseau lent.
const _photoPageSize = 10;

/// Au-delà, le serveur est tenu pour sans réponse.
const _pageLimit = Duration(minutes: 1);

/// Documents couverts par une lecture facturée, quand le serveur compte.
const _countedPerRead = 1000;

typedef _Source = ({
  String name,
  CollectionReference<Map<String, dynamic>> docs,
});

/// Copie de l'espace entier, lue au serveur, jamais dans le cache.
class BackupRepository {
  BackupRepository(this._db, {this._now = DateTime.now});

  final FirebaseFirestore _db;
  final DateTime Function() _now;

  /// Lectures facturées, à peu près, d'un appel à [read]. Coûte elle-même un
  /// compte par collection. Toute erreur ressort.
  Future<int> estimateReads(String ws, {required bool photos}) async {
    final books = await _bookIds(ws);
    final counts = await _count(_sources(ws, books, photos: photos));
    var reads = max(1, books.length);
    for (final n in counts) {
      // Une collection vide coûte une lecture ; chacune est comptée deux fois.
      reads += max(1, n) + 2 * max(1, (n / _countedPerRead).ceil());
    }
    return reads;
  }

  /// Lit tout, ou lève une erreur : jamais de copie partielle.
  ///
  /// La lecture n'est pas instantanée. Le serveur compte donc chaque collection
  /// avant et après : un écart avec ce qui a été lu, journal compris, montre un
  /// changement entre-temps, et la copie est refusée.
  ///
  /// [onProgress] est appelé après chaque page ; s'il lève une erreur, la
  /// lecture s'arrête là et l'erreur ressort.
  Future<Backup> read(
    String ws,
    Member by, {
    required bool photos,
    void Function(int done, int total)? onProgress,
  }) async {
    final at = _now();
    if (!by.can(Permission.backup, at)) {
      throw const OperationException(
        'Seul le Directeur peut faire une sauvegarde.',
      );
    }
    final books = await _bookIds(ws);
    final sources = _sources(ws, books, photos: photos);
    final before = await _count(sources);
    final total = before.fold(0, (all, n) => all + n);
    final root = '${_workspace(ws).path}/';
    final collections = <String, List<BackupDoc>>{
      for (final name in _names(photos)) name: [],
    };
    final read = <int>[];
    var done = 0;
    for (final (:name, :docs) in sources) {
      var count = 0;
      await for (final page in _pages(
        docs,
        name == backupPhotos ? _photoPageSize : _pageSize,
      )) {
        collections[name]!.addAll([
          for (final d in page)
            (
              path: d.reference.path.substring(root.length),
              data: {
                for (final MapEntry(:key, :value) in d.data().entries)
                  // Le code d'une invitation n'est jamais copié (D39).
                  if (name != 'members' || key != 'inviteCode') key: value,
              },
            ),
        ]);
        count += page.length;
        onProgress?.call(done += page.length, total);
      }
      read.add(count);
    }
    final after = await _count(sources);
    final same = [
      for (var i = 0; i < sources.length; i++)
        before[i] == read[i] && read[i] == after[i],
      // Un livre arrivé après la première liste n'aurait pas été parcouru.
      collections['books']!.length == books.length,
    ];
    if (same.contains(false)) {
      throw const OperationException(
        "Des données ont changé pendant la copie : elle serait incomplète. "
        "Aucun fichier n'a été fait. Recommencez quand personne n'enregistre.",
      );
    }
    return Backup(
      at: at,
      byName: by.displayName,
      withPhotos: photos,
      collections: collections,
    );
  }

  DocumentReference<Map<String, dynamic>> _workspace(String ws) =>
      _db.collection('workspaces').doc(ws);

  static List<String> _names(bool photos) => [
    ...backupCollections,
    ...backupBookCollections,
    if (photos) backupPhotos,
  ];

  List<_Source> _sources(
    String ws,
    List<String> books, {
    required bool photos,
  }) {
    final root = _workspace(ws);
    return [
      for (final name in _names(photos))
        if (backupCollections.contains(name))
          (name: name, docs: root.collection(name))
        else
          for (final book in books)
            (
              name: name,
              docs: root.collection('books').doc(book).collection(name),
            ),
    ];
  }

  Future<List<String>> _bookIds(String ws) async => [
    await for (final page in _pages(
      _workspace(ws).collection('books'),
      _pageSize,
    ))
      for (final d in page) d.id,
  ];

  /// Comptes du serveur, dans l'ordre de [sources].
  Future<List<int>> _count(List<_Source> sources) => Future.wait([
    for (final s in sources)
      s.docs
          .count()
          .get()
          .timeout(serverReadLimit)
          .then((c) => c.count ?? (throw StateError('Compte absent'))),
  ]);

  /// Tous les documents, par identifiant : cet ordre n'en oublie aucun, même
  /// sans le champ qu'un autre tri demanderait.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _pages(
    CollectionReference<Map<String, dynamic>> docs,
    int size,
  ) async* {
    final query = docs.orderBy(FieldPath.documentId);
    QueryDocumentSnapshot<Map<String, dynamic>>? last;
    while (true) {
      final snap = await (last == null ? query : query.startAfterDocument(last))
          .limit(size)
          .get(const GetOptions(source: Source.server))
          .timeout(_pageLimit);
      if (snap.metadata.hasPendingWrites) {
        throw const OperationException(
          'Des saisies de cet appareil attendent encore la réponse du serveur. '
          "Aucun fichier n'a été fait. Réessayez quand elles sont envoyées.",
        );
      }
      if (snap.metadata.isFromCache) throw StateError('Réponse du cache');
      yield snap.docs;
      if (snap.docs.length < size) return;
      last = snap.docs.last;
    }
  }
}
