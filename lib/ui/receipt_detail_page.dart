import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart';
import '../data/organization_repository.dart';
import '../data/receipt_repository.dart';
import '../data/verification_repository.dart';
import '../domain/book.dart';
import '../domain/document_math.dart' show maxNumberLength;
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart';
import '../domain/organization.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/role.dart';
import '../domain/verification.dart';
import '../pdf/pdf_actions.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/qr_box.dart';
import '../pdf/receipt_pdf.dart';
import '../pdf/seal_choice.dart';
import 'connection_banner.dart';
import 'documents_page.dart' show DocBadge;
import 'operation_form.dart' show reportOperationFailure;
import 'pdf_export.dart';
import 'receipt_form.dart' show numberYearHint;
import 'seal_options.dart';
import 'server_request.dart';
import 'text_dialog.dart';

const _msgNotReceived =
    'Pas encore reçu : ce reçu apparaîtra au retour du réseau.';
const _msgUnreadable =
    'Ce reçu est illisible ou refusé à la lecture. Il ne peut être ni affiché '
    'ni exporté.';
const _msgGone =
    "Ce reçu n'existe pas sur le serveur. S'il a été émis ici puis refusé, sa "
    'copie est dans la liste des saisies refusées.';
const _msgUnconfirmed =
    "Ce reçu n'a pas pu être confirmé par le serveur. Tant qu'il ne l'est pas, "
    'son PDF sort « PROVISOIRE », sans code QR, cachet ni signature.';
const _msgCancelUnconfirmed =
    "L'annulation n'a pas pu être confirmée par le serveur. Tant qu'elle ne "
    "l'est pas, le PDF sort « ANNULÉ », sans code QR, cachet ni signature.";
const _msgMismatch =
    "À vérifier : l'entrée de caisse ne correspond plus à ce reçu.";
const _msgRedo =
    'Le reçu est maintenant confirmé. Refaites le PDF : le précédent est sorti '
    'sans code QR.';
const _msgPdfFailed = "Le PDF n'a pas pu être préparé. Réessayez.";
const _msgProfileMissing =
    'Exporté tel quel, le reçu sortira sans code QR, cachet ni signature, et '
    '« PROVISOIRE » s\'il n\'est pas annulé.';

const _msgSealsProvisional =
    'Le reçu sera « PROVISOIRE », sans cachet ni signature.';

const _msgBrandingDenied =
    'Vos droits ne permettent pas de lire le logo, le cachet et les '
    'signatures : ce PDF sort sans eux.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Attente maximale d'une réponse du serveur avant un export.
const _wait = Duration(seconds: 3);

/// Produit le PDF d'un reçu ; [buildReceiptPdf] par défaut.
typedef BuildReceiptPdf = Future<Uint8List> Function({
  required Receipt receipt,
  required Organization org,
  required Branding branding,
  required QrState qr,
  required SealChoice seals,
});

/// Fiche d'un reçu, suivie en direct : tous les membres la lisent et exportent
/// le PDF. Annuler, corriger le numéro et retirer de la vérification dépendent
/// du rôle, et rien n'est dit fait avant la réponse du serveur.
class ReceiptDetailPage extends StatefulWidget {
  const ReceiptDetailPage({
    required this.receiptId,
    required this.member,
    required this.workspaceId,
    required this.receipts,
    required this.verifications,
    required this.organizations,
    required this.directory,
    required this.books,
    this.operations,
    this.onOpenInvoice,
    this.onOpenBook,
    this.link,
    this.pendingWrites,
    this.platform,
    this.buildPdf = buildReceiptPdf,
    this.now = DateTime.now,
    this.isWeb = kIsWeb,
    super.key,
  });

  final String receiptId;

  /// Fiche du membre, qui peut changer pendant l'affichage.
  final ValueListenable<Member> member;
  final String workspaceId;
  final ReceiptRepository receipts;
  final VerificationRepository verifications;
  final OrganizationRepository organizations;
  final DirectoryRepository directory;
  final BookRepository books;

  /// Pour comparer un reçu à son entrée de caisse ; inutile pour un paiement.
  final OperationRepository? operations;

  /// Ouvrent la facture (par son id) et le livre ; `null` : pas de lien.
  final void Function(String docId)? onOpenInvoice;
  final void Function(Book book)? onOpenBook;
  final Stream<LinkState> Function()? link;
  final Stream<int> Function()? pendingWrites;

