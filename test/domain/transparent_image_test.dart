import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/transparent_image.dart';

typedef _Rgb = (int, int, int);

/// Image PNG d'une ligne, un pixel par couleur.
Uint8List _row(List<_Rgb> colors) {
  final image = img.Image(width: colors.length, height: 1);
  for (final (x, c) in colors.indexed) {
    image.setPixelRgb(x, 0, c.$1, c.$2, c.$3);
  }
  return img.encodePng(image);
}

img.Image _clean(Uint8List bytes) =>
    img.decodePng(removeWhiteBackground(bytes)!)!;

/// Teinte d'un canal une fois l'image posée sur du papier blanc.
double _onWhite(num c, num a) => 255 - (255 - c) * a / 255;

/// Photo inventée : papier presque blanc et bruité, un trait rouge épais.
img.Image _photo(int width, int height) {
  final random = Random(1);
  final image = img.Image(width: width, height: height);
  for (final p in image) {
    if ((p.y - height ~/ 2).abs() < height ~/ 20) {
      p.setRgb(200, 20, 30);
    } else {
      final v = 246 + random.nextInt(10);
      p.setRgb(v, v, v);
    }
  }
  return image;
}

void main() {
  test('blanc et presque blanc effacés, encre gardée telle quelle', () {
    final out = _clean(
      _row([
        (255, 255, 255),
        (250, 250, 250),
        (245, 245, 245),
        (0, 0, 0),
        (200, 20, 30),
        (180, 180, 180),
      ]),
    );
    expect([for (final p in out) p.a], [0, 0, 0, 255, 255, 255]);
    final red = out.getPixel(4, 0);
    expect((red.r, red.g, red.b), (200, 20, 30));
    final grey = out.getPixel(5, 0);
    expect((grey.r, grey.g, grey.b), (180, 180, 180));
  });

  test('gris clair : à demi transparent, même teinte sur du blanc', () {
    final p = _clean(_row([(230, 230, 230)])).getPixel(0, 0);
    expect(p.a, inInclusiveRange(1, 254));
    expect(p.r, lessThan(230));
    for (final c in [p.r, p.g, p.b]) {
      expect(_onWhite(c, p.a), closeTo(230, 2));
    }
  });

  test('bord rosé du cachet : la teinte reste rose', () {
    final p = _clean(_row([(240, 200, 205)])).getPixel(0, 0);
    expect(p.a, inInclusiveRange(1, 254));
    expect(_onWhite(p.r, p.a), closeTo(240, 2));
    expect(_onWhite(p.g, p.a), closeTo(200, 2));
    expect(_onWhite(p.b, p.a), closeTo(205, 2));
  });

  test('tout près du blanc : la couleur reste dans les bornes', () {
    final p = _clean(_row([(244, 244, 244)])).getPixel(0, 0);
    expect(p.a, greaterThan(0));
    expect(p.r, 0);
  });

  group('déjà transparente', () {
    img.Image withAlpha(int alpha) =>
        img.Image(width: 3, height: 1, numChannels: 4)
          ..clear(img.ColorRgba8(255, 255, 255, 255))
          ..setPixelRgba(1, 0, 10, 10, 10, alpha);

    test('un seul pixel sous 250 suffit', () {
      expect(removeWhiteBackground(img.encodePng(withAlpha(249))), isNull);
    });

    test('un canal alpha opaque ne compte pas', () {
      final out = _clean(img.encodePng(withAlpha(250)));
      expect([for (final p in out) p.a], [0, 255, 0]);
    });

    test('notre propre résultat n\'est pas traité deux fois', () {
      final once = removeWhiteBackground(_row([(255, 255, 255), (0, 0, 0)]))!;
      expect(removeWhiteBackground(once), isNull);
    });

    test('gris avec transparence', () {
      final image = img.Image(width: 2, height: 1, numChannels: 2);
      image.getPixel(0, 0)
        ..r = 0
        ..g = 255;
      image.getPixel(1, 0)
        ..r = 255
        ..g = 0;
      expect(removeWhiteBackground(img.encodePng(image)), isNull);
    });
  });

  test('numérisation en niveaux de gris, sur 8 et 16 bits', () {
    for (final format in [img.Format.uint8, img.Format.uint16]) {
      final image = img.Image(
        width: 2,
        height: 1,
        numChannels: 1,
        format: format,
      );
      image.getPixel(0, 0).r = image.maxChannelValue;
      image.getPixel(1, 0).r = 0;
      final out = _clean(img.encodePng(image));
      expect([for (final p in out) p.a], [0, 255], reason: '$format');
      final ink = out.getPixel(1, 0);
      expect((ink.r, ink.g, ink.b), (0, 0, 0), reason: '$format');
    }
  });

  test('image à palette', () {
    final image = img.Image(width: 2, height: 1, withPalette: true)
      ..palette!.setRgb(0, 255, 255, 255)
      ..palette!.setRgb(1, 200, 20, 30);
    image.getPixel(0, 0).index = 0;
    image.getPixel(1, 0).index = 1;
    final out = _clean(img.encodePng(image));
    expect([for (final p in out) p.a], [0, 255]);
    expect(out.getPixel(1, 0).r, 200);
  });

  test('photo de 4 000 px : 1 200 px et 250 Ko au plus', () {
    final bytes = img.encodeJpg(_photo(4000, 1000), quality: 90);
    final out = removeWhiteBackground(bytes)!;
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    final image = img.decodePng(out)!;
    expect((image.width, image.height), (1200, 300));
    expect(image.getPixel(600, 10).a, 0);
    expect(image.getPixel(600, 150).a, 255);
  });

  test('photo prise de côté : remise droite', () {
    final image = _photo(60, 20)..exif.imageIfd.orientation = 6;
    final out = _clean(img.encodeJpg(image));
    expect((out.width, out.height), (20, 60));
  });

  test('image chargée : réduite encore, sinon refusée', () {
    img.Image noise(int side) {
      final random = Random(2);
      final image = img.Image(width: side, height: side);
      for (final p in image) {
        p.setRgb(random.nextInt(180), random.nextInt(180), random.nextInt(180));
      }
      return image;
    }

    // Un petit bruit tient sous la borne : gardé sans réduction.
    final small = removeWhiteBackground(img.encodePng(noise(240)))!;
    expect(img.decodePng(small)!.width, 240);
    // Du bruit reste trop lourd même à la plus petite taille lisible.
    expect(removeWhiteBackground(img.encodePng(noise(1200))), isNull);

    // Un dessin chargé ne tient qu'après une réduction.
    final lines = img.Image(width: 1200, height: 1200)
      ..clear(img.ColorRgb8(255, 255, 255));
    final random = Random(3);
    for (final p in lines) {
      if (p.x < 200) {
        p.setRgb(random.nextInt(180), random.nextInt(180), random.nextInt(180));
      }
    }
    final out = removeWhiteBackground(img.encodePng(lines))!;
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    expect(
      img.decodePng(out)!.width,
      inInclusiveRange(transparentMinSide, transparentMaxSide - 1),
    );
  });

  test('octets invalides : null', () {
    expect(removeWhiteBackground(Uint8List(0)), isNull);
    expect(removeWhiteBackground(Uint8List.fromList([1, 2, 3])), isNull);
    final cut = _row([(255, 255, 255), (0, 0, 0)]);
    expect(removeWhiteBackground(cut.sublist(0, 40)), isNull);
  });

  test('réduire une image transparente ne pâlit pas ses traits', () {
    final image = img.Image(width: 4, height: 2, numChannels: 4)
      ..clear(img.ColorRgba8(255, 255, 255, 0));
    for (var y = 0; y < 2; y++) {
      image.setPixelRgba(0, y, 0, 0, 0, 255);
      image.setPixelRgba(2, y, 200, 20, 30, 255);
    }
    final out = shrinkImage(image, 2);
    expect((out.width, out.height), (2, 1));
    final black = out.getPixel(0, 0);
    expect(_onWhite(black.r, black.a), closeTo(127.5, 2));
    final red = out.getPixel(1, 0);
    expect(_onWhite(red.r, red.a), closeTo(227.5, 2));
    expect(_onWhite(red.g, red.a), closeTo(137.5, 2));
    // L'image reçue n'est pas modifiée.
    expect(image.getPixel(2, 0).r, 200);
  });
}
