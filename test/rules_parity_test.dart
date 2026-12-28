import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/alert_settings.dart';
import 'package:livre_de_caisse/domain/audit_entry.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/budget.dart';
import 'package:livre_de_caisse/domain/goal.dart';
import 'package:livre_de_caisse/domain/categories.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/closure.dart';
import 'package:livre_de_caisse/domain/crash_report.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/public_profile.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/release_info.dart';
import 'package:livre_de_caisse/domain/transfer.dart';
import 'package:livre_de_caisse/domain/verification.dart';

import 'domain/receipt_fixtures.dart';

/// Les règles Firestore recopient des listes du domaine Dart : ce test échoue
/// dès que l'une change sans l'autre. Les commentaires des règles sont ôtés
/// pour qu'un nom cité en commentaire ne compte pas.
final String _rules = File('firestore.rules')
    .readAsLinesSync()
    .where((line) => !line.trimLeft().startsWith('//'))
    .join('\n');

/// Corps de la fonction [name] des règles.
String _body(String name) {
  final match = RegExp(
    'function $name\\([^)]*\\) \\{(.*?)\\n    \\}',
    dotAll: true,
  ).firstMatch(_rules);
  if (match == null) fail('Fonction $name absente de firestore.rules');
  return match.group(1)!;
}

/// Chaînes entre apostrophes de [source].
Set<String> _strings(String source) => {
  for (final m in RegExp("'([^']*)'").allMatches(source)) m.group(1)!,
};

/// Valeurs de toutes les listes `<field> in [...]` de la fonction [function].
Set<String> _allowed(String function, String field) => {
  for (final m in RegExp(
    '${RegExp.escape(field)} in \\[([^\\]]*)\\]',
  ).allMatches(_body(function)))
    ..._strings(m.group(1)!),
};

