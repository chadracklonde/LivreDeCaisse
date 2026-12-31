import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/recurrence.dart' show occurrenceIdPrefix;

/// Originale d'un déplacement dont l'entrée de la file est la copie.
class OutboxMove {
  const OutboxMove({
    required this.bookId,
    required this.opId,
    required this.auditId,
  });

  static OutboxMove? _fromMap(Object? m) => switch (m) {
    {
      'bookId': final String bookId,
      'opId': final String opId,
      'auditId': final String auditId,
    } =>
      OutboxMove(bookId: bookId, opId: opId, auditId: auditId),
    _ => null,
  };

  final String bookId, opId;

  /// Entrée d'audit réservée à la suppression de l'originale : elle seule
  /// prouve que c'est bien ce déplacement qui l'a supprimée.
  final String auditId;

  Map<String, Object?> _toMap() => {
    'bookId': bookId,
    'opId': opId,
    'auditId': auditId,
  };
}

/// Correction d'un document existant : modification, suppression, changement de
/// statut.
class OutboxChange {
  const OutboxChange({
    required this.path,
    required this.rev,
    required this.expect,
  });

  static OutboxChange? _fromMap(Object? m) => switch (m) {
    {
      'path': final String path,
      'rev': final int rev,
      'expect': final Map<String, Object?> expect,
    } =>
      OutboxChange(path: path, rev: rev, expect: expect),
    _ => null,
  };

  /// Document corrigé, et la révision que la correction lui donne.
  final String path;
  final int rev;

  /// Champs que le document porte à cette révision si la correction est passée :
  /// l'entrée d'audit réservée quand il y en a une, qui seule la distingue de
  /// celle d'un collègue.
  final Map<String, Object?> expect;

  Map<String, Object?> _toMap() => {'path': path, 'rev': rev, 'expect': expect};
}

const _changeUnknownNotice =
    'À vérifier : impossible de savoir si cette modification a été '
    'enregistrée. Ouvrez l\'écriture et contrôlez-la.';

/// Une création d'opération, de clôture ou de reçu, ou la correction d'un
/// document, envoyée depuis cet appareil et décrite en clair : refusée, sa
/// saisie n'existe plus nulle part.
class OutboxEntry {
  const OutboxEntry({
    required this.opId,
    required this.bookId,
    required this.bookName,
    required this.label,
    required this.dateLabel,
    required this.firedAtMs,
    required this.byUid,
    this.toVerify = false,
    this.move,
    this.notice,
    this.closure = false,
    this.receipt = false,
    this.docId,
    this.details,
    this.change,
  });

  // Un champ ajouté plus tard doit rester facultatif ici, comme `toVerify` :
  // une entrée d'une version précédente serait sinon ignorée comme illisible.
  factory OutboxEntry._fromMap(Map<String, Object?> m) => OutboxEntry(
    opId: m['opId']! as String,
    bookId: m['bookId']! as String,
    bookName: m['bookName']! as String,
    label: m['label']! as String,
    dateLabel: m['dateLabel']! as String,
    firedAtMs: m['firedAtMs']! as int,
    byUid: m['byUid']! as String,
    toVerify: m['toVerify'] == true,
    move: OutboxMove._fromMap(m['move']),
    notice: m['notice'] as String?,
    closure: m['closure'] == true,
    receipt: m['receipt'] == true,
    docId: m['docId'] as String?,
    details: m['details'] as String?,
    change: OutboxChange._fromMap(m['change']),
  );

  /// [opId] : identifiant de l'opération, de la clôture si [closure], ou
  /// [receiptKey] si [receipt].
  final String opId, bookId, bookName;

  /// `Entrée « Loyer » de 120,00 $`.
  final String label;

  /// Jour de l'opération, `21/12/2026`.
  final String dateLabel;

  /// Moment de l'envoi, en millisecondes.
  final int firedAtMs;

  /// Auteur : un appareil partagé ne montre à chacun que ses saisies.
  final String byUid;

  /// Présence invérifiable : l'auteur n'a plus accès au livre. La saisie n'est
  /// ni confirmée ni refusée.
  final bool toVerify;

  /// Renseigné si la saisie est la copie d'un déplacement.
  final OutboxMove? move;

  /// Ce qu'il faut vérifier, à la place du texte habituel.
  final String? notice;

  /// Vrai pour une clôture de caisse, rangée ailleurs que les opérations.
  final bool closure;

  /// Vrai pour un reçu. Son identifiant est prévisible : un autre appareil a pu
  /// émettre le même, que seuls [byUid] et [firedAtMs] distinguent de celui-ci.
  final bool receipt;

