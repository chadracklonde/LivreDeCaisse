import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/closure_repository.dart';
import '../data/operation_repository.dart';
import '../data/rate_repository.dart';
import '../domain/book.dart';
import '../domain/cashbook_import.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/role.dart';
import 'server_request.dart' show NoteBox;
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Au-delà, le serveur est tenu pour injoignable.
const _readLimit = Duration(seconds: 15);

const _msgUnread = "Ce fichier n'a pas pu être lu. Rien n'a été importé.";
const _msgNotRead =
    "Le livre, le taux ou les lignes déjà importées n'ont pas pu être lus sur "
    "le serveur. Vérifiez la connexion, puis réessayez. Rien n'a été importé.";
const _msgChanged = 'Vos droits ou ce livre ont changé.';
const _msgAdvice =
    "Conseil : importez dans un livre neuf, sans solde d'ouverture. Il n'y a "
    "pas d'annulation d'ensemble : une ligne importée se corrige ou se "
    'supprime une à une.';

/// Pendant un import ou une restauration : en veille, l'envoi s'arrête.
const importKeepOpen =
    "Gardez l'application ouverte et l'écran allumé jusqu'à la fin.";

/// Une à deux secondes par ligne : le livre ne reçoit qu'environ une écriture
/// par seconde.
String importDuration(int lines) {
  final from = (lines / 60).ceil(), to = (lines / 30).ceil();
  return to <= 1 ? 'environ une minute' : '$from à $to minutes';
}

/// Choix d'un fichier ; `null` si l'utilisateur renonce.
typedef PickCashbook = Future<Uint8List?> Function();

/// Personne et livre du moment ; `null` si le livre n'est plus accessible.
typedef ImportAccess = ({Member me, Book book})? Function();

/// Tous les fichiers sont proposés : certains téléphones grisent les `.csv`
/// quand on filtre. L'en-tête du fichier décide.
Future<Uint8List?> pickCashbookFromDevice() async {
  final file = await FilePicker.pickFile(type: FileType.any);
  if (file == null) return null;
  if ((await file.length() ?? 0) > maxCashbookBytes) throw cashbookTooLarge;
  return file.readAsBytes();
}

/// Import réservé au Directeur, dans un livre non archivé.
bool mayImportCashbook(Member me, Book book) =>
    me.role == Role.directeur &&
    me.status == MemberStatus.active &&
    !book.archived;

/// Ouvre l'import d'un historique CashBook dans le livre de [current].
Future<void> showCashbookImportPage(
  BuildContext context, {
  required ImportAccess current,
  required String workspaceId,
  required BookRepository books,
  required OperationRepository operations,
  required ClosureRepository closures,
  required RateRepository rates,
  PickCashbook pick = pickCashbookFromDevice,
  DateTime Function() now = DateTime.now,
}) async {
  final book = current()?.book;
  if (book == null) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CashbookImportPage(
        book: book,
        current: current,
        workspaceId: workspaceId,
        books: books,
        operations: operations,
        closures: closures,
        rates: rates,
        pick: pick,
        now: now,
      ),
    ),
  );
}

/// Aperçu puis import d'un export CashBook, une ligne à la fois. Le fichier est
/// la seule copie : arrêté, l'import se reprend en le rouvrant.
class CashbookImportPage extends StatefulWidget {
  const CashbookImportPage({
    required this.book,
    required this.current,
    required this.workspaceId,
    required this.books,
    required this.operations,
    required this.closures,
    required this.rates,
    required this.pick,
    required this.now,
    super.key,
  });

  /// Livre à l'ouverture, pour son nom ; son solde est relu sur le serveur.
  final Book book;
  final ImportAccess current;
  final String workspaceId;
  final BookRepository books;
  final OperationRepository operations;
  final ClosureRepository closures;
  final RateRepository rates;
  final PickCashbook pick;
  final DateTime Function() now;

  @override
  State<CashbookImportPage> createState() => _CashbookImportPageState();
}

/// Ce qu'on sait du fichier et du livre, lu sur le serveur.
class _Preview {
  _Preview({
    required this.file,
    required this.fresh,
    required this.orphans,
    required this.balanceCents,
    required this.archived,
    required this.rateX100,
    required this.submittedClosure,
  });

