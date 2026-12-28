import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/operation_repository.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/operation.dart';
import 'offline_notice.dart';
import 'operation_form.dart';

const _msgNoOtherBook =
    "Aucun autre livre ne vous est ouvert. Demandez au Directeur de vous ouvrir "
    'le livre de destination.';
const _msgBooksError = 'Impossible de charger les livres. Réessayez.';
const _msgChooseBook = 'Choisissez le livre de destination.';

/// Copie ou déplace vers [target] ; `onSent` : la copie est remise à Firestore.
typedef _Run = Future<void> Function(
  Book target, {
  required bool move,
  required void Function() onSent,
});

/// Propose de déplacer ou de copier [op], du livre [from], vers un autre livre
/// ouvert à [me], après une confirmation qui nomme ce livre.
///
/// La feuille reste ouverte, boutons éteints, le temps de lire la photo ; elle
/// se ferme dès que la copie est remise à Firestore, sans attendre le serveur.
/// Un déplacement hors ligne se termine donc plus tard, et son issue est
/// annoncée à ce moment-là.
///
/// [moveRefusal] dit pourquoi l'opération ne peut pas être déplacée : il ne
/// reste alors que la copie. [moveWarning] se dit avant de confirmer un
/// déplacement.
Future<void> showMoveCopySheet(
  BuildContext context, {
  required Operation op,
  required Book from,
  required Member me,
  required String workspaceId,
  required BookRepository books,
  required OperationRepository operations,
  String? moveRefusal,
  String? moveWarning,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final label = operationLabel(
    op.kind,
    op.title,
    op.amountCents,
    op.currency,
    toCurrency: op.toCurrency,
    toAmountCents: op.toAmountCents,
  );

  Future<void> run(
    Book target, {
    required bool move,
    required void Function() onSent,
  }) {
    void sent() {
      onSent();
      showOperationConfirmation(
        messenger,
        move
            ? 'Copie envoyée vers « ${target.name} ». L\'originale sera '
                  'supprimée quand le serveur l\'aura confirmée : gardez '
                  'l\'application ouverte.'
            : '$label : copiée dans « ${target.name} » '
                  '(datée du ${formatDay(op.date)}).',
      );
    }

    final Future<void> pending;
    if (move) {
      pending = operations
          .moveTo(
            workspaceId,
            me,
            op,
            target: target,
            sourceName: from.name,
            onSent: sent,
          )
          .then(
            (_) => showOperationConfirmation(
              messenger,
              '$label : déplacée vers « ${target.name} » '
              '(datée du ${formatDay(op.date)}).',
            ),
          );
    } else {
      pending = operations.copyTo(
        workspaceId,
        me,
        op,
        target: target,
        sourceName: from.name,
        onSent: sent,
      );
    }
    reportOperationFailure(
      pending,
      messenger,
      label: '$label, vers « ${target.name} »',
      done: move ? 'déplacée' : 'copiée',
    );
    return pending;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _MoveCopySheet(
      label: label,
      from: from,
      books: () => books.watchBooksLoaded(workspaceId, me),
      run: run,
      moveRefusal: moveRefusal,
      moveWarning: moveWarning,
    ),
  );
}

class _MoveCopySheet extends StatefulWidget {
  const _MoveCopySheet({
    required this.label,
    required this.from,
    required this.books,
    required this.run,
    required this.moveRefusal,
    required this.moveWarning,
  });

  final String label;
  final Book from;
  final Stream<Loaded<List<Book>>> Function() books;
  final _Run run;
  final String? moveRefusal, moveWarning;

  @override
  State<_MoveCopySheet> createState() => _MoveCopySheetState();
}

class _MoveCopySheetState extends State<_MoveCopySheet> {
  final _formKey = GlobalKey<FormState>();
  late final Stream<Loaded<List<Book>>> _books = widget.books();
  String? _toId;

  /// Une confirmation est ouverte : un double appui n'en ouvre pas deux.
  bool _asking = false;

  /// L'envoi se prépare : plus rien ne se touche.
  bool _running = false;
  bool _closing = false;

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  Future<void> _submit(List<Book> choices, {required bool move}) async {
    if (_asking || _running || _closing) return;
    if (!_formKey.currentState!.validate()) return;
    final target = choices.firstWhere((b) => b.id == _toId);
    _asking = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ConfirmDialog(
        label: widget.label,
        from: widget.from,
        target: target,
        move: move,
        warning: move ? widget.moveWarning : null,
      ),
    );
    _asking = false;
    if (confirmed != true || !mounted) return;
    setState(() => _running = true);
    final sent = Completer<void>();
    final done = widget.run(target, move: move, onSent: sent.complete);
    // Un échec avant l'envoi ferme aussi la feuille : le message le dit.
    await Future.any([sent.future, done.then((_) {}, onError: (Object _) {})]);
    if (mounted) setState(() => _running = false);
    _close();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_running,
    child: StreamBuilder<Loaded<List<Book>>>(
      stream: _books,
      builder: (context, snap) {
        final choices = [
          for (final b in snap.data?.value ?? const <Book>[])
            if (b.id != widget.from.id && !b.archived) b,
        ];
        const minButton = ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(64, 48)),
        );
        final ready = choices.isNotEmpty && !_running;
        // `useSafeArea` de la feuille ne protège pas le bas (barre de gestes).
        return SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_running)
                    const LinearProgressIndicator(
                      key: Key('mc-running'),
                      semanticsLabel: 'Préparation de la copie',
                    ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: _body(context, snap, choices),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 8,
                      children: [
                        TextButton(
                          key: const Key('mc-cancel'),
                          style: minButton,
                          onPressed: _running ? null : _close,
                          child: const Text('Annuler'),
                        ),
                        OutlinedButton(
                          key: const Key('mc-copy'),
                          style: minButton,
                          onPressed: ready
                              ? () => _submit(choices, move: false)
                              : null,
                          child: const Text('Copier'),
                        ),
                        if (widget.moveRefusal == null)
                          FilledButton(
                            key: const Key('mc-move'),
                            style: minButton,
                            onPressed: ready
                                ? () => _submit(choices, move: true)
                                : null,
                            child: const Text('Déplacer'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _body(
    BuildContext context,
    AsyncSnapshot<Loaded<List<Book>>> snap,
    List<Book> choices,
  ) {
    final theme = Theme.of(context);
    final loaded = snap.data;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Déplacer ou copier l'opération",
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text(widget.label, style: theme.textTheme.bodyLarge),
        Text('Depuis : ${widget.from.name}', style: theme.textTheme.bodyMedium),
        if (widget.moveRefusal case final refusal?) ...[
          const SizedBox(height: 12),
          Text(
            '$refusal Vous pouvez seulement la copier.',
            key: const Key('mc-move-refused'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        const SizedBox(height: 16),
        if (choices.isNotEmpty)
          Form(
            key: _formKey,
            child: SizedBox(
              key: const Key('mc-to'),
              child: DropdownButtonFormField<String>(
                // Un livre retiré ou archivé entre-temps n'est plus choisi.
                key: ValueKey(choices.map((b) => b.id).join('/')),
                initialValue: choices.any((b) => b.id == _toId) ? _toId : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Vers le livre',
                  errorMaxLines: 3,
                ),
                items: [
                  for (final b in choices)
                    DropdownMenuItem(
                      value: b.id,
                      child: Text(b.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _running ? null : (id) => _toId = id,
                validator: (id) => id == null ? _msgChooseBook : null,
              ),
            ),
          )
        else if (!snap.hasError && loaded == null)
          const Center(child: CircularProgressIndicator())
        else
          Text(
            snap.hasError || loaded!.failed.isNotEmpty
                ? _msgBooksError
                : loaded.fromCache
                ? msgNotReceived
                : _msgNoOtherBook,
            key: const Key('mc-no-book'),
            style: theme.textTheme.bodyMedium,
          ),
      ],
    );
  }
}

class _ConfirmDialog extends StatefulWidget {
  const _ConfirmDialog({
    required this.label,
    required this.from,
    required this.target,
    required this.move,
    required this.warning,
  });

  final String label;
  final Book from, target;
  final bool move;
  final String? warning;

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
    const minButton = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    );
    final from = widget.from.name, target = widget.target.name;
    return AlertDialog(
      scrollable: true,
      title: Text(
        widget.move
            ? 'Déplacer vers « $target » ?'
            : 'Copier dans « $target » ?',
      ),
      content: Text(
        widget.move
            ? '${widget.label}. Elle comptera dans « $target » et sera '
                  'supprimée de « $from ».'
                  '${widget.warning == null ? '' : '\n\n${widget.warning}'}'
            : '${widget.label}. Elle comptera dans les deux livres : '
                  '« $from » et « $target ».',
      ),
      actions: [
        TextButton(
          key: const Key('mc-confirm-cancel'),
          style: minButton,
          onPressed: () => _close(false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('mc-confirm'),
          style: minButton,
          onPressed: () => _close(true),
          child: Text(widget.move ? 'Déplacer' : 'Copier'),
        ),
      ],
    );
  }
}
