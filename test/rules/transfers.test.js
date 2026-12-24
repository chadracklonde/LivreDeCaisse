// Tests des règles des transferts entre livres (firestore.rules).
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
const WS = 'workspaces/wsA';
const bookPath = (b) => `${WS}/books/${b}`;
const opPath = (b, id) => `${bookPath(b)}/operations/${id}`;
const transferPath = (id) => `${WS}/transfers/${id}`;
const auditPath = (id) => `${WS}/audit/${id}`;

/** b1 : source ; b2 : destination ; b3 : autre livre ; bArch : archivé. */
const BOOKS = ['b1', 'b2', 'b3', 'bArch'];

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1', 'b2', 'bArch'] },
  finTo: { role: 'chargeFinances', bookIds: ['b2'] },
  both: { role: 'caissier', bookIds: ['b1', 'b2', 'bArch'] },
  src: { role: 'caissier', bookIds: ['b1'] },
  dst: { role: 'caissier', bookIds: ['b2'] },
  other: { role: 'caissier', bookIds: ['b3'] },
  none: { role: 'caissier' },
  finNone: { role: 'chargeFinances' },
  intNone: { role: 'caissierInterim', from: -HOUR, until: HOUR },
  rev: { role: 'caissier', status: 'revoked', bookIds: ['b1', 'b2'] },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1', 'b2'] },
  intIn: { role: 'caissierInterim', bookIds: ['b1', 'b2'], from: -HOUR, until: HOUR },
  intPast: { role: 'caissierInterim', bookIds: ['b1', 'b2'], from: -2 * HOUR, until: -1000 },
  intFuture: { role: 'caissierInterim', bookIds: ['b1', 'b2'], from: HOUR, until: 2 * HOUR },
};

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

// --- Documents, comme les écrit lib/data/transfer_repository.dart -----------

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

/** Heure de saisie : un intérimaire saisit dans sa période, donc maintenant. */
const writtenAt = (uid, at = 1700000000000) =>
  MEMBERS[uid]?.role === 'caissierInterim' ? Date.now() : at;

const transfer = (uid, over = {}) => ({
  fromBookId: 'b1', fromBookName: 'Caisse', toBookId: 'b2',
  toBookName: 'Studio', currency: 'USD', amountCents: 1000, note: 'Achat',
  status: 'sent', sentByUid: uid, sentByName: 'Nom', sentAtMs: writtenAt(uid),
  sendOpId: 'opSend', receiveOpId: null, receivedByUid: null,
  receivedByName: null, receivedAtMs: null, cancelOpId: null,
  cancelledByUid: null, cancelledByName: null, cancelledAtMs: null, ...over,
});

const operation = (uid, over = {}) => ({
  kind: 'in', title: 'Vente', currency: 'USD', amountCents: 1000,
  rateX100: 284550, date: 1700006400000, categoryId: 'autre', note: 'Achat',
  status: 'active', createdByUid: uid, createdByName: 'Nom',
  createdAt: writtenAt(uid),
  createdAsInterim: MEMBERS[uid]?.role === 'caissierInterim',
  updatedAt: null, lastAuditId: null, hasAttachment: false, rev: 1,
  transferId: null, paymentId: null, toCurrency: null, toAmountCents: null,
  ...over,
});

/** Mouvement exact d'un livre pour l'opération `op`. */
function moveOf(op, id) {
  const cents = op.kind === 'in' ? op.amountCents : -op.amountCents;
  const key = op.currency === 'CDF' ? 'balanceCdfCents' : 'balanceUsdCents';
  const move = { lastOpId: id, [key]: FieldValue.increment(cents) };
  if (op.kind === 'exchange') {
    const to = op.toCurrency === 'CDF' ? 'balanceCdfCents' : 'balanceUsdCents';
    move[to] = FieldValue.increment(op.toAmountCents);
  }
  return move;
}

// --- Lots -------------------------------------------------------------------
//
// `t` et `op` modifient le transfert et la jambe ; `null` en omet un. `b` est
// le livre de la jambe, `move` remplace le mouvement (`null` l'omet), `id` est
// l'identifiant de la jambe.

function legWrites(db, batch, uid, { b, id, op, base, move }) {
  if (op !== null) {
    const data = operation(uid, { ...base, ...op });
    batch.set(db.doc(opPath(b, id)), data);
    if (move === undefined) move = moveOf(data, id);
  }
  if (move) batch.update(db.doc(bookPath(b)), move);
}

function sendBatch(uid, options = {}) {
  const { t = {}, op = {}, tId = 'tNew', id = 'opNew', b = 'b1', move } = options;
  const db = as(uid);
  const batch = db.batch();
  const doc = transfer(uid, { sendOpId: id, ...t });
  if (t !== null) batch.set(db.doc(transferPath(tId)), doc);
  legWrites(db, batch, uid, {
    b, id, op, move,
    base: {
      kind: 'out', title: `Transfert vers ${doc.toBookName}`, transferId: tId,
      currency: doc.currency, amountCents: doc.amountCents,
    },
  });
  return batch;
}
const send = (uid, options) => sendBatch(uid, options).commit();

