// Tests des règles des reçus (`receipts/{source}-{rang}`), de leur lien au
// paiement et de leur annulation (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'un lot complet, accepté
// tel quel (cas de base), dont une seule chose change. Les nombres à virgule que
// ce SDK écrit comme des entiers (500.0) sont dans doubles.test.js ; les
// lectures, dans budget.test.js.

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
const {
  ficheOf, fichePath, receiptOf, receiptFicheOf,
} = require('./fiches.js');
const { INTERIM_CASES, interimCase } = require('./interim_cases.js');

const { FieldValue, Timestamp } = firebase.firestore;
const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const DAY_MS = 1700006400000;
const WS = 'workspaces/wsA';
const bookPath = (b) => `${WS}/books/${b}`;
const opPath = (b, id) => `${bookPath(b)}/operations/${id}`;
const payPath = (id) => `${WS}/payments/${id}`;
const receiptPath = (id) => `${WS}/receipts/${id}`;
const auditPath = (id) => `${WS}/audit/${id}`;
const memberPath = (uid) => `${WS}/members/${uid}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1'] },
  finNo: { role: 'chargeFinances' },
  cai: { role: 'caissier', bookIds: ['b1'] },
  caiNo: { role: 'caissier', bookIds: ['b2'] },
  caiNone: { role: 'caissier' },
  intNone: { role: 'caissierInterim', from: -HOUR, until: HOUR },
  rev: { role: 'caissier', status: 'revoked', bookIds: ['b1'] },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1'] },
  int: { role: 'caissierInterim', bookIds: ['b1'], from: -HOUR, until: HOUR },
  intPast: {
    role: 'caissierInterim', bookIds: ['b1'], from: -30 * DAY, until: -20 * DAY,
  },
};
/** Ceux qui ne peuvent ni émettre ni annuler dans b1. */
const OUTSIDERS = ['caiNo', 'finNo', 'rev', 'revFin', 'intPast', 'inconnu'];
const isInterim = (uid) => MEMBERS[uid]?.role === 'caissierInterim';
const writtenAt = (uid) => (isInterim(uid) ? Date.now() : 1700000000000);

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
async function read(name) {
  let data;
  await admin(async (db) => {
    data = (await db.doc(name).get()).data();
  });
  return data;
}

// --- Documents de départ ----------------------------------------------------

const operation = (over = {}) => ({
  kind: 'in', title: 'Vente', currency: 'USD', amountCents: 500,
  rateX100: 284550, date: DAY_MS, categoryId: 'ventesRecettes', note: '',
  status: 'active', createdByUid: 'cai', createdByName: 'Encaisseur',
  createdAt: 1700000000000, createdAsInterim: true, updatedAt: null,
  lastAuditId: null, hasAttachment: false, rev: 1, transferId: null,
  paymentId: null, toCurrency: null, toAmountCents: null, ...over,
});
const OPS = {
  opIn: operation(),
  opOut: operation({ kind: 'out' }),
  opEx: operation({ kind: 'exchange', toCurrency: 'CDF', toAmountCents: 9 }),
  opLeg: operation({ transferId: 't1' }),
  opPaid: operation({ paymentId: 'pFree' }),
  opGone: operation({ status: 'deleted', rev: 2 }),
};

/** Encaissé par un autre que l'auteur du reçu, en intérim. */
const payment = (over = {}) => ({
  docId: 'dInv', docNumber: '145/2026', clientId: 'c1', payer: 'Jean',
  bookId: 'b1', method: 'cash', currency: 'USD', amountCents: 500,
  creditCurrency: 'USD', creditCents: 500, rateX100: 284550, dateMs: DAY_MS,
  note: '', opId: 'opX', createdByUid: 'cai', createdByName: 'Encaisseur',
  createdAsInterim: true, createdAt: 1700000000000, status: 'active',
  cancelOpId: null, cancelReason: null, cancelledByUid: null,
  cancelledByName: null, cancelledAtMs: null, cancelledAsInterim: null,
  cancelStampedAt: null, excessAcceptedCents: null, excessAcceptedByUid: null,
  excessAcceptedByName: null, excessAcceptedAtMs: null, receiptId: null, ...over,
});
const OFF = {
  status: 'cancelled', cancelReason: 'Erreur', cancelledByUid: 'dir',
  cancelledByName: 'Nom', cancelledAtMs: 1700000000001,
  cancelledAsInterim: false,
  cancelStampedAt: Timestamp.fromMillis(1700000000001),
};
const PAYMENTS = {
  pFree: payment(),
  pOther: payment(),
  // Reçu actif.
  pRec: payment({ receiptId: 'pRec-1' }),
  pRec2: payment({ receiptId: 'pRec2-1' }),
  // Reçu annulé seul par le Directeur ; le paiement reste actif.
  pOld: payment({ receiptId: 'pOld-1' }),
  pGone: payment({ ...OFF, cancelOpId: 'opBack' }),
  pB2: payment({ bookId: 'b2' }),
};
const RECEIPTS = {
  'pRec-1': receiptOf(PAYMENTS.pRec, 'pRec', 'cai'),
  'pRec2-1': receiptOf(PAYMENTS.pRec2, 'pRec2', 'cai'),
  'pOld-1': receiptOf(PAYMENTS.pOld, 'pOld', 'cai', {
    ...OFF, lastAuditId: 'aOld', rev: 2,
  }),
  'opEnt-1': receiptOf(operation(), 'opEnt', 'cai', { entry: true }),
};

const entry = (uid, action, targetId, over = {}) => ({
  at: FieldValue.serverTimestamp(), uid, name: 'Nom',
  role: MEMBERS[uid]?.role ?? 'directeur', asInterim: isInterim(uid),
  action, bookId: 'b1', targetId, detail: 'Reçu', ...over,
});

// --- Lots -------------------------------------------------------------------
//
// `r` change le reçu, et la fiche qui le copie ; `f` la fiche seule ; `link` le
// paiement. `null` omet l'écriture.

function issueBatch(uid, {
  source = 'pFree', op, issue = 1, r = {}, f = {}, link = {}, without, id,
} = {}) {
  const db = as(uid);
  const batch = db.batch();
  const sourceId = op ?? source;
  const receipt = receiptOf(op ? OPS[op] : PAYMENTS[source], sourceId, uid, {
    entry: op !== undefined, issue, createdAsInterim: isInterim(uid),
    createdAt: writtenAt(uid), ...r,
  });
  const target = id ?? `${sourceId}-${issue}`;
  if (f !== null) {
    const { without: missing, ...over } = f;
    const fiche = receiptFicheOf(receipt, over);
    delete fiche[missing];
    batch.set(db.doc(fichePath(target)), fiche);
  }
  if (r !== null) {
    delete receipt[without];
    batch.set(db.doc(receiptPath(target)), receipt);
  }
  if (!op && link !== null) {
    batch.update(db.doc(payPath(source)), { receiptId: target, ...link });
  }
  return batch;
}
const issue = (uid, options) => issueBatch(uid, options).commit();

/** Rang 2 de `pOld` ; `old` change l'ancienne fiche, `null` l'omet. */
function reissue(uid, { old = {}, ...options } = {}) {
  const batch = issueBatch(uid, { source: 'pOld', issue: 2, ...options });
  if (old !== null) {
    batch.update(as(uid).doc(fichePath('pOld-1')), {
      status: 'replaced', replacedBy: 'pOld-2', ...old,
    });
  }
  return batch.commit();
}

/** Trace d'une annulation, la même sur le paiement et sur son reçu. */
const stamp = (uid) => ({
  status: 'cancelled', cancelReason: 'Erreur de saisie', cancelledByUid: uid,
  cancelledByName: 'Nom', cancelledAtMs: writtenAt(uid),
  cancelledAsInterim: isInterim(uid),
  cancelStampedAt: FieldValue.serverTimestamp(),
});

/** Annule un paiement, et son reçu `rid` : cinq écritures. */
function cascade(uid, {
  pid = 'pRec', rid = `${pid}-1`, p = {}, r = {}, f = {},
} = {}) {
  const db = as(uid);
  const batch = db.batch();
  const trace = stamp(uid);
  if (p !== null) {
    batch.update(db.doc(payPath(pid)), { ...trace, cancelOpId: 'opNew', ...p });
    batch.set(db.doc(opPath('b1', 'opNew')), operation({
      kind: 'out', title: 'Annulation du paiement facture 145/2026',
      createdByUid: uid, createdByName: 'Nom', paymentId: pid,
      createdAt: trace.cancelledAtMs, createdAsInterim: isInterim(uid),
    }));
    batch.update(db.doc(bookPath('b1')), {
      lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(-500),
    });
  }
  if (r !== null) {
    batch.update(db.doc(receiptPath(rid)), {
      ...trace, rev: FieldValue.increment(1), ...r,
    });
  }
  if (f !== null) {
    batch.update(db.doc(fichePath(rid)), {
      status: 'cancelled', rev: FieldValue.increment(1), ...f,
    });
  }
  return batch.commit();
}

/** Annule ou renumérote un reçu seul, avec son journal (`a` ; `null` l'omet). */
function step(uid, action, id, changes, fiche, { f = {}, a = {}, auditId = 'aNew' }) {
  const db = as(uid);
  const batch = db.batch().update(db.doc(receiptPath(id)), {
    lastAuditId: auditId, rev: 2, ...changes,
  });
  if (f !== null) {
    batch.update(db.doc(fichePath(id)), { rev: 2, ...fiche, ...f });
  }
  if (a !== null) {
    batch.set(db.doc(auditPath(auditId)), entry(uid, action, id, a));
  }
  return batch.commit();
}
const cancelAlone = (uid, { id = 'pRec-1', r = {}, ...rest } = {}) =>
  step(uid, 'receiptCancelled', id, { ...stamp(uid), ...r },
    { status: 'cancelled' }, rest);
const NUMBER = '0152/DR/RTC-MALI/2026';
const renumber = (uid, { id = 'pRec-1', r = {}, ...rest } = {}) =>
  step(uid, 'receiptRenumbered', id, { number: NUMBER, ...r },
    { number: r.number ?? NUMBER }, rest);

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
    const now = Date.now();
    for (const [uid, m] of Object.entries(MEMBERS)) {
      seed.set(db.doc(memberPath(uid)), {
        displayName: 'Nom', email: 'nom@radio.cd', phone: null, role: m.role,
        status: m.status ?? 'active',
        interimFrom: m.from === undefined ? null : now + m.from,
        interimUntil: m.until === undefined ? null : now + m.until,
        bookIds: m.bookIds ?? [],
      });
    }
    for (const b of ['b1', 'b2']) {
      seed.set(db.doc(bookPath(b)), {
        name: 'Caisse', type: 'caisseEspeces', color: 1, archived: false,
        openingUsdCents: 0, openingCdfCents: 0, balanceUsdCents: 10000,
        balanceCdfCents: 0, createdAt: 1700000000000, lastAuditId: 'aOld',
        lastOpId: 'opOther',
      });
    }
    seed.set(db.doc(`${WS}/documents/dInv`), { type: 'invoice', status: 'pending' });
    for (const [id, data] of Object.entries(OPS)) {
      seed.set(db.doc(opPath('b1', id)), data);
    }
    for (const [id, data] of Object.entries(PAYMENTS)) {
      seed.set(db.doc(payPath(id)), data);
    }
    for (const [id, data] of Object.entries(RECEIPTS)) {
      seed.set(db.doc(receiptPath(id)), data);
      seed.set(db.doc(fichePath(id)), receiptFicheOf(data));
    }
    for (const [id, action] of [
      ['aOld', 'receiptCancelled'], ['aOldNumber', 'receiptRenumbered'],
    ]) {
      seed.set(db.doc(auditPath(id)), {
        ...entry('dir', action, 'pRec-1'), at: new Date(),
      });
    }
    await seed.commit();
  });
});

// --- Émettre ----------------------------------------------------------------

describe('Reçus : émettre pour un paiement', () => {
  for (const uid of ['dir', 'fin', 'cai', 'int']) {
    it(`cas de base : ${uid}`, async () => {
      await assertSucceeds(issue(uid));
      const receipt = await read(receiptPath('pFree-1'));
      assert.equal(Object.keys(receipt).length, 30);
      assert.equal(receipt.collectedByName, 'Encaisseur');
      assert.equal((await read(payPath('pFree'))).receiptId, 'pFree-1');
      assert.equal((await read(fichePath('pFree-1'))).status, 'valid');
    });
  }

  for (const uid of OUTSIDERS) {
    it(`refusé pour ${uid}`, async () => {
      await assertFails(issue(uid));
      assert.equal(await read(receiptPath('pFree-1')), undefined);
    });
  }

  it('refusé sans connexion', () =>
    assertFails(anon().doc(receiptPath('pFree-1')).set(
      receiptOf(PAYMENTS.pFree, 'pFree', 'cai'),
    )));

  for (const c of INTERIM_CASES) {
    it(`intérim, ${c.name} : ${c.ok ? 'permis' : 'refusé'}`, async () => {
      const { member, at } = interimCase(c);
      await admin((db) => db.doc(memberPath('int')).update(member));
      await (c.ok ? assertSucceeds : assertFails)(
        issue('int', { r: { createdAt: at } }),
      );
    });
  }

  it('valeurs aux bornes, reçu daté plus tard que le paiement', async () => {
    await assertSucceeds(issue('cai', { r: {
      number: 'n'.repeat(60), payer: 'p'.repeat(120), purpose: 'm'.repeat(200),
      amountWords: 'a'.repeat(300), dateMs: DAY_MS + 30 * DAY,
    } }));
    await assertSucceeds(issue('cai', {
      source: 'pOther', r: { number: '1', payer: 'p', purpose: 'm', amountWords: 'a' },
    }));
  });

  it('les cinq modes de paiement', async () => {
    for (const method of ['cash', 'transfer', 'mobileMoney', 'cheque', 'other']) {
      await admin(async (db) => {
        await db.doc(payPath('pFree')).set(payment({ method }));
        await db.doc(receiptPath('pFree-1')).delete();
        await db.doc(fichePath('pFree-1')).delete();
      });
      await assertSucceeds(issue('cai', { r: { method } }));
    }
  });

  // Chaque valeur est copiée dans la fiche : le refus vient du reçu.
  const REFUSED = {
    'montant plus grand que le paiement': { amountCents: 501 },
    'montant plus petit': { amountCents: 499 },
    'montant décimal': { amountCents: 500.5 },
    'montant en texte': { amountCents: '500' },
    'montant à zéro': { amountCents: 0 },
    'autre devise': { currency: 'CDF' },
    'autre livre': { bookId: 'b2' },
    'identifiant de livre qui change le chemin': { bookId: 'b1/x/y' },
    'autre facture': { docId: 'dAutre' },
    'facture nulle': { docId: null },
    'autre numéro de facture': { docNumber: '146/2026' },
    'numéro de facture nul': { docNumber: null },
    'autre mode': { method: 'cheque' },
    'mode nul': { method: null },
    'autre encaisseur': { collectedByName: 'Nom' },
    'encaissé hors intérim': { collectedAsInterim: false },
    'autre jour de paiement': { sourceDateMs: DAY_MS - DAY },
    'daté avant le paiement': { dateMs: DAY_MS - DAY },
    'date hors de minuit UTC': { dateMs: DAY_MS + 1 },
    'date en 2100': { dateMs: 4102444800000 },
    'date en texte': { dateMs: String(DAY_MS) },
    'date nulle': { dateMs: null },
    'numéro vide': { number: '' },
    'numéro de 61 caractères': { number: 'n'.repeat(61) },
    'numéro entier': { number: 151 },
    'payeur vide': { payer: '' },
    'payeur de 121 caractères': { payer: 'p'.repeat(121) },
    'motif vide': { purpose: '' },
    'motif de 201 caractères': { purpose: 'm'.repeat(201) },
    'somme en lettres vide': { amountWords: '' },
    'somme en lettres de 301 caractères': { amountWords: 'a'.repeat(301) },
    'somme en lettres nulle': { amountWords: null },
    'source inconnue': { sourceKind: 'debt' },
    'source dite « entrée »': { sourceKind: 'entry' },
    'autre identifiant de source': { sourceId: 'pOther' },
    'identifiant de source qui change le chemin': { sourceId: 'pFree/x/y' },
    'émis au nom d\'un autre': { createdByUid: 'fin' },
    'nom d\'un autre': { createdByName: 'Autre' },
    'intérim inventé': { createdAsInterim: true },
    'heure nulle': { createdAt: null },
    'heure dans deux jours': { createdAt: Date.now() + 2 * DAY },
    'déjà annulé': { ...OFF, cancelStampedAt: FieldValue.serverTimestamp() },
    'statut inconnu': { status: 'valid' },
    'motif d\'annulation': { cancelReason: 'x' },
    'annulé par': { cancelledByUid: 'cai' },
    'nom d\'annulation': { cancelledByName: 'Nom' },
    'heure d\'annulation': { cancelledAtMs: 1700000000001 },
    'intérim d\'annulation': { cancelledAsInterim: false },
    'horodatage d\'annulation': { cancelStampedAt: FieldValue.serverTimestamp() },
    'entrée de journal': { lastAuditId: 'aOld' },
    'révision 2': { rev: 2 },
    'révision décimale': { rev: 1.5 },
    'clé en plus': { note: 'x' },
  };
  for (const [name, r] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, async () => {
      await assertFails(issue('cai', { r }));
      await assertFails(issue('dir', { r }));
    });
  }

  for (const without of Object.keys(RECEIPTS['pRec-1'])) {
    it(`refusé : clé ${without} absente`, () =>
      assertFails(issue('cai', { without })));
  }

  it('refusé : intérim caché', () =>
    assertFails(issue('int', { r: { createdAsInterim: false } })));

  it('rang hors de 1 à 99, ou qui ne suit pas l\'identifiant', async () => {
    for (const rank of [0, -1, 100, 1.5, '1', null]) {
      await assertFails(issue('dir', { issue: rank }));
    }
    for (const [id, rank] of [
      ['pFree', 1], ['pFree-01', 1], ['pFree-2', 1], ['pOther-1', 1],
      ['autre', 1], ['pFree-1', 2],
    ]) {
      await assertFails(issue('dir', { id, issue: rank }));
    }
  });

  it('paiement annulé, absent, ou du livre fermé à l\'auteur', async () => {
    await assertFails(issue('dir', { source: 'pGone' }));
    await assertFails(issue('cai', { source: 'pB2' }));
    await assertSucceeds(issue('caiNo', { source: 'pB2' }));
    await admin((db) => db.doc(payPath('pFree')).delete());
    await assertFails(issue('dir', { link: null }));
  });
});

describe('Reçus : rien à moitié', () => {
  it('reçu sans fiche, sans lien ; fiche ou lien sans reçu', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(issue(uid, { f: null }));
      await assertFails(issue(uid, { link: null }));
      const db = as(uid);
      const receipt = receiptOf(PAYMENTS.pFree, 'pFree', uid);
      await assertFails(db.doc(fichePath('pFree-1')).set(receiptFicheOf(receipt)));
      await assertFails(db.doc(payPath('pFree')).update({ receiptId: 'pFree-1' }));
      await assertFails(db.batch()
        .set(db.doc(fichePath('pFree-1')), receiptFicheOf(receipt))
        .update(db.doc(payPath('pFree')), { receiptId: 'pFree-1' })
        .commit());
    }
  });

  // Une valeur plausible par clé, différente de celle du reçu.
  const DIFFERENT = {
    ws: 'wsB', kind: 'invoice', number: '0152', dateMs: DAY_MS + DAY,
    currency: 'CDF', amountCents: 50000, client: 'Autre', subject: 'Autre',
    validUntilMs: DAY_MS, lines: [{ designation: 'x' }],
    sections: [{ name: 'x', items: [] }], discountCents: 1, deposit: '50 %',
    delay: 'x', warranty: 'x', docNumber: '146/2026', signer: 's'.repeat(251),
    status: 'cancelled', replacedBy: 'pRec-1', withdrawn: true,
    withdrawAuditId: 'aOld', rev: 2,
  };
  it('chaque clé de la fiche a son cas de refus', () => {
    assert.deepEqual(
      Object.keys(DIFFERENT).sort(),
      Object.keys(receiptFicheOf(RECEIPTS['pRec-1'])).sort(),
    );
  });
  for (const [key, value] of Object.entries(DIFFERENT)) {
    it(`fiche refusée : ${key} diffère du reçu`, () =>
      assertFails(issue('cai', { f: { [key]: value } })));
  }
  // Un refus, et non une erreur interne de l'évaluation (voir mirrorsSource).
  for (const key of Object.keys(receiptFicheOf(RECEIPTS['pRec-1']))) {
    it(`fiche refusée : clé ${key} absente`, () =>
      assertFails(issue('fin', { f: { without: key } })));
  }

  it('fiche refusée : listes vides en texte, clé privée en plus', async () => {
    for (const f of [
      { lines: '' }, { sections: '' }, { lines: null }, { status: 'replaced' },
      { collectedByName: 'Encaisseur' }, { bookId: 'b1' }, { docNumber: null },
    ]) {
      await assertFails(issue('cai', { f }));
    }
  });

  it('le lien ne change rien d\'autre et nomme ce reçu', async () => {
    for (const link of [
      { receiptId: 'pRec-1' }, { receiptId: 'pFree-2' }, { receiptId: null },
      { receiptId: 'pFree-1/x/y' }, { receiptId: 1 }, { amountCents: 1 },
      { note: 'x' }, { extra: 1 }, { excessAcceptedCents: 5 },
      { receiptId: FieldValue.delete() },
    ]) {
      await assertFails(issue('dir', { link }));
    }
  });

  it('un reçu ne sert pas à deux paiements', async () => {
    const batch = issueBatch('dir');
    batch.update(as('dir').doc(payPath('pOther')), { receiptId: 'pFree-1' });
    await assertFails(batch.commit());
  });

  it('le lien ne s\'efface pas et ne revient pas à un ancien reçu', async () => {
    for (const uid of ['cai', 'dir']) {
      for (const [pid, receiptId] of [
        ['pRec', null], ['pRec', 'pRec2-1'], ['pRec', 'pRec-1'],
        ['pFree', 'pRec-1'], ['pFree', 'opEnt-1'], ['pFree', 'absent-1'],
      ]) {
        await assertFails(as(uid).doc(payPath(pid)).update({ receiptId }));
      }
    }
  });

  // L'identifiant d'une opération est choisi par l'appareil : une entrée peut
  // porter celui d'un paiement.
  it('le reçu d\'une entrée ne se fait pas passer pour celui du paiement', async () => {
    await admin((db) => db.doc(opPath('b1', 'pFree')).set(operation()));
    const db = as('cai');
    const receipt = receiptOf(OPS.opIn, 'pFree', 'cai', { entry: true });
    const lot = () => db.batch()
      .set(db.doc(receiptPath('pFree-1')), receipt)
      .set(db.doc(fichePath('pFree-1')), receiptFicheOf(receipt));
    await assertFails(
      lot().update(db.doc(payPath('pFree')), { receiptId: 'pFree-1' }).commit(),
    );
    await assertSucceeds(lot().commit());
  });

  // Une fiche de document au même identifiant ne tient pas lieu de fiche.
  it('la fiche d\'un document ne couvre pas un reçu', async () => {
    await admin((db) => db.doc(fichePath('pFree-1')).set(ficheOf({
      type: 'invoice', rev: 1, status: 'pending',
    })));
    await assertFails(issue('cai', { f: null }));
    await assertFails(issue('cai'));
  });

  it('émettre et annuler le paiement dans un seul lot', async () => {
    const batch = issueBatch('dir', { link: null });
    const db = as('dir');
    batch.update(db.doc(payPath('pFree')), {
      ...stamp('dir'), cancelOpId: 'opNew', receiptId: 'pFree-1',
    });
    batch.set(db.doc(opPath('b1', 'opNew')), operation({
      kind: 'out', title: 'Annulation du paiement facture 145/2026',
      createdByUid: 'dir', createdByName: 'Nom', paymentId: 'pFree',
      createdAsInterim: false,
    }));
    batch.update(db.doc(bookPath('b1')), {
      lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(-500),
    });
    await assertFails(batch.commit());
  });
});

describe('Reçus : émettre pour une entrée de caisse', () => {
  it('entrée simple, par les quatre rôles', async () => {
    for (const uid of ['dir', 'fin', 'cai', 'int']) {
      await admin(async (db) => {
        await db.doc(receiptPath('opIn-1')).delete();
        await db.doc(fichePath('opIn-1')).delete();
      });
      await assertSucceeds(issue(uid, { op: 'opIn' }));
    }
  });
  for (const uid of OUTSIDERS) {
    it(`refusé pour ${uid}`, () => assertFails(issue(uid, { op: 'opIn' })));
  }
  for (const [op, what] of Object.entries({
    opOut: 'une sortie', opEx: 'un change', opLeg: 'une jambe de transfert',
    opPaid: 'l\'opération d\'un paiement', opGone: 'une entrée supprimée',
  })) {
    it(`refusé pour ${what}`, () => assertFails(issue('dir', { op })));
  }
  it('refusé pour une entrée absente, ou créée dans le même lot', async () => {
    const db = as('dir');
    const data = operation({
      createdByUid: 'dir', createdByName: 'Nom', createdAsInterim: false,
    });
    const receipt = receiptOf(data, 'opNew', 'dir', { entry: true });
    const lot = () => db.batch()
      .set(db.doc(receiptPath('opNew-1')), receipt)
      .set(db.doc(fichePath('opNew-1')), receiptFicheOf(receipt));
    await assertFails(lot().commit());
    await assertFails(lot()
      .set(db.doc(opPath('b1', 'opNew')), data)
      .update(db.doc(bookPath('b1')), {
        lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(500),
      })
      .commit());
  });
  for (const [name, r] of Object.entries({
    'autre montant': { amountCents: 501 }, 'autre devise': { currency: 'CDF' },
    'autre jour': { sourceDateMs: DAY_MS - DAY },
    'daté avant l\'entrée': { dateMs: DAY_MS - DAY },
    'autre encaisseur': { collectedByName: 'Nom' },
    'encaissé hors intérim': { collectedAsInterim: false },
    'autre livre': { bookId: 'b2' }, 'facture nommée': { docId: 'dInv' },
    'numéro de facture': { docNumber: '145/2026' }, 'mode': { method: 'cash' },
    'source dite « paiement »': { sourceKind: 'payment' },
    'source inconnue': { sourceKind: 'debt' },
  })) {
    it(`refusé : ${name}`, () => assertFails(issue('dir', { op: 'opIn', r })));
  }
  it('second reçu de la même entrée refusé, rang 2 compris', async () => {
    await assertSucceeds(issue('cai', { op: 'opIn' }));
    await assertFails(issue('fin', { op: 'opIn' }));
    await assertFails(issue('dir', { op: 'opIn', issue: 2 }));
  });
});

// --- Un seul reçu actif -----------------------------------------------------

describe('Reçus : un seul reçu actif par paiement', () => {
  it('même identifiant depuis un autre appareil : le premier gagne', async () => {
    await assertSucceeds(issue('cai'));
    for (const uid of ['fin', 'dir', 'cai']) {
      await assertFails(issue(uid, { r: { payer: 'Autre' } }));
    }
    assert.equal((await read(receiptPath('pFree-1'))).createdByUid, 'cai');
  });

  it('rang 2 alors que le rang 1 est actif, ou n\'existe pas', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(issue(uid, { source: 'pRec', issue: 2 }));
      await assertFails(issue(uid, { source: 'pFree', issue: 2 }));
    }
  });

  it('rang 2 après annulation : lien et ancienne fiche suivent', async () => {
    await assertSucceeds(reissue('cai'));
    assert.equal((await read(payPath('pOld'))).receiptId, 'pOld-2');
    const old = await read(fichePath('pOld-1'));
    assert.deepEqual([old.status, old.replacedBy], ['replaced', 'pOld-2']);
    // Encore un, ou un saut de rang : refusés.
    await assertFails(issue('dir', { source: 'pOld', issue: 3 }));
  });

  it('annuler et émettre de nouveau dans un seul lot : refusé', async () => {
    const db = as('dir');
    const batch = issueBatch('dir', { source: 'pRec', issue: 2 });
    batch.update(db.doc(receiptPath('pRec-1')), {
      ...stamp('dir'), lastAuditId: 'aNew', rev: 2,
    });
    batch.update(db.doc(fichePath('pRec-1')), { status: 'cancelled', rev: 2 });
    batch.set(db.doc(auditPath('aNew')), entry('dir', 'receiptCancelled', 'pRec-1'));
    await assertFails(batch.commit());
  });
});

describe('Fiches : « remplacé »', () => {
  it('refusé sans nouveau reçu', async () => {
    for (const uid of ['dir', 'cai']) {
      for (const replacedBy of ['pOld-2', 'pOld-1', null, 1, 'x/y/z']) {
        await assertFails(as(uid).doc(fichePath('pOld-1'))
          .update({ status: 'replaced', replacedBy }));
      }
    }
  });
  it('refusé vers le reçu d\'un autre paiement', async () => {
    await assertFails(reissue('cai', { old: { replacedBy: 'pRec-1' } }));
    const batch = issueBatch('cai', { source: 'pFree' });
    batch.update(as('cai').doc(fichePath('pOld-1')), {
      status: 'replaced', replacedBy: 'pFree-1',
    });
    await assertFails(batch.commit());
  });
  it('refusé depuis « valid »', async () => {
    await admin((db) =>
      db.doc(fichePath('pOld-1')).update({ status: 'valid' }));
    await assertFails(reissue('cai'));
  });
  it('refusé : autre champ, autre état, ou par un autre que l\'auteur', async () => {
    for (const old of [
      { amountCents: 1 }, { rev: 3 }, { number: 'x' }, { withdrawn: true },
      { status: 'valid' }, { status: 'cancelled' }, { extra: 1 },
    ]) {
      await assertFails(reissue('cai', { old }));
    }
    await assertSucceeds(reissue('cai', { old: null }));
    const change = { status: 'replaced', replacedBy: 'pOld-2' };
    await assertFails(as('dir').doc(fichePath('pOld-1')).update(change));
    await assertFails(anon().doc(fichePath('pOld-1')).update(change));
  });
  it('un document annulé ne devient pas « remplacé »', async () => {
    await admin((db) => db.doc(fichePath('pOld-1')).update({ kind: 'invoice' }));
    await assertFails(reissue('cai'));
  });
  it('une fiche remplacée ne redevient ni annulée ni valide', async () => {
    await assertSucceeds(reissue('cai'));
    for (const status of ['valid', 'cancelled']) {
      for (const change of [{ status }, { status, replacedBy: null }, { status, rev: 3 }]) {
        await assertFails(as('cai').doc(fichePath('pOld-1')).update(change));
      }
    }
  });
});

// --- Annuler avec le paiement -----------------------------------------------

describe('Reçus : annulés avec leur paiement', () => {
  for (const uid of ['dir', 'fin', 'cai', 'int']) {
    it(`paiement, reçu et fiche ensemble : ${uid}`, async () => {
      await assertSucceeds(cascade(uid));
      const p = await read(payPath('pRec'));
      const r = await read(receiptPath('pRec-1'));
      const f = await read(fichePath('pRec-1'));
      assert.deepEqual([p.status, r.status, f.status], Array(3).fill('cancelled'));
      assert.deepEqual([r.rev, f.rev, r.lastAuditId], [2, 2, null]);
      assert.ok(r.cancelStampedAt.isEqual(p.cancelStampedAt));
    });
  }
  for (const uid of OUTSIDERS) {
    it(`refusé pour ${uid}`, () => assertFails(cascade(uid)));
  }

  it('paiement annulé sans son reçu, ou reçu sans son paiement', async () => {
    for (const uid of ['cai', 'fin', 'dir']) {
      await assertFails(cascade(uid, { r: null, f: null }));
      await assertFails(cascade(uid, { r: null }));
      await assertFails(cascade(uid, { p: null }));
    }
  });

  it('fiche oubliée, ou laissée « valid »', async () => {
    for (const uid of ['cai', 'dir']) {
      await assertFails(cascade(uid, { f: null }));
      await assertFails(cascade(uid, { f: { status: 'valid' } }));
      await assertFails(cascade(uid, { f: { rev: 1 } }));
      await assertFails(cascade(uid, { f: { status: 'replaced' } }));
    }
  });

  for (const [name, r] of Object.entries({
    'autre motif': { cancelReason: 'Autre' },
    'autre auteur': { cancelledByUid: 'fin' },
    'autre nom': { cancelledByName: 'Autre' },
    'autre heure': { cancelledAtMs: 1700000000009 },
    'autre intérim': { cancelledAsInterim: true },
    'horodatage choisi': { cancelStampedAt: Timestamp.fromMillis(1700000000001) },
    'horodatage nul': { cancelStampedAt: null },
    'montant changé': { amountCents: 1 },
    'numéro changé': { number: 'x' },
    'reçu resté actif': { status: 'active' },
    'journal nommé': { lastAuditId: 'aOld' },
    'révision inchangée': { rev: 1 },
    'révision sautée': { rev: 3 },
    'clé en plus': { extra: 1 },
  })) {
    it(`refusé : ${name}`, async () => {
      await assertFails(cascade('cai', { r }));
      await assertFails(cascade('dir', { r }));
    });
  }

  it('annuler ce paiement n\'annule pas le reçu d\'un autre', async () => {
    await assertFails(cascade('dir', { pid: 'pRec', rid: 'pRec2-1' }));
    await assertFails(cascade('dir', { pid: 'pFree', rid: 'pRec-1' }));
    await assertFails(cascade('dir', { pid: 'pFree', rid: 'opEnt-1' }));
  });

  // Une entrée au même identifiant que le paiement a pris le rang 1.
  it('ni celui d\'une entrée qui porte le même identifiant', async () => {
    const data = receiptOf(OPS.opIn, 'pFree', 'cai', { entry: true });
    await admin(async (db) => {
      await db.doc(receiptPath('pFree-1')).set(data);
      await db.doc(fichePath('pFree-1')).set(receiptFicheOf(data));
    });
    await assertFails(cascade('cai', { pid: 'pFree' }));
    await assertSucceeds(cascade('cai', { pid: 'pFree', r: null, f: null }));
  });

  it('reçu déjà annulé seul : le paiement s\'annule sans y toucher', async () => {
    await assertFails(cascade('cai', { pid: 'pOld' }));
    await assertSucceeds(cascade('cai', { pid: 'pOld', r: null, f: null }));
  });

  it('paiement sans la clé receiptId : annulé, comme sans reçu', async () => {
    await admin((db) => db.doc(payPath('pFree'))
      .update({ receiptId: FieldValue.delete() }));
    await assertSucceeds(cascade('cai', { pid: 'pFree', r: null, f: null }));
  });

  it('numéro corrigé entre-temps : la cascade passe', async () => {
    await assertSucceeds(renumber('fin'));
    await assertSucceeds(cascade('cai', { r: {} }));
    assert.equal((await read(fichePath('pRec-1'))).rev, 3);
  });

  it('une fiche retirée reste retirée, et devient annulée', async () => {
    await admin((db) => db.doc(fichePath('pRec-1')).update({
      withdrawn: true, withdrawAuditId: 'aOld',
    }));
    await assertFails(cascade('cai', { f: { withdrawn: false } }));
    await assertSucceeds(cascade('cai'));
    const f = await read(fichePath('pRec-1'));
    assert.deepEqual([f.status, f.withdrawn], ['cancelled', true]);
  });
});

// --- Annuler ou renuméroter un reçu seul -------------------------------------

describe('Reçus : annuler sans le paiement', () => {
  it('le Directeur : le paiement reste actif', async () => {
    const before = await read(payPath('pRec'));
    await assertSucceeds(cancelAlone('dir'));
    assert.deepEqual(await read(payPath('pRec')), before);
    assert.equal((await read(receiptPath('pRec-1'))).lastAuditId, 'aNew');
    assert.equal((await read(fichePath('pRec-1'))).status, 'cancelled');
  });
  it('le reçu d\'une entrée, avec un motif de 200 caractères', () =>
    assertSucceeds(cancelAlone('dir', {
      id: 'opEnt-1', r: { cancelReason: 'x'.repeat(200) },
    })));
  for (const uid of ['fin', 'cai', 'int', ...OUTSIDERS]) {
    it(`refusé pour ${uid}, avec ou sans journal`, async () => {
      await assertFails(cancelAlone(uid));
      await assertFails(cancelAlone(uid, { a: null }));
      await assertFails(cancelAlone(uid, { a: null, r: { lastAuditId: null } }));
    });
  }
  it('un Chargé n\'écrit pas cette action au journal', () =>
    assertFails(as('fin').doc(auditPath('aNew'))
      .set(entry('fin', 'receiptCancelled', 'pRec-1'))));
  it('refusé : journal absent, ancien, d\'une autre action ou cible', async () => {
    await assertFails(cancelAlone('dir', { a: null }));
    await assertFails(cancelAlone('dir', { a: null, auditId: 'aOld' }));
    await assertFails(cancelAlone('dir', { a: { action: 'receiptRenumbered' } }));
    await assertFails(cancelAlone('dir', { a: { targetId: 'pRec2-1' } }));
  });
  for (const [name, r] of Object.entries({
    'motif vide': { cancelReason: '' }, 'motif blanc': { cancelReason: ' \t\n' },
    'motif nul': { cancelReason: null },
    'motif de 201 caractères': { cancelReason: 'x'.repeat(201) },
    'au nom d\'un autre': { cancelledByUid: 'fin' },
    'nom d\'un autre': { cancelledByName: 'Autre' },
    'intérim inventé': { cancelledAsInterim: true },
    'heure nulle': { cancelledAtMs: null },
    'heure dans deux jours': { cancelledAtMs: Date.now() + 2 * DAY },
    'horodatage choisi': { cancelStampedAt: Timestamp.fromMillis(1700000000001) },
    'montant changé': { amountCents: 1 }, 'numéro changé': { number: 'x' },
    'payeur changé': { payer: 'x' }, 'statut inconnu': { status: 'deleted' },
    'révision sautée': { rev: 3 }, 'clé en plus': { extra: 1 },
  })) {
    it(`refusé : ${name}`, () => assertFails(cancelAlone('dir', { r })));
  }
  it('refusé : fiche oubliée ou laissée « valid »', async () => {
    await assertFails(cancelAlone('dir', { f: null }));
    await assertFails(cancelAlone('dir', { f: { status: 'valid' } }));
  });
  it('un reçu annulé ne change plus', async () => {
    const twice = { id: 'pOld-1', r: { rev: 3 }, f: { rev: 3 } };
    await assertFails(cancelAlone('dir', twice));
    await assertFails(renumber('dir', twice));
    await assertFails(as('dir').doc(receiptPath('pOld-1')).update({
      status: 'active', rev: 3,
    }));
  });
});

describe('Reçus : corriger le numéro', () => {
  for (const uid of ['dir', 'fin']) {
    it(`permis : ${uid}`, async () => {
      await assertSucceeds(renumber(uid));
      assert.equal((await read(receiptPath('pRec-1'))).number, NUMBER);
      assert.equal((await read(fichePath('pRec-1'))).number, NUMBER);
    });
  }
  for (const uid of ['cai', 'int', 'caiNo', 'rev', 'revFin', 'intPast', 'inconnu']) {
    it(`refusé pour ${uid}, avec ou sans journal`, async () => {
      await assertFails(renumber(uid));
      await assertFails(renumber(uid, { a: null }));
    });
  }
  for (const [name, r] of Object.entries({
    'montant changé': { amountCents: 1 }, 'payeur changé': { payer: 'x' },
    'motif changé': { purpose: 'x' }, 'date changée': { dateMs: DAY_MS + DAY },
    'numéro vide': { number: '' }, 'numéro trop long': { number: 'n'.repeat(61) },
    'annulé aussi': { status: 'cancelled' }, 'révision sautée': { rev: 3 },
    'clé en plus': { extra: 1 },
  })) {
    it(`refusé : ${name}`, async () => {
      await assertFails(renumber('dir', { r }));
      await assertFails(renumber('fin', { r }));
    });
  }
  it('refusé : fiche ou journal manquant, ancien ou différent', async () => {
    await assertFails(renumber('fin', { f: null }));
    await assertFails(renumber('fin', { f: { number: 'x' } }));
    await assertFails(renumber('fin', { a: null }));
    await assertFails(renumber('dir', { a: null, auditId: 'aOldNumber' }));
    await assertFails(renumber('dir', { a: { action: 'receiptCancelled' } }));
    await assertFails(renumber('fin', { a: { targetId: 'pRec2-1' } }));
  });
});

// --- Lecture, suppression, numérotation ---------------------------------------

describe('Reçus : lecture et suppression', () => {
  it('dès un livre, même un autre : tous les reçus', async () => {
    for (const uid of ['dir', 'fin', 'cai', 'caiNo', 'int', 'intPast']) {
      await assertSucceeds(as(uid).doc(receiptPath('pRec-1')).get());
      await assertSucceeds(as(uid).collection(`${WS}/receipts`)
        .orderBy('createdAt', 'desc').limit(150).get());
    }
  });
  it('sans livre : refusée, sauf au Directeur', async () => {
    for (const uid of ['finNo', 'caiNone', 'intNone']) {
      for (const id of ['pRec-1', 'pOld-1', 'absent-1']) {
        await assertFails(as(uid).doc(receiptPath(id)).get());
      }
      const all = as(uid).collection(`${WS}/receipts`);
      await assertFails(all.orderBy('createdAt', 'desc').limit(150).get());
      await assertFails(all.where('sourceId', 'in', ['pRec']).get());
    }
  });
  it('fiche sans champ bookIds : refusée', async () => {
    await admin((db) => db.doc(memberPath('cai'))
      .update({ bookIds: FieldValue.delete() }));
    await assertFails(as('cai').doc(receiptPath('pRec-1')).get());
    await assertFails(as('cai').collection(`${WS}/receipts`).get());
  });
  it('refusée au révoqué, à l\'inconnu et sans connexion', async () => {
    for (const db of [as('rev'), as('revFin'), as('inconnu'), anon()]) {
      await assertFails(db.doc(receiptPath('pRec-1')).get());
      await assertFails(db.collection(`${WS}/receipts`).get());
    }
  });
  it('suppression refusée à tous', async () => {
    for (const uid of [...Object.keys(MEMBERS), 'inconnu']) {
      for (const id of ['pRec-1', 'pOld-1']) {
        await assertFails(as(uid).doc(receiptPath(id)).delete());
      }
    }
  });
  it('dernier numéro : lu par tout membre, écrit par deux rôles', async () => {
    const seed = (uid) => ({
      lastNumber: '0150/DR/RTC-MALI/2026', setByUid: uid, setAt: 1700000000000,
    });
    const doc = (db, type = 'receipt') => db.doc(`${WS}/numbering/${type}`);
    for (const uid of ['dir', 'fin']) {
      await assertSucceeds(doc(as(uid)).set(seed(uid)));
    }
    for (const uid of [
      'cai', 'caiNo', 'int', 'intPast', 'finNo', 'caiNone', 'intNone',
    ]) {
      await assertSucceeds(doc(as(uid)).get());
    }
    for (const uid of ['cai', 'int', 'rev', 'revFin']) {
      await assertFails(doc(as(uid)).set(seed(uid)));
      await assertFails(doc(as(uid), 'invoice').get());
    }
    for (const db of [as('rev'), as('inconnu'), anon()]) {
      await assertFails(doc(db).get());
    }
  });
});

// L'identifiant d'un reçu a toujours un tiret, celui d'un document jamais : un
// document ne peut donc pas se passer de fiche en comptant sur celle d'un reçu.
describe('Reçus : leur identifiant est fermé aux documents', () => {
  const invoice = (uid) => ({
    type: 'invoice', number: '9/2026', dateMs: DAY_MS, currency: 'USD',
    clientId: null, clientName: 'Client', lines: [{
      qtyHundredths: 100, unit: '', designation: 'Spot', unitPriceCents: 500,
    }],
    sections: [], title: '', subject: '', intro: '', validUntilMs: null,
    dueMs: null, discountCents: 0, showWords: true, footnote: '', deposit: '',
    delay: '', warranty: '', sourceDocId: null, status: 'pending',
    totalCents: 500, createdByUid: uid, createdByName: 'Nom',
    createdAsInterim: false, createdAt: 1700000000000, updatedAt: null,
    lastAuditId: 'aNew', rev: 1,
  });
  /** Ajoute à `batch` la facture `id` ; sa fiche seulement si `fiche`. */
  const addInvoice = (batch, uid, id, { fiche }) => {
    const db = as(uid);
    batch.set(db.doc(`${WS}/documents/${id}`), invoice(uid));
    if (fiche) batch.set(db.doc(fichePath(id)), ficheOf(invoice(uid)));
    return batch.set(
      db.doc(auditPath('aNew')),
      entry(uid, 'documentCreated', id, { bookId: null }),
    );
  };

  for (const uid of ['dir', 'fin']) {
    it(`${uid} : document \`pRec-1\` refusé, sur la fiche du reçu`, async () => {
      // La fiche du reçu est à la révision 1, celle que le document attend.
      assert.equal((await read(fichePath('pRec-1'))).rev, 1);
      await assertFails(addInvoice(
        as(uid).batch(), uid, 'pRec-1', { fiche: false },
      ).commit());
    });

    it(`${uid} : document refusé dans le lot du reçu`, () =>
      assertFails(addInvoice(
        issueBatch(uid), uid, 'pFree-1', { fiche: false },
      ).commit()));

    it(`${uid} : identifiant tiré par Firestore accepté, avec sa fiche`, async () => {
      const id = as(uid).collection(`${WS}/documents`).doc().id;
      await assertFails(addInvoice(
        as(uid).batch(), uid, id, { fiche: false },
      ).commit());
      await assertSucceeds(addInvoice(
        as(uid).batch(), uid, id, { fiche: true },
      ).commit());
    });
  }
});

