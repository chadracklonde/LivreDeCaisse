import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../domain/audit_entry.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/document_ops.dart' as ops;
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/month_labels.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/verification.dart';
import 'audit_log.dart';
import 'directory_repository.dart';
import 'document_outbox.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'organization_repository.dart';
import 'pending_writes.dart';
import 'verification_repository.dart';

export '../domain/numbering.dart' show duplicateIds;

/// Refus côté client, avant toute écriture d'un document.
class DocumentException extends OperationException {
  const DocumentException(super.messageFr);
}

/// Le document ne peut pas être enregistré ; [issue] dit pourquoi. Un document
/// annulé, définitivement figé, donne [DocumentIssue.badStatus].
class DocumentInvalid extends DocumentException {
  DocumentInvalid(this.issue) : super(_message(issue));

  final DocumentIssue issue;

  static String _message(DocumentIssue issue) => switch (issue) {
    DocumentIssue.noLine => 'Ajoutez au moins une ligne.',
    DocumentIssue.tooManyLines => 'Le document a trop de lignes.',
    DocumentIssue.badQuantity => 'Une quantité est nulle.',
    DocumentIssue.badPrice => 'Un prix unitaire est nul.',
    DocumentIssue.lineTooBig => 'Le montant d\'une ligne est trop grand.',
    DocumentIssue.discountTooBig => 'La remise est trop grande.',
    DocumentIssue.totalTooBig => 'Le total est trop grand.',
    DocumentIssue.totalMismatch =>
      'Le total ne correspond pas aux lignes du document.',
    DocumentIssue.noClient => 'Indiquez le client.',
    DocumentIssue.textTooLong => 'Un texte est trop long.',
    DocumentIssue.badStatus =>
      'Le statut du document ne permet pas cette action.',
    DocumentIssue.badDueDate =>
      'L\'échéance ne peut pas être avant la date de la facture.',
  };
}

/// Un autre document du même type, annulé ou non, porte déjà ce numéro.
class NumberTaken extends DocumentException {
  NumberTaken(this.type, this.number)
    : super(
        'Ce numéro est déjà utilisé pour '
        '${switch (type) {
          DocType.invoice => 'une facture',
          DocType.proforma => 'une facture pro forma',
          DocType.quote => 'un devis',
        }}.',
      );

  final DocType type;
  final String number;
}

/// Numéro vide, ou aucun numéro à proposer : l'utilisateur doit le saisir.
class NumberMissing extends DocumentException {
  const NumberMissing() : super('Saisissez le premier numéro.');
}

/// Le numéro d'une facture ne suit pas le modèle officiel.
class NumberMalformed extends DocumentException {
  const NumberMalformed(super.messageFr);
}

/// Message français d'un échec d'enregistrement.
String documentErrorMessage(Object error) {
  if (error is OperationUnconfirmedException) {
    return "L'enregistrement n'a pas pu être confirmé. Vérifiez dans la liste "
        'des documents avant de le refaire.';
  }
  if (error is OperationException) return error.messageFr;
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return "Action refusée : vous n'avez pas le droit d'enregistrer ce "
            'document.';
      case 'unavailable':
        return 'Connexion indisponible. Réessayez au retour du réseau.';
    }
  }
  return "Le document n'a pas été enregistré. Réessayez.";
}

/// Factures, factures pro forma et devis (`workspaces/{ws}/documents`).
///
/// Chaque écriture part dans un seul lot avec son entrée d'audit, que le
/// document nomme dans `lastAuditId`, et sa fiche publique, à la même révision
/// ([VerificationRepository]) : les règles refusent l'un sans les autres.
///
/// Comme pour les opérations, le futur d'une écriture se termine à la réponse
/// du serveur, donc reste en suspens hors ligne ; `onSent` est appelé dès que
/// le lot est remis à Firestore, et l'écran n'annonce rien avant. Aucune
/// lecture préalable ne retient une écriture plus de quelques secondes.
///
/// Avant sa remise à Firestore, chaque écriture entre, avec le document
/// complet, dans la file durable ([DocumentOutbox]) ; elle n'en sort que
/// confirmée par le serveur.
class DocumentRepository {
  DocumentRepository(
    this._db,
    this._audit,
    this._directory, {
    PendingWrites? pending,
    DateTime Function()? now,
    DocumentOutbox? outbox,
    VerificationRepository? verifications,
    OrganizationRepository? organizations,
  }) : outbox = outbox ?? DocumentOutbox(null),
       _pending = pending ??= PendingWrites(),
       _now = now ?? DateTime.now,
       _verifications =
           verifications ?? VerificationRepository(_db, _audit, pending),
       _organizations = organizations ?? OrganizationRepository(_db);