function receiveBatch(uid, options = {}) {
  const { t = {}, op = {}, tId = 'tSent', id = 'opNew', b = 'b2', move } = options;
  const db = as(uid);
  const batch = db.batch();
  if (t !== null) {
    batch.update(db.doc(transferPath(tId)), {
      status: 'received', receiveOpId: id, receivedByUid: uid,
      receivedByName: 'Nom', receivedAtMs: writtenAt(uid, 1700000000002), ...t,
    });
  }
  legWrites(db, batch, uid, {
    b, id, op, move,
    base: { title: 'Transfert depuis Caisse', transferId: tId },
  });
  return batch;
}
const receive = (uid, options) => receiveBatch(uid, options).commit();

function cancelBatch(uid, options = {}) {
  const { t = {}, op = {}, tId = 'tSent', id = 'opNew', b = 'b1', move } = options;
  const { entry = {}, auditId = id } = options;
  const db = as(uid);
  const batch = db.batch();
  if (t !== null) {
    batch.update(db.doc(transferPath(tId)), {
      status: 'cancelled', cancelOpId: id, cancelledByUid: uid,
      cancelledByName: 'Nom', cancelledAtMs: 1700000000002, ...t,
    });
  }
  legWrites(db, batch, uid, {
    b, id, op, move,
    base: { title: 'Annulation du transfert vers Studio', transferId: tId },
  });
  if (entry !== null) {
    batch.set(db.doc(auditPath(auditId)), {
      at: FieldValue.serverTimestamp(), uid, name: 'Nom',
      role: MEMBERS[uid].role, asInterim: false, action: 'transferCancelled',
      bookId: 'b1', targetId: tId, detail: 'Transfert annulé', ...entry,
    });
  }
  return batch;
}
const cancel = (uid, options) => cancelBatch(uid, options).commit();

// --- États ------------------------------------------------------------------

async function balances() {
  const out = {};
  await admin(async (db) => {
    for (const b of ['b1', 'b2']) {
      const data = (await db.doc(bookPath(b)).get()).data();
      out[b] = [data.balanceUsdCents, data.balanceCdfCents];
    }
  });
  return out;
}
const START = { b1: [10000, 20000], b2: [10000, 20000] };

async function stored(id) {
  let data;
  await admin(async (db) => {
    data = (await db.doc(transferPath(id)).get()).data();
  });
  return data;
}

const setBook = (b, over) => admin((db) => db.doc(bookPath(b)).update(over));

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
    for (const b of BOOKS) {
      await db.doc(bookPath(b)).set(book({ archived: b === 'bArch' }));
    }
    // tSent attend sa réception ; tDone et tGone sont finis.
    const done = {
      status: 'received', sendOpId: 'opSend2', receiveOpId: 'opRecv',
      receivedByUid: 'dst', receivedByName: 'Nom', receivedAtMs: 1700000000001,
    };
    const gone = {
      status: 'cancelled', sendOpId: 'opSend3', cancelOpId: 'opCancel',
      cancelledByUid: 'fin', cancelledByName: 'Nom', cancelledAtMs: 1700000000001,
    };
    await db.doc(transferPath('tSent')).set(transfer('src'));
    await db.doc(transferPath('tDone')).set(transfer('src', done));
    await db.doc(transferPath('tGone')).set(transfer('src', gone));
    for (const [b, id, transferId, kind] of [
      ['b1', 'opSend', 'tSent', 'out'], ['b1', 'opSend2', 'tDone', 'out'],
      ['b2', 'opRecv', 'tDone', 'in'], ['b1', 'opSend3', 'tGone', 'out'],
      ['b1', 'opCancel', 'tGone', 'in'], ['b1', 'opPlain', null, 'in'],
    ]) {
      await db.doc(opPath(b, id)).set(operation('src', { transferId, kind }));
    }
  });
});

// --- Tests ------------------------------------------------------------------

