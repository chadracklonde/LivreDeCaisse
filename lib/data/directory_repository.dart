import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/article.dart';
import '../domain/client.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_ops.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import 'loaded.dart';
import 'pending_writes.dart';

/// Répertoire de clients et d'articles, numéro de départ de chaque type de
/// document et des reçus, et réglages des documents (`workspaces/{ws}/...`).
///
/// Les règles réservent ces chemins au Directeur et au Chargé des finances ;
/// l'écran vérifie le rôle. Ici, une lecture refusée ne fait pas échouer le
/// flux : liste vide (incomplète), réglages par défaut, numéro inconnu.
/// Fonction d'écriture d'un document.
typedef WriteFn = Future<void> Function(
  DocumentReference<Map<String, dynamic>> ref,
  Map<String, Object?> data,
);

void _check(bool ok, String message) {
  if (!ok) throw ArgumentError(message);
}

void _checkClient(Client c) {
  final n = c.name.trim();
  _check(n.isNotEmpty, 'Le nom du client est vide.');
  _check(n.length <= 120, 'Le nom du client dépasse 120 caractères.');
  _check(c.address.length <= 300, 'L\'adresse dépasse 300 caractères.');
  _check(
    c.phone.length <= maxClientPhoneLength,
    'Le téléphone dépasse $maxClientPhoneLength caractères.',
  );
}

void _checkArticle(Article a) {
  final d = a.designation.trim();
  _check(d.isNotEmpty, 'La désignation est vide.');
  _check(d.length <= 300, 'La désignation dépasse 300 caractères.');
  _check(a.unit.length <= 20, 'L\'unité dépasse 20 caractères.');
  _check(
    a.unit.trim().isEmpty || !RegExp(r'^\d').hasMatch(a.unit.trim()),
    'L\'unité ne peut pas commencer par un chiffre (écrivez « g » et '
    'mettez 500 en quantité).',
  );
  _check(
    a.unitPriceCents >= 0 && a.unitPriceCents <= maxAmountCents,
    'Le prix unitaire est hors limites.',
  );
}

class DirectoryRepository {
  DirectoryRepository(this._db, {PendingWrites? pending, WriteFn? writer})
    : _pending = pending ?? PendingWrites(),
      _write = writer ?? _defaultWrite;

  final FirebaseFirestore _db;
  final PendingWrites _pending;
  final WriteFn _write;

  static Future<void> _defaultWrite(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, Object?> data,
  ) => ref.set(data);

  /// Écriture d'un document (remplaçable dans les tests).

  DocumentReference<Map<String, dynamic>> _ws(String ws) =>
      _db.collection('workspaces').doc(ws);

  CollectionReference<Map<String, dynamic>> _clients(String ws) =>
      _ws(ws).collection('clients');

  CollectionReference<Map<String, dynamic>> _articles(String ws) =>
      _ws(ws).collection('articles');

  DocumentReference<Map<String, dynamic>> _settings(String ws) =>
      _ws(ws).collection('docSettings').doc('main');

  /// Série des reçus, à côté des codes de [DocType].
  static const _receiptSeries = 'receipt';

  DocumentReference<Map<String, dynamic>> _seed(String ws, String series) =>
      _ws(ws).collection('numbering').doc(series);

  /// Objet lisible, ou `null` (et trace) si le document est illisible.
  static T? _readable<T>(String what, String id, T Function() read) {
    try {
      return read();
    } on ArgumentError catch (_) {
    } on StateError catch (_) {
    } on TypeError catch (_) {
    } on FormatException catch (_) {}
    debugPrint('$what illisible ignoré : $id');
    return null;
  }

  Stream<Loaded<List<T>>> _watchList<T>(
    CollectionReference<Map<String, dynamic>> col,
    String what,
    T? Function(String id, Map<String, Object?> data) read,
    String Function(T) sortKey,
  ) {
    return col
        .snapshots(includeMetadataChanges: true)
        .map((snap) {
          final list = <T>[];
          for (final d in snap.docs) {
            final v = _readable<T>(
              what,
              d.id,
              () => read(d.id, Map<String, Object?>.from(d.data()))!,
            );
            if (v != null) list.add(v);
          }
          list.sort(
            (a, b) => foldText(sortKey(a)).compareTo(foldText(sortKey(b))),
          );
          return Loaded<List<T>>(
            list,
            fromCache: snap.metadata.isFromCache,
            skipped: snap.docs.length - list.length,
          );
        })
        .transform(
          StreamTransformer<Loaded<List<T>>, Loaded<List<T>>>.fromHandlers(
            handleData: (v, sink) => sink.add(v),
            handleError: (e, st, sink) {
              debugPrint('Lecture du répertoire refusée : $e');
              sink.add(Loaded<List<T>>(const [], incomplete: true));
            },
          ),
        );
  }

