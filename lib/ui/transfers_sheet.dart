import 'package:material_ui/material_ui.dart';

import '../data/loaded.dart';
import '../data/transfer_repository.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/permission.dart';
import '../domain/transfer.dart';
import 'offline_notice.dart';
import 'operation_form.dart';

const _msgEmpty = 'Aucun transfert en transit pour ce livre.';
const _msgLoadError = 'Impossible de charger les transferts. Réessayez.';
const _msgNoRate =
    "Sans taux du jour, un transfert ne peut être ni reçu ni annulé.";
const _msgArchived =
    'Livre archivé : aucun transfert ne peut y être reçu ni annulé.';

/// Mention d'un total ou d'une liste où il manque des transferts, ou `null` si
/// tout est là.
String? partialTransfersNotice(Loaded<List<Transfer>> loaded) =>
    switch (loaded.skipped) {
      0 =>
        loaded.incomplete
            ? "Des transferts n'ont pas pu être lus — total incomplet"
            : null,
      1 => '1 transfert illisible — total incomplet',
      final n => '$n transferts illisibles — total incomplet',
    };

/// Ouvre la liste des transferts en transit du livre [book] : « Recevoir » sur
/// le livre de destination, « Annuler » sur le livre de départ pour les
/// gestionnaires des finances.
///
/// [rateX100] est le taux du jour, figé dans les opérations (0 s'il n'y en a
/// pas : la liste se lit, sans boutons).
Future<void> showTransfersSheet(
  BuildContext context, {
  required Book book,
  required Member me,
  required String workspaceId,
  required TransferRepository transfers,
  required int rateX100,
  DateTime Function() now = DateTime.now,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _TransfersSheet(
      book: book,
      me: me,
      workspaceId: workspaceId,
      transfers: transfers,
      rateX100: rateX100,
      now: now,
      messenger: messenger,
    ),
  );
}

class _TransfersSheet extends StatefulWidget {
  const _TransfersSheet({
    required this.book,
    required this.me,
    required this.workspaceId,
    required this.transfers,
    required this.rateX100,
    required this.now,
    required this.messenger,
  });

  final Book book;
  final Member me;
  final String workspaceId;
  final TransferRepository transfers;
  final int rateX100;
  final DateTime Function() now;
  final ScaffoldMessengerState? messenger;

  @override
  State<_TransfersSheet> createState() => _TransfersSheetState();
}

class _TransfersSheetState extends State<_TransfersSheet> {
  late Stream<Loaded<List<Transfer>>> _list = _watch();

  /// Transferts déjà traités ici : un second appui ne refait pas l'étape.
  final _handled = <String>{};

  /// Une boîte de dialogue est ouverte.
  bool _asking = false;

  Stream<Loaded<List<Transfer>>> _watch() =>
      widget.transfers.watchForBook(widget.workspaceId, widget.book.id);

  bool _may(Permission p) =>
      !widget.book.archived &&
      widget.rateX100 > 0 &&
      widget.me.can(p, widget.now());

  bool _canReceive(Transfer t) =>
      t.toBookId == widget.book.id && _may(Permission.transfers);

  bool _canCancel(Transfer t) =>
      t.fromBookId == widget.book.id && _may(Permission.editOrDeleteCash);