describe('Transferts : envoi', () => {
  it('cas de base : le livre source baisse, rien d\'autre ne bouge', async () => {
    await assertSucceeds(send('both'));
    assert.deepEqual(await balances(), { ...START, b1: [9000, 20000] });
  });

  it('en francs, seul le solde en francs bouge', async () => {
    await assertSucceeds(send('both', { t: { currency: 'CDF' } }));
    assert.deepEqual(await balances(), { ...START, b1: [10000, 19000] });
  });

  it('Directeur, Chargé, Caissier et intérimaire en période : oui', async () => {
    for (const uid of ['dir', 'fin', 'both', 'intIn']) {
      await assertSucceeds(send(uid, { tId: `t-${uid}`, id: `op-${uid}` }));
    }
  });

  it('sans accès au livre destination, l\'envoi est permis', async () => {
    await assertSucceeds(send('src'));
  });

  it('sans accès au livre source, révoqué, hors période, inconnu : non', async () => {
    for (const uid of [
      'dst', 'finTo', 'other', 'none', 'rev', 'revFin', 'intPast', 'intFuture',
      'stranger',
    ]) {
      await assertFails(send(uid));
    }
    assert.deepEqual(await balances(), START);
  });

  it('au nom d\'un autre : refusé', async () => {
    await assertFails(send('both', { t: { sentByUid: 'src' } }));
    await assertFails(send('both', { op: { createdByUid: 'src' } }));
  });

  it('livre source = livre destination : refusé', async () => {
    await assertFails(send('both', { t: { toBookId: 'b1' } }));
    await assertFails(
      send('both', { t: { fromBookId: 'b2' }, b: 'b2' }),
    );
  });

  it('livre destination archivé ou inexistant : refusé', async () => {
    for (const uid of ['both', 'dir']) {
      await assertFails(send(uid, { t: { toBookId: 'bArch' } }));
      await assertFails(send(uid, { t: { toBookId: 'bAbsent' } }));
    }
    await setBook('bArch', { archived: false });
    await assertSucceeds(send('both', { t: { toBookId: 'bArch' } }));
  });

  it('livre source archivé ou inexistant : refusé', async () => {
    for (const from of ['bArch', 'bAbsent']) {
      await assertFails(send('dir', { t: { fromBookId: from }, b: from }));
    }
  });

  it('montant nul, négatif, trop grand ou non entier : refusé', async () => {
    for (const amountCents of [0, -1000, 100000000001, 10.5, '1000', null]) {
      await assertFails(
        send('both', { t: { amountCents }, move: {
          lastOpId: 'opNew',
          balanceUsdCents: FieldValue.increment(-Number(amountCents)),
        } }),
      );
    }
    await assertSucceeds(send('both', { t: { amountCents: 100000000000 } }));
  });

  it('devise inconnue : refusée', async () => {
    for (const currency of ['EUR', 'usd', '', null]) {
      await assertFails(
        send('both', { t: { currency }, move: moveOf(
          { kind: 'out', currency: 'USD', amountCents: 1000 }, 'opNew',
        ) }),
      );
    }
  });

  it('champ hors bornes, absent ou en trop : refusé', async () => {
    for (const t of [
      { note: 'x'.repeat(501) }, { note: null }, { fromBookName: '' },
      { fromBookName: 'x'.repeat(61) }, { toBookName: '' },
      { toBookName: 'x'.repeat(61) }, { sentByName: '' },
      { sentAtMs: 0 }, { sentAtMs: null }, { sentAtMs: 4102444800000 },
      { extra: 1 },
    ]) {
      const op = t.note === undefined ? {} : { note: t.note };
      await assertFails(send('both', { t, op }));
    }
    for (const key of Object.keys(transfer('both'))) {
      const batch = sendBatch('both', { t: null });
      const rest = transfer('both', { sendOpId: 'opNew' });
      delete rest[key];
      batch.set(as('both').doc(transferPath('tNew')), rest);
      await assertFails(batch.commit());
    }
  });

  it('un transfert naît « envoyé », sans trace de réception ni d\'annulation', async () => {
    for (const t of [
      { status: 'received' }, { status: 'cancelled' }, { status: 'autre' },
      { receiveOpId: 'x' }, { receivedByUid: 'both' }, { receivedByName: 'N' },
      { receivedAtMs: 1 }, { cancelOpId: 'x' }, { cancelledByUid: 'both' },
      { cancelledByName: 'N' }, { cancelledAtMs: 1 },
    ]) {
      await assertFails(send('both', { t }));
    }
  });

  it('un transfert sans sa jambe, ou sans mouvement du livre : refusé', async () => {
    await assertFails(send('both', { op: null }));
    await assertFails(send('dir', { op: null }));
    await assertFails(send('both', { move: null }));
    await assertFails(send('both', { move: { lastOpId: 'opNew' } }));
  });

  it('un transfert ne s\'appuie pas sur une opération déjà là', async () => {
    for (const sendOpId of ['opSend', 'opPlain', 'opAbsent']) {
      await assertFails(send('dir', { t: { sendOpId }, op: null }));
      await assertFails(send('dir', { t: { sendOpId } }));
    }
    await assertFails(send('dir', { op: null, id: 'opSend', tId: 'tSent2' }));
  });

  it('un transfert existant n\'est ni réécrit ni renvoyé', async () => {
    for (const tId of ['tSent', 'tDone', 'tGone']) {
      await assertFails(send('dir', { tId }));
      await assertFails(send('both', { tId }));
    }
  });
});

