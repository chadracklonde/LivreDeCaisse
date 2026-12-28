import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/reminders.dart';
import 'package:livre_de_caisse/domain/settlement.dart';

import '../helpers/debt_screens.dart' show debt, repayment;
import '../helpers/planning_screens.dart' show recurrence;
import 'doc_fixtures.dart';
import 'payment_fixtures.dart';

/// Mardi 22 décembre 2026, midi.
final _now = DateTime(2026, 12, 22, 12);

List<Receivable> _due(
  List<Document> docs, {
  Map<String, List<Payment>> paid = const {},
}) => receivablesOf(docs, paid, day(2026, 12, 22));

Document _invoice(int dueMs, [String id = 'd1']) =>
    doc(id: id, dueMs: dueMs, clientName: 'Client Fictif');

DebtView _debt(
  int? dueMs, {
  List<Operation> paid = const [],
  bool complete = true,
  DebtStatus status = DebtStatus.open,
}) {
  final d = debt(dueMs: dueMs, status: status);
  return DebtView(d, debtStateOf(d, paid, complete: complete));
}

List<Reminder> _plan({
  List<Receivable> receivables = const [],
  List<DebtView> debts = const [],
  List<Recurrence> recurrences = const [],
  int lowBooks = 0,
  bool moreInvoices = false,
  DateTime? now,
  int days = 30,
  int max = 40,
}) => planReminders(
  receivables: receivables,
  debts: debts,
  recurrences: recurrences,
  lowBooks: lowBooks,
  moreInvoices: moreInvoices,
  now: now ?? _now,
  days: days,
  max: max,
);

List<(ReminderKind, DateTime)> _when(List<Reminder> l) => [
  for (final r in l) (r.kind, r.at),
];

/// Un instant lu dans un autre fuseau que celui de la machine de test.
class _Elsewhere implements DateTime {
  _Elsewhere(this._instant, {required this._local});

  final DateTime _instant, _local;

  @override
  DateTime toLocal() => _local;

  @override
  int get year => _instant.year;
  @override
  int get month => _instant.month;
  @override
  int get day => _instant.day;
  @override
  int get microsecondsSinceEpoch => _instant.microsecondsSinceEpoch;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('rien à rappeler', () {
    expect(_plan(), isEmpty);
  });

  group('factures', () {
    test('le jour même, le lendemain, puis chaque lundi', () {
      final l = _plan(receivables: _due([_invoice(day(2026, 12, 30))]));
      expect(_when(l), [
        (ReminderKind.invoiceDue, DateTime(2026, 12, 30, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2026, 12, 31, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2027, 1, 4, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2027, 1, 11, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2027, 1, 18, 8)),
      ]);
      expect(l.first.text, '1 facture à échéance le 30 décembre.');
      expect(l.last.text, '1 facture en retard au 18 janvier.');
    });

    test('le lendemain est un lundi : un seul rappel ce jour-là', () {
      final l = _plan(
        receivables: _due([_invoice(day(2026, 12, 27))]),
        days: 7,
      );
      expect(_when(l), [
        (ReminderKind.invoiceDue, DateTime(2026, 12, 27, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2026, 12, 28, 8)),
      ]);
    });

    test('déjà en retard : les lundis seulement', () {
      final l = _plan(
        receivables: _due([_invoice(day(2026, 12, 1))]),
        days: 13,
      );
      expect(_when(l), [
        (ReminderKind.invoiceOverdue, DateTime(2026, 12, 28, 8)),
        (ReminderKind.invoiceOverdue, DateTime(2027, 1, 4, 8)),
      ]);
    });

    test('deux le même jour : un rappel ; un retard compte tous ceux du '
        'jour', () {
      final l = _plan(
        receivables: _due([
          _invoice(day(2026, 12, 28), 'a'),
          _invoice(day(2026, 12, 28), 'b'),
          _invoice(day(2026, 12, 1), 'c'),
        ]),
        days: 7,
      );
      expect(
        [for (final r in l) r.text],
        [
          '2 factures à échéance le 28 décembre.',
          '1 facture en retard au 28 décembre.',
          '3 factures en retard au 29 décembre.',
        ],
      );
    });

    test('il en existe peut-être d’autres : « Au moins »', () {
      final l = _plan(
        receivables: _due([
          _invoice(day(2026, 12, 24), 'a'),
          _invoice(day(2026, 12, 24), 'b'),
        ]),
        moreInvoices: true,
        days: 3,
      );
      expect(
        [for (final r in l) r.text],
        [
          'Au moins 2 factures à échéance le 24 décembre.',
          'Au moins 2 factures en retard au 25 décembre.',
        ],
      );
    });

    test('payée dans une autre devise, à vérifier : pas de rappel', () {
      final l = _plan(
        receivables: _due(
          [_invoice(day(2026, 12, 24))],
          paid: {
            'd1': [pay(creditCents: 100, creditCurrency: Currency.cdf)],
          },
        ),
      );
      expect(l, isEmpty);
    });
  });

