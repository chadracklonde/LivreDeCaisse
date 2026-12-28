import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/app_version.dart';
import '../domain/release_info.dart';
import 'app_lock.dart' show PrefsSource;

/// Le site de l'application.
const siteUrl = 'https://livredecaissertcmali.web.app';

/// Page publique des fichiers d'installation.
final downloadPage = Uri.parse('$siteUrl/telecharger');

/// Clé de `shared_preferences`, commune à toutes les personnes de l'appareil.
const updateCheckKey = 'mise_a_jour';

/// La plateforme de cet appareil ; `null` si aucune version n'y est publiée.
AppPlatform? currentAppPlatform() => kIsWeb
    ? AppPlatform.web
    : switch (defaultTargetPlatform) {
        TargetPlatform.android => AppPlatform.android,
        TargetPlatform.macOS => AppPlatform.macos,
        TargetPlatform.windows => AppPlatform.windows,
        _ => null,
      };

sealed class UpdateState {
  const UpdateState();
}

/// Rien de plus récent n'est sorti.
class UpToDate extends UpdateState {
  const UpToDate();
}

class UpdateReady extends UpdateState {
  const UpdateReady(this.release, {this.postponed = false});

  final ReleaseInfo release;

  /// « Plus tard » a été répondu pour cette version il y a moins de
  /// [UpdateCheck.postponedFor] : à ne pas annoncer de soi-même.
  final bool postponed;
}

/// Une version plus récente existe, mais son fichier n'est pas en ligne pour
/// cette plateforme : à ne pas annoncer de soi-même, ni à dire « à jour ».
class UpdateWithoutFile extends UpdateState {
  const UpdateWithoutFile(this.release);

  final ReleaseInfo release;
}

/// Pas de réponse sûre. Ne jamais l'afficher comme « à jour ».
class UpdateUnknown extends UpdateState {
  const UpdateUnknown();
}

/// Compare la version publiée sur le site à celle de l'application. Prévient
/// seulement : rien n'est téléchargé ni installé. Aucune lecture de Firestore.
class UpdateCheck {
  UpdateCheck({
    required this.platform,
    this.build = appBuild,
    this._client = http.Client.new,
    this._prefs = SharedPreferences.getInstance,
    this._now = DateTime.now,
  });

  static const every = Duration(days: 1);
  static const postponedFor = Duration(days: 7);
  static const timeout = Duration(seconds: 10);

  final AppPlatform platform;
  final int build;
  final http.Client Function() _client;
  final PrefsSource _prefs;
  final DateTime Function() _now;

  /// Gardé aussi ici : sans mémoire durable, la limite vaut jusqu'à la
  /// fermeture.
  _Memory? _memory;
  Future<UpdateState>? _asking;

  /// Au plus une demande par [every], échecs compris ; entre-temps, la dernière
  /// réponse. [force] : la personne le demande, le délai ne compte pas.
  Future<UpdateState> check({bool force = false}) async {
    final memory = await _load();
    if (_asking case final asking?) return asking;
    if (!force && _within(memory.askedAt, every)) return _stateOf(memory);
    return _asking = _ask(memory).whenComplete(() => _asking = null);
  }

  /// Tait [release] pendant [postponedFor], pas la suivante.
  Future<void> later(ReleaseInfo release) async {
    final memory = await _load();
    await _save(
      _Memory(
        askedAt: memory.askedAt,
        body: memory.body,
        laterBuild: release.build,
        laterAt: _now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<UpdateState> _ask(_Memory before) async {
    // Un échec n'efface pas une version déjà connue : elle existe toujours.
    // Un ancien « à jour », lui, ne vaut plus rien.
    final known = _stateOf(before) is UpToDate ? null : before.body;
    // D'abord : une fermeture pendant l'attente compte aussi.
    await _save(before.asked(_now().millisecondsSinceEpoch, known));
    final body = await _fetch();
    if (body == null || ReleaseInfo.parse(body) == null) {
      return const UpdateUnknown();
    }
    // « Plus tard » a pu être répondu pendant l'attente.
    final after = _memory!.asked(_memory!.askedAt, body);
    await _save(after);
    return _stateOf(after);
  }

  Future<String?> _fetch() async {
    // Relatif sur le web : la réponse est celle du site ouvert.
    final url = Uri.parse(
      '${platform == AppPlatform.web ? '' : siteUrl}/versions.json',
    );
    final client = _client();
    try {
      final response = await client.get(url).timeout(timeout);
      return response.statusCode == 200
          ? utf8.decode(response.bodyBytes)
          : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  UpdateState _stateOf(_Memory memory) {
    final body = memory.body;
    final release = body == null ? null : ReleaseInfo.parse(body);
    if (release == null) return const UpdateUnknown();
    if (release.build <= build) return const UpToDate();
    if (!release.isNewFor(platform, build)) return UpdateWithoutFile(release);
    return UpdateReady(
      release,
      postponed:
          memory.laterBuild == release.build &&
          _within(memory.laterAt, postponedFor),
    );
  }

  /// Faux aussi pour un instant à venir : l'horloge a été reculée.
  bool _within(int? ms, Duration delay) {
    if (ms == null) return false;
    final age = _now().millisecondsSinceEpoch - ms;
    return age >= 0 && age < delay.inMilliseconds;
  }

  Future<_Memory> _load() async {
    if (_memory case final memory?) return memory;
    var read = const _Memory();
    try {
      final text = (await _prefs()).getString(updateCheckKey);
      if (text != null) read = _Memory.parse(text);
    } catch (_) {
      debugPrint('Mise à jour : mémoire illisible');
    }
    return _memory ??= read;
  }

  Future<void> _save(_Memory memory) async {
    _memory = memory;
    try {
      await (await _prefs()).setString(updateCheckKey, memory.toText());
    } catch (_) {
      debugPrint('Mise à jour : écriture impossible');
    }
  }
}

/// Ce que l'appareil retient, en millisecondes pour les instants.
class _Memory {
  const _Memory({this.askedAt, this.body, this.laterBuild, this.laterAt});

  /// Lève une erreur si [text] n'est pas ce que [toText] écrit.
  factory _Memory.parse(String text) {
    final data = jsonDecode(text) as Map<String, Object?>;
    return _Memory(
      askedAt: data['at'] as int?,
      body: data['body'] as String?,
      laterBuild: data['laterBuild'] as int?,
      laterAt: data['laterAt'] as int?,
    );
  }

  final int? askedAt, laterBuild, laterAt;

  /// Dernière réponse lisible ; `null` si elle ne vaut plus.
  final String? body;

  _Memory asked(int? at, String? body) => _Memory(
    askedAt: at,
    body: body,
    laterBuild: laterBuild,
    laterAt: laterAt,
  );

  String toText() => jsonEncode({
    'at': ?askedAt,
    'body': ?body,
    'laterBuild': ?laterBuild,
    'laterAt': ?laterAt,
  });
}
