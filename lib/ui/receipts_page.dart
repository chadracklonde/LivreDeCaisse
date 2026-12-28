import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../data/outbox.dart';
import '../data/receipt_repository.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show formatDay;
import '../domain/receipt.dart';
import '../domain/role.dart';
import 'book_page.dart' show foldForSearch;
import 'connection_banner.dart';
import 'numbering_sheet.dart';
import 'offline_notice.dart';
import 'receipt_detail_page.dart' show ReceiptBadges;
import 'refused_entries_page.dart';

const _msgNotLoaded =
    'Reçus non chargés : lecture impossible pour le moment. Réessayez.';
const _msgEmpty =
    "Aucun reçu. Un reçu s'émet depuis un paiement, sur sa facture, ou depuis "
    "une entrée d'argent, dans son livre.";
const _msgNoMatch = 'Aucun reçu ne correspond à cette recherche.';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Nombre de reçus lus d'un coup, et dont « Voir plus » en ajoute autant.
const _pageSize = 150;

/// Les reçus émis, annulés compris, du plus récent au plus ancien. Tous les
/// membres les lisent. Une lecture qui n'a pas abouti ne se présente jamais
/// comme une liste vide.
class ReceiptsPage extends StatefulWidget {
  const ReceiptsPage({
    required this.member,
    required this.workspaceId,
    required this.receipts,
    required this.directory,
    required this.onOpen,
    this.onOpenInvoice,
    this.link,
    this.pendingWrites,
    this.now = DateTime.now,
    super.key,
  });

  /// Fiche du membre, qui peut changer pendant l'affichage.
  final ValueListenable<Member> member;
  final String workspaceId;
  final ReceiptRepository receipts;
  final DirectoryRepository directory;

  /// Ouvre la fiche d'un reçu, par son id.
  final void Function(String receiptId) onOpen;

  /// Ouvre la facture d'un reçu refusé.
  final void Function(String docId)? onOpenInvoice;
  final Stream<LinkState> Function()? link;
  final Stream<int> Function()? pendingWrites;
  final DateTime Function() now;

  @override
  State<ReceiptsPage> createState() => _ReceiptsPageState();
}

class _ReceiptsPageState extends State<ReceiptsPage> {
  StreamSubscription<Object?>? _sub, _seedSub, _refusedSub;
  Loaded<List<Receipt>>? _loaded;
  Loaded<String?>? _seed;
  List<OutboxEntry> _refused = const [];
  bool _failed = false;
  int _limit = _pageSize;
  final _query = TextEditingController();
  late final Stream<LinkState>? _link = widget.link?.call();
  late final Stream<int>? _pending = widget.pendingWrites?.call();

  Member get _me => widget.member.value;

  @override
  void initState() {
    super.initState();
    widget.member.addListener(_onMember);
    _refusedSub = widget.receipts.outbox?.refusedChanges.listen((l) {
      if (mounted) setState(() => _refused = l);
    });
    _watch();
    _watchSeed();
  }

  void _onMember() {
    if (!mounted) return;
    _watchSeed();
    setState(() {});
  }

  void _watch() {
    unawaited(_sub?.cancel());
    _failed = false;
    _sub = widget.receipts
        .watch(widget.workspaceId, limit: _limit)
        .listen(
          (l) {
            if (!mounted) return;
            setState(() {
              _loaded = l;
              _failed = false;
            });
          },
          onError: (Object _) {
            if (mounted) setState(() => _failed = true);
          },
        );
  }

  /// Le numéro de départ n'intéresse que le Directeur, qui le saisit.
  void _watchSeed() {
    if (_seedSub != null || _me.role != Role.directeur) return;
    _seedSub = widget.directory
        .watchReceiptSeedLoaded(widget.workspaceId)
        .listen((l) {
          if (mounted) setState(() => _seed = l);
        }, onError: (Object _) {});
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    for (final s in [_sub, _seedSub, _refusedSub]) {
      unawaited(s?.cancel());
    }
    _query.dispose();
    super.dispose();
  }

  /// Ni reçu ni départ, et le serveur le confirme.
  bool get _firstUse {
    final l = _loaded, seed = _seed;
    return _me.role == Role.directeur &&
        !_failed &&
        l != null &&
        l.value.isEmpty &&
        !l.fromCache &&
        !l.incomplete &&
        l.skipped == 0 &&
        seed != null &&
        seed.value == null &&
        !seed.fromCache &&
        !seed.incomplete;
  }

  bool get _routeFree => ModalRoute.of(context)?.isCurrent ?? true;

  void _open(String id) {
    if (_routeFree) widget.onOpen(id);
  }

  void _openNumbering() {
    if (!_routeFree) return;
    unawaited(
      showNumberingSheet(
        context,
        me: _me,
        workspaceId: widget.workspaceId,
        directory: widget.directory,
        now: widget.now,
      ),
    );
  }

