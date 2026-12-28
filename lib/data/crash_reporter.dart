import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart' show sha1;
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/crash_report.dart';
import '../domain/release_info.dart' show AppPlatform;
import 'app_lock.dart' show PrefsSource;
import 'loaded.dart';

/// Envoi actif tant que la personne n'a rien choisi sur cet appareil.
const crashReportsOnByDefault = true;

/// Clés de `shared_preferences`, communes à toutes les personnes de l'appareil.
const crashReportsKey = 'plantages';
const crashSwitchKey = 'plantages_envoi';

DocumentReference<Map<String, dynamic>> _reportRef(
  FirebaseFirestore db,
  String ws,
  String id,
) => db.collection('workspaces').doc(ws).collection('crashReports').doc(id);

/// Note les plantages sur l'appareil, puis les envoie à l'espace de la radio.
///
/// Rien ici ne lève d'erreur, sauf [setOn] et [erase] : un plantage pendant le
/// rapport d'un plantage en ferait un autre, sans fin. Une application qui
/// plante à chaque image n'écrit qu'une fois de temps en temps sur l'appareil,
/// et au plus [sendsPerDay] fois par jour au serveur.
class CrashReporter {
  CrashReporter({
    required this.platform,
    required this._db,
    this._prefs = SharedPreferences.getInstance,
    this._now = DateTime.now,
  });

  static const sendsPerDay = 3;
  static const _sendTimeout = Duration(seconds: 10);

  /// Attente avant l'écriture locale : pour un plantage nouveau, et pour ceux
  /// déjà notés, dont seul le nombre change.
  static const _soon = Duration(seconds: 1), _later = Duration(seconds: 30);

  final AppPlatform platform;

  /// Appelée au premier envoi seulement : un plantage peut précéder Firebase.
  final FirebaseFirestore Function() _db;
  final PrefsSource _prefs;
  final DateTime Function() _now;

  /// Plantages pas encore écrits sur l'appareil, par signature.
  final _fresh = <String, CrashReport>{};

  /// Signatures vues depuis l'ouverture ou le dernier envoi. Au-delà de
  /// [crashReportSlots], une nouvelle est ignorée : elles changent peut-être à
  /// chaque image.
  final _seen = <String>{};
  Timer? _timer;
  bool _sending = false;

  /// Une seule lecture ou écriture de l'appareil à la fois.
  Future<void>? _last;

  Future<T> _locked<T>(Future<T> Function(SharedPreferences prefs) run) {
    final before = _last;
    Future<T> next() async {
      if (before != null) await before;
      final prefs = await _prefs();
      // Un autre onglet a pu écrire, et une valeur refusée par l'appareil
      // reste sinon en mémoire.
      await prefs.reload();
      return run(prefs);
    }

    final result = next();
    late final Future<void> done;
    void end() {
      if (identical(_last, done)) _last = null;
    }

    _last = done = result.then((_) => end(), onError: (_) => end());
    return result;
  }

  /// Note [error] ; une panne attendue est ignorée.
  void record(Object error, StackTrace stack) {
    try {
      final report = crashReportOf(
        error,
        stack,
        now: _now(),
        platform: platform,
      );
      if (report == null) return;
      final key = report.signature;
      final isNew = !_seen.contains(key);
      if (isNew) {
        if (_seen.length >= crashReportSlots) return;
        _seen.add(key);
      }
      _fresh[key] = _again(report, _fresh[key]?.count ?? 0);
      if (isNew) _timer?.cancel();
      if (isNew || _timer == null) {
        _timer = Timer(isNew ? _soon : _later, () => unawaited(flush()));
      }
    } catch (_) {
      // Voir la classe.
    }
  }

  /// Écrit sur l'appareil ce qui a été noté.
  Future<void> flush() async {
    try {
      await _locked((prefs) async {
        if (_merge(prefs) case final memory?) await _save(prefs, memory);
      });
    } catch (_) {
      // Mémoire refusée : rien n'est gardé.
    }
  }

  /// Envoie à l'espace [ws], au nom de [uid], ce qui ne l'a pas encore été.
  /// À n'appeler que pour un membre actif, avec une connexion.
  Future<void> send(String ws, String uid) async {
    if (_sending) return;
    _sending = true;
    try {
      final waiting = await _locked((prefs) => _takeTurn(prefs, uid));
      for (final entry in waiting) {
        // Coupé pendant l'envoi : la suite ne part pas.
        if (!await isOn()) return;
        final db = _db();
        final ref = _reportRef(db, ws, '${uid}_${entry.slot}');
        // Une transaction échoue hors ligne ; une écriture simple attendrait
        // dans la file des saisies. Une fiche à la fois : le premier échec
        // arrête tout.
        await db
            .runTransaction<void>(
              (tx) async => tx.set(ref, entry.report.toMap()),
              timeout: _sendTimeout,
              maxAttempts: 1,
            )
            .timeout(_sendTimeout);
        await _locked((prefs) => _markSent(prefs, uid, entry));
      }
    } catch (_) {
      // Gardé pour le prochain envoi.
    } finally {
      _sending = false;
    }
  }

