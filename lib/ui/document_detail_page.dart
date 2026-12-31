import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/directory_repository.dart';
import '../data/document_repository.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/organization_repository.dart';
import '../data/payment_repository.dart';
import '../data/rate_repository.dart';
import '../data/receipt_repository.dart';
import '../data/seen_rate_gaps.dart';
import '../data/verification_repository.dart';
import '../domain/book.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/document_ops.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/organization.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart';
import '../domain/verification.dart';
import '../pdf/pdf_actions.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/qr_box.dart';
import '../pdf/seal_choice.dart';
import 'connection_banner.dart';
import 'documents_page.dart';
import 'document_form.dart';
import 'offline_notice.dart';
import 'operation_form.dart' show reportOperationFailure;
import 'payments_section.dart';
import 'pdf_export.dart';
import 'pdf_preview_pane.dart';
import 'receipt_detail_page.dart';
import 'seal_options.dart';
import 'server_request.dart';
import 'settlement_badge.dart';
import 'team_page.dart' show PickDate;
import 'text_dialog.dart';

const _msgPdfFailed = "Le PDF n'a pas pu être préparé. Réessayez.";
const _msgPreviewIncomplete =
    "Aperçu provisoire : une partie du profil ou des réglages n'a pas pu être "
    'lue. Le PDF final peut différer.';
const _msgLogoDenied =
    'Vos droits ne permettent pas de lire le logo de la radio : le PDF sortira '
    "avec celui de l'application.";
const _msgImagesDenied =
    'Vos droits ne permettent pas de lire les images de la radio : le PDF '
    "sortira sans cachet ni signatures, avec le logo de l'application.";
const _msgPaymentsUnconfirmed =
    'Les paiements de cette facture ne sont pas encore confirmés. Réessayez '
    'quand la connexion est revenue.';
const _msgActivePayments = "Annulez d'abord les paiements de cette facture.";
const _msgCancelledWithPayment =
    'Cette facture est annulée, mais un paiement y est encore actif : son '
    'argent est toujours dans la caisse. Annulez ce paiement.';
const _msgMismatched =
    'Un paiement a été imputé dans une autre devise que celle de la facture. '
    'Le reste à payer ne le compte pas : à vérifier avant tout encaissement.';
const _msgGone = "Ce document n'existe plus.";
const _msgRefusedHere =
    'Le serveur a refusé ce document. Votre copie complète est dans '
    "« Documents refusés », accessible depuis le bandeau de l'accueil.";
const _msgCancelledNote =
    'Ce document est annulé. Il garde son numéro et reste consultable et '
    'exportable en PDF, mais ne peut plus être modifié, transformé ni copié.';

const _msgUnconfirmed =
    "Ce document n'a pas pu être confirmé par le serveur. Tant qu'il ne l'est "
    'pas, son PDF sort sans code QR.';
const _msgCancelUnconfirmed =
    "L'annulation de ce document n'a pas pu être confirmée par le serveur. "
    "Tant qu'elle ne l'est pas, son PDF sort sans code QR.";
const _msgProfileNoQr = 'Exporté tel quel, le document sortira sans code QR.';
const _msgWithdrawn =
    'Retiré de la vérification publique : son PDF sort sans code QR.';
const _msgWithdrawalPending =
    'Retrait de la vérification publique non confirmé par le serveur : le code '
    'QR déjà imprimé peut encore montrer ce document.';
const _msgFicheUnconfirmed =
    'État de la vérification publique non confirmé par le serveur.';
const _msgNoFiche =
    "Ce document n'a pas de fiche publique sur le serveur : son PDF sort sans "
    'code QR.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// « Le devis » ou « La facture pro forma », pour une phrase.
String _theLabel(DocType t) =>
    '${t == DocType.quote ? 'Le' : 'La'} ${t.label.toLowerCase()}';

bool _feminine(DocType t) => t != DocType.quote;

/// Transforme l'échec [f] en un message français propre à un document : les
/// barres d'échec communes (`reportOperationFailure`) l'affichent tel quel.
Future<void> _forBar(Future<Object?> f) => f.then<void>(
  (_) {},
  onError: (Object e) => throw DocumentException(documentErrorMessage(e)),
);

/// Lance une écriture et rend son futur **dès la remise du lot à Firestore**
/// ([start] reçoit `onSent`). Un refus arrivé avant la remise (numéro pris,
/// document annulé entre-temps…) est relancé ici ; un refus plus tardif
/// arrive sur le futur rendu, hors ligne à la reconnexion.
Future<Future<T>> _handOff<T>(
  Future<T> Function(void Function() onSent) start,
) async {
  final sent = Completer<void>();
  final written = start(() {
    if (!sent.isCompleted) sent.complete();
  });
  await Future.any<void>([sent.future, written]);
  return written;
}

/// Produit le PDF d'un document ; [buildDocumentPdf] par défaut.
typedef BuildDocumentPdf = Future<Uint8List> Function({
  required Document doc,
  required Organization org,
  required Branding branding,
  required DocSettings settings,
  required List<Payment> payments,
  required bool paymentsOmitted,
  required QrState qr,
  required SealChoice seals,
  required bool draft,
});