  final CashbookFile file;

  /// Lignes pas encore dans le livre, dans l'ordre du fichier.
  final List<CashbookLine> fresh;

  /// Lignes déjà importées qui ne sont pas dans ce fichier.
  final int orphans;

  /// Solde du livre en francs, avant l'import.
  final int balanceCents;
  final bool archived;

  /// 0 : aucun taux fixé.
  final int rateX100;

  /// `null` : on ne sait pas.
  final bool? submittedClosure;

  int get already => file.lines.length - fresh.length;
  int get afterCents =>
      fresh.fold(balanceCents, (sum, l) => sum + l.effectCents);

  /// Ce qui empêche l'import, ou `null`.
  String? get blocked {
    if (archived) return 'Livre archivé : import impossible.';
    if (fresh.isEmpty) return 'Tout est déjà importé.';
    if (rateX100 <= 0) return "Fixez d'abord le taux du jour.";
    return null;
  }
}

typedef _Result = ({String text, bool failed});

class _CashbookImportPageState extends State<CashbookImportPage> {
  Uint8List? _bytes;
  _Preview? _preview;
  String? _error;

  /// Le fichier est bon mais le serveur n'a pas répondu.
  bool _canRetry = false;
  _Result? _result;

  /// Fichier en cours de choix, de lecture ou de comparaison au serveur.
  bool _reading = false;

  bool _running = false;
  bool _stopping = false;
  bool _asking = false;

  /// Lignes du fichier déjà dans le livre pendant l'import.
  int _saved = 0;
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  /// Faux dès que la page se ferme, même pendant son animation.
  bool get _open => mounted && (_route?.isActive ?? true);

  // ---------------------------------------------------------------- Fichier

  Future<void> _pick() async {
    if (_reading || _running) return;
    setState(() => _reading = true);
    Uint8List? bytes;
    String? error;
    try {
      bytes = await widget.pick();
    } on CashbookFormatException catch (e) {
      error = e.messageFr;
    } catch (_) {
      error = _msgUnread;
    }
    if (!mounted) return;
    if (bytes == null && error == null) {
      setState(() => _reading = false);
      return;
    }
    _bytes = bytes;
    setState(() {
      _preview = null;
      _result = null;
      _canRetry = false;
      _error = error;
    });
    if (bytes != null) await _analyse(bytes);
    if (mounted) setState(() => _reading = false);
  }

  Future<void> _retry() async {
    final bytes = _bytes;
    if (_reading || _running || bytes == null) return;
    setState(() {
      _reading = true;
      _error = null;
      _canRetry = false;
    });
    await _analyse(bytes);
    if (mounted) setState(() => _reading = false);
  }

