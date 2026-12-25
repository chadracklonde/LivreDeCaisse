import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/closure_repository.dart';
import '../data/loaded.dart';
import '../domain/book.dart';
import '../domain/closure.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'closure_form.dart';
import 'offline_notice.dart';
import 'operation_form.dart';
import 'rate_sheet.dart' show formatRateDate;

const int _pageSize = 50;

const _msgEmpty = 'Aucune clôture pour ce livre.';
const _msgLoadError = 'Impossible de charger les clôtures. Réessayez.';
const _msgArchived = 'Livre archivé : aucune nouvelle clôture.';
const _msgOwn = 'Un autre responsable doit valider cette clôture.';
const _msgMoved =
    'Le solde du livre vient de changer : relisez l\'écart avant de valider.';

String _statusFr(ClosureStatus s) => switch (s) {
  ClosureStatus.submitted => 'À valider',
  ClosureStatus.validated => 'Validée',
  ClosureStatus.deleted => 'Supprimée',
};

/// Ouvre les clôtures du livre [book]. Le futur renvoyé se termine quand la
/// page se ferme.
Future<void> showClosuresPage(
  BuildContext context, {
  required Book book,
  required Member me,
  required String workspaceId,
  required BookRepository books,
  required ClosureRepository closures,
  DateTime Function() now = DateTime.now,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ClosuresPage(
      book: book,
      me: me,
      workspaceId: workspaceId,
      books: books,
      closures: closures,
      now: now,
    ),
  ),
);

/// Clôtures d'un livre, de la plus récente à la plus ancienne : comptage,
/// validation et suppression selon les droits.
class ClosuresPage extends StatefulWidget {
  const ClosuresPage({
    required this.book,
    required this.me,
    required this.workspaceId,
    required this.books,
    required this.closures,
    this.now = DateTime.now,
    super.key,
  });

  /// Livre à l'ouverture ; son solde est ensuite suivi.
  final Book book;
  final Member me;
  final String workspaceId;
  final BookRepository books;
  final ClosureRepository closures;
  final DateTime Function() now;

  @override
  State<ClosuresPage> createState() => _ClosuresPageState();
}

class _ClosuresPageState extends State<ClosuresPage> {
  late Book _book = widget.book;
  late final StreamSubscription<Loaded<List<Book>>> _bookSub;
  int _limit = _pageSize;
  late Stream<Loaded<List<Closure>>> _list = _watch();

  /// Clôtures déjà traitées ici : un second appui ne refait pas l'étape.
  final _handled = <String>{};

  /// Un formulaire ou une boîte de dialogue est ouvert.
  bool _busy = false;

  Stream<Loaded<List<Closure>>> _watch() => widget.closures.watchForBook(
    widget.workspaceId,
    widget.book.id,
    limit: _limit,
  );

  @override
  void initState() {
    super.initState();
    _bookSub = widget.books
        .watchBooksLoaded(widget.workspaceId, widget.me)
        .listen((books) {
          for (final b in books.value) {
            if (b.id == widget.book.id) setState(() => _book = b);
          }
          // Sans réponse, le dernier solde connu reste ; les règles tranchent.
        }, onError: (Object _) {});
  }

  @override
  void dispose() {
    unawaited(_bookSub.cancel());
    super.dispose();
  }

  Future<void> _once(Future<void> Function() show) async {
    if (_busy) return;
    _busy = true;
    try {
      await show();
    } finally {
      _busy = false;
    }
  }

  bool get _maySubmit =>
      !_book.archived &&
      widget.me.can(Permission.closingSubmit, widget.now()) &&
      (widget.me.role == Role.directeur ||
          widget.me.bookIds.contains(_book.id));

  Future<void> _new() => _once(() async {
    // Une période d'intérim peut finir pendant l'affichage.
    if (!_maySubmit) return setState(() {});
    await showClosureForm(
      context,
      book: _book,
      me: widget.me,
      workspaceId: widget.workspaceId,
      closures: widget.closures,
    );
  });

