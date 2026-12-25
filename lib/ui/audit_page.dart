import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/audit_log.dart';
import '../domain/audit_entry.dart';
import 'rate_sheet.dart' show formatRateDate;

const int _pageSize = 100;

const _msgPending = 'En attente de synchronisation';
const _msgEmpty = "Aucune action tracée pour l'instant";
const _msgDenied = 'Le journal est réservé au Directeur.';
const _msgMoreError = 'Impossible de charger la suite.';
const _msgLoadError = 'Impossible de charger le journal. Réessayez.';

/// Phrase française de chaque action tracée.
String auditActionSentence(AuditAction action) => switch (action) {
  AuditAction.bookCreated => 'a créé un livre',
  AuditAction.bookUpdated => 'a modifié un livre',
  AuditAction.bookAccessChanged => "a changé l'accès aux livres d'un membre",
  AuditAction.rateSet => 'a fixé le taux du jour',
  AuditAction.operationEdited => 'a modifié une opération',
  AuditAction.operationDeleted => 'a supprimé une opération',
  AuditAction.transferCancelled => 'a annulé un transfert',
  AuditAction.closureValidated => 'a validé une clôture de caisse',
  AuditAction.closureDeleted => 'a supprimé une clôture de caisse',
  AuditAction.documentCreated => 'Document créé',
  AuditAction.documentEdited => 'Document modifié',
  AuditAction.documentCancelled => 'Document annulé',
  AuditAction.verificationWithdrawn => 'QR retiré',
  AuditAction.verificationRestored => 'QR rétabli',
  AuditAction.receiptCancelled => 'Reçu annulé',
  AuditAction.receiptRenumbered => 'Numéro de reçu corrigé',
  AuditAction.operationsImported => 'a importé un historique CashBook',
  AuditAction.debtEdited => 'Dette modifiée',
  AuditAction.debtCancelled => 'Dette annulée',
};

/// Journal d'audit : du plus récent au plus ancien, 100 entrées à la fois.
///
/// Réservé (par les règles) au Directeur.
class AuditPage extends StatefulWidget {
  const AuditPage({required this.workspaceId, required this.audit, super.key});

  final String workspaceId;
  final AuditLog audit;

  @override
  State<AuditPage> createState() => _AuditPageState();
}

class _AuditPageState extends State<AuditPage> {
  StreamSubscription<RecentAudit>? _sub;
  int _limit = _pageSize;
  int _okLimit = _pageSize;
  List<AuditEntry>? _entries;
  int _fetched = 0;
  Object? _error;
  bool _loadingMore = false;
  bool _moreFailed = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(AuditPage old) {
    super.didUpdateWidget(old);
    if (old.workspaceId != widget.workspaceId || old.audit != widget.audit) {
      _limit = _pageSize;
      _okLimit = _pageSize;
      _entries = null;
      _fetched = 0;
      _moreFailed = false;
      _error = null;
      _loadingMore = false;
      _subscribe();
    }
  }

  void _subscribe() {
    unawaited(_sub?.cancel());
    _sub = widget.audit
        .watchRecentPage(widget.workspaceId, limit: _limit)
        .listen(
          (page) {
            if (!mounted) return;
            setState(() {
              _entries = page.entries;
              _fetched = page.fetched;
              _okLimit = _limit;
              _error = null;
              _loadingMore = false;
            });
          },
          onError: (Object e) {
            if (!mounted) return;
            // Garde la liste ; revient à la dernière limite qui marchait.
            final retry = _entries != null && _limit != _okLimit;
            setState(() {
              if (_entries == null) {
                _error = e;
              } else {
                _moreFailed = true;
                _limit = _okLimit;
              }
              _loadingMore = false;
            });
            if (retry) _subscribe();
          },
        );
  }

  void _loadMore() {
    setState(() {
      _limit += _pageSize;
      _loadingMore = true;
      _moreFailed = false;
    });
    _subscribe();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final Widget body;
    if (_error != null && entries == null) {
      final e = _error;
      final denied = e is FirebaseException && e.code == 'permission-denied';
      body = _Message(denied ? _msgDenied : _msgLoadError);
    } else if (entries == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (entries.isEmpty) {
      body = const _Message(_msgEmpty);
    } else {
      // Autant de documents lus que la limite : il peut en rester.
      final more = _fetched >= _okLimit;
      final footer = more || _loadingMore || _moreFailed;
      body = ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: entries.length + (footer ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == entries.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  if (_moreFailed)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text(_msgMoreError),
                    ),
                  if (_loadingMore)
                    const CircularProgressIndicator()
                  else
                    OutlinedButton(
                      onPressed: _loadMore,
                      child: const Text('Voir plus'),
                    ),
                ],
              ),
            );
          }
          return _EntryTile(entries[i]);
        },
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: body,
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );
}

class _EntryTile extends StatelessWidget {
  const _EntryTile(this.entry);

  final AuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final at = entry.at;
    final when = at == null ? _msgPending : formatRateDate(at);
    final sentence = auditActionSentence(entry.action);
    final label = [
      entry.name,
      entry.role.labelFr,
      if (entry.asInterim) 'en intérim',
      sentence,
      if (entry.detail.isNotEmpty) entry.detail,
      at == null ? 'en attente de synchronisation' : 'le $when',
    ].join(', ');
    return Semantics(
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    Text(
                      entry.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(entry.role.labelFr),
                    if (entry.asInterim) const Text('En intérim'),
                  ],
                ),
                Text(sentence),
                if (entry.detail.isNotEmpty) Text(entry.detail),
                Text(when, style: theme.textTheme.bodySmall),
                const Divider(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
