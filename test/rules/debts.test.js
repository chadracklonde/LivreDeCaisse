// Tests des règles des dettes et de leurs remboursements (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'un lot complet et bien
// formé, accepté tel quel (premier test de chaque groupe), dont une seule chose
// change : un refus ne peut donc pas venir d'un document mal formé.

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
const { INTERIM_CASES, interimCase } = require('./interim_cases.js');

const { FieldValue } = firebase.firestore;
const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const DATE = 19700 * DAY;
const WS = 'workspaces/wsA';
const MAX = 100000000000;
const bookPath = (b) => `${WS}/books/${b}`;
const debtPath = (b, id) => `${bookPath(b)}/debts/${id}`;
const linkPath = (b, op) => `${bookPath(b)}/debtPayments/${op}`;
const opPath = (b, op) => `${bookPath(b)}/operations/${op}`;
const auditPath = (id) => `${WS}/audit/${id}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1', 'bArch'] },
  finOther: { role: 'chargeFinances', bookIds: ['b2'] },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1'] },
  cai: { role: 'caissier', bookIds: ['b1', 'bArch'] },
  other: { role: 'caissier', bookIds: ['b2'] },
  none: { role: 'caissier' },
  rev: { role: 'caissier', status: 'revoked', bookIds: ['b1'] },
  intIn: { role: 'caissierInterim', bookIds: ['b1'], from: -HOUR, until: HOUR },
  intPast: { role: 'caissierInterim', bookIds: ['b1'], from: -2 * HOUR, until: -1000 },
  intFuture: { role: 'caissierInterim', bookIds: ['b1'], from: HOUR, until: 2 * HOUR },
};
const isInterim = (uid) => MEMBERS[uid]?.role === 'caissierInterim';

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

// --- Documents ----------------------------------------------------------------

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

const debt = (uid, over = {}) => ({
  side: 'receivable', party: 'Jean Fictif', clientId: 'c1', phone: '',
  description: 'Avance', currency: 'USD', amountCents: 10000, dateMs: DATE,
  dueMs: DATE + 30 * DAY, status: 'open', createdByUid: uid,
  createdByName: 'Nom', createdAt: 1700000000000, lastAuditId: null, rev: 1,
  ...over,
});

const operation = (uid, at, over = {}) => ({
  kind: 'in', title: 'Remboursement — Jean Fictif', currency: 'USD',
  amountCents: 3000, rateX100: 284550, date: DATE, categoryId: 'autre',
  note: '', status: 'active', createdByUid: uid, createdByName: 'Nom',
  createdAt: at, createdAsInterim: isInterim(uid), updatedAt: null,
  lastAuditId: null, hasAttachment: false, rev: 1, transferId: null,
  paymentId: null, toCurrency: null, toAmountCents: null, ...over,
});

const create = (uid, over = {}, { b = 'b1', id = 'dNew' } = {}) =>
  as(uid).doc(debtPath(b, id)).set(debt(uid, over));

/** Lot {dette, audit}. `d` modifie la dette, `entry` l'audit (`null` l'omet). */
function traced(uid, action, base, options = {}) {
  const { d = {}, entry = {}, b = 'b1', id = 'dIn', auditId = 'aNew' } = options;
  const db = as(uid);
  const batch = db.batch();
  batch.update(db.doc(debtPath(b, id)), {
    ...base, lastAuditId: auditId, rev: 2, ...d,
  });
  if (entry !== null) {
    batch.set(db.doc(auditPath(auditId)), {
      at: FieldValue.serverTimestamp(), uid, name: 'Nom',
      role: MEMBERS[uid].role, asInterim: isInterim(uid),
      action, bookId: b, targetId: id, detail: 'Dette', ...entry,
    });
  }
  return batch.commit();
}
const edit = (uid, options) =>
  traced(uid, 'debtEdited', { amountCents: 12000 }, options);
const cancel = (uid, options) =>
  traced(uid, 'debtCancelled', { status: 'cancelled' }, options);
const move = (uid, status, over = {}, { b = 'b1', id = 'dIn' } = {}) =>
  as(uid).doc(debtPath(b, id)).update({ status, rev: 2, ...over });

/**
 * Lot {opération, livre, rattachement}. `o` modifie l'opération, `p` le
 * rattachement, sans sa clé `omit` ; `withOp: false` n'écrit que lui.
 */
function repay(uid, options = {}) {
  const {
    o = {}, p = {}, b = 'b1', id = 'opNew', withOp = true, omit,
    at = isInterim(uid) ? Date.now() : 1700000000000,
  } = options;
  const db = as(uid);
  const batch = db.batch();
  if (withOp) {
    const op = operation(uid, at, o);
    const field = op.currency === 'USD' ? 'balanceUsdCents' : 'balanceCdfCents';
    batch.set(db.doc(opPath(b, id)), op);
    batch.update(db.doc(bookPath(b)), {
      [field]: FieldValue.increment(
        op.kind === 'in' ? op.amountCents : -op.amountCents,
      ),
      lastOpId: id,
    });
  }
  const link = { debtId: 'dIn', createdByUid: uid, createdAt: at, ...p };
  delete link[omit];
  batch.set(db.doc(linkPath(b, id)), link);
  return batch.commit();
}

async function read(docPath) {
  let data;
  await admin(async (db) => {
    data = (await db.doc(docPath).get()).data();
  });
  return data;
}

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
    await db.doc('config/app').set({ workspaceId: 'wsA' });
    await db.doc(WS).set({ name: 'Radio', ownerId: 'dir' });
    for (const [uid, m] of Object.entries(MEMBERS)) {
      await db.doc(`${WS}/members/${uid}`).set(member(m));
    }
    for (const b of ['b1', 'b2', 'bArch']) {
      await db.doc(bookPath(b)).set(book({ archived: b === 'bArch' }));
      await db.doc(debtPath(b, 'dIn')).set(debt('fin'));
      await db.doc(linkPath(b, 'opOld')).set({
        debtId: 'dIn', createdByUid: 'cai', createdAt: 1700000000000,
      });
    }
    for (const [id, over] of [
      ['dOut', { side: 'payable' }],
      ['dClosed', { status: 'closed' }],
      ['dCancelled', { status: 'cancelled', lastAuditId: 'aOld2' }],
    ]) {
      await db.doc(debtPath('b1', id)).set(debt('fin', over));
    }
    await db.doc(debtPath('b2', 'dElsewhere')).set(debt('fin'));
    // Opération déjà dans le livre, jamais rattachée.
    await db.doc(opPath('b1', 'opSeen'))
      .set(operation('cai', 1700000000000));
    // Entrée ancienne, pour la même dette : elle ne doit pas resservir.
    await db.doc(auditPath('aOld')).set({
      at: new Date(), uid: 'fin', name: 'Nom', role: 'chargeFinances',
      asInterim: false, action: 'debtEdited', bookId: 'b1', targetId: 'dIn',
      detail: '',
    });
  });
});

// --- Tests ------------------------------------------------------------------

describe('Dettes : lecture', () => {
  for (const [name, one, all] of [
    ['debts', debtPath('b1', 'dIn'), `${bookPath('b1')}/debts`],
    ['debtPayments', linkPath('b1', 'opOld'), `${bookPath('b1')}/debtPayments`],
  ]) {
    // Un intérimaire hors période garde ses livres en lecture.
    for (const uid of ['dir', 'fin', 'cai', 'intIn', 'intPast']) {
      it(`${name} : permise à ${uid}`, async () => {
        await assertSucceeds(as(uid).doc(one).get());
        await assertSucceeds(as(uid).collection(all).get());
      });
    }
    for (const uid of ['finOther', 'other', 'none', 'rev', 'revFin']) {
      it(`${name} : refusée à ${uid}`, async () => {
        await assertFails(as(uid).doc(one).get());
        await assertFails(as(uid).collection(all).get());
      });
    }
    it(`${name} : refusée sans compte`, () => assertFails(anon().doc(one).get()));
  }
});

describe('Dettes : création', () => {
  it('cas de base : le Chargé crée, le livre ne bouge pas', async () => {
    const before = await read(bookPath('b1'));
    await assertSucceeds(create('fin'));
    assert.deepEqual(await read(bookPath('b1')), before);
  });

  it('le Directeur crée aussi', () => assertSucceeds(create('dir')));

  it('à payer, en CDF, sans tiers du répertoire, échéance ni textes', () =>
    assertSucceeds(create('fin', {
      side: 'payable', currency: 'CDF', amountCents: MAX, clientId: null,
      description: '', dueMs: null,
    })));

  it('les plus longs textes, échéance le jour même', () =>
    assertSucceeds(create('fin', {
      party: 'x'.repeat(120), phone: '1'.repeat(32),
      description: 'x'.repeat(300), amountCents: 1, dueMs: DATE,
    })));

  for (const uid of ['cai', 'intIn', 'finOther', 'none', 'revFin']) {
    it(`refusée pour ${uid}`, () => assertFails(create(uid)));
  }

  it('refusée sans compte', () =>
    assertFails(anon().doc(debtPath('b1', 'dNew')).set(debt('fin'))));

  it('refusée sur un livre archivé ou absent', async () => {
    await assertFails(create('fin', {}, { b: 'bArch' }));
    await assertFails(create('dir', {}, { b: 'bArch' }));
    await assertFails(create('dir', {}, { b: 'inconnu' }));
  });

  it('refusée : identifiant inutilisable par un remboursement', () =>
    assertFails(create('fin', {}, { id: 'd.1' })));

  const REFUSED = {
    'montant nul': { amountCents: 0 },
    'montant négatif': { amountCents: -1 },
    'montant énorme': { amountCents: MAX + 1 },
    'montant non entier': { amountCents: 10.5 },
    'montant en texte': { amountCents: '10000' },
    'clé en trop': { autre: true },
    'statut « closed »': { status: 'closed' },
    'statut « cancelled »': { status: 'cancelled' },
    'statut inconnu': { status: 'autre' },
    'révision 0': { rev: 0 },
    'révision 2': { rev: 2 },
    'auteur d\'un autre': { createdByUid: 'dir' },
    'nom d\'un autre': { createdByName: 'Autre' },
    'sens inconnu': { side: 'in' },
    'devise inconnue': { currency: 'EUR' },
    'tiers vide': { party: '' },
    'tiers trop long': { party: 'x'.repeat(121) },
    'tiers du répertoire mal formé': { clientId: 'a/b' },
    'téléphone trop long': { phone: '1'.repeat(33) },
    'téléphone nul': { phone: null },
    'description trop longue': { description: 'x'.repeat(301) },
    'date hors minuit': { dateMs: DATE + 1 },
    'date nulle': { dateMs: null },
    'échéance hors minuit': { dueMs: DATE + DAY + 1 },
    'échéance avant la date': { dueMs: DATE - DAY },
    'heure de saisie absente': { createdAt: null },
    'entrée d\'audit renseignée': { lastAuditId: 'aOld' },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(create('fin', over)));
  }

  it('refusée : clé manquante', async () => {
    for (const key of Object.keys(debt('fin'))) {
      const data = debt('fin');
      delete data[key];
      await assertFails(as('fin').doc(debtPath('b1', 'dNew')).set(data));
    }
  });

  it('ne remplace pas une dette existante', () =>
    assertFails(create('fin', { party: 'Autre' }, { id: 'dIn' })));
});

describe('Dettes : correction', () => {
  it('cas de base : le Chargé corrige, au journal', async () => {
    await assertSucceeds(edit('fin'));
    const d = await read(debtPath('b1', 'dIn'));
    assert.deepEqual([d.amountCents, d.rev, d.lastAuditId], [12000, 2, 'aNew']);
    assert.equal((await read(auditPath('aNew'))).action, 'debtEdited');
  });

  it('le Directeur corrige tout le reste', () =>
    assertSucceeds(edit('dir', {
      d: {
        party: 'Autre', clientId: null, phone: '1', description: '',
        dateMs: DATE - DAY, dueMs: null,
      },
    })));

  it('une dette classée se corrige et reste classée', () =>
    assertSucceeds(edit('fin', { id: 'dClosed' })));

  for (const uid of ['cai', 'intIn', 'finOther', 'none', 'revFin']) {
    it(`refusée pour ${uid}`, () => assertFails(edit(uid)));
  }

  const REFUSED = {
    'sans entrée d\'audit': { entry: null },
    'ancienne entrée d\'audit': { auditId: 'aOld', entry: null },
    'entrée d\'une autre dette': { entry: { targetId: 'dOut' } },
    'entrée d\'un autre livre': { entry: { bookId: 'b2' } },
    'entrée d\'une autre action': { entry: { action: 'debtCancelled' } },
    'révision inchangée': { d: { rev: 1 } },
    'révision sautée': { d: { rev: 3 } },
    'autre côté': { d: { side: 'payable' } },
    'autre devise': { d: { currency: 'CDF' } },
    'autre auteur': { d: { createdByUid: 'dir' } },
    'autre nom d\'auteur': { d: { createdByName: 'Autre' } },
    'autre heure de saisie': { d: { createdAt: 1700000000001 } },
    'classée en même temps': { d: { status: 'closed' } },
    'annulée en même temps': { d: { status: 'cancelled' } },
    'montant nul': { d: { amountCents: 0 } },
    'tiers vide': { d: { party: '' } },
    'échéance avant la date': { d: { dueMs: DATE - DAY } },
    'clé en trop': { d: { autre: true } },
    'dette annulée': { id: 'dCancelled' },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(edit('fin', options)));
  }
});

describe('Dettes : annulation', () => {
  it('cas de base : le Chargé annule, au journal', async () => {
    await assertSucceeds(cancel('fin'));
    assert.equal((await read(debtPath('b1', 'dIn'))).status, 'cancelled');
  });

  it('le Directeur annule, même une dette classée', async () => {
    await assertSucceeds(cancel('dir'));
    await assertSucceeds(cancel('dir', { id: 'dClosed', auditId: 'aNew2' }));
  });

  for (const uid of ['cai', 'intIn', 'finOther', 'none', 'revFin']) {
    it(`refusée pour ${uid}`, () => assertFails(cancel(uid)));
  }

  const REFUSED = {
    'sans entrée d\'audit': { entry: null },
    'entrée d\'une autre action': { entry: { action: 'debtEdited' } },
    'entrée d\'un autre livre': { entry: { bookId: 'b2' } },
    'révision inchangée': { d: { rev: 1 } },
    'montant changé en même temps': { d: { amountCents: 1 } },
    'déjà annulée': { id: 'dCancelled' },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(cancel('fin', options)));
  }
});

describe('Dettes : classer et rouvrir', () => {
  for (const uid of ['fin', 'dir']) {
    it(`${uid} classe puis rouvre, sans journal`, async () => {
      await assertSucceeds(move(uid, 'closed'));
      await assertSucceeds(move(uid, 'open', { rev: 3 }));
    });
  }

  for (const uid of ['cai', 'intIn', 'finOther', 'none', 'revFin']) {
    it(`refusé pour ${uid}`, () => assertFails(move(uid, 'closed')));
  }

  const REFUSED = {
    'statut inchangé': ['open'],
    'annulée sans journal': ['cancelled'],
    'statut inconnu': ['autre'],
    'révision inchangée': ['closed', { rev: 1 }],
    'révision sautée': ['closed', { rev: 3 }],
    'montant changé en même temps': ['closed', { amountCents: 1 }],
    'entrée d\'audit renseignée': ['closed', { lastAuditId: 'aOld' }],
    'dette annulée rouverte': ['open', {}, { id: 'dCancelled' }],
    'dette annulée classée': ['closed', {}, { id: 'dCancelled' }],
  };
  for (const [name, args] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, () => assertFails(move('fin', ...args)));
  }
});

it('Dettes : suppression toujours refusée', async () => {
  for (const uid of ['dir', 'fin', 'cai']) {
    for (const id of ['dIn', 'dCancelled']) {
      await assertFails(as(uid).doc(debtPath('b1', id)).delete());
    }
  }
});

describe('Remboursements', () => {
  it('cas de base : le Caissier encaisse, la dette ne bouge pas', async () => {
    const before = await read(debtPath('b1', 'dIn'));
    await assertSucceeds(repay('cai'));
    assert.deepEqual(await read(debtPath('b1', 'dIn')), before);
    assert.equal((await read(bookPath('b1'))).balanceUsdCents, 13000);
  });

  for (const uid of ['dir', 'fin', 'intIn']) {
    it(`${uid} rembourse aussi`, () => assertSucceeds(repay(uid)));
  }

  it('une dette à payer sort de la caisse', () =>
    assertSucceeds(repay('cai', { o: { kind: 'out' }, p: { debtId: 'dOut' } })));

  for (const uid of ['other', 'finOther', 'none', 'rev', 'revFin', 'intPast', 'intFuture']) {
    it(`refusé pour ${uid}`, () => assertFails(repay(uid)));
  }

  for (const c of INTERIM_CASES) {
    it(`intérim, ${c.name} : ${c.ok ? 'accepté' : 'refusé'}`, async () => {
      const { member: fields, at } = interimCase(c);
      await admin((db) => db.doc(`${WS}/members/intIn`).update(fields));
      await (c.ok ? assertSucceeds : assertFails)(repay('intIn', { at }));
    });
  }

  const REFUSED = {
    'entrée pour une dette à payer': { p: { debtId: 'dOut' } },
    'sortie pour une dette à encaisser': { o: { kind: 'out' } },
    'autre devise': { o: { currency: 'CDF' } },
    'dette classée': { p: { debtId: 'dClosed' } },
    'dette annulée': { p: { debtId: 'dCancelled' } },
    'dette d\'un autre livre': { p: { debtId: 'dElsewhere' } },
    'dette inventée': { p: { debtId: 'inconnue' } },
    'identifiant de dette mal formé': { p: { debtId: 'x/../dIn' } },
    'identifiant de dette absent': { p: { debtId: null } },
    'au nom d\'un autre': { p: { createdByUid: 'fin' } },
    'heure différente de l\'opération': { p: { createdAt: 1700000000001 } },
    'clé en trop': { p: { autre: 1 } },
    'livre archivé': { b: 'bArch' },
    'opération absente': { withOp: false },
    'opération déjà existante': { withOp: false, id: 'opSeen' },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, () => assertFails(repay('cai', options)));
  }

  // L'opération est ici correcte, et son lot complet : seul le rattachement
  // est en faute.
  it('refusé : jambe d\'un transfert ou d\'un paiement de facture', async () => {
    const db = as('cai');
    const at = 1700000000000;
    const link = (batch) => batch.set(db.doc(linkPath('b1', 'opNew')), {
      debtId: 'dOut', createdByUid: 'cai', createdAt: at,
    });
    const send = () => db.batch()
      .set(db.doc(`${WS}/transfers/tNew`), {
        fromBookId: 'b1', fromBookName: 'Caisse', toBookId: 'b2',
        toBookName: 'Studio', currency: 'USD', amountCents: 3000, note: '',
        status: 'sent', sentByUid: 'cai', sentByName: 'Nom', sentAtMs: at,
        sendOpId: 'opNew', receiveOpId: null, receivedByUid: null,
        receivedByName: null, receivedAtMs: null, cancelOpId: null,
        cancelledByUid: null, cancelledByName: null, cancelledAtMs: null,
      })
      .set(db.doc(opPath('b1', 'opNew')), operation('cai', at, {
        kind: 'out', title: 'Transfert vers Studio', transferId: 'tNew',
      }))
      .update(db.doc(bookPath('b1')), {
        balanceUsdCents: FieldValue.increment(-3000), lastOpId: 'opNew',
      });
    await assertFails(link(send()).commit());
    await assertSucceeds(send().commit());

    await admin((a) => a.doc(`${WS}/documents/dInv`).set({
      type: 'invoice', status: 'pending', currency: 'USD', number: '1/2026',
      clientId: null,
    }));
    const collect = () => db.batch()
      .set(db.doc(`${WS}/payments/pNew`), {
        docId: 'dInv', docNumber: '1/2026', clientId: null, payer: '',
        bookId: 'b1', method: 'cash', currency: 'USD', amountCents: 3000,
        creditCurrency: 'USD', creditCents: 3000, rateX100: 284550,
        dateMs: DATE, note: '', opId: 'opPay', createdByUid: 'cai',
        createdByName: 'Nom', createdAsInterim: false, createdAt: at,
        status: 'active', cancelOpId: null, cancelReason: null,
        cancelledByUid: null, cancelledByName: null, cancelledAtMs: null,
        cancelledAsInterim: null, cancelStampedAt: null,
        excessAcceptedCents: null, excessAcceptedByUid: null,
        excessAcceptedByName: null, excessAcceptedAtMs: null, receiptId: null,
      })
      .set(db.doc(opPath('b1', 'opPay')), operation('cai', at, {
        title: 'Paiement facture 1/2026', categoryId: 'ventesRecettes',
        paymentId: 'pNew',
      }))
      .update(db.doc(bookPath('b1')), {
        balanceUsdCents: FieldValue.increment(3000), lastOpId: 'opPay',
      });
    await assertFails(collect().set(db.doc(linkPath('b1', 'opPay')), {
      debtId: 'dIn', createdByUid: 'cai', createdAt: at,
    }).commit());
    await assertSucceeds(collect().commit());
  });

  it('refusé : clé manquante', async () => {
    for (const key of ['debtId', 'createdByUid', 'createdAt']) {
      await assertFails(repay('cai', { omit: key }));
    }
  });

  it('ne se modifie ni ne se supprime', async () => {
    for (const uid of ['dir', 'fin', 'cai']) {
      const link = as(uid).doc(linkPath('b1', 'opOld'));
      await assertFails(link.update({ debtId: 'dOut' }));
      await assertFails(link.delete());
    }
  });
});

// Le plus grand document valide, par l'appelant le plus coûteux : l'ajout d'une
// condition aux règles peut le refuser en dépassant 1000 expressions par requête.
describe('Dettes : les plus grands lots passent', () => {
  const displayName = 'x'.repeat(100);
  const bookIds = [...Array.from({ length: 30 }, (_, i) => `z${i}`), 'b1'];

  for (const [name, { from, until }] of Object.entries({
    'en période': { from: -20 * DAY, until: DAY },
    'en délai de grâce': { from: -20 * DAY, until: -DAY },
  })) {
    it(`remboursement d'un intérimaire ${name}`, async () => {
      await admin((db) => db.doc(`${WS}/members/intIn`).set({
        ...member({ role: 'caissierInterim', bookIds, from, until }),
        displayName, interimGraceDays: 30,
      }));
      await assertSucceeds(repay('intIn', {
        at: Date.now() - 2 * DAY,
        o: {
          title: 'x'.repeat(120), note: 'x'.repeat(500),
          createdByName: displayName,
        },
      }));
    });
  }

  it('création et correction par le Chargé', async () => {
    await admin((db) => db.doc(`${WS}/members/fin`).set({
      ...member({ role: 'chargeFinances', bookIds }), displayName,
    }));
    const texts = {
      party: 'x'.repeat(120), phone: '1'.repeat(32),
      description: 'x'.repeat(300), clientId: 'x'.repeat(128),
    };
    await assertSucceeds(create('fin', { ...texts, createdByName: displayName }));
    await assertSucceeds(edit('fin', {
      id: 'dNew', d: { amountCents: MAX },
      entry: { name: displayName, detail: 'x'.repeat(300) },
    }));
  });
});

