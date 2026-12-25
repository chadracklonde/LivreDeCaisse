import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/organization_repository.dart';
import '../domain/book.dart';
import '../domain/document_report.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import '../domain/report.dart';
import '../domain/report_wording.dart';
import '../domain/role.dart';
import '../export/csv.dart';
import '../export/file_actions.dart';
import '../export/report_sheets.dart';
import '../export/xlsx.dart';
import '../pdf/pdf_inputs.dart';
import '../pdf/report_pdf.dart';
import 'offline_notice.dart' show msgNotReceived;
import 'pdf_export.dart';
import 'team_page.dart' show PickDate;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

const _msgClosed = 'Les rapports ne vous sont plus accessibles.';
const _msgReadFailed = "Le rapport n'a pas pu être lu. Réessayez.";
const _msgQuota =
    'Limite gratuite du jour atteinte. Le rapport pourra être lu demain.';
const _msgNoBooks =
    "La liste de vos livres est vide pour le moment : le rapport n'a pas été "
    'lu. Réessayez.';
const _msgFileFailed = "Le fichier n'a pas pu être préparé. Réessayez.";
const _msgDownloaded =
    "Le partage n'est pas possible ici : le fichier a été téléchargé.";

/// Au-delà, la lecture de la caisse demande une confirmation (décision D7).
const _monthsWithoutWarning = 12;

/// Au-delà, la lecture de la caisse demande une confirmation : la limite
/// gratuite du jour est commune à toute la radio.
const _operationsWithoutWarning = 3000;

enum _Kind {
  day('Jour'),
  month('Mois'),
  year('Année'),
  custom('Période');

  const _Kind(this.label);

  final String label;
}

/// Une seule chose à la fois : pas de seconde lecture ni de second fichier.
enum _Work { none, asking, reading, exporting }

/// Rapport affiché : de caisse ou de pièces, et l'heure de sa lecture. Les
/// fichiers portent cette heure : ce sont ces chiffres-là qu'ils contiennent.
class _Result {
  const _Result.cash(this.books, this.readAt) : documents = null;
  const _Result.documents(DocumentReport this.documents, this.readAt)
    : books = const [];

  final List<BookReport> books;
  final DocumentReport? documents;

  /// Heure de l'appareil.
  final DateTime readAt;

  ReportPeriod get period => documents?.period ?? books.first.period;
  bool get partial => documents?.partial ?? books.any((b) => b.partial);

  String fileName(ExportFormat format) {
    final kind = documents == null ? 'caisse' : 'factures';
    final scope = books.length == 1
        ? fileNamePart(books.single.book.name)
        : 'tous';
    final state = partial ? '-incomplet' : '';
    final day = dayStart(readAt).toIso8601String().substring(0, 10);
    return 'Rapport-$kind-$scope-${period.fileSlug}$state-sorti-le-$day'
        '.${format.extension}';
  }
}

