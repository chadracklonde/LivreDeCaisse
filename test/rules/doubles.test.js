// Aucun champ entier ne peut devenir un nombre à virgule (firestore.rules).
//
// Pour les règles, 9500.0 == 9500 : `affectedKeys` ne voit pas un entier
// inchangé réécrit à virgule, et l'application ne sait pas relire le document.
// Le SDK JavaScript écrit tout nombre entier comme un entier ; seule l'API REST
// envoie un doubleValue, comme pourrait le faire un autre client.
//
// Chaque étape est un lot complet. Il est d'abord accepté en entiers, puis
// refusé dès qu'un seul de ses nombres, dans n'importe lequel de ses documents
// et changé ou non, passe à virgule. Les nombres sont trouvés dans les données :
// un nouveau champ est testé sans rien ajouter ici. Les clôtures ont leurs
// propres tests (closures.test.js). Même lancement que rules.test.js.

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it, before, after, beforeEach } = require('node:test');
const {
  initializeTestEnvironment,
} = require('@firebase/rules-unit-testing');
const {
  ficheOf, fichePath, receiptOf, receiptFicheOf,
} = require('./fiches');

const PROJECT_ID = 'demo-livre-de-caisse';
const DAY = 86400000;
const NOW = Date.now();
const WS = 'workspaces/wsA';
const book = (b) => `${WS}/books/${b}`;
const op = (b, id) => `${book(b)}/operations/${id}`;
const transfer = (id) => `${WS}/transfers/${id}`;
const audit = `${WS}/audit/aNew`;

// --- Documents de départ ----------------------------------------------------

const ROLES = {
  dir: 'directeur', fin: 'chargeFinances', cai: 'caissier',
  int: 'caissierInterim',
};
const PERIOD = {
  interimFrom: NOW - DAY, interimUntil: NOW + DAY, interimGraceDays: 7,
};
const memberDoc = (uid, role, over = {}) => ({
  displayName: 'Nom', email: `${uid}@radio.cd`, phone: null, role,
  status: 'active', interimFrom: null, interimUntil: null,
  bookIds: ['b1', 'b2'], ...over,
});
const inviteDoc = (over = {}) => ({
  email: 'neuf@radio.cd', createdByUid: 'dir', role: 'caissierInterim',
  status: 'pending', bookIds: ['b1'], ...PERIOD, claimedByUid: null, ...over,
});
const newBook = {
  name: 'Caisse', type: 'caisseEspeces', color: 7, archived: false,
  openingUsdCents: 5000, openingCdfCents: 6000,
  balanceUsdCents: 5000, balanceCdfCents: 6000,
  createdAt: 1700000000000, lastAuditId: 'aOld',
};
const BOOK = { ...newBook, balanceUsdCents: 100000, balanceCdfCents: 900000, lastOpId: 'opOld' };
const opDoc = (uid, over = {}) => ({
  kind: 'in', title: 'Vente', currency: 'USD', amountCents: 1000,
  rateX100: 284550, date: 19700 * DAY, categoryId: 'ventesRecettes', note: '',
  status: 'active', createdByUid: uid, createdByName: 'Nom',
  createdAt: 1700000000000, createdAsInterim: false, updatedAt: null,
  lastAuditId: null, hasAttachment: false, rev: 1, transferId: null,
  paymentId: null, toCurrency: null, toAmountCents: null, ...over,
});
const EXCHANGE = {
  kind: 'exchange', categoryId: 'autre', toCurrency: 'CDF',
  toAmountCents: 28000,
};
const SENT = {
  fromBookId: 'b1', fromBookName: 'Caisse', toBookId: 'b2', toBookName: 'Banque',
  currency: 'USD', amountCents: 1000, note: '', status: 'sent',
  sentByUid: 'cai', sentByName: 'Nom', sentAtMs: 1700000000000,
  sendOpId: 'opNew', receiveOpId: null, receivedByUid: null,
  receivedByName: null, receivedAtMs: null, cancelOpId: null,
  cancelledByUid: null, cancelledByName: null, cancelledAtMs: null,
};
const SEEDED_TRANSFER = { ...SENT, sendOpId: 'opSent' };
const leg = (uid, kind, title) =>
  opDoc(uid, { kind, title, categoryId: 'autre', transferId: 't1' });
