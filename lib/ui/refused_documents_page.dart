import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/document_outbox.dart';
import '../data/document_repository.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/organization_repository.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/document_ops.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show formatDay;
import '../domain/permission.dart';
import '../domain/quantity.dart';
import '../pdf/pdf_actions.dart';
import '../pdf/pdf_inputs.dart';
import 'document_form.dart';
import 'documents_page.dart' show documentTitle;
import 'operation_form.dart' show reportOperationFailure;
import 'pdf_export.dart';
import 'pdf_preview_pane.dart';
import 'team_page.dart' show PickDate;

const _msgPdfFailed = "Le PDF n'a pas pu être préparé. Réessayez.";
const _msgKept =
    "Ce document n'est pas sur le serveur. Cette copie reste sur cet appareil "
    "jusqu'à ce que vous la fermiez.";
const _msgKeptChange =
    "Cette modification n'est pas sur le serveur. Le document y est peut-être "
    'resté dans sa version précédente : cherchez-le dans la liste avant de le '
    "recopier. Cette copie reste sur cet appareil jusqu'à ce que vous la "
    'fermiez.';
const _msgKeptStatus =
    "Ce changement n'est pas sur le serveur. Si le document est dans la liste, "
    "refaites-y l'action. Cette copie reste sur cet appareil jusqu'à ce que "
    'vous la fermiez.';
const _msgWaiting =
    "Le serveur n'a pas encore répondu. Le document reste gardé sur cet "
    "appareil ; il n'est ni confirmé ni refusé. Ne le refaites pas.";
const _msgToVerify =
    "Le document a changé depuis sur le serveur, et rien ne dit si cette "
    'modification y est passée. Comparez avec le document de la liste, puis '
    'fermez cette copie.';
const _msgUnreadable =
    'La copie gardée sur cet appareil est illisible : son contenu ne peut pas '
    'être affiché.';
const _msgCopied =
    'Une copie a été enregistrée sous un nouveau numéro. Vous pouvez fermer ce '
    'document refusé.';
const _msgNoRight =
    'Vos droits actuels ne permettent pas de créer un document. Exportez le '
    'PDF pour le transmettre au Directeur ou au Chargé des finances.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

String _actionLabel(DocumentOutboxEntry e) => switch (e.action) {
  DocumentOutboxEntry.create => 'Création',
  DocumentOutboxEntry.update => 'Modification',
  DocumentOutboxEntry.cancel => 'Annulation',
  _ => 'Changement de statut',
};

String _sentLabel(DocumentOutboxEntry e) {
  final at = DateTime.fromMillisecondsSinceEpoch(e.firedAtMs);
  String two(int n) => n.toString().padLeft(2, '0');
  return 'Envoyé le ${two(at.day)}/${two(at.month)}/${at.year} à '
      '${two(at.hour)}:${two(at.minute)}'
      '${e.byName.isEmpty ? '' : ' par ${e.byName}'}';
}

String _title(DocumentOutboxEntry e) {
  final d = e.document;
  return d == null ? e.label : documentTitle(d);
}

String _date(int ms) => formatDay(dateFromMs(ms)!);

String _client(Document d) =>
    d.clientName.isEmpty ? 'Sans client' : d.clientName;

/// Bandeau de la coquille : « N documents ont été refusés », ou « N documents
/// en attente de confirmation » s'il ne reste que des écritures sans réponse
/// qu'aucun envoi en cours ne suit. Un appui ouvre la liste.
class RefusedDocumentsBanner extends StatelessWidget {
  const RefusedDocumentsBanner({
    required this.outbox,
    required this.uid,
    required this.workspaceId,
    required this.onOpen,
    super.key,
  });