/// Rapports de caisse, de factures et de reçus : choix, lecture à la demande,
/// totaux, puis fichier à partager ou à enregistrer. Se ferme si [me] perd le
/// droit d'exporter ou son dernier livre.
class ReportPage extends StatefulWidget {
  const ReportPage({
    required this.me,
    required this.workspaceId,
    required this.cash,
    required this.organizations,
    this.pickDate,
    required this.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final CashServices cash;
  final OrganizationRepository organizations;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  StreamSubscription<Loaded<List<Book>>>? _booksSub;

  /// Livres ouverts au membre ; `null` avant la première réponse.
  Loaded<List<Book>>? _books;
  bool _booksFailed = false;

  bool _documents = false;

  /// Livre choisi ; `null` : tous.
  String? _bookId;
  _Kind _kind = _Kind.month;
  late DateTime _day = _today;
  late DateTime _from = DateTime.utc(_today.year, _today.month);
  late DateTime _to = _today;
  ExportFormat _format = ExportFormat.xlsx;

  _Work _work = _Work.none;
  _Result? _result;
  String? _error;

  /// Change dès qu'un résultat attendu ne doit plus s'afficher.
  int _generation = 0;

  /// En-tête du PDF ; rien n'est lu avant le premier rapport.
  late final _inputs = PdfInputsSource(
    organizations: widget.organizations,
    directory: widget.cash.directory,
    workspaceId: widget.workspaceId,
  );

  DateTime get _today => dayStart(widget.now().toLocal());

  bool get _allowed =>
      widget.me.hasAnyBook &&
      widget.me.can(Permission.exportReports, widget.now());

  @override
  void initState() {
    super.initState();
    if (_allowed) {
      _followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void didUpdateWidget(ReportPage old) {
    super.didUpdateWidget(old);
    final same =
        old.me.uid == widget.me.uid &&
        old.me.role == widget.me.role &&
        old.me.status == widget.me.status &&
        listEquals(old.me.bookIds, widget.me.bookIds);
    if (same) return;
    _drop();
    unawaited(_booksSub?.cancel());
    _booksSub = null;
    if (!_allowed) {
      _closeSoon();
      return;
    }
    _books = null;
    _followBooks();
  }

  @override
  void dispose() {
    unawaited(_booksSub?.cancel());
    _inputs.dispose();
    super.dispose();
  }

  /// Ferme la page et ce qu'elle a ouvert, après l'image en cours.
  void _closeSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(const SnackBar(content: Text(_msgClosed)));
  });

  // ------------------------------------------------------------------ Choix

  void _followBooks() {
    unawaited(_booksSub?.cancel());
    _booksFailed = false;
    _booksSub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, widget.me)
        .listen(
          (l) => setState(() {
            _books = l;
            _booksFailed = false;
            if (_bookId != null && !l.value.any((b) => b.id == _bookId)) {
              _bookId = null;
              if (!_documents) _drop();
            }
          }),
          onError: (Object _) => setState(() => _booksFailed = true),
        );
  }

  /// Retire le résultat : on n'exporte jamais un choix en montrant l'autre. Ce
  /// qui était en cours n'aboutira plus : l'écran redevient libre.
  void _drop() {
    _generation++;
    _work = _Work.none;
    _result = null;
    _error = null;
  }

  void _choose(VoidCallback change) => setState(() {
    change();
    _drop();
  });

  ReportPeriod get _period => switch (_kind) {
    _Kind.day => ReportPeriod.day(_day),
    _Kind.month => ReportPeriod.month(_day.year, _day.month),
    _Kind.year => ReportPeriod.year(_day.year),
    _Kind.custom => ReportPeriod.custom(_from, _to),
  };

  /// Période voisine : [by] vaut 1 ou -1.
  void _step(int by) => _choose(
    () => _day = switch (_kind) {
      _Kind.day => DateTime.utc(_day.year, _day.month, _day.day + by),
      _Kind.month => DateTime.utc(_day.year, _day.month + by),
      _ => DateTime.utc(_day.year + by, _day.month),
    },
  );

  Future<void> _pick(
    DateTime initial,
    String help,
    void Function(DateTime) set,
  ) async {
    final generation = _generation;
    final picked = await (widget.pickDate ?? _pickAnyDay)(
      context,
      initial: initial,
      help: help,
    );
    if (picked == null || !mounted || generation != _generation) return;
    _choose(() => set(dayStart(picked)));
  }

  /// Un rapport remonte plus loin que les dates d'un document.
  static Future<DateTime?> _pickAnyDay(
    BuildContext context, {
    required DateTime initial,
    required String help,
  }) {
    final day = DateTime(initial.year, initial.month, initial.day);
    final first = DateTime(2000), last = DateTime(DateTime.now().year + 3);
    return showDatePicker(
      context: context,
      initialDate: day,
      firstDate: day.isBefore(first) ? day : first,
      lastDate: day.isAfter(last) ? day : last,
      helpText: help,
    );
  }

  // ---------------------------------------------------------------- Lecture

  bool get _canShow =>
      _work == _Work.none &&
      (_documents || (_books?.value.isNotEmpty ?? false));

  bool _isOld(ReportPeriod period) => period.from.isBefore(
    DateTime.utc(_today.year, _today.month - _monthsWithoutWarning, _today.day),
  );

  Future<bool> _confirmOld() => _confirm(
    'report-old',
    "Ce rapport relit tout l'historique depuis cette date. Continuer ?",
  );

  /// Compte d'abord les opérations de [ids] et demande si elles sont trop
  /// nombreuses. Sans réponse du serveur, on lit sans demander ; la limite du
  /// jour, elle, ressort.
  Future<bool> _confirmMany(
    List<String> ids,
    ReportPeriod period,
    bool Function() current,
  ) async {
    final int count;
    try {
      count = await widget.cash.reports.countOperations(
        widget.workspaceId,
        ids,
        period,
      );
    } on Object catch (e) {
      if (_isQuota(e)) rethrow;
      return true;
    }
    if (count <= _operationsWithoutWarning || !current()) return true;
    setState(() => _work = _Work.asking);
    final shown = NumberFormat('#,##0', 'fr').format(count);
    return _confirm(
      'report-many',
      'Ce rapport a $shown opérations à lire. Elles comptent dans la limite '
          'gratuite du jour, commune à toute la radio. Continuer ?',
    );
  }

  static bool _isQuota(Object e) =>
      e is FirebaseException && e.code == 'resource-exhausted';

  Future<bool> _confirm(String keyPrefix, String question) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: Text(question),
          actions: [
            TextButton(
              key: Key('$keyPrefix-no'),
              style: _minButton,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              key: Key('$keyPrefix-yes'),
              style: _minButton,
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Continuer'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _show() async {
    if (!_canShow) return;
    setState(() {
      _drop();
      _work = _Work.asking;
    });
    final generation = _generation;
    bool current() => mounted && generation == _generation;

    final period = _period;
    _Result? result;
    String? error;
    try {
      // Les factures et les reçus ne se lisent que dans leur période.
      if (!_documents && _isOld(period) && !await _confirmOld()) return;
      if (!current()) return;
      setState(() => _work = _Work.reading);
      final ids = _documents ? const <String>[] : _chosenBooks();
      if (!_documents) {
        if (!await _confirmMany(ids, period, current)) return;
        if (!current()) return;
        setState(() => _work = _Work.reading);
      }
      _inputs.start();
      result = _documents
          ? _Result.documents(
              await widget.cash.reports.loadDocuments(
                widget.workspaceId,
                widget.me,
                period,
              ),
              widget.now().toLocal(),
            )
          : _Result.cash(await _readBooks(ids, period), widget.now().toLocal());
    } on OperationException catch (e) {
      error = e.messageFr;
    } on FirebaseException catch (e) {
      error = _isQuota(e)
          ? _msgQuota
          : e.code == 'permission-denied'
          ? 'Accès refusé par le serveur. Vérifiez vos droits sur ces livres.'
          : _msgReadFailed;
    } on Object {
      error = _msgReadFailed;
    } finally {
      if (current()) {
        setState(() {
          _work = _Work.none;
          _result = result;
          _error = error;
        });
      }
    }
  }

  List<String> _chosenBooks() {
    final ids = [
      if (_bookId case final id?) id else for (final b in _books!.value) b.id,
    ];
    // La liste a pu se vider pendant la question.
    if (ids.isEmpty) throw const OperationException(_msgNoBooks);
    return ids;
  }

  Future<List<BookReport>> _readBooks(
    List<String> ids,
    ReportPeriod period,
  ) async {
    final all = _bookId == null;
    final reports = await Future.wait([
      for (final id in ids)
        widget.cash.reports.load(widget.workspaceId, widget.me, id, period),
    ]);
    if (!all || _isEveryBook(ids)) return reports;
    // Un livre manque peut-être : aucun total n'est sûr.
    return [
      for (final r in reports)
        BookReport(
          book: r.book,
          period: r.period,
          totals: r.totals,
          rows: r.rows,
          expenses: r.expenses,
          income: r.income,
          deletedCount: r.deletedCount,
          partial: true,
        ),
    ];
  }

  /// Vrai si le serveur confirme que [ids] sont tous les livres du membre. Un
  /// livre refusé manque à la liste sans autre signe : on compte.
  bool _isEveryBook(List<String> ids) {
    final books = _books;
    if (books == null || _booksFailed) return false;
    if (books.fromCache || books.incomplete || books.skipped > 0) return false;
    final expected = widget.me.role == Role.directeur
        ? {for (final b in books.value) b.id}
        : widget.me.bookIds.toSet();
    return setEquals(expected, ids.toSet());
  }

  // --------------------------------------------------------------- Fichiers

  Future<Uint8List?> _build(_Result result, ExportFormat format) async {
    if (format == ExportFormat.pdf) {
      final inputs = await pdfInputsForExport(context, _inputs);
      if (inputs == null) return null;
      final printedBy = widget.me.displayName;
      return switch (result.documents) {
        final report? => buildDocumentReportPdf(
          report: report,
          org: inputs.org,
          branding: inputs.branding,
          printedAt: result.readAt,
          printedBy: printedBy,
        ),
        null => buildReportPdf(
          books: result.books,
          org: inputs.org,
          branding: inputs.branding,
          printedAt: result.readAt,
          printedBy: printedBy,
        ),
      };
    }
    final sheets = switch (result.documents) {
      final report? => documentReportSheets(report, readAt: result.readAt),
      null => bookReportSheets(result.books, readAt: result.readAt),
    };
    return format == ExportFormat.xlsx
        ? buildXlsx(sheets)
        : buildCsv(chainSheets(sheets));
  }

  Future<void> _export({required bool share}) async {
    final result = _result;
    if (result == null || _work != _Work.none) return;
    final messenger = ScaffoldMessenger.of(context);
    final format = _format, name = result.fileName(_format);
    // Un droit perdu en route retire le résultat : le fichier ne part plus.
    bool current() => mounted && identical(result, _result);
    setState(() => _work = _Work.exporting);
    String? message;
    try {
      // Laisse la progression s'afficher : la suite occupe l'appareil.
      await WidgetsBinding.instance.endOfFrame;
      if (!current()) return;
      final bytes = await _build(result, format);
      if (bytes == null || !current()) return;
      if (share) {
        final outcome = await shareFile(bytes, name, format.mimeType);
        if (outcome == ShareOutcome.downloaded) message = _msgDownloaded;
      } else if (await saveFile(bytes, name, format.mimeType)) {
        message = 'Fichier enregistré : $name';
      }
    } on OperationException catch (e) {
      message = e.messageFr;
    } on Object {
      message = _msgFileFailed;
    } finally {
      if (current()) {
        setState(() => _work = _Work.none);
        if (message != null) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
      }
    }
  }

  // --------------------------------------------------------------- Affichage

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Rapports')),
    body: !_allowed
        ? const SizedBox.shrink()
        : Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._choices(context),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const Key('report-show'),
                      style: _minButton,
                      onPressed: _canShow ? _show : null,
                      icon: const Icon(Icons.summarize_outlined),
                      label: const Text('Afficher le rapport'),
                    ),
                    if (_work == _Work.reading)
                      const _Progress(
                        'Lecture en cours. Si le réseau est lent, elle peut '
                        'durer une trentaine de secondes.',
                        key: Key('report-loading'),
                      ),
                    if (_error case final error?)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Text(
                          error,
                          key: const Key('report-error'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (_result case final result?) ...[
                      const Divider(height: 32),
                      _ResultView(result, key: const Key('report-result')),
                      const SizedBox(height: 16),
                      ..._exports(context),
                    ],
                  ],
                ),
              ),
            ),
          ),
  );

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );

  Widget _chip(
    String keyName,
    String label, {
    required bool selected,
    required VoidCallback onSelected,
  }) => ChoiceChip(
    key: Key(keyName),
    label: Text(label),
    materialTapTargetSize: MaterialTapTargetSize.padded,
    selected: selected,
    onSelected: _work == _Work.none
        ? (_) {
            if (!selected) onSelected();
          }
        : null,
  );

  List<Widget> _choices(BuildContext context) => [
    _heading('Contenu'),
    Wrap(
      spacing: 8,
      children: [
        _chip(
          'report-content-cash',
          'Caisse',
          selected: !_documents,
          onSelected: () => _choose(() => _documents = false),
        ),
        _chip(
          'report-content-documents',
          'Factures et reçus',
          selected: _documents,
          onSelected: () => _choose(() => _documents = true),
        ),
      ],
    ),
    if (_documents)
      const Text('Factures et reçus de toute la radio, tous livres confondus.')
    else ...[
      _heading('Livre'),
      ..._bookChoice(),
    ],
    _heading('Période'),
    Wrap(
      spacing: 8,
      children: [
        for (final k in _Kind.values)
          _chip(
            'report-kind-${k.name}',
            k.label,
            selected: _kind == k,
            onSelected: () => _choose(() => _kind = k),
          ),
      ],
    ),
    const SizedBox(height: 8),
    _kind == _Kind.custom ? _customPeriod() : _steppedPeriod(),
  ];

  List<Widget> _bookChoice() {
    final books = _books;
    if (_booksFailed) {
      return [
        const Text("La liste des livres n'a pas pu être lue."),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('report-books-retry'),
            style: _minButton,
            onPressed: () => setState(_followBooks),
            child: const Text('Réessayer'),
          ),
        ),
      ];
    }
    if (books == null) return const [LinearProgressIndicator()];
    if (books.value.isEmpty) {
      return [
        if (books.fromCache || books.incomplete || books.skipped > 0)
          const Text(msgNotReceived, key: Key('report-books-unknown'))
        else
          const Text('Aucun livre à montrer.'),
      ];
    }
    return [
      DropdownButtonFormField<String?>(
        // Une liste qui change recrée le champ, avec le choix en cours.
        key: ValueKey((_bookId, books.value.length)),
        initialValue: _bookId,
        isExpanded: true,
        itemHeight: null,
        decoration: const InputDecoration(border: OutlineInputBorder()),
        items: [
          const DropdownMenuItem(child: Text('Tous mes livres')),
          for (final b in books.value)
            DropdownMenuItem(
              value: b.id,
              child: Text(b.archived ? '${b.name} (archivé)' : b.name),
            ),
        ],
        onChanged: _work == _Work.none
            ? (id) => _choose(() => _bookId = id)
            : null,
      ),
      if (_bookId == null && books.value.any((b) => b.archived))
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Text(
            'Les livres archivés sont compris.',
            key: Key('report-archived-note'),
          ),
        ),
    ];
  }

  Widget _steppedPeriod() {
    final idle = _work == _Work.none;
    return Row(
      children: [
        IconButton(
          key: const Key('report-previous'),
          tooltip: 'Période précédente',
          onPressed: idle ? () => _step(-1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Expanded(
          child: OutlinedButton(
            key: const Key('report-date'),
            style: _minButton,
            onPressed: idle
                ? () => _pick(_day, 'Date du rapport', (d) => _day = d)
                : null,
            child: Text(_period.label, textAlign: TextAlign.center),
          ),
        ),
        IconButton(
          key: const Key('report-next'),
          tooltip: 'Période suivante',
          onPressed: idle ? () => _step(1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _customPeriod() {
    final idle = _work == _Work.none;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton(
          key: const Key('report-from'),
          style: _minButton,
          onPressed: idle
              ? () => _pick(_from, 'Premier jour', (d) {
                  _from = d;
                  if (_to.isBefore(d)) _to = d;
                })
              : null,
          child: Text('Du ${formatDay(_from)}'),
        ),
        OutlinedButton(
          key: const Key('report-to'),
          style: _minButton,
          onPressed: idle
              ? () => _pick(_to, 'Dernier jour, compris', (d) {
                  _to = d;
                  if (d.isBefore(_from)) _from = d;
                })
              : null,
          child: Text('Au ${formatDay(_to)}'),
        ),
      ],
    );
  }

  List<Widget> _exports(BuildContext context) {
    final idle = _work == _Work.none;
    return [
      _heading('Fichier'),
      Wrap(
        spacing: 8,
        children: [
          for (final f in ExportFormat.values)
            _chip(
              'report-format-${f.name}',
              f.label,
              selected: _format == f,
              // Le résultat reste : ce sont les mêmes chiffres.
              onSelected: () => setState(() => _format = f),
            ),
        ],
      ),
      if (_format == ExportFormat.csv)
        const Text(
          'Pour Excel ou Google Sheets, préférez le format Excel : il garde les '
          'numéros et les dates tels quels.',
        ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const Key('report-share'),
            style: _minButton,
            onPressed: idle ? () => _export(share: true) : null,
            icon: const Icon(Icons.share_outlined),
            label: const Text('Partager'),
          ),
          OutlinedButton.icon(
            key: const Key('report-save'),
            style: _minButton,
            onPressed: idle ? () => _export(share: false) : null,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Enregistrer'),
          ),
        ],
      ),
      if (_work == _Work.exporting)
        const _Progress(
          'Préparation du fichier…',
          key: Key('report-exporting'),
        ),
    ];
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(text),
        ],
      ),
    ),
  );
}

