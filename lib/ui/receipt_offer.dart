import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/receipt_repository.dart';
import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/numbering.dart';
import '../domain/operation.dart' show dayStart;
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/role.dart';
import 'receipt_form.dart';
import 'team_page.dart' show PickDate;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Vrai si [me] peut émettre un reçu dans le livre [bookId].
bool mayIssueReceipt(Member me, String bookId, DateTime now) =>
    me.can(Permission.issueReceipt, now) &&
    (me.role == Role.directeur || me.bookIds.contains(bookId));

/// Jour courant, à minuit UTC, en millisecondes.
int _today(DateTime now) => dayStart(now.toLocal()).millisecondsSinceEpoch;

/// Propose le reçu de [payment], qui vient d'être enregistré : en un geste avec
/// les valeurs proposées, après relecture, ou plus tard. Rien ne s'ouvre pour
/// un paiement annulé, ni sans le droit d'émettre.
Future<void> showReceiptOffer(
  BuildContext context, {
  required Payment payment,
  required Document invoice,
  required Book book,
  required Member me,
  required String workspaceId,
  required ReceiptRepository receipts,
  PickDate? pickDate,
  DateTime Function() now = DateTime.now,
}) async {
  if (!payment.isActive || !mayIssueReceipt(me, book.id, now())) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final today = _today(now());
  ReceiptDraft draft(String number) => draftForPayment(
    payment,
    invoice: invoice,
    number: number,
    todayMs: today,
  );
  Future<String> issue(
    ReceiptDraft d, {
    required void Function(String id) onIssued,
  }) => receipts.issueForPayment(
    workspaceId,
    me,
    payment,
    book: book,
    draft: d,
    onIssued: onIssued,
  );
  final edit = await showModalBottomSheet<ReceiptDraft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _OfferSheet(
      amount: formatMoney(payment.amountCents, payment.currency),
      draft: draft,
      sourceDateMs: payment.dateMs,
      suggest: receipts.suggestNumber(workspaceId, draft('').dateMs),
      issue: (d) => issueReceipt(issue, d, messenger: messenger),
    ),
  );
  if (edit == null || !context.mounted) return;
  await showReceiptForm(
    context,
    draft: edit,
    currency: payment.currency,
    amountCents: payment.amountCents,
    sourceDateMs: payment.dateMs,
    issue: issue,
    pickDate: pickDate,
    now: now,
  );
}

class _OfferSheet extends StatefulWidget {
  const _OfferSheet({
    required this.amount,
    required this.draft,
    required this.sourceDateMs,
    required this.suggest,
    required this.issue,
  });

  final String amount;
  final ReceiptDraft Function(String number) draft;
  final int sourceDateMs;
  final Future<String?> suggest;
  final Future<({String? id, String? error})> Function(ReceiptDraft) issue;

  @override
  State<_OfferSheet> createState() => _OfferSheetState();
}

class _OfferSheetState extends State<_OfferSheet> {
  final _number = TextEditingController();
  bool _searching = true, _known = false, _busy = false, _closing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    String? found;
    try {
      found = await widget.suggest;
    } on Object {
      found = null;
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _known = found != null;
      _number.text = found ?? '';
    });
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _close([ReceiptDraft? edit]) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop(edit);
  }

  void _edit() => _close(widget.draft(_number.text.trim()));

  Future<void> _issue() async {
    if (_busy || _closing) return;
    final number = _number.text.trim();
    final draft = widget.draft(number);
    if (!_known ||
        // Tout sauf le numéro ne se corrige que dans le formulaire.
        receiptProblem(
              widget.draft(officialNumberExample(draft.dateMs)),
              sourceDateMs: widget.sourceDateMs,
            ) !=
            null) {
      return _edit();
    }
    final problem = receiptProblem(draft, sourceDateMs: widget.sourceDateMs);
    setState(() {
      _error = problem;
      _busy = problem == null;
    });
    if (problem != null) return;
    final result = await widget.issue(draft);
    if (!mounted) return;
    if (result.id != null) return _close();
    setState(() {
      _busy = false;
      _error = result.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = !_busy && !_searching;
    return PopScope(
      canPop: !_busy,
      child: ReceiptSheet(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Paiement enregistré',
                style: theme.textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 8),
            Text('Émettre un reçu de ${widget.amount} ?'),
            const SizedBox(height: 16),
            if (_searching)
              const Text('Recherche du dernier numéro…')
            else if (_known) ...[
              TextField(
                key: const Key('receipt-offer-number'),
                controller: _number,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: 'Numéro du reçu',
                  hintText: officialNumberExample(widget.draft('').dateMs),
                  errorText: _error,
                  errorMaxLines: 10,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              NumberYearHint(
                number: _number.text,
                dateMs: widget.draft('').dateMs,
              ),
            ] else
              const Text(
                'Dernier numéro de reçu inconnu : vous le saisirez à '
                "l'étape suivante.",
              ),
            const SizedBox(height: 16),
            if (_busy) ...[const ReceiptBusy(), const SizedBox(height: 16)],
            FilledButton(
              key: const Key('receipt-offer-issue'),
              style: _minButton,
              onPressed: ready ? _issue : null,
              child: const Text('Émettre le reçu'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('receipt-offer-edit'),
              style: _minButton,
              onPressed: ready ? _edit : null,
              child: const Text('Modifier avant'),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const Key('receipt-offer-later'),
              style: _minButton,
              onPressed: _busy ? null : _close,
              child: const Text('Plus tard'),
            ),
          ],
        ),
        actions: const [],
      ),
    );
  }
}