  // --------------------------------------------------------------- Clients

  Stream<Loaded<List<Client>>> watchClients(String ws) =>
      _watchList<Client>(_clients(ws), 'Client', Client.fromMap, (c) => c.name);

  /// Crée (identifiant vide) ou met à jour le client ; renvoie son identifiant.
  ///
  /// Comme les autres écritures de ce dépôt, le futur ne se termine qu'à la
  /// confirmation du serveur : hors ligne il reste en suspens (l'écran montre
  /// « en attente »). L'écriture est tout de même gardée par Firestore.
  Future<String> saveClient(String ws, Client c) async {
    _checkClient(c);
    final ref = c.id.isEmpty ? _clients(ws).doc() : _clients(ws).doc(c.id);
    await _pending.track(_write(ref, c.toMap()));
    return ref.id;
  }

  Future<void> deleteClient(String ws, String id) =>
      _clients(ws).doc(id).delete();

  /// Identifiant du client portant [name] (casse et accents ignorés), créé
  /// s'il n'existe pas. Lit d'abord le cache de l'appareil (réponse immédiate
  /// hors ligne), puis le serveur si le cache n'a rien trouvé.
  Future<String> ensureClient(String ws, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Le nom du client est vide.');
    }
    _check(clean.length <= 120, 'Le nom du client dépasse 120 caractères.');
    final key = foldText(clean);

    String? find(QuerySnapshot<Map<String, dynamic>> snap) {
      for (final d in snap.docs) {
        final n = d.data()['name'];
        if (n is String && foldText(n.trim()) == key) return d.id;
      }
      return null;
    }