/** Tous les nombres y sont : validité ou échéance, et remise comprises. */
const docDoc = (type, over = {}) => {
  const line = {
    qtyHundredths: 100, unit: '', designation: 'Spot', unitPriceCents: 10000,
  };
  const quote = type === 'quote';
  return {
    type, number: '1/2026', dateMs: 19700 * DAY, currency: 'USD',
    clientId: null, clientName: 'Client', lines: quote ? [] : [line],
    sections: quote ? [{ name: 'Studio', items: [line] }] : [],
    title: '', subject: '', intro: '', validUntilMs: 19730 * DAY,
    dueMs: quote ? null : 19730 * DAY,
    discountCents: quote ? 0 : 500,
    showWords: true, footnote: '', deposit: '', delay: '', warranty: '',
    sourceDocId: null,
    status: quote ? 'sent' : 'pending', totalCents: quote ? 10000 : 9500,
    createdByUid: 'fin', createdByName: 'Nom', createdAsInterim: false,
    createdAt: 1700000000000, updatedAt: null, lastAuditId: 'aOld', rev: 1,
    ...over,
  };
};
/** Paiement actif, avec un excédent déjà accepté : tous les nombres y sont. */
const payment = (id) => `${WS}/payments/${id}`;
const ACCEPTED = {
  excessAcceptedCents: 500, excessAcceptedByUid: 'fin',
  excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000000,
};
const payDoc = (over = {}) => ({
  docId: 'invoice', docNumber: '1/2026', clientId: null, payer: '',
  bookId: 'b1', method: 'cash', currency: 'USD', amountCents: 1000,
  creditCurrency: 'USD', creditCents: 1000, rateX100: 284550,
  dateMs: 19700 * DAY, note: '', opId: 'opPaid', createdByUid: 'cai',
  createdByName: 'Nom', createdAsInterim: false, createdAt: 1700000000000,
  status: 'active', cancelOpId: null, cancelReason: null, cancelledByUid: null,
  cancelledByName: null, cancelledAtMs: null, cancelledAsInterim: null,
  cancelStampedAt: null,
  excessAcceptedCents: null, excessAcceptedByUid: null,
  excessAcceptedByName: null, excessAcceptedAtMs: null, receiptId: null, ...over,
});
const payOp = (paymentId, over = {}) => opDoc('cai', {
  title: 'Paiement facture 1/2026', paymentId, ...over,
});
/** Dette ouverte de 100,00 $ à encaisser, avec échéance. */
const debt = (id) => `${book('b1')}/debts/${id}`;
const debtDoc = (over = {}) => ({
  side: 'receivable', party: 'Tiers', clientId: null, phone: '',
  description: '', currency: 'USD', amountCents: 10000, dateMs: 19700 * DAY,
  dueMs: 19730 * DAY, status: 'open', createdByUid: 'fin', createdByName: 'Nom',
  createdAt: 1700000000000, lastAuditId: null, rev: 1, ...over,
});
const budgetDoc = (over = {}) => ({
  year: 2026, month: 12, categoryId: 'fournitures', currency: 'USD',
  amountCents: 10000, updatedByUid: 'fin', updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
const alertsDoc = (over = {}) => ({
  lowUsdCents: 5000, lowCdfCents: 90000, updatedByUid: 'dir',
  updatedByName: 'Nom', updatedAt: 1700000000000, ...over,
});
const goalDoc = (over = {}) => ({
  name: 'Émetteur', currency: 'USD', targetCents: 50000, dueMs: 19730 * DAY,
  archived: false, updatedByUid: 'fin', updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
const recurrenceDoc = (over = {}) => ({
  title: 'Loyer', kind: 'out', categoryId: 'loyerLocaux', currency: 'USD',
  amountCents: 1000, note: '', frequency: 'monthly', startMs: 19700 * DAY,
  nextIndex: 0, active: true, updatedByUid: 'fin', updatedByName: 'Nom',
  updatedAt: 1700000000000, rev: 1, ...over,
});
const receiptPath = (id) => `${WS}/receipts/${id}`;
/** Un reçu et sa fiche publique. */
const withReceiptFiche = (id, data) => ({
  [receiptPath(id)]: data, [fichePath(id)]: receiptFicheOf(data),
});
const receiptDoc = (sourceId, over) => receiptOf(payDoc(), sourceId, 'cai', over);
const CANCELLED_BY_CAI = {
  status: 'cancelled', cancelReason: 'Erreur', cancelledByUid: 'cai',
  cancelledByName: 'Nom', cancelledAtMs: 1700000000001,
  cancelledAsInterim: false,
};
const documentPath = (id) => `${WS}/documents/${id}`;
/** Un document et sa fiche publique. */
const withFiche = (id, data) => ({
  [documentPath(id)]: data, [fichePath(id)]: ficheOf(data),
});
/** Fiche seule, retirée ou visible : un retrait n'écrit pas le document. */
const HIDDEN = { withdrawn: true, withdrawAuditId: 'aOld' };
const NO_VALIDITY = ficheOf(docDoc('invoice', { validUntilMs: null }));
/** Entiers d'une fiche ; `validUntilMs` seul peut être nul. */
const FICHE_INTS = ['dateMs', 'amountCents', 'validUntilMs', 'discountCents', 'rev'];
const entry = (uid, action, targetId, bookId = 'b1') => ({
  uid, name: 'Nom', role: ROLES[uid], asInterim: false, action, bookId,
  targetId, detail: '',
});

const SEED = {
  'config/app': { workspaceId: 'wsA' },
  [WS]: { name: 'Radio', ownerId: 'dir' },
  ...Object.fromEntries(Object.entries(ROLES).map(([uid, role]) => [
    `${WS}/members/${uid}`,
    memberDoc(uid, role, uid === 'int' ? PERIOD : {}),
  ])),
  [`${WS}/invites/code1`]: inviteDoc(),
  [book('b1')]: BOOK,
  [book('b2')]: BOOK,
  [op('b1', 'opIn')]: opDoc('cai'),
  [op('b1', 'opEx')]: opDoc('cai', EXCHANGE),
  [transfer('t1')]: SEEDED_TRANSFER,
  ...withFiche('invoice', docDoc('invoice')),
  ...withFiche('quote', docDoc('quote')),
  [fichePath('hidden')]: ficheOf(docDoc('invoice'), HIDDEN),
  [fichePath('noDate')]: NO_VALIDITY,
  [fichePath('noDateHidden')]: { ...NO_VALIDITY, ...HIDDEN },
  // État impossible, pour prouver que `null` n'y passe pas (fin du fichier).
  ...Object.fromEntries(FICHE_INTS.flatMap((field) => [
    [fichePath(`null-${field}`), ficheOf(docDoc('invoice'), { [field]: null })],
    [fichePath(`nullHidden-${field}`),
      ficheOf(docDoc('invoice'), { [field]: null, ...HIDDEN })],
  ])),
  [payment('p1')]: payDoc(ACCEPTED),
  [payment('p2')]: payDoc(),
  [op('b1', 'opPaid')]: payOp('p1'),
  [debt('debt1')]: debtDoc(),
  [`${book('b1')}/budgets/2026-11-fournitures-USD`]: budgetDoc({ month: 11 }),
  [`${book('b1')}/goals/g1`]: goalDoc(),
  [`${WS}/alertSettings/b1`]: alertsDoc(),
  [`${book('b1')}/recurrences/r1`]: recurrenceDoc(),
  // `p3` a un reçu actif ; celui de `p4` a été annulé seul.
  [payment('p3')]: payDoc({ receiptId: 'p3-1' }),
  ...withReceiptFiche('p3-1', receiptDoc('p3')),
  [payment('p4')]: payDoc({ receiptId: 'p4-1' }),
  ...withReceiptFiche('p4-1', receiptDoc('p4', {
    ...CANCELLED_BY_CAI, lastAuditId: 'aOld', rev: 2,
  })),
};

// --- Étapes : une par façon d'écrire un document qui porte des nombres ------
//
// `writes` : chemin -> document entier d'après le lot. `at` reçoit l'heure du
// serveur là où il est attendu.

const moved = (id, usd, cdf = 0) => ({
  ...BOOK, balanceUsdCents: BOOK.balanceUsdCents + usd,
  balanceCdfCents: BOOK.balanceCdfCents + cdf, lastOpId: id,
});
const step2 = { updatedAt: 1700000000001, lastAuditId: 'aNew', rev: 2 };

/** Lot qui retire ou rétablit la fiche `id`, déjà dans SEED. */
const toggleOf = (id, withdrawn, uid = 'fin') => ({
  [fichePath(id)]: {
    ...SEED[fichePath(id)], withdrawn, withdrawAuditId: 'aNew',
  },
  [audit]: entry(
    uid, withdrawn ? 'verificationWithdrawn' : 'verificationRestored', id, null,
  ),
});

const STEPS = [
  ['livre : création', 'dir', {
    [book('bNew')]: { ...newBook, lastAuditId: 'aNew' },
    [audit]: entry('dir', 'bookCreated', 'bNew', 'bNew'),
  }],
  ['livre : modification', 'dir', {
    [book('b1')]: { ...BOOK, name: 'Autre', lastAuditId: 'aNew' },
    [audit]: entry('dir', 'bookUpdated', 'b1'),
  }],
  ['opération : création', 'cai', {
    [op('b1', 'opNew')]: opDoc('cai'),
    [book('b1')]: moved('opNew', 1000),
  }],
  ['change : création', 'cai', {
    [op('b1', 'opNew')]: opDoc('cai', EXCHANGE),
    [book('b1')]: moved('opNew', -1000, 28000),
  }],
  ['opération : modification', 'fin', {
    [op('b1', 'opIn')]: opDoc('cai', { amountCents: 1500, ...step2 }),
    [book('b1')]: moved('opIn', 500),
    [audit]: entry('fin', 'operationEdited', 'opIn'),
  }],
  ['opération : suppression', 'fin', {
    [op('b1', 'opIn')]: opDoc('cai', { status: 'deleted', ...step2 }),
    [book('b1')]: moved('opIn', -1000),
    [audit]: entry('fin', 'operationDeleted', 'opIn'),
  }],
  ['change : suppression', 'fin', {
    [op('b1', 'opEx')]: opDoc('cai', { ...EXCHANGE, status: 'deleted', ...step2 }),
    [book('b1')]: moved('opEx', 1000, -28000),
    [audit]: entry('fin', 'operationDeleted', 'opEx'),
  }],
  ['transfert : envoi', 'cai', {
    [transfer('t2')]: SENT,
    [op('b1', 'opNew')]: {
      ...leg('cai', 'out', 'Transfert vers Banque'), transferId: 't2',
    },
    [book('b1')]: moved('opNew', -1000),
  }],
  ['transfert : réception', 'cai', {
    [transfer('t1')]: {
      ...SEEDED_TRANSFER, status: 'received', receiveOpId: 'opNew',
      receivedByUid: 'cai', receivedByName: 'Nom', receivedAtMs: 1700000000001,
    },
    [op('b2', 'opNew')]: leg('cai', 'in', 'Transfert depuis Caisse'),
    [book('b2')]: moved('opNew', 1000),
  }],
  ['transfert : annulation', 'fin', {
    [transfer('t1')]: {
      ...SEEDED_TRANSFER, status: 'cancelled', cancelOpId: 'aNew',
      cancelledByUid: 'fin', cancelledByName: 'Nom',
      cancelledAtMs: 1700000000001,
    },
    [op('b1', 'aNew')]: leg('fin', 'in', 'Annulation du transfert vers Banque'),
    [book('b1')]: moved('aNew', 1000),
    [audit]: entry('fin', 'transferCancelled', 't1'),
  }],
  ['paiement : encaisser', 'cai', {
    [payment('pNew')]: payDoc({ opId: 'opNew' }),
    [op('b1', 'opNew')]: payOp('pNew'),
    [book('b1')]: moved('opNew', 1000),
  }],
  ['paiement : annuler', 'cai', {
    [payment('p1')]: payDoc({
      ...ACCEPTED, status: 'cancelled', cancelOpId: 'opNew',
      cancelReason: 'Erreur', cancelledByUid: 'cai', cancelledByName: 'Nom',
      cancelledAtMs: 1700000000001, cancelledAsInterim: false,
    }),
    [op('b1', 'opNew')]: payOp('p1', {
      kind: 'out', title: 'Annulation du paiement facture 1/2026',
    }),
    [book('b1')]: moved('opNew', -1000),
  }],
  ['paiement : accepter un excédent', 'fin', {
    [payment('p2')]: payDoc(ACCEPTED),
  }],
  ['paiement : relever un excédent accepté', 'fin', {
    [payment('p1')]: payDoc({ ...ACCEPTED, excessAcceptedCents: 700 }),
  }],
  ['paiement et reçu : annuler', 'cai', {
    [payment('p3')]: payDoc({
      ...CANCELLED_BY_CAI, cancelOpId: 'opNew', receiptId: 'p3-1',
    }),
    [op('b1', 'opNew')]: payOp('p3', {
      kind: 'out', title: 'Annulation du paiement facture 1/2026',
    }),
    [book('b1')]: moved('opNew', -1000),
    ...withReceiptFiche('p3-1', receiptDoc('p3', { ...CANCELLED_BY_CAI, rev: 2 })),
  }],
  ['reçu : émettre pour un paiement', 'cai', {
    ...withReceiptFiche('p2-1', receiptDoc('p2')),
    [payment('p2')]: payDoc({ receiptId: 'p2-1' }),
  }],
  ['reçu : relier un paiement à l\'excédent accepté', 'cai', {
    ...withReceiptFiche('p1-1', receiptDoc('p1')),
    [payment('p1')]: payDoc({ ...ACCEPTED, receiptId: 'p1-1' }),
  }],
  ['reçu : émettre après une annulation', 'cai', {
    ...withReceiptFiche('p4-2', receiptDoc('p4', { issue: 2 })),
    [payment('p4')]: payDoc({ receiptId: 'p4-2' }),
    [fichePath('p4-1')]: {
      ...SEED[fichePath('p4-1')], status: 'replaced', replacedBy: 'p4-2',
    },
  }],
  ['reçu : émettre pour une entrée', 'cai', withReceiptFiche(
    'opIn-1', receiptOf(opDoc('cai'), 'opIn', 'cai', { entry: true }),
  )],
  ['reçu : annuler seul', 'dir', {
    ...withReceiptFiche('p3-1', receiptDoc('p3', {
      ...CANCELLED_BY_CAI, cancelledByUid: 'dir', lastAuditId: 'aNew', rev: 2,
    })),
    [audit]: entry('dir', 'receiptCancelled', 'p3-1'),
  }],
  ['reçu : corriger le numéro', 'fin', {
    ...withReceiptFiche('p3-1', receiptDoc('p3', {
      number: '0152', lastAuditId: 'aNew', rev: 2,
    })),
    [audit]: entry('fin', 'receiptRenumbered', 'p3-1'),
  }],
  ['fiche de reçu : retrait', 'fin', toggleOf('p3-1', true)],
  ['dette : création', 'fin', { [debt('dNew')]: debtDoc() }],
  ['dette : correction', 'fin', {
    [debt('debt1')]: debtDoc({ party: 'Autre', lastAuditId: 'aNew', rev: 2 }),
    [audit]: entry('fin', 'debtEdited', 'debt1'),
  }],
  ['dette : annulation', 'fin', {
    [debt('debt1')]: debtDoc({
      status: 'cancelled', lastAuditId: 'aNew', rev: 2,
    }),
    [audit]: entry('fin', 'debtCancelled', 'debt1'),
  }],
  ['dette : classement', 'fin', {
    [debt('debt1')]: debtDoc({ status: 'closed', rev: 2 }),
  }],
  ['dette : remboursement', 'cai', {
    [op('b1', 'opNew')]: opDoc('cai'),
    [book('b1')]: moved('opNew', 1000),
    [`${book('b1')}/debtPayments/opNew`]: {
      debtId: 'debt1', createdByUid: 'cai', createdAt: 1700000000000,
    },
  }],
  ['budget : création', 'fin', {
    [`${book('b1')}/budgets/2026-12-fournitures-USD`]: budgetDoc(),
  }],
  ['budget : correction', 'fin', {
    [`${book('b1')}/budgets/2026-11-fournitures-USD`]:
      budgetDoc({ month: 11, amountCents: 5 }),
  }],
  ['objectif : création', 'fin', { [`${book('b1')}/goals/gNew`]: goalDoc() }],
  ['objectif : correction', 'fin', {
    [`${book('b1')}/goals/g1`]: goalDoc({ targetCents: 5 }),
  }],
  ['objectif : apport', 'fin', {
    [`${book('b1')}/goalMoves/mNew`]: {
      goalId: 'g1', amountCents: 5000, byUid: 'fin', byName: 'Nom',
      at: 1700000000000,
    },
  }],
  ['seuils : création', 'dir', { [`${WS}/alertSettings/b2`]: alertsDoc() }],
  ['seuils : correction', 'dir', {
    [`${WS}/alertSettings/b1`]: alertsDoc({ lowUsdCents: 5 }),
  }],
  ['récurrence : création', 'fin', {
    [`${book('b1')}/recurrences/rNew`]: recurrenceDoc(),
  }],
  ['récurrence : échéance validée', 'fin', {
    [op('b1', 'rec_r1_0')]: opDoc('fin', { kind: 'out' }),
    [book('b1')]: moved('rec_r1_0', -1000),
    [`${book('b1')}/recurrences/r1`]: recurrenceDoc({ nextIndex: 1, rev: 2 }),
  }],
  ['taux : ajout', 'fin', {
    [`${WS}/rates/r1`]: {
      rateX100: 284550, setByUid: 'fin', setByName: 'Nom', note: '',
      lastAuditId: 'aNew',
    },
    [audit]: entry('fin', 'rateSet', 'r1', null),
  }],
  ['invitation : création', 'dir', {
    [`${WS}/invites/code2`]: inviteDoc(),
  }],
  ['invitation : modification', 'dir', {
    [`${WS}/invites/code1`]: inviteDoc({ bookIds: ['b2'] }),
  }],
  ['adhésion', 'neuf', {
    [`${WS}/invites/code1`]: inviteDoc({ status: 'used', claimedByUid: 'neuf' }),
    [`${WS}/members/neuf`]: memberDoc('neuf', 'caissierInterim', {
      ...PERIOD, bookIds: ['b1'], inviteCode: 'code1',
    }),
  }],
  ['membre : change son nom', 'int', {
    [`${WS}/members/int`]: memberDoc('int', 'caissierInterim', {
      ...PERIOD, displayName: 'Autre',
    }),
  }],
  ['membre : modifié par le Directeur', 'dir', {
    [`${WS}/members/int`]: memberDoc('int', 'caissierInterim', {
      ...PERIOD, bookIds: ['b2'],
    }),
  }],
  ...['invoice', 'quote'].flatMap((type) => [
    [`document : création (${type})`, 'fin', {
      ...withFiche('dNew', docDoc(type, { lastAuditId: 'aNew' })),
      [audit]: entry('fin', 'documentCreated', 'dNew', null),
    }],
    [`document : modification (${type})`, 'fin', {
      ...withFiche(type, docDoc(type, { subject: 'Corrigé', ...step2 })),
      [audit]: entry('fin', 'documentEdited', type, null),
    }],
    [`document : annulation (${type})`, 'fin', {
      ...withFiche(type, docDoc(type, { status: 'cancelled', ...step2 })),
      [audit]: entry('fin', 'documentCancelled', type, null),
    }],
  ]),
  ['fiche : retrait', 'fin', toggleOf('invoice', true)],
  ['fiche : rétablissement', 'dir', toggleOf('hidden', false, 'dir')],
  ['fiche sans validité : retrait', 'dir', toggleOf('noDate', true, 'dir')],
  ['fiche sans validité : rétablissement', 'fin', toggleOf('noDateHidden', false)],
  ['article', 'fin', {
    [`${WS}/articles/a1`]: {
      designation: 'Spot', unit: '', unitPriceCents: 10000, currency: 'USD',
    },
  }],
  ['numérotation', 'fin', {
    [`${WS}/numbering/invoice`]: {
      lastNumber: '1/2026', setByUid: 'fin', setAt: 1700000000000,
    },
  }],
];

// --- API REST ---------------------------------------------------------------

const ROOT = `projects/${PROJECT_ID}/databases/(default)/documents`;

const valueOf = (v) => {
  if (v === null) return { nullValue: null };
  if (typeof v === 'string') return { stringValue: v };
  if (typeof v === 'boolean') return { booleanValue: v };
  if (typeof v === 'number') return { integerValue: String(v) };
  if (Array.isArray(v)) return { arrayValue: { values: v.map(valueOf) } };
  if ('double' in v) return { doubleValue: v.double };
  return {
    mapValue: {
      fields: Object.fromEntries(
        Object.entries(v).map(([k, inner]) => [k, valueOf(inner)]),
      ),
    },
  };
};

/** Jeton non signé, accepté par l'émulateur, avec les règles appliquées. */
function token(uid) {
  const part = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const claims = { user_id: uid, sub: uid, email: `${uid}@radio.cd` };
  return `${part({ alg: 'none', typ: 'JWT' })}.${part(claims)}.`;
}

async function commit(uid, docs) {
  const writes = Object.entries(docs).map(([name, data]) => ({
    update: {
      name: `${ROOT}/${name}`,
      fields: Object.fromEntries(
        Object.entries(data).map(([k, v]) => [k, valueOf(v)]),
      ),
    },
    currentDocument: { exists: name in SEED },
    ...(/\/(audit|rates)\//.test(name) && {
      updateTransforms: [{ fieldPath: 'at', setToServerValue: 'REQUEST_TIME' }],
    }),
    ...(/\/(payments|receipts)\//.test(name) && data.status === 'cancelled' && {
      updateTransforms: [{
        fieldPath: 'cancelStampedAt', setToServerValue: 'REQUEST_TIME',
      }],
    }),
  }));
  const res = await fetch(
    `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/${ROOT}:commit`,
    {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${token(uid)}`,
      },
      body: JSON.stringify({ writes }),
    },
  );
  return res.status;
}

// --- Tests ------------------------------------------------------------------

let testEnv;
before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: {
      rules: readFileSync(
        path.join(__dirname, '..', '..', 'firestore.rules'),
        'utf8',
      ),
    },
  });
});

after(async () => {
  if (testEnv) await testEnv.cleanup();
});

beforeEach(async () => {
  await testEnv.clearFirestore();
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    for (const [name, data] of Object.entries(SEED)) {
      await db.doc(name).set(data);
    }
  });
});

for (const [step, uid, docs] of STEPS) {
  describe(`Entiers : ${step}`, () => {
    it('contrôle : le lot en entiers est accepté', async () => {
      assert.equal(await commit(uid, docs), 200);
    });

    for (const [name, data] of Object.entries(docs)) {
      const kind = name.split('/').at(-2);
      for (const [field, value] of Object.entries(data)) {
        if (typeof value !== 'number') continue;
        it(`refusé : ${kind}.${field} à virgule`, async () => {
          const forged = { ...data, [field]: { double: value } };
          assert.equal(await commit(uid, { ...docs, [name]: forged }), 403);
        });
      }
    }
  });
}

describe('Fiche : `null` déjà stocké à la place d\'un entier', () => {
  for (const field of FICHE_INTS) {
    const status = field === 'validUntilMs' ? 200 : 403;
    const verdict = status === 200 ? 'permis' : 'refusé';
    it(`${verdict} : retrait puis rétablissement, ${field}`, async () => {
      assert.equal(
        await commit('fin', toggleOf(`null-${field}`, true)), status,
      );
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(audit).delete());
      assert.equal(
        await commit('fin', toggleOf(`nullHidden-${field}`, false)), status,
      );
    });
  }
});
