import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/organization_repository.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/organization.dart';
import '../domain/payment.dart';
import 'invoice_pdf.dart';
import 'qr_box.dart';
import 'quote_pdf.dart';

/// Le cachet et les signatures ne sont jamais embarqués dans la version web :
/// elle ne les lit pas et ne les dessine pas (les noms et fonctions restent).
bool shouldEmbedSeals({required bool isWeb}) => !isWeb;

/// [shouldEmbedSeals] pour la plateforme courante.
bool get embedSealsByDefault => shouldEmbedSeals(isWeb: kIsWeb);

/// Profil à lire pour fabriquer un PDF : sur le web, ni le cachet ni les
/// signatures ne sont lus. [isWeb] sert aux tests.
Stream<Branding> watchBrandingForPdf(
  OrganizationRepository organizations,
  String workspaceId, {
  bool isWeb = kIsWeb,
}) => organizations.watchBranding(
  workspaceId,
  includeSeals: shouldEmbedSeals(isWeb: isWeb),
);

/// Comme [watchBrandingForPdf], avec la provenance de la lecture.
Stream<Loaded<Branding>> watchBrandingLoadedForPdf(
  OrganizationRepository organizations,
  String workspaceId, {
  bool isWeb = kIsWeb,
}) => organizations.watchBrandingLoaded(
  workspaceId,
  includeSeals: shouldEmbedSeals(isWeb: isWeb),
);

/// Fabrique le PDF du document : une facture ou une facture pro forma par
/// [buildInvoicePdf], un devis par [buildQuotePdf]. [embedSeals] vaut
/// [embedSealsByDefault] si on ne le donne pas. [payments] et
/// [paymentsOmitted] ne servent qu'à une facture. [qr] : état du code de la page
/// publique ; sans le donner, le PDF sort sans code.
Future<Uint8List> buildDocumentPdf({
  required Document doc,
  required Organization org,
  required Branding branding,
  required DocSettings settings,
  bool draft = false,
  bool? embedSeals,
  List<Payment> payments = const [],
  bool paymentsOmitted = false,
  QrState qr = QrState.unconfirmed,
}) {
  final seals = embedSeals ?? embedSealsByDefault;
  return switch (doc.type) {
    DocType.quote => buildQuotePdf(
      doc: doc,
      org: org,
      branding: branding,
      settings: settings,
      draft: draft,
      embedSeals: seals,
      qr: qr,
    ),
    DocType.invoice || DocType.proforma => buildInvoicePdf(
      doc: doc,
      payments: payments,
      paymentsOmitted: paymentsOmitted,
      org: org,
      branding: branding,
      settings: settings,
      draft: draft,
      embedSeals: seals,
      qr: qr,
    ),
  };
}

/// Le partage, l'impression ou l'enregistrement a échoué ; le message est
/// prêt à être affiché.
class PdfActionException extends OperationException {
  const PdfActionException(super.messageFr);
}

/// Ce que l'appareil sait faire d'un PDF. `printing` est le seul chemin
/// (partager, imprimer) ; l'enregistrement passe par `file_picker`, déjà
/// utilisé pour les images.
abstract class PdfPlatform {
  Future<void> share(Uint8List bytes, String fileName);
  Future<void> print(Uint8List bytes, String fileName);

  /// `false` si l'utilisateur renonce dans la fenêtre d'enregistrement.
  Future<bool> save(Uint8List bytes, String fileName);
}

class PrintingPdfPlatform implements PdfPlatform {
  const PrintingPdfPlatform();

  @override
  Future<void> share(Uint8List bytes, String fileName) =>
      Printing.sharePdf(bytes: bytes, filename: fileName);

  @override
  Future<void> print(Uint8List bytes, String fileName) => Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: fileName,
    format: PdfPageFormat.a4,
    dynamicLayout: false,
  );

  @override
  Future<bool> save(Uint8List bytes, String fileName) async {
    final saved = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: 'application/pdf',
      dialogTitle: 'Enregistrer le PDF',
    );
    return saved != null;
  }
}

/// Point d'injection : les tests y mettent un faux.
PdfPlatform pdfPlatform = const PrintingPdfPlatform();

Future<T> _guard<T>(String failure, Future<T> Function() action) async {
  try {
    return await action();
  } on PdfActionException {
    rethrow;
  } on Object {
    throw PdfActionException(failure);
  }
}

/// Ouvre le partage de l'appareil (ou télécharge le fichier sur le web). Comme
/// les deux suivantes, sert aussi aux reçus.
Future<void> shareDocumentPdf(
  Uint8List bytes,
  String fileName, {
  PdfPlatform? platform,
}) => _guard(
  'Le PDF n’a pas pu être partagé. Réessayez.',
  () => (platform ?? pdfPlatform).share(bytes, fileName),
);

/// Ouvre la fenêtre d'impression.
Future<void> printDocumentPdf(
  Uint8List bytes,
  String fileName, {
  PdfPlatform? platform,
}) => _guard(
  'Le PDF n’a pas pu être envoyé à l’impression. Réessayez.',
  () => (platform ?? pdfPlatform).print(bytes, fileName),
);

/// Enregistre le PDF là où l'utilisateur le choisit. Rend `false` s'il
/// renonce.
Future<bool> saveDocumentPdf(
  Uint8List bytes,
  String fileName, {
  PdfPlatform? platform,
}) => _guard(
  'Le PDF n’a pas pu être enregistré. Réessayez.',
  () => (platform ?? pdfPlatform).save(bytes, fileName),
);
