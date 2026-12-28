import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/document_repository.dart';
import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../domain/article.dart';
import '../domain/client.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart' show defaultDueDays;
import '../pdf/pdf_actions.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/quote_pdf.dart' show defaultQuoteTitle;
import 'discard_dialog.dart';
import 'line_editor.dart';
import 'operation_form.dart'
    show amountError, reportOperationFailure, showOperationConfirmation;
import 'pdf_preview_pane.dart';
import 'quote_sections_editor.dart';
import 'shortcuts.dart';
import 'team_page.dart' show PickDate, pickDateWithDialog;
import 'typeahead_field.dart';

/// Largeur à partir de laquelle l'aperçu PDF se place à droite du formulaire.
const double previewBesideWidth = 1000;

const _msgNoAccess =
    'Seuls le Directeur et le Chargé des finances peuvent créer ou modifier '
    'un document.';
const _msgCancelled =
    'Ce document est annulé : il ne peut plus être modifié, ni copié ni '
    'transformé.';
const _msgNumberFirst = 'Saisissez le premier numéro.';
const _msgNumber = 'Saisissez le numéro.';
const _msgNumberPending = 'Le numéro est en cours de proposition.';
const _msgClientRequired = 'Indiquez le client.';

/// Résultat d'un formulaire fermé par l'envoi : la fin de l'écriture (qui, hors
/// ligne, n'arrive qu'au retour du réseau) et, quand le serveur a déjà
/// répondu, l'identifiant.
class _Saved {
  _Saved({
    required this.done,
    required this.label,
    this.id,
    this.changed = true,
  });

  final Future<String> done;
  final String label;
  String? id;

  /// Faux quand rien n'a changé : rien n'a été écrit.
  final bool changed;
}

/// Annonce un document confié à Firestore. Si l'appareil n'en garde pas de
/// copie ([DocumentOutbox.keeps]), le message le dit et reste plus longtemps :
/// fermer l'application pourrait le perdre.
void confirmDocument(
  ScaffoldMessengerState? messenger,
  DocumentRepository documents,
  String? docId,
  String text,
) {
  if (docId == null || documents.outbox.keeps(docId)) {
    showOperationConfirmation(messenger, text);
    return;
  }
  showOperationConfirmation(
    messenger,
    '$text $msgDocumentNotKept',
    duration: const Duration(seconds: 10),
  );
}

const msgDocumentNotKept =
    "Ce document n'est pas gardé sur l'appareil : ne fermez pas l'application "
    "avant l'envoi, ou exportez le PDF.";

/// Ouvre le formulaire d'un document : création, ou modification si [editing],
/// ou création préremplie par [template] (transformation, copie).
///
/// Le formulaire se ferme quand l'écriture est remise à Firestore (`onSent`),
/// sans attendre le serveur ; un refus plus tardif s'affiche par le messager de
/// l'écran qui l'a ouvert. [onWritten] reçoit la fin de l'écriture.
///
/// Renvoie l'identifiant du document enregistré, **dès la remise du lot à
/// Firestore** (même hors ligne, sans attendre le serveur) : celui de
/// [editing], ou celui du nouveau document. `null` seulement si la saisie est
/// abandonnée. [onWritten] reçoit la fin de l'écriture, au serveur : elle
/// peut venir bien plus tard hors ligne.
///
/// [currencyLocked] : la facture a un paiement actif, sa devise ne change plus.
Future<String?> showDocumentForm(
  BuildContext context, {
  required DocType type,
  Document? editing,
  Document? template,
  required Member me,
  required String workspaceId,
  required DocumentRepository documents,
  required DirectoryRepository directory,
  required OrganizationRepository organizations,
  PickDate? pickDate,
  PdfViewBuilder? previewBuilder,
  DateTime Function() now = DateTime.now,
  void Function(Future<String> written)? onWritten,
  bool currencyLocked = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final saved = await Navigator.of(context).push<_Saved>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => DocumentFormPage(
        type: editing?.type ?? type,
        editing: editing,
        template: template,
        me: me,
        workspaceId: workspaceId,
        documents: documents,
        directory: directory,
        organizations: organizations,
        pickDate: pickDate,
        previewBuilder: previewBuilder,
        now: now,
        currencyLocked: currencyLocked,
      ),
    ),
  );
  if (saved == null) return null;
  if (saved.changed) {
    final feminine = (editing?.type ?? type) != DocType.quote;
    final done = editing == null ? 'enregistré' : 'modifié';
    confirmDocument(
      messenger,
      documents,
      editing?.id ?? saved.id,
      '${saved.label} $done${feminine ? 'e' : ''}.',
    );
    reportOperationFailure(
      saved.done,
      messenger,
      label: saved.label,
      // « enregistré » (et non « enregistrée ») : le motif seul est affiché.
      done: 'enregistré',
      subject: 'Le document',
    );
  }
  onWritten?.call(saved.done);
  return editing?.id ?? saved.id;
}

