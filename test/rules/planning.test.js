// Tests des règles du pilotage (firestore.rules) : budgets et objectifs
// d'épargne d'un livre.
//
// Même lancement que rules.test.js. Chaque refus part d'un document complet et
// bien formé, accepté tel quel (premier test de chaque groupe), dont une seule
// chose change.

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it, before, after, beforeEach } = require('node:test');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');

const HOUR = 60 * 60 * 1000;
const WS = 'workspaces/wsA';
const MAX = 100000000000;
const CATEGORIES = [
  'loyerLocaux', 'stockAchats', 'transportLogistique', 'restaurationMission',
  'santeSocial', 'equipementDivers', 'fournitures', 'facturesTaxes',
  'ventesRecettes', 'prestations', 'apportFinancement', 'autre',
];
const bookPath = (b) => `${WS}/books/${b}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1', 'bArch'] },
  finOther: { role: 'chargeFinances', bookIds: ['b2'] },
  finNone: { role: 'chargeFinances' },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1'] },
  cai: { role: 'caissier', bookIds: ['b1', 'bArch'] },
  none: { role: 'caissier' },
  intIn: { role: 'caissierInterim', bookIds: ['b1'], from: -HOUR, until: HOUR },
  intPast: { role: 'caissierInterim', bookIds: ['b1'], from: -2 * HOUR, until: -1000 },
};

let testEnv;
const as = (uid) =>
  testEnv.authenticatedContext(uid, { email: `${uid}@radio.cd` }).firestore();
const anon = () => testEnv.unauthenticatedContext().firestore();
const admin = (action) =>
  testEnv.withSecurityRulesDisabled((ctx) => action(ctx.firestore()));

const member = ({ role, status = 'active', bookIds = [], from, until }) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role, status,
  interimFrom: from === undefined ? null : Date.now() + from,
  interimUntil: until === undefined ? null : Date.now() + until,
  bookIds,
});

const book = (archived) => ({
  name: 'Caisse', type: 'caisseEspeces', color: 1, archived,
  openingUsdCents: 10000, openingCdfCents: 20000,
  balanceUsdCents: 10000, balanceCdfCents: 20000,
  createdAt: 1700000000000, lastAuditId: 'aOld', lastOpId: 'opOther',
});

const budget = (uid, over = {}) => ({
  year: 2026, month: 12, categoryId: 'fournitures', currency: 'USD',
  amountCents: 10000, updatedByUid: uid, updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
/** Identifiant attendu du budget `d`. */
const idOf = (d) =>
  `${d.year}-${String(d.month).padStart(2, '0')}-${d.categoryId}-${d.currency}`;
const budgetPath = (b, id) => `${bookPath(b)}/budgets/${id}`;

/** Écrit un budget ; `id` par défaut, celui de ses champs. */
function save(uid, over = {}, { b = 'b1', id, omit } = {}) {
  const d = budget(uid, over);
  const to = id ?? idOf(d);
  delete d[omit];
  return as(uid).doc(budgetPath(b, to)).set(d);
}
const DAY = 24 * HOUR;
const goal = (uid, over = {}) => ({
  name: 'Émetteur', currency: 'USD', targetCents: 50000, dueMs: null,
  archived: false, updatedByUid: uid, updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
const move = (uid, over = {}) => ({
  goalId: 'g1', amountCents: 5000, byUid: uid, byName: 'Nom',
  at: 1700000000000, ...over,
});
const goalPath = (b, id) => `${bookPath(b)}/goals/${id}`;
const movePath = (b, id) => `${bookPath(b)}/goalMoves/${id}`;

/** Écrit un objectif : nouveau, ou `g1` déjà en place. */
function saveGoal(uid, over = {}, { b = 'b1', id = 'gNew', omit } = {}) {
  const d = goal(uid, over);
  delete d[omit];
  return as(uid).doc(goalPath(b, id)).set(d);
}
function addMove(uid, over = {}, { b = 'b1', id = 'mNew', omit } = {}) {
  const d = move(uid, over);
  delete d[omit];
  return as(uid).doc(movePath(b, id)).set(d);
}

/** Le budget déjà en place dans chaque livre. */
const HELD = idOf(budget('fin', { month: 1 }));
const remove = (uid, b = 'b1') => as(uid).doc(budgetPath(b, HELD)).delete();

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
      await db.doc(bookPath(b)).set(book(b === 'bArch'));
      await db.doc(budgetPath(b, HELD)).set(budget('fin', { month: 1 }));
      await db.doc(goalPath(b, 'g1')).set(goal('fin'));
      await db.doc(goalPath(b, 'gArch')).set(goal('fin', { archived: true }));
      await db.doc(movePath(b, 'm1')).set(move('fin'));
    }
  });
});

describe('Budgets : lecture', () => {
  // Un intérimaire hors période garde ses livres en lecture.
  for (const uid of ['dir', 'fin', 'cai', 'intIn', 'intPast']) {
    it(`permise à ${uid}`, async () => {
      await assertSucceeds(as(uid).doc(budgetPath('b1', HELD)).get());
      await assertSucceeds(
        as(uid).collection(`${bookPath('b1')}/budgets`)
          .where('year', '==', 2026).where('month', '==', 1).get(),
      );
    });
  }
  for (const uid of ['finOther', 'finNone', 'none', 'revFin']) {
    it(`refusée à ${uid}`, async () => {
      await assertFails(as(uid).doc(budgetPath('b1', HELD)).get());
      await assertFails(as(uid).collection(`${bookPath('b1')}/budgets`).get());
    });
  }
  it('refusée sans compte', () =>
    assertFails(anon().doc(budgetPath('b1', HELD)).get()));
  it('un budget archivé se lit encore', () =>
    assertSucceeds(as('fin').doc(budgetPath('bArch', HELD)).get()));
});

describe('Budgets : écriture', () => {
  it('cas de base : le Chargé et le Directeur fixent un budget', async () => {
    await assertSucceeds(save('fin'));
    await assertSucceeds(save('dir', { month: 11 }));
  });

  it('puis le corrigent, et le corrigé porte son nouvel auteur', async () => {
    await assertSucceeds(save('dir', { month: 1, amountCents: 5 }));
    await assertFails(
      as('dir').doc(budgetPath('b1', HELD)).update({ updatedByUid: 'fin' }),
    );
    await assertFails(
      as('fin').doc(budgetPath('b1', HELD)).update({ amountCents: 7 }),
    );
  });

  it('toutes les catégories, les deux devises, bornes comprises', async () => {
    for (const categoryId of CATEGORIES) {
      await assertSucceeds(save('fin', { categoryId, currency: 'CDF' }));
    }
    await assertSucceeds(save('fin', { amountCents: 1, year: 2000, month: 1 }));
    await assertSucceeds(save('fin', { amountCents: MAX, year: 2099 }));
    await assertSucceeds(save('fin', { month: 9 }));
    await assertSucceeds(save('fin', { month: 10 }));
  });

  for (const uid of ['cai', 'intIn', 'none', 'finOther', 'finNone', 'revFin']) {
    it(`refusée pour ${uid}, suppression comprise`, async () => {
      await assertFails(save(uid));
      await assertFails(save(uid, { month: 1 }));
      await assertFails(remove(uid));
    });
  }

  it('refusée sans compte', () =>
    assertFails(
      anon().doc(budgetPath('b1', idOf(budget('fin')))).set(budget('fin')),
    ));

  it('refusée dans un livre archivé ou absent, suppression comprise', async () => {
    for (const uid of ['fin', 'dir']) {
      await assertFails(save(uid, {}, { b: 'bArch' }));
      await assertFails(remove(uid, 'bArch'));
    }
    await assertFails(save('dir', {}, { b: 'inconnu' }));
  });

  it('suppression par le Chargé et par le Directeur', async () => {
    await assertSucceeds(remove('fin'));
    await assertSucceeds(remove('dir', 'b2'));
  });

  const REFUSED = {
    'montant nul': { amountCents: 0 },
    'montant négatif': { amountCents: -1 },
    'montant énorme': { amountCents: MAX + 1 },
    'montant non entier': { amountCents: 10.5 },
    'montant en texte': { amountCents: '10000' },
    'clé en trop': { autre: true },
    'mois 0': { month: 0 },
    'mois 13': { month: 13 },
    'mois non entier': { month: 1.5 },
    'mois en texte': { month: '12' },
    'année 1999': { year: 1999 },
    'année 2100': { year: 2100 },
    'année en texte': { year: '2026' },
    'catégorie inconnue': { categoryId: 'loyer' },
    'devise inconnue': { currency: 'EUR' },
    'auteur d\'un autre': { updatedByUid: 'dir' },
    'nom d\'un autre': { updatedByName: 'Autre' },
    'heure absente': { updatedAt: null },
    'heure en texte': { updatedAt: 'hier' },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(save('fin', over)));
  }

  for (const omit of Object.keys(budget('fin'))) {
    it(`refusée : sans la clé ${omit}`, () =>
      assertFails(save('fin', {}, { omit })));
  }

  for (const id of [
    '2026-11-fournitures-USD', '2025-12-fournitures-USD',
    '2026-12-autre-USD', '2026-12-fournitures-CDF', '2026-12-fournitures', 'x',
  ]) {
    it(`refusée : identifiant ${id} d'un autre budget`, () =>
      assertFails(save('fin', {}, { id })));
  }

  it('refusée : mois sur un seul chiffre dans l\'identifiant', async () => {
    await assertFails(
      save('fin', { month: 3 }, { id: '2026-3-fournitures-USD' }),
    );
    await assertSucceeds(
      save('fin', { month: 3 }, { id: '2026-03-fournitures-USD' }),
    );
  });

  it('un budget ne change ni de mois ni de catégorie', async () => {
    for (const change of [{ month: 2 }, { year: 2027 }, { categoryId: 'autre' }]) {
      await assertFails(as('fin').doc(budgetPath('b1', HELD)).update(change));
    }
  });

  it('ne touche pas au solde du livre', async () => {
    let data;
    await assertSucceeds(save('fin'));
    await admin(async (db) => {
      data = (await db.doc(bookPath('b1')).get()).data();
    });
    assert.deepEqual(data, book(false));
  });
});

