import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/alert_settings_repository.dart';
import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/rate_repository.dart';
import '../data/transfer_repository.dart';
import '../domain/book.dart';
import '../domain/exchange_rate.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/transfer.dart';
import 'book_form.dart';
import 'offline_notice.dart';
import 'transfers_sheet.dart' show partialTransfersNotice;

/// Clé de `shared_preferences` pour la devise d'affichage du consolidé.
const String displayCurrencyKey = 'displayCurrency';

const _msgNoBook =
    'Aucun livre ne vous est attribué. Demandez au Directeur de vous en '
    'attribuer un.';
const _msgNoActiveBook = 'Aucun livre actif ne vous est attribué.';
const _msgNoBookDirector =
    'Aucun livre pour le moment. Créez le premier avec « Nouveau livre ».';
const _msgNoRate = 'Taux du jour non fixé';
const _msgRateError = 'Taux indisponible';
const _msgLoadError = 'Impossible de charger les livres. Réessayez.';
const _msgSomeFailed =
    "Un livre au moins n'a pas pu être lu : il manque à la liste et au total.";
const _msgTransfersError = 'Argent en transit : total indisponible.';

/// Accueil : livres visibles du membre et solde consolidé.
class BooksPage extends StatefulWidget {
  const BooksPage({
    required this.me,
    required this.workspaceId,
    required this.books,
    required this.transfers,
    required this.rates,
    required this.alertSettings,
    required this.onOpenBook,
    this.now = DateTime.now,
    this.summary,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final BookRepository books;
  final TransferRepository transfers;
  final RateRepository rates;
  final AlertSettingsRepository alertSettings;
  final void Function(Book) onOpenBook;
  final DateTime Function() now;

  /// Chiffres et alertes des factures, sous l'argent en transit. Ils ne
  /// dépendent pas des livres : une lecture impossible ne les cache pas.
  final Widget? summary;

  @override
  State<BooksPage> createState() => _BooksPageState();
}

class _BooksPageState extends State<BooksPage> {
  late Stream<Loaded<List<Book>>> _books;
  late Stream<Loaded<ExchangeRate?>> _rate;
  late Stream<Loaded<List<Transfer>>> _inTransit;
  Currency _display = Currency.cdf;
  bool _showArchived = false;

  bool get _isDirector => widget.me.role == Role.directeur;

  void _subscribeBooks() {
    _books = widget.books.watchBooksLoaded(widget.workspaceId, widget.me);
  }

  void _subscribeTransfers() {
    _inTransit = widget.transfers.watchInTransit(widget.workspaceId, widget.me);
  }

  void _subscribeRate() {
    _rate = widget.rates.watchCurrentLoaded(widget.workspaceId);
  }

  @override
  void initState() {
    super.initState();
    _subscribeBooks();
    _subscribeTransfers();
    _subscribeRate();
    _loadCurrency();
  }

  Future<void> _loadCurrency() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString(displayCurrencyKey);
      if (code == null || !mounted) return;
      final c = Currency.values.where((c) => c.code == code);
      if (c.isNotEmpty && c.first != _display) {
        setState(() => _display = c.first);
      }
    } catch (_) {
      // Préférence illisible : on garde les francs.
    }
  }

