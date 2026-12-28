// Tests des règles pour l'import d'un historique CashBook (firestore.rules) :
// une opération et le mouvement de son livre par envoi, plus une entrée au
// journal par lancement. Rien n'est ajouté aux règles des opérations : ces
// tests fixent ce qu'elles acceptent d'une ligne ancienne.
//
// Même lancement que rules.test.js. Les refus partent d'une écriture acceptée
// telle quelle, dont une seule chose change. Noms et montants inventés.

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

const { FieldValue, FieldPath } = firebase.firestore;
const WS = 'workspaces/wsA';
const bookPath = (b) => `${WS}/books/${b}`;
const opPath = (b, id) => `${bookPath(b)}/operations/${id}`;
/** Identifiants comme ceux de cashbookOpId (Dart). */
const ID1 = `cb_${'0123456789'.repeat(4)}`;
const ID2 = `cb_${'abcdef0123'.repeat(4)}`;
const DAY_2023 = Date.UTC(2023, 10, 2);

const ROLES = { dir: 'directeur', fin: 'chargeFinances', cai: 'caissier' };

let testEnv;
const clients = new Map();
function as(uid) {
  if (!clients.has(uid)) {
    clients.set(uid, testEnv.authenticatedContext(uid).firestore());
  }
  return clients.get(uid);
}
const admin = (action) =>
  testEnv.withSecurityRulesDisabled((ctx) => action(ctx.firestore()));

const member = (role) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role,
  status: 'active', interimFrom: null, interimUntil: null,
  bookIds: ['b1', 'bArch'],
});

const book = (over = {}) => ({
  name: 'Caisse', type: 'caisseEspeces', color: 1, archived: false,
  openingUsdCents: 0, openingCdfCents: 0, balanceUsdCents: 0,
  balanceCdfCents: 0, createdAt: 1700000000000, lastAuditId: 'aOld', ...over,
});

/** Sortie de 1 500 FC du 2 novembre 2023, comme cashbookOperation (Dart). */
const line = (over = {}) => ({
  kind: 'out', title: 'Achat de stylos', currency: 'CDF', amountCents: 150000,
  rateX100: 284550, date: DAY_2023, categoryId: 'autre',
  note: 'Repris de CashBook. Saisi par Auteur A à 10:58. Catégorie : aucune.',
  status: 'active', createdByUid: 'dir', createdByName: 'Nom',
  createdAt: Date.now(), createdAsInterim: false, updatedAt: null,
  lastAuditId: null, hasAttachment: false, rev: 1, transferId: null,
  paymentId: null, toCurrency: null, toAmountCents: null, ...over,
});

/** Transaction d'une ligne : l'opération, puis son livre. */
function importLine({ b = 'b1', id = ID1, cents = -150000, over = {} } = {}) {
  const db = as('dir');
  return db.runTransaction(async (tx) => {
    tx.set(db.doc(opPath(b, id)), line(over));
    tx.update(db.doc(bookPath(b)), {
      balanceCdfCents: FieldValue.increment(cents), lastOpId: id,
    });
  });
}

const closure = (over = {}) => ({
  expectedUsdCents: 0, expectedCdfCents: 0, countedUsdCents: 0,
  countedCdfCents: 0, billsUsd: {}, billsCdf: {}, note: '',
  status: 'submitted', submittedByUid: 'cai', submittedByName: 'Nom',
  submittedAsInterim: false, submittedAtMs: Date.UTC(2026, 5, 2),
  validatedByUid: null, validatedByName: null, validatedAtMs: null,
  validatedBalanceUsdCents: null, validatedBalanceCdfCents: null,
  lastAuditId: null, rev: 1, ...over,
});

async function balance(b = 'b1') {
  let data;
  await admin(async (db) => {
    data = (await db.doc(bookPath(b)).get()).data();
  });
  return data.balanceCdfCents;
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
    for (const [uid, role] of Object.entries(ROLES)) {
      await db.doc(`${WS}/members/${uid}`).set(member(role));
    }
    await db.doc(bookPath('b1')).set(book());
    await db.doc(bookPath('bArch')).set(book({ archived: true }));
  });
});

describe('Import CashBook : une ligne', () => {
  it('sortie de 2023 : acceptée, même si le solde devient négatif', async () => {
    await assertSucceeds(importLine());
    assert.equal(await balance(), -150000);
  });

  it('entrée de 2023 : acceptée', async () => {
    await assertSucceeds(importLine({ cents: 150000, over: { kind: 'in' } }));
    assert.equal(await balance(), 150000);
  });

  it('livre avec une clôture validée puis une soumise, plus récentes', async () => {
    await admin(async (db) => {
      await db.doc(`${bookPath('b1')}/closures/cVal`).set(closure({
        status: 'validated', submittedAtMs: Date.UTC(2026, 4, 2),
        validatedByUid: 'fin', validatedByName: 'Nom',
        validatedAtMs: Date.UTC(2026, 4, 3), validatedBalanceUsdCents: 0,
        validatedBalanceCdfCents: 0, lastAuditId: 'aOld', rev: 2,
      }));
      await db.doc(`${bookPath('b1')}/closures/cSub`).set(closure());
    });
    await assertSucceeds(importLine());
  });

  it('mouvement du livre inexact : refusé', async () => {
    await assertFails(importLine({ cents: -150001 }));
    assert.equal(await balance(), 0);
  });

  it('deux opérations et un seul mouvement du livre : refusé', async () => {
    const db = as('dir');
    await assertFails(db.runTransaction(async (tx) => {
      tx.set(db.doc(opPath('b1', ID1)), line());
      tx.set(db.doc(opPath('b1', ID2)), line());
      tx.update(db.doc(bookPath('b1')), {
        balanceCdfCents: FieldValue.increment(-300000), lastOpId: ID2,
      });
    }));
    assert.equal(await balance(), 0);
  });

  it('la même ligne une seconde fois : refusée, solde intact', async () => {
    await assertSucceeds(importLine());
    await assertFails(importLine());
    await assertFails(importLine({ over: { createdAt: Date.now() + 5 } }));
    assert.equal(await balance(), -150000);
  });

  it('livre archivé : refusé', async () => {
    await assertFails(importLine({ b: 'bArch' }));
    assert.equal(await balance('bArch'), 0);
  });

  it('les identifiants `cb_` se lisent seuls, par bornes', async () => {
    await admin(async (db) => {
      for (const id of [ID1, ID2, 'cbAutoId', 'caAutre', 'dAutre', 'Cb_x']) {
        await db.doc(opPath('b1', id)).set(line());
      }
      await db.doc(opPath('bArch', ID1)).set(line());
    });
    const snap = await assertSucceeds(
      as('dir').collection(`${bookPath('b1')}/operations`)
        .where(FieldPath.documentId(), '>=', 'cb_')
        .where(FieldPath.documentId(), '<', 'cb`')
        .get(),
    );
    assert.deepEqual(snap.docs.map((d) => d.id).sort(), [ID1, ID2].sort());
  });
});