  /// Clé en file d'un envoi du reçu [receiptId]. Le même reçu peut être refait,
  /// par son auteur ou par une autre personne sur cet appareil : chaque envoi a
  /// son entrée, et sa réponse, même tardive, ne touche que celle-là.
  static String receiptKey(String receiptId, String byUid, int firedAtMs) =>
      '$receiptId~$firedAtMs~$byUid';

  /// Clé en file d'une correction : chaque envoi a son entrée, à part de celle
  /// de la création.
  static String changeKey(String docId, String byUid, int firedAtMs) =>
      'change~$docId~$firedAtMs~$byUid';

  /// Identifiant du reçu sur le serveur, si [receipt].
  String get receiptId => opId.split('~').first;

  /// Vrai pour l'échéance d'une récurrence. Son identifiant est prévisible : un
  /// autre appareil a pu l'enregistrer, que seuls [byUid] et [firedAtMs]
  /// distinguent de celui-ci.
  bool get isOccurrence =>
      !closure &&
      !receipt &&
      change == null &&
      opId.startsWith(occurrenceIdPrefix);

  /// Facture de la saisie, pour un paiement, son annulation ou son reçu.
  final String? docId;

  /// Reste de la saisie d'un paiement ou de son annulation, ou saisie entière
  /// d'un reçu, une ligne par champ, pour la refaire sans la retrouver de mémoire.
  final String? details;

  /// Renseigné si la saisie corrige un document au lieu d'en créer un.
  final OutboxChange? change;

  OutboxEntry _flagged(String? notice) => OutboxEntry(
    opId: opId,
    bookId: bookId,
    bookName: bookName,
    label: label,
    dateLabel: dateLabel,
    firedAtMs: firedAtMs,
    byUid: byUid,
    toVerify: true,
    move: move,
    notice: notice,
    closure: closure,
    receipt: receipt,
    docId: docId,
    details: details,
    change: change,
  );

  Map<String, Object?> _toMap() => {
    'opId': opId,
    'bookId': bookId,
    'bookName': bookName,
    'label': label,
    'dateLabel': dateLabel,
    'firedAtMs': firedAtMs,
    'byUid': byUid,
    if (toVerify) 'toVerify': true,
    if (move case final m?) 'move': m._toMap(),
    'notice': ?notice,
    if (closure) 'closure': true,
    if (receipt) 'receipt': true,
    'docId': ?docId,
    'details': ?details,
    if (change case final c?) 'change': c._toMap(),
  };
}

/// Ce que le serveur a sous l'identifiant d'une échéance. [notice], si elle
/// vient d'un autre envoi que celui de la file : ce qu'il faut en dire.
typedef OccurrenceFound = ({bool exists, String? notice});

/// La copie est dans le livre [target], et l'originale compte encore.
String originalKeptNotice(String target) =>
    'Copiée dans « $target », mais l\'originale n\'a pas été supprimée : '
    'vérifiez et supprimez-la si besoin.';

/// File durable des créations d'opérations, de clôtures et de reçus, et des
/// corrections de documents. Une saisie
/// y entre avant l'envoi et en sort quand le serveur la confirme ; refusée, elle
/// y reste jusqu'à ce que l'utilisateur la ferme, même après un redémarrage de
/// l'application.
///
/// Une clé par saisie : deux onglets ouverts n'écrasent pas leurs listes.
class Outbox {
  Outbox(this._prefs) {
    for (final key in _prefs.getKeys()) {
      if (key.startsWith(_prefix)) _read(key);
    }
  }

  static const _prefix = 'outbox.';

  final SharedPreferences _prefs;
  final _pending = <String, OutboxEntry>{};
  final _refused = <String, OutboxEntry>{};

  /// Saisies lancées par cette instance : leur propre envoi donnera la
  /// réponse, [reconcile] ne les juge jamais.
  final _live = <String>{};
  final _changes = StreamController<List<OutboxEntry>>.broadcast();

  /// Saisies sans réponse connue, de la plus ancienne à la plus récente.
  List<OutboxEntry> get pending => _sorted(_pending);

  /// Saisies refusées ou à vérifier, pas encore fermées par l'utilisateur.
  List<OutboxEntry> get refused => _sorted(_refused);

  /// Liste actuelle des refus, puis chaque changement. Chaque lecture donne un
  /// flux neuf.
  Stream<List<OutboxEntry>> get refusedChanges => Stream.multi((listener) {
    listener.add(refused);
    final sub = _changes.stream.listen(listener.add);
    listener.onCancel = sub.cancel;
  });

  /// Déplacement de l'opération [opId] du livre [bookId] encore sans réponse,
  /// ou à vérifier : en lancer un autre ferait une copie de plus.
  OutboxEntry? openMove(String bookId, String opId) {
    for (final e in [...pending, ...refused.where((e) => e.toVerify)]) {
      if (e.move?.bookId == bookId && e.move?.opId == opId) return e;
    }
    return null;
  }