  Future<void> _setCurrency(Currency c) async {
    setState(() => _display = c);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(displayCurrencyKey, c.code);
    } catch (_) {
      // Mémorisation impossible : le choix reste valable pour cet écran.
    }
  }

  @override
  void didUpdateWidget(BooksPage old) {
    super.didUpdateWidget(old);
    // Livres et transferts prennent un instantané du membre : on se réabonne
    // dès que son rôle ou ses livres changent.
    final otherMember =
        old.workspaceId != widget.workspaceId ||
        old.me.uid != widget.me.uid ||
        old.me.role != widget.me.role ||
        !listEquals(old.me.bookIds, widget.me.bookIds);
    if (otherMember || old.books != widget.books) _subscribeBooks();
    if (otherMember || old.transfers != widget.transfers) {
      _subscribeTransfers();
    }
    if (old.rates != widget.rates || old.workspaceId != widget.workspaceId) {
      _subscribeRate();
    }
  }

  /// La clé garde le résumé quand une ligne apparaît ou part au-dessus de lui.
  Widget? get _summary => switch (widget.summary) {
    final s? => KeyedSubtree(key: const Key('books-summary'), child: s),
    null => null,
  };

  bool get _canManage => widget.me.can(Permission.manageBooks, widget.now());

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: StreamBuilder<Loaded<List<Book>>>(
          stream: _books,
          builder: (context, snap) {
            if (snap.hasError) {
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [const _Message(_msgLoadError), ?_summary],
              );
            }
            final loaded = snap.data;
            if (loaded == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final shown = [
              for (final b in loaded.value)
                if (!b.archived || (_isDirector && _showArchived)) b,
            ];
            // Au-dessus de la liste : celle-ci jette ce qui sort de l'écran,
            // et recrée ce qui change de place quand un bandeau apparaît ou
            // part. Un flux de Firestore ne redonne pas sa dernière valeur.
            return StreamBuilder<Loaded<ExchangeRate?>>(
              stream: _rate,
              builder: (context, rate) => StreamBuilder<Loaded<List<Transfer>>>(
                stream: _inTransit,
                builder: (context, transit) =>
                    _content(context, shown, loaded, rate, transit),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    List<Book> shown,
    Loaded<List<Book>> loaded,
    AsyncSnapshot<Loaded<ExchangeRate?>> rate,
    AsyncSnapshot<Loaded<List<Transfer>>> transit,
  ) {
    final canManage = _canManage;
    final failed = loaded.failed.isNotEmpty;
    // Ni un échec ni un cache vide ne veulent dire « aucun livre », ou un solde
    // nul.
    final unread = failed && shown.isEmpty;
    final unknown = loaded.fromCache && shown.isEmpty;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (loaded.fromCache) const OfflineNotice(),
        if (!unknown && !unread)
          _Consolidated(
            rate: rate,
            books: shown,
            partial: loaded.incomplete || loaded.skipped > 0 || failed,
            display: _display,
            onCurrency: _setCurrency,
          ),
        if (failed) ...[
          _Message(shown.isEmpty ? _msgLoadError : _msgSomeFailed),
          Center(
            child: OutlinedButton(
              key: const Key('books-retry'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: () => setState(_subscribeBooks),
              child: const Text('Réessayer'),
            ),
          ),
        ],
        const SizedBox(height: 8),
        if (unread)
          const SizedBox.shrink() // Dit au-dessus.
        else if (unknown)
          const _Message(msgNotReceived)
        else if (shown.isEmpty)
          _Message(
            _isDirector
                ? _msgNoBookDirector
                // Des livres reçus mais aucun montré : ils sont tous archivés.
                : loaded.value.isNotEmpty
                ? _msgNoActiveBook
                : _msgNoBook,
          )
        else
          for (final b in shown)
            _BookTile(
              book: b,
              onTap: () => widget.onOpenBook(b),
              onEdit: canManage
                  ? () => showBookForm(
                      context,
                      existing: b,
                      hasOutgoingTransfers:
                          transit.data?.value.any(
                            (t) => t.fromBookId == b.id,
                          ) ??
                          false,
                      books: widget.books,
                      alertSettings: widget.alertSettings,
                      workspaceId: widget.workspaceId,
                      me: widget.me,
                    )
                  : null,
            ),
        const SizedBox(height: 8),
        if (_isDirector)
          SwitchListTile(
            key: const Key('show-archived'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Afficher les archivés'),
            value: _showArchived,
            onChanged: (v) => setState(() => _showArchived = v),
          ),
        if (canManage)
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('new-book'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(48, 48)),
              ),
              onPressed: () => showBookForm(
                context,
                books: widget.books,
                alertSettings: widget.alertSettings,
                workspaceId: widget.workspaceId,
                me: widget.me,
              ),
              icon: const Icon(Icons.add),
              label: const Text('Nouveau livre'),
            ),
          ),
        _InTransit(snap: transit),
        ?_summary,
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Center(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyLarge,
      ),
    ),
  );
}

/// Carte du solde consolidé des seuls livres affichés.
class _Consolidated extends StatelessWidget {
  const _Consolidated({
    required this.rate,
    required this.books,
    required this.partial,
    required this.display,
    required this.onCurrency,
  });

  final AsyncSnapshot<Loaded<ExchangeRate?>> rate;
  final List<Book> books;

