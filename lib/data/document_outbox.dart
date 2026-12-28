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

  /// Pas de réponse (hors ligne, envoi encore en cours).
  unreadable,

  /// Le document a changé depuis, ou sa lecture est fermée à cette personne :
  /// rien ne lui permet de savoir si son écriture est passée.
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
    this.sentWith,
    this.refusedReason,
    this.toVerify = false,
  }) : unreadable = false;

  /// Copie abîmée : son contenu ne se lit plus, mais sa clé dit encore à qui
  /// elle est et de quel document il s'agit.
  DocumentOutboxEntry._unreadable({
    required this.workspaceId,
    required this.byUid,
    required this.docId,
    required String auditId,
  }) : byName = '',
       action = '',
       snapshot = {'lastAuditId': auditId},
       label = 'Document illisible',
       firedAtMs = 0,
       changed = const [],
       sentWith = null,
       refusedReason = null,
       toVerify = false,
       unreadable = true;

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
        sentWith: m['sentWith'] as String?,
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

  /// `Facture 0146/DR-RTC-MALI/2026`.
  final String label;

  /// Moment de l'envoi, en millisecondes.
  final int firedAtMs;

  /// Champs du contenu que l'écriture a changés ; vide pour une création.
  final List<String> changed;

  /// Document créé par le même envoi (`facture n° 4/X`) : le devis accepté
  /// l'est, ou ne l'est pas, avec lui.
  final String? sentWith;

  /// Raison du refus, en clair ; `null` tant que l'écriture n'est pas refusée.
  final String? refusedReason;

  /// Ni confirmée ni refusée, et l'auteur ne peut pas le savoir
  /// ([DocServerState.unprovable]).
  final bool toVerify;

  /// La copie est abîmée. Elle n'est jamais jugée ni réécrite, seulement
  /// montrée, jusqu'à ce que son auteur la ferme.
  final bool unreadable;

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
        sentWith: sentWith,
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
    'sentWith': ?sentWith,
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
///
/// Sans mémoire ([SharedPreferences] `null`), ou si l'appareil refuse
/// d'écrire, elle marche jusqu'à la fermeture de l'application : [volatileFor]
/// dit quelles écritures seraient alors perdues, et l'écran avertit.
class DocumentOutbox extends ChangeNotifier {
  DocumentOutbox(this._prefs) {
    for (final key in _prefs?.getKeys() ?? const <String>{}) {
      if (key.startsWith(_prefix)) _read(key);
    }
  }

  // Surtout pas « outbox. », le préfixe de la file des opérations.
  static const _prefix = 'docOutbox.';

  final SharedPreferences? _prefs;
  final _entries = <String, DocumentOutboxEntry>{};

  /// Écritures dont l'appareil garde bien une copie.
  final _stored = <String>{};

  /// Écritures dont le dernier état n'a pas pu être rangé, à réessayer.
  final _unsaved = <String>{};

  /// Écritures lancées par cette instance : leur propre envoi donnera la
  /// réponse, [reconcile] ne les juge jamais.
  final _live = <String>{};

  /// Déjà trouvées invérifiables depuis l'ouverture : pas relues à chaque fois.
  final _checked = <String>{};

  static bool _isRefused(DocumentOutboxEntry e) => e.refusedReason != null;
  static bool _isPending(DocumentOutboxEntry e) =>
      !_isRefused(e) && !e.unreadable;