describe('Transferts : jambe forgée à l\'envoi', () => {
  it('jambe sans transfert dans le même lot : refusée', async () => {
    for (const uid of ['both', 'dir']) {
      await assertFails(send(uid, { t: null }));
      // Le transfert existe déjà, en attente ou fini.
      for (const tId of ['tSent', 'tDone', 'tGone']) {
        await assertFails(send(uid, { t: null, tId }));
        await assertFails(receive(uid, { t: null, tId }));
        await assertFails(cancel('fin', { t: null, tId }));
      }
      // Même identifiant d'opération que celle nommée par le transfert.
      await assertFails(send(uid, { t: null, tId: 'tSent', id: 'opSend', b: 'b3' }));
    }
  });

  it('contenu de la jambe différent du transfert : refusé', async () => {
    for (const op of [
      { amountCents: 999 }, { amountCents: 1001 }, { currency: 'CDF' },
      { kind: 'in' }, { categoryId: 'fournitures' }, { note: 'Autre' },
      { title: 'Vente' }, { title: 'Transfert vers Caisse' },
      { hasAttachment: true }, { transferId: 't2' }, { transferId: 'tSent' },
      { transferId: null }, { transferId: '' }, { transferId: 1 },
      { transferId: 'x'.repeat(200) }, { transferId: 'tNew/a/b' },
      { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 5 },
      { status: 'deleted' }, { rev: 2 },
    ]) {
      await assertFails(send('both', { op }));
      await assertFails(send('dir', { op }));
    }
  });

  it('identifiant de transfert hors format : refusé même s\'il concorde', async () => {
    for (const tId of ['x'.repeat(129), 'a b', 'a.b', 'é']) {
      await assertFails(send('both', { tId }));
    }
  });

  it('jambe dans un autre livre que le livre source : refusée', async () => {
    for (const b of ['b2', 'b3']) await assertFails(send('dir', { b }));
    await assertFails(send('both', { b: 'b2' }));
  });

  it('deux jambes pour un seul transfert : refusé', async () => {
    const batch = sendBatch('dir');
    const db = as('dir');
    const extra = operation('dir', {
      kind: 'out', title: 'Transfert vers Studio', transferId: 'tNew',
    });
    // Dans un autre livre, puis en entrée dans le livre destination.
    batch
      .set(db.doc(opPath('b3', 'opNew')), extra)
      .update(db.doc(bookPath('b3')), moveOf(extra, 'opNew'));
    await assertFails(batch.commit());
    const both = sendBatch('dir');
    const entry = { ...extra, kind: 'in', title: 'Transfert depuis Caisse' };
    both
      .set(db.doc(opPath('b2', 'opIn')), entry)
      .update(db.doc(bookPath('b2')), moveOf(entry, 'opIn'));
    await assertFails(both.commit());
    assert.deepEqual(await balances(), START);
  });

  it('deux transferts pour une seule jambe : refusé', async () => {
    const batch = sendBatch('dir');
    batch.set(
      as('dir').doc(transferPath('tNew2')), transfer('dir', { sendOpId: 'opNew' }),
    );
    await assertFails(batch.commit());
  });

  it('une saisie ordinaire, sans lien, passe toujours', async () => {
    await assertSucceeds(
      send('both', { t: null, op: { transferId: null, title: 'Achat' } }),
    );
  });
});