  /// Faux aussi si l'appareil ne répond pas : rien n'y est alors gardé.
  Future<bool> isOn() async {
    try {
      return await _locked((prefs) async => _on(prefs));
    } catch (_) {
      return false;
    }
  }

  /// Coupé, rien n'est gardé ni envoyé, et ce qui attendait est effacé. Lève
  /// une erreur si l'appareil refuse de le retenir.
  Future<void> setOn(bool on) => _locked((prefs) async {
    if (!await prefs.setString(crashSwitchKey, on ? 'oui' : 'non')) {
      throw StateError('Réglage non enregistré');
    }
    if (!on) await _erase(prefs);
  });

  /// Efface ce qui attend, sans toucher au réglage. Lève une erreur si
  /// l'appareil refuse.
  Future<void> erase() => _locked(_erase);

  Future<void> _erase(SharedPreferences prefs) {
    _forgetFresh();
    // Le compte du jour reste : couper et rallumer ne le remet pas à zéro.
    final memory = _Memory.of(prefs);
    return _save(prefs, _Memory(day: memory.day, sends: memory.sends));
  }

  static bool _on(SharedPreferences prefs) =>
      switch (prefs.getString(crashSwitchKey)) {
        'oui' => true,
        'non' => false,
        _ => crashReportsOnByDefault,
      };

  void _forgetFresh() {
    _timer?.cancel();
    _timer = null;
    _fresh.clear();
  }

  static CrashReport _again(CrashReport last, int before) => CrashReport(
    atMs: last.atMs,
    version: last.version,
    platform: last.platform,
    type: last.type,
    stack: last.stack,
    count: min(before + last.count, crashCountMax),
  );

  /// Ce que l'appareil garde, avec les derniers plantages ; `null` si l'envoi
  /// est coupé : ils sont oubliés.
  _Memory? _merge(SharedPreferences prefs) {
    final fresh = [..._fresh.values];
    _forgetFresh();
    if (!_on(prefs)) return null;
    final memory = _Memory.of(prefs);
    for (final report in fresh) {
      final i = memory.entries.indexWhere(
        (e) =>
            e.report.signature == report.signature &&
            e.report.version == report.version,
      );
      if (i >= 0) {
        final e = memory.entries[i];
        memory.entries[i] = (
          slot: e.slot,
          sent: e.sent,
          report: _again(report, e.report.count),
        );
      } else {
        memory.add(report);
      }
    }
    return memory;
  }

  /// Ce qui est à envoyer, et compte l'envoi avant de le faire : une fermeture
  /// pendant l'attente compte aussi.
  Future<List<_Entry>> _takeTurn(SharedPreferences prefs, String uid) async {
    final memory = _merge(prefs);
    if (memory == null) return const [];
    if (memory.entries.isEmpty && prefs.getString(crashReportsKey) == null) {
      return const [];
    }
    _seen.clear();
    final now = _now();
    memory
      ..dropBefore(now.subtract(crashReportsKept))
      ..belongTo(uid);
    final waiting = [
      for (final e in memory.entries)
        if (e.report.count > e.sent) e,
    ];
    final day = '${now.year}-${now.month}-${now.day}';
    final sends = memory.day == day ? memory.sends : 0;
    final allowed = waiting.isNotEmpty && sends < sendsPerDay;
    if (allowed) {
      memory
        ..day = day
        ..sends = sends + 1;
    }
    await _save(prefs, memory);
    return allowed ? waiting : const [];
  }

  Future<void> _markSent(
    SharedPreferences prefs,
    String uid,
    _Entry sent,
  ) async {
    final memory = _Memory.of(prefs);
    if (memory.uid != uid) return;
    final i = memory.entries.indexWhere(
      (e) =>
          e.slot == sent.slot &&
          e.report.signature == sent.report.signature &&
          e.report.version == sent.report.version,
    );
    if (i < 0) return;
    final e = memory.entries[i];
    memory.entries[i] = (
      slot: e.slot,
      sent: sent.report.count,
      report: e.report,
    );
    await _save(prefs, memory);
  }

  static Future<void> _save(SharedPreferences prefs, _Memory memory) async {
    final text = memory.toText();
    if (prefs.getString(crashReportsKey) == text) return;
    if (!await prefs.setString(crashReportsKey, text)) {
      throw StateError('Mémoire refusée');
    }
  }
}

