// Tests des règles des paiements et de leur écriture de caisse
// (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'un lot complet et bien
// formé, accepté tel quel (premier test de chaque groupe), dont une seule chose
// change : un refus ne peut donc pas venir d'un document mal formé. Les nombres
// à virgule sont testés dans doubles.test.js.

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it, before, after, beforeEach } = require('node:test');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app').default;
require('firebase/compat/firestore');
const { fichePath, receiptOf, receiptFicheOf } = require('./fiches.js');
const { INTERIM_CASES, interimCase } = require('./interim_cases.js');

const { FieldValue, Timestamp } = firebase.firestore;
const HOUR = 60 * 60 * 1000;
const DAY_MS = 1700006400000;
const MAX = 100000000000;
const WS = 'workspaces/wsA';
const bookPath = (b) => `${WS}/books/${b}`;
const opPath = (b, id) => `${bookPath(b)}/operations/${id}`;
const payPath = (id) => `${WS}/payments/${id}`;
const docPath = (id) => `${WS}/documents/${id}`;
const memberPath = (uid) => `${WS}/members/${uid}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1', 'bArch'] },
  finNo: { role: 'chargeFinances' },
  cai: { role: 'caissier', bookIds: ['b1', 'bArch'] },
  caiNo: { role: 'caissier', bookIds: ['b2'] },
  caiNone: { role: 'caissier' },
  intNone: { role: 'caissierInterim', from: -HOUR, until: HOUR },
  rev: { role: 'caissier', status: 'revoked', bookIds: ['b1'] },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1'] },
  int: { role: 'caissierInterim', bookIds: ['b1'], from: -HOUR, until: HOUR },
  intPast: {
    role: 'caissierInterim', bookIds: ['b1'], from: -2 * HOUR, until: -1000,
  },
};
const isInterim = (uid) => MEMBERS[uid]?.role === 'caissierInterim';
/** Heure de saisie : un intérimaire saisit dans sa période, donc maintenant. */
const writtenAt = (uid, at = 1700000000000) =>
  isInterim(uid) ? Date.now() : at;

let testEnv;
/** Un seul Firestore par personne : un lot n'accepte que ses références. */
const clients = new Map();
function as(uid) {
  if (!clients.has(uid)) {
    const email = `${uid}@radio.cd`;
    clients.set(uid, testEnv.authenticatedContext(uid, { email }).firestore());
  }
  return clients.get(uid);
}
const anon = () => testEnv.unauthenticatedContext().firestore();
const admin = (action) =>
  testEnv.withSecurityRulesDisabled((ctx) => action(ctx.firestore()));

// --- Documents, comme les écrit l'application -------------------------------

const member = ({ role, status = 'active', bookIds = [], from, until }) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role, status,
  interimFrom: from === undefined ? null : Date.now() + from,
  interimUntil: until === undefined ? null : Date.now() + until,
  bookIds,
});

const book = (over = {}) => ({
  name: 'Caisse', type: 'caisseEspeces', color: 1, archived: false,
  openingUsdCents: 10000, openingCdfCents: 20000,
  balanceUsdCents: 10000, balanceCdfCents: 20000,
  createdAt: 1700000000000, lastAuditId: 'aOld', lastOpId: 'opOther', ...over,
});

/** Facture de 5,00 $. */
const invoice = (over = {}) => ({
  type: 'invoice', number: '145/2026', dateMs: DAY_MS, currency: 'USD',
  clientId: 'c1', clientName: 'Client',
  lines: [{
    qtyHundredths: 100, unit: '', designation: 'Spot', unitPriceCents: 500,
  }],
  sections: [], title: '', subject: '', intro: '', validUntilMs: null,
  dueMs: null, discountCents: 0, showWords: true, footnote: '',
  sourceDocId: null, status: 'pending', totalCents: 500, createdByUid: 'fin',
  createdByName: 'Nom', createdAsInterim: false, createdAt: 1700000000000,
  updatedAt: null, lastAuditId: 'aOld', rev: 1, ...over,
});

/** Payment.toMap() : les 31 clés, paiement actif de 5,00 $ en espèces. */
const payment = (uid, over = {}) => ({
  docId: 'dInv', docNumber: '145/2026', clientId: 'c1', payer: 'Jean',
  bookId: 'b1', method: 'cash', currency: 'USD', amountCents: 500,
  creditCurrency: 'USD', creditCents: 500, rateX100: 284550, dateMs: DAY_MS,
  note: 'Solde', opId: 'opNew', createdByUid: uid, createdByName: 'Nom',
  createdAsInterim: isInterim(uid), createdAt: writtenAt(uid),
  status: 'active',
  cancelOpId: null, cancelReason: null, cancelledByUid: null,
  cancelledByName: null, cancelledAtMs: null, cancelledAsInterim: null,
  cancelStampedAt: null,
  excessAcceptedCents: null, excessAcceptedByUid: null,
  excessAcceptedByName: null, excessAcceptedAtMs: null, receiptId: null, ...over,
});

const operation = (uid, over = {}) => ({
  kind: 'in', title: 'Vente', currency: 'USD', amountCents: 500,
  rateX100: 284550, date: DAY_MS, categoryId: 'ventesRecettes', note: 'Solde',
  status: 'active', createdByUid: uid, createdByName: 'Nom',
  createdAt: writtenAt(uid), createdAsInterim: isInterim(uid),
  updatedAt: null, lastAuditId: null, hasAttachment: false, rev: 1,
  transferId: null, paymentId: null, toCurrency: null, toAmountCents: null,
  ...over,
});

/** Mouvement exact d'un livre pour l'opération `op`. */
function moveOf(op, id) {
  const cents = op.kind === 'in' ? op.amountCents : -op.amountCents;
  const key = op.currency === 'CDF' ? 'balanceCdfCents' : 'balanceUsdCents';
  return { lastOpId: id, [key]: FieldValue.increment(cents) };
}

/** Paiements de départ. */
const PAYMENTS = {
  // Encaissé par le Chargé ; le Caissier peut l'annuler.
  pAct: payment('fin', { opId: 'opAct' }),
  pMine: payment('cai', { opId: 'opMine' }),
  // Excédent de 5,00 $ déjà accepté.
  pExc: payment('fin', {
    opId: 'opExc', excessAcceptedCents: 500, excessAcceptedByUid: 'dir',
    excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000001,
  }),
  pGone: payment('fin', {
    opId: 'opGone', status: 'cancelled', cancelOpId: 'opBack',
    cancelReason: 'Erreur', cancelledByUid: 'fin', cancelledByName: 'Nom',
    cancelledAtMs: 1700000000001, cancelledAsInterim: false,
    cancelStampedAt: Timestamp.fromMillis(1700000000001),
  }),
  pArch: payment('fin', { opId: 'opArch', bookId: 'bArch' }),
  // Payé en francs : 14 000,00 FC pour 4,92 $.
  pCdf: payment('fin', {
    opId: 'opCdf', currency: 'CDF', amountCents: 1400000, creditCents: 492,
  }),
};

const collectOp = (uid, p, pid, over = {}) => operation(uid, {
  title: `Paiement facture ${p.docNumber}`, currency: p.currency,
  amountCents: p.amountCents, rateX100: p.rateX100, date: p.dateMs,
  note: p.note, createdAt: p.createdAt, paymentId: pid, ...over,
});
const refundOp = (uid, p, pid, over = {}) => operation(uid, {
  kind: 'out', title: `Annulation du paiement facture ${p.docNumber}`,
  currency: p.currency, amountCents: p.amountCents, rateX100: p.rateX100,
  note: p.note, paymentId: pid, ...over,
});

// --- Lots -------------------------------------------------------------------
//
// `p` modifie le paiement et `op` l'opération, qui suit par défaut le paiement
// modifié ; `null` en omet un. `b` est le livre de l'opération, `move` remplace
// le mouvement du livre (`null` l'omet), `without` retire une clé du paiement.

function addOp(db, batch, { b, id, op, base, move }) {
  let data = base;
  if (op !== null) {
    data = { ...base, ...op };
    batch.set(db.doc(opPath(b, id)), data);
  }
  if (move === undefined) move = op === null ? null : moveOf(data, id);
  if (move) batch.update(db.doc(bookPath(b)), move);
}

function collectBatch(uid, options = {}) {
  const { p = {}, op = {}, pid = 'pNew', id = 'opNew', move, without } = options;
  const doc = payment(uid, { opId: id, ...p });
  const { b = doc.bookId } = options;
  const db = as(uid);
  const batch = db.batch();
  if (p !== null) {
    const written = { ...doc };
    delete written[without];
    batch.set(db.doc(payPath(pid)), written);
  }
  addOp(db, batch, { b, id, op, move, base: collectOp(uid, doc, pid) });
  return batch;
}
const collect = (uid, options) => collectBatch(uid, options).commit();

function cancelBatch(uid, options = {}) {
  const { p = {}, op = {}, pid = 'pAct', id = 'opNew', move } = options;
  const old = PAYMENTS[pid] ?? payment('fin');
  const { b = old.bookId } = options;
  const at = writtenAt(uid, 1700000000002);
  const db = as(uid);
  const batch = db.batch();
  if (p !== null) {
    batch.update(db.doc(payPath(pid)), {
      status: 'cancelled', cancelOpId: id, cancelReason: 'Erreur de saisie',
      cancelledByUid: uid, cancelledByName: 'Nom', cancelledAtMs: at,
      cancelledAsInterim: isInterim(uid),
      cancelStampedAt: FieldValue.serverTimestamp(), ...p,
    });
  }
  addOp(db, batch, {
    b, id, op, move, base: refundOp(uid, old, pid, { createdAt: at }),
  });
  return batch;
}
const cancel = (uid, options) => cancelBatch(uid, options).commit();

const accept = (uid, cents, { pid = 'pAct', ...over } = {}) =>
  as(uid).doc(payPath(pid)).update({
    excessAcceptedCents: cents, excessAcceptedByUid: uid,
    excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000003, ...over,
  });

// --- États ------------------------------------------------------------------

async function read(docPath) {
  let data;
  await admin(async (db) => {
    data = (await db.doc(docPath).get()).data();
  });
  return data;
}
async function balances(b = 'b1') {
  const data = await read(bookPath(b));
  return [data.balanceUsdCents, data.balanceCdfCents];
}
const START = [10000, 20000];

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'demo-livre-de-caisse',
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
  await admin(async (db) => {
    const seed = db.batch();
    seed.set(db.doc('config/app'), { workspaceId: 'wsA' });
    seed.set(db.doc(WS), { name: 'Radio', ownerId: 'dir' });
    for (const [uid, m] of Object.entries(MEMBERS)) {
      seed.set(db.doc(memberPath(uid)), member(m));
    }
    for (const b of ['b1', 'b2', 'bArch']) {
      seed.set(db.doc(bookPath(b)), book({ archived: b === 'bArch' }));
    }
    for (const [id, over] of Object.entries({
      dInv: {},
      dCan: { status: 'cancelled', rev: 2 },
      dPro: { type: 'proforma', status: 'accepted' },
      dQuo: { type: 'quote', status: 'accepted' },
      dCdf: { currency: 'CDF' },
      dFree: { clientId: null },
    })) {
      seed.set(db.doc(docPath(id)), invoice(over));
    }
    for (const [id, p] of Object.entries(PAYMENTS)) {
      seed.set(db.doc(payPath(id)), p);
      seed.set(db.doc(opPath(p.bookId, p.opId)), collectOp('fin', p, id));
    }
    seed.set(db.doc(opPath('b1', 'opBack')), refundOp('fin', PAYMENTS.pGone, 'pGone'));
    seed.set(db.doc(opPath('b1', 'opPlain')), operation('cai'));
    await seed.commit();
  });
});

// --- Tests ------------------------------------------------------------------

describe('Paiements : encaisser', () => {
  it('cas de base : le livre monte, la facture ne change pas', async () => {
    const before = await read(docPath('dInv'));
    await assertSucceeds(collect('cai'));
    assert.deepEqual(await balances(), [10500, 20000]);
    assert.deepEqual(await read(docPath('dInv')), before);
    assert.equal(Object.keys(await read(payPath('pNew'))).length, 31);
  });

  it('Directeur, Chargé, Caissier et intérimaire en période : oui', async () => {
    for (const uid of ['dir', 'fin', 'cai', 'int']) {
      await assertSucceeds(collect(uid, { pid: `p-${uid}`, id: `op-${uid}` }));
    }
    assert.deepEqual(await balances(), [12000, 20000]);
  });

  it('plus que la facture, puis encore une fois : payé en trop, gardé', async () => {
    await assertSucceeds(collect('cai', {
      p: { amountCents: 900, creditCents: 900 },
    }));
    await assertSucceeds(collect('fin', { pid: 'pNew2', id: 'opNew2' }));
    assert.deepEqual(await balances(), [11400, 20000]);
  });

  it('14 000,00 FC imputés 4,92 $ : seul le solde en francs bouge', async () => {
    await assertSucceeds(collect('cai', {
      p: { currency: 'CDF', amountCents: 1400000, creditCents: 492 },
    }));
    assert.deepEqual(await balances(), [10000, 1420000]);
  });

  it('facture en francs payée en dollars, facture sans client', async () => {
    await assertSucceeds(collect('cai', {
      p: { docId: 'dCdf', creditCurrency: 'CDF', creditCents: 1422750 },
    }));
    await assertSucceeds(collect('cai', {
      p: { docId: 'dFree', clientId: null }, pid: 'pNew2', id: 'opNew2',
    }));
  });

  it('valeurs aux bornes, et les cinq modes de paiement', async () => {
    for (const [i, p] of [
      { payer: '', note: '' },
      { payer: 'x'.repeat(120), note: 'x'.repeat(500) },
      { amountCents: 1, creditCents: 1, rateX100: 1 },
      { amountCents: MAX, creditCents: MAX, rateX100: 10000000 },
      { method: 'transfer' }, { method: 'mobileMoney' }, { method: 'cheque' },
      { method: 'other' },
    ].entries()) {
      await assertSucceeds(collect('cai', { p, pid: `p${i}`, id: `op${i}` }));
    }
  });

  for (const uid of ['caiNo', 'finNo', 'rev', 'revFin', 'intPast', 'inconnu']) {
    it(`refusé pour ${uid}`, async () => {
      await assertFails(collect(uid));
      assert.deepEqual(await balances(), START);
    });
  }

  it('refusé sans connexion', () =>
    assertFails(anon().doc(payPath('pNew')).set(payment('cai'))));

  it('refusé dans un livre archivé ou absent', async () => {
    for (const uid of ['dir', 'cai', 'fin']) {
      await assertFails(collect(uid, { p: { bookId: 'bArch' } }));
    }
    await assertFails(collect('dir', { p: { bookId: 'bAbsent' } }));
  });

  it('refusé : facture absente, annulée, pro forma, devis', async () => {
    for (const docId of ['dAbsent', 'dCan', 'dPro', 'dQuo']) {
      for (const uid of ['cai', 'dir']) {
        await assertFails(collect(uid, { p: { docId } }));
      }
    }
  });

  /** Seul le paiement change ; l'opération le suit quand elle le reprend. */
  const REFUSED = {
    'imputé dans une autre devise que la facture': {
      creditCurrency: 'CDF', creditCents: 1422750,
    },
    'facture en francs imputée en dollars': { docId: 'dCdf' },
    'même devise, imputation plus grande': { creditCents: 501 },
    'même devise, imputation plus petite': { creditCents: 499 },
    'montant à 0': { amountCents: 0, creditCents: 0 },
    'montant à 0, autre devise': {
      currency: 'CDF', amountCents: 0, creditCents: 492,
    },
    'montant négatif': { amountCents: -500, creditCents: -500 },
    'montant au-dessus du plafond': {
      amountCents: MAX + 1, creditCents: MAX + 1,
    },
    'imputation à 0': { currency: 'CDF', amountCents: 1, creditCents: 0 },
    'imputation négative': {
      currency: 'CDF', amountCents: 1400000, creditCents: -492,
    },
    'imputation au-dessus du plafond': {
      currency: 'CDF', amountCents: 1400000, creditCents: MAX + 1,
    },
    'imputation non entière': {
      currency: 'CDF', amountCents: 1400000, creditCents: 492.5,
    },
    'montant non entier': { amountCents: 500.5, creditCents: 500.5 },
    'montant en texte': { amountCents: '500', creditCents: '500' },
    'taux à 0': { rateX100: 0 },
    'taux au-dessus du plafond': { rateX100: 10000001 },
    'taux non entier': { rateX100: 284550.5 },
    'taux absent': { rateX100: null },
    'devise inconnue': { currency: 'EUR' },
    'devise d\'imputation inconnue': { creditCurrency: 'EUR' },
    'date hors de minuit UTC': { dateMs: DAY_MS + 1 },
    'date à 0': { dateMs: 0 },
    'date en texte': { dateMs: '1700006400000' },
    'payeur de 121 caractères': { payer: 'x'.repeat(121) },
    'payeur nul': { payer: null },
    'note de 501 caractères': { note: 'x'.repeat(501) },
    'note nulle': { note: null },
    'mode inconnu': { method: 'especes' },
    'mode nul': { method: null },
    'autre numéro de facture': { docNumber: '146/2026' },
    'autre client': { clientId: 'c2' },
    'client retiré': { clientId: null },
    'client ajouté à une facture sans client': { docId: 'dFree' },
    'identifiant de facture qui change le chemin': { docId: 'dInv/x/y' },
    'identifiant de facture nul': { docId: null },
    'encaissé au nom d\'un autre': { createdByUid: 'fin' },
    'nom d\'un autre': { createdByName: 'Autre' },
    'intérim inventé': { createdAsInterim: true },
    'déjà annulé': {
      status: 'cancelled', cancelOpId: 'opBack2', cancelReason: 'Erreur',
      cancelledByUid: 'cai', cancelledByName: 'Nom',
      cancelledAtMs: 1700000000001, cancelledAsInterim: false,
      cancelStampedAt: FieldValue.serverTimestamp(),
    },
    'statut « cancelled » seul': { status: 'cancelled' },
    'statut inconnu': { status: 'paid' },
    'contre-écriture renseignée': { cancelOpId: 'opX' },
    'motif renseigné': { cancelReason: 'Erreur' },
    'annulé par renseigné': { cancelledByUid: 'cai' },
    'nom d\'annulation renseigné': { cancelledByName: 'Nom' },
    'heure d\'annulation renseignée': { cancelledAtMs: 1700000000001 },
    'intérim d\'annulation renseigné': { cancelledAsInterim: false },
    'horodatage d\'annulation du serveur': {
      cancelStampedAt: FieldValue.serverTimestamp(),
    },
    'horodatage d\'annulation choisi': {
      cancelStampedAt: Timestamp.fromMillis(1700000000001),
    },
    'accord : montant renseigné': { excessAcceptedCents: 500 },
    'accord : auteur renseigné': { excessAcceptedByUid: 'cai' },
    'accord : nom renseigné': { excessAcceptedByName: 'Nom' },
    'accord : heure renseignée': { excessAcceptedAtMs: 1700000000001 },
    'accord complet': {
      excessAcceptedCents: 500, excessAcceptedByUid: 'cai',
      excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000001,
    },
    'reçu déjà nommé': { receiptId: 'pNew-1' },
    'clé en plus': { extra: 1 },
  };
  for (const [name, p] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, async () => {
      await assertFails(collect('cai', { p }));
      assert.deepEqual(await balances(), START);
    });
  }

  // L'opération garde une heure valide : c'est donc bien celle du paiement
  // qui est refusée.
  for (const [name, createdAt] of Object.entries({
    'à 0': 0,
    'nulle': null,
    'en texte': '1700000000000',
    'après 2099': 4102444800000,
    'dans deux jours': Date.now() + 48 * HOUR,
  })) {
    it(`refusé : heure de saisie ${name}`, async () => {
      const op = { createdAt: 1700000000000 };
      await assertFails(collect('cai', { p: { createdAt }, op }));
      assert.deepEqual(await balances(), START);
    });
  }

  it('appareil en avance de douze heures : accepté', () =>
    assertSucceeds(collect('cai', {
      p: { createdAt: Date.now() + 12 * HOUR },
    })));

  it('refusé au Directeur aussi : accord déjà donné à la création', () =>
    assertFails(collect('dir', { p: {
      excessAcceptedCents: 500, excessAcceptedByUid: 'dir',
      excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000001,
    } })));

  for (const without of Object.keys(payment('cai'))) {
    it(`refusé : clé ${without} absente`, () =>
      assertFails(collect('cai', { without })));
  }

  it('refusé : intérim caché', async () => {
    await assertFails(collect('int', {
      p: { createdAsInterim: false }, op: { createdAsInterim: true },
    }));
    await assertFails(collect('int', { op: { createdAsInterim: false } }));
  });

  it('un nom changé depuis : refusé, puis accepté avec le nouveau', async () => {
    await admin((db) =>
      db.doc(memberPath('cai')).update({ displayName: 'Jean' }));
    await assertFails(collect('cai', { op: { createdByName: 'Jean' } }));
    await assertSucceeds(collect('cai', {
      p: { createdByName: 'Jean' }, op: { createdByName: 'Jean' },
    }));
  });

  it('identifiant de paiement hors format : refusé même s\'il concorde', async () => {
    for (const pid of ['x'.repeat(129), 'a b', 'é']) {
      await assertFails(collect('cai', { pid }));
    }
  });
});

describe('Paiements : rien à moitié', () => {
  it('paiement sans opération, ou qui nomme une opération déjà là', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(collect(uid, { op: null }));
      await assertFails(as(uid).doc(payPath('pNew')).set(payment(uid)));
      for (const opId of ['opPlain', 'opAct', 'opAbsent', null, 'a/b/c']) {
        await assertFails(collect(uid, { op: null, p: { opId } }));
        await assertFails(collect(uid, { p: { opId } }));
      }
    }
    assert.deepEqual(await balances(), START);
  });

  it('opération avec paymentId, sans paiement', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(collect(uid, { p: null }));
      // Paiement déjà là, actif ou annulé.
      for (const pid of Object.keys(PAYMENTS)) {
        await assertFails(collect(uid, { p: null, pid }));
        await assertFails(cancel(uid, { p: null, pid }));
      }
    }
    assert.deepEqual(await balances(), START);
  });

  it('opération qui diffère du paiement', async () => {
    for (const op of [
      { amountCents: 499 }, { amountCents: 50000 }, { currency: 'CDF' },
      { rateX100: 284551 }, { note: 'Autre' }, { note: '' }, { title: 'Vente' },
      { title: 'Paiement facture 146/2026' },
      { title: 'Annulation du paiement facture 145/2026' }, { kind: 'out' },
      { categoryId: 'autre' }, { categoryId: 'prestations' },
      { date: DAY_MS + 86400000 }, { hasAttachment: true },
      { paymentId: null }, { paymentId: 'pAct' }, { paymentId: 'pAutre' },
      { paymentId: '' }, { paymentId: 1 }, { paymentId: 'pNew/a/b' },
      { paymentId: 'x'.repeat(129) },
      { transferId: 'pNew' }, { transferId: 'pNew', paymentId: null },
      { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 5 },
      { status: 'deleted' }, { rev: 2 }, { createdByUid: 'fin' },
    ]) {
      for (const uid of ['cai', 'dir']) {
        await assertFails(collect(uid, { op }));
      }
    }
  });

  it('opération dans un autre livre que le paiement', async () => {
    await assertFails(collect('dir', { b: 'b2' }));
    await assertFails(collect('caiNo', { b: 'b2' }));
  });

  it('solde non bougé, ou d\'un autre montant', async () => {
    for (const move of [
      null, { lastOpId: 'opNew' },
      { lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(499) },
      { lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(-500) },
      { lastOpId: 'opNew', balanceCdfCents: FieldValue.increment(500) },
      { balanceUsdCents: FieldValue.increment(500) },
    ]) {
      await assertFails(collect('cai', { move }));
      await assertFails(collect('dir', { move }));
    }
  });

  it('deux paiements pour une opération', async () => {
    const batch = collectBatch('dir');
    batch.set(as('dir').doc(payPath('pNew2')), payment('dir'));
    await assertFails(batch.commit());
  });

  it('deux opérations pour un paiement', async () => {
    for (const [b, id] of [['b2', 'opNew'], ['b2', 'opNew2']]) {
      const batch = collectBatch('dir');
      const extra = collectOp('dir', payment('dir'), 'pNew');
      batch.set(as('dir').doc(opPath(b, id)), extra);
      batch.update(as('dir').doc(bookPath(b)), moveOf(extra, id));
      await assertFails(batch.commit());
    }
    assert.deepEqual(await balances('b2'), START);
  });

  it('un paiement existant n\'est ni réécrit ni réemployé', async () => {
    for (const pid of ['pAct', 'pExc', 'pGone']) {
      for (const uid of ['fin', 'dir']) {
        await assertFails(collect(uid, { pid }));
      }
    }
  });

  it('encaisser et annuler dans un seul lot', async () => {
    const batch = collectBatch('dir');
    const back = refundOp('dir', payment('dir'), 'pNew');
    batch.update(as('dir').doc(payPath('pNew')), {
      status: 'cancelled', cancelOpId: 'opNew2', cancelReason: 'Erreur',
      cancelledByUid: 'dir', cancelledByName: 'Nom',
      cancelledAtMs: 1700000000002, cancelledAsInterim: false,
      cancelStampedAt: FieldValue.serverTimestamp(),
    });
    batch.set(as('dir').doc(opPath('b2', 'opNew2')), back);
    batch.update(as('dir').doc(bookPath('b2')), moveOf(back, 'opNew2'));
    await assertFails(batch.commit());
  });

  it('accepter un excédent ne couvre pas une nouvelle opération', async () => {
    const batch = collectBatch('dir', { p: null, pid: 'pAct', id: 'opAct2' });
    batch.update(as('dir').doc(payPath('pAct')), {
      excessAcceptedCents: 500, excessAcceptedByUid: 'dir',
      excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000003,
    });
    await assertFails(batch.commit());
  });

  // Les opérations liées ne s'effacent jamais. Même si l'une manquait, un
  // paiement déjà écrit n'en couvre pas une nouvelle au même identifiant.
  it('opération disparue : un ancien paiement ne la recrée pas', async () => {
    await admin(async (db) => {
      await db.doc(opPath('b1', 'opAct')).delete();
      await db.doc(opPath('b1', 'opBack')).delete();
    });
    await assertFails(
      collect('dir', { p: null, pid: 'pAct', id: 'opAct' }),
    );
    await assertFails(cancel('dir', { p: null, pid: 'pGone', id: 'opBack' }));
    assert.deepEqual(await balances(), START);
  });

  it('une saisie ordinaire, sans lien, passe toujours', () =>
    assertSucceeds(collect('cai', {
      p: null, op: { paymentId: null, title: 'Vente' },
    })));
});

describe('Paiements : annuler', () => {
  it('cas de base : l\'argent ressort, les deux lignes restent', async () => {
    await assertSucceeds(cancel('cai'));
    assert.deepEqual(await balances(), [9500, 20000]);
    const p = await read(payPath('pAct'));
    assert.equal(p.status, 'cancelled');
    assert.equal(p.amountCents, 500);
    assert.notEqual(p.cancelOpId, p.opId);
    assert.equal((await read(opPath('b1', 'opAct'))).status, 'active');
  });

  for (const uid of ['dir', 'fin', 'cai', 'int']) {
    it(`${uid} : le paiement d'un autre et le sien`, async () => {
      await assertSucceeds(cancel(uid, { pid: 'pAct', id: 'opA' }));
      await assertSucceeds(cancel(uid, { pid: 'pMine', id: 'opB' }));
    });
  }

  it('un paiement en francs, et un paiement à l\'excédent accepté', async () => {
    await assertSucceeds(cancel('cai', { pid: 'pCdf', id: 'opA' }));
    await assertSucceeds(cancel('cai', { pid: 'pExc', id: 'opB' }));
    assert.deepEqual(await balances(), [9500, 20000 - 1400000]);
  });

  it('un motif de 200 caractères ; facture annulée entre-temps', async () => {
    await admin((db) => db.doc(docPath('dInv')).update({ status: 'cancelled' }));
    await assertSucceeds(cancel('cai', { p: { cancelReason: 'x'.repeat(200) } }));
  });

  for (const uid of ['caiNo', 'finNo', 'rev', 'revFin', 'intPast', 'inconnu']) {
    it(`refusé pour ${uid}`, async () => {
      await assertFails(cancel(uid));
      assert.deepEqual(await balances(), START);
    });
  }

  it('refusé : seconde annulation, paiement absent', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(cancel(uid, { pid: 'pGone' }));
      await assertFails(cancel(uid, { pid: 'pAbsent' }));
    }
    await assertSucceeds(cancel('cai', { id: 'opA' }));
    await assertFails(cancel('dir', { id: 'opB' }));
    assert.deepEqual(await balances(), [9500, 20000]);
  });

  it('refusé dans un livre archivé', async () => {
    for (const uid of ['cai', 'fin', 'dir']) {
      await assertFails(cancel(uid, { pid: 'pArch' }));
    }
    await admin((db) => db.doc(bookPath('bArch')).update({ archived: false }));
    await assertSucceeds(cancel('cai', { pid: 'pArch' }));
  });

  const REFUSED = {
    'motif vide': { cancelReason: '' },
    'motif nul': { cancelReason: null },
    'motif de 201 caractères': { cancelReason: 'x'.repeat(201) },
    'motif fait d\'espaces': { cancelReason: '   ' },
    'motif fait de blancs': { cancelReason: ' \t\n ' },
    'motif retiré': { cancelReason: FieldValue.delete() },
    'au nom d\'un autre': { cancelledByUid: 'fin' },
    'annulé par personne': { cancelledByUid: null },
    'nom d\'un autre': { cancelledByName: 'Autre' },
    'intérim inventé': { cancelledAsInterim: true },
    'intérim non dit': { cancelledAsInterim: null },
    'heure nulle': { cancelledAtMs: null },
    'heure à 0': { cancelledAtMs: 0 },
    'heure lointaine': { cancelledAtMs: 4102444800000 },
    'heure dans deux jours': { cancelledAtMs: Date.now() + 48 * HOUR },
    'horodatage nul': { cancelStampedAt: null },
    'horodatage retiré': { cancelStampedAt: FieldValue.delete() },
    'horodatage choisi, ancien': {
      cancelStampedAt: Timestamp.fromMillis(1700000000002),
    },
    'horodatage choisi, à une minute près': {
      cancelStampedAt: Timestamp.fromMillis(Date.now() - 60000),
    },
    'horodatage choisi, futur': {
      cancelStampedAt: Timestamp.fromMillis(Date.now() + 48 * HOUR),
    },
    'horodatage en millisecondes': { cancelStampedAt: Date.now() },
    'heure à virgule': { cancelledAtMs: 1700000000002.5 },
    'statut resté actif': { status: 'active' },
    'statut inconnu': { status: 'deleted' },
    'montant changé': { amountCents: 1 },
    'imputation changée': { creditCents: 1 },
    'devise changée': { currency: 'CDF' },
    'livre changé': { bookId: 'b2' },
    'facture changée': { docId: 'dCdf' },
    'numéro changé': { docNumber: '1' },
    'auteur changé': { createdByUid: 'cai' },
    'taux changé': { rateX100: 1 },
    'date changée': { dateMs: DAY_MS + 86400000 },
    'heure de saisie changée': { createdAt: 1700000000001 },
    'note changée': { note: 'Autre' },
    'payeur changé': { payer: 'Autre' },
    'mode changé': { method: 'other' },
    'opération changée': { opId: 'opX' },
    'accord ajouté': { excessAcceptedCents: 500 },
    'reçu nommé': { receiptId: 'pAct-1' },
    'clé en plus': { extra: 1 },
    'contre-écriture = opération du paiement': { cancelOpId: 'opAct' },
    'contre-écriture déjà là': { cancelOpId: 'opPlain' },
    'contre-écriture absente': { cancelOpId: 'opAbsent' },
    'contre-écriture nulle': { cancelOpId: null },
  };
  for (const [name, p] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, async () => {
      await assertFails(cancel('cai', { p }));
      await assertFails(cancel('cai', { p, op: null }));
      assert.deepEqual(await balances(), START);
    });
  }

  // Reculer l'horloge du téléphone ne cache pas une annulation à l'alerte.
  it('datée de 1970 par l\'appareil : l\'horodatage la montre', async () => {
    const since = Date.now() - 30 * 24 * HOUR;
    await assertSucceeds(cancel('cai', { p: { cancelledAtMs: 1 } }));
    for (const uid of ['dir', 'fin']) {
      const found = await assertSucceeds(
        as(uid).collection(`${WS}/payments`)
          .where('cancelStampedAt', '>=', Timestamp.fromMillis(since))
          .orderBy('cancelStampedAt', 'desc').limit(50).get(),
      );
      assert.deepEqual(found.docs.map((d) => d.id), ['pAct']);
    }
  });

  it('appareil en avance de douze heures : accepté', () =>
    assertSucceeds(cancel('cai', {
      p: { cancelledAtMs: Date.now() + 12 * HOUR },
    })));

  it('un motif entouré d\'espaces est accepté', () =>
    assertSucceeds(cancel('cai', { p: { cancelReason: ' Erreur ' } })));

  it('refusé : accord effacé en annulant', async () => {
    for (const p of [
      { excessAcceptedCents: null }, { excessAcceptedCents: 400 },
      { excessAcceptedByUid: null }, { excessAcceptedByName: 'Autre' },
      { excessAcceptedAtMs: null },
    ]) {
      await assertFails(cancel('dir', { pid: 'pExc', p }));
    }
  });

  it('refusé : intérim caché', async () => {
    await assertFails(cancel('int', { p: { cancelledAsInterim: false } }));
    await assertFails(cancel('int', { op: { createdAsInterim: false } }));
  });

  it('refusé : sans contre-écriture, ou contre-écriture différente', async () => {
    await assertFails(cancel('cai', { op: null }));
    await assertFails(cancel('dir', { op: null }));
    await assertFails(cancel('dir', { move: null }));
    await assertFails(cancel('dir', { move: {
      lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(500),
    } }));
    for (const op of [
      { amountCents: 499 }, { amountCents: 5000 }, { currency: 'CDF' },
      { rateX100: 1 }, { note: '' }, { kind: 'in' }, { title: 'Vente' },
      { title: 'Paiement facture 145/2026' }, { categoryId: 'autre' },
      { hasAttachment: true }, { paymentId: null }, { paymentId: 'pMine' },
      { paymentId: 'pGone' }, { transferId: 'pAct' },
      { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 5 },
    ]) {
      await assertFails(cancel('cai', { op }));
      await assertFails(cancel('dir', { op }));
    }
    await assertFails(cancel('dir', { b: 'b2' }));
  });

  it('une contre-écriture ne sert pas à deux paiements', async () => {
    const batch = cancelBatch('dir');
    batch.update(as('dir').doc(payPath('pMine')), {
      status: 'cancelled', cancelOpId: 'opNew', cancelReason: 'Erreur',
      cancelledByUid: 'dir', cancelledByName: 'Nom',
      cancelledAtMs: 1700000000002, cancelledAsInterim: false,
      cancelStampedAt: FieldValue.serverTimestamp(),
    });
    await assertFails(batch.commit());
  });
});