describe('Transferts : réception', () => {
  it('cas de base : le livre destination monte du même montant', async () => {
    await assertSucceeds(receive('dst'));
    assert.deepEqual(await balances(), { ...START, b2: [11000, 20000] });
    assert.equal((await stored('tSent')).status, 'received');
  });

  it('Directeur, Chargé, Caissier et intérimaire en période : oui', async () => {
    for (const uid of ['dir', 'fin', 'finTo', 'both', 'intIn']) {
      const tId = `t-${uid}`;
      await admin((db) => db.doc(transferPath(tId)).set(transfer('src')));
      await assertSucceeds(receive(uid, { tId, id: `op-${uid}` }));
    }
  });

  it('sans accès au livre destination, révoqué ou inconnu : non', async () => {
    for (const uid of ['src', 'other', 'none', 'rev', 'revFin', 'stranger']) {
      await assertFails(receive(uid));
    }
    assert.deepEqual(await balances(), START);
  });

  it('intérim fini ou pas commencé : non ; un autre membre le peut', async () => {
    await assertFails(receive('intPast'));
    await assertFails(receive('intFuture'));
    await assertSucceeds(receive('dst'));
  });

  it('deux réceptions : la seconde est refusée en bloc', async () => {
    // Préparées toutes deux quand le transfert était en attente.
    const first = receiveBatch('dst', { id: 'opA' });
    const second = receiveBatch('both', { id: 'opB' });
    await assertSucceeds(first.commit());
    await assertFails(second.commit());
    assert.deepEqual(await balances(), { ...START, b2: [11000, 20000] });
    assert.equal((await stored('tSent')).receiveOpId, 'opA');
    // Avec la même jambe non plus.
    await assertFails(receive('dst', { id: 'opA' }));
  });

  it('deux réceptions en même temps : une seule passe', async () => {
    const results = await Promise.allSettled([
      receive('dst', { id: 'opA' }), receive('both', { id: 'opB' }),
    ]);
    assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1);
    assert.deepEqual(await balances(), { ...START, b2: [11000, 20000] });
  });

  it('transfert déjà reçu, annulé ou absent : refusé', async () => {
    for (const tId of ['tDone', 'tGone', 'tAbsent']) {
      await assertFails(receive('dst', { tId }));
      await assertFails(receive('dir', { tId }));
    }
  });

  it('livre destination archivé : refusé, le transfert reste en attente', async () => {
    await setBook('b2', { archived: true });
    for (const uid of ['dst', 'dir']) await assertFails(receive(uid));
    assert.equal((await stored('tSent')).status, 'sent');
  });

  it('jambe différente du transfert : refusée', async () => {
    for (const op of [
      { amountCents: 999 }, { amountCents: 100000 }, { currency: 'CDF' },
      { kind: 'out' }, { categoryId: 'ventesRecettes' }, { note: '' },
      { title: 'Transfert vers Studio' }, { hasAttachment: true },
      { transferId: null }, { transferId: 'tDone' }, { transferId: 'tNew' },
      { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 5 },
    ]) {
      await assertFails(receive('both', { op }));
      await assertFails(receive('dir', { op }));
    }
  });

  it('jambe dans le livre source ou un autre livre : refusée', async () => {
    for (const b of ['b1', 'b3']) await assertFails(receive('dir', { b }));
  });

  it('mouvement du livre absent, faux ou doublé : refusé', async () => {
    for (const cents of [0, 999, 2000, -1000]) {
      await assertFails(receive('dst', { move: {
        lastOpId: 'opNew', balanceUsdCents: FieldValue.increment(cents),
      } }));
    }
    await assertFails(receive('dst', { move: null }));
  });

  it('statut sans jambe, ou jambe déjà là : refusé', async () => {
    for (const uid of ['dst', 'both', 'dir']) {
      await assertFails(receive(uid, { op: null }));
      for (const receiveOpId of ['opRecv', 'opSend', 'opAbsent', null]) {
        await assertFails(receive(uid, { op: null, t: { receiveOpId } }));
        await assertFails(receive(uid, { t: { receiveOpId } }));
      }
    }
  });

  it('rien d\'autre ne change sur le transfert', async () => {
    for (const t of [
      { amountCents: 2000 }, { currency: 'CDF' }, { fromBookId: 'b3' },
      { toBookId: 'b3' }, { note: 'x' }, { sentByUid: 'dst' },
      { sendOpId: 'x' }, { toBookName: 'x' }, { cancelOpId: 'x' },
      { cancelledByUid: 'dst' }, { extra: 1 }, { receivedByUid: 'src' },
      { receivedByName: '' }, { receivedAtMs: 0 }, { status: 'sent' },
      { status: 'autre' },
    ]) {
      await assertFails(receive('dst', { t }));
      // La jambe suit le nouveau contenu.
      const { amountCents, currency, note } = { ...transfer('src'), ...t };
      await assertFails(
        receive('dir', { t, op: { amountCents, currency, note } }),
      );
    }
  });
});