  group('dettes', () {
    test('le jour même seulement, des deux côtés', () {
      final l = _plan(
        debts: [
          _debt(day(2026, 12, 24)),
          _debt(day(2026, 12, 24)),
          _debt(day(2026, 12, 25)),
          _debt(null),
        ],
      );
      expect(_when(l), [
        (ReminderKind.debtDue, DateTime(2026, 12, 24, 8)),
        (ReminderKind.debtDue, DateTime(2026, 12, 25, 8)),
      ]);
      expect(
        [for (final r in l) r.text],
        [
          '2 dettes ou créances à échéance le 24 décembre.',
          '1 dette ou créance à échéance le 25 décembre.',
        ],
      );
    });

    test('remboursée, à examiner, à confirmer ou classée : rien', () {
      final due = day(2026, 12, 24);
      expect(
        _plan(
          debts: [
            _debt(due, paid: [repayment('o1', 8000)]),
            _debt(due, paid: [repayment('o1', 100, currency: Currency.cdf)]),
            _debt(due, complete: false),
            _debt(due, status: DebtStatus.closed),
            _debt(due, status: DebtStatus.cancelled),
          ],
        ),
        isEmpty,
      );
    });
  });

  group('récurrences', () {
    test('chaque échéance à venir, pas les suspendues', () {
      final l = _plan(
        recurrences: [
          recurrence(frequency: Frequency.weekly, startMs: day(2026, 12, 24)),
          recurrence(startMs: day(2026, 12, 31)),
          recurrence(startMs: day(2026, 12, 25), active: false),
        ],
        days: 14,
      );
      expect(_when(l), [
        (ReminderKind.recurrenceDue, DateTime(2026, 12, 24, 8)),
        (ReminderKind.recurrenceDue, DateTime(2026, 12, 31, 8)),
      ]);
      expect(
        [for (final r in l) r.text],
        [
          '1 récurrence à échéance le 24 décembre.',
          '2 récurrences à échéance le 31 décembre.',
        ],
      );
    });

    test('beaucoup d’échéances oubliées ne cachent pas la suivante', () {
      final l = _plan(
        recurrences: [
          recurrence(frequency: Frequency.weekly, startMs: day(2020, 1, 2)),
        ],
        days: 7,
      );
      expect(_when(l), [
        (ReminderKind.recurrenceDue, DateTime(2026, 12, 24, 8)),
      ]);
    });

    test('déjà traitée : la suivante', () {
      final l = _plan(
        recurrences: [recurrence(startMs: day(2026, 12, 24), nextIndex: 1)],
      );
      expect(l, isEmpty);
    });
  });

  test('solde bas : une fois, au prochain matin', () {
    final after = _plan(lowBooks: 2).single;
    expect(
      (after.kind, after.at),
      (ReminderKind.lowBalance, DateTime(2026, 12, 23, 8)),
    );
    expect(after.text, '2 livres ont un solde bas.');
    final before = _plan(lowBooks: 1, now: DateTime(2026, 12, 22, 7)).single;
    expect(before.at, DateTime(2026, 12, 22, 8));
    expect(before.text, '1 livre a un solde bas.');
  });

