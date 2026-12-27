import 'dart:math';

import 'money.dart';
import 'operation.dart';
import 'strict_reader.dart';

/// Longueurs maximales du tiers et de la description (celles des règles). Le
/// téléphone a celle d'un tiers du répertoire (`maxClientPhoneLength`).
const int maxDebtPartyLength = 120;
const int maxDebtDescriptionLength = 300;

/// Côté d'une dette ; le nom (`name`) est stocké dans Firestore.
enum DebtSide {
  /// On doit cet argent à la radio.
  receivable('in', 'À encaisser'),

  /// La radio doit cet argent.
  payable('out', 'À payer');

  const DebtSide(this._kindCode, this.labelFr);

  final String _kindCode;
  final String labelFr;

  /// Sens de l'opération qui rembourse.
  OpKind get paymentKind => OpKind.fromCode(_kindCode);
}

/// État d'une dette : une dette annulée ne change plus.
enum DebtStatus { open, closed, cancelled }

/// Dette ou créance sans facture, dans un livre
/// (`books/{bookId}/debts/{id}`). La créer ne bouge pas la caisse, et ce qui est
/// remboursé n'y est jamais stocké : cela se calcule ([debtStateOf]).
class Debt {
  const Debt({
    required this.id,
    required this.bookId,
    required this.side,
    required this.party,
    required this.clientId,
    required this.phone,
    required this.description,
    required this.currency,
    required this.amountCents,
    required this.dateMs,
    required this.dueMs,
    required this.status,
    required this.createdByUid,
    required this.createdByName,
    required this.createdAt,
    required this.lastAuditId,
    required this.rev,
  });

  final String id, bookId, party, phone, description;

  /// Tiers du répertoire ; `null` si le nom a été saisi à la main.
  final String? clientId;
  final DebtSide side;
  final Currency currency;

  /// Montant de départ, avant tout remboursement.
  final int amountCents;

  /// Jours du calendrier à minuit UTC, en millisecondes. Ne jamais leur
  /// appliquer `toLocal()`.
  final int dateMs;
  final int? dueMs;
  final DebtStatus status;
  final String createdByUid, createdByName;

  /// Heure de saisie de l'appareil, en millisecondes.
  final int createdAt;

  /// Dernière correction ou annulation au journal ; `null` sans aucune.
  final String? lastAuditId;
  final int rev;

  /// Document Firestore (sans `id` ni `bookId`, portés par le chemin) ; toutes
  /// les clés y sont toujours, même vides.
  Map<String, Object?> toMap() => {
    'side': side.name,
    'party': party,
    'clientId': clientId,
    'phone': phone,
    'description': description,
    'currency': currency.code,
    'amountCents': amountCents,
    'dateMs': dateMs,
    'dueMs': dueMs,
    'status': status.name,
    'createdByUid': createdByUid,
    'createdByName': createdByName,
    'createdAt': createdAt,
    'lastAuditId': lastAuditId,
    'rev': rev,
  };

  /// Lecture stricte : clé inconnue ou manquante, type ou valeur inattendus
  /// lèvent un [ArgumentError].
  factory Debt.fromMap(String bookId, String id, Map<String, Object?> map) {
    final r = StrictReader(map, 'dette');
    final debt = Debt(
      id: id,
      bookId: bookId,
      side: DebtSide.values.byName(r.read('side')),
      party: r.read('party'),
      clientId: r.read('clientId'),
      phone: r.read('phone'),
      description: r.read('description'),
      currency: Currency.fromCode(r.read('currency')),
      amountCents: r.read('amountCents'),
      dateMs: r.read('dateMs'),
      dueMs: r.read('dueMs'),
      status: DebtStatus.values.byName(r.read('status')),
      createdByUid: r.read('createdByUid'),
      createdByName: r.read('createdByName'),
      createdAt: r.read('createdAt'),
      lastAuditId: r.read('lastAuditId'),
      rev: r.read('rev'),
    );
    r.done();
    return debt;
  }
}

/// Rattache l'opération [opId] du livre à une dette
/// (`books/{b}/debtPayments/{opId}`). Le montant n'est que sur l'opération.
class DebtPayment {
  const DebtPayment({
    required this.opId,
    required this.debtId,
    required this.createdByUid,
    required this.createdAt,
  });

  final String opId, debtId, createdByUid;

  /// Heure de saisie de l'opération, en millisecondes : la même, exactement.
  final int createdAt;