/// Page du formulaire d'un document, avec l'aperçu PDF.
class DocumentFormPage extends StatefulWidget {
  const DocumentFormPage({
    required this.type,
    required this.me,
    required this.workspaceId,
    required this.documents,
    required this.directory,
    required this.organizations,
    this.editing,
    this.template,
    this.pickDate,
    this.previewBuilder,
    this.now = DateTime.now,
    this.currencyLocked = false,
    super.key,
  });

  final DocType type;
  final Document? editing, template;
  final Member me;
  final String workspaceId;
  final DocumentRepository documents;
  final DirectoryRepository directory;
  final OrganizationRepository organizations;
  final PickDate? pickDate;
  final PdfViewBuilder? previewBuilder;
  final DateTime Function() now;
  final bool currencyLocked;

  @override
  State<DocumentFormPage> createState() => _DocumentFormPageState();
}

class _DocumentFormPageState extends State<DocumentFormPage> {
  late final bool _allowed = widget.me.can(
    Permission.manageDocuments,
    widget.now(),
  );

  Document? get _base => widget.editing ?? widget.template;
  bool get _isEditing => widget.editing != null;
  bool get _isQuote => widget.type == DocType.quote;
  bool get _isInvoice => widget.type == DocType.invoice;

  /// Document annulé : lecture seule.
  bool get _cancelledEditing => widget.editing?.status == DocStatus.cancelled;

  /// Un annulé ne se copie ni ne se transforme.
  bool get _cancelledTemplate => widget.template?.status == DocStatus.cancelled;
  bool get _readOnly => _cancelledEditing || _cancelledTemplate;

  final _number = TextEditingController();
  final _client = TextEditingController();
  final _title = TextEditingController();
  final _subject = TextEditingController();
  final _intro = TextEditingController();
  final _footnote = TextEditingController();
  final _deposit = TextEditingController();
  final _delay = TextEditingController();
  final _warranty = TextEditingController();
  final _discount = TextEditingController();
  late final LinesController _lines;
  late final SectionsController _sections;

  late Currency _currency;

  /// La devise a été changée alors que des prix étaient saisis.
  bool _currencySwitched = false;
  late int _dateMs;
  int? _validUntilMs;

  /// Échéance facultative, pour une facture seulement.
  int? _dueMs;
  String? _clientId;
  bool _discountOn = false;

  /// Le bloc des conditions s'ouvre déplié si l'une est remplie.
  bool _conditionsOpen = false;
  late bool _showWords;
  bool _showWordsTouched = false;

  /// Le numéro tel que la dernière proposition l'a écrit ; tant que le champ
  /// le porte encore, un changement de date en propose un autre.
  String? _lastSuggested;
  bool _numberLoading = false;
  int _suggestSeq = 0;
  String? _createdId;
  String? _numberTaken;
  bool _suggestionFailed = false;
  bool _clientEdited = false;

  bool _dirty = false;
  bool _programmatic = false;
  bool _saving = false;
  bool _sent = false;
  String? _error;
  final _done = Completer<String>();

  List<Client> _clients = const [];
  List<Article> _articles = const [];
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final PdfInputsSource _source = PdfInputsSource(
    organizations: widget.organizations,
    directory: widget.directory,
    workspaceId: widget.workspaceId,
  );
  final _watched = <TextEditingController, String>{};

  @override
  void initState() {
    super.initState();
    // Le profil et les réglages se lisent dès l'ouverture : l'aperçu dit s'ils manquent.
    _source.start();
    final b = _base;
    _currency = b?.currency ?? Currency.cdf;
    _dateMs = b?.dateMs ?? _todayMs();
    _validUntilMs = b?.validUntilMs;
    _dueMs = b?.dueMs;
    _clientId = b?.clientId;
    _client.text = b?.clientName ?? '';
    _number.text = b?.number ?? '';
    _title.text = b?.title ?? (_isQuote ? defaultQuoteTitle : '');
    _subject.text = b?.subject ?? '';
    _intro.text = b?.intro ?? '';
    _footnote.text = b?.footnote ?? '';
    _deposit.text = b?.deposit ?? '';
    _delay.text = b?.delay ?? '';
    _warranty.text = b?.warranty ?? '';
    _conditionsOpen = [
      _deposit,
      _delay,
      _warranty,
    ].any((c) => c.text.trim().isNotEmpty);
    _showWords = b?.showWords ?? true;
    if (b != null && b.discountCents > 0) {
      _discountOn = true;
      _discount.text = plainAmount(b.discountCents);
    }
    _lines = LinesController(
      initial: _isQuote ? const [] : b?.lines ?? const [],
      blankRows: !_isQuote && (b == null || b.lines.isEmpty) ? 1 : 0,
    );
    _sections = SectionsController(
      initial: _isQuote ? b?.sections ?? const [] : const [],
      startWithOne: _isQuote,
    );

    for (final c in [
      _number,
      _client,
      _title,
      _subject,
      _intro,
      _footnote,
      _deposit,
      _delay,
      _warranty,
      _discount,
    ]) {
      _watched[c] = c.text;
      c.addListener(() => _textChanged(c));
    }
    _lines.addListener(_userChanged);
    _sections.addListener(_userChanged);

    if (!_allowed) return;
    _subscribe();
    if (!_isEditing && (b == null || b.number.trim().isEmpty)) {
      _suggest(initial: true);
    }
  }