describe('Paiements : délai de grâce de l\'intérim', () => {
  const setInterim = (fields) =>
    admin((db) => db.doc(memberPath('int')).update(fields));

  for (const [step, run, key] of [
    ['encaisser', collect, 'createdAt'], ['annuler', cancel, 'cancelledAtMs'],
  ]) {
    for (const c of INTERIM_CASES) {
      it(`${step}, ${c.name} : ${c.ok ? 'accepté' : 'refusé'}`, async () => {
        const { member: fields, at } = interimCase(c);
        await setInterim(fields);
        const lot = { p: { [key]: at }, op: { createdAt: at } };
        await (c.ok ? assertSucceeds : assertFails)(run('int', lot));
      });
    }

    it(`${step} : l'heure du paiement et celle de l'opération comptent`, async () => {
      const { member: fields, at } = interimCase(INTERIM_CASES[1]);
      await setInterim(fields);
      const late = Date.now();
      await assertFails(run('int', { p: { [key]: late }, op: { createdAt: at } }));
      await assertFails(run('int', { p: { [key]: at }, op: { createdAt: late } }));
      await assertSucceeds(run('int', { p: { [key]: at }, op: { createdAt: at } }));
    });
  }
});

describe('Paiements : accepter un excédent', () => {
  it('le Directeur et le Chargé, même sans accès au livre', async () => {
    for (const [uid, pid] of [
      ['dir', 'pAct'], ['fin', 'pMine'], ['finNo', 'pCdf'],
    ]) {
      await assertSucceeds(accept(uid, 500, { pid }));
    }
    assert.deepEqual(await balances(), START);
  });

  it('relevé de 500 à 700 par un autre', async () => {
    await assertSucceeds(accept('fin', 500));
    await assertSucceeds(accept('dir', 700));
    assert.equal((await read(payPath('pAct'))).excessAcceptedByUid, 'dir');
  });

  it('même livre archivé : l\'accord ne touche pas à la caisse', () =>
    assertSucceeds(accept('fin', 500, { pid: 'pArch' })));

  for (const uid of ['cai', 'caiNo', 'int', 'intPast', 'rev', 'revFin', 'inconnu']) {
    it(`refusé pour ${uid}`, async () => {
      await assertFails(accept(uid, 500));
      await assertFails(accept(uid, 700, { pid: 'pExc' }));
    });
  }

  it('refusé : 0, négatif, à virgule, en texte, démesuré', async () => {
    for (const cents of [0, -1, 500.5, '500', null, 1e15 + 1]) {
      await assertFails(accept('dir', cents));
      await assertFails(accept('fin', cents));
    }
  });

  it('refusé : même montant ou plus bas que l\'accord précédent', async () => {
    for (const cents of [500, 499, 1, 0, null]) {
      await assertFails(accept('dir', cents, { pid: 'pExc' }));
    }
    await assertSucceeds(accept('dir', 501, { pid: 'pExc' }));
  });

  it('refusé sur un paiement annulé ou absent', async () => {
    for (const pid of ['pGone', 'pAbsent']) {
      await assertFails(accept('dir', 500, { pid }));
      await assertFails(accept('dir', 500, { pid, status: 'active' }));
    }
  });

  for (const [name, over] of Object.entries({
    'au nom d\'un autre': { excessAcceptedByUid: 'fin' },
    'accepté par personne': { excessAcceptedByUid: null },
    'nom d\'un autre': { excessAcceptedByName: 'Autre' },
    'heure nulle': { excessAcceptedAtMs: null },
    'heure à 0': { excessAcceptedAtMs: 0 },
    'heure retirée': { excessAcceptedAtMs: FieldValue.delete() },
    'heure lointaine': { excessAcceptedAtMs: 4102444800000 },
    'heure dans deux jours': { excessAcceptedAtMs: Date.now() + 48 * HOUR },
    'horodatage d\'annulation ajouté': {
      cancelStampedAt: FieldValue.serverTimestamp(),
    },
    'horodatage d\'annulation retiré': { cancelStampedAt: FieldValue.delete() },
    'montant du paiement changé': { amountCents: 1 },
    'imputation changée': { creditCents: 1 },
    'note changée': { note: 'Autre' },
    'auteur changé': { createdByUid: 'dir' },
    'motif ajouté': { cancelReason: 'Erreur' },
    'annulé en même temps': { status: 'cancelled' },
    'reçu nommé': { receiptId: 'pAct-1' },
    'clé en plus': { extra: 1 },
  })) {
    it(`refusé : ${name}`, () => assertFails(accept('dir', 500, over)));
  }

  it('refusé : un seul des quatre champs', async () => {
    const doc = as('dir').doc(payPath('pAct'));
    await assertFails(doc.update({ excessAcceptedCents: 500 }));
    await assertFails(doc.update({ excessAcceptedAtMs: 1700000000003 }));
  });
});

