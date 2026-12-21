import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'organization.dart';

/// Côté le plus long d'une photo de pièce justificative, en pixels.
const receiptPhotoMaxSide = 1280;

const _qualities = [80, 70, 60, 50, 40];
const _shrinkFactor = 0.8;

/// Levée quand les octets fournis ne sont pas une image lisible.
class ReceiptPhotoException implements Exception {
  const ReceiptPhotoException([this.messageFr = 'Cette image est illisible.']);

  final String messageFr;

  @override
  String toString() => 'ReceiptPhotoException: $messageFr';
}

/// Réduit une photo en JPEG d'au plus [maxImageBytes] octets, côté le plus long
/// limité à [receiptPhotoMaxSide] pixels. N'agrandit jamais l'image et applique
/// l'orientation EXIF. Si aucune qualité ne suffit, l'image est réduite encore
/// plutôt que refusée : le résultat respecte toujours la limite.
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

  // Borné : à chaque tour le côté diminue d'au moins 1 pixel ; à 1 pixel le
  // JPEG pèse quelques centaines d'octets.
  while (true) {
    final candidate = _fit(source, longest);
    // La qualité la plus basse d'abord : si elle ne passe pas, inutile
    // d'essayer les autres à cette taille.
    final lowest = img.encodeJpg(candidate, quality: _qualities.last);
    if (lowest.length <= maxImageBytes) {
      for (final quality in _qualities) {
        final out = quality == _qualities.last
            ? lowest
            : img.encodeJpg(candidate, quality: quality);
        if (out.length <= maxImageBytes) return Uint8List.fromList(out);
      }
    }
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