  final FirebaseFirestore _db;
  final AuditLog _audit;
  final DirectoryRepository _directory;
  final PendingWrites _pending;
  final DateTime Function() _now;
  final VerificationRepository _verifications;
  final OrganizationRepository _organizations;

  /// File durable des écritures. Si l'appareil n'a pas de mémoire, elle ne
  /// dure que jusqu'à la fermeture de l'application, et le dit.
  final DocumentOutbox outbox;

  /// Attentes maximales : serveur, cache de l'appareil, numéro de départ, et
  /// client à retrouver ou créer.
  static const _serverLimit = Duration(seconds: 1);
  static const _cacheLimit = Duration(milliseconds: 500);
  static const _seedLimit = Duration(seconds: 2);
  static const _clientLimit = Duration(seconds: 3);

  /// Borne (exclue) des dates acceptées par les règles : 1er janvier 2100 UTC.
  static const _maxDateMs = 4102444800000;

  /// Jamais réécrits après la création.
  static const _frozen = {
    'type',
    'createdByUid',
    'createdByName',
    'createdAsInterim',
    'createdAt',
    'sourceDocId',
  };

  /// Posés par le dépôt à chaque écriture.
  static const _stamps = {'updatedAt', 'lastAuditId', 'rev'};

  CollectionReference<Map<String, dynamic>> _documents(String ws) =>
      _db.collection('workspaces').doc(ws).collection('documents');

  // --------------------------------------------------------------- Lectures