// Lots des reçus, dans l'ordre : le Caissier émet pour un paiement ; le Chargé
// corrige le numéro ; le Directeur annule ; le Caissier émet le rang 2 ; il émet
// pour une entrée de caisse. Le même fichier est relu par le code Dart
// (test/rules_parity_test.dart).
describe('Reçus : les lots de receipt_batches.json', () => {
  const batches = JSON.parse(
    readFileSync(path.join(__dirname, 'receipt_batches.json'), 'utf8'),
  );
  const send = (uid, writes) => {
    const db = as(uid);
    const batch = db.batch();
    for (const { op, path: target, data } of writes) {
      batch[op](db.doc(target), Object.fromEntries(
        Object.entries(data).map(([k, v]) =>
          [k, v === '@serverTimestamp' ? FieldValue.serverTimestamp() : v]),
      ));
    }
    return batch.commit();
  };

  it('dans l\'ordre, tous passent, chacun en entier', async () => {
    const day = Date.UTC(2026, 11, 1);
    const by = { createdByName: 'Nom', createdAsInterim: false };
    await admin(async (db) => {
      await db.doc(payPath('payment1')).set(payment({
        ...by, docId: 'd1', docNumber: '145/DR/2026', dateMs: day,
        amountCents: 18000, creditCents: 18000,
      }));
      await db.doc(opPath('b1', 'operation1')).set(operation({
        ...by, date: day, amountCents: 5000,
      }));
    });
    assert.deepEqual(batches.map((b) => b.length), [3, 3, 3, 4, 2]);
    for (const [i, uid] of ['cai', 'fin', 'dir', 'cai', 'cai'].entries()) {
      // Il manque une écriture : refusé, sauf l'ancienne fiche (« remplacé »).
      for (const missing of batches[i]) {
        if (missing.data.status === 'replaced') continue;
        await assertFails(send(uid, batches[i].filter((w) => w !== missing)));
      }
      await assertSucceeds(send(uid, batches[i]));
    }
    const status = async (id) => (await read(fichePath(id))).status;
    assert.equal(await status('payment1-1'), 'replaced');
    assert.equal(await status('payment1-2'), 'valid');
    assert.equal(await status('operation1-1'), 'valid');
    assert.equal((await read(payPath('payment1'))).receiptId, 'payment1-2');
  });
});
