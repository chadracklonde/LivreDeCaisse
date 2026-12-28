import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'organization.dart';

/// Côté le plus long d'une photo de pièce justificative, en pixels.
const receiptPhotoMaxSide = 1280;

/// Côté le plus long en dessous duquel on ne réduit l'image que pour respecter
/// la borne dure ([maxImageBytes]) : un reçu plus petit devient illisible.
const receiptPhotoMinSide = 1000;

/// Poids visé : une pièce justificative n'a pas besoin de plus, et chaque photo
/// pèse sur le stockage du document et sur la synchronisation hors ligne.
const receiptPhotoTargetBytes = 100000;

const _qualities = [80, 70, 60, 50, 40];
const _shrinkFactor = 0.8;

/// Côtés essayés pour atteindre le poids visé, du plus grand au plus petit.
const _targetSides = [receiptPhotoMaxSide, 1120, receiptPhotoMinSide];

/// Levée quand les octets fournis ne sont pas une image lisible.
class ReceiptPhotoException implements Exception {
  const ReceiptPhotoException([this.messageFr = 'Cette image est illisible.']);

  final String messageFr;

  @override
  String toString() => 'ReceiptPhotoException: $messageFr';
}

/// Réduit une photo en JPEG visant [receiptPhotoTargetBytes] octets, côté le
/// plus long limité à [receiptPhotoMaxSide] pixels. On cherche d'abord, du plus
/// grand côté au plus petit ([receiptPhotoMinSide]), la meilleure qualité qui
/// tient dans l'objectif. Si même la plus basse qualité à [receiptPhotoMinSide]
/// le dépasse, on garde ce résultat tant qu'il respecte la borne dure
/// [maxImageBytes] ; sinon l'image est réduite encore plutôt que refusée : le
/// résultat respecte toujours la borne dure. N'agrandit jamais l'image et
/// applique l'orientation EXIF.
///
/// Fonction synchrone et pure Dart (compatible web) ; les appelants peuvent
/// l'exécuter dans `compute` pour ne pas bloquer l'interface.
Uint8List compressReceiptPhoto(Uint8List bytes) {
  if (bytes.isEmpty) throw const ReceiptPhotoException();
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) throw const ReceiptPhotoException();

  final source = img.bakeOrientation(decoded);
  var longest = source.width > source.height ? source.width : source.height;
  if (longest > receiptPhotoMaxSide) longest = receiptPhotoMaxSide;

  // Objectif de poids : du plus grand côté au plus petit côté lisible.
  final sourceLongest = longest;
  for (final side in _targetSides) {
    if (side > sourceLongest && side != _targetSides.first) continue;
    final candidate = _fit(source, side < sourceLongest ? side : sourceLongest);
    final lowest = img.encodeJpg(candidate, quality: _qualities.last);
    if (lowest.length > receiptPhotoTargetBytes) continue;
    for (final quality in _qualities) {
      final out = quality == _qualities.last
          ? lowest
          : img.encodeJpg(candidate, quality: quality);
      if (out.length <= receiptPhotoTargetBytes) {
        return Uint8List.fromList(out);
      }
    }
  }

  // Objectif inatteignable sans passer sous la taille lisible : on respecte au
  // moins la borne dure, en commençant par la taille lisible.
  if (longest > receiptPhotoMinSide) longest = receiptPhotoMinSide;
  // Borné : à chaque tour le côté diminue d'au moins 1 pixel ; à 1 pixel le
  // JPEG pèse quelques centaines d'octets.
  while (true) {
    final candidate = _fit(source, longest);
    // L'objectif est déjà hors d'atteinte : on prend le résultat le plus léger,
    // le plus proche de l'objectif, dès qu'il respecte la borne dure.
    final lowest = img.encodeJpg(candidate, quality: _qualities.last);
    if (lowest.length <= maxImageBytes) return Uint8List.fromList(lowest);
    if (longest <= 1) {
      // Ne devrait jamais arriver (JPEG 1×1) ; on refuse plutôt que dépasser.
      throw const ReceiptPhotoException();
    }
    final next = (longest * _shrinkFactor).floor();
    longest = next < longest ? next : longest - 1;
    if (longest < 1) longest = 1;
  }
}

img.Image _fit(img.Image source, int longest) {
  final current = source.width > source.height ? source.width : source.height;
  if (current <= longest) return source;
  return source.width >= source.height
      ? img.copyResize(
          source,
          width: longest,
          interpolation: img.Interpolation.average,
        )
      : img.copyResize(
          source,
          height: longest,
          interpolation: img.Interpolation.average,
        );
}