  /// Vrai si [byUid] a un envoi du reçu [receiptId] en cours. Une entrée laissée
  /// par une exécution précédente ou par une autre personne ne compte pas : rien
  /// n'est en train de partir pour elle.
  bool isSendingReceipt(String receiptId, String byUid) => _pending.values.any(
    (e) =>
        e.receipt &&
        e.receiptId == receiptId &&
        e.byUid == byUid &&
        _live.contains(e.opId),
  );

  /// À appeler avant l'envoi de la saisie. Refaite sous le même identifiant
  /// (échéance d'une récurrence), elle remplace son refus : resté affiché, il la
  /// ferait saisir une fois de plus.
  Future<void> add(OutboxEntry e) {
    _live.add(e.opId);
    if (_refused.remove(e.opId) != null) _changes.add(refused);
    _pending[e.opId] = e;
    return _write(e, refused: false);
  }

  /// Le serveur a la saisie : elle sort de la file.
  Future<void> acknowledge(String opId) async {
    _live.remove(opId);
    if (_pending.remove(opId) != null) await _remove(opId);
  }

  /// Le serveur a refusé la saisie ou, si [toVerify], son auteur ne peut plus
  /// savoir s'il l'a ; [notice] dit alors quoi vérifier. Faux si elle n'était
  /// pas en attente.
  Future<bool> refuse(
    String opId, {
    bool toVerify = false,
    String? notice,
  }) async {
    _live.remove(opId);
    final found = _pending.remove(opId);
    if (found == null) return false;
    final e = toVerify ? found._flagged(notice) : found;
    _refused[opId] = e;
    _changes.add(refused);
    await _write(e, refused: true);
    return true;
  }

  /// Juge les saisies laissées par une exécution précédente (celles de
  /// [byUid] seulement) et renvoie le nombre de saisies à signaler.
  ///
  /// [waitForPendingWrites] se termine quand tout est envoyé. Tant qu'il ne
  /// répond pas, ou si une lecture échoue, rien n'est déclaré refusé : la
  /// saisie reste en attente pour un prochain appel. Seule exception : une
  /// lecture interdite alors que [stillSignedIn] dit l'auteur toujours
  /// connecté. Il a perdu l'accès au livre, et la saisie est « à vérifier ».
  ///
  /// [closureExistsOnServer] cherche les clôtures et [receiptExistsOnServer] les
  /// reçus ; sans eux, ils restent en attente. De même pour les échéances avec
  /// [occurrenceOnServer] : enregistrée par un autre envoi, l'échéance est à
  /// signaler, car la saisie de cette personne ne compte pas.
  ///
  /// Une correction se juge par [changeOnServer] : vrai si le document la porte,
  /// faux s'il ne l'a jamais reçue, `null` s'il a changé depuis sans le dire.
  ///
  /// La copie d'un déplacement ne suffit pas : [moveNotice] rend `null` si ce
  /// déplacement a supprimé l'originale, sinon ce qu'il faut vérifier.
  Future<int> reconcile({
    required Future<void> Function() waitForPendingWrites,
    required Future<bool> Function(String bookId, String opId) existsOnServer,
    required String byUid,
    required bool Function() stillSignedIn,
    Future<String?> Function(OutboxEntry e)? moveNotice,
    Future<bool> Function(String bookId, String closureId)?
    closureExistsOnServer,
    Future<bool> Function(OutboxEntry e)? receiptExistsOnServer,
    Future<OccurrenceFound> Function(OutboxEntry e)? occurrenceOnServer,
    Future<bool?> Function(OutboxEntry e)? changeOnServer,
  }) async {
    final left = [
      for (final e in pending)
        if (!_live.contains(e.opId) && e.byUid == byUid) e,
    ];
    if (left.isEmpty) return 0;
    try {
      await waitForPendingWrites();
    } catch (_) {
      return 0;
    }
    var moved = 0;
    // Les plus récentes d'abord : une correction arrivée prouve celles qui l'ont
    // précédée sur le même document, dépassées par sa révision.
    final applied = <String>{};
    for (final e in left.reversed) {
      final find = e.closure ? closureExistsOnServer : existsOnServer;
      final known = e.change != null
          ? changeOnServer != null
          : e.receipt
          ? receiptExistsOnServer != null
          : e.isOccurrence
          ? occurrenceOnServer != null
          : find != null;
      if (!known) continue;
      final bool exists;
      String? notice;
      try {
        if (e.change != null) {
          var done = await changeOnServer!(e);
          if (done == null && applied.contains(e.change!.path)) done = true;
          if (done == true) applied.add(e.change!.path);
          if (done == null) {
            if (await refuse(
              e.opId,
              toVerify: true,
              notice: _changeUnknownNotice,
            )) {
              moved++;
            }
            continue;
          }
          exists = done;
        } else if (e.isOccurrence) {
          (:exists, :notice) = await occurrenceOnServer!(e);
        } else {
          exists = e.receipt
              ? await receiptExistsOnServer!(e)
              : await find!(e.bookId, e.opId);
        }
      } on FirebaseException catch (error) {
        if (error.code == 'permission-denied' &&
            stillSignedIn() &&
            await refuse(e.opId, toVerify: true)) {
          moved++;
        }
        continue;
      } catch (_) {
        continue;
      }
      if (exists) {
        if (e.move != null) {
          try {
            notice = moveNotice == null
                ? originalKeptNotice(e.bookName)
                : await moveNotice(e);
          } on FirebaseException catch (error) {
            // Livre d'origine fermé depuis : le doute est montré.
            if (error.code != 'permission-denied' || !stillSignedIn()) continue;
            notice = originalKeptNotice(e.bookName);
          } catch (_) {
            continue;
          }
        }
        if (notice == null) {
          await acknowledge(e.opId);
        } else if (await refuse(e.opId, toVerify: true, notice: notice)) {
          moved++;
        }
      } else if (await refuse(e.opId)) {
        moved++;
      }
    }
    return moved;
  }