// Mêmes règles, mêmes envois : restoredOperation (Dart) donne une ligne simple
// sous un identifiant `rs_`, dans un livre ouvert comme l'ancien.
describe('Restauration depuis une sauvegarde', () => {
  const restored = (over = {}) => line({
    note: "Saisi à l'origine par Bo Fictif.", ...over,
  });

  it('livre neuf, son ouverture, puis un change : acceptés', async () => {
    const db = as('dir');
    const batch = db.batch();
    batch.set(db.doc(bookPath('bNeuf')), book({
      name: 'Caisse (restauré)', openingUsdCents: 500, balanceUsdCents: 500,
      openingCdfCents: 700000, balanceCdfCents: 700000, lastAuditId: 'aNew',
    }));
    batch.set(db.doc(`${WS}/audit/aNew`), {
      at: FieldValue.serverTimestamp(), uid: 'dir', name: 'Nom',
      role: 'directeur', asInterim: false, action: 'bookCreated',
      bookId: 'bNeuf', targetId: 'bNeuf', detail: 'Livre créé',
    });
    await assertSucceeds(batch.commit());
    const exchange = (cdf) => db.runTransaction(async (tx) => {
      tx.set(db.doc(opPath('bNeuf', 'rs_o1')), restored({
        kind: 'exchange', currency: 'USD', amountCents: 1000,
        toCurrency: 'CDF', toAmountCents: 2800000,
      }));
      tx.update(db.doc(bookPath('bNeuf')), {
        balanceUsdCents: FieldValue.increment(-1000),
        ...(cdf ? { balanceCdfCents: FieldValue.increment(cdf) } : {}),
        lastOpId: 'rs_o1',
      });
    });
    // Un seul des deux soldes : refusé.
    await assertFails(exchange(0));
    await assertSucceeds(exchange(2800000));
    assert.equal(await balance('bNeuf'), 3500000);
  });

  it('la même ligne deux fois : refusée, comptée une fois', async () => {
    const twice = { id: 'rs_o1', over: restored() };
    await assertSucceeds(importLine(twice));
    await assertFails(importLine(twice));
    assert.equal(await balance(), -150000);
  });

  it('un ancien lien ou un autre auteur : refusés', async () => {
    for (const over of [
      { transferId: 't1' }, { paymentId: 'p1' },
      { createdByUid: 'cai' }, { createdByName: 'Bo Fictif' },
    ]) {
      await assertFails(importLine({ id: 'rs_o1', over: restored(over) }));
    }
    assert.equal(await balance(), 0);
  });

  it('ajout de ce qui manque : lu absent, puis écrit', async () => {
    const db = as('dir');
    const docs = {
      'clients/c1': { name: 'Client', address: '', phone: '', kind: 'customer' },
      'articles/a1': {
        designation: 'Spot', unit: '', unitPriceCents: 500, currency: 'USD',
      },
      'docSettings/main': {
        showWordsDefault: true, strikeEmptyRows: true, signOffLabel: 'Essai',
      },
      'organization/main': { legalName: 'Radio Essai' },
      'branding/logo': { data: 'QUJD', updatedAt: 1 },
    };
    for (const [id, data] of Object.entries(docs)) {
      const ref = db.doc(`${WS}/${id}`);
      await assertSucceeds(db.runTransaction(async (tx) => {
        assert.equal((await tx.get(ref)).exists, false);
        tx.set(ref, data);
      }));
    }
  });
});

describe('Import CashBook : journal', () => {
  const log = (uid) =>
    as(uid).doc(`${WS}/audit/aNew`).set({
      at: FieldValue.serverTimestamp(), uid, name: 'Nom', role: ROLES[uid],
      asInterim: false, action: 'operationsImported', bookId: 'b1',
      targetId: 'b1',
      detail: 'Import CashBook : 8 lignes, entrées 18 500 FC, sorties 12 500 FC',
    });

  it('le Directeur : accepté', async () => {
    await assertSucceeds(log('dir'));
  });

  for (const uid of ['fin', 'cai']) {
    it(`${ROLES[uid]} : refusé`, async () => {
      await assertFails(log(uid));
    });
  }
});
