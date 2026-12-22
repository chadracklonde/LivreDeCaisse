import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/article.dart';
import '../domain/client.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_ops.dart';
import '../domain/member.dart';
import 'loaded.dart';

/// Répertoire de clients et d'articles, numéro de départ de chaque type de
/// document et réglages des documents (`workspaces/{ws}/...`).
///
/// Les règles réservent ces chemins au Directeur et au Chargé des finances ;
/// l'écran vérifie le rôle. Ici, une lecture refusée ne fait pas échouer le
/// flux : liste vide (incomplète), réglages par défaut, numéro inconnu.
class DirectoryRepository {
  DirectoryRepository(this._db);

  final FirebaseFirestore _db;

  DocumentReference<Map<String, dynamic>> _ws(String ws) =>
      _db.collection('workspaces').doc(ws);

  CollectionReference<Map<String, dynamic>> _clients(String ws) =>
      _ws(ws).collection('clients');

  CollectionReference<Map<String, dynamic>> _articles(String ws) =>
      _ws(ws).collection('articles');

  DocumentReference<Map<String, dynamic>> _settings(String ws) =>
      _ws(ws).collection('docSettings').doc('main');

  DocumentReference<Map<String, dynamic>> _seed(String ws, DocType t) =>
      _ws(ws).collection('numbering').doc(t.code);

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
  Future<String> saveClient(String ws, Client c) async {
    final ref = c.id.isEmpty ? _clients(ws).doc() : _clients(ws).doc(c.id);
    await ref.set(c.toMap());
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
    return saveClient(ws, Client(id: '', name: clean));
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
  Future<String> saveArticle(String ws, Article a) async {
    final ref = a.id.isEmpty ? _articles(ws).doc() : _articles(ws).doc(a.id);
    await ref.set(a.toMap());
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

  Future<void> saveSettings(String ws, DocSettings s) =>
      _settings(ws).set(s.toMap());

  // ------------------------------------------------------ Numéro de départ

  /// Dernier numéro utilisé pour [t] ; `null` s'il n'est pas défini (ou
  /// illisible, ou lecture refusée).
  Stream<String?> watchSeed(String ws, DocType t) => _seed(ws, t)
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

  /// Enregistre le dernier numéro utilisé : le prochain document en prendra le
  /// suivant. Refuse un numéro vide ou de plus de 60 caractères.
  Future<void> setSeed(
    String ws,
    DocType t,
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
    await _seed(ws, t).set({
      'lastNumber': n,
      'setByUid': by.uid,
      'setAt': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
  }
}