  /// Un livre au moins n'a pas été reçu, ou pas pu être lu.
  final bool partial;
  final Currency display;
  final ValueChanged<Currency> onCurrency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var usd = 0, cdf = 0;
    for (final b in books) {
      usd += b.balanceUsdCents;
      cdf += b.balanceCdfCents;
    }
    final snap = rate;
    final waiting =
        snap.connectionState == ConnectionState.waiting &&
        !snap.hasData &&
        !snap.hasError;
    final r = snap.data?.value;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              partial ? 'Solde consolidé (total partiel)' : 'Solde consolidé',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (waiting)
              const SizedBox(height: 40)
            else if (r != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  formatMoney(
                    consolidateCents(
                      usdCents: usd,
                      cdfCents: cdf,
                      into: display,
                      rateX100: r.rateX100,
                    ),
                    display,
                  ),
                  key: const Key('consolidated-total'),
                  style: theme.textTheme.headlineMedium,
                ),
              )
            else ...[
              Text(
                formatMoney(usd, Currency.usd),
                key: const Key('consolidated-usd'),
                style: theme.textTheme.headlineSmall,
              ),
              Text(
                formatMoney(cdf, Currency.cdf),
                key: const Key('consolidated-cdf'),
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 4),
              Text(
                snap.hasError
                    ? _msgRateError
                    : snap.data?.fromCache ?? false
                    ? msgRateNotReceived
                    : _msgNoRate,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Afficher en', style: theme.textTheme.bodyMedium),
                for (final c in Currency.values)
                  SizedBox(
                    key: Key('currency-${c.name}'),
                    height: 48,
                    child: Center(
                      child: ChoiceChip(
                        label: Text(c.code),
                        selected: display == c,
                        onSelected: (_) => onCurrency(c),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Argent en transit entre deux livres, par devise : il n'est dans aucun
/// solde. Rien ne s'affiche s'il n'y en a pas.
class _InTransit extends StatelessWidget {
  const _InTransit({required this.snap});

  final AsyncSnapshot<Loaded<List<Transfer>>> snap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.error,
    );
    if (snap.hasError) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          _msgTransfersError,
          key: const Key('in-transit-error'),
          style: error,
        ),
      );
    }
    final loaded = snap.data;
    // En attente, `snap` porte encore ce que voyait un autre membre.
    if (loaded == null || snap.connectionState == ConnectionState.waiting) {
      return const SizedBox.shrink();
    }
    final partial = partialTransfersNotice(loaded);
    // Rien dans le cache ne veut pas dire « aucun transfert ».
    final unknown = loaded.value.isEmpty && partial == null;
    if (unknown && !loaded.fromCache) return const SizedBox.shrink();
    return Card(
      key: const Key('in-transit-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              partial == null ? 'En transit' : 'En transit (total partiel)',
              style: theme.textTheme.titleMedium,
            ),
            for (final c in Currency.values)
              if (loaded.value.any((t) => t.currency == c))
                Text(
                  formatMoney(inTransitCents(loaded.value, c), c),
                  key: Key('in-transit-${c.name}'),
                  style: theme.textTheme.titleLarge,
                ),
            Text(
              unknown
                  ? msgNotReceived
                  : 'Envoyé, pas encore reçu : non compté dans les soldes.',
              key: unknown ? const Key('in-transit-unknown') : null,
              style: theme.textTheme.bodySmall,
            ),
            if (partial != null)
              Text(partial, key: const Key('in-transit-partial'), style: error),
          ],
        ),
      ),
    );
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({required this.book, required this.onTap, this.onEdit});

  final Book book;
  final VoidCallback onTap;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = Color(book.color);
    final onColor =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF000000);
    final usd = formatMoney(book.balanceUsdCents, Currency.usd);
    final cdf = formatMoney(book.balanceCdfCents, Currency.cdf);
    return Card(
      child: ListTile(
        key: Key('book-${book.id}'),
        minVerticalPadding: 8,
        onTap: onTap,
        leading: CircleAvatar(
          backgroundColor: color,
          child: Icon(Icons.menu_book, color: onColor),
        ),
        title: Text(book.name),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              book.archived
                  ? '${book.type.labelFr} · archivé'
                  : book.type.labelFr,
              style: theme.textTheme.bodySmall,
            ),
            Text(usd),
            Text(cdf),
          ],
        ),
        trailing: onEdit == null
            ? null
            : IconButton(
                key: Key('edit-${book.id}'),
                tooltip: 'Modifier le livre ${book.name}',
                icon: const Icon(Icons.edit),
                onPressed: onEdit,
              ),
      ),
    );
  }
}