  final DocumentOutbox outbox;
  final String uid, workspaceId;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: outbox,
    builder: (context, _) {
      final refused = outbox.refusedFor(uid, workspaceId: workspaceId).length;
      final stalled = outbox.stalledFor(uid, workspaceId: workspaceId).length;
      if (refused + stalled == 0) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      final (bg, fg) = refused > 0
          ? (colors.errorContainer, colors.onErrorContainer)
          : (colors.surfaceContainerHighest, colors.onSurfaceVariant);
      return Material(
        key: const Key('refused-documents-banner'),
        color: bg,
        child: Semantics(
          button: true,
          liveRegion: true,
          child: InkWell(
            onTap: onOpen,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      refused > 0 ? Icons.error_outline : Icons.schedule,
                      color: fg,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(switch ((refused, stalled)) {
                        (0, 1) => '1 document en attente de confirmation',
                        (0, final n) =>
                          '$n documents en attente de confirmation',
                        (1, _) => '1 document a été refusé',
                        (final n, _) => '$n documents ont été refusés',
                      }, style: TextStyle(color: fg)),
                    ),
                    Icon(Icons.chevron_right, color: fg),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Documents que le serveur a refusés, et ceux dont il n'a encore rien dit.
/// Chacun reste, complet, jusqu'à ce que son auteur le ferme.
class RefusedDocumentsPage extends StatelessWidget {
  const RefusedDocumentsPage({
    required this.outbox,
    required this.member,
    required this.workspaceId,
    required this.documents,
    required this.directory,
    required this.organizations,
    this.pickDate,
    this.previewBuilder,
    this.platform,
    this.now = DateTime.now,
    super.key,
  });

  final DocumentOutbox outbox;

  /// Seuls les documents de cette personne sont montrés. Ses droits peuvent
  /// changer pendant l'affichage.
  final ValueListenable<Member> member;
  final String workspaceId;
  final DocumentRepository documents;
  final DirectoryRepository directory;
  final OrganizationRepository organizations;
  final PickDate? pickDate;
  final PdfViewBuilder? previewBuilder;
  final PdfPlatform? platform;
  final DateTime Function() now;

  void _open(BuildContext context, DocumentOutboxEntry e) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RefusedDocumentPage(entry: e, page: this),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([outbox, member]),
    builder: (context, _) {
      final uid = member.value.uid;
      final refused = outbox.refusedFor(uid, workspaceId: workspaceId);
      final pending = outbox.pendingFor(uid, workspaceId: workspaceId);
      final text = Theme.of(context).textTheme;
      return Scaffold(
        appBar: AppBar(title: const Text('Documents refusés')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (refused.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Aucun document refusé',
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final e in refused) _card(context, e),
              if (pending.isNotEmpty) ...[
                const SizedBox(height: 16),
                Semantics(
                  header: true,
                  child: Text(
                    'En attente de confirmation',
                    style: text.titleMedium,
                  ),
                ),
                const SizedBox(height: 8),
                for (final e in pending) _card(context, e),
              ],
            ],
          ),
        ),
      );
    },
  );

  Widget _card(BuildContext context, DocumentOutboxEntry e) {
    final theme = Theme.of(context);
    final d = e.document;
    return Card(
      key: Key('refused-document-${e.docId}-${e.auditId}'),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: () => _open(context, e),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_title(e), style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      if (d != null) ...[
                        Text(_client(d)),
                        Text(
                          '${formatMoney(d.totalCents, d.currency)} — daté du '
                          '${_date(d.dateMs)}',
                        ),
                      ],
                      Text(_actionLabel(e), style: theme.textTheme.bodySmall),
                      const SizedBox(height: 4),
                      Text(
                        e.refusedReason ??
                            (e.toVerify ? _msgToVerify : _msgWaiting),
                        style: TextStyle(
                          color: e.refusedReason == null
                              ? null
                              : theme.colorScheme.error,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Un document de la file, en lecture seule : contenu, PDF « BROUILLON » (il
/// n'a jamais été enregistré), copie dans un nouveau document et fermeture.
class RefusedDocumentPage extends StatefulWidget {
  const RefusedDocumentPage({
    required this.entry,
    required this.page,
    super.key,
  });

  final DocumentOutboxEntry entry;

  /// La liste d'où l'on vient, pour ses dépôts et ses réglages.
  final RefusedDocumentsPage page;

  @override
  State<RefusedDocumentPage> createState() => _RefusedDocumentPageState();
}

class _RefusedDocumentPageState extends State<RefusedDocumentPage> {
  RefusedDocumentsPage get _page => widget.page;

  late DocumentOutboxEntry _entry = widget.entry;
  late final PdfInputsSource _source = PdfInputsSource(
    organizations: _page.organizations,
    directory: _page.directory,
    workspaceId: _page.workspaceId,
  );
  bool _pdfBusy = false, _copied = false, _gone = false, _closing = false;

  @override
  void initState() {
    super.initState();
    _page.outbox.addListener(_refresh);
    _page.member.addListener(_redraw);
    _source
      ..addListener(_redraw)
      ..start();
  }

  @override
  void dispose() {
    _page.outbox.removeListener(_refresh);
    _page.member.removeListener(_redraw);
    _source
      ..removeListener(_redraw)
      ..dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// Une attente peut être confirmée ou refusée pendant l'affichage.
  void _refresh() {
    if (!mounted || _closing) return;
    final uid = _entry.byUid, ws = _page.workspaceId;
    DocumentOutboxEntry? now;
    for (final e in [
      ..._page.outbox.refusedFor(uid, workspaceId: ws),
      ..._page.outbox.pendingFor(uid, workspaceId: ws),
    ]) {
      if (e.docId == _entry.docId && e.auditId == _entry.auditId) now = e;
    }
    setState(() {
      _gone = now == null;
      if (now != null) _entry = now;
    });
  }

  // ----------------------------------------------------------------- PDF

  /// Toujours « BROUILLON », même pour une annulation refusée : le document
  /// n'est pas annulé.
  Future<Uint8List> _build(Document d, PdfInputs inputs) => buildDocumentPdf(
    doc: d.status == DocStatus.cancelled
        ? d.copyWith(status: d.type.statuses.first)
        : d,
    org: inputs.org,
    branding: inputs.branding,
    settings: inputs.settings,
    draft: true,
  );

  Future<void> _pdf(
    Document d,
    Future<Object?> Function(Uint8List bytes, String fileName) act,
  ) async {
    if (_pdfBusy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _pdfBusy = true);
    try {
      final inputs = await pdfInputsForExport(context, _source);
      if (inputs == null) return;
      await act(await _build(d, inputs), pdfFileName(d));
    } on Object catch (e) {
      reportOperationFailure(
        Future<void>.error(
          DocumentException(
            e is OperationException ? e.messageFr : _msgPdfFailed,
          ),
        ),
        messenger,
        label: documentTitle(d),
        done: 'fait',
      );
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  // ------------------------------------------------------------- Actions

  /// Le contenu entier, date et acompte compris : c'est le même document que
  /// l'on refait. Seul le numéro est à reprendre, l'ancien a pu être attribué
  /// depuis : le formulaire en propose un et le contrôle à l'enregistrement.
  Future<void> _copy(Document d) async {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final id = await showDocumentForm(
      context,
      type: d.type,
      template: duplicateOf(
        d,
        number: '',
        dateMs: d.dateMs,
      ).copyWith(depositCents: d.depositCents, sourceDocId: d.sourceDocId),
      me: _page.member.value,
      workspaceId: _page.workspaceId,
      documents: _page.documents,
      directory: _page.directory,
      organizations: _page.organizations,
      pickDate: _page.pickDate,
      previewBuilder: _page.previewBuilder,
      now: _page.now,
    );
    if (id != null && mounted) setState(() => _copied = true);
  }

  Future<void> _close() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Fermer ce document ?'),
        content: Text(
          'La copie de « ${_title(_entry)} » gardée sur cet appareil sera '
          'effacée définitivement. Exportez le PDF ou recopiez le document '
          "d'abord si vous en avez encore besoin.",
        ),
        actions: [
          TextButton(
            key: const Key('refused-close-no'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Garder'),
          ),
          FilledButton(
            key: const Key('refused-close-yes'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Fermer et effacer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final navigator = Navigator.of(context);
    _closing = true;
    await _page.outbox.dismiss(_entry.docId, auditId: _entry.auditId);
    if (mounted) navigator.pop();
  }

  // ------------------------------------------------------------------ Écran

  @override
  Widget build(BuildContext context) {
    final d = _entry.document;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _title(_entry),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final info = _info(context, d);
            if (d == null) {
              return ListView(
                padding: const EdgeInsets.all(16),
                children: info,
              );
            }
            final preview = PdfPreviewPane(
              key: ValueKey(_source.version),
              document: d,
              buildPdf: (d) async => _build(d, await _source.current()),
              viewBuilder: _page.previewBuilder ?? printingViewBuilder,
            );
            if (constraints.maxWidth >= previewBesideWidth) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: info,
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    flex: 2,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: preview,
                    ),
                  ),
                ],
              );
            }
            final height = math.max(
              420.0,
              math.min(720.0, constraints.maxHeight * 0.9),
            );
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ...info,
                const SizedBox(height: 16),
                SizedBox(height: height, child: preview),
              ],
            );
          },
        ),
      ),
    );
  }

  List<Widget> _info(BuildContext context, Document? d) {
    final e = _entry;
    final theme = Theme.of(context);
    final reason = e.refusedReason;
    final closable = !_gone && (reason != null || e.toVerify);
    // Refaire un simple changement de statut par une copie créerait un second
    // document : seul un contenu perdu se recopie.
    final hasContent =
        e.action == DocumentOutboxEntry.create ||
        e.action == DocumentOutboxEntry.update;
    final copyable = closable && d != null && hasContent;
    final allowed = _page.member.value.can(
      Permission.manageDocuments,
      _page.now(),
    );

    Widget fact(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(value, style: theme.textTheme.bodyLarge),
        ],
      ),
    );

    Widget note(String key, String text, {bool warning = false}) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: warning
              ? theme.colorScheme.errorContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            text,
            key: Key(key),
            style: TextStyle(
              color: warning
                  ? theme.colorScheme.onErrorContainer
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );

    Widget lineRow(DocLine l) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        '${formatQuantity(l.qtyHundredths, l.unit)} × ${l.designation} — '
        '${formatMoney(l.totalCents, d!.currency)}',
      ),
    );

    Widget pdfButton(
      String key,
      IconData icon,
      String label,
      Future<Object?> Function(Uint8List bytes, String fileName) act,
    ) => OutlinedButton.icon(
      key: Key(key),
      style: _minButton,
      icon: Icon(icon),
      label: Text(label),
      onPressed: _pdfBusy ? null : () => unawaited(_pdf(d!, act)),
    );

    return [
      Text(_title(e), style: theme.textTheme.headlineSmall),
      const SizedBox(height: 4),
      Text('${_actionLabel(e)}. ${_sentLabel(e)}.'),
      const SizedBox(height: 12),
      if (_gone)
        note('refused-gone', 'Le serveur a confirmé ce document.')
      else if (reason != null) ...[
        note('refused-reason', reason, warning: true),
        note('refused-kept', switch (e.action) {
          DocumentOutboxEntry.create => _msgKept,
          DocumentOutboxEntry.update => _msgKeptChange,
          _ => _msgKeptStatus,
        }),
      ] else
        note('refused-waiting', e.toVerify ? _msgToVerify : _msgWaiting),
      if (_copied) note('refused-copied', _msgCopied),
      if (d == null)
        note('refused-unreadable', _msgUnreadable, warning: true)
      else ...[
        fact('Client', _client(d)),
        fact('Date', _date(d.dateMs)),
        if (d.validUntilMs case final until?)
          fact("Valable jusqu'au", _date(until)),
        fact('Statut', d.status.labelFor(d.type)),
        fact('Total', formatMoney(d.totalCents, d.currency)),
        if (d.depositCents > 0)
          fact('Acompte versé', formatMoney(d.depositCents, d.currency)),
        Semantics(
          header: true,
          child: Text('Contenu', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 8),
        if (d.type == DocType.quote)
          for (final s in d.sections) ...[
            if (s.name.trim().isNotEmpty)
              Text(s.name, style: theme.textTheme.titleSmall),
            for (final l in s.items) lineRow(l),
          ]
        else
          for (final l in allLines(d)) lineRow(l),
      ],
      const SizedBox(height: 8),
      if (copyable && !allowed) note('refused-no-right', _msgNoRight),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (copyable && allowed)
            FilledButton.icon(
              key: const Key('refused-copy'),
              style: _minButton,
              icon: const Icon(Icons.copy),
              label: const Text('Copier dans un nouveau document'),
              onPressed: () => unawaited(_copy(d)),
            ),
          if (closable)
            OutlinedButton.icon(
              key: const Key('refused-close'),
              style: _minButton,
              icon: const Icon(Icons.close),
              label: const Text('Fermer'),
              onPressed: () => unawaited(_close()),
            ),
        ],
      ),
      if (d != null) ...[
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text('PDF', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 4),
        const Text(
          'Il porte la mention « BROUILLON » : ce document n\'est pas '
          'enregistré.',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            pdfButton(
              'refused-share',
              Icons.share,
              'Partager',
              (b, n) => shareDocumentPdf(b, n, platform: _page.platform),
            ),
            pdfButton(
              'refused-print',
              Icons.print,
              'Imprimer',
              (b, n) => printDocumentPdf(b, n, platform: _page.platform),
            ),
            pdfButton(
              'refused-save',
              Icons.save_alt,
              'Enregistrer le PDF',
              (b, n) => saveDocumentPdf(b, n, platform: _page.platform),
            ),
          ],
        ),
      ],
    ];
  }
}
