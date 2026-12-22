import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/document_repository.dart';
import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/document_ops.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/permission.dart';
import 'directory_pages.dart';
import 'doc_settings_sheet.dart';
import 'document_detail_page.dart';
import 'document_form.dart';
import 'numbering_sheet.dart';
import 'offline_notice.dart';
import 'pdf_preview_pane.dart';
import 'team_page.dart' show PickDate;

/// Nombre de documents lus d'un coup, et dont « Voir plus » en ajoute autant.
const documentsPageSize = 150;

const _msgNotLoaded =
    'Documents non chargés : lecture impossible pour le moment. '
    'Réessayez plus tard.';
const _msgEmptyManager =
    'Aucun document. Créez le premier avec « Nouveau document ».';
const _msgEmpty = 'Aucun document pour le moment.';
const _msgNoMatch = 'Aucun document ne correspond à cette recherche.';

/// Largeur maximale du contenu : au-delà, la liste reste lisible.
const _maxContentWidth = 900.0;

/// Libellés des statuts dans le filtre (le genre dépend du type).
String _filterStatusLabel(DocStatus s) => switch (s) {
  DocStatus.pending => 'En attente',
  DocStatus.paid => 'Payée',
  DocStatus.sent => 'Envoyé(e)',
  DocStatus.accepted => 'Accepté(e)',
  DocStatus.cancelled => 'Annulé(e)',
};

const _monthNamesFr = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];

String _monthLabel(String key) {
  final parts = key.split('-');
  final month = int.parse(parts[1]);
  return '${_monthNamesFr[month - 1]} ${parts[0]}';
}

