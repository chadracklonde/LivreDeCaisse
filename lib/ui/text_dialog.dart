import 'package:material_ui/material_ui.dart';

import '../domain/payment.dart' show maxCancelReasonLength;
import 'discard_dialog.dart';

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Ferme la question avec [answer] ; un double appui fermerait aussi la page.
void answerDialog(BuildContext context, [Object? answer]) {
  if (ModalRoute.of(context)?.isCurrent ?? false) {
    Navigator.of(context).pop(answer);
  }
}

/// Demande le motif d'une annulation ; rend le motif rogné, ou `null`. Les clés
/// des champs et boutons commencent par [keyPrefix].
class CancelReasonDialog extends StatefulWidget {
  const CancelReasonDialog({
    required this.title,
    required this.text,
    required this.keyPrefix,
    required this.keep,
    required this.confirm,
    super.key,
  });

  final String title, text, keyPrefix, keep, confirm;

  @override
  State<CancelReasonDialog> createState() => _CancelReasonDialogState();
}

class _CancelReasonDialogState extends State<CancelReasonDialog> {
  final _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reason.text.trim();
    if (reason.isEmpty || reason.length > maxCancelReasonLength) {
      setState(
        () => _error = reason.isEmpty
            ? 'Indiquez le motif.'
            : 'Au plus $maxCancelReasonLength caractères.',
      );
      return;
    }
    answerDialog(context, reason);
  }

  @override
  Widget build(BuildContext context) => DiscardGuard(
    dirty: () => _reason.text.trim().isNotEmpty,
    child: AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.text),
          const SizedBox(height: 12),
          TextField(
            key: Key('${widget.keyPrefix}-reason'),
            controller: _reason,
            maxLength: maxCancelReasonLength,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Motif (obligatoire)',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          key: Key('${widget.keyPrefix}-no'),
          style: _minButton,
          onPressed: () => answerDialog(context),
          child: Text(widget.keep),
        ),
        FilledButton(
          key: Key('${widget.keyPrefix}-yes'),
          style: _minButton,
          onPressed: _submit,
          child: Text(widget.confirm),
        ),
      ],
    ),
  );
}

/// Fenêtre à un champ de texte (client, numéro) : refuse un champ vide sur
/// place et rend le texte rogné.
class TextDialog extends StatefulWidget {
  const TextDialog({
    required this.dialogKey,
    required this.fieldKey,
    required this.okKey,
    required this.cancelKey,
    required this.title,
    required this.message,
    required this.label,
    required this.maxLength,
    required this.required,
    required this.confirm,
    this.problem,
    this.initial = '',
    this.hint,
    this.check,
    super.key,
  });

  final Key dialogKey, fieldKey, okKey, cancelKey;
  final String title, message, label, required, confirm;
  final String? problem;
  final int maxLength;

  /// Texte de départ.
  final String initial;

  /// Avis, non bloquant, sur le texte saisi.
  final String? Function(String text)? hint;

  /// Contrôle du texte rogné à la validation : le message qui l'arrête, ou
  /// `null`.
  final String? Function(String text)? check;

  @override
  State<TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = widget.required);
      return;
    }
    if (text.length > widget.maxLength) {
      setState(() => _error = 'Au plus ${widget.maxLength} caractères.');
      return;
    }
    if (widget.check?.call(text) case final problem?) {
      setState(() => _error = problem);
      return;
    }
    answerDialog(context, text);
  }

  @override
  Widget build(BuildContext context) => DiscardGuard(
    dirty: () => _controller.text.trim() != widget.initial.trim(),
    child: AlertDialog(
      key: widget.dialogKey,
      scrollable: true,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.message),
          if (widget.problem != null) ...[
            const SizedBox(height: 8),
            Text(
              widget.problem!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            key: widget.fieldKey,
            controller: _controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: widget.label,
              errorText: _error,
              errorMaxLines: 10,
              helperText: widget.hint?.call(_controller.text.trim()),
              helperMaxLines: 5,
              border: const OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: widget.cancelKey,
          style: _minButton,
          onPressed: () => answerDialog(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: widget.okKey,
          style: _minButton,
          onPressed: _submit,
          child: Text(widget.confirm),
        ),
      ],
    ),
  );
}