  Future<void> _analyse(Uint8List bytes) async {
    final CashbookFile file;
    try {
      file = parseCashbook(bytes);
    } on CashbookFormatException catch (e) {
      setState(() => _error = e.messageFr);
      return;
    }
    final ws = widget.workspaceId, bookId = widget.book.id;
    try {
      final closure = _submittedClosure();
      final (book, ids, rate) = await (
        widget.books.fromServer(ws, bookId),
        widget.operations.importedIds(ws, bookId),
        widget.rates.watchCurrentLoaded(ws).firstWhere((l) => !l.fromCache),
      ).wait.timeout(_readLimit);
      final submitted = await closure;
      if (!mounted) return;
      if (book == null) {
        setState(() => _error = '$_msgChanged Import impossible.');
        return;
      }
      final inFile = {for (final l in file.lines) cashbookOpId(bookId, l)};
      setState(
        () => _preview = _Preview(
          file: file,
          fresh: [
            for (final l in file.lines)
              if (!ids.contains(cashbookOpId(bookId, l))) l,
          ],
          orphans: ids.difference(inFile).length,
          balanceCents: book.balanceCdfCents,
          archived: book.archived,
          rateX100: rate.value?.rateX100 ?? 0,
          submittedClosure: submitted,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final quota = switch (e) {
        ParallelWaitError(errors: (final a, final b, final c)) => [
          a,
          b,
          c,
        ].any((x) => x is AsyncError && isQuotaError(x.error)),
        _ => isQuotaError(e),
      };
      setState(() {
        _error = quota ? importQuotaMessage : _msgNotRead;
        _canRetry = true;
      });
    }
  }

  /// Une clôture attend-elle une validation ? `null` : on ne sait pas.
  Future<bool?> _submittedClosure() async {
    try {
      final l = await widget.closures
          .watchSubmitted(widget.workspaceId, widget.book.id, limit: 1)
          .firstWhere((l) => !l.fromCache)
          .timeout(_readLimit);
      if (l.value.isNotEmpty) return true;
      return l.skipped > 0 || l.incomplete ? null : false;
    } catch (_) {
      return null;
    }
  }

  // ----------------------------------------------------------------- Import

  /// Personne qui importe, relue avant chaque envoi ; `null` : plus le droit.
  Member? _importer() {
    final now = widget.current();
    return now != null && mayImportCashbook(now.me, now.book) ? now.me : null;
  }

  Future<void> _start(_Preview p) async {
    if (_running || _reading) return;
    setState(() {
      _running = true;
      _stopping = false;
      _saved = p.already;
    });
    final outcome = await _send(p);
    if (!mounted) return;
    setState(() {
      _running = false;
      _preview = null;
      _result = outcome;
    });
    if (outcome == null) await _compare(p);
  }

  /// Envoie le journal puis les lignes. Rend ce qui a arrêté l'import, ou
  /// `null` si tout y est.
  Future<_Result?> _send(_Preview p) async {
    final ws = widget.workspaceId, bookId = widget.book.id;
    final total = p.file.lines.length;
    _Result stop(String? why, {bool failed = true, bool again = true}) => (
      text: [
        ?why,
        switch (_saved) {
          0 => "Aucune ligne n'est importée.",
          1 => '1 ligne sur ${_count(total)} est importée.',
          _ => '${_count(_saved)} lignes sur ${_count(total)} sont importées.',
        },
        if (again) 'Rouvrez le même fichier pour reprendre.',
      ].join(' '),
      failed: failed,
    );

    var by = _importer();
    if (by == null) return stop(_msgChanged, again: false);
    var totalIn = 0, totalOut = 0;
    for (final l in p.fresh) {
      totalIn += l.inCents;
      totalOut += l.outCents;
    }
    final start = widget.now();
    try {
      await widget.operations.logImport(
        ws,
        by,
        bookId: bookId,
        detail:
            'Import CashBook : ${_lines(p.fresh.length)}, '
            'entrées ${_fc(totalIn)}, sorties ${_fc(totalOut)}',
      );
    } catch (e) {
      // Contre un refus, rouvrir le fichier ne sert à rien.
      final refused =
          isQuotaError(e) ||
          e is FirebaseException && e.code == 'permission-denied';
      return stop(importStartFailure(e), again: !refused);
    }

    for (final (i, line) in p.fresh.indexed) {
      if (!_open || _stopping) return stop(null, failed: false);
      by = _importer();
      if (by == null) return stop(_msgChanged, again: false);
      try {
        await widget.operations.importLine(
          ws,
          by,
          cashbookOperation(
            line,
            bookId: bookId,
            by: by,
            rateX100: p.rateX100,
            createdAt: start.add(Duration(milliseconds: i)),
          ),
        );
      } catch (e) {
        final unconfirmed = e is OperationUnconfirmedException
            ? "La ligne en cours n'a pas pu être vérifiée : elle est peut-être "
                  'enregistrée, le même fichier le dira.'
            : null;
        if (isQuotaError(e)) {
          return stop(
            [importQuotaMessage, ?unconfirmed].join(' '),
            again: false,
          );
        }
        return stop(
          unconfirmed ??
              switch (e) {
                OperationException(:final messageFr) => messageFr,
                FirebaseException(code: 'permission-denied') =>
                  'Le serveur a refusé la ligne suivante '
                      '(ligne ${line.row} du fichier).',
                _ => 'Connexion interrompue.',
              },
        );
      }
      _saved++;
      if (mounted) setState(() {});
    }
    return null;
  }

  /// Tout est importé : le solde du serveur est comparé à l'annonce. Un écart
  /// est dit, jamais corrigé.
  Future<void> _compare(_Preview p) async {
    final n = p.fresh.length;
    final done = '${_lines(n)} ${n == 1 ? 'importée' : 'importées'}.';
    final waiting = (text: '$done Lecture du solde du livre…', failed: false);
    setState(() => _result = waiting);
    _Result result;
    try {
      final book = await widget.books
          .fromServer(widget.workspaceId, widget.book.id)
          .timeout(_readLimit);
      final cents = book!.balanceCdfCents;
      final same = cents == p.afterCents;
      result = (
        text: same
            ? '$done Solde du livre : ${_fc(cents)}, comme annoncé.'
            : '$done Solde du livre : ${_fc(cents)}, au lieu de '
                  '${_fc(p.afterCents)} annoncés : une autre saisie a pu avoir '
                  "lieu pendant l'import. Rien n'a été corrigé.",
        failed: !same,
      );
    } catch (_) {
      result = (
        text:
            "$done Le solde du livre n'a pas pu être relu : vérifiez qu'il "
            'est de ${_fc(p.afterCents)}.',
        failed: true,
      );
    }
    // Un autre fichier a pu être ouvert entre-temps.
    if (mounted && identical(_result, waiting)) {
      setState(() => _result = result);
    }
  }

  Future<void> _askStop() async {
    if (!_running || _stopping || _asking) return;
    _asking = true;
    final stop = await showDialog<bool>(
      context: context,
      builder: (_) => const _StopDialog(),
    );
    _asking = false;
    if (stop == true && mounted && _running) setState(() => _stopping = true);
  }

  // -------------------------------------------------------------- Affichage

  static String _count(int n) => NumberFormat('#,##0', 'fr').format(n);
  static String _lines(int n) => '${_count(n)} ${n == 1 ? 'ligne' : 'lignes'}';
  static String _fc(int cents) => formatMoney(cents, Currency.cdf);

  @override
  Widget build(BuildContext context) {
    final preview = _preview, result = _result, error = _error;
    return PopScope(
      canPop: !_running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_askStop());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Import CashBook')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Livre : ${widget.book.name}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    if (_running)
                      ..._progress(preview!)
                    else ...[
                      if (result != null)
                        Semantics(
                          liveRegion: true,
                          child: NoteBox(
                            'import-result',
                            result.text,
                            warning: result.failed,
                          ),
                        ),
                      if (error != null)
                        Semantics(
                          liveRegion: true,
                          child: NoteBox('import-error', error, warning: true),
                        ),
                      if (_canRetry)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: OutlinedButton(
                            key: const Key('import-retry'),
                            style: _minButton,
                            onPressed: _reading ? null : _retry,
                            child: const Text('Réessayer'),
                          ),
                        ),
                      if (preview == null && result == null)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 12),
                          child: Text(
                            "Choisissez le fichier exporté par CashBook (CSV). "
                            'Un aperçu est montré avant tout enregistrement.',
                          ),
                        ),
                      OutlinedButton.icon(
                        key: const Key('import-pick'),
                        style: _minButton,
                        onPressed: _reading ? null : _pick,
                        icon: const Icon(Icons.upload_file),
                        label: Text(
                          preview == null && result == null
                              ? 'Choisir le fichier'
                              : 'Choisir un autre fichier',
                        ),
                      ),
                      if (_reading)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      if (preview != null) ..._summary(preview),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _progress(_Preview p) {
    final total = p.file.lines.length;
    return [
      LinearProgressIndicator(
        value: _saved / total,
        semanticsLabel: "Avancement de l'import",
      ),
      const SizedBox(height: 12),
      Text(
        '${_count(_saved)} sur ${_count(total)}',
        key: const Key('import-progress'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 8),
      const Text(importKeepOpen),
      const SizedBox(height: 12),
      if (_stopping)
        const Text(
          'Arrêt après la ligne en cours…',
          key: Key('import-stopping'),
        )
      else
        OutlinedButton(
          key: const Key('import-stop'),
          style: _minButton,
          onPressed: _askStop,
          child: const Text('Interrompre'),
        ),
    ];
  }

  List<Widget> _summary(_Preview p) {
    final f = p.file, repeated = f.repeatedCount, blocked = p.blocked;
    Widget item(String key, String text, {bool strong = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        text,
        key: Key('import-$key'),
        style: strong ? const TextStyle(fontWeight: FontWeight.bold) : null,
      ),
    );
    return [
      const SizedBox(height: 16),
      Column(
        key: const Key('import-preview'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          item(
            'lines',
            'Lignes du fichier : ${_count(f.lines.length)}'
                '${switch (repeated) {
                  0 => '',
                  1 => ', dont 1 identique à une autre, gardée',
                  _ => ', dont ${_count(repeated)} identiques à d\'autres, gardées',
                }}',
          ),
          item('already', 'Déjà importées : ${_count(p.already)}'),
          item('new', 'Nouvelles : ${_count(p.fresh.length)}', strong: true),
          item(
            'dates',
            'Du ${formatDay(f.lines.first.date)} '
                'au ${formatDay(f.lines.last.date)}',
          ),
          const Divider(),
          item('in', 'Total des entrées : ${_fc(f.totalInCents)}'),
          item('out', 'Total des sorties : ${_fc(f.totalOutCents)}'),
          item('final', 'Solde final du fichier : ${_fc(f.finalCents)}'),
          item('check', 'Colonne Balance : vérifiée'),
          const Divider(),
          item(
            'after',
            "Solde du livre après l'import : ${_fc(p.afterCents)}",
            strong: true,
          ),
          if (p.rateX100 > 0)
            item(
              'rate',
              'Taux appliqué à toutes les lignes : ${_fc(p.rateX100)} '
                  'pour 1 \$',
            ),
          if (p.fresh.isNotEmpty)
            item(
              'duration',
              'Durée probable : ${importDuration(p.fresh.length)}',
            ),
          const SizedBox(height: 12),
          if (p.afterCents != f.finalCents)
            NoteBox(
              'import-notice-balance',
              'Après l\'import, le livre aura ${_fc(p.afterCents)}, et non '
                  '${_fc(f.finalCents)} comme le fichier : il contient autre '
                  "chose que cet historique, ou une ligne importée y a été "
                  'changée.',
            ),
          if (f.openingCents != 0)
            NoteBox(
              'import-notice-partial',
              'Ce fichier ne commence pas à zéro : il part de '
                  '${_fc(f.openingCents)}. C\'est sans doute un export partiel ; '
                  "ce solde de départ n'est pas importé.",
            ),
          if (p.submittedClosure ?? true)
            NoteBox(
              'import-notice-closure',
              p.submittedClosure == null
                  ? "Les clôtures de ce livre n'ont pas pu être lues. Si l'une "
                        "d'elles attend une validation, l'import peut "
                        "l'empêcher."
                  : 'Une clôture de ce livre attend une validation. Elle ne '
                        'pourra plus être validée si le solde du livre change.',
            ),
          if (p.orphans > 0)
            NoteBox(
              'import-notice-orphans',
              'Lignes déjà importées absentes de ce fichier : '
                  '${_count(p.orphans)}. Elles ont pu être modifiées dans '
                  'CashBook : leur nouvelle version sera ajoutée en plus de '
                  "l'ancienne.",
            ),
          if (blocked != null)
            NoteBox('import-blocked', blocked)
          else ...[
            const NoteBox('import-advice', _msgAdvice),
            FilledButton(
              key: const Key('import-start'),
              style: _minButton,
              onPressed: _reading ? null : () => _start(p),
              child: Text(
                'Importer ${_lines(p.fresh.length)} dans '
                '« ${widget.book.name} »',
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ],
      ),
    ];
  }
}

class _StopDialog extends StatelessWidget {
  const _StopDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text("Interrompre l'import ?"),
    content: const Text(
      "L'import s'arrêtera après la ligne en cours. Les lignes déjà importées "
      'restent dans le livre ; rouvrez le même fichier pour reprendre.',
    ),
    actions: [
      TextButton(
        key: const Key('import-stop-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Continuer'),
      ),
      FilledButton(
        key: const Key('import-stop-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: const Text('Interrompre'),
      ),
    ],
  );
}