describe('Paiements : l\'opération liée ne bouge pas seule', () => {
  function change(uid, id, patch, cents) {
    const db = as(uid);
    return db
      .batch()
      .update(db.doc(opPath('b1', id)), {
        updatedAt: 1700000000002, lastAuditId: 'aNew', rev: 2, ...patch,
      })
      .update(db.doc(bookPath('b1')), {
        lastOpId: id, balanceUsdCents: FieldValue.increment(cents),
      })
      .set(db.doc(`${WS}/audit/aNew`), {
        at: FieldValue.serverTimestamp(), uid, name: 'Nom',
        role: MEMBERS[uid].role, asInterim: false,
        action: patch.status ? 'operationDeleted' : 'operationEdited',
        bookId: 'b1', targetId: id, detail: '',
      })
      .commit();
  }

  it('ni modifiable, ni supprimable, ni déliée', async () => {
    for (const uid of ['dir', 'fin']) {
      for (const [id, sign] of [['opAct', 1], ['opGone', 1], ['opBack', -1]]) {
        await assertFails(change(uid, id, { status: 'deleted' }, -500 * sign));
        await assertFails(change(uid, id, { amountCents: 400 }, -100 * sign));
        await assertFails(change(uid, id, { title: 'x' }, 0));
        await assertFails(change(uid, id, { title: 'x', paymentId: null }, 0));
        await assertFails(as(uid).doc(opPath('b1', id)).delete());
      }
    }
  });

  it('pas de paymentId ajouté après coup ; l\'opération libre passe', async () => {
    for (const paymentId of ['pAct', 'pAutre', '']) {
      await assertFails(change('fin', 'opPlain', { paymentId }, 0));
      await assertFails(
        change('fin', 'opPlain', { paymentId, status: 'deleted' }, -500),
      );
    }
    await assertSucceeds(change('fin', 'opPlain', { title: 'x' }, 0));
  });

  it('une opération sans la clé paymentId est refusée', async () => {
    const db = as('cai');
    const data = operation('cai');
    delete data.paymentId;
    await assertFails(
      db
        .batch()
        .set(db.doc(opPath('b1', 'opNew')), data)
        .update(db.doc(bookPath('b1')), moveOf(data, 'opNew'))
        .commit(),
    );
  });
});