describe('Dettes : les lots du dépôt Dart', () => {
  // Écrits par debt_repository_test.dart, dans l'ordre.
  const batches = JSON.parse(
    readFileSync(path.join(__dirname, 'debt_batches.json'), 'utf8'),
  );
  const AUTHORS = ['fin', 'fin', 'cai', 'fin', 'dir', 'dir', 'fin', 'fin', 'cai'];
  const decode = (value) => {
    if (value === '@serverTimestamp') return FieldValue.serverTimestamp();
    if (value?.['@increment'] !== undefined) {
      return FieldValue.increment(value['@increment']);
    }
    return value;
  };
  const send = (uid, writes) => {
    const db = as(uid);
    const batch = db.batch();
    for (const { op, path: target, data } of writes) {
      batch[op](db.doc(target), Object.fromEntries(
        Object.entries(data).map(([k, v]) => [k, decode(v)]),
      ));
    }
    return batch.commit();
  };

  it('dans l\'ordre, tous passent, un remboursement en entier', async () => {
    assert.deepEqual(batches.map((b) => b.length), [1, 2, 3, 1, 1, 1, 2, 1, 3]);
    for (const [i, writes] of batches.entries()) {
      await assertSucceeds(send(AUTHORS[i], writes));
    }
    assert.equal((await read(debtPath('b1', 'debt1'))).status, 'open');
    assert.equal((await read(debtPath('b1', 'debt2'))).status, 'cancelled');
    assert.equal((await read(linkPath('b1', 'operation1'))).debtId, 'debt1');
    assert.equal((await read(bookPath('b1'))).balanceUsdCents, 10000);
  });
});
