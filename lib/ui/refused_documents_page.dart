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
const _msgKept = "Ce document n'est pas sur le serveur.";
const _msgKeptChange =
    "Cette modification n'est pas sur le serveur. Le document y est peut-être "
    'resté dans sa version précédente : cherchez-le dans la liste avant de le '
    'recopier.';
const _msgKeptStatus =
    "Ce changement n'est pas sur le serveur. Si le document est dans la liste, "
    "refaites-y l'action.";
const _msgStays =
    "Cette copie reste sur cet appareil jusqu'à ce que vous la fermiez.";
const _msgStaysWaiting =
    "Cette copie reste sur cet appareil jusqu'à la réponse du serveur.";
const _msgNotKept =
    "Cette copie n'est pas gardée sur l'appareil : exportez le PDF avant de "
    "fermer l'application.";
const _msgWaiting =
    "Le serveur n'a pas encore répondu : le document n'est ni confirmé ni "
    'refusé. Ne le refaites pas.';
const _msgToVerify =
    'Le document a changé depuis sur le serveur, ou il ne vous est plus '
    'accessible : rien ne dit si cette écriture y est passée. Comparez avec le '
    'document de la liste, si vous la voyez, puis fermez cette copie.';
const _msgToVerifyNoBook =
    'Aucun livre ne vous est attribué : vous ne pouvez plus consulter le '
    'document sur le serveur, et rien ne dit si cette écriture y est passée. '
    'Exportez le PDF ou demandez au Directeur avant de fermer cette copie.';
const _msgUnreadable =
    'La copie gardée sur cet appareil est illisible : son contenu ne peut pas '
    'être affiché.';
const _msgDamaged =
    'La copie de ce document est abîmée, ou écrite par une autre version de '
    "l'application. Elle reste telle quelle sur cet appareil. Cherchez le "
    'document dans la liste, et ne la fermez que si vous n\'en avez plus '
    'besoin.';
const _msgCopyQueued =
    "Une copie est en file d'envoi sous un nouveau numéro. Attendez qu'elle "
    'soit enregistrée avant de fermer ce document refusé.';
const _msgCopied =
    'Une copie a été enregistrée sous un nouveau numéro. Vous pouvez fermer ce '
    'document refusé.';
const _msgNoRight =
    'Vos droits actuels ne permettent pas de créer un document. Exportez le '
    'PDF pour le transmettre au Directeur ou au Chargé des finances.';
const _msgNoBook =
    'Aucun livre ne vous est attribué : vous ne pouvez pas recopier ce '
    'document. Exportez le PDF pour le transmettre au Directeur.';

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

/// Sans livre, la liste des documents est fermée : rien à comparer.
String _toVerifyLabel(Member me) =>
    me.hasAnyBook ? _msgToVerify : _msgToVerifyNoBook;

String _title(DocumentOutboxEntry e) {
  final d = e.document;
  return d == null ? e.label : documentTitle(d);
}

String _date(int ms) => formatDay(dateFromMs(ms)!);

String _client(Document d) =>
    d.clientName.isEmpty ? 'Sans client' : d.clientName;

/// « Refusé avec la facture n° … » : une transformation refusée laisse deux
/// écritures pour une seule action.
String? _sentWithLabel(DocumentOutboxEntry e) => e.sentWith == null
    ? null
    : '${e.refusedReason == null ? 'Envoyé' : 'Refusé'} avec la ${e.sentWith}';

/// Bandeau de la coquille : documents refusés, copies illisibles, et écritures
/// sans réponse qu'aucun envoi en cours ne suit. Un appui ouvre la liste.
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
      final damaged = outbox
          .unreadableFor(uid, workspaceId: workspaceId)
          .length;
      final stalled = outbox.stalledFor(uid, workspaceId: workspaceId).length;
      if (refused + damaged + stalled == 0) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      final alarm = refused + damaged > 0;
      return _Banner(
        key: const Key('refused-documents-banner'),
        icon: alarm ? Icons.error_outline : Icons.schedule,
        background: alarm
            ? colors.errorContainer
            : colors.surfaceContainerHighest,
        foreground: alarm ? colors.onErrorContainer : colors.onSurfaceVariant,
        text: _bannerText(refused, damaged, stalled),
        onOpen: onOpen,
      );
    },
  );
}