describe('Paiements : lecture et suppression', () => {
  const lists = (db) => {
    const all = db.collection(`${WS}/payments`);
    return [
      all.where('docId', 'in', ['dInv', 'dCdf']),
      all.where('status', '==', 'cancelled'),
      all,
    ];
  };

  it('dès un livre, même un autre, intérim fini compris', async () => {
    for (const uid of ['dir', 'fin', 'cai', 'caiNo', 'int', 'intPast']) {
      await assertSucceeds(as(uid).doc(payPath('pAct')).get());
      for (const query of lists(as(uid))) await assertSucceeds(query.get());
    }
  });

  it('sans livre : refusée, sauf au Directeur', async () => {
    for (const uid of ['finNo', 'caiNone', 'intNone']) {
      for (const id of ['pAct', 'pGone', 'absent']) {
        await assertFails(as(uid).doc(payPath(id)).get());
      }
      for (const query of lists(as(uid))) await assertFails(query.get());
    }
  });

  it('fiche sans champ bookIds : refusée', async () => {
    await admin((db) => db.doc(memberPath('cai'))
      .update({ bookIds: FieldValue.delete() }));
    await assertFails(as('cai').doc(payPath('pAct')).get());
    for (const query of lists(as('cai'))) await assertFails(query.get());
  });

  it('un livre fermé le reste : ni livre, ni opération du paiement', async () => {
    for (const uid of ['caiNo', 'finNo']) {
      await assertFails(as(uid).doc(bookPath('b1')).get());
      await assertFails(as(uid).doc(opPath('b1', 'opAct')).get());
    }
  });

  it('refusée au révoqué, à l\'inconnu et sans connexion', async () => {
    for (const db of [as('rev'), as('revFin'), as('inconnu'), anon()]) {
      await assertFails(db.doc(payPath('pAct')).get());
      for (const query of lists(db)) await assertFails(query.get());
    }
  });

  it('suppression refusée à tous', async () => {
    for (const uid of Object.keys(MEMBERS)) {
      for (const pid of ['pAct', 'pGone']) {
        await assertFails(as(uid).doc(payPath(pid)).delete());
      }
    }
  });

  it('le Caissier ne modifie toujours pas la facture', async () => {
    for (const uid of ['cai', 'int']) {
      for (const change of [
        { status: 'cancelled' }, { totalCents: 1 }, { subject: 'Payée' },
      ]) {
        await assertFails(as(uid).doc(docPath('dInv')).update({
          ...change, rev: 2, updatedAt: 1700000000002,
        }));
        const batch = collectBatch(uid);
        batch.update(as(uid).doc(docPath('dInv')), change);
        await assertFails(batch.commit());
      }
    }
  });
});