describe('Transferts : annulation', () => {
  it('cas de base : le Chargé annule, l\'argent revient au livre source', async () => {
    await assertSucceeds(cancel('fin'));
    assert.deepEqual(await balances(), { ...START, b1: [11000, 20000] });
    assert.equal((await stored('tSent')).status, 'cancelled');
  });

  it('le Directeur annule', async () => {
    await assertSucceeds(cancel('dir'));
  });

  it('Caissier (même l\'expéditeur), intérimaire, révoqué : non', async () => {
    for (const uid of [
      'src', 'both', 'dst', 'other', 'none', 'intIn', 'intPast', 'rev', 'revFin',
    ]) {
      await assertFails(cancel(uid));
      await assertFails(cancel(uid, { entry: null }));
    }
    assert.deepEqual(await balances(), START);
  });

  it('un Chargé sans accès au livre source : non', async () => {
    await assertFails(cancel('finTo'));
  });

  it('transfert déjà reçu ou déjà annulé : refusé', async () => {
    for (const uid of ['fin', 'dir']) {
      for (const tId of ['tDone', 'tGone', 'tAbsent']) {
        await assertFails(cancel(uid, { tId }));
      }
    }
    await assertSucceeds(receive('dst'));
    await assertFails(cancel('dir', { id: 'opLate' }));
  });

  it('annuler puis recevoir : la réception est refusée', async () => {
    const late = receiveBatch('dst', { id: 'opLate' });
    await assertSucceeds(cancel('fin'));
    await assertFails(late.commit());
    assert.deepEqual(await balances(), { ...START, b1: [11000, 20000] });
  });

  it('destination archivée ou ouverte à personne : annulable', async () => {
    await setBook('b2', { archived: true });
    await assertFails(cancel('both'));
    await assertSucceeds(cancel('fin'));
    await admin(async (db) => {
      await db.doc(transferPath('t3')).set(transfer('src', { toBookId: 'b3' }));
      await db.doc(`${WS}/members/other`).update({ bookIds: [] });
    });
    await assertFails(receive('other', { tId: 't3', b: 'b3', id: 'opX' }));
    assert.equal((await stored('t3')).status, 'sent');
    await assertFails(cancel('src', { tId: 't3', id: 'opX' }));
    await assertSucceeds(cancel('fin', { tId: 't3', id: 'opX' }));
  });

  it('livre source archivé : refusé', async () => {
    await setBook('b1', { archived: true });
    await assertFails(cancel('dir'));
  });

  it('jambe différente du transfert, ou dans un autre livre : refusée', async () => {
    for (const op of [
      { amountCents: 999 }, { amountCents: 5000 }, { currency: 'CDF' },
      { kind: 'out' }, { categoryId: 'fournitures' }, { note: '' },
      { title: 'Transfert depuis Caisse' }, { hasAttachment: true },
      { transferId: null }, { transferId: 'tGone' },
      { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 5 },
    ]) {
      await assertFails(cancel('fin', { op }));
    }
    for (const b of ['b2', 'b3']) await assertFails(cancel('dir', { b }));
    // Statut « annulé » avec la jambe d'une réception, et l'inverse.
    await assertFails(
      cancel('dir', { b: 'b2', op: { title: 'Transfert depuis Caisse' } }),
    );
    await assertFails(receive('dir', {
      b: 'b1', op: { title: 'Annulation du transfert vers Studio' },
    }));
  });

  it('sans jambe, sans mouvement ou avec une jambe déjà là : refusé', async () => {
    await assertFails(cancel('dir', { op: null }));
    await assertFails(cancel('dir', { move: null }));
    for (const cancelOpId of ['opSend', 'opCancel', 'opPlain', null]) {
      await assertFails(cancel('dir', { op: null, t: { cancelOpId } }));
      await assertFails(cancel('dir', { t: { cancelOpId } }));
      await assertFails(
        cancel('dir', { op: null, t: { cancelOpId }, auditId: cancelOpId ?? 'x' }),
      );
    }
  });

  it('l\'audit est exigé, neuf, et vise ce transfert', async () => {
    await admin((db) =>
      db.doc(auditPath('opOldAudit')).set({
        uid: 'fin', targetId: 'tSent', action: 'transferCancelled', bookId: 'b1',
      }),
    );
    await assertFails(cancel('fin', { entry: null }));
    await assertFails(cancel('fin', { entry: null, id: 'opOldAudit' }));
    await assertFails(cancel('fin', { auditId: 'autre' }));
    for (const entry of [
      { action: 'operationDeleted' }, { targetId: 'tDone' }, { targetId: null },
      { bookId: 'b2' }, { bookId: null }, { uid: 'dir' }, { role: 'directeur' },
    ]) {
      await assertFails(cancel('fin', { entry }));
    }
  });

  it('rien d\'autre ne change sur le transfert', async () => {
    for (const t of [
      { amountCents: 2000 }, { toBookId: 'b3' }, { note: 'x' },
      { receiveOpId: 'x' }, { receivedByUid: 'fin' }, { extra: 1 },
      { cancelledByUid: 'src' }, { cancelledByName: '' }, { cancelledAtMs: 0 },
      { status: 'sent' }, { status: 'autre' },
    ]) {
      await assertFails(cancel('fin', { t }));
    }
  });

  it('un Caissier n\'écrit pas l\'entrée d\'audit seule', async () => {
    const entry = (uid) => ({
      at: FieldValue.serverTimestamp(), uid, name: 'Nom',
      role: MEMBERS[uid].role, asInterim: false, action: 'transferCancelled',
      bookId: 'b1', targetId: 'tSent', detail: '',
    });
    await assertFails(as('both').doc(auditPath('a1')).set(entry('both')));
    await assertSucceeds(as('fin').doc(auditPath('a1')).set(entry('fin')));
  });
});

// Seul le nom est faux : le même lot passe ensuite avec le vrai nom.
describe('Transferts : le nom écrit est celui de la fiche', () => {
  const rename = (uid, displayName) =>
    admin((db) => db.doc(`${WS}/members/${uid}`).update({ displayName }));

  for (const [step, run, uid, key] of [
    ['envoi', send, 'src', 'sentByName'],
    ['réception', receive, 'dst', 'receivedByName'],
    ['annulation', cancel, 'fin', 'cancelledByName'],
  ]) {
    it(`${step} : nom d'un autre refusé, le sien accepté`, async () => {
      await assertFails(run(uid, { t: { [key]: 'Autre' } }));
      await assertFails(run(uid, { op: { createdByName: 'Autre' } }));
      // Un nom juste hier ne l'est plus après un changement de nom.
      await rename(uid, 'Jean');
      await assertFails(run(uid));
      const names = { t: { [key]: 'Jean' }, op: { createdByName: 'Jean' } };
      await assertSucceeds(
        run(uid, step === 'annulation'
          ? { ...names, entry: { name: 'Jean' } }
          : names),
      );
    });
  }
});

