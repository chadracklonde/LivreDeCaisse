import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/article.dart';
import '../domain/backup.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/doc_settings.dart';
import '../domain/document_ops.dart' show foldText;
import '../domain/member.dart';
import '../domain/operation.dart';
import '../domain/organization.dart';
import '../domain/permission.dart';
import '../domain/restore.dart';
import 'audit_log.dart';
import 'book_repository.dart';
import 'operation_repository.dart';

const _pageSize = 500;

const _restoreWaits =
    'Des saisies de cet appareil attendent encore la réponse du serveur. '
    'Réessayez quand elles sont envoyées.';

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

/// Livre où une restauration peut continuer : il ne contient qu'elle.
/// [already] compte les opérations déjà remises en place. [otherCopy] : date
/// d'une autre sauvegarde dont elles viennent, si c'est le cas.
typedef RestoreTarget = ({Book book, int already, String? otherCopy});

/// Fin d'une restauration, arrêtée ou non.
class RestoreResult {
  const RestoreResult({
    required this.bookId,
    required this.bookName,
    required this.added,
    required this.alreadyThere,
    required this.deleted,
    this.stopped,
    this.balanceProblem,
  });

  /// Livre rempli, à redonner pour continuer.
  final String bookId, bookName;

  /// Opérations ajoutées cette fois, et celles que le serveur avait déjà.
  final int added, alreadyThere;

  /// Opérations supprimées de la sauvegarde, laissées de côté.
  final int deleted;

  /// Ce qui l'a arrêtée ; `null` si toutes les opérations y sont.
  final String? stopped;

  /// Écart avec le solde sauvegardé, ou solde impossible à relire ; `null` s'il
  /// est le même, ou si la restauration est arrêtée.
  final String? balanceProblem;
}

/// Copie de l'espace entier, lue au serveur, jamais dans le cache ; et retour
/// de ce qui peut l'être, sans jamais rien remplacer.
class BackupRepository {
  BackupRepository(
    this._db, {
    this._now = DateTime.now,
    BookRepository? books,
    OperationRepository? operations,
  }) : _bookRepo = books ?? BookRepository(_db, AuditLog(_db)),
       _operations = operations ?? OperationRepository(_db, AuditLog(_db));