  void _openRefused(Outbox outbox) {
    if (!_routeFree) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RefusedEntriesPage(
            outbox: outbox,
            uid: _me.uid,
            me: _me,
            onOpenInvoice: widget.onOpenInvoice,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ Écran

  static bool _matches(Receipt r, String query) => [
    r.number,
    r.payer,
    r.docNumber ?? '',
  ].any((t) => foldForSearch(t).contains(query));

  @override
  Widget build(BuildContext context) {
    final loaded = _loaded;
    final all = loaded?.value ?? const <Receipt>[];
    final query = foldForSearch(_query.text);
    final shown = [
      for (final r in all)
        if (query.isEmpty || _matches(r, query)) r,
    ];
    final duplicates = duplicateReceiptIds(all);
    final header = _header(loaded, shown);
    final footer = [
      if (loaded != null && all.length + loaded.skipped >= _limit) ...[
        _text(
          'Les $_limit reçus les plus récents sont affichés. Les plus anciens '
          'ne figurent pas dans la recherche.',
          key: 'receipts-limit',
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            key: const Key('receipts-more'),
            style: _minButton,
            onPressed: () => setState(() {
              _limit += _pageSize;
              _watch();
            }),
            child: const Text('Voir plus'),
          ),
        ),
      ],
      const SizedBox(height: 24),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Reçus')),
      body: Column(
        children: [
          if (_link != null && _pending != null)
            ConnectionBanner(link: _link, pendingWrites: _pending),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: ListView.builder(
                  key: const Key('receipts-list'),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: header.length + shown.length + footer.length,
                  itemBuilder: (_, i) {
                    if (i < header.length) return header[i];
                    i -= header.length;
                    if (i >= shown.length) return footer[i - shown.length];
                    final r = shown[i];
                    return _ReceiptTile(
                      receipt: r,
                      awaiting:
                          loaded!.fromCache &&
                          widget.receipts.isAwaiting(r.id, _me.uid),
                      duplicate: duplicates.contains(r.id),
                      onTap: () => _open(r.id),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _text(String text, {String? key}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(text, key: key == null ? null : Key(key)),
  );

  List<Widget> _header(Loaded<List<Receipt>>? loaded, List<Receipt> shown) {
    final scheme = Theme.of(context).colorScheme;
    final outbox = widget.receipts.outbox;
    final refused = _refused
        .where((e) => e.receipt && e.byUid == _me.uid)
        .length;
    final skipped = loaded?.skipped ?? 0;
    return [
      const SizedBox(height: 8),
      if (refused > 0 && outbox != null)
        Card(
          color: scheme.errorContainer,
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            key: const Key('receipts-refused'),
            textColor: scheme.onErrorContainer,
            iconColor: scheme.onErrorContainer,
            leading: const Icon(Icons.error_outline),
            title: Text(
              refused == 1
                  ? '1 reçu refusé ou à vérifier'
                  : '$refused reçus refusés ou à vérifier',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openRefused(outbox),
          ),
        ),
      if (_firstUse)
        Card(
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            key: const Key('receipts-first-number'),
            leading: const Icon(Icons.format_list_numbered),
            title: const Text('Indiquez le dernier numéro de reçu utilisé'),
            subtitle: const Text(
              'Le premier reçu émis ici prendra le numéro suivant.',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openNumbering,
          ),
        ),
      if (_failed) ...[
        _text(
          loaded == null
              ? _msgNotLoaded
              : "Une lecture a échoué : la liste affichée n'est peut-être pas "
                    'à jour.',
          key: 'receipts-not-loaded',
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            key: const Key('receipts-retry'),
            style: _minButton,
            onPressed: () => setState(_watch),
            child: const Text('Réessayer'),
          ),
        ),
      ],
      if (loaded == null) ...[
        if (!_failed)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
      ] else ...[
        if (loaded.fromCache && loaded.value.isNotEmpty) const OfflineNotice(),
        if (skipped > 0)
          _text(
            '${skipped == 1 ? '1 reçu illisible' : '$skipped reçus illisibles'}'
            ' : la liste est incomplète.',
            key: 'receipts-skipped',
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: TextField(
            key: const Key('receipts-search'),
            controller: _query,
            decoration: const InputDecoration(
              labelText: 'Rechercher (numéro, payeur, facture)',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
          ),
        ),
        if (loaded.value.isEmpty) ...[
          if (loaded.fromCache)
            _text(msgNotReceived)
          else if (skipped == 0 && !loaded.incomplete)
            _text(_msgEmpty, key: 'receipts-empty'),
        ] else if (shown.isEmpty)
          _text(_msgNoMatch, key: 'receipts-no-match'),
      ],
    ];
  }
}

class _ReceiptTile extends StatelessWidget {
  const _ReceiptTile({
    required this.receipt,
    required this.awaiting,
    required this.duplicate,
    required this.onTap,
  });

  final Receipt receipt;
  final bool awaiting, duplicate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = receipt;
    final struck = r.isActive
        ? null
        : const TextStyle(decoration: TextDecoration.lineThrough);
    final amount = formatMoney(r.amountCents, r.currency);
    final date = formatDay(dateFromMs(r.dateMs)!);
    final from = [
      r.payer,
      if (r.docNumber case final n?) 'facture n° $n' else 'entrée de caisse',
    ].join(' · ');
    final state = ReceiptBadges.spoken(
      r,
      awaiting: awaiting,
      duplicate: duplicate,
    );
    return Semantics(
      button: true,
      label: [
        'Reçu n° ${r.number}',
        amount,
        date,
        from,
        if (state.isNotEmpty) state,
      ].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('receipt-${r.id}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Reçu n° ${r.number}',
                  style: (theme.textTheme.titleMedium ?? const TextStyle())
                      .merge(struck),
                ),
                Text('$date · $amount', style: struck),
                Text(from, style: theme.textTheme.bodySmall),
                if (state.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ReceiptBadges(r, awaiting: awaiting, duplicate: duplicate),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