/// Détail d'un document : aperçu du PDF, puis les actions permises. Tout
/// membre non révoqué le lit et exporte le PDF ; seuls ceux qui gèrent les
/// documents voient les actions d'écriture, qui disparaissent (et ne sont pas
/// seulement grisées) pour un document annulé.
class DocumentDetailPage extends StatefulWidget {
  const DocumentDetailPage({
    required this.document,
    required this.member,
    required this.workspaceId,
    required this.documents,
    required this.directory,
    required this.organizations,
    required this.payments,
    required this.books,
    required this.rates,
    required this.receipts,
    required this.verifications,
    this.onOpenBook,
    this.seenRateGaps,
    this.listLimit = documentsPageSize,
    this.pickDate,
    this.previewBuilder,
    this.link,
    this.pendingWrites,
    this.platform,
    this.buildPdf = buildDocumentPdf,
    this.now = DateTime.now,
    this.isWeb = kIsWeb,
    super.key,
  });

  /// Le document tel que la liste le montrait ; la page le suit ensuite.
  final Document document;

  /// Fiche du membre, qui peut changer pendant l'affichage.
  final ValueListenable<Member> member;
  final String workspaceId;
  final DocumentRepository documents;
  final DirectoryRepository directory;
  final OrganizationRepository organizations;
  final PaymentRepository payments;
  final BookRepository books;
  final RateRepository rates;
  final ReceiptRepository receipts;
  final VerificationRepository verifications;

  /// Ouvre le livre d'un reçu ; `null` : pas de lien.
  final void Function(Book book)? onOpenBook;

  /// Écarts de taux déjà vus sur cet appareil.
  final SeenRateGaps? seenRateGaps;

  /// Nombre de documents lus pour suivre celui-ci et repérer les doublons.
  final int listLimit;
  final PickDate? pickDate;
  final PdfViewBuilder? previewBuilder;
  final Stream<LinkState> Function()? link;
  final Stream<int> Function()? pendingWrites;

  /// Partage, impression et enregistrement ; [pdfPlatform] par défaut.
  final PdfPlatform? platform;
  final BuildDocumentPdf buildPdf;
  final DateTime Function() now;

  /// Sur le web, les cases du cachet et des signatures partent décochées.
  final bool isWeb;

  @override
  State<DocumentDetailPage> createState() => _DocumentDetailPageState();
}

