import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/receipt_photo.dart';

/// Image RGB bruitée (déterministe, rapide à produire).
Uint8List noisyPng(int width, int height) {
  final data = Uint8List(width * height * 3);
  var s = 12345;
  for (var i = 0; i < data.length; i++) {
    s = (s * 1103515245 + 12345) & 0x7fffffff;
    data[i] = (s >> 16) & 0xff;
  }
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: data.buffer,
    numChannels: 3,
  );
  return Uint8List.fromList(img.encodeBmp(image));
}

Uint8List flatPng(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(240, 240, 240));
  return Uint8List.fromList(img.encodePng(image));
}

/// Photo de pièce : dégradés doux, bandes de « texte » et un léger grain, comme
/// un capteur de téléphone.
Uint8List photoLike(int width, int height, {int grain = 8}) {
  final image = img.Image(width: width, height: height);
  var s = 777;
  for (final p in image) {
    s = (s * 1103515245 + 12345) & 0x7fffffff;
    final noise = ((s >> 16) % grain) - grain ~/ 2;
    final stripe = (p.y ~/ 40) % 3 == 0 && (p.x ~/ 6) % 2 == 0 ? -70 : 0;
    final base = 190 + (p.x * 40 ~/ width) - (p.y * 30 ~/ height);
    final v = (base + stripe + noise).clamp(0, 255);
    p
      ..r = v
      ..g = v - 6 < 0 ? 0 : v - 6
      ..b = v - 14 < 0 ? 0 : v - 14;
  }
  return Uint8List.fromList(img.encodePng(image));
}

int longestSide(img.Image i) => i.width > i.height ? i.width : i.height;

void main() {
  test('une grande photo vise environ 100 Ko et reste lisible', () {
    final out = compressReceiptPhoto(photoLike(3000, 2000));
    expect(receiptPhotoTargetBytes, 100000);
    expect(out.length, lessThanOrEqualTo(receiptPhotoTargetBytes));
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    final decoded = img.decodeJpg(out)!;
    expect(longestSide(decoded), greaterThanOrEqualTo(receiptPhotoMinSide));
    expect(longestSide(decoded), lessThanOrEqualTo(receiptPhotoMaxSide));
    // La plus haute qualité qui tient : la suivante dans l'échelle ferait
    // dépasser l'objectif, donc on ne s'est pas contenté de moins.
    final better = img.encodeJpg(decoded, quality: 90);
    expect(better.length, greaterThan(out.length));
  });

  test('la borne dure ne bouge pas', () {
    expect(maxImageBytes, 256000);
    expect(receiptPhotoMinSide, 1000);
  });

  test('une photo trop riche garde ses dimensions minimales sous 256 Ko', () {
    // Du bruit coûte cher : l'objectif de 100 Ko est dépassé, la borne dure
    // tient, et l'image n'est pas réduite sous 1 000 px tant qu'elle passe.
    final out = compressReceiptPhoto(photoLike(3000, 2000, grain: 250));
    expect(out.length, greaterThan(receiptPhotoTargetBytes));
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    expect(
      longestSide(img.decodeJpg(out)!),
      greaterThanOrEqualTo(receiptPhotoMinSide),
    );
  });

  test('une grande photo bruitée est réduite sous la limite', () {
    final out = compressReceiptPhoto(noisyPng(4000, 3000));
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    final decoded = img.decodeJpg(out)!;
    expect(
      decoded.width > decoded.height ? decoded.width : decoded.height,
      lessThanOrEqualTo(1280),
    );
  });

  test('une petite image garde ses dimensions', () {
    final out = compressReceiptPhoto(noisyPng(100, 80));
    final decoded = img.decodeJpg(out)!;
    expect(decoded.width, 100);
    expect(decoded.height, 80);
  });

  test('une image petite et légère n\'est pas agrandie', () {
    final out = compressReceiptPhoto(flatPng(300, 200));
    final decoded = img.decodeJpg(out)!;
    expect(decoded.width, 300);
    expect(decoded.height, 200);
  });

  test('des octets illisibles ou vides lèvent ReceiptPhotoException', () {
    expect(
      () => compressReceiptPhoto(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<ReceiptPhotoException>()),
    );
    expect(
      () => compressReceiptPhoto(Uint8List(0)),
      throwsA(
        isA<ReceiptPhotoException>().having(
          (e) => e.messageFr,
          'messageFr',
          'Cette image est illisible.',
        ),
      ),
    );
  });

  test('du bruit pur 1280 x 1280 est réduit davantage plutôt que refusé', () {
    final out = compressReceiptPhoto(noisyPng(1280, 1280));
    expect(out.length, lessThanOrEqualTo(maxImageBytes));
    final decoded = img.decodeJpg(out)!;
    expect(decoded.width, lessThan(1280));
  });
}
