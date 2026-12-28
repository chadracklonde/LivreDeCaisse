import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/loaded.dart';
import '../domain/verification.dart';
import 'fonts.dart';

/// Ce que le PDF fait du code QR.
enum QrState {
  /// Source et fiche publique confirmées : le code est dessiné.
  shown,

  /// Fiche retirée au public : le code ne mènerait à rien.
  withdrawn,

  /// La source ou sa fiche n'est pas connue du serveur.
  unconfirmed,
}

/// État du code d'un document ou d'un reçu. [sourceConfirmed] : le serveur
/// confirme la source. [verification] : dernière lecture de sa fiche ; absente,
/// illisible ou lue sur l'appareil seulement, elle ne confirme rien.
QrState qrStateOf({
  required bool sourceConfirmed,
  required Loaded<Verification?>? verification,
}) {
  final fiche = verification?.value;
  if (!sourceConfirmed || fiche == null || verification!.fromCache) {
    return QrState.unconfirmed;
  }
  return fiche.withdrawn ? QrState.withdrawn : QrState.shown;
}

/// Côté du code QR sur tous les papiers, sans sa marge blanche : 72 points,
/// soit 25,4 mm. En dessous de 25 mm, un téléphone ordinaire peine à le lire.
const qrSize = 72.0;

/// Marge blanche autour du code, pour un côté de [size] points. Un lecteur
/// demande quatre modules ; l'adresse de la fiche en donne au moins 33 par
/// côté.
double _blank(double size) => size * 4 / 33;

const _legendSize = 8.5;

/// Place prise par le code, sa marge blanche et sa légende.
({double width, double height}) qrBoxSize({double size = qrSize}) {
  final side = size + 2 * _blank(size);
  return (width: side, height: side + _legendSize * 1.2);
}

/// Code QR de la page publique de [id], en traits noirs sur blanc, et sa
/// légende dessous. [size] : côté du code seul, sans sa marge blanche ; [left]
/// et [top] : coin de l'ensemble (voir [qrBoxSize]). Le code ne contient que
/// l'adresse, jamais les données.
List<pw.Widget> buildQrBox(
  PdfFonts fonts,
  String id, {
  required double left,
  required double top,
  double size = qrSize,
  String legend = 'Vérifier ce document',
}) {
  final side = qrBoxSize(size: size).width;
  return [
    pw.Positioned(
      left: left,
      top: top,
      child: pw.BarcodeWidget(
        barcode: pw.Barcode.qrCode(
          errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium,
        ),
        data: verificationUrl(id),
        width: side,
        height: side,
        padding: pw.EdgeInsets.all(_blank(size)),
        backgroundColor: PdfColors.white,
        drawText: false,
      ),
    ),
    textCenter(legend, left + side / 2, top + side, fonts.regular, _legendSize),
  ];
}