class _DocumentDetailPageState extends State<DocumentDetailPage>
    with ServerRequests<DocumentDetailPage> {
  /// Dernier état connu du document ; [_source] le suit.
  late Document _doc = widget.document;
  List<Document> _all = const [];
  bool _fromCache = false;
  late Member _me = widget.member.value;
  StreamSubscription<Loaded<List<Document>>>? _sub;
  late final PdfInputsSource _source = PdfInputsSource(
    organizations: widget.organizations,
    directory: widget.directory,
    workspaceId: widget.workspaceId,
    payments: widget.payments,
    invoiceId: _isInvoice ? _doc.id : null,
    documents: widget.documents,
    verifications: widget.verifications,
    documentId: widget.document.id,
    seals: _seals,
  );

  /// Cases cochées ici, pour cet écran seulement. Une personne qui perd le droit
  /// de les cocher les retrouve décochées s'il revient.
  late SealChoice _choice;

  bool get _maySeal => _me.can(maySealWith(receipt: false), widget.now());

  /// Ce que le PDF demande vraiment.
  SealChoice get _seals =>
      _maySeal && !_cancelled && !_draft ? _choice : SealChoice.none;

  void _choose(SealChoice choice) {
    setState(() => _choice = choice);
    _source.seals = _seals;
  }

  /// Garde l'état de la section (question ouverte, annulation en cours d'envoi)
  /// quand l'écran passe d'une à deux colonnes.
  final _paymentsKey = GlobalKey();

  /// Le serveur confirme que ce document n'existe plus.
  bool _gone = false;

  /// Le serveur confirme le document affiché.
  bool _confirmed = false;

  /// Le PDF sort « BROUILLON » : le serveur n'a pas ce document, ou il en a
  /// refusé une écriture et rien ne dit que ce qui s'affiche est sa version. Une
  /// modification refusée ne fait pas un brouillon du document qu'il confirme.
  bool get _draft => _gone || _refusedHere && !_confirmed;
  final _waiters = <String, Completer<Document?>>{};
  late final Stream<LinkState>? _link = widget.link?.call();
  late final Stream<int>? _pending = widget.pendingWrites?.call();

  /// Vrai pendant qu'une écriture attend d'être remise à Firestore.
  bool _busy = false;
  bool _pdfBusy = false;

  bool get _canManage => _me.can(Permission.manageDocuments, widget.now());
  bool get _isInvoice => _doc.type == DocType.invoice;
  bool get _cancelled => _doc.status == DocStatus.cancelled;

  @override
  void initState() {
    super.initState();
    _choice = initialSeals(
      _me,
      receipt: false,
      now: widget.now(),
      isWeb: widget.isWeb,
    );
    widget.member.addListener(_onMember);
    widget.documents.outbox.addListener(_onInputs);
    // Le document lui-même est suivi seul, par [_source] : il reste vivant même
    // s'il sort de la fenêtre de la liste. La liste ne sert qu'à repérer les
    // doublons.
    _sub = widget.documents
        .watch(widget.workspaceId, limit: widget.listLimit)
        .listen(_onDocuments, onError: (Object _) {});
    _source
      ..addListener(_onSource)
      ..start();
  }

  void _onInputs() {
    if (!mounted) return;
    setState(() {});
    _source.seals = _seals;
  }

  /// Absent du serveur parce qu'il l'a refusé : l'auteur en garde la copie.
  bool get _refusedHere => widget.documents.outbox
      .refusedFor(_me.uid, workspaceId: widget.workspaceId)
      .any((e) => e.docId == _doc.id);

  void _onSource() {
    if (!mounted) return;
    setState(() {
      final l = _source.document;
      if (l == null) return;
      _confirmed = l.value != null && !l.fromCache && !l.incomplete;
      if (l.value case final d?) {
        _doc = d;
        _gone = false;
      } else {
        // Illisible, refusé ou pas encore reçu : on garde le dernier état
        // connu, sans le présenter comme absent ni comme annulé. Une absence
        // déjà confirmée le reste, tant que le document ne revient pas.
        if (!l.fromCache && !l.incomplete) _gone = true;
      }
    });
    _source.seals = _seals;
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    widget.documents.outbox.removeListener(_onInputs);
    unawaited(_sub?.cancel());
    _source
      ..removeListener(_onSource)
      ..dispose();
    for (final w in _waiters.values) {
      if (!w.isCompleted) w.complete(null);
    }
    super.dispose();
  }

  void _onMember() {
    if (!mounted) return;
    setState(() {
      _me = widget.member.value;
      if (!_maySeal) _choice = SealChoice.none;
    });
    _source.seals = _seals;
  }

  void _onDocuments(Loaded<List<Document>> l) {
    if (!mounted) return;
    setState(() {
      _all = l.value;
      _fromCache = l.fromCache;
    });
    for (final id in _waiters.keys.toList()) {
      for (final d in l.value) {
        if (d.id == id) _waiters.remove(id)?.complete(d);
      }
    }
  }

  /// Le document [id] tel que la liste le montre, ou `null` si elle ne le
  /// montre pas dans les 3 secondes.
  Future<Document?> _awaitDocument(String id) {
    for (final d in _all) {
      if (d.id == id) return Future.value(d);
    }
    final waiter = _waiters[id] = Completer<Document?>();
    return waiter.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        _waiters.remove(id);
        return null;
      },
    );
  }

  // ----------------------------------------------------------------- PDF

  /// Paiements à écrire sur le PDF : aucun s'il peut en manquer. Un reste à
  /// payer imprimé engage la radio devant le client. Le PDF dit alors que les
  /// paiements n'y sont pas joints.
  static List<Payment> _printable(PdfInputs inputs) =>
      inputs.paymentsConfirmed ? inputs.payments : const [];

  /// Fabrique le PDF : le document et son code viennent de la même lecture,
  /// [inputs]. Sans lecture, le dernier état connu sort, donc sans code. Un
  /// en-tête de remplacement n'en porte jamais : il passerait pour un original.
  Future<Uint8List> _make(Document d, PdfInputs inputs) => widget.buildPdf(
    doc: d,
    org: inputs.org,
    branding: inputs.branding,
    settings: inputs.settings,
    payments: _printable(inputs),
    paymentsOmitted: !inputs.paymentsConfirmed,
    qr: inputs.profileComplete && !_draft ? inputs.qr : QrState.unconfirmed,
    // Le choix de cette lecture ; aucun si le droit s'est perdu depuis, ou si
    // le document n'est plus qu'un brouillon.
    seals: _maySeal && !_draft ? inputs.seals : SealChoice.none,
    draft: _draft,
  );

  /// Aperçu : peut s'appuyer sur des valeurs de remplacement, ce que la page
  /// dit (note `detail-preview-note`).
  Future<Uint8List> _buildPdf(Document d) async {
    final inputs = await _source.current();
    return _make(inputs.document ?? d, inputs);
  }

  Future<DocumentExport> _read({bool retry = false}) async {
    final inputs = await _source.current(retry: retry);
    return (document: inputs.document ?? _doc, qr: inputs.qr);
  }

  /// Ce qu'il faut imprimer, ou `null` si l'utilisateur renonce. Une question a
  /// pu rester ouverte longtemps : si le document n'est plus confirmé à la fin,
  /// on le redemande au lieu de retirer le code sans le dire.
  Future<PdfInputs?> _inputsForExport() async {
    while (true) {
      final export = await documentForExport(context, _read);
      if (export == null || !mounted) return null;
      final asked = export.qr == QrState.unconfirmed;
      final inputs = await pdfInputsForExport(
        context,
        _source,
        consequence: asked ? null : _msgProfileNoQr,
      );
      if (inputs == null || !mounted) return null;
      if (asked || inputs.qr != QrState.unconfirmed) return inputs;
    }
  }

  Future<void> _pdf(
    Future<Object?> Function(Uint8List bytes, String fileName) act,
  ) async {
    if (_pdfBusy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _pdfBusy = true);
    // Un intérim a pu finir sans que la fiche du membre change.
    _source.seals = _seals;
    try {
      final inputs = await _inputsForExport();
      if (inputs == null) return;
      final d = inputs.document ?? _doc;
      final bytes = await _make(d, inputs);
      await act(bytes, pdfFileName(d));
    } on OperationException catch (e) {
      _fail(messenger, e.messageFr);
    } on Object {
      _fail(messenger, _msgPdfFailed);
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  /// Un refus ou un échec local : il passe par les barres communes (file des
  /// échecs non lus) et n'en efface aucune, contrairement à un
  /// `hideCurrentSnackBar` direct.
  void _fail(ScaffoldMessengerState? messenger, String text) {
    reportOperationFailure(
      Future<void>.error(DocumentException(text)),
      messenger,
      label: documentTitle(_doc),
      done: 'fait',
    );
  }

  // ------------------------------------------------------------- Écritures

  bool get _routeFree => ModalRoute.of(context)?.isCurrent ?? true;

  /// Exécute une action d'écriture : une seule à la fois, un refus d'avant la
  /// remise s'affiche en message.
  Future<void> _guarded(Future<void> Function() body) async {
    if (_busy || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    try {
      await body();
    } on Object catch (e) {
      _fail(messenger, documentErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Revérifie l'état **vivant** du document avant d'écrire ou de copier : un
  /// document annulé (ici ou sur un autre appareil) ne s'édite, ne se copie ni
  /// ne se transforme plus, même si l'écran n'a pas encore été redessiné.
  bool _frozen() {
    if (!_cancelled && !_gone) return false;
    _fail(
      ScaffoldMessenger.maybeOf(context),
      _gone
          ? _msgGone
          : 'Ce document est annulé : il ne peut plus être modifié, '
                'transformé ni copié.',
    );
    return true;
  }

  bool get _hasActivePayment =>
      _source.snapshot.payments.any((p) => p.isActive);

  /// Une facture annulée ne se règle plus : l'argent de ses paiements resterait
  /// en caisse sans facture.
  bool _blockedByPayments() {
    if (!_hasActivePayment) return false;
    _fail(ScaffoldMessenger.maybeOf(context), _msgActivePayments);
    return true;
  }

  /// Attend, 3 secondes au plus, de savoir si la facture a un paiement actif.
  /// Faux si on ne le sait toujours pas : changer sa devise la ferait passer
  /// pour impayée.
  Future<bool> _paymentsKnown() async {
    if (_source.snapshot.paymentsConfirmed) return true;
    setState(() => _busy = true);
    try {
      // Un flux en erreur ne reprend pas seul : sans paiement connu, on relit.
      await _source.current(retry: !_hasActivePayment);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    return _source.snapshot.paymentsConfirmed || _hasActivePayment;
  }

  Future<void> _edit() async {
    if (_busy || !_routeFree || _frozen()) return;
    final known = await _paymentsKnown();
    if (!mounted || !_routeFree || _frozen()) return;
    if (!known) {
      _fail(ScaffoldMessenger.maybeOf(context), _msgPaymentsUnconfirmed);
      return;
    }
    final d = _doc;
    await showDocumentForm(
      context,
      type: d.type,
      editing: d,
      me: _me,
      workspaceId: widget.workspaceId,
      documents: widget.documents,
      directory: widget.directory,
      organizations: widget.organizations,
      pickDate: widget.pickDate,
      previewBuilder: widget.previewBuilder,
      now: widget.now,
      currencyLocked: _hasActivePayment,
    );
  }

  Future<void> _toggle() => _guarded(() async {
    if (_frozen()) return;
    final d = _doc;
    final next = d.status.toggled;
    if (next == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final written = await _handOff<void>(
      (onSent) => widget.documents.setStatus(
        widget.workspaceId,
        _me,
        d,
        next,
        onSent: onSent,
      ),
    );
    confirmDocument(
      messenger,
      widget.documents,
      d.id,
      '${documentTitle(d)} marqué${_feminine(d.type) ? 'e' : ''} '
      '${next.labelFor(d.type).toLowerCase()}.',
    );
    reportOperationFailure(
      _forBar(written),
      messenger,
      label: documentTitle(d),
      done: 'enregistré',
      subject: 'Le document',
    );
  });

  Future<void> _cancel() async {
    if (_frozen() || _blockedByPayments()) return;
    final d = _doc;
    final fem = _feminine(d.type);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Annuler ce document ?'),
        content: Text(
          '${_theLabel(d.type)} n° ${d.number} sera annulé${fem ? 'e' : ''}. '
          '${fem ? 'Elle' : 'Il'} garde son numéro et reste consultable, '
          'mais ne pourra plus être modifié${fem ? 'e' : ''}, transformé'
          '${fem ? 'e' : ''} ni copié${fem ? 'e' : ''}. '
          'Cette action est définitive.'
          '${_source.snapshot.paymentsConfirmed ? '' : ' Des paiements récents '
                    'peuvent manquer sur cet appareil.'}',
        ),
        actions: [
          TextButton(
            key: const Key('confirm-cancel-no'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Garder le document'),
          ),
          FilledButton(
            key: const Key('confirm-cancel-yes'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Annuler le document'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _guarded(() async {
      if (_frozen() || _blockedByPayments()) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      final written = await _handOff<void>(
        (onSent) =>
            widget.documents.cancel(widget.workspaceId, _me, d, onSent: onSent),
      );
      confirmDocument(
        messenger,
        widget.documents,
        d.id,
        '${documentTitle(d)} annulé${fem ? 'e' : ''}.',
      );
      reportOperationFailure(
        _forBar(written),
        messenger,
        label: documentTitle(d),
        done: 'enregistré',
        subject: 'Le document',
      );
    });
  }

  Future<void> _transform(DocType target) => _guarded(() async {
    if (_frozen()) return;
    var d = _doc;
    final messenger = ScaffoldMessenger.maybeOf(context);

    if (!await _confirmTransform(d, target) || !mounted || _frozen()) return;

    // Un devis sans client : il en faut un pour la facture.
    if (d.type == DocType.quote && d.clientName.trim().isEmpty) {
      final name = await _askClient(target);
      if (name == null || !mounted) return;
      final edited = d.copyWith(clientName: name);
      final written = await _handOff<void>(
        (onSent) => widget.documents.update(
          widget.workspaceId,
          _me,
          d,
          edited,
          onSent: onSent,
        ),
      );
      reportOperationFailure(
        _forBar(written),
        messenger,
        label: 'Client du devis n° ${d.number}',
        done: 'enregistré',
        subject: 'Le document',
      );
      // La modification est dans le cache de l'appareil : la révision suit.
      d = edited.copyWith(rev: d.rev + 1);
    }

    String? number;
    String? problem;
    while (true) {
      try {
        String? newId;
        final written = await _handOff<String>(
          (onSent) => widget.documents.transform(
            widget.workspaceId,
            _me,
            d,
            target,
            number: number,
            onSent: onSent,
            onCreated: (id) => newId = id,
          ),
        );
        final source = _theLabel(d.type);
        confirmDocument(
          messenger,
          widget.documents,
          newId,
          '${target.label} créé${_feminine(target) ? 'e' : ''} à partir '
          '${d.type == DocType.quote ? 'du devis' : 'de la facture pro forma'} '
          'n° ${d.number}. $source est marqué${_feminine(d.type) ? 'e' : ''} '
          'accepté${_feminine(d.type) ? 'e' : ''}.',
        );
        reportOperationFailure(
          _forBar(written),
          messenger,
          label: '${target.label} tirée de ${documentTitle(d)}',
          done: 'enregistré',
          subject: 'Le document',
        );
        final id = newId;
        if (id == null) return;
        final created = await _awaitDocument(id);
        if (created == null || !mounted) return;
        // Le nouveau document, déjà rempli, pour le relire ou l'ajuster.
        await showDocumentForm(
          context,
          type: created.type,
          editing: created,
          me: _me,
          workspaceId: widget.workspaceId,
          documents: widget.documents,
          directory: widget.directory,
          organizations: widget.organizations,
          pickDate: widget.pickDate,
          previewBuilder: widget.previewBuilder,
          now: widget.now,
        );
        return;
      } on NumberMissing {
        problem = null;
      } on NumberTaken catch (e) {
        problem = e.messageFr;
      }
      if (!mounted) return;
      number = await _askNumber(target, problem);
      if (number == null) return;
    }
  });

  /// La création est immédiate : elle se confirme, et un document déjà tiré de
  /// [d] est nommé pour ne pas facturer deux fois.
  Future<bool> _confirmTransform(Document d, DocType target) async {
    final existing = await widget.documents.derivedNumber(
      widget.workspaceId,
      d,
      target,
    );
    if (!mounted) return false;
    final what = target.label.toLowerCase();
    final source = d.type == DocType.quote
        ? 'Ce devis'
        : 'Cette facture pro forma';
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('transform-dialog'),
        title: Text('Créer une $what ?'),
        content: Text(
          existing == null
              ? 'La $what sera enregistrée tout de suite, avec un nouveau '
                    'numéro. Pour l’enlever ensuite, il faudra l’annuler.'
              : '$source a déjà donné la $what n° $existing. En créer une '
                    'deuxième la compterait deux fois.',
        ),
        scrollable: true,
        actions: [
          TextButton(
            key: const Key('transform-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Renoncer'),
          ),
          FilledButton(
            key: const Key('transform-ok'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(existing == null ? 'Créer' : 'Créer quand même'),
          ),
        ],
      ),
    );
    return yes ?? false;
  }

  Future<String?> _askClient(DocType target) => showDialog<String>(
    context: context,
    builder: (_) => TextDialog(
      dialogKey: const Key('client-dialog'),
      fieldKey: const Key('client-dialog-field'),
      okKey: const Key('client-dialog-ok'),
      cancelKey: const Key('client-dialog-cancel'),
      title: 'Client du devis',
      message:
          '${target == DocType.invoice ? 'Une facture' : 'Une facture pro forma'}'
          ' a besoin d’un client. Indiquez celui de ce devis : il sera '
          'ajouté au devis, puis à la ${target.label.toLowerCase()}.',
      label: 'Organisation, Monsieur, Madame',
      maxLength: maxClientNameLength,
      required: 'Indiquez le client.',
      confirm: 'Continuer',
    ),
  );

  Future<String?> _askNumber(
    DocType target,
    String? problem,
  ) => showDialog<String>(
    context: context,
    builder: (_) => TextDialog(
      dialogKey: const Key('number-dialog'),
      fieldKey: const Key('number-dialog-field'),
      okKey: const Key('number-dialog-ok'),
      cancelKey: const Key('number-dialog-cancel'),
      title: 'Numéro de la ${target.label.toLowerCase()}',
      message:
          'Saisissez le numéro de la nouvelle ${target.label.toLowerCase()}.',
      problem: problem,
      label: 'Numéro',
      maxLength: maxNumberLength,
      required: 'Saisissez le numéro.',
      confirm: 'Créer',
      check: usesOfficialNumber(target)
          ? (text) => officialNumberProblem(
              text,
              dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
            )
          : null,
    ),
  );

  // --------------------------------------------------- Vérification publique

  @override
  String get requestKeyPrefix => 'detail';

  @override
  String get requestTarget => 'ce document';

  Future<void> _withdraw({required bool withdrawn}) async {
    final yes = await askRequest<bool>(
      WithdrawDialog(
        keyPrefix: 'detail-withdraw',
        withdrawn: withdrawn,
        text: withdrawn
            ? 'Le code QR déjà imprimé ne confirmera plus ce document. Il '
                  'mènera à une page qui dit : « La radio a retiré ce document '
                  'de la vérification publique. » Le document reste enregistré '
                  'et vous pourrez rétablir la vérification.'
            : 'Le code QR déjà imprimé montrera de nouveau ce document, ses '
                  'lignes et ses prix, à toute personne qui le scanne.',
      ),
    );
    if (yes != true) return;
    sendRequest(
      widget.verifications.setWithdrawn(
        widget.workspaceId,
        _me,
        _doc.id,
        withdrawn: withdrawn,
        label: documentTitle(_doc),
      ),
      what: withdrawn
          ? 'Demande de retrait envoyée'
          : 'Demande de rétablissement envoyée',
      doneText: withdrawn
          ? 'Document retiré de la vérification : son code QR mène à une page '
                "qui dit que la radio l'a retiré."
          : 'Vérification rétablie : le code QR montre de nouveau ce document.',
      done: 'enregistrée',
      subject: 'La demande',
    );
  }

  /// État de la fiche publique, tel que le serveur le confirme, et l'action de
  /// ceux qui gèrent les documents. La suite d'une demande reste visible même si
  /// le rôle change entre-temps.
  List<Widget> _verification() {
    final card = requestCard();
    final read = _canManage && !_gone ? _source.verification : null;
    if (read == null && card == null) return const [];
    final fiche = read?.value;
    final note = switch (read) {
      null => null,
      Loaded(fromCache: true, value: Verification(withdrawn: true)) =>
        _msgWithdrawalPending,
      Loaded(value: null, fromCache: false, incomplete: false) => _msgNoFiche,
      Loaded(fromCache: true) || Loaded(value: null) => _msgFicheUnconfirmed,
      Loaded() => null,
    };
    return [
      Semantics(
        header: true,
        child: Text(
          'Vérification publique',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 8),
      ?card,
      if (note != null)
        NoteBox('detail-verification-unconfirmed', note)
      else if (fiche?.withdrawn ?? false)
        const NoteBox('detail-withdrawn', _msgWithdrawn),
      if (fiche != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _button(
            'detail-withdraw',
            fiche.withdrawn ? Icons.visibility : Icons.visibility_off,
            fiche.withdrawn
                ? 'Rétablir la vérification'
                : 'Retirer de la vérification',
            requestPending
                ? null
                : () => unawaited(_withdraw(withdrawn: !fiche.withdrawn)),
          ),
        ),
      const SizedBox(height: 16),
    ];
  }

  void _openReceipt(String id) {
    if (!_routeFree) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => ReceiptDetailPage(
            receiptId: id,
            member: widget.member,
            workspaceId: widget.workspaceId,
            receipts: widget.receipts,
            verifications: widget.verifications,
            organizations: widget.organizations,
            directory: widget.directory,
            books: widget.books,
            // La facture est juste en dessous.
            onOpenInvoice: (_) => Navigator.of(context).pop(),
            onOpenBook: widget.onOpenBook,
            link: widget.link,
            pendingWrites: widget.pendingWrites,
            platform: widget.platform,
            now: widget.now,
            isWeb: widget.isWeb,
          ),
        ),
      ),
    );
  }

  Future<void> _copy({required bool nextMonth}) async {
    if (!_routeFree || _frozen()) return;
    final d = _doc;
    final template = nextMonth
        ? duplicateForNextMonth(d, number: '')
        : duplicateOf(
            d,
            number: '',
            dateMs: dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
          );
    await showDocumentForm(
      context,
      type: d.type,
      template: template,
      me: _me,
      workspaceId: widget.workspaceId,
      documents: widget.documents,
      directory: widget.directory,
      organizations: widget.organizations,
      pickDate: widget.pickDate,
      previewBuilder: widget.previewBuilder,
      now: widget.now,
    );
  }

  // ------------------------------------------------------------------ Écran

  @override
  Widget build(BuildContext context) {
    final d = _doc;
    final preview = PdfPreviewPane(
      key: ValueKey((_source.version, _seals, _draft)),
      document: d,
      buildPdf: _buildPdf,
      viewBuilder: widget.previewBuilder ?? printingViewBuilder,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(
          documentTitle(d),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: Column(
        children: [
          if (_link != null && _pending != null)
            ConnectionBanner(link: _link, pendingWrites: _pending),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= previewBesideWidth;
                final seals = _sealOptions();
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: _info(context),
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        flex: 2,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...seals,
                              Expanded(child: preview),
                            ],
                          ),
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
                    ..._info(context, seals: seals),
                    const SizedBox(height: 16),
                    SizedBox(height: height, child: preview),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Les cases, ou ce qui les remplace ; rien pour qui n'a pas le droit, ni pour
  /// un brouillon.
  List<Widget> _sealOptions() => [
    if (_maySeal && !_draft)
      if (_cancelled)
        const NoteBox('seal-cancelled', msgCancelledNoSeals)
      else
        SealOptions(
          value: _seals,
          onChanged: _pdfBusy ? null : _choose,
          why: null,
          logoMissing: _source.snapshot.logoMissing,
        ),
  ];

  /// [seals] : cases à montrer au-dessus des boutons du PDF, sur un écran
  /// étroit ; à deux colonnes, elles sont au-dessus de l'aperçu.
  List<Widget> _info(BuildContext context, {List<Widget> seals = const []}) {
    final d = _doc;
    final theme = Theme.of(context);
    final today = dayStart(widget.now().toLocal()).millisecondsSinceEpoch;
    final inputs = _source.snapshot;
    final duplicate = duplicateIds(_all).contains(d.id);
    final expired = d.status == DocStatus.sent && isExpired(d, today);
    final until = d.validUntilMs;
    final due = _isInvoice ? d.dueMs : null;
    final settlement = _isInvoice && !_cancelled
        ? settlementOf(d, inputs.payments)
        : null;
    final paymentWarning = _isInvoice && _cancelled && _hasActivePayment
        ? _msgCancelledWithPayment
        : settlement?.mismatched ?? false
        ? _msgMismatched
        : null;

    Widget fact(String label, String value, {Key? key}) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(value, key: key, style: theme.textTheme.bodyLarge),
        ],
      ),
    );

    return [
      Text(documentTitle(d), style: theme.textTheme.headlineSmall),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (settlement == null)
            StatusBadge(d)
          else if (!inputs.paymentsConfirmed && settlement.creditedCents == 0)
            // « Inconnu » n'est pas « impayée ». Un paiement imputé dans l'autre
            // devise ne crédite rien : il ne prouve rien non plus.
            DocBadge(
              'Paiements non chargés',
              key: Key('payments-unknown-badge-${d.id}'),
              background: theme.colorScheme.surfaceContainerHighest,
              foreground: theme.colorScheme.onSurfaceVariant,
            )
          else
            SettlementBadge(
              settlement,
              docId: d.id,
              confirmed: inputs.paymentsConfirmed,
              // Même règle que `InvoicesSnapshot.isLate` : de l'argent est entré
              // dans l'autre devise, « en retard » serait peut-être faux.
              overdue:
                  inputs.paymentsConfirmed &&
                  !settlement.mismatched &&
                  isOverdue(d, settlement, today),
            ),
          if (settlement?.mismatched ?? false) MismatchedBadge(d.id),
          if (settlement != null && settlement.overpaidCents > 0)
            OverpaidBadge(settlement, d.currency, docId: d.id),
          if (duplicate) DuplicateBadge(d.id),
          if (expired) ExpiredBadge(d.id),
        ],
      ),
      const SizedBox(height: 12),
      if (_fromCache) const OfflineNotice(),
      if (_gone)
        NoteBox(
          'detail-gone-note',
          _refusedHere ? _msgRefusedHere : _msgGone,
          warning: true,
        ),
      if (_cancelled) NoteBox('detail-cancelled-note', _msgCancelledNote),
      if (paymentWarning != null)
        NoteBox('detail-payment-warning', paymentWarning, warning: true),
      if (_source.document case Loaded(:final fromCache, :final incomplete)
          when !_gone && (fromCache || incomplete))
        NoteBox(
          'detail-unconfirmed-note',
          _cancelled ? _msgCancelUnconfirmed : _msgUnconfirmed,
        ),
      if (!inputs.complete)
        NoteBox(
          'detail-preview-note',
          [
            inputs.profileComplete
                ? 'Aperçu provisoire.'
                : _msgPreviewIncomplete,
            if (!inputs.paymentsConfirmed) msgPaymentsUnconfirmedExport,
          ].join(' '),
        ),
      if (inputs.brandingDenied)
        NoteBox(
          'detail-no-seals-note',
          inputs.seals.any ? _msgImagesDenied : _msgLogoDenied,
        ),
      if (duplicate)
        NoteBox(
          'detail-duplicate-note',
          !_canManage
              ? 'Un autre document du même type porte ce numéro. Signalez-le '
                    'au Directeur ou au Chargé des finances.'
              : _cancelled
              ? 'Un autre document du même type porte ce numéro. Celui-ci est '
                    'annulé et ne peut plus être corrigé : corrigez le numéro '
                    "de l'autre document, avec « Modifier »."
              : 'Un autre document du même type porte ce numéro (créé hors '
                    'ligne ou sur un autre appareil). Corrigez-le avec '
                    '« Modifier ».',
          warning: true,
        ),
      fact('Client', d.clientName.isEmpty ? 'Sans client' : d.clientName),
      fact('Date', formatDay(dateFromMs(d.dateMs)!)),
      if (until != null)
        fact("Valable jusqu'au", formatDay(dateFromMs(until)!)),
      if (due != null) fact('Échéance', formatDay(dateFromMs(due)!)),
      fact(
        'Total',
        formatMoney(d.totalCents, d.currency),
        key: const Key('detail-total'),
      ),
      fact('Créé par', d.createdByName),
      const SizedBox(height: 8),
      if (_isInvoice && !_gone)
        PaymentsSection(
          key: _paymentsKey,
          invoice: d,
          payments: inputs.payments,
          confirmed: inputs.paymentsConfirmed,
          unreadable: inputs.unreadablePayments,
          me: _me,
          workspaceId: widget.workspaceId,
          repository: widget.payments,
          books: widget.books,
          rates: widget.rates,
          receipts: widget.receipts,
          onOpenReceipt: _openReceipt,
          seenRateGaps: widget.seenRateGaps,
          pickDate: widget.pickDate,
          now: widget.now,
        ),
      ..._actions(seals),
    ];
  }

  Widget _button(
    String key,
    IconData icon,
    String label,
    VoidCallback? onPressed,
  ) => OutlinedButton.icon(
    key: Key(key),
    style: _minButton,
    icon: Icon(icon),
    label: Text(label),
    onPressed: onPressed,
  );

  List<Widget> _actions(List<Widget> seals) {
    final d = _doc;
    final write = _canManage && !_cancelled && !_gone;
    final toggled = d.status.toggled;
    VoidCallback? guard(VoidCallback f) => _busy ? null : f;
    final writes = <Widget>[
      if (write) ...[
        _button(
          'detail-edit',
          Icons.edit,
          'Modifier',
          guard(() => unawaited(_edit())),
        ),
        if (toggled != null)
          _button(
            'detail-toggle',
            Icons.swap_horiz,
            'Marquer ${toggled.labelFor(d.type).toLowerCase()}',
            guard(() => unawaited(_toggle())),
          ),
        if (d.type == DocType.quote)
          _button(
            'detail-transform-proforma',
            Icons.description_outlined,
            'Transformer en facture pro forma',
            guard(() => unawaited(_transform(DocType.proforma))),
          ),
        if (d.type == DocType.quote || d.type == DocType.proforma)
          _button(
            'detail-transform-invoice',
            Icons.receipt_long,
            'Transformer en facture',
            guard(() => unawaited(_transform(DocType.invoice))),
          ),
        _button(
          'detail-duplicate',
          Icons.copy,
          'Dupliquer',
          guard(() => unawaited(_copy(nextMonth: false))),
        ),
        _button(
          'detail-next-month',
          Icons.event_repeat,
          'Dupliquer pour le mois suivant',
          guard(() => unawaited(_copy(nextMonth: true))),
        ),
        _button(
          'detail-cancel',
          Icons.cancel_outlined,
          'Annuler le document',
          guard(() => unawaited(_cancel())),
        ),
      ],
    ];
    final pdfs = <Widget>[
      _button(
        'detail-share',
        Icons.share,
        'Partager',
        _pdfBusy
            ? null
            : () => unawaited(
                _pdf(
                  (bytes, name) =>
                      shareDocumentPdf(bytes, name, platform: widget.platform),
                ),
              ),
      ),
      _button(
        'detail-print',
        Icons.print,
        'Imprimer',
        _pdfBusy
            ? null
            : () => unawaited(
                _pdf(
                  (bytes, name) =>
                      printDocumentPdf(bytes, name, platform: widget.platform),
                ),
              ),
      ),
      _button(
        'detail-save',
        Icons.save_alt,
        'Enregistrer le PDF',
        _pdfBusy
            ? null
            : () => unawaited(
                _pdf(
                  (bytes, name) =>
                      saveDocumentPdf(bytes, name, platform: widget.platform),
                ),
              ),
      ),
    ];
    final theme = Theme.of(context);
    return [
      if (writes.isNotEmpty) ...[
        Semantics(
          header: true,
          child: Text('Actions', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: writes),
        const SizedBox(height: 16),
      ],
      ..._verification(),
      Semantics(
        header: true,
        child: Text('PDF', style: theme.textTheme.titleMedium),
      ),
      const SizedBox(height: 8),
      ...seals,
      Wrap(spacing: 8, runSpacing: 8, children: pdfs),
      if (_pdfBusy)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Préparation du PDF…'),
        ),
    ];
  }
}