  /// Demande confirmation, puis lance [step] sans attendre le serveur.
  Future<void> _run(
    Closure c, {
    required ClosureDialog question,
    required bool Function() allowed,
    required String done,
    required String confirmed,
    required String queued,
    required Future<void> Function() step,
  }) => _once(() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => question,
    );
    if (accepted != true || !mounted) return;
    if (!allowed()) return;
    setState(() => _handled.add(c.id));
    final pending = step();
    confirmWhenAcknowledged(
      pending,
      messenger,
      confirmed: confirmed,
      queued: queued,
    );
    reportOperationFailure(
      pending,
      messenger,
      label: c.label,
      done: done,
      subject: 'La clôture',
    );
    // Refusée, l'étape peut être refaite si la clôture attend toujours.
    unawaited(
      pending.then<void>(
        (_) {},
        onError: (Object _) {
          if (mounted) setState(() => _handled.remove(c.id));
        },
      ),
    );
  });

  Future<void> _validate(Closure c) {
    // Le solde montré ici est celui qui sera noté.
    final shown = _book;
    return _run(
      c,
      question: ClosureDialog(
        title: 'Valider cette clôture ?',
        confirm: 'Valider',
        children: [
          Text('Soumise par ${c.submittedByName}.'),
          const SizedBox(height: 8),
          for (final currency in Currency.values) ...[
            Text(
              'Compté : ${formatMoney(c.countedIn(currency), currency)}\n'
              'Solde actuel du livre : '
              '${formatMoney(shown.balanceIn(currency), currency)}',
            ),
            GapText(
              label: 'Écart ${currency.code}',
              cents: c.countedIn(currency) - shown.balanceIn(currency),
              currency: currency,
            ),
            const SizedBox(height: 8),
          ],
          const Text(
            'Une clôture validée ne se modifie ni ne se supprime. Le solde du '
            'livre ne change pas.',
          ),
        ],
      ),
      allowed: () {
        if (Currency.values.any(
          (x) => _book.balanceIn(x) != shown.balanceIn(x),
        )) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(const SnackBar(content: Text(_msgMoved)));
          return false;
        }
        return c.validatableBy(widget.me, widget.now());
      },
      done: 'validée',
      confirmed: 'Clôture validée.',
      queued: 'Validation enregistrée, en attente du réseau.',
      step: () => widget.closures.validate(
        widget.workspaceId,
        widget.me,
        c,
        book: shown,
      ),
    );
  }

  Future<void> _delete(Closure c) => _run(
    c,
    question: ClosureDialog(
      title: 'Supprimer cette clôture ?',
      confirm: 'Supprimer',
      children: [
        Text(
          '${c.label}, soumise par ${c.submittedByName}. Elle restera visible '
          'comme supprimée.',
        ),
      ],
    ),
    allowed: () => c.deletableBy(widget.me, widget.now()),
    done: 'supprimée',
    confirmed: 'Clôture supprimée.',
    queued: 'Suppression enregistrée, en attente du réseau.',
    step: () => widget.closures.delete(widget.workspaceId, widget.me, c),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Clôtures de caisse')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: StreamBuilder<Loaded<List<Closure>>>(
            stream: _list,
            builder: _content,
          ),
        ),
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    AsyncSnapshot<Loaded<List<Closure>>> snap,
  ) {
    final theme = Theme.of(context);
    const button = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    final loaded = snap.hasError ? null : snap.data;
    final list = loaded?.value ?? const <Closure>[];
    final skipped = loaded?.skipped ?? 0;
    // Autant de documents lus que la limite : il peut en rester.
    final more = list.length + skipped >= _limit;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(_book.name, style: theme.textTheme.titleLarge),
        for (final c in Currency.values)
          Text(
            'Solde ${c.code} : ${formatMoney(_book.balanceIn(c), c)}',
            key: Key('closures-balance-${c.name}'),
          ),
        const SizedBox(height: 8),
        if (_maySubmit)
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('closure-new'),
              style: button,
              onPressed: _new,
              icon: const Icon(Icons.calculate_outlined),
              label: const Text('Compter la caisse'),
            ),
          )
        else if (_book.archived)
          const Text(_msgArchived),
        const SizedBox(height: 8),
        if (loaded?.fromCache ?? false) const OfflineNotice(),
        if (skipped > 0)
          Text(
            skipped == 1
                ? '1 clôture illisible — liste incomplète'
                : '$skipped clôtures illisibles — liste incomplète',
            key: const Key('closures-partial'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        if (snap.hasError) ...[
          const Text(_msgLoadError),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const Key('closures-retry'),
              style: button,
              onPressed: () => setState(() => _list = _watch()),
              child: const Text('Réessayer'),
            ),
          ),
        ] else if (loaded == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (list.isEmpty && skipped == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(loaded.fromCache ? msgNotReceived : _msgEmpty),
          ),
        for (final c in list) _tile(theme, c),
        if (more)
          Center(
            child: OutlinedButton(
              key: const Key('closures-more'),
              style: button,
              onPressed: () => setState(() {
                _limit += _pageSize;
                _list = _watch();
              }),
              child: const Text('Voir plus'),
            ),
          ),
      ],
    );
  }

  Widget _tile(ThemeData theme, Closure c) {
    final now = widget.now();
    final handled = _handled.contains(c.id);
    final submitted = c.status == ClosureStatus.submitted;
    final canValidate = c.validatableBy(widget.me, now);
    final canDelete = c.deletableBy(widget.me, now);
    final deleted = c.status == ClosureStatus.deleted;
    final (icon, color) = switch (c.status) {
      ClosureStatus.submitted => (
        Icons.hourglass_empty,
        theme.colorScheme.primary,
      ),
      ClosureStatus.validated => (
        Icons.check_circle_outline,
        theme.colorScheme.onSurface,
      ),
      ClosureStatus.deleted => (
        Icons.delete_outline,
        theme.colorScheme.onSurfaceVariant,
      ),
    };
    final small = theme.textTheme.bodySmall;
    const button = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return Card(
      key: Key('closure-${c.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _statusFr(c.status),
                    key: Key('closure-status-${c.id}'),
                    style: theme.textTheme.titleMedium?.copyWith(color: color),
                  ),
                ),
              ],
            ),
            Text(
              'Soumise par ${c.submittedByName}'
              '${c.submittedAsInterim ? ' (intérim)' : ''} le '
              '${_when(c.submittedAtMs)}',
              style: small,
            ),
            for (final currency in Currency.values) ...[
              const SizedBox(height: 8),
              Text(
                '${currency.code} : '
                '${formatMoney(c.countedIn(currency), currency)} comptés, '
                '${formatMoney(c.expectedIn(currency), currency)} attendus',
              ),
              if (deleted)
                Text('Écart : ${gapText(c.gapIn(currency), currency)}')
              else
                GapText(
                  key: Key('closure-gap-${c.id}-${currency.name}'),
                  label: 'Écart',
                  cents: c.gapIn(currency),
                  currency: currency,
                ),
              if (c.billsIn(currency).isNotEmpty)
                Text(_billsLine(c.billsIn(currency), currency), style: small),
              // L'attendu peut être en retard, ou avoir été faussé : le solde
              // réel fait foi, celui du moment avant la validation.
              if (_control(c, currency) case final balance?
                  when balance != c.expectedIn(currency))
                GapText(
                  key: Key('closure-control-${c.id}-${currency.name}'),
                  label:
                      '${submitted ? 'Solde actuel' : 'Solde à la validation'} '
                      ': ${formatMoney(balance, currency)}, écart',
                  cents: c.countedIn(currency) - balance,
                  currency: currency,
                ),
            ],
            if (c.note.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(c.note, style: small),
            ],
            if (c.validatedAtMs case final at?)
              Text(
                'Validée par ${c.validatedByName} le ${_when(at)}',
                style: small,
              ),
            if (canDelete && !canValidate) const Text(_msgOwn),
            if (canDelete)
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton(
                      key: Key('closure-delete-${c.id}'),
                      style: button,
                      onPressed: handled ? null : () => _delete(c),
                      child: const Text('Supprimer'),
                    ),
                    if (canValidate)
                      FilledButton(
                        key: Key('closure-validate-${c.id}'),
                        style: button,
                        onPressed: handled ? null : () => _validate(c),
                        child: const Text('Valider'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Solde de contrôle : celui du livre maintenant pour une clôture à valider,
  /// celui noté à la validation ensuite.
  int? _control(Closure c, Currency currency) => switch (c.status) {
    ClosureStatus.submitted => _book.balanceIn(currency),
    ClosureStatus.validated => c.validatedBalanceIn(currency),
    ClosureStatus.deleted => null,
  };

  static String _when(int ms) =>
      formatRateDate(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true));

  static String _billsLine(Map<int, int> bills, Currency c) {
    final values = bills.keys.toList()..sort((a, b) => b.compareTo(a));
    return 'Billets : '
        '${values.map((v) => '${bills[v]} × ${formatBill(v, c)}').join(', ')}';
  }
}
