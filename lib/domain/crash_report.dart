import 'dart:async' show TimeoutException;

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/services.dart' show PlatformException;
import 'package:http/http.dart' show ClientException;

import 'app_version.dart';
import 'release_info.dart' show AppPlatform;
import 'truncate.dart';

/// Un rapport plus ancien est effacé.
const crashReportsKept = Duration(days: 90);

/// Rapports gardés par personne, `{uid}_0` à `{uid}_9`.
const crashReportSlots = 10;

/// Longueurs et nombre acceptés par les règles.
const crashTypeMax = 100, crashStackMax = 4000, crashCountMax = 1000000;

const _stackLines = 30;

/// Lignes du haut de la pile qui distinguent deux plantages. Sur le site, les
/// premières sont les mêmes pour toutes les erreurs.
const _signatureLines = 5;

/// Un plantage : son endroit dans le programme, jamais ce que l'erreur dit.
class CrashReport {
  const CrashReport({
    this.id = '',
    required this.atMs,
    required this.version,
    required this.platform,
    required this.type,
    required this.stack,
    required this.count,
  });

  /// `null` si [data] n'est pas ce que [toMap] écrit.
  static CrashReport? tryParse(String id, Map<String, Object?> data) {
    if (data
        case {
          'at': final int at,
          'version': final String version,
          'platform': final String platform,
          'type': final String type,
          'stack': final String stack,
          'count': final int count,
        }
        // Au-delà, DateTime lève une erreur.
        when at > 0 && at < 4102444800000) {
      return CrashReport(
        id: id,
        atMs: at,
        version: version,
        platform: platform,
        type: type,
        stack: stack,
        count: count,
      );
    }
    return null;
  }

  /// `{uid}_{0..9}` ; vide tant que le rapport n'est que sur l'appareil.
  final String id;

  /// Dernière fois, et nombre de fois sur cet appareil.
  final int atMs, count;
  final String version, platform, type, stack;

  String get uid => id.substring(0, id.lastIndexOf('_').clamp(0, id.length));

  /// La même pour un même plantage, d'une personne à l'autre.
  String get signature =>
      [type, ...stack.split('\n').take(_signatureLines)].join('\n');

  Map<String, Object?> toMap() => {
    'at': atMs,
    'version': version,
    'platform': platform,
    'type': type,
    'stack': stack,
    'count': count,
  };
}

/// Codes d'un réseau absent, d'un délai dépassé, d'un droit refusé ou d'un
/// quota atteint.
const _expectedCodes = {
  'unavailable',
  'network-request-failed',
  'deadline-exceeded',
  'cancelled',
  'permission-denied',
  'unauthenticated',
  'resource-exhausted',
  'quota-exceeded',
  'too-many-requests',
};

/// Erreurs de `dart:io`, absent du site : reconnues à leur nom.
const _networkTypes = {
  'SocketException',
  'HttpException',
  'TlsException',
  'HandshakeException',
};

bool _isExpected(Object error) => switch (error) {
  TimeoutException() || ClientException() => true,
  FirebaseException(:final code) ||
  PlatformException(:final code) => _expectedCodes.contains(code),
  _ => _networkTypes.contains('${error.runtimeType}'),
};

/// Nom de type tel que les règles l'acceptent. Celui du site est abrégé par la
/// compilation : `minified:aB`.
String crashTypeName(String type) {
  final name = type.replaceAll(RegExp(r'[^\w$<>.,:?(){} ]'), '').trim();
  return name.isEmpty ? 'inconnu' : truncate(name, crashTypeMax);
}

/// Le rapport de [error], ou `null` pour une panne attendue. Le message n'est
/// jamais lu : il peut nommer un client ou un montant.
CrashReport? crashReportOf(
  Object error,
  StackTrace stack, {
  required DateTime now,
  required AppPlatform platform,
}) {
  if (_isExpected(error)) return null;
  return CrashReport(
    atMs: now.millisecondsSinceEpoch,
    version: appVersion,
    platform: platform.name,
    type: crashTypeName('${error.runtimeType}'),
    stack: _places('$stack'),
    count: 1,
  );
}

/// Un endroit du programme, seul gardé de sa ligne : ce qui l'entoure peut
/// contenir un dossier de l'appareil, donc un nom.
final _place = RegExp(
  r'\(((?:package:\w+|dart:[\w-]+)/[\w./-]+\.dart(?::\d+){1,2})\)'
  r'|/(main\.dart\.js:\d+:\d+)\)?\s*$',
);

String _places(String stack) {
  final kept = <String>[];
  var length = 0;
  for (final line in stack.split('\n')) {
    final found = _place.firstMatch(line);
    final place = found?.group(1) ?? found?.group(2);
    if (place == null) continue;
    length += place.length + 1;
    if (kept.length == _stackLines || length > crashStackMax) break;
    kept.add(place);
  }
  return kept.join('\n');
}

/// Réunit les rapports d'un même plantage dans une même version, le groupe le
/// plus récent en premier.
List<List<CrashReport>> groupCrashReports(List<CrashReport> reports) {
  final groups = <(String, String), List<CrashReport>>{};
  for (final r in [...reports]..sort((a, b) => b.atMs - a.atMs)) {
    groups.putIfAbsent((r.signature, r.version), () => []).add(r);
  }
  return [...groups.values];
}