/// Les documents : chiffres du mois, recherche, filtres et liste. Tout membre
/// non révoqué les lit ; seuls ceux qui gèrent les documents voient les
/// boutons de création, le répertoire, la numérotation et les réglages.
///
/// La liste montre les [documentsPageSize] documents les plus récents (puis
/// autant de plus à chaque « Voir plus ») ; la page le dit quand la limite est
/// atteinte, car la recherche et les chiffres ne portent que sur eux. Une
/// lecture qui n'a pas abouti ne se présente jamais comme une liste vide.
class DocumentsPage extends StatefulWidget {
  const DocumentsPage({
    required this.me,
    required this.workspaceId,
    required this.documents,
    required this.directory,
    required this.organizations,
    this.pickDate,
    this.previewBuilder,
    this.link,
    this.pendingWrites,
    this.now = DateTime.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final DocumentRepository documents;
  final DirectoryRepository directory;
  final OrganizationRepository organizations;
  final PickDate? pickDate;
  final PdfViewBuilder? previewBuilder;

  /// Réseau et écritures en attente : le détail en affiche le bandeau.
  final Stream<LinkState> Function()? link;
  final Stream<int> Function()? pendingWrites;
  final DateTime Function() now;

  @override
  State<DocumentsPage> createState() => _DocumentsPageState();
}

class _DocumentsPageState extends State<DocumentsPage> {
  /// Limite demandée, et limite qui a produit [_loaded] : les deux diffèrent
  /// entre « Voir plus » et la réponse, la mention des 150 suit la seconde.
  int _limit = documentsPageSize;
  int _loadedLimit = documentsPageSize;
  Loaded<List<Document>>? _loaded;
  bool _failed = false;

  /// Une lecture a échoué alors que des lignes étaient déjà là : on les garde.
  bool _stale = false;
  StreamSubscription<Loaded<List<Document>>>? _sub;

  /// Fiche à jour du membre pour les pages posées sur le `Navigator`, hors de
  /// cette page : elles ne se reconstruisent pas avec elle.
  late final ValueNotifier<Member> _member = ValueNotifier(widget.me);

  final _query = TextEditingController();
  DocType? _type;
  DocStatus? _status;
  String? _month;
  bool _showCancelled = false;

  bool get _canManage =>
      widget.me.can(Permission.manageDocuments, widget.now());

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(DocumentsPage old) {
    super.didUpdateWidget(old);
    if (old.me != widget.me) {
      // Après l'image en cours : prévenir une page pendant une construction
      // est interdit.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _member.value = widget.me;
      });
    }
    if (old.documents != widget.documents ||
        old.workspaceId != widget.workspaceId) {
      _loaded = null;
      _failed = false;
      _subscribe();
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _member.dispose();
    _query.dispose();
    super.dispose();
  }

  void _subscribe() {
    unawaited(_sub?.cancel());
    final limit = _limit;
    _sub = widget.documents
        .watch(widget.workspaceId, limit: limit)
        .listen(
          (l) {
            if (!mounted) return;
            setState(() {
              _loaded = l;
              _loadedLimit = limit;
              _failed = false;
              _stale = false;
            });
          },
          onError: (Object _) {
            if (!mounted) return;
            setState(() {
              if (_loaded == null) {
                _failed = true;
              } else {
                // Une lecture plus large a échoué : les lignes déjà reçues
                // restent, avec leur limite.
                _stale = true;
                _limit = _loadedLimit;
              }
            });
          },
        );
  }

  void _loadMore() {
    setState(() => _limit += documentsPageSize);
    _subscribe();
  }

  // ----------------------------------------------------------------- Actions

  bool get _routeFree => ModalRoute.of(context)?.isCurrent ?? true;

  Future<void> _create(DocType type) async {
    if (!_routeFree) return;
    await showDocumentForm(
      context,
      type: type,
      me: widget.me,
      workspaceId: widget.workspaceId,
      documents: widget.documents,
      directory: widget.directory,
      organizations: widget.organizations,
      pickDate: widget.pickDate,
      previewBuilder: widget.previewBuilder,
      now: widget.now,
    );
  }

  void _open(Document d) {
    if (!_routeFree) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DocumentDetailPage(
            document: d,
            member: _member,
            workspaceId: widget.workspaceId,
            documents: widget.documents,
            directory: widget.directory,
            organizations: widget.organizations,
            listLimit: _loadedLimit,
            pickDate: widget.pickDate,
            previewBuilder: widget.previewBuilder,
            link: widget.link,
            pendingWrites: widget.pendingWrites,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  void _more(String choice) {
    if (!_routeFree) return;
    switch (choice) {
      case 'directory':
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: const Text('Clients et articles')),
                body: DirectoryPage(
                  me: widget.me,
                  workspaceId: widget.workspaceId,
                  directory: widget.directory,
                  now: widget.now,
                ),
              ),
            ),
          ),
        );
      case 'numbering':
        unawaited(
          showNumberingSheet(
            context,
            me: widget.me,
            workspaceId: widget.workspaceId,
            directory: widget.directory,
            now: widget.now,
          ),
        );
      case 'settings':
        unawaited(
          showDocSettingsSheet(
            context,
            me: widget.me,
            workspaceId: widget.workspaceId,
            directory: widget.directory,
            now: widget.now,
          ),
        );
    }
  }

  // ------------------------------------------------------------------ Écran

  int get _todayMs => dayStart(widget.now().toLocal()).millisecondsSinceEpoch;

  @override
  Widget build(BuildContext context) {
    // Le menu « Nouveau document » reste là dans tous les états : créer ne
    // dépend pas de la lecture de la liste.
    Widget state(Widget message) =>
        ListView(children: [if (_canManage) _toolbar(context), message]);
    if (_failed) {
      return state(
        const _Message(_msgNotLoaded, key: Key('documents-not-loaded')),
      );
    }
    final loaded = _loaded;
    if (loaded == null) {
      return state(
        const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (loaded.value.isEmpty) {
      // Une liste vide venue d'une lecture refusée, incomplète ou du cache ne
      // dit pas « aucun » : on ne sait pas.
      if (loaded.incomplete || loaded.skipped > 0) {
        return state(
          const _Message(_msgNotLoaded, key: Key('documents-not-loaded')),
        );
      }
      if (loaded.fromCache) return state(const _Message(msgNotReceived));
      return state(
        _Message(
          _canManage ? _msgEmptyManager : _msgEmpty,
          key: const Key('documents-empty'),
        ),
      );
    }
    return _list(context, loaded);
  }

  Widget _toolbar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          PopupMenuButton<DocType>(
            key: const Key('new-document'),
            tooltip: 'Nouveau document',
            onSelected: (t) => unawaited(_create(t)),
            itemBuilder: (_) => [
              for (final t in DocType.values)
                PopupMenuItem(
                  key: Key('new-${t.code}'),
                  value: t,
                  child: Text(switch (t) {
                    DocType.invoice => 'Nouvelle facture',
                    DocType.proforma => 'Nouvelle facture pro forma',
                    DocType.quote => 'Nouveau devis',
                  }),
                ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: scheme.primary,
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, color: scheme.onPrimary),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Nouveau document',
                          style: TextStyle(color: scheme.onPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            key: const Key('documents-more'),
            tooltip: 'Clients, numérotation et réglages',
            onSelected: _more,
            itemBuilder: (_) => const [
              PopupMenuItem(
                key: Key('menu-directory'),
                value: 'directory',
                child: Text('Clients et articles'),
              ),
              PopupMenuItem(
                key: Key('menu-numbering'),
                value: 'numbering',
                child: Text('Numérotation'),
              ),
              PopupMenuItem(
                key: Key('menu-settings'),
                value: 'settings',
                child: Text('Réglages des documents'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, Loaded<List<Document>> loaded) {
    final all = loaded.value;
    final months = monthKeysOf(all);
    final month = months.contains(_month) ? _month : null;
    final statuses = _type?.statuses ?? DocStatus.values;
    final status = statuses.contains(_status) ? _status : null;
    final shown = filterDocuments(
      all,
      query: _query.text,
      type: _type,
      status: status,
      monthKey: month,
      includeCancelled: _showCancelled || status == DocStatus.cancelled,
    );
    final duplicates = duplicateIds(all);
    final today = _todayMs;
    final limited = all.length + loaded.skipped >= _loadedLimit;
    final stats = computeStats(all, today);

    final header = <Widget>[
      if (_canManage) _toolbar(context),
      if (loaded.fromCache)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: OfflineNotice(),
        ),
      if (_stale)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            "Une lecture a échoué : la liste affichée n'est peut-être pas à "
            'jour.',
            key: Key('documents-stale'),
          ),
        ),
      if (stats.isNotEmpty)
        _StatsCards(
          stats: stats,
          partial: limited,
          skipped: loaded.skipped,
          limit: _loadedLimit,
        ),
      if (loaded.skipped > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            '${loaded.skipped} document(s) illisible(s) ignoré(s) : la liste '
            'est incomplète.',
            key: const Key('documents-skipped'),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: TextField(
          key: const Key('doc-search'),
          controller: _query,
          decoration: const InputDecoration(
            labelText: 'Rechercher (numéro, client, objet)',
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(),
          ),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
        ),
      ),
      _filters(months, month, statuses, status),
      SwitchListTile(
        key: const Key('show-cancelled'),
        title: const Text('Afficher les annulés'),
        value: _showCancelled,
        onChanged: (v) => setState(() => _showCancelled = v),
      ),
      if (shown.isEmpty)
        const _Message(_msgNoMatch, key: Key('documents-no-match')),
    ];
    final footer = <Widget>[
      if (limited) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            'Les $_loadedLimit documents les plus récents sont affichés.',
            key: const Key('limit-note'),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text(
            'Les plus anciens ne figurent ni dans la recherche ni dans les '
            'chiffres ci-dessus.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const Key('load-more'),
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll(Size(64, 48)),
              ),
              onPressed: _loadMore,
              child: const Text('Voir plus'),
            ),
          ),
        ),
      ],
      const SizedBox(height: 24),
    ];

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: ListView.builder(
          key: const Key('documents-list'),
          itemCount: header.length + shown.length + footer.length,
          itemBuilder: (context, i) {
            if (i < header.length) return header[i];
            i -= header.length;
            if (i < shown.length) {
              final d = shown[i];
              return _DocumentTile(
                document: d,
                duplicate: duplicates.contains(d.id),
                expired: d.status == DocStatus.sent && isExpired(d, today),
                onTap: () => _open(d),
              );
            }
            return footer[i - shown.length];
          },
        ),
      ),
    );
  }

  Widget _filters(
    List<String> months,
    String? month,
    List<DocStatus> statuses,
    DocStatus? status,
  ) {
    Widget dropdown<T>({
      required Key key,
      required String label,
      required T? value,
      required String allLabel,
      required List<(T, String)> options,
      required ValueChanged<T?> onChanged,
    }) => InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T?>(
          key: key,
          value: value,
          isExpanded: true,
          items: [
            DropdownMenuItem<T?>(child: Text(allLabel)),
            for (final (v, text) in options)
              DropdownMenuItem<T?>(
                value: v,
                child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 600;
          final width = narrow
              ? constraints.maxWidth
              : (constraints.maxWidth - 16) / 3;
          return Wrap(
            spacing: 8,
            runSpacing: 12,
            children: [
              SizedBox(
                width: width,
                child: dropdown<DocType>(
                  key: const Key('filter-type'),
                  label: 'Type',
                  value: _type,
                  allLabel: 'Tous les types',
                  options: [for (final t in DocType.values) (t, t.label)],
                  onChanged: (v) => setState(() => _type = v),
                ),
              ),
              SizedBox(
                width: width,
                child: dropdown<DocStatus>(
                  key: const Key('filter-status'),
                  label: 'Statut',
                  value: status,
                  allLabel: 'Tous les statuts',
                  options: [
                    for (final s in statuses) (s, _filterStatusLabel(s)),
                  ],
                  onChanged: (v) => setState(() => _status = v),
                ),
              ),
              SizedBox(
                width: width,
                child: dropdown<String>(
                  key: const Key('filter-month'),
                  label: 'Mois',
                  value: month,
                  allLabel: 'Tous les mois',
                  options: [for (final m in months) (m, _monthLabel(m))],
                  onChanged: (v) => setState(() => _month = v),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyLarge,
      ),
    ),
  );
}

/// Encaissé, à encaisser et chiffre d'affaires du mois, une carte par devise.
class _StatsCards extends StatelessWidget {
  const _StatsCards({
    required this.stats,
    required this.partial,
    required this.skipped,
    required this.limit,
  });

  final Map<Currency, DocStats> stats;
  final bool partial;
  final int skipped, limit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final currency in Currency.values)
            if (stats[currency] case final s?)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Factures en ${currency.code}',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 24,
                        runSpacing: 8,
                        children: [
                          _Stat(
                            label: 'Encaissé',
                            value: formatMoney(s.collectedCents, currency),
                            valueKey: Key('stat-collected-${currency.code}'),
                          ),
                          _Stat(
                            label: 'À encaisser',
                            value: formatMoney(s.toCollectCents, currency),
                            valueKey: Key('stat-tocollect-${currency.code}'),
                          ),
                          _Stat(
                            label: "Chiffre d'affaires du mois",
                            value: formatMoney(s.monthTurnoverCents, currency),
                            valueKey: Key('stat-turnover-${currency.code}'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          if (partial || skipped > 0)
            Text(
              partial
                  ? 'Ces chiffres ne portent que sur les $limit documents les '
                        'plus récents.'
                  : 'Ces chiffres sont partiels : des documents illisibles '
                        'ont été ignorés.',
              key: const Key('stats-partial'),
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.label,
    required this.value,
    required this.valueKey,
  });

  final String label, value;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: '$label : $value',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(value, key: valueKey, style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}

/// Pastille d'un statut, d'un doublon ou d'une validité dépassée : toujours un
/// texte, jamais la seule couleur.
class DocBadge extends StatelessWidget {
  const DocBadge(
    this.text, {
    required this.background,
    required this.foreground,
    this.icon,
    super.key,
  });

  final String text;
  final Color background, foreground;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: background,
      shape: const StadiumBorder(),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: foreground),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Pastille du statut d'un document.
class StatusBadge extends StatelessWidget {
  const StatusBadge(this.document, {super.key});

  final Document document;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (document.status) {
      DocStatus.paid || DocStatus.accepted => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      DocStatus.cancelled => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      DocStatus.pending ||
      DocStatus.sent => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    };
    return DocBadge(
      document.status.labelFor(document.type),
      key: Key('status-badge-${document.id}'),
      background: bg,
      foreground: fg,
    );
  }
}

/// Pastille « Doublon » : un autre document du même type porte ce numéro.
class DuplicateBadge extends StatelessWidget {
  const DuplicateBadge(this.id, {super.key});

  final String id;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DocBadge(
      'Doublon',
      key: Key('duplicate-badge-$id'),
      background: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      icon: Icons.warning_amber,
    );
  }
}

/// Pastille « Expiré » d'un devis dont la validité est dépassée.
class ExpiredBadge extends StatelessWidget {
  const ExpiredBadge(this.id, {super.key});

  final String id;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DocBadge(
      'Expiré',
      key: Key('expired-badge-$id'),
      background: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      icon: Icons.schedule,
    );
  }
}

/// Titre d'un document : `Facture n° 145/DR-RTCMALI/2026`.
String documentTitle(Document d) => '${d.type.label} n° ${d.number}';

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({
    required this.document,
    required this.duplicate,
    required this.expired,
    required this.onTap,
  });

  final Document document;
  final bool duplicate, expired;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = document;
    final theme = Theme.of(context);
    final cancelled = d.status == DocStatus.cancelled;
    final muted = cancelled ? theme.colorScheme.onSurfaceVariant : null;
    final client = d.clientName.isEmpty ? 'Sans client' : d.clientName;
    final total = formatMoney(d.totalCents, d.currency);
    final date = formatDay(dateFromMs(d.dateMs)!);
    final flags = [if (duplicate) 'doublon', if (expired) 'expiré'].join(', ');
    return Semantics(
      container: true,
      button: true,
      label:
          '${documentTitle(d)}, $client, $date, $total, '
          '${d.status.labelFor(d.type)}${flags.isEmpty ? '' : ', $flags'}',
      excludeSemantics: true,
      onTap: onTap,
      child: Card(
        key: Key('document-${d.id}'),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Text(
                          documentTitle(d),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: muted,
                            decoration: cancelled
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        flex: 2,
                        child: Text(
                          total,
                          textAlign: TextAlign.end,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: muted,
                            decoration: cancelled
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    client,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(date, style: theme.textTheme.bodySmall),
                      StatusBadge(d),
                      if (duplicate) DuplicateBadge(d.id),
                      if (expired) ExpiredBadge(d.id),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