describe('Transferts : délai de grâce de l\'intérim', () => {
  const setInterim = (fields) =>
    admin((db) => db.doc(`${WS}/members/intIn`).update(fields));

  for (const [step, run, key] of [
    ['envoi', send, 'sentAtMs'], ['réception', receive, 'receivedAtMs'],
  ]) {
    for (const c of INTERIM_CASES) {
      it(`${step}, ${c.name} : ${c.ok ? 'accepté' : 'refusé'}`, async () => {
        const { member: fields, at } = interimCase(c);
        await setInterim(fields);
        const lot = { t: { [key]: at }, op: { createdAt: at } };
        await (c.ok ? assertSucceeds : assertFails)(run('intIn', lot));
      });
    }

    it(`${step} : l'heure du transfert et celle de sa jambe comptent`, async () => {
      const { member: fields, at } = interimCase(INTERIM_CASES[1]);
      await setInterim(fields);
      const late = Date.now();
      await assertFails(run('intIn', { t: { [key]: late }, op: { createdAt: at } }));
      await assertFails(run('intIn', { t: { [key]: at }, op: { createdAt: late } }));
      await assertSucceeds(run('intIn', { t: { [key]: at }, op: { createdAt: at } }));
    });
  }
});

describe('Transferts : lots croisés', () => {
  it('envoyer et recevoir dans un seul lot : refusé', async () => {
    for (const status of ['sent', 'received']) {
      const db = as('dir');
      const batch = sendBatch('dir', {
        t: status === 'sent' ? {} : {
          status, receiveOpId: 'opIn', receivedByUid: 'dir',
          receivedByName: 'Nom', receivedAtMs: 1700000000002,
        },
      });
      const entry = operation('dir', {
        title: 'Transfert depuis Caisse', transferId: 'tNew',
      });
      if (status === 'sent') {
        batch.update(db.doc(transferPath('tNew')), {
          status: 'received', receiveOpId: 'opIn', receivedByUid: 'dir',
          receivedByName: 'Nom', receivedAtMs: 1700000000002,
        });
      }
      batch
        .set(db.doc(opPath('b2', 'opIn')), entry)
        .update(db.doc(bookPath('b2')), moveOf(entry, 'opIn'));
      await assertFails(batch.commit());
    }
  });

  it('recevoir et annuler dans un seul lot : refusé', async () => {
    const db = as('dir');
    const batch = receiveBatch('dir', { id: 'opIn' });
    const back = operation('dir', {
      title: 'Annulation du transfert vers Studio', transferId: 'tSent',
    });
    batch
      .set(db.doc(opPath('b1', 'opBack')), back)
      .update(db.doc(bookPath('b1')), moveOf(back, 'opBack'));
    await assertFails(batch.commit());
    assert.deepEqual(await balances(), START);
  });

  // Le lot est complet et valide ; une copie de sa jambe, au même identifiant,
  // créditerait en plus un troisième livre.
  it('une seconde jambe au même identifiant, dans un autre livre : refusée', async () => {
    const copyLeg = (batch, b, title) => {
      const db = as('dir');
      const extra = operation('dir', { title, transferId: 'tSent' });
      return batch
        .set(db.doc(opPath(b, 'opNew')), extra)
        .update(db.doc(bookPath(b)), moveOf(extra, 'opNew'))
        .commit();
    };
    for (const b of ['b1', 'b3']) {
      await assertFails(
        copyLeg(receiveBatch('dir'), b, 'Transfert depuis Caisse'),
      );
    }
    for (const b of ['b2', 'b3']) {
      await assertFails(
        copyLeg(cancelBatch('dir'), b, 'Annulation du transfert vers Studio'),
      );
    }
    assert.deepEqual(await balances(), START);
  });

  it('envoi puis réception, deux lots : la somme des livres est intacte', async () => {
    const first = sendBatch('both', { id: 'opA' });
    const second = receiveBatch('both', { tId: 'tNew', id: 'opB' });
    await assertSucceeds(first.commit());
    await assertSucceeds(second.commit());
    assert.deepEqual(
      await balances(), { b1: [9000, 20000], b2: [11000, 20000] },
    );
  });

  it('envoi refusé : la réception qui le suivait l\'est aussi', async () => {
    await assertFails(send('both', { t: { amountCents: 0 } }));
    await assertFails(receive('both', { tId: 'tNew', id: 'opB' }));
    assert.deepEqual(await balances(), START);
  });

  it('envoi puis annulation : le livre source retrouve son solde', async () => {
    await assertSucceeds(send('src', { id: 'opA' }));
    await assertSucceeds(cancel('fin', { tId: 'tNew', id: 'opB' }));
    assert.deepEqual(await balances(), START);
  });
});