  /// Tout ce que la file garde de [uid].
  List<DocumentOutboxEntry> entriesFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, (_) => true);

  /// Copies abîmées de [uid].
  List<DocumentOutboxEntry> unreadableFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, (e) => e.unreadable);

  /// Écritures de [uid] que l'appareil n'a pas pu garder : fermer
  /// l'application les perdrait.
  List<DocumentOutboxEntry> volatileFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, (e) => !isKept(e));

  /// Faux si l'appareil a refusé de garder [e] : un redémarrage la perdrait.
  /// Vrai pendant qu'il la range, pour ne pas alarmer un instant à chaque envoi.
  bool isKept(DocumentOutboxEntry e) =>
      _stored.contains(e._key) || !_unsaved.contains(e._key);

  /// Faux si une écriture en file du document [docId] n'est pas gardée sur
  /// l'appareil.
  bool keeps(String docId) =>
      _entries.values.every((e) => e.docId != docId || isKept(e));

  /// Nombre de documents de [uid] gardés sur l'appareil, chacun compté une
  /// fois.
  int keptCount(String uid, {required String workspaceId}) => _where(
    uid,
    workspaceId,
    (e) => _stored.contains(e._key),
  ).map((e) => e.docId).toSet().length;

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
  }) => _where(uid, workspaceId, _isPending);

  /// Celles de [pendingFor] qu'aucun envoi en cours ne suit plus : laissées par
  /// une exécution précédente, ou dont l'envoi a échoué sans réponse claire.
  List<DocumentOutboxEntry> stalledFor(
    String uid, {
    required String workspaceId,
  }) =>
      _where(uid, workspaceId, (e) => _isPending(e) && !_live.contains(e._key));

  /// Écritures refusées de [uid], pas encore fermées.
  List<DocumentOutboxEntry> refusedFor(
    String uid, {
    required String workspaceId,
  }) => _where(uid, workspaceId, _isRefused);

  /// Nombre de refus et de copies abîmées de [uid], puis chaque changement de
  /// ce nombre.
  Stream<int> watchRefusedCount(String uid, {required String workspaceId}) =>
      Stream.multi((listener) {
        int count() => _where(
          uid,
          workspaceId,
          (e) => _isRefused(e) || e.unreadable,
        ).length;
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
    final e = _find(docId, auditId, _isPending);
    if (e != null) await _remove(e);
  }

  /// Le serveur a refusé l'écriture, pour la raison [reason]. Faux si elle
  /// n'était pas en attente.
  Future<bool> refuse(String docId, String reason, {String? auditId}) async {
    final e = _find(docId, auditId, _isPending);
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

  /// Les données locales sont effacées : plus aucun envoi n'aboutira de lui-même.
  /// Les écritures restent en file, à juger au retour de leur auteur.
  void releaseAll() {
    if (_live.isEmpty) return;
    _live.clear();
    notifyListeners();
  }

  /// L'utilisateur ferme un refus, une écriture invérifiable ou une copie
  /// abîmée. Une attente ordinaire n'est jamais retirée : elle peut encore être
  /// refusée.
  Future<void> dismiss(String docId, {String? auditId}) async {
    final e = _find(
      docId,
      auditId,
      (e) => _isRefused(e) || e.toVerify || e.unreadable,
    );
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
    await _retryUnsaved();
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

  /// Le compte de [uid] n'existe plus : efface tout ce que la file garde de
  /// cette personne, dans tout espace, et d'elle seule. Faux si l'appareil en
  /// garde encore ; se refait sans risque.
  Future<bool> eraseFor(String uid) async {
    final keys = {
      for (final e in _entries.values)
        if (e.byUid == uid) e._key,
    };
    _entries.removeWhere((key, _) => keys.contains(key));
    for (final set in [_live, _stored, _unsaved, _checked]) {
      set.removeAll(keys);
    }
    notifyListeners();
    final prefs = _prefs;
    if (prefs == null) return true;
    var ok = true;
    try {
      // Relue : un autre onglet a pu y écrire, et un effacement refusé y revient.
      await prefs.reload();
      for (final key in prefs.getKeys()) {
        if (!key.startsWith(_prefix)) continue;
        final rest = key.substring(_prefix.length);
        if (rest.split('.') case [_, final by, _, _, ...] when by == uid) {
          keys.add(rest);
        }
      }
    } catch (_) {
      ok = false;
    }
    for (final key in keys) {
      if (!await _erase(key)) ok = false;
    }
    return ok;
  }

  /// Un livre est revenu à ce membre : le serveur peut lui répondre de nouveau.
  /// Le prochain [reconcile] relit ce qui était invérifiable.
  void recheck() => _checked.clear();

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
        jsonDecode(_prefs!.getString(key)!) as Map<String, Object?>,
      );
      if ('$_prefix${e._key}' == key) {
        _entries[e._key] = e;
        _stored.add(e._key);
        return;
      }
    } catch (_) {}
    // La clé et son contenu restent tels quels : une version suivante saura
    // peut-être les lire.
    final parts = key.substring(_prefix.length).split('.');
    if (parts.length < 4) {
      // Pas une clé de cette file : on ne saurait à qui la montrer.
      debugPrint('Clé inconnue dans la file des documents : $key');
      return;
    }
    final e = DocumentOutboxEntry._unreadable(
      workspaceId: parts[0],
      byUid: parts[1],
      docId: parts.sublist(2, parts.length - 1).join('.'),
      auditId: parts.last,
    );
    _entries[e._key] = e;
    _stored.add(e._key);
  }

  // Un appareil qui ne peut plus mémoriser ne doit pas empêcher d'émettre un
  // document : la file reste valable jusqu'à la fermeture de l'application, et
  // [volatileFor] permet d'avertir.

  Future<void> _put(DocumentOutboxEntry e) async {
    _entries[e._key] = e;
    notifyListeners();
    if (await _store(e._key)) await _retryUnsaved();
  }

  /// Range l'état actuel de l'écriture [key]. Faux si l'appareil refuse.
  Future<bool> _store(String key) async {
    final e = _entries[key];
    if (e == null || e.unreadable) return true;
    var ok = false;
    try {
      ok =
          await _prefs?.setString('$_prefix$key', jsonEncode(e._toMap())) ??
          false;
    } catch (_) {}
    if (!_entries.containsKey(key)) {
      // Confirmée ou fermée pendant l'écriture : elle ne doit pas revenir.
      await _erase(key);
      return ok;
    }
    if (ok) {
      _stored.add(key);
      _unsaved.remove(key);
    } else {
      _unsaved.add(key);
      debugPrint('File des documents : écriture impossible');
    }
    notifyListeners();
    return ok;
  }

  /// Réessaie tout ce que l'appareil a refusé de garder : une copie trop
  /// grosse n'empêche pas de ranger les suivantes.
  Future<void> _retryUnsaved() async {
    for (final key in [..._unsaved]) {
      await _store(key);
    }
  }

  Future<void> _remove(DocumentOutboxEntry e) async {
    _live.remove(e._key);
    _entries.remove(e._key);
    _stored.remove(e._key);
    _unsaved.remove(e._key);
    notifyListeners();
    await _erase(e._key);
    // La place libérée peut suffire à une autre copie.
    await _retryUnsaved();
  }

  /// Faux si l'appareil refuse.
  Future<bool> _erase(String key) async {
    final prefs = _prefs;
    if (prefs == null) return true;
    try {
      if (await prefs.remove('$_prefix$key')) return true;
    } catch (_) {}
    debugPrint('File des documents : effacement impossible');
    return false;
  }
}
