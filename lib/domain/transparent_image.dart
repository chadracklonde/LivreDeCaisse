import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'organization.dart';

/// Côté le plus long d'un cachet ou d'une signature traités, en pixels.
const transparentMaxSide = 1200;

/// En dessous de ce côté, un cachet s'imprime flou : l'image est refusée
/// plutôt que réduite encore.
const transparentMinSide = 600;

const _shrinkFactor = 0.8;

/// Plus petit canal à partir duquel un pixel est du papier, et jusqu'auquel il
/// est de l'encre. Entre les deux, il est à demi transparent.
const _paper = 245, _ink = 180;

/// En dessous de cette opacité, un pixel montre que l'image a déjà un fond
/// transparent.
const _opaque = 250;

/// Rend transparent le fond blanc d'un cachet ou d'une signature : image PNG
/// d'au plus [transparentMaxSide] pixels et [maxImageBytes] octets. `null` si
/// l'image est illisible, déjà transparente, ou trop lourde même réduite à
/// [transparentMinSide].
///
/// Fonction synchrone et pure Dart, à exécuter dans `compute`.
Uint8List? removeWhiteBackground(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    // Gris, palette et 16 bits ramenés à quatre canaux de 8 bits.
    final source = img
        .bakeOrientation(decoded)
        .convert(format: img.Format.uint8, numChannels: 4, noAnimation: true);
    if (source.any((p) => p.a < _opaque)) return null;

    var side = math.min(
      math.max(source.width, source.height),
      transparentMaxSide,
    );
    while (true) {
      final image = shrinkImage(source, side);
      image.forEach(_clear);
      final out = img.encodePng(image);
      if (out.length <= maxImageBytes) return out;
      if (side <= transparentMinSide) return null;
      side = math.max((side * _shrinkFactor).floor(), transparentMinSide);
    }
  } on Object {
    // Un fichier abîmé peut faire échouer le décodeur de bien des façons.
    return null;
  }
}

/// Efface le blanc d'un pixel. À demi transparent, sa couleur est assombrie
/// pour redonner la même teinte sur du papier blanc.
void _clear(img.Pixel p) {
  final m = math.min(p.r, math.min(p.g, p.b));
  if (m >= _paper) {
    p.setRgba(255, 255, 255, 0);
    return;
  }
  if (m <= _ink) {
    p.a = 255;
    return;
  }
  final alpha = ((_paper - m) * 255 / (_paper - _ink)).round();
  num dark(num c) => math.max(0, (255 - (255 - c) * 255 / alpha).round());
  p.setRgba(dark(p.r), dark(p.g), dark(p.b), alpha);
}

/// Copie de [source] dont le plus grand côté ne dépasse pas [maxSide]. Chaque
/// couleur compte selon son opacité : sans cela, le blanc invisible du fond
/// pâlirait les traits fins.
img.Image shrinkImage(img.Image source, int maxSide) {
  final wide = source.width >= source.height;
  if (math.max(source.width, source.height) <= maxSide) return source.clone();
  img.Image resize(img.Image image) => img.copyResize(
    image,
    width: wide ? maxSide : null,
    height: wide ? null : maxSide,
    interpolation: img.Interpolation.average,
  );
  if (!source.hasAlpha) return resize(source);

  final weighted = source.convert(
    format: img.Format.uint8,
    numChannels: 4,
    noAnimation: true,
  );
  for (final p in weighted) {
    if (p.a < 255) {
      p.setRgb(p.r * p.a / 255, p.g * p.a / 255, p.b * p.a / 255);
    }
  }
  final out = resize(weighted);
  for (final p in out) {
    if (p.a > 0 && p.a < 255) {
      num plain(num c) => math.min(255, (c * 255 / p.a).round());
      p.setRgb(plain(p.r), plain(p.g), plain(p.b));
    }
  }
  return out;
}