describe('Transferts : une jambe ne bouge pas seule', () => {
  it('modifier ou supprimer une jambe est refusé, une opération libre passe', async () => {
    const change = (uid, b, id, patch, cents) => {
      const db = as(uid);
      return db
        .batch()
        .update(db.doc(opPath(b, id)), {
          updatedAt: 1700000000002, lastAuditId: 'aNew', rev: 2, ...patch,
        })
        .update(db.doc(bookPath(b)), {
          lastOpId: id, balanceUsdCents: FieldValue.increment(cents),
        })
        .set(db.doc(auditPath('aNew')), {
          at: FieldValue.serverTimestamp(), uid, name: 'Nom',
          role: MEMBERS[uid].role, asInterim: false,
          action: patch.status ? 'operationDeleted' : 'operationEdited',
          bookId: b, targetId: id, detail: '',
        })
        .commit();
    };
    for (const uid of ['dir', 'fin']) {
      for (const [b, id, sign] of [
        ['b1', 'opSend', -1], ['b2', 'opRecv', 1], ['b1', 'opCancel', 1],
      ]) {
        await assertFails(change(uid, b, id, { status: 'deleted' }, -1000 * sign));
        await assertFails(change(uid, b, id, { amountCents: 500 }, -500 * sign));
        await assertFails(change(uid, b, id, { title: 'x' }, 0));
        await assertFails(change(uid, b, id, { title: 'x', transferId: null }, 0));
        await assertFails(as(uid).doc(opPath(b, id)).delete());
      }
    }
    await assertFails(change('fin', 'b1', 'opPlain', { transferId: 'tSent' }, 0));
    await assertSucceeds(change('fin', 'b1', 'opPlain', { title: 'x' }, 0));
  });

  it('un transfert ne se modifie ni ne s\'efface seul', async () => {
    for (const uid of ['dir', 'fin', 'both']) {
      for (const tId of ['tSent', 'tDone', 'tGone']) {
        const doc = as(uid).doc(transferPath(tId));
        await assertFails(doc.delete());
        await assertFails(doc.update({ note: 'x' }));
        await assertFails(doc.update({ status: 'sent' }));
        await assertFails(doc.update({ status: 'cancelled' }));
        await assertFails(doc.set(transfer(uid)));
      }
    }
  });
});

describe('Transferts : lecture', () => {
  const list = (db, field, b) =>
    db.collection(`${WS}/transfers`).where(field, '==', b);

  it('accès à l\'un des deux livres : document lisible', async () => {
    for (const uid of [
      'dir', 'fin', 'finTo', 'both', 'src', 'dst', 'intIn', 'intPast',
    ]) {
      await assertSucceeds(as(uid).doc(transferPath('tSent')).get());
    }
  });

  it('accès à aucun des deux, révoqué, inconnu : refusé', async () => {
    for (const db of [
      as('other'), as('none'), as('finNone'), as('intNone'), as('rev'), as('revFin'), as('stranger'), anon(),
    ]) {
      await assertFails(db.doc(transferPath('tSent')).get());
      for (const field of ['fromBookId', 'toBookId']) {
        for (const b of ['b1', 'b2']) {
          await assertFails(list(db, field, b).get());
          await assertFails(list(db, field, b).where('status', '==', 'sent').get());
        }
      }
    }
  });

  it('listes par livre source et par livre destination', async () => {
    for (const [uid, b, from, to] of [
      ['src', 'b1', 3, 0], ['dst', 'b2', 0, 3], ['both', 'b1', 3, 0],
      ['both', 'b2', 0, 3], ['intPast', 'b2', 0, 3], ['dir', 'b1', 3, 0],
      ['other', 'b3', 0, 0], ['dir', 'b3', 0, 0],
    ]) {
      const sent = await assertSucceeds(list(as(uid), 'fromBookId', b).get());
      const got = await assertSucceeds(list(as(uid), 'toBookId', b).get());
      assert.deepEqual([sent.size, got.size], [from, to], `${uid} ${b}`);
      // La requête de l'application : en attente seulement.
      for (const [field, size] of [['fromBookId', from], ['toBookId', to]]) {
        const waiting = await assertSucceeds(
          list(as(uid), field, b).where('status', '==', 'sent').get(),
        );
        assert.equal(waiting.size, size ? 1 : 0);
      }
    }
  });

  it('liste d\'un livre fermé au membre, ou sans filtre : refusée', async () => {
    for (const [uid, b] of [['src', 'b2'], ['dst', 'b1'], ['both', 'b3']]) {
      await assertFails(list(as(uid), 'fromBookId', b).get());
      await assertFails(list(as(uid), 'toBookId', b).get());
    }
    for (const uid of ['fin', 'both', 'src', 'none', 'finNone', 'intNone']) {
      const all = as(uid).collection(`${WS}/transfers`);
      await assertFails(all.get());
      await assertFails(all.where('status', '==', 'sent').get());
    }
  });

  it('le Directeur liste tout ce qui est en attente, sans filtre de livre', async () => {
    const waiting = await assertSucceeds(
      as('dir').collection(`${WS}/transfers`).where('status', '==', 'sent').get(),
    );
    assert.equal(waiting.size, 1);
  });
});