// Lots exacts de PaymentRepository, dans l'ordre : un Caissier encaisse en
// dollars, puis en francs, et annule le premier paiement ; le Chargé accepte un
// excédent ; un intérimaire encaisse, et ce paiement, qui a reçu un reçu depuis,
// est annulé avec lui. Le même fichier est comparé à ce que le
// code Dart écrit (test/data/payment_repository_test.dart).
describe('Paiements : les lots du dépôt Dart', () => {
  const DAY = 24 * HOUR;
  const batches = JSON.parse(
    readFileSync(path.join(__dirname, 'payment_batches.json'), 'utf8'),
  );
  /** Heure de saisie des lots : le 1er décembre 2026. */
  const written = Date.UTC(2026, 11, 1);

  const decode = (value) => {
    if (value === '@serverTimestamp') return FieldValue.serverTimestamp();
    if (value?.['@increment'] !== undefined) {
      return FieldValue.increment(value['@increment']);
    }
    return value;
  };
  /** L'auteur d'un lot est celui que nomme le paiement, première écriture. */
  const authorOf = ([{ data }]) =>
    data.createdByUid ?? data.cancelledByUid ?? data.excessAcceptedByUid;
  const send = (writes, author = authorOf(writes)) => {
    const db = as(author);
    const batch = db.batch();
    for (const { op, path: target, data } of writes) {
      batch[op](db.doc(target), Object.fromEntries(
        Object.entries(data).map(([k, v]) => [k, decode(v)]),
      ));
    }
    return batch.commit();
  };
  /** Période de l'intérimaire, finie depuis `ago` millisecondes. */
  const endInterim = (ago) => admin((db) => db.doc(memberPath('int')).update({
    interimFrom: written - 10 * DAY, interimUntil: Date.now() - ago,
  }));
  /** Reçu émis entre-temps pour le paiement `id`. */
  const issueReceipt = async (id) => {
    const receipt = receiptOf(await read(payPath(id)), id, 'cai');
    await admin((db) => db.batch()
      .update(db.doc(payPath(id)), { receiptId: `${id}-1` })
      .set(db.doc(`${WS}/receipts/${id}-1`), receipt)
      .set(db.doc(fichePath(`${id}-1`)), receiptFicheOf(receipt))
      .commit());
  };
  /** Rien du lot n'existe et le livre n'a pas bougé. */
  const expectNothing = async (writes) => {
    for (const { op, path: target } of writes) {
      if (op === 'set') assert.equal(await read(target), undefined);
    }
    assert.deepEqual(await balances(), START);
    assert.equal((await read(bookPath('b1'))).lastOpId, 'opOther');
  };

  beforeEach(() => admin((db) => db.doc(docPath('d1')).set(invoice({
    number: '145/DR/2026', clientId: 'client1', totalCents: 18000,
  }))));

  it('dans l\'ordre, tous passent, chacun en entier', async () => {
    assert.deepEqual(batches.map((b) => b.length), [3, 3, 3, 1, 3, 5]);
    assert.deepEqual(batches.map(authorOf), [
      'cai', 'cai', 'cai', 'fin', 'int', 'cai',
    ]);
    await endInterim(DAY);
    const after = [
      [28000, 20000], [28000, 10020000], [10000, 10020000],
      [10000, 10020000], [15000, 10020000], [10000, 10020000],
    ];
    for (const [i, writes] of batches.entries()) {
      if (i === 5) await issueReceipt('payment3');
      // Il manque une écriture : le lot est refusé.
      const author = authorOf(writes);
      for (let skip = 0; writes.length > 1 && skip < writes.length; skip++) {
        await assertFails(send(writes.filter((_, n) => n !== skip), author));
      }
      await assertSucceeds(send(writes));
      assert.deepEqual(await balances(), after[i]);
    }
    const first = await read(payPath('payment1'));
    assert.equal(first.status, 'cancelled');
    assert.ok(first.cancelStampedAt instanceof Timestamp);
    assert.equal((await read(payPath('payment2'))).excessAcceptedCents, 2000);
    const last = await read(payPath('payment3'));
    assert.deepEqual([last.createdAsInterim, last.status], [true, 'cancelled']);
    for (const name of [`${WS}/receipts/payment3-1`, fichePath('payment3-1')]) {
      const { status, rev } = await read(name);
      assert.deepEqual([status, rev], ['cancelled', 2]);
    }
  });

  it('Caissier révoqué : le premier lot ne laisse rien', async () => {
    await admin((db) =>
      db.doc(memberPath('cai')).update({ status: 'revoked' }));
    await assertFails(send(batches[0]));
    await expectNothing(batches[0]);
  });

  it('facture annulée entre-temps : le premier lot ne laisse rien', async () => {
    await admin((db) =>
      db.doc(docPath('d1')).update({ status: 'cancelled', rev: 2 }));
    await assertFails(send(batches[0]));
    await expectNothing(batches[0]);
  });

  it('intérim fini : passe un jour après, refusé huit jours après', async () => {
    await endInterim(8 * DAY);
    await assertFails(send(batches[4]));
    await expectNothing(batches[4]);
    await endInterim(DAY);
    await assertSucceeds(send(batches[4]));
    assert.deepEqual(await balances(), [15000, 20000]);
  });
});

// PaymentRepository.watchCancelled réunit deux requêtes à cause de ce
// comportement du SDK, que la base factice de Dart ne reproduit pas.
it('annulation pas encore envoyée : absente de la requête sur l\'horodatage, '
  + 'présente dans le cache sans horodatage', async () => {
  const db = as('cai');
  const payments = db.collection(`${WS}/payments`);
  const stamped = payments
    .where('cancelStampedAt', '>=', Timestamp.fromMillis(0))
    .orderBy('cancelStampedAt', 'desc').limit(50);
  const cancelled = payments.where('status', '==', 'cancelled');
  const cached = async (query) =>
    (await query.get({ source: 'cache' })).docs
      .map((d) => [d.id, d.data().cancelStampedAt === null]);
  await payments.get();
  await db.disableNetwork();
  let sent;
  try {
    sent = cancel('cai');
    assert.deepEqual(await cached(stamped), [['pGone', false]]);
    assert.deepEqual(await cached(cancelled), [['pAct', true], ['pGone', false]]);
  } finally {
    await db.enableNetwork();
  }
  await assertSucceeds(sent);
  const found = await stamped.get();
  assert.deepEqual(found.docs.map((d) => d.id), ['pAct', 'pGone']);
});