  /// Partage, impression et enregistrement ; [pdfPlatform] par défaut.
  final PdfPlatform? platform;
  final BuildReceiptPdf buildPdf;
  final DateTime Function() now;

  /// Sur le web, les cases du cachet et des signatures partent décochées.
  final bool isWeb;

  @override
  State<ReceiptDetailPage> createState() => _ReceiptDetailPageState();
}

class _ReceiptDetailPageState extends State<ReceiptDetailPage>
    with ServerRequests<ReceiptDetailPage> {
  StreamSubscription<Object?>? _receiptSub, _ficheSub, _booksSub, _entrySub;

  /// Dernières lectures du reçu et de sa fiche, demandées ensemble.
  Loaded<Receipt?>? _loaded;
  Loaded<Verification?>? _fiche;
  Loaded<Operation?>? _entry;
  Map<String, Book> _books = const {};
  Completer<void>? _confirmed;

  late final PdfInputsSource _source = PdfInputsSource(
    organizations: widget.organizations,
    directory: widget.directory,
    workspaceId: widget.workspaceId,
    receipt: true,
    seals: _seals,
  );

  /// Cases cochées ici, pour cet écran seulement. Une personne qui perd le droit
  /// de les cocher les retrouve décochées s'il revient.
  late SealChoice _choice;
  late final Stream<LinkState>? _link = widget.link?.call();
  late final Stream<int>? _pending = widget.pendingWrites?.call();

  bool _pdfBusy = false;

  /// Un PDF est sorti d'ici sans code, faute de confirmation.
  bool _redoPdf = false;

  Member get _me => widget.member.value;

  bool get _maySeal => _can(maySealWith(receipt: true));

  /// Ce que les cases montraient quand l'export en cours a été demandé : il
  /// s'y tient, même si le serveur confirme le reçu entre-temps.
  SealChoice? _exporting;

  bool get _provisional => _state == QrState.unconfirmed;

  /// Ce que le PDF demande. Un reçu pas encore confirmé sort sans rien, et les
  /// cases le montrent.
  SealChoice get _seals {
    if (!_maySeal || !(_loaded?.value?.isActive ?? true)) {
      return SealChoice.none;
    }
    return _exporting ?? (_provisional ? SealChoice.none : _choice);
  }

  void _choose(SealChoice choice) {
    setState(() => _choice = choice);
    _source.seals = _seals;
  }

  @override
  void initState() {
    super.initState();
    _choice = initialSeals(
      _me,
      receipt: true,
      now: widget.now(),
      isWeb: widget.isWeb,
    );
    widget.member.addListener(_onMember);
    _source
      ..addListener(_refresh)
      ..start();
    _subscribe();
    _watchBooks();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _onMember() {
    if (!mounted) return;
    _watchBooks();
    setState(() {
      if (!_maySeal) _choice = SealChoice.none;
    });
    _source.seals = _seals;
  }

  /// Relit le reçu et sa fiche **ensemble** : l'état du code vient des deux.
  void _subscribe() {
    unawaited(_receiptSub?.cancel());
    unawaited(_ficheSub?.cancel());
    // D'ici la réponse, l'ancienne lecture s'affiche mais ne confirme rien.
    if (_loaded case final old?) {
      _loaded = Loaded(old.value, fromCache: true, incomplete: old.incomplete);
    }
    _fiche = null;
    _receiptSub = widget.receipts
        .watchOne(widget.workspaceId, widget.receiptId)
        .listen((l) => _receive(() => _loaded = l));
    _ficheSub = widget.verifications
        .watch(widget.receiptId)
        .listen((l) => _receive(() => _fiche = l));
  }

  void _receive(VoidCallback change) {
    if (!mounted) return;
    setState(change);
    _source.seals = _seals;
    _watchEntry();
    if (_state != QrState.unconfirmed) {
      _confirmed?.complete();
      _confirmed = null;
    }
  }

  void _watchBooks() {
    unawaited(_booksSub?.cancel());
    _booksSub = widget.books.watchBooksLoaded(widget.workspaceId, _me).listen((
      l,
    ) {
      if (!mounted) return;
      setState(() => _books = {for (final b in l.value) b.id: b});
    }, onError: (Object _) {});
  }

  /// L'entrée de caisse d'un reçu actif, si son livre est ouvert au membre.
  void _watchEntry() {
    final r = _loaded?.value, operations = widget.operations;
    if (_entrySub != null ||
        operations == null ||
        r == null ||
        r.sourceKind != ReceiptSource.entry ||
        !_isOpen(r.bookId)) {
      return;
    }
    _entrySub = operations
        .watchOne(widget.workspaceId, r.bookId, r.sourceId)
        .listen((l) {
          if (mounted) setState(() => _entry = l);
        });
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    for (final s in [_receiptSub, _ficheSub, _booksSub, _entrySub]) {
      unawaited(s?.cancel());
    }
    _source
      ..removeListener(_refresh)
      ..dispose();
    _confirmed?.complete();
    super.dispose();
  }

  bool _can(Permission p) => _me.can(p, widget.now());

  bool _isOpen(String bookId) =>
      _me.role == Role.directeur || _me.bookIds.contains(bookId);

  /// Seule une lecture du serveur, complète, confirme le reçu.
  static bool _sourceConfirmed(Loaded<Receipt?>? r) =>
      r != null && !r.fromCache && !r.incomplete && r.value != null;

  QrState get _state => qrStateOf(
    sourceConfirmed: _sourceConfirmed(_loaded),
    verification: _fiche,
  );

  /// Vrai si l'entrée, lue avec certitude, n'est plus celle du reçu.
  bool _mismatch(Receipt r) {
    final l = _entry;
    if (!r.isActive || l == null || l.incomplete) return false;
    final op = l.value;
    return op == null ? !l.fromCache : !receiptMatchesEntry(r, op);
  }

  // ------------------------------------------------------------------- PDF

  /// Le reçu et l'état de son code, issus de la **même** lecture.
  Future<ReceiptExport> _read({bool retry = false}) async {
    if (retry) setState(_subscribe);
    if (_state == QrState.unconfirmed) {
      final waiting = _confirmed ??= Completer<void>();
      await waiting.future.timeout(_wait, onTimeout: () {});
    }
    return _reading();
  }

  ReceiptExport _reading() {
    final receipt = _loaded?.value;
    if (receipt == null) {
      throw const OperationException("Ce reçu n'a pas pu être lu. Réessayez.");
    }
    return (receipt: receipt, qr: _state);
  }

  Future<void> _pdf(
    Future<Object?> Function(Uint8List bytes, String fileName) act,
  ) async {
    if (_pdfBusy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _pdfBusy = true;
      _exporting = _seals;
    });
    // Un intérim a pu finir sans que la fiche du membre change.
    _source.seals = _seals;
    var label = 'Reçu';
    try {
      final export = await receiptForExport(context, _read);
      if (export == null || !mounted) return;
      label = 'Reçu n° ${export.receipt.number}';
      final inputs = await pdfInputsForExport(
        context,
        _source,
        consequence: export.qr == QrState.unconfirmed
            ? null
            : _msgProfileMissing,
      );
      if (inputs == null || !mounted) return;
      // Une question a pu rester ouverte longtemps : le PDF se fait avec le
      // reçu tel qu'il est lu maintenant. S'il n'est plus confirmé, on le dit.
      var latest = _reading();
      if (latest.qr == QrState.unconfirmed &&
          export.qr != QrState.unconfirmed) {
        if (await receiptForExport(context, _read) == null || !mounted) return;
        latest = _reading();
      }
      final receipt = latest.receipt;
      label = 'Reçu n° ${receipt.number}';
      // Un reçu à en-tête provisoire ne porte pas de code : il passerait pour
      // un original.
      final qr = inputs.complete ? latest.qr : QrState.unconfirmed;
      final bytes = await widget.buildPdf(
        receipt: receipt,
        org: inputs.org,
        branding: inputs.branding,
        qr: qr,
        // Le choix de cette lecture ; aucun si le droit s'est perdu depuis.
        seals: _maySeal ? inputs.seals : SealChoice.none,
      );
      await act(bytes, receiptFileName(receipt));
      if (mounted) setState(() => _redoPdf = qr == QrState.unconfirmed);
    } on Object catch (e) {
      reportOperationFailure(
        Future<void>.error(
          e is OperationException ? e : const OperationException(_msgPdfFailed),
        ),
        messenger,
        label: label,
        done: 'fait',
      );
    } finally {
      if (mounted) {
        setState(() {
          _pdfBusy = false;
          _exporting = null;
        });
        _source.seals = _seals;
      }
    }
  }

  // ------------------------------------------------------------- Écritures

  @override
  String get requestKeyPrefix => 'receipt';

  @override
  String get requestTarget => 'ce reçu';

  Future<void> _cancel(Receipt r) async {
    final payment = r.sourceKind == ReceiptSource.payment;
    final reason = await askRequest<String>(
      CancelReasonDialog(
        title: 'Annuler ce reçu ?',
        text:
            'Le reçu n° ${r.number} restera visible, marqué « ANNULÉ ». '
            '${payment ? 'Le paiement reste enregistré.' : 'L\'entrée de '
                      'caisse reste enregistrée.'} '
            'Un nouveau reçu pourra ensuite être émis. L\'annulation est '
            'définitive.',
        keyPrefix: 'receipt-cancel',
        keep: 'Garder le reçu',
        confirm: 'Annuler le reçu',
      ),
    );
    if (reason == null) return;
    sendRequest(
      widget.receipts.cancel(
        widget.workspaceId,
        _me,
        _loaded?.value ?? r,
        reason: reason,
      ),
      what: 'Annulation demandée',
      doneText: 'Annulation confirmée par le serveur.',
      done: 'enregistrée',
      subject: 'L\'annulation du reçu n° ${r.number}',
    );
  }

  Future<void> _renumber(Receipt r) async {
    final number = await askRequest<String>(
      TextDialog(
        dialogKey: const Key('receipt-renumber-dialog'),
        fieldKey: const Key('receipt-renumber-field'),
        okKey: const Key('receipt-renumber-yes'),
        cancelKey: const Key('receipt-renumber-no'),
        title: 'Corriger le numéro',
        message: "Réimprimez le reçu : l'ancien papier porte l'ancien numéro.",
        label: 'Numéro du reçu',
        maxLength: maxNumberLength,
        required: 'Saisissez le numéro du reçu.',
        confirm: 'Corriger',
        initial: r.number,
        hint: (text) => numberYearHint(text, r.dateMs),
        // Inchangé, un ancien numéro reste valable : le dépôt le dit.
        check: (text) =>
            text == r.number ? null : officialNumberProblem(text, r.dateMs),
      ),
    );
    if (number == null) return;
    sendRequest(
      widget.receipts.renumber(
        widget.workspaceId,
        _me,
        _loaded?.value ?? r,
        number,
      ),
      what: 'Correction demandée (n° $number)',
      doneText:
          "Numéro corrigé : $number. Réimprimez le reçu : l'ancien papier "
          "porte l'ancien numéro.",
      done: 'enregistrée',
      subject: 'La correction du reçu n° ${r.number}',
    );
  }

  Future<void> _withdraw(Receipt r, {required bool withdrawn}) async {
    final yes = await askRequest<bool>(
      WithdrawDialog(
        keyPrefix: 'receipt-withdraw',
        withdrawn: withdrawn,
        text: withdrawn
            ? 'Le code QR du reçu n° ${r.number} ne montrera plus rien au '
                  'public. Le reçu reste valable et enregistré. Vous pourrez '
                  'rétablir la vérification.'
            : 'Le code QR du reçu n° ${r.number} montrera de nouveau le reçu à '
                  'toute personne qui le scanne.',
      ),
    );
    if (yes != true) return;
    sendRequest(
      widget.verifications.setWithdrawn(
        widget.workspaceId,
        _me,
        r.id,
        withdrawn: withdrawn,
        label: 'Reçu n° ${r.number}',
      ),
      what: withdrawn
          ? 'Demande de retrait envoyée'
          : 'Demande de rétablissement envoyée',
      doneText: withdrawn
          ? 'Reçu retiré de la vérification : son code QR ne montre plus rien.'
          : 'Vérification rétablie : le code QR montre de nouveau le reçu.',
      done: 'enregistrée',
      subject: 'La demande',
    );
  }

  // ------------------------------------------------------------------ Écran

  @override
  Widget build(BuildContext context) {
    final loaded = _loaded, receipt = loaded?.value;
    return Scaffold(
      appBar: AppBar(
        // Le numéro, long, est écrit en entier juste en dessous.
        title: const Text('Reçu'),
      ),
      body: Column(
        children: [
          if (_link != null && _pending != null)
            ConnectionBanner(link: _link, pendingWrites: _pending),
          Expanded(
            child: loaded == null
                ? const Center(
                    child: CircularProgressIndicator(
                      key: Key('receipt-loading'),
                    ),
                  )
                : Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 700),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ?requestCard(),
                            if (receipt == null)
                              Text(
                                loaded.incomplete
                                    ? _msgUnreadable
                                    : loaded.fromCache
                                    ? _msgNotReceived
                                    : _msgGone,
                                key: const Key('receipt-missing'),
                              )
                            else
                              ..._body(loaded, receipt),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  static String _by(String? name, bool? interim) =>
      '$name${interim ?? false ? ' (intérim)' : ''}';

  static String _day(int ms) => formatDay(dateFromMs(ms)!);

  /// L'heure du serveur fait foi ; celle de l'appareil peut être fausse.
  static String _cancelledLine(Receipt r) {
    final stamped = r.cancelStampedAt;
    final when = stamped != null
        ? formatDay(stamped.toLocal())
        : '${formatDay(dateFromMs(r.cancelledAtMs)!.toLocal())} (date de cet '
              'appareil)';
    return 'Le $when par ${_by(r.cancelledByName, r.cancelledAsInterim)}';
  }

  List<Widget> _body(Loaded<Receipt?> loaded, Receipt r) {
    final theme = Theme.of(context);
    final open = _isOpen(r.bookId);
    final book = open ? _books[r.bookId] : null;
    final docId = r.docId, openBook = widget.onOpenBook;
    final payment = r.sourceKind == ReceiptSource.payment;
    // Une annulation que le serveur n'a pas datée n'est qu'une demande.
    final cancelled = !r.isActive && r.cancelStampedAt != null;

    Widget fact(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.bodySmall),
            Text(value, style: theme.textTheme.bodyLarge),
          ],
        ),
      ),
    );

    return [
      Text(
        'Reçu n° ${r.number}',
        style: theme.textTheme.headlineSmall?.copyWith(
          decoration: cancelled ? TextDecoration.lineThrough : null,
        ),
      ),
      const SizedBox(height: 8),
      ReceiptBadges(
        r,
        awaiting: loaded.fromCache && widget.receipts.isAwaiting(r.id, _me.uid),
      ),
      const SizedBox(height: 12),
      if (loaded.fromCache)
        NoteBox(
          'receipt-unconfirmed',
          r.isActive ? _msgUnconfirmed : _msgCancelUnconfirmed,
        ),
      if (_redoPdf &&
          _state != QrState.unconfirmed &&
          _source.snapshot.profileComplete)
        NoteBox('receipt-redo-pdf', _msgRedo),
      if (_mismatch(r))
        NoteBox('receipt-mismatch', _msgMismatch, warning: true),
      fact('Somme reçue', formatMoney(r.amountCents, r.currency)),
      fact('Somme en toutes lettres', r.amountWords),
      fact('Reçu de', r.payer),
      fact('Pour', r.purpose),
      fact('Date du reçu', _day(r.dateMs)),
      fact(
        payment ? 'Date du paiement' : 'Date de l\'entrée de caisse',
        _day(r.sourceDateMs),
      ),
      if (r.method case final method?) fact('Mode', method.labelFr),
      if (r.docNumber case final number?) fact('Facture', 'n° $number'),
      fact('Livre', !open ? 'Autre livre' : book?.name ?? 'Livre non chargé'),
      fact('Encaissé par', _by(r.collectedByName, r.collectedAsInterim)),
      fact('Reçu émis par', _by(r.createdByName, r.createdAsInterim)),
      if (r.issue > 1) fact('Rang', 'Reçu n° ${r.issue} de cet argent'),
      if (!r.isActive) ...[
        fact(cancelled ? 'Annulé' : 'Annulation demandée', _cancelledLine(r)),
        fact('Motif', r.cancelReason ?? ''),
        if (cancelled)
          NoteBox(
            'receipt-reissue',
            payment
                ? 'Un nouveau reçu peut être émis depuis le paiement, sur la '
                      "facture, si le paiement n'est pas lui-même annulé."
                : "Un nouveau reçu peut être émis depuis l'entrée de caisse, "
                      'dans le livre.',
          ),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (docId != null && widget.onOpenInvoice != null)
            _button(
              'receipt-open-invoice',
              Icons.description_outlined,
              'Voir la facture',
              () => widget.onOpenInvoice!(docId),
            ),
          if (book != null && openBook != null)
            _button(
              'receipt-open-book',
              Icons.menu_book,
              'Voir le livre',
              () => openBook(book),
            ),
        ],
      ),
      const SizedBox(height: 16),
      ..._actions(r),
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

  List<Widget> _actions(Receipt r) {
    final theme = Theme.of(context);
    final manage = _can(Permission.manageDocuments);
    final fiche = _fiche?.value;
    VoidCallback? guard(Future<void> Function() f) =>
        requestPending ? null : () => unawaited(f());
    VoidCallback? pdf(
      Future<Object?> Function(Uint8List, String, {PdfPlatform? platform}) act,
    ) => _pdfBusy
        ? null
        : () => unawaited(
            _pdf((bytes, name) => act(bytes, name, platform: widget.platform)),
          );
    final writes = [
      if (r.isActive && manage)
        _button(
          'receipt-renumber',
          Icons.edit,
          'Corriger le numéro',
          guard(() => _renumber(r)),
        ),
      if (fiche != null && manage)
        _button(
          'receipt-withdraw',
          fiche.withdrawn ? Icons.visibility : Icons.visibility_off,
          fiche.withdrawn ? 'Rétablir' : 'Retirer de la vérification',
          guard(() => _withdraw(r, withdrawn: !fiche.withdrawn)),
        ),
      if (r.isActive && _can(Permission.cancelReceipt))
        _button(
          'receipt-cancel',
          Icons.cancel_outlined,
          'Annuler le reçu',
          guard(() => _cancel(r)),
        ),
    ];
    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        header: true,
        child: Text(text, style: theme.textTheme.titleMedium),
      ),
    );
    return [
      title('PDF'),
      if (fiche?.withdrawn ?? false)
        NoteBox(
          'receipt-withdrawn',
          'Reçu retiré de la vérification : son PDF sort sans code QR.',
        ),
      if (_source.snapshot.brandingDenied)
        const NoteBox('receipt-branding-denied', _msgBrandingDenied),
      if (_maySeal)
        if (!r.isActive)
          const NoteBox('seal-cancelled', msgCancelledNoSeals)
        else
          SealOptions(
            value: _provisional ? SealChoice.none : _seals,
            onChanged: _provisional || _pdfBusy ? null : _choose,
            why: _provisional ? _msgSealsProvisional : null,
            logoMissing: _source.snapshot.logoMissing,
          ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _button(
            'receipt-share',
            Icons.share,
            'Partager',
            pdf(shareDocumentPdf),
          ),
          _button(
            'receipt-print',
            Icons.print,
            'Imprimer',
            pdf(printDocumentPdf),
          ),
          _button(
            'receipt-save',
            Icons.save_alt,
            'Enregistrer',
            pdf(saveDocumentPdf),
          ),
        ],
      ),
      if (_pdfBusy)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Préparation du PDF…'),
        ),
      if (writes.isNotEmpty) ...[
        const SizedBox(height: 16),
        title('Actions'),
        Wrap(spacing: 8, runSpacing: 8, children: writes),
      ],
      const SizedBox(height: 24),
    ];
  }
}