  test('l’échéance du jour : programmée avant 8 h, plus à 8 h ni après', () {
    List<DateTime> at(DateTime now) => [
      for (final r in _plan(debts: [_debt(day(2026, 12, 22))], now: now)) r.at,
    ];
    expect(at(DateTime(2026, 12, 22, 7, 59)), [DateTime(2026, 12, 22, 8)]);
    expect(at(DateTime(2026, 12, 22, 8)), isEmpty);
    expect(at(DateTime(2026, 12, 22, 9)), isEmpty);
  });

  test('30 jours, le dernier compris', () {
    List<DebtView> on(int d) => [_debt(day(2027, 1, d))];
    expect(_plan(debts: on(21)), hasLength(1));
    expect(_plan(debts: on(22)), isEmpty);
  });

  test('40 au plus, les plus proches ; identifiants de 1 à 40, stables', () {
    List<Reminder> all() => _plan(
      debts: [for (var i = 1; i <= 30; i++) _debt(day(2026, 12, 22 + i))],
      recurrences: [
        for (var i = 1; i <= 30; i++)
          recurrence(startMs: day(2026, 12, 22 + i)),
      ],
    );
    final l = all();
    expect([for (final r in l) r.id], [for (var i = 1; i <= 40; i++) i]);
    expect(l.last.at, DateTime(2027, 1, 11, 8));
    expect(
      [for (final r in all()) (r.id, r.kind, r.at, r.text)],
      [for (final r in l) (r.id, r.kind, r.at, r.text)],
    );
  });

  test("téléphone éteint des jours : lu en retard, le rappel dit sa date, "
      'jamais « aujourd’hui »', () {
    final l = _plan(
      receivables: _due([_invoice(day(2027, 1, 1))]),
      debts: [_debt(day(2027, 1, 1))],
      recurrences: [recurrence(startMs: day(2027, 1, 1))],
      days: 12,
    );
    expect(
      [for (final r in l) r.text],
      [
        '1 facture à échéance le 1er janvier.',
        '1 dette ou créance à échéance le 1er janvier.',
        '1 récurrence à échéance le 1er janvier.',
        '1 facture en retard au 2 janvier.',
      ],
    );
  });

  test('ni montant, ni nom : rien que le nombre, la phrase et le jour', () {
    final l = _plan(
      receivables: _due([_invoice(day(2026, 12, 24))]),
      debts: [_debt(day(2026, 12, 24))],
      recurrences: [recurrence(startMs: day(2026, 12, 24))],
      lowBooks: 1,
    );
    expect({for (final r in l) r.kind}, ReminderKind.values.toSet());
    for (final r in l) {
      expect(r.text, startsWith('1 '));
      expect(
        r.text
            .substring(1)
            .replaceFirst(RegExp(r' \d{1,2} (décembre|janvier)\.$'), ''),
        isNot(contains(RegExp(r'\d'))),
      );
      expect(
        r.text,
        isNot(contains(RegExp('Fictif|Loyer|studio|USD|CDF|FC|[\$]'))),
      );
    }
  });

  test("« aujourd'hui » est le jour de l'appareil, pas celui de l'instant "
      'reçu', () {
    // Le 21 pour qui le lit tel quel, le 22 sur l'appareil.
    final now = _Elsewhere(
      DateTime.utc(2026, 12, 21, 23, 30),
      local: DateTime(2026, 12, 22, 1, 30),
    );
    final l = _plan(debts: [_debt(day(2026, 12, 22))], now: now, days: 0);
    expect(l, hasLength(1));
  });

  test('même jour du calendrier, et « aujourd’hui » de l’appareil, à UTC+2 '
      'et à UTC−5', () async {
    final dart =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart';
    // 23 h 30 le 27 en UTC, puis 3 h le 28 : quel jour sur l'appareil ?
    for (final (zone, expected) in [
      ('Africa/Lubumbashi', '2026-12-28 08:00:00.000|2|28|28'),
      ('America/Bogota', '2026-12-28 08:00:00.000|-5|27|27'),
    ]) {
      final run = await Process.run(
        dart,
        [
          '--packages=.dart_tool/package_config.json',
          'test/helpers/local_time_probe.dart',
        ],
        environment: {'TZ': zone},
      );
      expect('${run.stdout}'.trim(), expected, reason: '${run.stderr}');
    }
    // Windows ne tient pas compte de `TZ`.
  }, skip: Platform.isWindows);
}