  /// Document Firestore (sans [opId], porté par le chemin).
  Map<String, Object?> toMap() => {
    'debtId': debtId,
    'createdByUid': createdByUid,
    'createdAt': createdAt,
  };

  /// Lecture stricte, comme [Debt.fromMap].
  factory DebtPayment.fromMap(String opId, Map<String, Object?> map) {
    final r = StrictReader(map, 'remboursement');
    final payment = DebtPayment(
      opId: opId,
      debtId: r.read('debtId'),
      createdByUid: r.read('createdByUid'),
      createdAt: r.read('createdAt'),
    );
    r.done();
    return payment;
  }
}

/// Où en est une dette, d'après ses opérations rattachées.
class DebtState {
  const DebtState({
    required this.paidCents,
    required this.dueCents,
    required this.excessCents,
    required this.settled,
    required this.complete,
    required this.payments,
    required this.otherCurrency,
    required this.wrongSide,
  });

  /// Remboursé, reste dû et trop remboursé ; jamais négatifs.
  final int paidCents, dueCents, excessCents;

  /// Entièrement remboursée ; toujours faux si [complete] est faux.
  final bool settled;

  /// Faux tant que toutes les opérations rattachées ne sont pas arrivées : le
  /// reste dû est alors à confirmer.
  final bool complete;

  /// Opérations comptées dans [paidCents].
  final List<Operation> payments;

  /// Opérations actives corrigées depuis dans une autre devise, ou dans l'autre
  /// sens : pas comptées, à examiner.
  final int otherCurrency, wrongSide;

  /// Une opération est mise de côté : le reste dû est peut-être faux.
  bool get toReview => otherCurrency > 0 || wrongSide > 0;

  /// Ce qui est à examiner, une phrase par motif ; vide si rien ne l'est.
  List<String> get reviewNotesFr => [
    if (otherCurrency == 1)
      'Un remboursement a changé de devise : à examiner.'
    else if (otherCurrency > 1)
      '$otherCurrency remboursements ont changé de devise : à examiner.',
    if (wrongSide == 1)
      'Un remboursement a changé de sens : à examiner.'
    else if (wrongSide > 1)
      '$wrongSide remboursements ont changé de sens : à examiner.',
  ];
}

/// Une dette et où elle en est.
class DebtView {
  const DebtView(this.debt, this.state);

  final Debt debt;

  /// `complete` est faux tant que le serveur n'a pas confirmé tous ses
  /// remboursements, ou si l'un d'eux est illisible.
  final DebtState state;
}

/// État de [d]. [linked] : ses opérations rattachées, supprimées comprises ;
/// [complete] : elles sont toutes là.
DebtState debtStateOf(
  Debt d,
  List<Operation> linked, {
  required bool complete,
}) {
  final payments = <Operation>[];
  var paid = 0, otherCurrency = 0, wrongSide = 0;
  for (final o in linked) {
    if (o.status != OpStatus.active) continue;
    if (o.currency != d.currency) {
      otherCurrency++;
    } else if (o.kind != d.side.paymentKind) {
      wrongSide++;
    } else {
      payments.add(o);
      paid += o.amountCents;
    }
  }
  return DebtState(
    paidCents: paid,
    dueCents: max(0, d.amountCents - paid),
    excessCents: max(0, paid - d.amountCents),
    settled: complete && paid >= d.amountCents,
    complete: complete,
    payments: payments,
    otherCurrency: otherCurrency,
    wrongSide: wrongSide,
  );
}

/// Vrai si l'échéance d'une dette ouverte est passée ([todayMs] : minuit UTC du
/// jour) et qu'il reste sûrement à payer : ni incomplète, ni à examiner. Le
/// jour même n'est pas en retard.
bool isDebtOverdue(Debt d, DebtState s, int todayMs) {
  final due = d.dueMs;
  return d.status == DebtStatus.open &&
      s.complete &&
      !s.toReview &&
      !s.settled &&
      due != null &&
      due < todayMs;
}

/// Échéance la plus proche d'abord, sans échéance en dernier ; à égalité, la
/// plus ancienne.
int compareDebts(Debt a, Debt b) {
  final da = a.dueMs, db = b.dueMs;
  if (da != db) {
    if (da == null) return 1;
    if (db == null) return -1;
    return da.compareTo(db);
  }
  final byDate = a.dateMs.compareTo(b.dateMs);
  return byDate != 0 ? byDate : a.id.compareTo(b.id);
}
