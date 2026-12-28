import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/directory_repository.dart';
import '../data/document_repository.dart';
import '../data/invoices_source.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart';
import '../data/organization_repository.dart';
import '../data/payment_repository.dart';
import '../data/rate_repository.dart';
import '../data/receipt_repository.dart';
import '../data/seen_rate_gaps.dart';
import '../data/verification_repository.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/document.dart';
import '../domain/document_math.dart';
import '../domain/document_ops.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/settlement.dart';
import 'dashboard_panel.dart' show InvoicesRetry;
import 'directory_pages.dart';
import 'doc_settings_sheet.dart';
import 'document_detail_page.dart';
import 'document_form.dart';
import 'numbering_sheet.dart';
import 'offline_notice.dart';
import 'pdf_preview_pane.dart';
import 'receipt_detail_page.dart';
import 'receipts_page.dart';
import 'settlement_badge.dart';
import 'shortcuts.dart';
import 'team_page.dart' show PickDate;

/// Nombre de documents lus d'un coup, et dont « Voir plus » en ajoute autant.
const documentsPageSize = InvoicesSource.pageSize;

const _msgNotLoaded =
    'Documents non chargés : lecture impossible pour le moment. '
    'Réessayez plus tard.';
const _msgEmptyManager =
    'Aucun document. Créez le premier avec « Nouveau document ».';
const _msgEmpty = 'Aucun document pour le moment.';
const _msgNoMatch = 'Aucun document ne correspond à cette recherche.';

/// Largeur maximale du contenu : au-delà, la liste reste lisible.
const _maxContentWidth = 900.0;

/// Choix du filtre de statut. Les quatre premiers se calculent d'après les
/// paiements d'une facture ; les autres sont stockés dans le document.
enum _StatusFilter {
  unpaid('En attente'),
  partial('Partiellement payée'),
  paid('Payée'),
  overdue('En retard'),
  sent('Envoyé(e)', DocStatus.sent),
  accepted('Accepté(e)', DocStatus.accepted),
  cancelled('Annulé(e)', DocStatus.cancelled);

  const _StatusFilter(this.label, [this.stored]);

  final String label;

  /// Statut stocké ; `null` pour un état de règlement.
  final DocStatus? stored;

  /// Le genre est connu quand seules les factures sont montrées.
  String labelFor(DocType? type) =>
      this == cancelled && type == DocType.invoice ? 'Annulée' : label;

  static List<_StatusFilter> choicesFor(DocType? type) => switch (type) {
    DocType.invoice => const [unpaid, partial, paid, overdue, cancelled],
    DocType.proforma || DocType.quote => const [sent, accepted, cancelled],
    null => const [unpaid, sent, accepted, cancelled],
  };
}

/// Ce que la liste dit du règlement d'une facture.
class _Paid {
  const _Paid(
    this.settlement, {
    required this.confirmed,
    required this.overdue,
  });

  final Settlement settlement;

  /// Le serveur a confirmé les paiements de la facture.
  final bool confirmed;

  /// Faux si rien n'est imputé sur la facture et que le serveur n'a pas confirmé
  /// ses paiements : « inconnu » n'est pas « impayée ».
  bool get known => confirmed || settlement.creditedCents > 0;

  /// En retard à coup sûr : voir [InvoicesSnapshot.isLate].
  final bool overdue;

  bool matches(_StatusFilter f) =>
      known &&
      switch (f) {
        _StatusFilter.unpaid => settlement.status == SettlementStatus.unpaid,
        _StatusFilter.partial => settlement.status == SettlementStatus.partial,
        _StatusFilter.paid => settlement.status == SettlementStatus.paid,
        _StatusFilter.overdue => overdue,
        _ => false,
      };