  void _subscribe() {
    final ws = widget.workspaceId;
    _subscriptions.add(
      widget.directory
          .watchClients(ws)
          .listen(
            // Une facture va à un client : pas aux tiers seulement fournisseurs.
            (Loaded<List<Client>> l) => setState(
              () => _clients = [
                for (final c in l.value)
                  if (c.kind != ClientKind.supplier) c,
              ],
            ),
            onError: (Object _) {},
          ),
    );
    _subscriptions.add(
      widget.directory
          .watchArticles(ws)
          .listen(
            (Loaded<List<Article>> l) => setState(() => _articles = l.value),
            onError: (Object _) {},
          ),
    );
    _subscriptions.add(
      widget.directory.watchSettings(ws).listen((s) {
        setState(() {
          if (!_isEditing && widget.template == null && !_showWordsTouched) {
            _showWords = s.showWordsDefault;
          }
        });
      }, onError: (Object _) {}),
    );
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    for (final c in [
      _number,
      _client,
      _title,
      _subject,
      _intro,
      _footnote,
      _deposit,
      _delay,
      _warranty,
      _discount,
    ]) {
      c.dispose();
    }
    _lines.dispose();
    _sections.dispose();
    _source.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ Dates

  /// Aujourd'hui selon le calendrier d'ici, à minuit UTC.
  int _todayMs() => dayStart(widget.now().toLocal()).millisecondsSinceEpoch;

  static DateTime _utc(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);

  static String _day(int ms) => formatDay(_utc(ms));

  /// Le sélecteur rend un jour local : on n'en garde que l'année, le mois et le
  /// jour, posés à minuit UTC. Jamais de `.toLocal()` sur une date stockée.
  static int _fromPicked(DateTime picked) => DateTime.utc(
    picked.year,
    picked.month,
    picked.day,
  ).millisecondsSinceEpoch;

  Future<int?> _pick(int initialMs, String help) async {
    final d = _utc(initialMs);
    final picked = await (widget.pickDate ?? pickDateWithDialog)(
      context,
      initial: DateTime(d.year, d.month, d.day),
      help: help,
    );
    return picked == null ? null : _fromPicked(picked);
  }

  Future<void> _pickDate() async {
    final ms = await _pick(_dateMs, 'Date du document');
    if (ms == null || !mounted || ms == _dateMs) return;
    setState(() {
      _dateMs = ms;
      _dirty = true;
    });
    // Un nouveau jour peut changer d'année, donc de numéro proposé.
    if (!_isEditing &&
        (_numberLoading ||
            _number.text.trim().isEmpty ||
            _number.text == _lastSuggested)) {
      _suggest();
    }
  }

  Future<void> _pickValidUntil() async {
    final ms = await _pick(_validUntilMs ?? _dateMs, 'Date de validité');
    if (ms == null || !mounted) return;
    setState(() {
      _validUntilMs = ms;
      _dirty = true;
    });
  }

  Future<void> _pickDue() async {
    final ms = await _pick(_dueMs ?? _dateMs, 'Échéance de la facture');
    if (ms == null || !mounted || ms == _dueMs) return;
    setState(() {
      _dueMs = ms;
      _dirty = true;
    });
  }

  // ----------------------------------------------------------------- Numéro

  Future<void> _suggest({bool initial = false}) async {
    final asked = _dateMs;
    final seq = ++_suggestSeq;
    if (initial) {
      _numberLoading = true;
    } else {
      setState(() => _numberLoading = true);
    }
    String? n;
    try {
      n = await widget.documents.suggestNumber(
        widget.workspaceId,
        widget.type,
        asked,
      );
    } catch (_) {
      n = null;
    }
    // Une réponse périmée (la date a changé entre-temps) est ignorée : la
    // dernière demande décide.
    if (!mounted || seq != _suggestSeq) return;
    setState(() {
      _numberLoading = false;
      _suggestionFailed = n == null;
      // Jamais « 1 » par défaut : sans proposition, le champ reste vide et la
      // personne saisit le numéro.
      final untouched =
          _number.text.trim().isEmpty || _number.text == _lastSuggested;
      if (n != null && untouched && asked == _dateMs) {
        _programmatic = true;
        _number.text = n;
        _programmatic = false;
        _lastSuggested = n;
        _numberTaken = null;
      }
    });
  }

  // ------------------------------------------------------------ Écouteurs

  void _textChanged(TextEditingController c) {
    final text = c.text;
    if (_watched[c] == text) return;
    _watched[c] = text;
    if (!_programmatic) _dirty = true;
    if (c == _number) _numberTaken = null;
    if (c == _client && !_programmatic) _clientEdited = true;
    if (mounted) setState(() {});
  }

  void _userChanged() {
    _dirty = true;
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- Document

  Document _blank() => Document(
    id: '',
    type: widget.type,
    number: '',
    dateMs: _dateMs,
    currency: _currency,
    clientId: null,
    clientName: '',
    lines: const [],
    sections: const [],
    title: '',
    subject: '',
    intro: '',
    validUntilMs: null,
    dueMs: null,
    discountCents: 0,
    showWords: true,
    footnote: '',
    sourceDocId: null,
    status: widget.type == DocType.invoice ? DocStatus.pending : DocStatus.sent,
    totalCents: 0,
    createdByUid: widget.me.uid,
    createdByName: widget.me.displayName,
    createdAsInterim: false,
    createdAt: null,
    updatedAt: null,
    lastAuditId: null,
    rev: 0,
  );

  /// Le document tel que la saisie le décrit. Les lignes illisibles en sont
  /// absentes (le formulaire refuse alors d'enregistrer) ; une remise trop
  /// grande y vaut zéro, pour que les totaux restent sensés.
  Document _document() {
    final c = _currency;
    final base = (_base ?? _blank()).copyWith(
      number: _number.text.trim(),
      dateMs: _dateMs,
      currency: c,
      clientId: _clientId,
      clientName: _client.text.trim(),
      lines: _isQuote ? const [] : _lines.lines(c),
      sections: _isQuote ? _sections.build(c) : const [],
      title: _isQuote ? _title.text.trim() : '',
      subject: _isQuote ? _subject.text.trim() : '',
      intro: _isQuote ? _intro.text.trim() : '',
      validUntilMs: _isQuote ? _validUntilMs : null,
      dueMs: _isInvoice ? _dueMs : null,
      discountCents: 0,
      showWords: _showWords,
      footnote: _footnote.text.trim(),
      deposit: _deposit.text.trim(),
      delay: _delay.text.trim(),
      warranty: _warranty.text.trim(),
    );
    if (_isQuote) return base.copyWith(totalCents: computedTotalCents(base));
    final subtotal = subtotalCents(base);
    final discount = _discountValue(subtotal) ?? 0;
    final withDiscount = base.copyWith(discountCents: discount);
    return withDiscount.copyWith(totalCents: computedTotalCents(withDiscount));
  }

  /// Remise saisie si elle est utilisable (positive, au plus le sous-total).
  int? _discountValue(int subtotal) {
    if (!_discountOn) return null;
    final v = parseAmount(_discount.text, _currency);
    return v != null && v <= subtotal ? v : null;
  }

  // ------------------------------------------------------------- Contrôles

  /// Une proposition de numéro est en route et le champ n'a pas été touché :
  /// enregistrer maintenant stockerait un numéro périmé.
  bool get _numberPending =>
      !_isEditing &&
      _numberLoading &&
      (_number.text.trim().isEmpty || _number.text == _lastSuggested);

  String? _numberError() {
    if (_numberTaken != null) return _numberTaken;
    final t = _number.text.trim();
    if (t.isEmpty) {
      if (_numberLoading) return null;
      return _isEditing ? _msgNumber : _msgNumberFirst;
    }
    if (t.length > maxNumberLength) {
      return 'Le numéro ne peut pas dépasser $maxNumberLength caractères.';
    }
    // Un ancien numéro reste valable tant qu'on ne le change pas.
    if (!usesOfficialNumber(widget.type) ||
        t == widget.editing?.number.trim()) {
      return null;
    }
    return officialNumberProblem(t, _dateMs);
  }

  /// L'échéance peut précéder la facture parce qu'on l'a choisie ainsi, ou
  /// parce que la date de la facture a été avancée ensuite.
  String? _dueError() {
    final due = _dueMs;
    return _isInvoice && due != null && due < _dateMs
        ? DocumentInvalid(DocumentIssue.badDueDate).messageFr
        : null;
  }

  String? _clientError() {
    final t = _client.text.trim();
    if (t.length > maxClientNameLength) {
      return 'Le nom du client ne peut pas dépasser $maxClientNameLength '
          'caractères.';
    }
    if (!_isQuote && t.isEmpty) return _msgClientRequired;
    return null;
  }

  String? _moneyError(
    TextEditingController c,
    bool on, {
    required int limit,
    required String over,
  }) {
    if (!on || c.text.trim().isEmpty) return null;
    final e = amountError(c.text, _currency);
    if (e != null) return e;
    final v = parseAmount(c.text, _currency)!;
    return v > limit ? '$over (${formatMoney(limit, _currency)}).' : null;
  }

  String? _discountError(Document d) => _moneyError(
    _discount,
    _discountOn,
    limit: subtotalCents(d),
    over: 'La remise dépasse le sous-total',
  );

  String? _totalError(Document d) => d.totalCents > maxAmountCents
      ? 'Le total dépasse le maximum autorisé '
            '(${formatMoney(maxAmountCents, _currency)}).'
      : null;

  /// Conditions de l'offre : champ, clé, libellé et début du message d'erreur.
  late final _conditions = [
    (_deposit, 'doc-deposit', 'Acompte', "L'acompte"),
    (_delay, 'doc-delay', "Délai d'exécution", "Le délai d'exécution"),
    (_warranty, 'doc-warranty', 'Garantie', 'La garantie'),
  ];

  static String? _conditionError(TextEditingController c, String subject) =>
      c.text.trim().length > maxConditionLength
      ? '$subject ne peut pas dépasser $maxConditionLength caractères.'
      : null;

  String? _textsError() {
    if (_isQuote) {
      if (_title.text.trim().length > maxTitleLength) {
        return 'Le titre ne peut pas dépasser $maxTitleLength caractères.';
      }
      if (_subject.text.trim().length > maxSubjectLength) {
        return "L'objet ne peut pas dépasser $maxSubjectLength caractères.";
      }
      if (_intro.text.trim().length > maxIntroLength) {
        return "L'introduction ne peut pas dépasser $maxIntroLength "
            'caractères.';
      }
    }
    for (final (c, _, _, subject) in _conditions) {
      if (_conditionError(c, subject) case final error?) return error;
    }
    if (_footnote.text.trim().length > maxFootnoteLength) {
      return 'La mention ne peut pas dépasser $maxFootnoteLength caractères.';
    }
    return null;
  }

  bool get _hasPrices {
    final lines = _isQuote
        ? _sections.sections.expand((s) => s.lines.drafts)
        : _lines.drafts;
    return lines.any((l) => l.price.text.trim().isNotEmpty);
  }

  String? _linesError() {
    if (_isQuote) return _sections.firstProblem(_currency);
    if (_lines.filled == 0) return 'Ajoutez au moins une ligne.';
    return _lines.firstProblem(_currency);
  }

  /// Ce qui empêche d'enregistrer, dans l'ordre de l'écran ; `null` si tout va.
  String? _firstProblem(Document d) {
    final lines = _linesError();
    return (_numberPending ? _msgNumberPending : null) ??
        _numberError() ??
        _dueError() ??
        _clientError() ??
        _textsError() ??
        lines ??
        _discountError(d) ??
        _totalError(d) ??
        _domainError(d);
  }

  /// Dernier filet : le contrôle du domaine, celui du dépôt et des règles.
  String? _domainError(Document d) {
    final issue = validate(d);
    return issue == null ? null : DocumentInvalid(issue).messageFr;
  }

  // ---------------------------------------------------------- Enregistrement

  void _onSent() {
    if (_sent) return;
    _sent = true;
    if (!mounted) return;
    final b = widget.editing;
    final number = _number.text.trim();
    _closeWith(
      _Saved(
        done: _done.future,
        label: '${_typeLabel(widget.type)} n° $number',
        id: b?.id ?? _createdId,
      ),
    );
  }

  /// Ferme **cette** page, même si l'aperçu est ouvert par-dessus.
  void _closeWith<T>([T? result]) {
    final route = _route;
    final navigator = Navigator.of(context);
    if (route == null || route.isCurrent) {
      navigator.pop(result);
    } else if (route.isActive) {
      navigator.removeRoute(route, result);
    }
  }

  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  static String _typeLabel(DocType t) => switch (t) {
    DocType.invoice => 'Facture',
    DocType.proforma => 'Facture pro forma',
    DocType.quote => 'Devis',
  };

  Future<void> _save() async {
    if (_saving || _readOnly || !_allowed) return;
    final draft = _document();
    if (_firstProblem(draft) != null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final String id;
      final before = widget.editing;
      if (before == null) {
        id = await widget.documents.create(
          widget.workspaceId,
          widget.me,
          draft,
          onSent: _onSent,
          onCreated: (created) => _createdId = created,
        );
      } else {
        await widget.documents.update(
          widget.workspaceId,
          widget.me,
          before,
          draft,
          onSent: _onSent,
        );
        id = before.id;
      }
      if (_sent) {
        if (!_done.isCompleted) _done.complete(id);
      } else if (mounted) {
        // Rien à écrire : aucun changement.
        _closeWith(
          _Saved(done: Future.value(id), label: '', id: id, changed: false),
        );
      }
    } catch (e) {
      if (_sent) {
        if (!_done.isCompleted) {
          _done.completeError(DocumentException(documentErrorMessage(e)));
        }
      } else if (mounted) {
        setState(() {
          _saving = false;
          if (e is NumberTaken) {
            _numberTaken = e.messageFr;
          } else {
            _error = documentErrorMessage(e);
          }
        });
      }
    }
  }

  Future<void> _close() async {
    if (_saving) return;
    if (_dirty && !_readOnly && !await confirmDiscard(context)) return;
    if (mounted) _closeWith<_Saved>();
  }

  // ------------------------------------------------------------------ Aperçu

  Future<Uint8List> _buildPdf(Document d) async {
    final inputs = await _source.current();
    return buildDocumentPdf(
      doc: d,
      org: inputs.org,
      branding: inputs.branding,
      settings: inputs.settings,
      // Toujours un brouillon : le filigrane « BROUILLON » (et seulement la
      // marque d'annulation pour un document annulé).
      draft: true,
    );
  }

  void _openPreview() {
    final doc = _document();
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Aperçu')),
          body: ListenableBuilder(
            listenable: _source,
            builder: (context, _) => Column(
              children: [
                if (!_source.snapshot.complete)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      "Aperçu provisoire : une partie du profil ou des "
                      'réglages n\'a pas pu être lue. Le PDF final peut '
                      'différer.',
                      key: Key('preview-incomplete-note'),
                    ),
                  ),
                Expanded(
                  child: PdfPreviewPane(
                    key: ValueKey(_source.version),
                    document: doc,
                    buildPdf: _buildPdf,
                    viewBuilder: widget.previewBuilder ?? printingViewBuilder,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------- UI

  String get _heading {
    final e = widget.editing;
    if (e != null) {
      return switch (widget.type) {
        DocType.invoice => 'Modifier la facture n° ${e.number}',
        DocType.proforma => 'Modifier la facture pro forma n° ${e.number}',
        DocType.quote => 'Modifier le devis n° ${e.number}',
      };
    }
    return switch (widget.type) {
      DocType.invoice => 'Nouvelle facture',
      DocType.proforma => 'Nouvelle facture pro forma',
      DocType.quote => 'Nouveau devis',
    };
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return Scaffold(
        appBar: AppBar(title: Text(_heading)),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(_msgNoAccess, key: Key('document-no-access')),
          ),
        ),
      );
    }
    final doc = _document();
    return PopScope(
      canPop: !_saving && !(_dirty && !_readOnly),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        await _close();
      },
      child: AppShortcuts(
        onSave: _save,
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              key: const Key('doc-close'),
              tooltip: 'Fermer le formulaire',
              icon: const Icon(Icons.close),
              onPressed: _saving ? null : _close,
            ),
            title: Text(_heading),
          ),
          body: LayoutBuilder(
            builder: (context, c) {
              final wide = c.maxWidth >= previewBesideWidth;
              final form = _formBody(doc);
              if (!wide) return form;
              return Row(
                children: [
                  Expanded(flex: 5, child: form),
                  const VerticalDivider(width: 1),
                  Expanded(
                    flex: 4,
                    child: ListenableBuilder(
                      listenable: _source,
                      builder: (context, _) => Column(
                        children: [
                          if (!_source.snapshot.complete)
                            const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text(
                                'Aperçu provisoire : une partie du profil ou '
                                "des réglages n'a pas pu être lue. Le PDF final "
                                'peut différer.',
                                key: Key('preview-incomplete-note'),
                              ),
                            ),
                          Expanded(
                            child: SizedBox.expand(
                              key: const Key('pdf-preview-pane'),
                              // Relue quand le profil ou les réglages arrivent.
                              child: PdfPreviewPane(
                                key: ValueKey(_source.version),
                                document: doc,
                                buildPdf: _buildPdf,
                                viewBuilder:
                                    widget.previewBuilder ??
                                    printingViewBuilder,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          bottomNavigationBar: _bottomBar(doc),
        ),
      ),
    );
  }

  Widget _gap([double h = 12]) => SizedBox(height: h);

  Widget _formBody(Document doc) {
    final en = !_readOnly && !_saving;
    final theme = Theme.of(context);
    final numberError = _numberError();
    final ce = _clientError();
    final clientError =
        ce == _msgClientRequired && !_clientEdited && !_isEditing ? null : ce;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
          key: const Key('document-form-scroll'),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_readOnly)
                Card(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      _msgCancelled,
                      key: const Key('document-cancelled'),
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              TextFormField(
                key: const Key('doc-number'),
                controller: _number,
                enabled: en,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Numéro',
                  hintText: usesOfficialNumber(widget.type)
                      ? officialNumberExample(_dateMs)
                      : null,
                  helperText: _numberLoading
                      ? 'Recherche du numéro…'
                      : _suggestionFailed && !_isEditing
                      ? 'Aucun numéro précédent trouvé : saisissez-le.'
                      : null,
                  errorText: numberError,
                  errorMaxLines: 10,
                  border: const OutlineInputBorder(),
                ),
              ),
              _gap(),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    key: const Key('doc-date'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 56),
                    ),
                    onPressed: en ? _pickDate : null,
                    icon: const Icon(Icons.event),
                    label: Text('Date : ${_day(_dateMs)}'),
                  ),
                  SegmentedButton<Currency>(
                    key: const Key('doc-currency'),
                    showSelectedIcon: false,
                    segments: [
                      for (final c in Currency.values)
                        ButtonSegment(value: c, label: Text(c.code)),
                    ],
                    selected: {_currency},
                    onSelectionChanged: en && !widget.currencyLocked
                        ? (s) => setState(() {
                            _currency = s.first;
                            _currencySwitched = _hasPrices;
                            _dirty = true;
                          })
                        : null,
                  ),
                ],
              ),
              if (widget.currencyLocked) ...[
                const SizedBox(height: 8),
                const Text(
                  'La devise ne change plus : cette facture a déjà un paiement.',
                  key: Key('doc-currency-locked'),
                ),
              ],
              if (_currencySwitched && _hasPrices) ...[
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Les prix saisis ne sont pas convertis : ils sont '
                    'maintenant en ${_currency.code}.',
                    key: const Key('doc-currency-notice'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
              if (_isInvoice) ..._dueField(en),
              _gap(),
              TypeaheadField<Client>(
                key: const Key('doc-client'),
                controller: _client,
                options: en ? _clients : const [],
                labelOf: (c) => c.name,
                // Choisir un client du répertoire retient son identifiant ;
                // retaper son nom l'oublie : le dépôt retrouve ou crée le
                // client à l'enregistrement.
                onPicked: (c) => setState(() {
                  _clientId = c.id;
                  _clientEdited = true;
                  _dirty = true;
                }),
                onTextEdited: (_) => setState(() {
                  _clientId = null;
                  _clientEdited = true;
                  _dirty = true;
                }),
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: _isQuote
                      ? 'Client (facultatif)'
                      : 'Organisation, Monsieur, Madame',
                  errorText: clientError,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                  enabled: en,
                ),
              ),
              if (_isQuote) ..._quoteHeader(en),
              _gap(20),
              Text(
                _isQuote ? 'Rubriques et articles' : 'Lignes',
                style: theme.textTheme.titleMedium,
              ),
              _gap(4),
              if (!_isEditing && !_readOnly) ...[
                Text(
                  'Le code QR rend publics les lignes et les prix de ce '
                  'document.',
                  key: const Key('doc-public-note'),
                  style: theme.textTheme.bodySmall,
                ),
                _gap(8),
              ],
              if (_isQuote)
                QuoteSectionsEditor(
                  controller: _sections,
                  currency: _currency,
                  articles: _articles,
                  enabled: en,
                )
              else
                LineEditor(
                  controller: _lines,
                  currency: _currency,
                  articles: _articles,
                  enabled: en,
                  canAdd: _lines.drafts.length < maxDocLines,
                ),
              if (!_isQuote) ..._totals(doc, en),
              _gap(),
              SwitchListTile(
                key: const Key('doc-words'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Écrire le montant en lettres'),
                value: _showWords,
                onChanged: en
                    ? (v) => setState(() {
                        _showWords = v;
                        _showWordsTouched = true;
                        _dirty = true;
                      })
                    : null,
              ),
              _gap(4),
              _conditionsBlock(en),
              _gap(4),
              TextFormField(
                key: const Key('doc-footnote'),
                controller: _footnote,
                enabled: en,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: 'Mention libre (facultatif)',
                  errorText: _footnote.text.trim().length > maxFootnoteLength
                      ? 'La mention ne peut pas dépasser $maxFootnoteLength '
                            'caractères.'
                      : null,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              _gap(24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _conditionsBlock(bool en) => ExpansionTile(
    key: const Key('doc-conditions'),
    tilePadding: EdgeInsets.zero,
    childrenPadding: const EdgeInsets.only(top: 8),
    // Les champs gardent leur texte et leur erreur, même repliés.
    maintainState: true,
    initiallyExpanded: _conditionsOpen,
    title: const Text('Conditions (facultatif)'),
    children: [
      for (final (c, key, label, subject) in _conditions)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextFormField(
            key: Key(key),
            controller: c,
            enabled: en,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: label,
              errorText: _conditionError(c, subject),
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
    ],
  );

  List<Widget> _dueField(bool en) {
    final due = _dueMs;
    final error = _dueError();
    return [
      _gap(),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            key: const Key('doc-due'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 56)),
            onPressed: en ? _pickDue : null,
            icon: const Icon(Icons.event_available),
            label: Text(
              due == null
                  ? 'Échéance (facultative) : sinon $defaultDueDays jours'
                  : 'Échéance : ${_day(due)}',
            ),
          ),
          if (due != null && en)
            IconButton(
              key: const Key('doc-due-clear'),
              tooltip: "Retirer l'échéance",
              icon: const Icon(Icons.clear),
              onPressed: () => setState(() {
                _dueMs = null;
                _dirty = true;
              }),
            ),
        ],
      ),
      if (error != null) ...[
        const SizedBox(height: 4),
        Semantics(
          liveRegion: true,
          child: Text(
            error,
            key: const Key('doc-due-error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
    ];
  }

  List<Widget> _quoteHeader(bool en) => [
    _gap(),
    TextFormField(
      key: const Key('doc-title'),
      controller: _title,
      enabled: en,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Titre',
        hintText: defaultQuoteTitle,
        errorText: _title.text.trim().length > maxTitleLength
            ? 'Le titre ne peut pas dépasser $maxTitleLength caractères.'
            : null,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    ),
    _gap(),
    TextFormField(
      key: const Key('doc-subject'),
      controller: _subject,
      enabled: en,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: 'Objet (facultatif)',
        errorText: _subject.text.trim().length > maxSubjectLength
            ? "L'objet ne peut pas dépasser $maxSubjectLength caractères."
            : null,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    ),
    _gap(),
    TextFormField(
      key: const Key('doc-intro'),
      controller: _intro,
      enabled: en,
      minLines: 2,
      maxLines: 5,
      decoration: InputDecoration(
        labelText: 'Introduction (facultatif)',
        errorText: _intro.text.trim().length > maxIntroLength
            ? "L'introduction ne peut pas dépasser $maxIntroLength "
                  'caractères.'
            : null,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    ),
    _gap(),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          key: const Key('doc-valid-until'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 56)),
          onPressed: en ? _pickValidUntil : null,
          icon: const Icon(Icons.event_available),
          label: Text(
            _validUntilMs == null
                ? 'Date de validité (facultatif)'
                : 'Valable jusqu’au ${_day(_validUntilMs!)}',
          ),
        ),
        if (_validUntilMs != null && en)
          IconButton(
            key: const Key('doc-valid-until-clear'),
            tooltip: 'Retirer la date de validité',
            icon: const Icon(Icons.clear),
            onPressed: () => setState(() {
              _validUntilMs = null;
              _dirty = true;
            }),
          ),
      ],
    ),
  ];

  List<Widget> _totals(Document doc, bool en) {
    final theme = Theme.of(context);
    final c = _currency;
    final subtotal = subtotalCents(doc);
    final totalError = _totalError(doc);

    Widget optional({
      required Key switchKey,
      required Key fieldKey,
      required String title,
      required String label,
      required bool on,
      required ValueChanged<bool> onChanged,
      required TextEditingController controller,
      required String? error,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: switchKey,
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          value: on,
          onChanged: en ? onChanged : null,
        ),
        if (on)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextFormField(
              key: fieldKey,
              controller: controller,
              enabled: en,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '$label (${c.code})',
                errorText: error,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
      ],
    );

    Widget row(String label, int cents, {Key? key, bool bold = false}) {
      final style = bold
          ? theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)
          : theme.textTheme.bodyLarge;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(label, style: style)),
            const SizedBox(width: 12),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(formatMoney(cents, c), key: key, style: style),
              ),
            ),
          ],
        ),
      );
    }

    return [
      const Divider(height: 24),
      optional(
        switchKey: const Key('doc-discount-switch'),
        fieldKey: const Key('doc-discount'),
        title: 'Remise',
        label: 'Montant de la remise',
        on: _discountOn,
        onChanged: (v) => setState(() {
          _discountOn = v;
          _dirty = true;
        }),
        controller: _discount,
        error: _discountError(doc),
      ),
      row('Sous-total', subtotal, key: const Key('total-subtotal')),
      if (doc.discountCents > 0)
        row('Remise', -doc.discountCents, key: const Key('total-discount')),
      row('Total', doc.totalCents, key: const Key('total-total'), bold: true),
      if (totalError != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            totalError,
            key: const Key('total-error'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
    ];
  }

  Widget _bottomBar(Document doc) {
    final problem = _firstProblem(doc);
    final canSave = !_saving && !_readOnly && problem == null;
    final theme = Theme.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final wide = MediaQuery.sizeOf(context).width >= previewBesideWidth;
    return Material(
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    _error!,
                    key: const Key('form-error'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              if (problem != null && !_readOnly && !keyboard)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Pour enregistrer : $problem',
                    key: const Key('form-problem'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    'Total : ${formatMoney(doc.totalCents, _currency)}',
                    key: const Key('bar-total'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (!wide)
                    OutlinedButton.icon(
                      key: const Key('doc-preview'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: _saving ? null : _openPreview,
                      icon: const Icon(Icons.visibility_outlined),
                      label: const Text('Aperçu'),
                    ),
                  TextButton(
                    key: const Key('doc-cancel'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: _saving ? null : _close,
                    child: Text(_readOnly ? 'Fermer' : 'Annuler'),
                  ),
                  if (!_readOnly)
                    withShortcutHint(
                      'S',
                      FilledButton(
                        key: const Key('doc-save'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: canSave ? _save : null,
                        child: _saving
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Enregistrer'),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