/// Pastilles d'un reçu : annulé, annulation ou envoi en attente, numéro en
/// double. Vide pour un reçu actif et confirmé.
class ReceiptBadges extends StatelessWidget {
  const ReceiptBadges(
    this.receipt, {
    required this.awaiting,
    this.duplicate = false,
    super.key,
  });

  final Receipt receipt;

  /// Émis ici et pas encore reçu par le serveur.
  final bool awaiting;
  final bool duplicate;

  /// Les mêmes mots, pour un lecteur d'écran.
  static String spoken(
    Receipt r, {
    required bool awaiting,
    required bool duplicate,
  }) => [
    if (!r.isActive)
      r.cancelStampedAt != null ? 'annulé' : 'annulation en attente d\'envoi',
    if (awaiting) 'en attente d\'envoi',
    if (duplicate) 'numéro en double',
  ].join(', ');

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        if (!receipt.isActive)
          DocBadge(
            receipt.cancelStampedAt != null
                ? 'ANNULÉ'
                : 'Annulation en attente d\'envoi',
            background: scheme.errorContainer,
            foreground: scheme.onErrorContainer,
          ),
        if (awaiting)
          DocBadge(
            'En attente d\'envoi',
            key: Key('receipt-awaiting-${receipt.id}'),
            background: scheme.surfaceContainerHighest,
            foreground: scheme.onSurfaceVariant,
            icon: Icons.schedule,
          ),
        if (duplicate)
          DocBadge(
            'Numéro en double',
            key: Key('receipt-duplicate-${receipt.id}'),
            background: scheme.errorContainer,
            foreground: scheme.onErrorContainer,
            icon: Icons.warning_amber,
          ),
      ],
    );
  }
}