  /// Les mêmes mots que les pastilles, pour un lecteur d'écran.
  String spoken(Currency currency) {
    final s = settlement;
    if (!known) {
      return [
        'paiements non chargés',
        if (s.mismatched) 'à vérifier',
      ].join(', ');
    }
    return [
      settlementLabel(s, confirmed: confirmed),
      if (overdue) 'en retard',
      if (s.mismatched) 'à vérifier',
      if (s.overpaidCents > 0)
        s.excessToReview
            ? 'payé en trop de ${formatMoney(s.overpaidCents, currency)}, à '
                  'examiner'
            : 'trop-perçu (avoir) : ${formatMoney(s.overpaidCents, currency)}',
    ].join(', ');
  }
}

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
    required this.payments,
    required this.books,
    required this.rates,
    required this.receipts,
    required this.verifications,
    required this.operations,
    this.onOpenInvoice,
    this.onOpenBook,
    this.onOpenClient,
    this.seenRateGaps,
    this.pickDate,
    this.previewBuilder,
    this.link,
    this.pendingWrites,
    this.now = DateTime.now,
    this.newAction,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final DocumentRepository documents;
  final DirectoryRepository directory;
  final OrganizationRepository organizations;
  final PaymentRepository payments;
  final BookRepository books;
  final RateRepository rates;
  final ReceiptRepository receipts;
  final VerificationRepository verifications;
  final OperationRepository operations;

  /// Ouvrent la facture (par son id) ou le livre d'un reçu ; `null` : pas de
  /// lien.
  final void Function(String docId)? onOpenInvoice;
  final void Function(Book book)? onOpenBook;

  /// Ouvre la fiche d'un tiers, depuis le répertoire.
  final void Function(Client client)? onOpenClient;

  /// Écarts de taux déjà vus, pour la fiche d'une facture.
  final SeenRateGaps? seenRateGaps;
  final PickDate? pickDate;
  final PdfViewBuilder? previewBuilder;

  /// Reçoit la création d'une facture, pour le clavier.
  final NewAction? newAction;

  /// Réseau et écritures en attente : le détail en affiche le bandeau.
  final Stream<LinkState> Function()? link;
  final Stream<int> Function()? pendingWrites;
  final DateTime Function() now;

  @override
  State<DocumentsPage> createState() => _DocumentsPageState();
}

class _DocumentsPageState extends State<DocumentsPage> {
  late InvoicesSource _source;

  /// Fiche à jour du membre pour les pages posées sur le `Navigator`, hors de
  /// cette page : elles ne se reconstruisent pas avec elle.
  late final ValueNotifier<Member> _member = ValueNotifier(widget.me);

  final _query = TextEditingController();
  DocType? _type;
  _StatusFilter? _status;
  String? _month;
  bool _showCancelled = false;

  bool get _canManage =>
      widget.me.can(Permission.manageDocuments, widget.now());

  @override
  void initState() {
    super.initState();
    widget.newAction?.run = _newInvoice;
    _source = _newSource()..start();
  }