describe('Objectifs : lecture', () => {
  for (const uid of ['dir', 'fin', 'cai', 'intIn', 'intPast']) {
    it(`permise à ${uid}, mouvements compris`, async () => {
      for (const [p, id] of [['goals', 'g1'], ['goalMoves', 'm1']]) {
        await assertSucceeds(as(uid).doc(`${bookPath('b1')}/${p}/${id}`).get());
        await assertSucceeds(as(uid).collection(`${bookPath('b1')}/${p}`).get());
      }
    });
  }
  for (const uid of ['finOther', 'finNone', 'none', 'revFin']) {
    it(`refusée à ${uid}, mouvements compris`, async () => {
      for (const [p, id] of [['goals', 'g1'], ['goalMoves', 'm1']]) {
        await assertFails(as(uid).doc(`${bookPath('b1')}/${p}/${id}`).get());
        await assertFails(as(uid).collection(`${bookPath('b1')}/${p}`).get());
      }
    });
  }
  it('refusée sans compte', async () => {
    await assertFails(anon().doc(goalPath('b1', 'g1')).get());
    await assertFails(anon().doc(movePath('b1', 'm1')).get());
  });
  it('dans un livre archivé : permise', async () => {
    await assertSucceeds(as('fin').doc(goalPath('bArch', 'g1')).get());
    await assertSucceeds(as('fin').doc(movePath('bArch', 'm1')).get());
  });
});