  /// Les [limit] documents les plus récents par date (puis par création),
  /// annulés compris. Un document illisible est ignoré et compté.
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) =>
      _documents(ws)
          .orderBy('dateMs', descending: true)
          .orderBy('createdAt', descending: true)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final list = [
              for (final d in snap.docs) ?_readable(d.id, d.data()),
            ];
            return Loaded(
              list,
              fromCache: snap.metadata.isFromCache,
              pending: snap.metadata.hasPendingWrites,
              skipped: snap.docs.length - list.length,
            );
          });

  /// Documents datés de [from] compris à [end] exclu, lus une fois, par date,
  /// tous types et annulés compris, sans plafond. Sans réponse du serveur, le
  /// cache répond, avec [Loaded.fromCache] ; un refus ressort.
  Future<Loaded<List<Document>>> readPeriod(
    String ws,
    DateTime from,
    DateTime end,
  ) async {
    final (:snap, :confirmed) = await readOnce(
      _documents(ws)
          .where('dateMs', isGreaterThanOrEqualTo: dateToMs(from))
          .where('dateMs', isLessThan: dateToMs(end))
          .orderBy('dateMs'),
    );
    final list = [for (final d in snap.docs) ?_readable(d.id, d.data())];
    return Loaded(
      list,
      fromCache: !confirmed,
      skipped: snap.docs.length - list.length,
    );
  }

  /// Les [limit] documents les plus récents du tiers [clientId], lus une fois,
  /// annulés compris ; mêmes réponses que [readPeriod].
  ///
  /// La limite s'applique ici, pas dans la requête : sans `orderBy`, qui
  /// demanderait un index composé, le serveur choisirait par identifiant, et des
  /// factures récentes manqueraient.
  Future<Loaded<List<Document>>> readForClient(
    String ws,
    String clientId, {
    int limit = 100,
  }) async {
    final (:snap, :confirmed) = await readOnce(
      _documents(ws).where('clientId', isEqualTo: clientId),
    );
    final list = [for (final d in snap.docs) ?_readable(d.id, d.data())]
      ..sort(_newestFirst);
    return Loaded(
      list.take(limit).toList(),
      fromCache: !confirmed,
      skipped: snap.docs.length - list.length,
    );
  }

  static int _newestFirst(Document a, Document b) {
    final byDay = b.dateMs.compareTo(a.dateMs);
    return byDay != 0
        ? byDay
        : (dateToMs(b.createdAt) ?? 0).compareTo(dateToMs(a.createdAt) ?? 0);
  }

  /// Un seul document, suivi en direct, avec sa provenance. `fromCache` est vrai
  /// aussi tant qu'une écriture de cet appareil attend : le serveur peut encore
  /// la refuser, et aucun code QR ne s'imprime sur une telle lecture. `null` avec
  /// `fromCache` : pas encore reçu (inconnu) ; `null` sans `fromCache` : le
  /// serveur confirme qu'il n'existe pas. Un document illisible ou une lecture
  /// refusée donnent `null` avec [Loaded.incomplete] : jamais présentés comme
  /// absents ni, a fortiori, comme annulés.
  Stream<Loaded<Document?>> watchOne(String ws, String id) => _documents(ws)
      .doc(id)
      .snapshots(includeMetadataChanges: true)
      .map((snap) {
        final fromCache =
            snap.metadata.isFromCache || snap.metadata.hasPendingWrites;
        final data = snap.data();
        if (!snap.exists || data == null) {
          return Loaded<Document?>(null, fromCache: fromCache);
        }
        final d = _readable(snap.id, data);
        return d == null
            ? Loaded<Document?>(null, fromCache: fromCache, incomplete: true)
            : Loaded<Document?>(d, fromCache: fromCache);
      })
      .transform(
        StreamTransformer<Loaded<Document?>, Loaded<Document?>>.fromHandlers(
          handleData: (v, sink) => sink.add(v),
          handleError: (e, st, sink) =>
              sink.add(const Loaded<Document?>(null, incomplete: true)),
        ),
      );

  static Document _document(String id, Map<String, dynamic> data) =>
      Document.fromMap(id, Map<String, Object?>.from(data));

  static Document? _readable(String id, Map<String, dynamic> data) {
    try {
      return _document(id, data);
    } on ArgumentError catch (_) {
    } on StateError catch (_) {
    } on TypeError catch (_) {
    } on FormatException catch (_) {}
    debugPrint('Document illisible ignoré : $id');
    return null;
  }

  /// Réponse du serveur s'il répond vite, sinon celle du cache ; `null` si
  /// aucun des deux ne répond. Les écritures en attente y sont comprises.
  static Future<QuerySnapshot<Map<String, dynamic>>?> _serverThenCache(
    Query<Map<String, dynamic>> query,
  ) async =>
      await _tryGet(query, Source.server) ?? await _tryGet(query, Source.cache);

  /// `null` si [source] est injoignable, refuse la lecture ou tarde trop.
  static Future<QuerySnapshot<Map<String, dynamic>>?> _tryGet(
    Query<Map<String, dynamic>> query,
    Source source,
  ) async {
    try {
      return await query
          .get(GetOptions(source: source))
          .timeout(source == Source.server ? _serverLimit : _cacheLimit);
    } catch (_) {
      return null;
    }
  }

  /// Numéro à proposer pour un document [t] daté de [dateMs] : la suite du
  /// dernier **créé** de ce type, même annulé ; sans aucun document, la suite
  /// du numéro de départ. `null` si rien n'est exploitable ou n'a pu être lu :
  /// c'est à l'utilisateur de saisir le numéro, jamais « 1 » par défaut. Une
  /// facture suit le modèle officiel, les autres types le format du précédent.
  Future<String?> suggestNumber(String ws, DocType t, int dateMs) async {
    final next = usesOfficialNumber(t) ? nextOfficialNumber : nextNumber;
    final snap = await _serverThenCache(
      _documents(ws)
          .where('type', isEqualTo: t.code)
          .orderBy('createdAt', descending: true)
          .limit(1),
    );
    if (snap == null) return null;
    if (snap.docs.isNotEmpty) {
      final previous = snap.docs.first.data()['number'];
      return previous is String ? next(previous, dateMs) : null;
    }
    // `Stream.timeout` libère aussi l'abonnement si rien n'arrive.
    final seed = await _directory
        .watchSeed(ws, t)
        .timeout(
          _seedLimit,
          onTimeout: (sink) => sink
            ..add(null)
            ..close(),
        )
        .first;
    return next(seed, dateMs);
  }

  /// Vrai si un document [t] autre que [exceptId] porte déjà [number].
  ///
  /// Le serveur ne cherche que le numéro exact, pour ne pas lire (ni payer)
  /// tous les documents du type ; une variante de casse ou d'espaces n'est
  /// trouvée que parmi ceux que l'appareil a en cache. Un doublon qui échappe
  /// aux deux est signalé après coup ([duplicateIds]), pas empêché.
  Future<bool> isNumberTaken(
    String ws,
    DocType t,
    String number, {
    String? exceptId,
  }) async {
    final ofType = _documents(ws).where('type', isEqualTo: t.code);
    final exact = await _tryGet(
      ofType.where('number', isEqualTo: number.trim()),
      Source.server,
    );
    if (exact != null && exact.docs.any((d) => d.id != exceptId)) return true;

    final wanted = normalizeNumber(number);
    final cached = await _tryGet(ofType, Source.cache);
    return cached != null &&
        cached.docs.any((d) {
          final n = d.data()['number'];
          return d.id != exceptId &&
              n is String &&
              normalizeNumber(n) == wanted;
        });
  }

  // --------------------------------------------------------------- Écritures

  /// Enregistre [draft] sous un nouvel identifiant, qu'il renvoie. L'auteur est
  /// toujours [by] et la création maintenant, quoi que dise le brouillon. Un
  /// client nouveau est ajouté au répertoire.
  ///
  /// [onCreated] reçoit l'identifiant du nouveau document au moment de la
  /// remise du lot à Firestore (avec [onSent], jamais avant, jamais sur un
  /// refus) ; l'identifiant est connu avant la réponse du serveur.
  ///
  /// Lève [DocumentInvalid], [NumberMissing], [NumberMalformed] ou
  /// [NumberTaken] sans rien écrire, et [OperationUnconfirmedException] si
  /// l'issue de l'envoi est inconnue ; toute autre erreur veut dire que rien
  /// n'est enregistré.
  Future<String> create(
    String ws,
    Member by,
    Document draft, {
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    _checkRights(by);
    final d = _checked(draft);
    return _pending.track(
      _create(ws, by, d, onSent: onSent, onCreated: onCreated),
    );
  }

  /// Remplace le contenu de [before] par celui de [after] ; le type, l'auteur,
  /// la création et l'origine ne changent jamais. Sans aucun changement, rien
  /// n'est écrit et [onSent] n'est pas appelé.
  ///
  /// Le numéro n'est contrôlé que s'il change : un doublon né hors ligne ou une
  /// facture à un ancien format restent modifiables.
  Future<void> update(
    String ws,
    Member by,
    Document before,
    Document after, {
    void Function()? onSent,
  }) async {
    _checkRights(by);
    _checkAlive(before);
    if (after.id != before.id || after.type != before.type) {
      throw const DocumentException(
        'Un document ne peut pas être remplacé par un autre.',
      );
    }
    final d = _checked(after);
    if (d.number != before.number.trim()) _checkModel(d);
    await _pending.track(_update(ws, by, before, d, onSent));
  }

  Future<void> _update(
    String ws,
    Member by,
    Document before,
    Document after,
    void Function()? onSent,
  ) async {
    // Lu en même temps que le reste : hors ligne, les attentes ne s'ajoutent
    // pas.
    final signing = _signer(ws);
    if (normalizeNumber(after.number) != normalizeNumber(before.number)) {
      await _checkNumber(ws, after, exceptId: before.id);
    }
    final signer = await signing;
    final current = await _cachedOr(ws, before);
    final old = current.toMap();
    final changes = {
      for (final e in after.toMap().entries)
        if (!_frozen.contains(e.key) &&
            !_stamps.contains(e.key) &&
            // Les lignes et les rubriques sont des listes d'objets.
            jsonEncode(old[e.key]) != jsonEncode(e.value))
          e.key: e.value,
    };
    if (changes.isEmpty) return;
    await _commitStep(
      ws,
      by,
      current,
      changes: changes,
      kind: DocumentOutboxEntry.update,
      action: AuditAction.documentEdited,
      detail: _editDetail(current, after, changes.keys.toSet()),
      signer: signer,
      onSent: onSent,
    );
  }

  /// Bascule manuelle du statut d'un devis ou d'une pro forma
  /// ([DocStatus.toggled]) ; toute autre valeur lève [DocumentInvalid], et une
  /// facture n'en a aucune. L'annulation passe par [cancel].
  Future<void> setStatus(
    String ws,
    Member by,
    Document d,
    DocStatus s, {
    void Function()? onSent,
  }) async {
    _checkRights(by);
    if (d.status.toggled != s) throw DocumentInvalid(DocumentIssue.badStatus);
    await _pending.track(() async {
      await _commitStep(
        ws,
        by,
        await _cachedOr(ws, d),
        changes: {'status': s.code},
        kind: DocumentOutboxEntry.status,
        action: AuditAction.documentEdited,
        detail: 'Statut : ${s.labelFor(d.type)}',
        onSent: onSent,
      );
    }());
  }

  /// Annulation définitive : le document reste, garde son numéro et se fige.
  Future<void> cancel(
    String ws,
    Member by,
    Document d, {
    void Function()? onSent,
  }) async {
    _checkRights(by);
    _checkAlive(d);
    await _pending.track(() async {
      final current = await _cachedOr(ws, d);
      await _commitStep(
        ws,
        by,
        current,
        changes: {'status': DocStatus.cancelled.code},
        kind: DocumentOutboxEntry.cancel,
        action: AuditAction.documentCancelled,
        detail: _summary(current),
        onSent: onSent,
      );
    }());
  }

  /// Numéro d'un document [target] non annulé déjà tiré de [source], ou `null`.
  /// Sans réponse lisible, `null` aussi : la demande de confirmation reste, sans
  /// l'avertissement.
  Future<String?> derivedNumber(
    String ws,
    Document source,
    DocType target,
  ) async {
    final snap = await _serverThenCache(
      _documents(ws).where('sourceDocId', isEqualTo: source.id),
    );
    for (final d in snap?.docs ?? const []) {
      final data = d.data();
      final number = data['number'];
      if (data['type'] == target.code &&
          data['status'] != DocStatus.cancelled.code &&
          number is String) {
        return number;
      }
    }
    return null;
  }

  /// Tire de [source] une facture ou une pro forma datée d'aujourd'hui, et
  /// marque [source] « Accepté » dans le même lot ; déjà acceptée, elle n'est
  /// pas réécrite. Renvoie l'identifiant du nouveau document.
  ///
  /// Le numéro est [number], sinon celui de [suggestNumber] ; sans l'un ni
  /// l'autre, [NumberMissing]. Mêmes erreurs que [create] pour le reste.
  Future<String> transform(
    String ws,
    Member by,
    Document source,
    DocType target, {
    String? number,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    _checkRights(by);
    _checkAlive(source);
    final allowed = switch (source.type) {
      DocType.quote => target != DocType.quote,
      DocType.proforma => target == DocType.invoice,
      DocType.invoice => false,
    };
    if (!allowed) {
      throw const DocumentException(
        'Un devis se transforme en facture pro forma ou en facture, une '
        'facture pro forma en facture.',
      );
    }
    final today = _todayMs();
    return _pending.track(
      _derive(
        ws,
        by,
        source,
        target,
        today,
        number,
        (d, n) => ops.draftFrom(d, target, number: n, todayMs: today),
        accept: true,
        onSent: onSent,
        onCreated: onCreated,
      ),
    );
  }

  /// Copie [source] à la date d'aujourd'hui ; numéro et erreurs comme pour
  /// [transform]. Renvoie l'identifiant de la copie.
  Future<String> duplicate(
    String ws,
    Member by,
    Document source, {
    String? number,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    _checkRights(by);
    _checkAlive(source);
    final today = _todayMs();
    return _pending.track(
      _derive(
        ws,
        by,
        source,
        source.type,
        today,
        number,
        (d, n) => ops.duplicateOf(d, number: n, dateMs: today),
        onSent: onSent,
        onCreated: onCreated,
      ),
    );
  }

  /// Copie [source] un mois plus tard, mois des désignations avancés ; numéro
  /// et erreurs comme pour [transform]. Renvoie l'identifiant de la copie.
  Future<String> duplicateForNextMonth(
    String ws,
    Member by,
    Document source, {
    String? number,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    _checkRights(by);
    _checkAlive(source);
    return _pending.track(
      _derive(
        ws,
        by,
        source,
        source.type,
        addMonthsUtc(source.dateMs, 1),
        number,
        (d, n) => ops.duplicateForNextMonth(d, number: n),
        onSent: onSent,
        onCreated: onCreated,
      ),
    );
  }

  /// Crée le document que [build] tire de [source], numéroté pour [dateMs].
  Future<String> _derive(
    String ws,
    Member by,
    Document source,
    DocType type,
    int dateMs,
    String? number,
    Document Function(Document source, String number) build, {
    bool accept = false,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    final current = await _cachedOr(ws, source);
    final n = number ?? await suggestNumber(ws, type, dateMs);
    if (n == null) throw const NumberMissing();
    return _create(
      ws,
      by,
      _checked(build(current, n)),
      accepting: accept ? current : null,
      onSent: onSent,
      onCreated: onCreated,
    );
  }

  /// [accepting] : document d'origine, à marquer accepté dans le même lot.
  Future<String> _create(
    String ws,
    Member by,
    Document d, {
    Document? accepting,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) async {
    _checkModel(d);
    final signing = _signer(ws);
    await _checkNumber(ws, d);
    final clientId = d.clientId ?? await _clientId(ws, d.clientName);
    final signer = await signing ?? '';
    // Relue au dernier moment : les attentes ci-dessus ont pu la périmer.
    final source = accepting == null ? null : await _cachedOr(ws, accepting);

    final ref = _documents(ws).doc();
    final auditId = _audit.newId(ws);
    final batch = _db.batch();
    final data = {
      ...d.toMap(),
      'clientId': clientId,
      'createdByUid': by.uid,
      'createdByName': by.displayName,
      'createdAsInterim': by.role == Role.caissierInterim,
      'createdAt': dateToMs(_now()),
      'updatedAt': null,
      'lastAuditId': auditId,
      'rev': 1,
    };
    batch.set(ref, data);
    _verifications.addCreate(
      batch,
      ref.id,
      documentVerification(ws, data, signer: signer),
    );
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: AuditAction.documentCreated,
        targetId: ref.id,
        detail:
            '${_summary(d)}'
            '${source == null ? '' : ' (depuis ${_label(source)})'}',
      ),
    );
    final entries = [_entry(ws, by, ref.id, DocumentOutboxEntry.create, data)];
    if (source != null && source.status != DocStatus.accepted) {
      entries.add(
        _addStep(
          batch,
          ws,
          by,
          source,
          changes: {'status': DocStatus.accepted.code},
          kind: DocumentOutboxEntry.status,
          action: AuditAction.documentEdited,
          detail:
              'Statut : ${DocStatus.accepted.labelFor(source.type)} '
              '(transformation : ${_label(d)})',
          sentWith: '${d.type.label.toLowerCase()} n° ${d.number}',
        ),
      );
    }
    await _commitQueued(
      ws,
      batch,
      entries,
      onSent,
      onCreated == null ? null : () => onCreated(ref.id),
    );
    return ref.id;
  }

  /// Ce que le serveur, jamais le cache, sait de l'écriture [e]. Une lecture,
  /// deux si le document a changé depuis.
  ///
  /// Le numéro de révision ne suffit pas : un autre appareil a pu prendre la
  /// même. L'entrée d'audit du lot, elle, est propre à cette écriture.
  Future<DocServerState> serverState(String ws, DocumentOutboxEntry e) async {
    const fromServer = GetOptions(source: Source.server);
    final Map<String, dynamic>? data;
    try {
      final snap = await _documents(ws).doc(e.docId).get(fromServer);
      // Il porte encore une écriture de cet appareil : il ne prouve rien.
      if (snap.metadata.hasPendingWrites) return DocServerState.unreadable;
      data = snap.data();
    } on FirebaseException catch (error) {
      // Plus aucun livre : les documents lui sont fermés, et attendre une
      // réponse ne servirait à rien.
      return error.code == 'permission-denied'
          ? DocServerState.unprovable
          : DocServerState.unreadable;
    } catch (_) {
      return DocServerState.unreadable;
    }
    if (data == null) return DocServerState.absent;
    if (e.action == DocumentOutboxEntry.create) {
      // L'identifiant est tiré au hasard : existant, c'est ce document.
      return data['createdByUid'] == e.byUid
          ? DocServerState.present
          : DocServerState.absent;
    }
    if (data['lastAuditId'] == e.auditId) return DocServerState.present;
    final rev = data['rev'];
    if (rev is! int) return DocServerState.unreadable;
    if (rev <= e.rev) return DocServerState.behind;
    // D'autres révisions ont suivi. Le contenu est là : rien n'est perdu.
    if (_hasContent(data, e)) return DocServerState.present;
    try {
      return await _audit.existsOnServer(ws, e.auditId)
          ? DocServerState.present
          : DocServerState.behind;
    } on FirebaseException catch (error) {
      // Seul le Directeur lit le journal.
      return error.code == 'permission-denied'
          ? DocServerState.unprovable
          : DocServerState.unreadable;
    } catch (_) {
      return DocServerState.unreadable;
    }
  }

  /// Vrai si [data] porte tout ce que [e] a changé. Les deux passent par
  /// [Document] : Firestore ne garantit pas l'ordre des clés.
  static bool _hasContent(Map<String, dynamic> data, DocumentOutboxEntry e) {
    final sent = e.document?.toMap();
    if (sent == null || e.changed.isEmpty) return false;
    try {
      final there = Document.fromMap(e.docId, data).toMap();
      return e.changed.every(
        (k) => jsonEncode(there[k]) == jsonEncode(sent[k]),
      );
    } catch (_) {
      return false;
    }
  }

  // -------------------------------------------------------------------- Lots

  static Future<void> _send(
    WriteBatch batch,
    void Function()? onSent, [
    void Function()? onCreated,
  ]) {
    final sent = batch.commit();
    onCreated?.call();
    onSent?.call();
    return sent;
  }

  /// Envoie [batch], dont [entries] décrit les écritures (toutes acceptées ou
  /// toutes refusées), en les gardant dans la file durable jusqu'à la réponse
  /// du serveur. [commitQueued] distingue un refus d'une réponse perdue.
  Future<void> _commitQueued(
    String ws,
    WriteBatch batch,
    List<DocumentOutboxEntry> entries,
    void Function()? onSent, [
    void Function()? onCreated,
  ]) async {
    for (final e in entries) {
      await outbox.add(e);
    }
    try {
      await commitQueued(
        null,
        entries.first.docId,
        commit: () => _send(batch, onSent, onCreated),
        existsOnServer: () async =>
            switch (await serverState(ws, entries.first)) {
              DocServerState.present => true,
              DocServerState.absent || DocServerState.behind => false,
              _ => throw StateError('Écriture invérifiable'),
            },
      );
    } on OperationUnconfirmedException {
      for (final e in entries) {
        outbox.release(e.docId, auditId: e.auditId);
      }
      rethrow;
    } catch (error) {
      final reason = documentErrorMessage(error);
      for (final e in entries) {
        await outbox.refuse(e.docId, reason, auditId: e.auditId);
      }
      rethrow;
    }
    for (final e in entries) {
      await outbox.acknowledge(e.docId, auditId: e.auditId);
    }
  }

  DocumentOutboxEntry _entry(
    String ws,
    Member by,
    String docId,
    String kind,
    Map<String, Object?> snapshot, {
    Iterable<String> changed = const [],
    String? sentWith,
  }) => DocumentOutboxEntry(
    sentWith: sentWith,
    workspaceId: ws,
    docId: docId,
    byUid: by.uid,
    byName: by.displayName,
    action: kind,
    snapshot: snapshot,
    label:
        '${DocType.fromCode(snapshot['type']! as String).label} '
        '${snapshot['number']}',
    firedAtMs: _now().millisecondsSinceEpoch,
    changed: [...changed],
  );

  Future<void> _commitStep(
    String ws,
    Member by,
    Document current, {
    required Map<String, Object?> changes,
    required String kind,
    required AuditAction action,
    required String detail,
    String? signer,
    void Function()? onSent,
  }) {
    final batch = _db.batch();
    final entry = _addStep(
      batch,
      ws,
      by,
      current,
      changes: changes,
      kind: kind,
      action: action,
      detail: detail,
      signer: signer,
    );
    return _commitQueued(ws, batch, [entry], onSent);
  }

  /// Ajoute au lot la révision suivante de [current], sa fiche publique et son
  /// entrée d'audit ; renvoie de quoi la mettre en file. Sans [signer], la
  /// fiche garde le sien.
  DocumentOutboxEntry _addStep(
    WriteBatch batch,
    String ws,
    Member by,
    Document current, {
    required Map<String, Object?> changes,
    required String kind,
    required AuditAction action,
    required String detail,
    String? signer,
    String? sentWith,
  }) {
    final auditId = _audit.newId(ws);
    final written = {
      ...changes,
      'updatedAt': dateToMs(_now()),
      'lastAuditId': auditId,
      'rev': current.rev + 1,
    };
    final next = {...current.toMap(), ...written};
    batch.update(_documents(ws).doc(current.id), written);
    final fiche = documentVerification(ws, next, signer: signer ?? '');
    if (signer == null) fiche.remove('signer');
    _verifications.addSync(batch, current.id, fiche);
    _audit.addTo(
      batch,
      ws,
      auditId,
      _audit.entryMap(
        by: by,
        action: action,
        targetId: current.id,
        detail: detail,
      ),
    );
    return _entry(
      ws,
      by,
      current.id,
      kind,
      next,
      changed: changes.keys,
      sentWith: sentWith,
    );
  }

  // --------------------------------------------------------------- Contrôles

  void _checkRights(Member by) {
    if (!by.can(Permission.manageDocuments, _now())) {
      throw const DocumentException(
        'Seuls le Directeur et le Chargé des finances peuvent créer ou '
        'modifier un document.',
      );
    }
  }

  static void _checkAlive(Document d) {
    if (d.status == DocStatus.cancelled) {
      throw DocumentInvalid(DocumentIssue.badStatus);
    }
  }

  /// [d] tel qu'il sera écrit, ou l'erreur qui empêche de l'enregistrer vivant.
  ///
  /// Ce que les règles refuseraient sans que [validate] le voie est corrigé :
  /// jours à minuit UTC, numéro et client sans espaces autour, identifiant vide
  /// remplacé par `null`, et liste étrangère au type vidée (rubriques d'une
  /// facture ou d'une pro forma, lignes d'un devis : jamais dans le total).
  static Document _checked(Document d) {
    String? id(String? v) => v == null || v.trim().isEmpty ? null : v;
    final until = d.validUntilMs, due = d.dueMs;
    final isQuote = d.type == DocType.quote;
    final clean = d.copyWith(
      lines: isQuote ? const [] : d.lines,
      sections: isQuote ? d.sections : const [],
      clientId: id(d.clientId),
      sourceDocId: id(d.sourceDocId),
      number: d.number.trim(),
      clientName: d.clientName.trim(),
      dateMs: _midnight(d.dateMs),
      validUntilMs: until == null ? null : _midnight(until),
      dueMs: due == null ? null : _midnight(due),
    );
    _checkAlive(clean);
    final issue = validate(clean);
    if (issue != null) throw DocumentInvalid(issue);
    if (clean.number.isEmpty) throw const NumberMissing();
    for (final ms in [clean.dateMs, ?clean.validUntilMs, ?clean.dueMs]) {
      if (ms <= 0 || ms >= _maxDateMs) {
        throw const DocumentException('Une date du document est hors limites.');
      }
    }
    return clean;
  }

  static int _midnight(int ms) =>
      dayStart(dateFromMs(ms)!).millisecondsSinceEpoch;

  /// Jour civil de l'appareil, à minuit UTC.
  int _todayMs() => dayStart(_now().toLocal()).millisecondsSinceEpoch;

  static void _checkModel(Document d) {
    if (!usesOfficialNumber(d.type)) return;
    final problem = officialNumberProblem(d.number, d.dateMs);
    if (problem != null) throw NumberMalformed(problem);
  }

  Future<void> _checkNumber(String ws, Document d, {String? exceptId}) async {
    if (await isNumberTaken(ws, d.type, d.number, exceptId: exceptId)) {
      throw NumberTaken(d.type, d.number);
    }
  }

  /// Signataires du profil, pour la fiche publique ; `null` si le profil n'est
  /// pas dans le cache, est illisible ou tarde : il ne retient pas l'écriture.
  Future<String?> _signer(String ws) async {
    try {
      final profile = await _organizations
          .watchLoaded(ws)
          // `Stream.timeout` libère aussi l'abonnement si rien n'arrive.
          .timeout(_cacheLimit, onTimeout: (sink) => sink.close())
          .first;
      final org = profile.value;
      return org == null ? null : signerLine(org, receipt: false);
    } catch (_) {
      return null;
    }
  }

  /// Client du répertoire portant [name], créé au besoin. `null` si le nom est
  /// vide ou si le répertoire ne répond pas : le document porte déjà le nom.
  Future<String?> _clientId(String ws, String name) async {
    if (name.isEmpty) return null;
    try {
      return await _directory.ensureClient(ws, name).timeout(_clientLimit);
    } catch (e) {
      debugPrint('Client non rattaché : $e');
      return null;
    }
  }

  /// [seen] relu dans le cache, ou tel quel si le cache est vide, illisible ou
  /// trop lent : les règles tranchent alors. Un document annulé, disparu ou
  /// modifié entre-temps est refusé ici.
  Future<Document> _cachedOr(String ws, Document seen) async {
    try {
      final snap = await _documents(ws)
          .doc(seen.id)
          .get(const GetOptions(source: Source.cache))
          .timeout(_cacheLimit);
      final data = snap.data();
      if (data == null) {
        throw const DocumentException('Ce document est introuvable.');
      }
      final current = _document(seen.id, data);
      _checkAlive(current);
      if (current.rev != seen.rev) {
        throw const DocumentException(
          'Ce document a été modifié entre-temps. Rouvrez-le et recommencez.',
        );
      }
      return current;
    } on DocumentException {
      rethrow;
    } catch (_) {
      return seen;
    }
  }

  // ------------------------------------------------------- Détails de l'audit

  static String _label(Document d) => '${d.type.label} n° ${d.number}';

  static String _summary(Document d) => [
    _label(d),
    if (d.clientName.isNotEmpty) d.clientName,
    formatMoney(d.totalCents, d.currency),
  ].join(' — ');

  static String _editDetail(Document old, Document now, Set<String> changed) {
    String date(Document d) => formatDay(dateFromMs(d.dateMs)!);
    String due(Document d) => switch (dateFromMs(d.dueMs)) {
      final day? => formatDay(day),
      null => 'aucune',
    };
    final parts = [
      if (changed.contains('number')) 'numéro : ${old.number} → ${now.number}',
      if (changed.contains('totalCents') || changed.contains('currency'))
        'total : ${formatMoney(old.totalCents, old.currency)} → '
            '${formatMoney(now.totalCents, now.currency)}',
      if (changed.contains('status'))
        'statut : ${old.status.labelFor(old.type)} → '
            '${now.status.labelFor(now.type)}',
      if (changed.contains('dateMs')) 'date : ${date(old)} → ${date(now)}',
      if (changed.contains('dueMs')) 'échéance : ${due(old)} → ${due(now)}',
      if (changed.contains('discountCents'))
        'remise : ${formatMoney(old.discountCents, old.currency)} → '
            '${formatMoney(now.discountCents, now.currency)}',
      if (changed.contains('clientName'))
        'client : ${old.clientName} → ${now.clientName}',
      if (changed.contains('lines') || changed.contains('sections')) 'lignes',
      if (changed.any(
        const {
          'clientId',
          'title',
          'subject',
          'intro',
          'validUntilMs',
          'showWords',
          'footnote',
        }.contains,
      ))
        'présentation',
      if (changed.any(const {'deposit', 'delay', 'warranty'}.contains))
        'conditions',
    ];
    final name = changed.contains('number') ? old.type.label : _label(old);
    return '$name (${parts.join(', ')})';
  }
}
