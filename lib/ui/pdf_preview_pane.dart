import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../domain/document.dart';

/// Délai minimal entre deux reconstructions de l'aperçu.
const previewInterval = Duration(milliseconds: 600);

/// Affiche le PDF produit par [build] ; les tests y mettent un faux.
typedef PdfViewBuilder = Widget Function(
  BuildContext context,
  Future<Uint8List> Function(PdfPageFormat format) build,
);

/// L'affichage du paquet `printing` : pages seules, sans barre d'actions (le
/// partage, l'impression et l'enregistrement viennent du document enregistré).
///
/// Sur le web, `printing` charge lui-même pdf.js à la première utilisation,
/// depuis ce site (`web/pdfjs/`, adresse donnée par `web/demarrage.js`). Sans
/// réseau, ou sans pdf.js, la bande d'erreur ci-dessous remplace l'aperçu ; la
/// saisie et les totaux restent à l'écran.
Widget printingViewBuilder(
  BuildContext context,
  Future<Uint8List> Function(PdfPageFormat format) build,
) => PdfPreview(
  build: build,
  allowPrinting: false,
  allowSharing: false,
  canChangePageFormat: false,
  canChangeOrientation: false,
  canDebug: false,
  useActions: false,
  initialPageFormat: PdfPageFormat.a4,
  dynamicLayout: false,
  onError: (context, error) => const _PreviewUnavailable(),
);

class _PreviewUnavailable extends StatelessWidget {
  const _PreviewUnavailable();

  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(16),
      child: Text(
        "L'aperçu n'est pas disponible pour le moment. Les montants "
        'ci-contre restent exacts.',
        key: Key('preview-unavailable'),
        textAlign: TextAlign.center,
      ),
    ),
  );
}

/// Aperçu en direct du PDF d'un document en cours de saisie.
///
/// Le document change à chaque frappe, mais le PDF n'est reconstruit qu'au
/// plus une fois par [interval] : la première frappe arme un minuteur, les
/// suivantes n'en arment pas d'autre, et à l'échéance le dernier état est
/// montré. Rien n'est reconstruit tant que le document ne change pas.
class PdfPreviewPane extends StatefulWidget {
  const PdfPreviewPane({
    required this.document,
    required this.buildPdf,
    this.interval = previewInterval,
    this.viewBuilder = printingViewBuilder,
    super.key,
  });

  final Document document;

  /// Fabrique le PDF (brouillon) de [document].
  final Future<Uint8List> Function(Document document) buildPdf;
  final Duration interval;
  final PdfViewBuilder viewBuilder;

  @override
  State<PdfPreviewPane> createState() => _PdfPreviewPaneState();
}

class _PdfPreviewPaneState extends State<PdfPreviewPane> {
  late Document _shown = widget.document;
  late String _shownSignature = _signature(widget.document);
  late Future<Uint8List> Function(PdfPageFormat) _build = _builderFor(_shown);
  Timer? _timer;

  static String _signature(Document d) => jsonEncode(d.toMap());

  Future<Uint8List> Function(PdfPageFormat) _builderFor(Document d) =>
      (format) => widget.buildPdf(d);

  @override
  void didUpdateWidget(PdfPreviewPane old) {
    super.didUpdateWidget(old);
    if (_timer?.isActive ?? false) return;
    if (_signature(widget.document) == _shownSignature) return;
    _timer = Timer(widget.interval, () {
      if (!mounted) return;
      final latest = widget.document;
      final signature = _signature(latest);
      if (signature == _shownSignature) return;
      setState(() {
        _shown = latest;
        _shownSignature = signature;
        _build = _builderFor(latest);
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Aperçu du document au format PDF',
    container: true,
    child: widget.viewBuilder(context, _build),
  );
}