  @override
  void didUpdateWidget(DocumentsPage old) {
    super.didUpdateWidget(old);
    if (old.newAction != widget.newAction) {
      _releaseNewAction(old.newAction);
      widget.newAction?.run = _newInvoice;
    }
    if (old.me != widget.me) {
      // Après l'image en cours : prévenir une page pendant une construction
      // est interdit.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _member.value = widget.me;
      });
    }
    if (old.documents != widget.documents ||
        old.payments != widget.payments ||
        old.workspaceId != widget.workspaceId) {
      _source.dispose();
      _source = _newSource()..start();
    }
  }

  @override
  void dispose() {
    _releaseNewAction(widget.newAction);
    _source.dispose();
    _member.dispose();
    _query.dispose();
    super.dispose();
  }

  InvoicesSource _newSource() => InvoicesSource(
    documents: widget.documents,
    payments: widget.payments,
    workspaceId: widget.workspaceId,
    limit: documentsPageSize,
  )..addListener(_onSource);

  void _onSource() {
    if (mounted) setState(() {});
  }

  // ----------------------------------------------------------------- Actions

  bool get _routeFree => ModalRoute.of(context)?.isCurrent ?? true;

  void _releaseNewAction(NewAction? action) {
    if (action?.run == _newInvoice) action?.run = null;
  }

  /// « Nouvelle facture », au clavier : rien sans le droit du bouton.
  void _newInvoice() {
    if (_canManage) unawaited(_create(DocType.invoice));
  }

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
            payments: widget.payments,
            books: widget.books,
            rates: widget.rates,
            receipts: widget.receipts,
            verifications: widget.verifications,
            onOpenBook: widget.onOpenBook,
            seenRateGaps: widget.seenRateGaps,
            listLimit: _source.snapshot.limit,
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

  void _openReceipts() {
    if (!_routeFree) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ReceiptsPage(
            member: _member,
            workspaceId: widget.workspaceId,
            receipts: widget.receipts,
            directory: widget.directory,
            onOpen: _openReceipt,
            onOpenInvoice: widget.onOpenInvoice,
            link: widget.link,
            pendingWrites: widget.pendingWrites,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  void _openReceipt(String id) => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiptDetailPage(
          receiptId: id,
          member: _member,
          workspaceId: widget.workspaceId,
          receipts: widget.receipts,
          verifications: widget.verifications,
          organizations: widget.organizations,
          directory: widget.directory,
          books: widget.books,
          operations: widget.operations,
          onOpenInvoice: widget.onOpenInvoice,
          onOpenBook: widget.onOpenBook,
          link: widget.link,
          pendingWrites: widget.pendingWrites,
          now: widget.now,
        ),
      ),
    ),
  );

  void _more(String choice) {
    if (!_routeFree) return;
    switch (choice) {
      case 'directory':
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: const Text('Clients, tiers et articles')),
                body: DirectoryPage(
                  me: widget.me,
                  workspaceId: widget.workspaceId,
                  directory: widget.directory,
                  onOpenClient: widget.onOpenClient,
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
    // « Nouveau document » et « Reçus » restent là dans tous les états : ils ne
    // dépendent pas de la lecture de la liste.
    Widget state(Widget message) => ListView(
      children: [_toolbar(context), message, InvoicesRetry(_source)],
    );
    final snapshot = _source.snapshot;
    if (snapshot.failed) {
      return state(
        const _Message(_msgNotLoaded, key: Key('documents-not-loaded')),
      );
    }
    final loaded = snapshot.documents;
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
    return _list(context, snapshot, loaded);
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
          if (_canManage)
            PopupMenuButton<DocType>(
              key: const Key('new-document'),
              tooltip: switch (shortcutHint('N')) {
                final hint? => 'Nouveau document (facture : $hint)',
                null => 'Nouveau document',
              },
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
          OutlinedButton.icon(
            key: const Key('menu-receipts'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
            ),
            onPressed: _openReceipts,
            icon: const Icon(Icons.receipt_long),
            label: const Text('Reçus'),
          ),
          if (_canManage)
            PopupMenuButton<String>(
              key: const Key('documents-more'),
              tooltip: 'Clients, numérotation et réglages',
              onSelected: _more,
              itemBuilder: (_) => const [
                PopupMenuItem(
                  key: Key('menu-directory'),
                  value: 'directory',
                  child: Text('Clients, tiers et articles'),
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

  /// Règlement d'une facture ; `null` pour les autres documents et pour une
  /// facture annulée, dont `settlementOf` ne sait rien.
  _Paid? _paidOf(Document d, InvoicesSnapshot snapshot, int today) {
    if (d.type != DocType.invoice || d.status == DocStatus.cancelled) {
      return null;
    }
    final payments = snapshot.byDoc[d.id] ?? const <Payment>[];
    final s = settlementOf(d, payments);
    return _Paid(
      s,
      confirmed: snapshot.paymentsConfirmedFor(d.id),
      overdue: snapshot.isLate(d, s, today),
    );
  }

  Widget _list(
    BuildContext context,
    InvoicesSnapshot snapshot,
    Loaded<List<Document>> loaded,
  ) {
    final all = loaded.value;
    final months = monthKeysOf(all);
    final month = months.contains(_month) ? _month : null;
    final today = _todayMs;
    final statuses = _StatusFilter.choicesFor(_type);
    final status = statuses.contains(_status) ? _status : null;
    var shown = filterDocuments(
      all,
      query: _query.text,
      type: _type,
      status: status?.stored,
      monthKey: month,
      includeCancelled: _showCancelled || status == _StatusFilter.cancelled,
    );
    final duplicates = duplicateIds(all);
    // Factures dont on ne sait pas si elles répondent au filtre : le dire,
    // plutôt que de les ranger ou de les taire.
    var unknown = 0;
    if (status != null && status.stored == null) {
      shown = shown.where((d) {
        final paid = _paidOf(d, snapshot, today);
        if (paid == null) return false;
        if (paid.matches(status)) return true;
        if (status == _StatusFilter.overdue
            ? !snapshot.paymentsConfirmedFor(d.id) &&
                  !paid.settlement.mismatched &&
                  isOverdue(d, paid.settlement, today)
            : !paid.known) {
          unknown++;
        }
        return false;
      }).toList();
    }

    final header = <Widget>[
      _toolbar(context),
      if (loaded.fromCache)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: OfflineNotice(),
        ),
      if (snapshot.stale)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            "Une lecture a échoué : la liste affichée n'est peut-être pas à "
            'jour.',
            key: Key('documents-stale'),
          ),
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
      if (!snapshot.paymentsConfirmed)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            'Des paiements récents peuvent manquer.',
            key: Key('documents-payments-stale'),
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: InvoicesRetry(_source),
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
      if (unknown > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            '$unknown facture(s) aux paiements non confirmés ne sont pas dans '
            'ce filtre.',
            key: const Key('documents-unknown-note'),
          ),
        )
      else if (shown.isEmpty)
        const _Message(_msgNoMatch, key: Key('documents-no-match')),
    ];
    final footer = <Widget>[
      if (snapshot.limitReached) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            'Les ${snapshot.limit} documents les plus récents sont affichés.',
            key: const Key('limit-note'),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text('Les plus anciens ne figurent pas dans la recherche.'),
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
              onPressed: _source.loadMore,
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
                paid: _paidOf(d, snapshot, today),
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
    List<_StatusFilter> statuses,
    _StatusFilter? status,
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
                child: dropdown<_StatusFilter>(
                  key: const Key('filter-status'),
                  label: 'Statut',
                  value: status,
                  allLabel: 'Tous les statuts',
                  options: [for (final s in statuses) (s, s.labelFor(_type))],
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
      DocStatus.accepted => (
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

/// Pastille d'une facture dont les paiements ne sont pas encore connus.
class _UnknownPaymentsBadge extends StatelessWidget {
  const _UnknownPaymentsBadge(this.id);

  final String id;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DocBadge(
      'Paiements non chargés',
      key: Key('payments-unknown-badge-$id'),
      background: scheme.surfaceContainerHighest,
      foreground: scheme.onSurfaceVariant,
    );
  }
}

/// Pastille « À vérifier » : un paiement est imputé dans une autre devise que
/// celle de la facture, il n'est pas compté dans son règlement.
class MismatchedBadge extends StatelessWidget {
  const MismatchedBadge(this.id, {super.key});

  final String id;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DocBadge(
      'À vérifier',
      key: Key('mismatched-badge-$id'),
      background: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      icon: Icons.warning_amber,
    );
  }
}

/// Titre d'un document : `Facture n° 0145/DR-RTC-MALI/2026`.
String documentTitle(Document d) => '${d.type.label} n° ${d.number}';

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({
    required this.document,
    required this.paid,
    required this.duplicate,
    required this.expired,
    required this.onTap,
  });

  final Document document;

  /// `null` si le document n'a pas de règlement : son statut s'affiche.
  final _Paid? paid;
  final bool duplicate, expired;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = document;
    final paid = this.paid;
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
          '${paid?.spoken(d.currency) ?? d.status.labelFor(d.type)}'
          '${flags.isEmpty ? '' : ', $flags'}',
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
                      if (paid == null)
                        StatusBadge(d)
                      else if (!paid.known) ...[
                        _UnknownPaymentsBadge(d.id),
                        if (paid.settlement.mismatched) MismatchedBadge(d.id),
                      ] else ...[
                        if (paid.settlement.mismatched) MismatchedBadge(d.id),
                        SettlementBadge(
                          paid.settlement,
                          docId: d.id,
                          overdue: paid.overdue,
                          confirmed: paid.confirmed,
                        ),
                        if (paid.settlement.overpaidCents > 0)
                          OverpaidBadge(
                            paid.settlement,
                            d.currency,
                            docId: d.id,
                          ),
                      ],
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
