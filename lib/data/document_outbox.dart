import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/document.dart';

/// Ce que le serveur sait d'une écriture de la file.
enum DocServerState {
  /// Le document n'est pas sur le serveur.
  absent,

  /// Le serveur a cette écriture.
  present,

  /// Le document existe, mais sans cette écriture : elle a été refusée.
  behind,

  /// Pas de réponse (hors ligne, lecture refusée, envoi encore en cours).
  unreadable,

  /// Le document a changé depuis, et rien ne permet à cette personne de savoir
  /// si son écriture est passée avant.
  unprovable,
}

/// Une écriture de document envoyée depuis cet appareil, avec le document
/// **complet** tel qu'il a été écrit : si le serveur la refuse, il n'existe
/// plus nulle part ailleurs.
class DocumentOutboxEntry {
  const DocumentOutboxEntry({
    required this.workspaceId,
    required this.docId,
    required this.byUid,
    required this.byName,
    required this.action,
    required this.snapshot,
    required this.label,
    required this.firedAtMs,
    this.changed = const [],
    this.refusedReason,
    this.toVerify = false,
  });

  // Un champ ajouté plus tard doit rester facultatif ici : une entrée d'une
  // version précédente serait sinon ignorée comme illisible.
  factory DocumentOutboxEntry._fromMap(Map<String, Object?> m) =>
      DocumentOutboxEntry(
        workspaceId: m['workspaceId']! as String,
        docId: m['docId']! as String,
        byUid: m['byUid']! as String,
        byName: m['byName'] as String? ?? '',
        action: m['action']! as String,
        snapshot: m['snapshot']! as Map<String, Object?>,
        label: m['label']! as String,
        firedAtMs: m['firedAtMs']! as int,
        changed: [...?(m['changed'] as List?)?.cast<String>()],
        refusedReason: m['refusedReason'] as String?,
        toVerify: m['toVerify'] == true,
      );

  static const create = 'create';
  static const update = 'update';
  static const status = 'status';
  static const cancel = 'cancel';

  final String workspaceId, docId;

  /// Auteur : un appareil partagé ne montre à chacun que ses documents.
  final String byUid, byName;

  /// [create], [update], [status] ou [cancel].
  final String action;

  /// Le document complet envoyé (`Document.toMap`).
  final Map<String, Object?> snapshot;

  /// `Facture 146/DR-RTCMALI/2026`.
  final String label;

  /// Moment de l'envoi, en millisecondes.
  final int firedAtMs;

  /// Champs du contenu que l'écriture a changés ; vide pour une création.
  final List<String> changed;

  /// Raison du refus, en clair ; `null` tant que l'écriture n'est pas refusée.
  final String? refusedReason;

  /// Ni confirmée ni refusée, et l'auteur ne peut pas le savoir
  /// ([DocServerState.unprovable]).
  final bool toVerify;

  /// Entrée d'audit réservée à cette écriture, unique : elle distingue deux
  /// écritures du même document, même à la même révision.
  String get auditId => snapshot['lastAuditId'] as String? ?? '';

  int get rev => snapshot['rev'] as int? ?? 0;

  /// Le document, ou `null` si sa copie est illisible.
  Document? get document {
    try {
      return Document.fromMap(docId, snapshot);
    } catch (_) {
      return null;
    }
  }

  String get _key => '$workspaceId.$byUid.$docId.$auditId';

  DocumentOutboxEntry _with({String? refusedReason, bool toVerify = false}) =>
      DocumentOutboxEntry(
        workspaceId: workspaceId,
        docId: docId,
        byUid: byUid,
        byName: byName,
        action: action,
        snapshot: snapshot,
        label: label,
        firedAtMs: firedAtMs,
        changed: changed,
        refusedReason: refusedReason,
        toVerify: toVerify,
      );

  Map<String, Object?> _toMap() => {
    'workspaceId': workspaceId,
    'docId': docId,
    'byUid': byUid,
    'byName': byName,
    'action': action,
    'snapshot': snapshot,
    'label': label,
    'firedAtMs': firedAtMs,
    if (changed.isNotEmpty) 'changed': changed,
    'refusedReason': ?refusedReason,
    if (toVerify) 'toVerify': true,
  };
}