String _bannerText(int refused, int damaged, int stalled) {
  String documents(int n) => '$n document${n == 1 ? '' : 's'}';
  final illegible = 'illisible${damaged == 1 ? '' : 's'}';
  if (refused == 0 && damaged > 0 && stalled == 0) {
    return '${documents(damaged)} $illegible sur cet appareil';
  }
  return [
    if (refused > 0)
      refused == 1
          ? '1 document a été refusé'
          : '$refused documents ont été refusés',
    if (damaged > 0)
      '${refused > 0 ? '$damaged' : documents(damaged)} $illegible',
    if (stalled > 0)
      '${refused + damaged > 0 ? '$stalled' : documents(stalled)} '
          'en attente de confirmation',
  ].join(', ');
}

/// Avertit que des documents seraient perdus si l'application se fermait :
/// l'appareil n'a pas pu en garder la copie. Un appui ouvre la liste, d'où
/// leur PDF s'exporte.
class VolatileDocumentsBanner extends StatelessWidget {
  const VolatileDocumentsBanner({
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
      final all = outbox.volatileFor(uid, workspaceId: workspaceId);
      if (all.isEmpty) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      // Un refus ne partira plus : attendre l'envoi ne sauve rien.
      final waiting = all.any((e) => e.refusedReason == null);
      return _Banner(
        key: const Key('volatile-documents-banner'),
        icon: Icons.warning_amber,
        background: colors.errorContainer,
        foreground: colors.onErrorContainer,
        text: switch ((all.length, waiting)) {
          (1, true) => msgDocumentNotKept,
          (1, false) =>
            "Ce document refusé n'est pas gardé sur l'appareil : exportez son "
                "PDF avant de fermer l'application.",
          (final n, true) =>
            "$n documents ne sont pas gardés sur l'appareil : ne fermez pas "
                "l'application avant l'envoi, ou exportez leur PDF.",
          (final n, false) =>
            "$n documents refusés ne sont pas gardés sur l'appareil : exportez "
                "leur PDF avant de fermer l'application.",
        },
        onOpen: onOpen,
      );
    },
  );
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.text,
    required this.onOpen,
    super.key,
  });

  final IconData icon;
  final Color background, foreground;
  final String text;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Material(
    color: background,
    child: Semantics(
      button: true,
      liveRegion: true,
      child: InkWell(
        onTap: onOpen,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(icon, color: foreground),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(text, style: TextStyle(color: foreground)),
                ),
                Icon(Icons.chevron_right, color: foreground),
              ],
            ),
          ),
        ),
      ),
    ),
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
      final damaged = outbox.unreadableFor(uid, workspaceId: workspaceId);
      final pending = outbox.pendingFor(uid, workspaceId: workspaceId);
      final text = Theme.of(context).textTheme;
      return Scaffold(
        appBar: AppBar(title: const Text('Documents refusés')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (refused.isEmpty && damaged.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Aucun document refusé',
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final e in refused) _card(context, e),
              for (final e in damaged) _card(context, e),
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
                      if (e.unreadable)
                        Text(
                          'Référence : ${e.docId}',
                          style: theme.textTheme.bodySmall,
                        )
                      else
                        Text(_actionLabel(e), style: theme.textTheme.bodySmall),
                      if (_sentWithLabel(e) case final with_?) Text(with_),
                      const SizedBox(height: 4),
                      Text(
                        e.refusedReason ??
                            (e.unreadable
                                ? _msgDamaged
                                : e.toVerify
                                ? _toVerifyLabel(member.value)
                                : _msgWaiting),
                        style: TextStyle(
                          color: e.refusedReason == null && !e.unreadable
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
  bool _pdfBusy = false, _gone = false, _closing = false;

  /// Ce qu'est devenue la dernière copie demandée ; `null` sans copie.
  String? _copyNote;
  int _copies = 0;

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
    DocumentOutboxEntry? now;
    for (final e in _page.outbox.entriesFor(
      _entry.byUid,
      workspaceId: _page.workspaceId,
    )) {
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

  /// Le contenu entier, date et échéance comprises : c'est le même document que
  /// l'on refait. Seul le numéro est à reprendre, l'ancien a pu être attribué
  /// depuis : le formulaire en propose un et le contrôle à l'enregistrement.
  Future<void> _copy(Document d) async {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    await showDocumentForm(
      context,
      type: d.type,
      template: duplicateOf(
        d,
        number: '',
        dateMs: d.dateMs,
      ).copyWith(sourceDocId: d.sourceDocId),
      me: _page.member.value,
      workspaceId: _page.workspaceId,
      documents: _page.documents,
      directory: _page.directory,
      organizations: _page.organizations,
      pickDate: _page.pickDate,
      previewBuilder: _page.previewBuilder,
      now: _page.now,
      onWritten: _followCopy,
    );
  }

  /// La copie n'est « enregistrée » qu'à la réponse du serveur : fermer le
  /// refus plus tôt perdrait peut-être les deux.
  void _followCopy(Future<String> written) {
    final copy = ++_copies;
    void say(String text) {
      if (mounted && copy == _copies) setState(() => _copyNote = text);
    }

    say(_msgCopyQueued);
    unawaited(
      written.then<void>(
        (_) => say(_msgCopied),
        // Le message seul : lui sait si l'issue est un refus ou inconnue.
        onError: (Object e) => say(documentErrorMessage(e)),
      ),
    );
  }

  Future<void> _close() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Fermer ce document ?'),
        content: Text(
          'La copie de « ${_title(_entry)} » gardée sur cet appareil sera '
          'effacée définitivement. '
          '${_entry.unreadable ? 'Une autre version de l\'application '
                    'aurait peut-être pu la lire.' : 'Exportez le PDF ou '
                    'recopiez le document d\'abord si vous en avez encore '
                    'besoin.'}',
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

  /// Pourquoi le PDF n'est qu'un brouillon.
  String _draftReason(DocumentOutboxEntry e) {
    if (_gone) {
      return 'pour le document officiel, ouvrez-le depuis la liste.';
    }
    if (e.toVerify) return 'on ne sait pas si cette version est enregistrée.';
    if (e.refusedReason == null) {
      return "le serveur n'a pas encore confirmé ce document.";
    }
    return e.action == DocumentOutboxEntry.create
        ? "ce document n'est pas enregistré."
        : "cette version n'est pas enregistrée.";
  }

  List<Widget> _info(BuildContext context, Document? d) {
    final e = _entry;
    final theme = Theme.of(context);
    final reason = e.refusedReason;
    final closable = !_gone && (reason != null || e.toVerify || e.unreadable);
    final stays = !_page.outbox.isKept(e)
        ? _msgNotKept
        : closable
        ? _msgStays
        : _msgStaysWaiting;
    // Refaire un simple changement de statut par une copie créerait un second
    // document : seul un contenu perdu se recopie.
    final hasContent =
        e.action == DocumentOutboxEntry.create ||
        e.action == DocumentOutboxEntry.update;
    final copyable = closable && d != null && hasContent;
    final me = _page.member.value;
    final hasRight = me.can(Permission.manageDocuments, _page.now());
    // Le formulaire propose un numéro et des clients, et contrôle les doublons :
    // sans livre, le serveur refuse ces lectures.
    final allowed = hasRight && me.hasAnyBook;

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
      Text(
        e.unreadable
            ? 'Référence : ${e.docId}'
            : '${_actionLabel(e)}. ${_sentLabel(e)}.',
      ),
      if (_sentWithLabel(e) case final with_?) Text(with_),
      const SizedBox(height: 12),
      if (_gone)
        note('refused-gone', 'Le serveur a confirmé ce document.')
      else if (e.unreadable)
        note('refused-unreadable', _msgDamaged, warning: true)
      else if (reason != null) ...[
        note('refused-reason', reason, warning: true),
        note(
          'refused-kept',
          '${switch (e.action) {
            DocumentOutboxEntry.create => _msgKept,
            DocumentOutboxEntry.update => _msgKeptChange,
            _ => _msgKeptStatus,
          }} $stays',
        ),
      ] else
        note(
          'refused-waiting',
          '${e.toVerify ? _toVerifyLabel(me) : _msgWaiting} $stays',
        ),
      if (_copyNote case final text?) note('refused-copied', text),
      if (d == null && !e.unreadable)
        note('refused-unreadable', _msgUnreadable, warning: true),
      if (d != null) ...[
        fact('Client', _client(d)),
        fact('Date', _date(d.dateMs)),
        if (d.validUntilMs case final until?)
          fact("Valable jusqu'au", _date(until)),
        if (d.dueMs case final due?) fact('Échéance', _date(due)),
        fact('Statut', d.status.labelFor(d.type)),
        fact('Total', formatMoney(d.totalCents, d.currency)),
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
      if (copyable && !allowed)
        note('refused-no-right', hasRight ? _msgNoBook : _msgNoRight),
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
        Text(
          'Il porte la mention « BROUILLON » : ${_draftReason(e)}',
          key: const Key('refused-pdf-note'),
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