  /// L'envoi a échoué sans dire si le serveur a la saisie : elle reste en
  /// attente et le prochain [reconcile] peut la juger.
  void release(String opId) => _live.remove(opId);

  /// Les données locales sont effacées : plus aucun envoi n'aboutira de lui-même.
  /// Les saisies restent en file, à juger au retour de leur auteur.
  void releaseAll() => _live.clear();

  /// L'utilisateur a lu le refus.
  Future<void> dismiss(String opId) async {
    if (_refused.remove(opId) == null) return;
    _changes.add(refused);
    await _remove(opId);
  }

  /// Le compte de [uid] n'existe plus : efface tout ce que la file garde de
  /// cette personne, et d'elle seule. Faux si l'appareil en garde encore ; se
  /// refait sans risque.
  ///
  /// Une copie abîmée au point de ne plus dire son auteur reste.
  Future<bool> eraseFor(String uid) async {
    final keys = <String>{};
    for (final entries in [_pending, _refused]) {
      entries.removeWhere((opId, e) {
        if (e.byUid != uid) return false;
        _live.remove(opId);
        return keys.add('$_prefix$opId');
      });
    }
    _changes.add(refused);
    var ok = true;
    try {
      // Relue : un autre onglet a pu y écrire, et un effacement refusé y revient.
      await _prefs.reload();
      for (final key in _prefs.getKeys()) {
        if (key.startsWith(_prefix) && _isBy(uid, key)) keys.add(key);
      }
    } catch (_) {
      ok = false;
    }
    for (final key in keys) {
      try {
        if (!await _prefs.remove(key)) ok = false;
      } catch (_) {
        ok = false;
      }
    }
    if (!ok) debugPrint('File des saisies : effacement impossible');
    return ok;
  }

  /// Vrai si l'entrée [key] dit être de [uid], même si le reste est illisible.
  bool _isBy(String uid, String key) {
    // Voir [OutboxEntry.receiptKey].
    if (key.endsWith('~$uid')) return true;
    try {
      final map = jsonDecode(_prefs.getString(key)!);
      return map is Map && map['byUid'] == uid;
    } catch (_) {
      return false;
    }
  }

  static List<OutboxEntry> _sorted(Map<String, OutboxEntry> entries) =>
      entries.values.toList()
        ..sort((a, b) => a.firedAtMs.compareTo(b.firedAtMs));

  void _read(String key) {
    try {
      final map = jsonDecode(_prefs.getString(key)!) as Map<String, Object?>;
      final e = OutboxEntry._fromMap(map);
      (map['refused'] == true ? _refused : _pending)[e.opId] = e;
    } catch (_) {
      debugPrint('Saisie en file illisible ignorée : $key');
    }
  }

  // Un appareil qui ne peut plus mémoriser ne doit pas bloquer la caisse : la
  // file reste alors valable jusqu'à la fermeture de l'application.

  Future<void> _write(OutboxEntry e, {required bool refused}) async {
    try {
      await _prefs.setString(
        '$_prefix${e.opId}',
        jsonEncode({...e._toMap(), 'refused': refused}),
      );
    } catch (_) {
      debugPrint('File des saisies : écriture impossible');
    }
  }

  Future<void> _remove(String opId) async {
    try {
      await _prefs.remove('$_prefix$opId');
    } catch (_) {
      debugPrint('File des saisies : effacement impossible');
    }
  }
}