  final FirebaseFirestore _db;
  final DateTime Function() _now;
  final BookRepository _bookRepo;
  final OperationRepository _operations;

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
    int size, {
    String waiting =
        'Des saisies de cet appareil attendent encore la réponse du serveur. '
        "Aucun fichier n'a été fait. Réessayez quand elles sont envoyées.",
  }) async* {
    final query = docs.orderBy(FieldPath.documentId);
    QueryDocumentSnapshot<Map<String, dynamic>>? last;
    while (true) {
      final snap = await (last == null ? query : query.startAfterDocument(last))
          .limit(size)
          .get(const GetOptions(source: Source.server))
          .timeout(_pageLimit);
      if (snap.metadata.hasPendingWrites) {
        throw OperationException(waiting);
      }
      if (snap.metadata.isFromCache) throw StateError('Réponse du cache');
      yield snap.docs;
      if (snap.docs.length < size) return;
      last = snap.docs.last;
    }
  }

  // ----------------------------------------------------- Restaurer un livre

  /// Livres où la restauration de [oldBookId] peut continuer : non archivés, de
  /// même sorte et de même ouverture, qui ne contiennent qu'elle. Un livre vide
  /// doit en plus porter le nom qu'elle donne. Tout vient du serveur.
  Future<List<RestoreTarget>> restoreTargets(
    String ws,
    Backup b,
    String oldBookId,
  ) async {
    final plan = _plan(b, oldBookId);
    return [
      for (final book in await _serverBooks(ws))
        if (await _known(ws, book, plan) case final ids?)
          (
            book: book,
            already: ids.length,
            otherCopy: ids.isEmpty ? null : await _otherCopy(ws, book.id, b),
          ),
    ];
  }

  static const _logStart = 'Restauration de « ', _logDate = ' » du ';

  static String _copyDate(Backup b) {
    final at = b.at.toLocal();
    String two(int n) => '$n'.padLeft(2, '0');
    return '${formatDay(at)} à ${two(at.hour)}:${two(at.minute)}';
  }

  /// Date d'une sauvegarde autre que [b] déjà servie à remplir le livre
  /// [bookId], d'après le journal, ou `null`.
  Future<String?> _otherCopy(String ws, String bookId, Backup b) async {
    final log = await _workspace(ws)
        .collection('audit')
        .where('targetId', isEqualTo: bookId)
        .get(const GetOptions(source: Source.server))
        .timeout(serverReadLimit);
    for (final entry in log.docs) {
      if (entry.data()['detail'] case final String detail
          when detail.startsWith(_logStart) && detail.contains(_logDate)) {
        final date = detail.split(_logDate).last;
        if (date != _copyDate(b)) return date;
      }
    }
    return null;
  }

  /// Remet les opérations actives du livre [oldBookId] de [b] dans un livre neuf,
  /// ou dans [intoBookId], un livre de [restoreTargets], contrôlé de nouveau ici.
  ///
  /// Une transaction par ligne, dont l'identifiant se calcule : relancée après un
  /// arrêt, elle n'ajoute que ce qui manque. [perDay] : lignes ajoutées au plus.
  /// [proceed] est demandé avant chaque ligne ; faux, elle s'arrête.
  ///
  /// Une erreur qui ressort veut dire qu'aucune opération n'a été écrite ; au
  /// pire, le livre neuf existe, vide. Ensuite, [RestoreResult.stopped] dit
  /// l'arrêt.
  Future<RestoreResult> restoreBook(
    String ws,
    Member by,
    Backup b,
    String oldBookId, {
    String? intoBookId,
    int perDay = restorePerDay,
    bool Function()? proceed,
    void Function(int done, int total)? onProgress,
  }) async {
    final start = _now();
    if (!by.can(Permission.backup, start)) {
      throw const OperationException(
        'Seul le Directeur peut restaurer un livre.',
      );
    }
    final plan = _plan(b, oldBookId);
    if (plan.problem case final problem?) throw OperationException(problem);
    for (final op in plan.operations) {
      try {
        OperationRepository.checkValues(op);
      } on OperationException catch (e) {
        throw OperationException(
          "L'opération « ${op.title} » de la sauvegarde ne peut pas être "
          "remise en place : ${e.messageFr} Rien n'a été restauré.",
        );
      }
    }
    // Lus d'abord : hors ligne, la création du livre attendrait en file.
    final books = await _serverBooks(ws);
    final String bookId, bookName;
    var known = const <String>{};
    if (intoBookId == null) {
      bookName = restoredBookName(plan.saved.name);
      bookId = await _createFor(ws, by, plan.saved, bookName);
    } else {
      final book = books.where((x) => x.id == intoBookId).firstOrNull;
      final ids = book == null ? null : await _known(ws, book, plan);
      if (book == null || ids == null) {
        throw const OperationException(
          "Ce livre ne peut pas recevoir cette restauration : il n'est plus là, "
          "ou il contient autre chose. Rien n'a été restauré.",
        );
      }
      bookId = book.id;
      bookName = book.name;
      known = ids;
    }

    final total = plan.operations.length;
    var added = 0, there = known.length;
    RestoreResult result({String? stopped, String? balanceProblem}) =>
        RestoreResult(
          bookId: bookId,
          bookName: bookName,
          added: added,
          alreadyThere: there,
          deleted: plan.deleted,
          stopped: stopped,
          balanceProblem: balanceProblem,
        );

    onProgress?.call(there, total);
    if (there < total || intoBookId == null) {
      try {
        await _operations.logImport(
          ws,
          by,
          bookId: bookId,
          detail: '$_logStart${plan.saved.name}$_logDate${_copyDate(b)}',
        );
      } catch (e) {
        return result(stopped: importStartFailure(e));
      }
    }
    for (final (i, old) in plan.operations.indexed) {
      if (known.contains(restoredOperationId(old.id))) continue;
      if (!(proceed?.call() ?? true)) {
        return result(stopped: 'Restauration interrompue.');
      }
      if (added >= perDay) return result(stopped: importQuotaMessage);
      try {
        final isNew = await _operations.importLine(
          ws,
          by,
          restoredOperation(
            old,
            bookId: bookId,
            by: by,
            // L'ordre d'un même jour se lit dans l'heure de saisie.
            at: start.add(Duration(milliseconds: i)),
          ),
        );
        isNew ? added++ : there++;
      } catch (e) {
        return result(stopped: _lineFailure(e, old));
      }
      onProgress?.call(added + there, total);
    }
    return result(balanceProblem: await _balanceProblem(ws, bookId, plan));
  }

  static String _lineFailure(Object e, Operation op) {
    final unconfirmed = e is OperationUnconfirmedException
        ? "L'opération en cours n'a pas pu être vérifiée : elle est peut-être "
              'enregistrée, la reprise le dira.'
        : null;
    if (isQuotaError(e)) return [importQuotaMessage, ?unconfirmed].join(' ');
    return unconfirmed ??
        switch (e) {
          OperationException(:final messageFr) => messageFr,
          FirebaseException(code: 'permission-denied') =>
            'Le serveur a refusé « ${op.title} » du ${formatDay(op.date)}.',
          _ => 'Connexion interrompue.',
        };
  }

  Future<String?> _balanceProblem(
    String ws,
    String bookId,
    BookRestore plan,
  ) async {
    try {
      final book = await _bookRepo
          .fromServer(ws, bookId)
          .timeout(serverReadLimit);
      return restoredBalanceProblem(book!, plan.saved);
    } catch (_) {
      return "Le solde du livre restauré n'a pas pu être relu : vérifiez qu'il "
          'est de ${balancesText(plan.saved)}.';
    }
  }

  static BookRestore _plan(Backup b, String oldBookId) =>
      bookRestores(b).books.where((r) => r.saved.id == oldBookId).firstOrNull ??
      (throw const OperationException(
        "Ce livre n'est pas dans cette sauvegarde, ou il y est illisible.",
      ));

  Future<String> _createFor(
    String ws,
    Member by,
    Book saved,
    String name,
  ) => _bookRepo
      .createBook(
        ws,
        by,
        name: name,
        type: saved.type,
        color: saved.color,
        openingUsdCents: saved.openingUsdCents,
        openingCdfCents: saved.openingCdfCents,
      )
      .timeout(
        serverReadLimit,
        onTimeout: () => throw OperationException(
          "La création du livre « $name » n'est pas encore confirmée par le "
          "serveur. Aucune opération n'a été restaurée. Vérifiez la "
          'connexion : une fois créé, ce livre vous sera proposé ici.',
        ),
      );

  /// Livres lisibles, lus au serveur. Refuse tant qu'une écriture de cet
  /// appareil attend : un livre pas encore créé y paraîtrait déjà.
  Future<List<Book>> _serverBooks(String ws) async {
    final books = <Book>[];
    await for (final page in _pages(
      _workspace(ws).collection('books'),
      _pageSize,
      waiting: _restoreWaits,
    )) {
      for (final d in page) {
        try {
          books.add(Book.fromMap(d.id, d.data()));
        } on Object {
          // Illisible : jamais une destination.
        }
      }
    }
    return books;
  }

  /// Opérations de [plan] déjà dans [book], ou `null` si ce livre n'est pas une
  /// destination pour lui (voir [restoreTargets]).
  Future<Set<String>?> _known(String ws, Book book, BookRestore plan) async {
    final saved = plan.saved;
    if (book.archived ||
        book.id == saved.id ||
        book.type != saved.type ||
        book.openingUsdCents != saved.openingUsdCents ||
        book.openingCdfCents != saved.openingCdfCents) {
      return null;
    }
    final ids = await _operations
        .importedIds(ws, book.id, prefix: restoredIdPrefix)
        .timeout(_pageLimit);
    final count = await _workspace(ws)
        .collection('books')
        .doc(book.id)
        .collection('operations')
        .count()
        .get()
        .timeout(serverReadLimit);
    // Compté après : une saisie arrivée entre-temps écarte le livre.
    if (count.count != ids.length || !plan.ids.containsAll(ids)) return null;
    return ids.isEmpty && book.name != restoredBookName(saved.name)
        ? null
        : ids;
  }

  // ------------------------------------------------- Ajouter ce qui manque

  /// Ajoute les clients, les articles, les réglages des documents et le profil de
  /// [b] qui manquent, à leur identifiant d'origine ; rend leur nombre. Rien
  /// n'est jamais remplacé : un client ou un article du même nom, à la casse et
  /// aux accents près, suffit.
  ///
  /// Relancée après une erreur, elle n'ajoute que le reste. Ce qui est illisible
  /// dans [b] est dit par une [OperationException], une fois le reste ajouté.
  Future<int> restoreMissing(String ws, Member by, Backup b) async {
    if (!by.can(Permission.backup, _now())) {
      throw const OperationException(
        'Seul le Directeur peut reprendre une sauvegarde.',
      );
    }
    final root = _workspace(ws);
    var added = 0, unreadable = 0;

    bool readable(void Function() read) {
      try {
        read();
        return true;
      } on Object {
        unreadable++;
        return false;
      }
    }

    Future<void> addNamed(
      String collection,
      String field,
      void Function(BackupDoc doc) read,
    ) async {
      final docs = [
        for (final doc in b.collections[collection] ?? const <BackupDoc>[])
          if (readable(() => read(doc))) doc,
      ];
      if (docs.isEmpty) return;
      final names = <String>{};
      await for (final page in _pages(
        root.collection(collection),
        _pageSize,
        waiting: _restoreWaits,
      )) {
        for (final d in page) {
          if (d.data()[field] case final String name) {
            names.add(foldText(name.trim()));
          }
        }
      }
      for (final (:path, :data) in docs) {
        if (names.contains(foldText((data[field]! as String).trim()))) continue;
        if (await _addIfAbsent(root, path, data)) added++;
      }
    }

    Future<void> addOne(BackupDoc doc) async {
      if (await _addIfAbsent(root, doc.path, doc.data)) added++;
    }

    BackupDoc? single(String path) => b.collections[path.split('/').first]
        ?.where((doc) => doc.path == path)
        .firstOrNull;

    await addNamed(
      'clients',
      'name',
      (doc) => Client.fromMap(doc.path, doc.data),
    );
    await addNamed(
      'articles',
      'designation',
      (doc) => Article.fromMap(doc.path, doc.data),
    );
    final settings = single('docSettings/main');
    if (settings != null &&
        readable(() => DocSettings.fromMap(settings.data))) {
      await addOne(settings);
    }
    final profile = single('organization/main');
    if (profile != null && readable(() => Organization.fromMap(profile.data))) {
      final now = await root
          .collection('organization')
          .doc('main')
          .get(const GetOptions(source: Source.server))
          .timeout(serverReadLimit);
      if (!now.exists) {
        // Le profil en dernier : arrêtés avant lui, les ajouts reprennent. Avec
        // un autre profil, une signature pourrait être celle d'un autre.
        for (final image in b.collections['branding'] ?? const <BackupDoc>[]) {
          await addOne(image);
        }
        await addOne(profile);
      }
    }
    if (unreadable > 0) {
      throw OperationException(
        "Éléments ajoutés : $added. D'autres sont illisibles dans la "
        "sauvegarde et n'ont pas été repris : $unreadable.",
      );
    }
    return added;
  }

  /// Écrit le document [path] s'il n'existe pas ; faux s'il existe. Une
  /// transaction : elle voit une création faite au même moment, et hors ligne
  /// elle échoue au lieu d'attendre.
  Future<bool> _addIfAbsent(
    DocumentReference<Map<String, dynamic>> root,
    String path,
    Map<String, Object?> data,
  ) {
    final [collection, id] = path.split('/');
    final ref = root.collection(collection).doc(id);
    return _db.runTransaction((tx) async {
      if ((await tx.get(ref)).exists) return false;
      tx.set(ref, {...data});
      return true;
    });
  }
}
