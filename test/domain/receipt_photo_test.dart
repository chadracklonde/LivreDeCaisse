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

void main() {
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