    try {
      final hit = find(
        await _clients(ws).get(const GetOptions(source: Source.cache)),
      );
      if (hit != null) return hit;
    } on FirebaseException catch (_) {}
    try {
      final hit = find(
        await _clients(ws)
            .get(const GetOptions(source: Source.server))
            .timeout(_serverWait),
      );
      if (hit != null) return hit;
    } on FirebaseException catch (_) {
    } on TimeoutException catch (_) {}
    // Pas d'attente de la confirmation : hors ligne l'écriture reste en file
    // durable de Firestore, et le document émis copie déjà le nom du client.
    final c = Client(id: '', name: clean);
    _checkClient(c);
    final ref = _clients(ws).doc();
    unawaited(
      _pending
          .track(_write(ref, c.toMap()))
          .catchError((Object e) => debugPrint('Client non enregistré : $e')),
    );
    return ref.id;
  }

  /// Attente maximale du serveur avant de créer le client d'après le cache.
  static const _serverWait = Duration(seconds: 2);

  // -------------------------------------------------------------- Articles

  Stream<Loaded<List<Article>>> watchArticles(String ws) => _watchList<Article>(
    _articles(ws),
    'Article',
    Article.fromMap,
    (a) => a.designation,
  );

  /// Crée (identifiant vide) ou met à jour l'article ; renvoie son identifiant.
  /// Le futur attend le serveur (voir [saveClient]).
  Future<String> saveArticle(String ws, Article a) async {
    _checkArticle(a);
    final ref = a.id.isEmpty ? _articles(ws).doc() : _articles(ws).doc(a.id);
    await _pending.track(_write(ref, a.toMap()));
    return ref.id;
  }

  Future<void> deleteArticle(String ws, String id) =>
      _articles(ws).doc(id).delete();

  // -------------------------------------------------------------- Réglages

  /// Réglages enregistrés ; [DocSettings.defaults] s'il n'y en a pas, s'ils
  /// sont illisibles ou si la lecture est refusée.
  Stream<DocSettings> watchSettings(String ws) =>
      _settings(ws)
          .snapshots()
          .map((snap) {
            final data = snap.data();
            if (!snap.exists || data == null) return DocSettings.defaults;
            return _readable<DocSettings>(
                  'Réglages',
                  snap.id,
                  () => DocSettings.fromMap(Map<String, Object?>.from(data)),
                ) ??
                DocSettings.defaults;
          })
          .transform(
            StreamTransformer<DocSettings, DocSettings>.fromHandlers(
              handleData: (v, sink) => sink.add(v),
              handleError: (e, st, sink) => sink.add(DocSettings.defaults),
            ),
          );

  /// Réglages avec leur provenance. `null` sans `fromCache` : le serveur
  /// confirme qu'il n'y en a pas (valeurs d'origine). `null` avec `fromCache` :
  /// pas encore reçus. `null` avec [Loaded.incomplete] : illisibles ou lecture
  /// refusée. Ne confond jamais ces cas avec des réglages d'origine.
  Stream<Loaded<DocSettings?>> watchSettingsLoaded(String ws) => _settings(ws)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final fromCache = snap.metadata.isFromCache;
        final data = snap.data();
        if (!snap.exists || data == null) {
          return Loaded<DocSettings?>(null, fromCache: fromCache);
        }
        final s = _readable<DocSettings>(
          'Réglages',
          snap.id,
          () => DocSettings.fromMap(Map<String, Object?>.from(data)),
        );
        return s == null
            ? Loaded<DocSettings?>(null, fromCache: fromCache, incomplete: true)
            : Loaded<DocSettings?>(s, fromCache: fromCache);
      })
      .transform(
        StreamTransformer<
          Loaded<DocSettings?>,
          Loaded<DocSettings?>
        >.fromHandlers(
          handleData: (v, sink) => sink.add(v),
          handleError: (e, st, sink) =>
              sink.add(const Loaded<DocSettings?>(null, incomplete: true)),
        ),
      );

  /// Le futur attend le serveur (voir [saveClient]).
  Future<void> saveSettings(String ws, DocSettings s) async {
    _check(s.signOffLabel.length <= 60, 'La mention dépasse 60 caractères.');
    await _pending.track(_write(_settings(ws), s.toMap()));
  }

  // ------------------------------------------------------ Numéro de départ

  /// Dernier numéro utilisé pour [t] ; `null` s'il n'est pas défini (ou
  /// illisible, ou lecture refusée).
  Stream<String?> watchSeed(String ws, DocType t) => _watchSeed(ws, t.code);

  /// Comme [watchSeed], pour les reçus.
  Stream<String?> watchReceiptSeed(String ws) => _watchSeed(ws, _receiptSeries);

  Stream<String?> _watchSeed(String ws, String series) => _seed(ws, series)
      .snapshots()
      .map((snap) {
        final n = snap.data()?['lastNumber'];
        return n is String && n.isNotEmpty ? n : null;
      })
      .transform(
        StreamTransformer<String?, String?>.fromHandlers(
          handleData: (v, sink) => sink.add(v),
          handleError: (e, st, sink) => sink.add(null),
        ),
      );

  /// Comme [watchSeed], mais dit ce que `null` veut dire : [Loaded.fromCache]
  /// tant que le serveur n'a pas répondu (absent du cache = inconnu), et
  /// [Loaded.incomplete] si la lecture est refusée ou si le numéro est
  /// illisible. `null` sans l'un ni l'autre veut seulement dire « pas défini ».
  Stream<Loaded<String?>> watchSeedLoaded(String ws, DocType t) =>
      _watchSeedLoaded(ws, t.code);

  /// Comme [watchSeedLoaded], pour les reçus.
  Stream<Loaded<String?>> watchReceiptSeedLoaded(String ws) =>
      _watchSeedLoaded(ws, _receiptSeries);

  Stream<Loaded<String?>> _watchSeedLoaded(
    String ws,
    String series,
  ) => _seed(ws, series)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final fromCache = snap.metadata.isFromCache;
        if (!snap.exists) return Loaded<String?>(null, fromCache: fromCache);
        final n = snap.data()?['lastNumber'];
        if (n is String && n.isNotEmpty) {
          return Loaded<String?>(n, fromCache: fromCache);
        }
        return Loaded<String?>(null, fromCache: fromCache, incomplete: true);
      })
      .transform(
        StreamTransformer<Loaded<String?>, Loaded<String?>>.fromHandlers(
          handleData: (v, sink) => sink.add(v),
          handleError: (e, st, sink) =>
              sink.add(const Loaded<String?>(null, incomplete: true)),
        ),
      );

  /// Enregistre le dernier numéro utilisé : le prochain document en prendra le
  /// suivant. Refuse un numéro vide ou de plus de 60 caractères.
  Future<void> setSeed(String ws, DocType t, String lastNumber, Member by) =>
      _setSeed(ws, t.code, lastNumber, by);

  /// Comme [setSeed], pour les reçus.
  Future<void> setReceiptSeed(String ws, String lastNumber, Member by) =>
      _setSeed(ws, _receiptSeries, lastNumber, by);

  Future<void> _setSeed(
    String ws,
    String series,
    String lastNumber,
    Member by,
  ) async {
    final n = lastNumber.trim();
    if (n.isEmpty) {
      throw ArgumentError.value(
        lastNumber,
        'lastNumber',
        'Le numéro est vide.',
      );
    }
    if (n.length > 60) {
      throw ArgumentError.value(
        lastNumber,
        'lastNumber',
        'Le numéro dépasse 60 caractères.',
      );
    }
    // Le futur attend le serveur (voir [saveClient]).
    await _pending.track(
      _write(_seed(ws, series), {
        'lastNumber': n,
        'setByUid': by.uid,
        'setAt': DateTime.now().toUtc().millisecondsSinceEpoch,
      }),
    );
  }
}