/// Totaux d'un rapport, avec tout ce qui en limite la lecture. Mêmes phrases que
/// les fichiers.
class _ResultView extends StatelessWidget {
  const _ResultView(this.result, {super.key});

  final _Result result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scope = result.documents != null
        ? 'Factures et reçus'
        : result.books.length == 1
        ? result.books.single.book.name
        : 'Tous mes livres (${result.books.length})';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(scope, style: theme.textTheme.titleLarge),
        Text(result.period.label, style: theme.textTheme.titleMedium),
        Text(readAtNotice(result.readAt), style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        if (result.partial)
          DecoratedBox(
            key: const Key('report-partial'),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                result.documents == null
                    ? cashPartialNotice
                    : reportPartialNotice,
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ),
        ...switch (result.documents) {
          final report? => _documents(context, report),
          null => _cash(result.books),
        },
      ],
    );
  }

  List<Widget> _cash(List<BookReport> books) {
    final partial = result.partial;
    final totals = consolidate(books);
    final shown = [
      for (final c in Currency.values)
        if (!totals[c]!.isEmpty) c,
    ];
    final rows = books.fold(0, (n, b) => n + b.rows.length);
    final deleted = books.fold(0, (n, b) => n + b.deletedCount);
    return [
      for (final c in shown)
        _Totals(c, 'report-cash', cashTotalLines, totals[c]!),
      if (shown.isEmpty && !partial) const _Line(zeroBalanceNotice),
      if (rows > 0)
        _Line(rows == 1 ? '1 opération' : '$rows opérations')
      else
        _Line(partial ? totalPartialNotice : noOperationNotice),
      if (deleted > 0) _Line(deletedNotice(deleted)),
    ];
  }

  /// « (0) » dirait « aucune » même quand on ne sait pas.
  static String _counted(String title, int n) => n == 0 ? title : '$title ($n)';

  List<Widget> _documents(BuildContext context, DocumentReport report) {
    final style = Theme.of(context).textTheme.titleMedium;
    final partial = report.partial;
    return [
      const SizedBox(height: 8),
      Text(_counted('Factures', report.invoices.length), style: style),
      if (report.invoices.isEmpty)
        _Line(noInvoiceNotice(partial: partial))
      else ...[
        for (final c in Currency.values)
          if (report.invoiceTotals[c]! != (invoiced: 0, paid: 0, due: 0))
            _Totals(
              c,
              'report-invoices',
              invoiceTotalLines,
              report.invoiceTotals[c]!,
            ),
        for (final (:text, :warning) in invoiceNotices(report))
          _Line(text, bold: warning),
      ],
      const SizedBox(height: 16),
      Text(_counted('Reçus', report.receipts.length), style: style),
      if (report.receipts.isEmpty)
        _Line(noReceiptNotice(partial: partial))
      else ...[
        for (final c in Currency.values)
          if (report.receiptTotals[c]! != 0)
            _Totals<int>(c, 'report-receipts', [
              (label: 'Total reçu', cents: (t) => t, bold: true),
            ], report.receiptTotals[c]!),
        if (report.receipts.any((r) => !r.isActive))
          const _Line(cancelledReceiptsNotice),
      ],
    ];
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {this.bold = false});

  final String text;
  final bool bold;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      text,
      style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null,
    ),
  );
}

/// Totaux d'une devise, jamais convertis ni additionnés à l'autre.
class _Totals<T> extends StatelessWidget {
  const _Totals(this.currency, this.keyPrefix, this.lines, this.totals);

  final Currency currency;
  final String keyPrefix;
  final List<TotalLine<T>> lines;
  final T totals;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(currency.code, style: Theme.of(context).textTheme.titleSmall),
          for (final (i, line) in lines.indexed)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: MergeSemantics(
                // Le montant passe à la ligne si la place manque.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 16,
                  children: [
                    Text(line.label, style: _style(line.bold)),
                    Text(
                      formatMoney(line.cents(totals), currency),
                      key: Key('$keyPrefix-${currency.code}-$i'),
                      style: _style(line.bold),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );

  static TextStyle? _style(bool bold) =>
      bold ? const TextStyle(fontWeight: FontWeight.bold) : null;
}