describe('Objectifs : écriture', () => {
  it('cas de base : le Chargé et le Directeur créent et corrigent', async () => {
    for (const [i, uid] of ['fin', 'dir'].entries()) {
      await assertSucceeds(saveGoal(uid, {}, { id: `n${i}` }));
      await assertSucceeds(
        saveGoal(uid, { name: 'Studio', targetCents: 7, dueMs: 20000 * DAY },
          { id: 'g1' }),
      );
    }
  });

  it('archivé, corrigé, puis rouvert ; jamais créé archivé', async () => {
    await assertSucceeds(saveGoal('fin', { archived: true }, { id: 'g1' }));
    await assertSucceeds(saveGoal('fin', { archived: false }, { id: 'g1' }));
    await assertSucceeds(saveGoal('dir', {}, { id: 'gArch' }));
    await assertFails(saveGoal('fin', { archived: true }));
  });

  it('bornes comprises', async () => {
    await assertSucceeds(
      saveGoal('fin', { name: 'x', targetCents: 1, currency: 'CDF' }),
    );
    await assertSucceeds(
      saveGoal('fin', { name: 'x'.repeat(80), targetCents: MAX }, { id: 'n2' }),
    );
  });

  it('la devise est figée', async () => {
    await assertFails(saveGoal('fin', { currency: 'CDF' }, { id: 'g1' }));
    await assertFails(saveGoal('dir', { currency: 'CDF' }, { id: 'gArch' }));
  });

  it('la suppression est refusée à tous', async () => {
    for (const uid of ['dir', 'fin', 'cai']) {
      await assertFails(as(uid).doc(goalPath('b1', 'g1')).delete());
    }
  });

  for (const uid of ['cai', 'intIn', 'none', 'finOther', 'finNone', 'revFin']) {
    it(`refusée pour ${uid}`, async () => {
      await assertFails(saveGoal(uid));
      await assertFails(saveGoal(uid, {}, { id: 'g1' }));
    });
  }

  it('refusée sans compte, dans un livre archivé ou absent', async () => {
    await assertFails(anon().doc(goalPath('b1', 'gNew')).set(goal('fin')));
    for (const uid of ['fin', 'dir']) {
      await assertFails(saveGoal(uid, {}, { b: 'bArch' }));
      await assertFails(saveGoal(uid, {}, { b: 'bArch', id: 'g1' }));
    }
    await assertFails(saveGoal('dir', {}, { b: 'inconnu' }));
  });

  const REFUSED = {
    'nom vide': { name: '' },
    'nom trop long': { name: 'x'.repeat(81) },
    'nom nombre': { name: 5 },
    'devise inconnue': { currency: 'EUR' },
    'cible nulle': { targetCents: 0 },
    'cible négative': { targetCents: -1 },
    'cible énorme': { targetCents: MAX + 1 },
    'cible non entière': { targetCents: 1.5 },
    'cible en texte': { targetCents: '5' },
    'échéance hors minuit': { dueMs: 20000 * DAY + 1 },
    'échéance nulle en nombre': { dueMs: 0 },
    'échéance en texte': { dueMs: 'demain' },
    'archivé en texte': { archived: 'non' },
    'clé en trop': { savedCents: 5 },
    'auteur d\'un autre': { updatedByUid: 'dir' },
    'nom d\'un autre': { updatedByName: 'Autre' },
    'heure absente': { updatedAt: null },
    'heure en texte': { updatedAt: 'hier' },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusée, à la création et à la correction : ${name}`, async () => {
      await assertFails(saveGoal('fin', over));
      await assertFails(saveGoal('fin', over, { id: 'g1' }));
    });
  }
  for (const omit of Object.keys(goal('fin'))) {
    it(`refusée : sans la clé ${omit}`, () =>
      assertFails(saveGoal('fin', {}, { omit })));
  }
  it('refusée : identifiant qu\'un apport ne pourrait pas citer', () =>
    assertFails(saveGoal('fin', {}, { id: 'a b' })));
});

describe('Mouvements d\'un objectif', () => {
  it('cas de base : apport et retrait, bornes comprises', async () => {
    let i = 0;
    for (const uid of ['fin', 'dir']) {
      for (const amountCents of [1, -1, MAX, -MAX]) {
        await assertSucceeds(addMove(uid, { amountCents }, { id: `n${i++}` }));
      }
    }
  });

  it('création seule : ni correction ni suppression', async () => {
    for (const uid of ['dir', 'fin']) {
      const ref = as(uid).doc(movePath('b1', 'm1'));
      await assertFails(ref.set(move(uid, { amountCents: 7 })));
      await assertFails(ref.update({ amountCents: 7 }));
      await assertFails(ref.delete());
    }
  });

  for (const uid of ['cai', 'intIn', 'none', 'finOther', 'finNone', 'revFin']) {
    it(`refusé pour ${uid}`, () => assertFails(addMove(uid)));
  }

  it('refusé sans compte, dans un livre archivé ou absent', async () => {
    await assertFails(anon().doc(movePath('b1', 'mNew')).set(move('fin')));
    for (const uid of ['fin', 'dir']) {
      await assertFails(addMove(uid, {}, { b: 'bArch' }));
    }
    await assertFails(addMove('dir', {}, { b: 'inconnu' }));
  });

  it('refusé : objectif archivé, absent ou d\'un autre livre', async () => {
    await admin((db) => db.doc(goalPath('b2', 'gB2')).set(goal('fin')));
    await assertSucceeds(addMove('dir', { goalId: 'gB2' }, { b: 'b2' }));
    for (const goalId of ['gArch', 'absent', 'gB2']) {
      await assertFails(addMove('dir', { goalId }));
    }
  });

  const REFUSED = {
    'montant nul': { amountCents: 0 },
    'montant énorme': { amountCents: MAX + 1 },
    'retrait énorme': { amountCents: -MAX - 1 },
    'montant non entier': { amountCents: 1.5 },
    'montant en texte': { amountCents: '5' },
    'objectif en chemin': { goalId: 'g1/x/y' },
    'objectif nul': { goalId: null },
    'clé en trop': { note: '' },
    'auteur d\'un autre': { byUid: 'dir' },
    'nom d\'un autre': { byName: 'Autre' },
    'heure absente': { at: null },
    'heure en texte': { at: 'hier' },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, () => assertFails(addMove('fin', over)));
  }
  for (const omit of Object.keys(move('fin'))) {
    it(`refusé : sans la clé ${omit}`, () =>
      assertFails(addMove('fin', {}, { omit })));
  }

  it('ne touche pas au solde du livre', async () => {
    let data;
    await assertSucceeds(addMove('fin'));
    await admin(async (db) => {
      data = (await db.doc(bookPath('b1')).get()).data();
    });
    assert.deepEqual(data, book(false));
  });
});