/// Raison d'un refus découvert après coup : le serveur ne la donne plus.
String _lateReason(DocumentOutboxEntry e) =>
    e.action == DocumentOutboxEntry.create
    ? "Le serveur n'a pas ce document : l'envoi a été refusé (droits retirés, "
          "période d'intérim terminée…) ou n'a pas abouti."
    : "Le serveur n'a pas cette modification : l'envoi a été refusé (droits "
          'retirés, document modifié entre-temps…) ou n\'a pas abouti.';

/// File durable des documents, sur le modèle de `Outbox` (opérations). Une
/// écriture y entre avant l'envoi et n'en sort que si le serveur la confirme ;
/// refusée, elle y reste, complète, jusqu'à ce que son auteur la ferme, même
/// après un redémarrage ou une déconnexion.
///
/// Une clé par écriture, préfixée par l'espace et l'auteur : deux onglets
/// ouverts n'écrasent pas leurs listes.
///
/// Un même document peut avoir plusieurs écritures en file. Quand `auditId`
/// n'est pas donné, les méthodes visent la plus ancienne, jamais toutes.
class DocumentOutbox extends ChangeNotifier {
  DocumentOutbox(this._prefs) {
    for (final key in _prefs.getKeys()) {
      if (key.startsWith(_prefix)) _read(key);
    }
  }

  // Surtout pas « outbox. », le préfixe de la file des opérations.
  static const _prefix = 'docOutbox.';

  final SharedPreferences _prefs;
  final _entries = <String, DocumentOutboxEntry>{};

  /// Écritures lancées par cette instance : leur propre envoi donnera la
  /// réponse, [reconcile] ne les juge jamais.
  final _live = <String>{};

  /// Déjà trouvées invérifiables depuis l'ouverture : pas relues à chaque fois.
  final _checked = <String>{};

  static bool _isRefused(DocumentOutboxEntry e) => e.refusedReason != null;

  List<DocumentOutboxEntry> _where(
    String uid,
    String workspaceId,
    bool Function(DocumentOutboxEntry) test,
  ) => [
    for (final e in _entries.values)
      if (e.byUid == uid && e.workspaceId == workspaceId && test(e)) e,
  ]..sort((a, b) => a.firedAtMs.compareTo(b.firedAtMs));

