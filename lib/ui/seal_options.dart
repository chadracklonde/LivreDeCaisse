import 'package:material_ui/material_ui.dart';

import '../pdf/seal_choice.dart';

/// Dit à la place des cases quand le papier est annulé.
const msgCancelledNoSeals =
    'Un document annulé sort sans cachet ni signatures.';

/// Les deux cases du cachet et des signatures. [onChanged] nul : cases
/// désactivées ; [why] dit pourquoi, s'il y a lieu.
class SealOptions extends StatelessWidget {
  const SealOptions({
    required this.value,
    required this.onChanged,
    required this.why,
    super.key,
  });

  final SealChoice value;
  final ValueChanged<SealChoice>? onChanged;
  final String? why;

  @override
  Widget build(BuildContext context) {
    final change = onChanged, reason = why;
    Widget box(
      String key,
      String label,
      bool checked,
      SealChoice Function(bool) next,
    ) => CheckboxListTile(
      key: Key(key),
      title: Text(label),
      value: checked,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged: change == null ? null : (v) => change(next(v ?? false)),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        box(
          'seal-stamp',
          'Mettre le cachet',
          value.stamp,
          (v) => SealChoice(stamp: v, signatures: value.signatures),
        ),
        box(
          'seal-signatures',
          'Mettre les signatures',
          value.signatures,
          (v) => SealChoice(stamp: value.stamp, signatures: v),
        ),
        if (reason != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              reason,
              key: const Key('seal-why'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