  /// Demande confirmation, puis lance [step] sans attendre le serveur.
  Future<void> _run(
    Transfer t, {
    required String title,
    required String text,
    required String confirm,
    required String label,
    required String done,
    required bool Function(Transfer) allowed,
    required Future<void> Function(Transfer, void Function() onSent) step,
  }) async {
    if (_asking) return;
    _asking = true;
    final bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (_) =>
            _ConfirmDialog(title: title, text: text, confirm: confirm),
      );
    } finally {
      _asking = false;
    }
    // Le droit a pu être retiré pendant la question.
    if (confirmed != true || !mounted || !allowed(t)) return;
    setState(() => _handled.add(t.id));
    final messenger = widget.messenger;
    final pending = step(t, () => showOperationConfirmation(messenger, done));
    reportOperationFailure(
      pending,
      messenger,
      label: label,
      done: 'enregistrée',
    );
    // Refusée, l'étape peut être refaite si le transfert est toujours là.
    pending.then<void>(
      (_) {},
      onError: (Object _) {
        if (mounted) setState(() => _handled.remove(t.id));
      },
    );
  }

  Future<void> _receive(Transfer t) {
    final amount = formatMoney(t.amountCents, t.currency);
    return _run(
      t,
      title: 'Recevoir ce transfert ?',
      text:
          '$amount de « ${t.fromBookName} » entrent dans '
          '« ${widget.book.name} ». Comptez l\'argent avant de confirmer : un '
          'transfert reçu ne s\'annule pas.',
      confirm: 'Recevoir',
      label: t.receiveLabel,
      done: 'Transfert reçu : $amount ajoutés à « ${widget.book.name} ».',
      allowed: _canReceive,
      step: (t, onSent) => widget.transfers.receive(
        widget.workspaceId,
        widget.me,
        t,
        to: widget.book,
        rateX100: widget.rateX100,
        date: widget.now().toLocal(),
        onSent: onSent,
      ),
    );
  }

  Future<void> _cancel(Transfer t) {
    final amount = formatMoney(t.amountCents, t.currency);
    return _run(
      t,
      title: 'Annuler ce transfert ?',
      text:
          '$amount envoyés vers « ${t.toBookName} » reviennent dans '
          '« ${widget.book.name} ». Vérifiez d\'abord que l\'argent n\'a pas '
          'été remis.',
      confirm: 'Annuler le transfert',
      label: t.cancelLabel,
      done: 'Transfert annulé : $amount rendus à « ${widget.book.name} ».',
      allowed: _canCancel,
      step: (t, onSent) => widget.transfers.cancel(
        widget.workspaceId,
        widget.me,
        t,
        from: widget.book,
        rateX100: widget.rateX100,
        date: widget.now().toLocal(),
        onSent: onSent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Transferts en transit',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      key: const Key('transfers-close'),
                      tooltip: 'Fermer',
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: StreamBuilder<Loaded<List<Transfer>>>(
                    stream: _list,
                    builder: _content,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    AsyncSnapshot<Loaded<List<Transfer>>> snap,
  ) {
    final theme = Theme.of(context);
    if (snap.hasError) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(_msgLoadError),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('transfers-retry'),
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(64, 48)),
            ),
            onPressed: () => setState(() => _list = _watch()),
            child: const Text('Réessayer'),
          ),
        ],
      );
    }
    final loaded = snap.data;
    if (loaded == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final list = loaded.value;
    final partial = partialTransfersNotice(loaded);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.book.name, style: theme.textTheme.bodyMedium),
        if (loaded.fromCache) const OfflineNotice(),
        if (partial != null)
          Text(
            partial,
            key: const Key('transfers-partial'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        if (list.isEmpty && partial == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(loaded.fromCache ? msgNotReceived : _msgEmpty),
          ),
        if (list.isNotEmpty &&
            widget.me.can(Permission.transfers, widget.now()))
          if (widget.book.archived)
            const Text(_msgArchived)
          else if (widget.rateX100 <= 0)
            const Text(_msgNoRate),
        for (final t in list) _tile(context, t),
      ],
    );
  }

  Widget _tile(BuildContext context, Transfer t) {
    final theme = Theme.of(context);
    final incoming = t.toBookId == widget.book.id;
    final handled = _handled.contains(t.id);
    final sent = DateTime.fromMillisecondsSinceEpoch(t.sentAtMs);
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return Card(
      key: Key('transfer-${t.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              incoming
                  ? 'Depuis « ${t.fromBookName} »'
                  : 'Vers « ${t.toBookName} »',
              style: theme.textTheme.titleMedium,
            ),
            Text(
              formatMoney(t.amountCents, t.currency),
              style: theme.textTheme.titleLarge,
            ),
            Text(
              'Envoyé par ${t.sentByName} le ${formatDay(sent)}',
              style: theme.textTheme.bodySmall,
            ),
            if (t.note.isNotEmpty)
              Text(t.note, style: theme.textTheme.bodySmall),
            if (_canReceive(t))
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  key: Key('receive-${t.id}'),
                  style: style,
                  onPressed: handled ? null : () => _receive(t),
                  child: const Text('Recevoir'),
                ),
              ),
            if (_canCancel(t))
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton(
                  key: Key('cancel-${t.id}'),
                  style: style,
                  onPressed: handled ? null : () => _cancel(t),
                  child: const Text('Annuler'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ConfirmDialog extends StatefulWidget {
  const _ConfirmDialog({
    required this.title,
    required this.text,
    required this.confirm,
  });

  final String title, text, confirm;

  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  /// Un second appui fermerait aussi la feuille.
  bool _closing = false;

  void _close(bool confirmed) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(confirmed);
  }

  @override
  Widget build(BuildContext context) {
    const style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: Text(widget.text),
      actions: [
        TextButton(
          key: const Key('transfer-back'),
          style: style,
          onPressed: () => _close(false),
          child: const Text('Retour'),
        ),
        FilledButton(
          key: const Key('transfer-confirm'),
          style: style,
          onPressed: () => _close(true),
          child: Text(widget.confirm),
        ),
      ],
    );
  }
}