void main() {
  test('les 12 catégories sont celles des règles', () {
    expect(categories, hasLength(12));
    expect(_allowed('isOperationShape', 'd.categoryId'), {
      for (final c in categories) c.id,
    });
  });

  test('les 4 types de livre sont ceux des règles', () {
    expect(BookType.values, hasLength(4));
    expect(_allowed('isNewBookShape', 'd.type'), {
      for (final t in BookType.values) t.name,
    });
  });

  test('les 19 actions d\'audit sont celles des règles', () {
    expect(AuditAction.values, hasLength(19));
    expect(_allowed('isAuditCreate', 'd.action'), {
      for (final a in AuditAction.values) a.name,
    });
  });

  test('sens, devises et états d\'une opération sont ceux des règles', () {
    expect(_allowed('isOperationShape', 'd.kind'), {
      for (final k in OpKind.values) k.code,
    });
    expect(_allowed('isOperationShape', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    expect(_allowed('isOperationShape', 'd.toCurrency'), {
      for (final c in Currency.values) c.code,
    });
    expect(_allowed('isOperationShape', 'd.status'), {
      for (final s in OpStatus.values) s.name,
    });
  });

  test('le délai de grâce de l\'intérim est celui des règles', () {
    expect(
      _rules,
      contains(
        "m.get('interimGraceDays', ${interimSyncGrace.inDays}) "
        '* ${Duration.millisecondsPerDay}',
      ),
    );
    expect(_body('isGraceDays'), contains('<= $maxInterimGraceDays'));
    // Toute autre lecture du champ a le même défaut.
    final defaults = {
      for (final m in RegExp(
        r"get\('interimGraceDays', (\w+)\)",
      ).allMatches(_rules))
        m.group(1),
    };
    expect(defaults, {'${interimSyncGrace.inDays}'});
  });

  test('les plafonds de montant et de taux sont ceux des règles', () {
    final shape = _body('isOperationShape');
    expect(shape, contains('d.amountCents <= $maxAmountCents\n'));
    expect(shape, contains('d.toAmountCents <= $maxAmountCents)'));
    expect(shape, contains('d.rateX100 <= $maxRateX100\n'));
  });

  test('Operation.toMap a exactement les clés des règles', () {
    final day = DateTime(2026, 12, 21);
    final operation = Operation(
      id: 'op',
      bookId: 'b',
      kind: OpKind.entree,
      title: 'Vente',
      currency: Currency.usd,
      amountCents: 500,
      rateX100: 284550,
      date: day,
      categoryId: categories.first.id,
      note: '',
      status: OpStatus.active,
      createdByUid: 'uid',
      createdByName: 'Nom',
      createdAt: day,
      createdAsInterim: false,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: false,
      rev: 1,
      transferId: null,
      toCurrency: null,
      toAmountCents: null,
    );
    expect(operation.toMap().keys.toSet(), _strings(_body('opKeys')));
  });

  test('CrashReport : clés, plateformes et longueurs des règles', () {
    const report = CrashReport(
      atMs: 1,
      version: '0.8.0',
      platform: 'web',
      type: 'StateError',
      stack: '',
      count: 1,
    );
    expect(report.toMap().keys.toSet(), _strings(_body('crashReportKeys')));
    expect(_allowed('isCrashReportWrite', 'd.platform'), {
      for (final p in AppPlatform.values) p.name,
    });
    final write = _body('isCrashReportWrite');
    expect(write, contains('isText(d.type, 1, $crashTypeMax)'));
    expect(write, contains('isText(d.stack, 0, $crashStackMax)'));
    expect(write, contains('d.count <= $crashCountMax\n'));
    expect(crashReportSlots, 10);
    expect(_body('isMyCrashReport'), contains("'_[0-9]'"));
  });

  test('Transfer : clés, devises, états, plafond et titres des règles', () {
    const transfer = Transfer(
      id: 't',
      fromBookId: 'b1',
      fromBookName: 'Caisse',
      toBookId: 'b2',
      toBookName: 'Studio',
      currency: Currency.usd,
      amountCents: 1,
      note: '',
      status: TransferStatus.sent,
      sentByUid: 'uid',
      sentByName: 'Nom',
      sentAtMs: 1,
      sendOpId: 'op',
    );
    expect(transfer.toMap().keys.toSet(), _strings(_body('transferKeys')));
    final create = _body('isTransferCreate');
    expect(_allowed('isTransferCreate', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    expect(create, contains('d.amountCents <= $maxAmountCents\n'));
    for (final (status, function) in [
      (TransferStatus.sent, 'isTransferCreate'),
      (TransferStatus.received, 'isTransferReceive'),
      (TransferStatus.cancelled, 'isTransferCancel'),
    ]) {
      expect(_body(function), contains("d.status == '${status.name}'"));
    }
    expect(TransferStatus.values, hasLength(3));
    final send = _body('isSendLeg'), close = _body('isClosingLeg');
    String prefix(String title, String book) =>
        "'${title.substring(0, title.length - book.length)}' + t.";
    expect(send, contains('${prefix(transfer.sendTitle, 'Studio')}toBookName'));
    expect(
      close,
      contains('${prefix(transfer.receiveTitle, 'Caisse')}fromBookName'),
    );
    expect(
      close,
      contains('${prefix(transfer.cancelTitle, 'Studio')}toBookName'),
    );
  });

  test('Payment : clés, modes, états, plafonds et titres des règles', () {
    const payment = Payment(
      id: 'p',
      docId: 'd',
      docNumber: '1/2026',
      clientId: null,
      payer: '',
      bookId: 'b',
      method: PaymentMethod.cash,
      currency: Currency.usd,
      amountCents: 1,
      creditCurrency: Currency.usd,
      creditCents: 1,
      rateX100: 1,
      dateMs: 0,
      note: '',
      opId: 'op',
      createdByUid: 'uid',
      createdByName: 'Nom',
      createdAsInterim: false,
      createdAt: 1,
      status: PaymentStatus.active,
    );
    expect(payment.toMap().keys, hasLength(31));
    expect(payment.toMap().keys.toSet(), _strings(_body('paymentKeys')));

    final create = _body('isPaymentCreate'), cancel = _body('isPaymentCancel');
    expect(_allowed('isPaymentCreate', 'd.method'), {
      for (final m in PaymentMethod.values) m.name,
    });
    expect(_allowed('isPaymentCreate', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    expect(PaymentStatus.values, hasLength(2));
    expect(create, contains("d.status == '${PaymentStatus.active.name}'"));
    expect(cancel, contains("d.status == '${PaymentStatus.cancelled.name}'"));
    expect(
      _body('isExcessAccept'),
      contains("d.status == '${PaymentStatus.active.name}'"),
    );
    // Montants : isPaidCents passe par isCents, borné par maxAmountCents.
    expect(_body('isPaidCents'), contains('isCents(v) && v >= 1'));
    expect(create, contains('isText(d.payer, 0, $maxPayerLength)'));
    expect(create, contains('d.cancelStampedAt == null'));
    expect(create, contains('d.receiptId == null'));
    expect(cancel, contains('d.cancelStampedAt == request.time'));
    expect(
      cancel,
      contains('isText(d.cancelReason, 1, $maxCancelReasonLength)'),
    );
    // La note est bornée sur l'opération, qui reprend celle du paiement.
    expect(
      _body('isOperationShape'),
      contains('d.note.size() <= $maxPaymentNoteLength\n'),
    );
    expect(_body('paymentLegMatches'), contains('d.note == p.note'));

    String prefix(String title) =>
        "'${title.substring(0, title.length - payment.docNumber.length)}'"
        ' + p.docNumber';
    expect(_body('isCollectLeg'), contains(prefix(payment.title)));
    expect(_body('isRefundLeg'), contains(prefix(payment.cancelTitle)));
  });

  test('Debt : clés, sens, devises, états et plafonds des règles', () {
    const debt = Debt(
      id: 'd',
      bookId: 'b',
      side: DebtSide.receivable,
      party: 'Tiers',
      clientId: null,
      phone: '',
      description: '',
      currency: Currency.usd,
      amountCents: 1,
      dateMs: 0,
      dueMs: null,
      status: DebtStatus.open,
      createdByUid: 'uid',
      createdByName: 'Nom',
      createdAt: 1,
      lastAuditId: null,
      rev: 1,
    );
    expect(debt.toMap().keys.toSet(), _strings(_body('debtKeys')));
    expect(_allowed('isDebtShape', 'd.side'), {
      for (final s in DebtSide.values) s.name,
    });
    expect(_allowed('isDebtShape', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    expect(DebtStatus.values, hasLength(3));
    expect(
      _body('isDebtCreate'),
      contains("d.status == '${DebtStatus.open.name}'"),
    );
    expect(
      _body('isDebtEdit'),
      contains("d.status == '${DebtStatus.cancelled.name}'"),
    );
    expect(_allowed('isDebtStatusMove', 'd.status'), {
      DebtStatus.open.name,
      DebtStatus.closed.name,
    });
    final shape = _body('isDebtShape');
    // Montant : isPaidCents passe par isCents, borné par maxAmountCents.
    expect(shape, contains('isPaidCents(d.amountCents)'));
    expect(shape, contains('isText(d.party, 1, $maxDebtPartyLength)'));
    expect(shape, contains('isText(d.phone, 0, $maxClientPhoneLength)'));
    expect(
      shape,
      contains('isText(d.description, 0, $maxDebtDescriptionLength)'),
    );

    const payment = DebtPayment(
      opId: 'op',
      debtId: 'd',
      createdByUid: 'uid',
      createdAt: 1,
    );
    expect(payment.toMap().keys.toSet(), _strings(_body('debtPaymentKeys')));
    for (final s in DebtSide.values) {
      expect(
        _body('repaysDebt'),
        contains("t.side == '${s.name}' && o.kind == '${s.paymentKind.code}'"),
      );
    }
  });

  test('Budget : clés, catégories, devises et bornes des règles', () {
    const budget = Budget(
      bookId: 'b',
      year: 2026,
      month: 3,
      categoryId: 'autre',
      currency: Currency.usd,
      amountCents: 1,
      updatedByUid: 'uid',
      updatedByName: 'Nom',
      updatedAt: 1,
    );
    expect(budget.toMap().keys.toSet(), _strings(_body('budgetKeys')));
    expect(_allowed('isBudgetShape', 'd.categoryId'), {
      for (final c in categories) c.id,
    });
    expect(_allowed('isBudgetShape', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    final shape = _body('isBudgetShape');
    // Montant : isPaidCents passe par isCents, borné par maxAmountCents.
    expect(shape, contains('isPaidCents(d.amountCents)'));
    expect(shape, contains('d.year >= $minBudgetYear'));
    expect(shape, contains('d.year <= $maxBudgetYear'));
  });

  test('Goal et GoalMove : clés, devises et bornes des règles', () {
    const goal = Goal(
      id: 'g',
      bookId: 'b',
      name: 'Nom',
      currency: Currency.usd,
      targetCents: 1,
      dueMs: null,
      archived: false,
      updatedByUid: 'uid',
      updatedByName: 'Nom',
      updatedAt: 1,
    );
    expect(goal.toMap().keys.toSet(), _strings(_body('goalKeys')));
    expect(_allowed('isGoalShape', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    final shape = _body('isGoalShape');
    expect(shape, contains('isText(d.name, 1, $maxGoalNameLength)'));
    expect(shape, contains('isPaidCents(d.targetCents)'));

    const move = GoalMove(
      id: 'm',
      goalId: 'g',
      amountCents: -1,
      byUid: 'uid',
      byName: 'Nom',
      at: 1,
    );
    expect(move.toMap().keys.toSet(), _strings(_body('goalMoveKeys')));
    final create = _body('isGoalMoveCreate');
    expect(create, contains('d.amountCents >= -$maxAmountCents'));
    expect(create, contains('d.amountCents <= $maxAmountCents'));
  });

  test('Recurrence : clés, listes et bornes des règles', () {
    const recurrence = Recurrence(
      id: 'r',
      bookId: 'b',
      title: 'Loyer',
      kind: OpKind.sortie,
      categoryId: 'autre',
      currency: Currency.usd,
      amountCents: 1,
      note: '',
      frequency: Frequency.monthly,
      startMs: 0,
      nextIndex: 0,
      active: true,
      updatedByUid: 'uid',
      updatedByName: 'Nom',
      updatedAt: 1,
      rev: 1,
    );
    expect(recurrence.toMap().keys.toSet(), _strings(_body('recurrenceKeys')));
    expect(_allowed('isRecurrenceShape', 'd.kind'), {
      for (final k in OpKind.values)
        if (k != OpKind.change) k.code,
    });
    expect(_allowed('isRecurrenceShape', 'd.categoryId'), {
      for (final c in categories) c.id,
    });
    expect(_allowed('isRecurrenceShape', 'd.currency'), {
      for (final c in Currency.values) c.code,
    });
    expect(_allowed('isRecurrenceShape', 'd.frequency'), {
      for (final f in Frequency.values) f.name,
    });
    // Mêmes bornes que l'opération qu'elle deviendra.
    final shape = _body('isRecurrenceShape');
    final operation = _body('isOperationShape');
    expect(shape, contains('isText(d.title, 1, $maxRecurrenceTitleLength)'));
    expect(operation, contains('d.title.size() <= $maxRecurrenceTitleLength'));
    expect(shape, contains('isText(d.note, 0, $maxRecurrenceNoteLength)'));
    expect(operation, contains('d.note.size() <= $maxRecurrenceNoteLength'));
    expect(shape, contains('isPaidCents(d.amountCents)'));
  });

  test('Seuils de solde bas : clés et bornes des règles', () {
    const thresholds = BookThresholds(bookId: 'b');
    expect(
      thresholds
          .toMap(updatedByUid: 'u', updatedByName: 'Nom', updatedAt: 1)
          .keys
          .toSet(),
      _strings(_body('alertSettingsKeys')),
    );
    expect(_body('isThreshold'), contains('v == null || isCents(v)'));
  });

  test('Closure : clés, coupures, états et plafonds des règles', () {
    const closure = Closure(
      id: 'c',
      bookId: 'b',
      expectedUsdCents: 0,
      expectedCdfCents: 0,
      countedUsdCents: 0,
      countedCdfCents: 0,
      billsUsd: {},
      billsCdf: {},
      note: '',
      status: ClosureStatus.submitted,
      submittedByUid: 'uid',
      submittedByName: 'Nom',
      submittedAsInterim: false,
      submittedAtMs: 1,
      rev: 1,
    );
    expect(closure.toMap().keys.toSet(), _strings(_body('closureKeys')));
    for (final (currency, function) in [
      (Currency.usd, 'isUsdBills'),
      (Currency.cdf, 'isCdfBills'),
    ]) {
      final body = _body(function);
      expect(_strings(body), {for (final d in denominations(currency)) '$d'});
      for (final d in denominations(currency)) {
        expect(body, contains("${d * 100} * m.get('$d', 0)"));
        expect(body, contains("isBillCount(m.get('$d', 0))"));
      }
    }
    for (final (status, function) in [
      (ClosureStatus.submitted, 'isClosureCreate'),
      (ClosureStatus.validated, 'isClosureValidate'),
      (ClosureStatus.deleted, 'isClosureDelete'),
    ]) {
      expect(_body(function), contains("d.status == '${status.name}'"));
    }
    expect(ClosureStatus.values, hasLength(3));
    expect(_body('isCounted'), contains('v <= $maxAmountCents;'));
    expect(_body('isBillCount'), contains('v <= $maxBillCount;'));
    expect(
      _body('isClosureCreate'),
      contains('d.note.size() <= $maxClosureNoteLength\n'),
    );
  });

  test('Document : clés, types, états, devises et plafonds des règles', () {
    const document = Document(
      id: 'd',
      type: DocType.invoice,
      number: '1',
      dateMs: 0,
      currency: Currency.usd,
      clientId: null,
      clientName: 'Client',
      lines: [],
      sections: [],
      title: '',
      subject: '',
      intro: '',
      validUntilMs: null,
      dueMs: null,
      discountCents: 0,
      showWords: true,
      footnote: '',
      sourceDocId: null,
      status: DocStatus.pending,
      totalCents: 0,
      createdByUid: 'uid',
      createdByName: 'Nom',
      createdAsInterim: false,
      createdAt: null,
      updatedAt: null,
      lastAuditId: null,
      rev: 1,
    );
    expect(document.toMap().keys.toSet(), _strings(_body('documentKeys')));

    // Statuts de chaque type, l'annulation à part.
    final live = _body('isLiveStatus');
    for (final (type, condition) in [
      (DocType.invoice, "d.type == 'invoice' && d.status in ["),
      (DocType.proforma, "d.type in ['proforma', 'quote']"),
      (DocType.quote, "d.type in ['proforma', 'quote']"),
    ]) {
      expect(live, contains(condition));
      final branch = live.substring(live.indexOf(condition));
      final statuses = RegExp(r'd\.status in \[([^\]]*)\]')
          .firstMatch(branch)!
          .group(1)!;
      expect(_strings(statuses), {
        for (final s in type.statuses)
          if (s != DocStatus.cancelled) s.code,
      });
    }
    expect(
      _body('isDocumentCancel'),
      contains("d.status == '${DocStatus.cancelled.code}'"),
    );
    expect(_allowed('isNumberingShape', 'type'), {
      for (final t in DocType.values) t.code,
      VerificationKind.receipt.name,
    });
    for (final function in ['isDocumentShape', 'isArticleShape']) {
      expect(_allowed(function, 'd.currency'), {
        for (final c in Currency.values) c.code,
      });
    }

    final shape = _body('isDocumentShape');
    for (final (field, min, max) in [
      ('number', 1, maxNumberLength),
      ('title', 0, maxTitleLength),
      ('subject', 0, maxSubjectLength),
      ('intro', 0, maxIntroLength),
      ('footnote', 0, maxFootnoteLength),
    ]) {
      expect(shape, contains('isText(d.$field, $min, $max)'));
    }
    expect(
      shape,
      contains(
        'isText(d.deposit + d.delay + d.warranty, 0, '
        '${3 * maxConditionLength})',
      ),
    );
    final invoice = _body('isInvoiceBody'), quote = _body('isQuoteBody');
    expect(invoice, contains('d.lines.size() <= $maxDocLines\n'));
    expect(quote, contains('d.sections.size() <= $maxQuoteSections\n'));
    expect(invoice, contains('isText(d.clientName, 1, $maxClientNameLength)'));
    expect(quote, contains('isText(d.clientName, 0, $maxClientNameLength)'));
    expect(_body('isCents'), contains('v <= $maxAmountCents;'));
    expect(
      _body('isClientShape'),
      contains('isText(d.name, 1, $maxClientNameLength)'),
    );
    expect(
      _body('isClientShape'),
      contains('isText(d.phone, 0, $maxClientPhoneLength)'),
    );
    expect(_allowed('isClientShape', 'd.kind'), {
      for (final k in ClientKind.values) k.name,
    });
    final clientKeys = const Client(id: 'c', name: 'N').toMap().keys.toSet();
    for (final list in ['hasAll', 'hasOnly']) {
      final keys = RegExp('d\\.keys\\(\\)\\.$list\\(\\[([^\\]]*)\\]\\)')
          .firstMatch(_body('isClientShape'))!
          .group(1)!;
      expect(_strings(keys), clientKeys, reason: list);
    }
    final article = _body('isArticleShape');
    expect(
      article,
      contains('isText(d.designation, 1, $maxDesignationLength)'),
    );
    expect(article, contains('isText(d.unit, 0, $maxUnitLength)'));
    expect(
      _body('isNumberingShape'),
      contains('isText(d.lastNumber, 1, $maxNumberLength)'),
    );
  });

  test('Verification : clés, copie, états et actions des règles', () {
    const verification = Verification(
      ws: 'w',
      kind: VerificationKind.invoice,
      number: '1',
      dateMs: 1,
      currency: Currency.usd,
      amountCents: 0,
      client: 'Client',
      subject: '',
      validUntilMs: null,
      lines: [],
      sections: [],
      discountCents: 0,
      deposit: '',
      delay: '',
      warranty: '',
      docNumber: null,
      signer: '',
      status: VerificationStatus.valid,
      replacedBy: null,
      withdrawn: false,
      withdrawAuditId: null,
      rev: 1,
    );
    final keys = verification.toMap().keys.toSet();
    expect(keys, hasLength(22));
    expect(keys, _strings(_body('verificationKeys')));
    // Tout ce qui change dans une copie : le reste est figé, ou au retrait.
    expect(
      _strings(_body('isVerificationSync')),
      keys.difference({
        'ws',
        'kind',
        'docNumber',
        'replacedBy',
        'withdrawn',
        'withdrawAuditId',
      }),
    );
    // Chaque champ copié est comparé, pour un document comme pour un reçu, dont
    // mirrorsSource a déjà lu le type.
    final copied = keys.difference({
      'ws',
      'replacedBy',
      'withdrawn',
      'withdrawAuditId',
    });
    for (final (function, compared) in [
      ('mirrorsDocument', copied),
      ('mirrorsReceipt', copied.difference({'kind'})),
    ]) {
      final mirror = _body(function);
      for (final key in compared) {
        expect(
          mirror,
          matches(RegExp('d\\.$key\\b')),
          reason: '$function : $key',
        );
      }
      expect(mirror, contains('isText(d.signer, 0, $maxSignerLength)'));
    }
    expect(
      _body('mirrorsSource'),
      contains("d.kind == '${VerificationKind.receipt.name}'"),
    );
    expect(_strings(_body('isVerificationReplace')), {
      'status',
      'replacedBy',
      VerificationKind.receipt.name,
      VerificationStatus.cancelled.name,
      VerificationStatus.replaced.name,
    });
    expect(_strings(_body('publicStatus')), {
      DocStatus.cancelled.code,
      VerificationStatus.cancelled.name,
      VerificationStatus.valid.name,
    });
    expect(_strings(_body('withdrawAction')), {
      AuditAction.verificationWithdrawn.name,
      AuditAction.verificationRestored.name,
    });
  });

  test('Receipt : clés, sources, états, plafonds et actions des règles', () {
    final keys = receipt().toMap().keys.toSet();
    expect(keys, hasLength(30));
    expect(keys, _strings(_body('receiptKeys')));

    expect(ReceiptSource.values, hasLength(2));
    expect(_strings(_body('matchesSource')), {
      for (final s in ReceiptSource.values) s.name,
    });
    expect(ReceiptStatus.values, hasLength(2));
    final create = _body('isReceiptCreate');
    expect(create, contains("d.status == '${ReceiptStatus.active.name}'"));
    for (final (field, max) in [
      ('number', maxNumberLength),
      ('payer', maxPayerLength),
      ('purpose', maxPurposeLength),
      ('amountWords', maxAmountWordsLength),
    ]) {
      expect(create, contains('isText(d.$field, 1, $max)'));
    }
    expect(receiptId('source', 2), 'source-2');
    expect(create, contains("id == d.sourceId + '-' + string(d.issue)"));

    for (final function in ['isReceiptCascade', 'isReceiptCancel']) {
      expect(
        _body(function),
        contains("d.status == '${ReceiptStatus.cancelled.name}'"),
      );
    }
    final cancel = _body('isReceiptCancel');
    expect(
      cancel,
      contains('isText(d.cancelReason, 1, $maxCancelReasonLength)'),
    );
    expect(cancel, contains("'${AuditAction.receiptCancelled.name}'"));
    final renumber = _body('isReceiptRenumber');
    expect(renumber, contains('isText(d.number, 1, $maxNumberLength)'));
    expect(renumber, contains("'${AuditAction.receiptRenumbered.name}'"));
  });

  test('PublicProfile : clés, plafonds et formats des règles', () {
    const profile = PublicProfile(
      name: 'Radio',
      phone: '',
      whatsapp: '',
      email: '',
      address: '',
      rccm: '',
      idNat: '',
    );
    final shape = _body('isPublicProfileShape');
    final keys = profile.toMap().keys.toSet();
    expect(keys, hasLength(7));
    expect(keys, _strings(_body('publicProfileKeys')));
    for (final (field, min, max) in [
      ('name', 1, maxPublicNameLength),
      ('email', 0, maxPublicEmailLength),
      ('address', 0, maxPublicAddressLength),
      ('rccm', 0, maxPublicIdLength),
      ('idNat', 0, maxPublicIdLength),
    ]) {
      expect(shape, contains('isText(d.$field, $min, $max)'));
    }
    expect(shape, contains("d.phone.matches('$publicPhonePattern')"));
    expect(shape, contains("d.whatsapp.matches('$publicWhatsappPattern')"));
  });

  // Les règles acceptent ces lots (test/rules/receipts.test.js) ; ce que
  // l'application y lira doit donc lui être lisible.
  test('les reçus de receipt_batches.json se relisent à l\'identique', () {
    final batches = jsonDecode(
      File('test/rules/receipt_batches.json').readAsStringSync(),
    ) as List<Object?>;
    final receipts = <Receipt>[], records = <Verification>[];
    for (final write in batches.expand((b) => b! as List<Object?>)) {
      final w = write! as Map<String, Object?>;
      if (w['op'] != 'set') continue;
      final path = w['path']! as String;
      final data = w['data']! as Map<String, Object?>;
      final id = path.split('/').last;
      if (path.contains('/receipts/')) {
        final r = Receipt.fromMap(id, data);
        expect(r.toMap(), data);
        expect(id, receiptId(r.sourceId, r.issue));
        receipts.add(r);
      } else if (path.startsWith('verifications/')) {
        records.add(Verification.fromMap(data));
        expect(records.last.toMap(), data);
      }
    }
    expect([for (final r in receipts) r.issue], [1, 2, 1]);
    for (final (i, r) in receipts.indexed) {
      final f = records[i];
      expect(f.kind, VerificationKind.receipt);
      expect(
        (f.number, f.client, f.subject, f.docNumber, f.amountCents),
        (r.number, r.payer, r.purpose, r.docNumber, r.amountCents),
      );
    }
  });

  test('Book.toCreateMap a exactement les clés des règles', () {
    final book = Book(
      id: 'b',
      name: 'Caisse',
      type: BookType.caisseEspeces,
      color: 0,
      archived: false,
      openingUsdCents: 0,
      openingCdfCents: 0,
      balanceUsdCents: 0,
      balanceCdfCents: 0,
      createdAt: DateTime(2026, 12, 21),
    );
    expect(
      book.toCreateMap(lastAuditId: 'a').keys.toSet(),
      _strings(_body('bookKeys')),
    );
  });
}