/// Un plantage gardé : sa place parmi les fiches de la personne, et le nombre
/// de fois déjà envoyé.
typedef _Entry = ({int slot, int sent, CrashReport report});

/// Ce que l'appareil retient.
class _Memory {
  _Memory({this.day, this.sends = 0, this.uid, List<_Entry>? entries})
    : entries = entries ?? [];

  /// Vide si rien n'est gardé, ou rien de lisible.
  factory _Memory.of(SharedPreferences prefs) {
    try {
      final text = prefs.getString(crashReportsKey);
      if (text == null) return _Memory();
      final data = jsonDecode(text) as Map<String, Object?>;
      return _Memory(
        day: data['day'] as String?,
        sends: data['sends']! as int,
        uid: data['uid'] as String?,
        entries: [
          for (final e
              in (data['reports']! as List).cast<Map<String, Object?>>())
            (
              slot: e['slot']! as int,
              sent: e['sent']! as int,
              report: CrashReport.tryParse('', e)!,
            ),
        ],
      );
    } catch (_) {
      return _Memory();
    }
  }

  /// Jour du dernier envoi, et nombre d'envois ce jour-là.
  String? day;
  int sends;

  /// Personne au nom de qui les nombres « envoyés » valent.
  String? uid;
  final List<_Entry> entries;

  /// Ajoute un plantage nouveau. Plus de place : le plus ancien part, un déjà
  /// envoyé d'abord.
  void add(CrashReport report) {
    if (entries.length >= crashReportSlots) {
      bool isSent(_Entry e) => e.sent >= e.report.count;
      entries.remove(
        entries.reduce((a, b) {
          if (isSent(a) != isSent(b)) return isSent(a) ? a : b;
          return b.report.atMs < a.report.atMs ? b : a;
        }),
      );
    }
    // La même place d'un appareil à l'autre, si elle est libre.
    final hash = sha1.convert(
      utf8.encode('${report.version}\n${report.signature}'),
    );
    final taken = {for (final e in entries) e.slot};
    var slot = hash.bytes.first % crashReportSlots;
    while (taken.contains(slot)) {
      slot = (slot + 1) % crashReportSlots;
    }
    entries.add((slot: slot, sent: 0, report: report));
  }

  void dropBefore(DateTime oldest) =>
      entries.removeWhere((e) => e.report.atMs < oldest.millisecondsSinceEpoch);

  /// [next] envoie désormais : ce que la personne d'avant a déjà envoyé n'est
  /// pas repris en son nom.
  void belongTo(String next) {
    if (uid != null && uid != next) {
      final left = [
        for (final e in entries)
          if (e.report.count > e.sent)
            (
              slot: e.slot,
              sent: 0,
              report: CrashReporter._again(e.report, -e.sent),
            ),
      ];
      entries
        ..clear()
        ..addAll(left);
    }
    uid = next;
  }

  String toText() => jsonEncode({
    'day': ?day,
    'sends': sends,
    'uid': ?uid,
    'reports': [
      for (final e in entries)
        {'slot': e.slot, 'sent': e.sent, ...e.report.toMap()},
    ],
  });
}

/// Les rapports de l'espace, pour le Directeur : les règles les refusent aux
/// autres.
class CrashReportRepository {
  CrashReportRepository(this._db);

  /// Rapports lus au plus, les plus récents.
  static const limit = 200;

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _reports(String ws) =>
      _db.collection('workspaces').doc(ws).collection('crashReports');

  /// Du plus récent au plus ancien. Vide avec `fromCache` : on ne sait pas.
  Stream<Loaded<List<CrashReport>>> watch(String ws) =>
      _reports(ws)
          .orderBy('at', descending: true)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .map((snap) {
            final reports = [
              for (final d in snap.docs) ?CrashReport.tryParse(d.id, d.data()),
            ];
            return Loaded(
              reports,
              fromCache: snap.metadata.isFromCache,
              skipped: snap.docs.length - reports.length,
            );
          });

  /// Hors ligne, échoue au lieu d'attendre dans la file des saisies.
  Future<void> delete(String ws, String id) => _db.runTransaction<void>(
    (tx) async => tx.delete(_reportRef(_db, ws, id)),
  );

  /// Supprime les rapports de plus de [crashReportsKept].
  Future<void> sweep(String ws, DateTime now) async {
    final old = await _reports(ws)
        .where(
          'at',
          isLessThan: now.subtract(crashReportsKept).millisecondsSinceEpoch,
        )
        .limit(limit)
        .get(const GetOptions(source: Source.server));
    for (final d in old.docs) {
      await delete(ws, d.id);
    }
  }
}