  /// Écritures de [uid] sans réponse connue, de la plus ancienne à la plus
  /// récente.
  List<DocumentOutboxEntry> pendingFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, (e) => !_isRefused(e));

  /// Celles de [pendingFor] qu'aucun envoi en cours ne suit plus : laissées par
  /// une exécution précédente, ou dont l'envoi a échoué sans réponse claire.
  List<DocumentOutboxEntry> stalledFor(
    String uid, {
    required String workspaceId,
  }) => _where(
    uid,
    workspaceId,
    (e) => !_isRefused(e) && !_live.contains(e._key),
  );

  /// Écritures refusées de [uid], pas encore fermées.
  List<DocumentOutboxEntry> refusedFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, _isRefused);

  /// Nombre de refus de [uid], puis chaque changement de ce nombre.
  Stream<int> watchRefusedCount(String uid, {required String workspaceId}) =>
      Stream.multi((listener) {
        int count() => refusedFor(uid, workspaceId: workspaceId).length;
        var last = count();
        listener.add(last);
        void changed() {
          final now = count();
          if (now == last) return;
          listener.add(last = now);
        }

        addListener(changed);
        listener.onCancel = () => removeListener(changed);
      });

  /// À appeler, et à attendre, avant l'envoi de l'écriture.
  Future<void> add(DocumentOutboxEntry e) {
    _live.add(e._key);
    return _put(e);
  }

  /// Le serveur a l'écriture : elle sort de la file.
  Future<void> acknowledge(String docId, {String? auditId}) async {
    final e = _find(docId, auditId, (e) => !_isRefused(e));
    if (e != null) await _remove(e);
  }

  /// Le serveur a refusé l'écriture, pour la raison [reason]. Faux si elle
  /// n'était pas en attente.
  Future<bool> refuse(String docId, String reason, {String? auditId}) async {
    final e = _find(docId, auditId, (e) => !_isRefused(e));
    if (e == null) return false;
    _live.remove(e._key);
    await _put(e._with(refusedReason: reason));
    return true;
  }

  /// L'envoi a échoué sans dire si le serveur a l'écriture : elle reste en
  /// attente et le prochain [reconcile] peut la juger.
  void release(String docId, {String? auditId}) {
    final e = _find(docId, auditId, (e) => _live.contains(e._key));
    if (e == null) return;
    _live.remove(e._key);
    notifyListeners();
  }

  /// L'utilisateur ferme un refus, ou une écriture invérifiable. Une attente
  /// ordinaire n'est jamais retirée : elle peut encore être refusée.
  Future<void> dismiss(String docId, {String? auditId}) async {
    final e = _find(docId, auditId, (e) => _isRefused(e) || e.toVerify);
    if (e != null) await _remove(e);
  }

  /// Juge les écritures de [uid] laissées sans réponse et renvoie le nombre de
  /// refus découverts.
  ///
  /// [waitForPendingWrites] se termine quand tout est envoyé. Tant qu'il ne
  /// répond pas, ou si [readServer] échoue ou ne sait pas, rien n'est déclaré
  /// refusé : l'écriture reste en attente pour un prochain appel. De même si
  /// [stillSignedIn] devient faux : la file de Firestore est par compte, et
  /// celle du compte suivant ne dit rien des écritures de [uid].
  Future<int> reconcile({
    required String uid,
    required String workspaceId,
    required Future<void> Function() waitForPendingWrites,
    required bool Function() stillSignedIn,
    required Future<DocServerState> Function(DocumentOutboxEntry e) readServer,
  }) async {
    final left = [
      for (final e in stalledFor(uid, workspaceId: workspaceId))
        if (!_checked.contains(e._key)) e,
    ];
    if (left.isEmpty) return 0;
    try {
      await waitForPendingWrites();
    } catch (_) {
      return 0;
    }
    var moved = 0;
    for (final e in left) {
      if (!stillSignedIn()) return moved;
      final DocServerState state;
      try {
        state = await readServer(e);
      } catch (_) {
        continue;
      }
      if (!stillSignedIn()) return moved;
      switch (state) {
        case DocServerState.present:
          await acknowledge(e.docId, auditId: e.auditId);
        case DocServerState.absent || DocServerState.behind:
          if (await refuse(e.docId, _lateReason(e), auditId: e.auditId)) {
            moved++;
          }
        case DocServerState.unprovable:
          _checked.add(e._key);
          // Fermée pendant la lecture : elle ne revient pas.
          if (_entries.containsKey(e._key)) await _put(e._with(toVerify: true));
        case DocServerState.unreadable:
          break;
      }
    }
    return moved;
  }

  DocumentOutboxEntry? _find(
    String docId,
    String? auditId,
    bool Function(DocumentOutboxEntry) test,
  ) {
    DocumentOutboxEntry? found;
    for (final e in _entries.values) {
      if (e.docId != docId || !test(e)) continue;
      if (auditId != null && e.auditId != auditId) continue;
      if (found == null || e.firedAtMs < found.firedAtMs) found = e;
    }
    return found;
  }

  void _read(String key) {
    try {
      final e = DocumentOutboxEntry._fromMap(
        jsonDecode(_prefs.getString(key)!) as Map<String, Object?>,
      );
      _entries[e._key] = e;
    } catch (_) {
      // La clé reste sur l'appareil : une version suivante saura la lire.
      debugPrint('Document en file illisible ignoré : $key');
    }
  }

  // Un appareil qui ne peut plus mémoriser ne doit pas empêcher d'émettre un
  // document : la file reste valable jusqu'à la fermeture de l'application.

  Future<void> _put(DocumentOutboxEntry e) async {
    _entries[e._key] = e;
    notifyListeners();
    try {
      if (await _prefs.setString('$_prefix${e._key}', jsonEncode(e._toMap()))) {
        return;
      }
    } catch (_) {}
    debugPrint('File des documents : écriture impossible');
  }

  Future<void> _remove(DocumentOutboxEntry e) async {
    _live.remove(e._key);
    _entries.remove(e._key);
    notifyListeners();
    try {
      if (await _prefs.remove('$_prefix${e._key}')) return;
    } catch (_) {}
    debugPrint('File des documents : effacement impossible');
  }
}
