// Tests des règles des rapports de plantage
// (`workspaces/{ws}/crashReports/{uid}_{0..9}`, firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part de la fiche complète que
// la personne a le droit d'écrire (premier test), dont une seule chose change,
// et il est essayé à la création puis en remplacement.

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
const REPORTS = `${WS}/crashReports`;

/** Fiche de chaque personne dans l'espace wsA. */
const MEMBERS = {
  dir: { role: 'directeur' },
  // Le rôle sans être propriétaire de l'espace.
  dirBis: { role: 'directeur' },
  fin: { role: 'chargeFinances' },
  cai: { role: 'caissier' },
  intIn: { role: 'caissierInterim', from: -HOUR, until: HOUR },
  intOut: { role: 'caissierInterim', from: -2 * HOUR, until: -HOUR },
  rev: { role: 'caissier', status: 'revoked' },
};
const ACTIVE = ['dir', 'dirBis', 'fin', 'cai', 'intIn'];
/** `dirB` dirige un autre espace, `inconnu` a un compte sans fiche. */
const OUTSIDE = ['intOut', 'rev', 'dirB', 'inconnu'];

const member = ({ role, status = 'active', from, until }) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role, status,
  interimFrom: from === undefined ? null : Date.now() + from,
  interimUntil: until === undefined ? null : Date.now() + until,
  bookIds: [],
});

/** Comme CrashReport.toMap. */
const report = (over = {}) => ({
  at: 1798444800000, version: '0.8.0', platform: 'web', type: 'StateError',
  stack: 'package:livre_de_caisse/app.dart:12:5', count: 1, ...over,
});
const without = (key) => {
  const r = report();
  delete r[key];
  return r;
};

let testEnv;
const as = (uid) => testEnv.authenticatedContext(uid).firestore();
const anon = () => testEnv.unauthenticatedContext().firestore();
const admin = (action) =>
  testEnv.withSecurityRulesDisabled((ctx) => action(ctx.firestore()));
const seed = (id) => admin((db) => db.doc(`${REPORTS}/${id}`).set(report()));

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
    await db.doc(WS).set({ name: 'Radio', ownerId: 'dir' });
    await db.doc('workspaces/wsB').set({ name: 'Autre', ownerId: 'dirB' });
    for (const [uid, m] of Object.entries(MEMBERS)) {
      await db.doc(`${WS}/members/${uid}`).set(member(m));
    }
    await db.doc('workspaces/wsB/members/dirB').set(member(MEMBERS.dir));
  });
});

/** `data` est refusé à la création, puis en remplacement de la fiche `id`. */
async function refusedBoth(db, id, data) {
  const ref = db.doc(`${REPORTS}/${id}`);
  await assertFails(ref.set(data));
  await seed(id);
  await assertFails(ref.set(data));
}

describe('Rapports de plantage : écriture', () => {
  for (const uid of ACTIVE) {
    it(`${uid} crée puis remplace ses fiches, de _0 à _9`, async () => {
      for (let i = 0; i < 10; i++) {
        const ref = as(uid).doc(`${REPORTS}/${uid}_${i}`);
        await assertSucceeds(ref.set(report()));
        await assertSucceeds(ref.set(report({ count: 2, version: '0.9.0' })));
      }
    });
  }

  for (const id of ['cai_10', 'cai_', 'cai', 'cai_a', 'cai_00', 'cai_-1', 'xcai_1', 'fin_0']) {
    it(`refusée au caissier sous le nom ${id}`, async () => {
      await refusedBoth(as('cai'), id, report());
    });
  }

  it("refusée au Directeur au nom d'un autre", async () => {
    await refusedBoth(as('dir'), 'cai_0', report());
  });

  for (const uid of OUTSIDE) {
    it(`refusée pour ${uid}`, async () => {
      await refusedBoth(as(uid), `${uid}_0`, report());
    });
  }

  it('refusée sans compte', async () => {
    await refusedBoth(anon(), 'cai_0', report());
    await refusedBoth(anon(), 'null_0', report());
  });

  for (const [what, data] of Object.entries({
    'un champ de plus': report({ message: 'Client Dupont' }),
    ...Object.fromEntries(
      Object.keys(report()).map((k) => [`sans ${k}`, without(k)]),
    ),
    'date à virgule': report({ at: 1798444800000.5 }),
    'date en texte': report({ at: '2026-12-28' }),
    'date nulle': report({ at: 0 }),
    'nombre de fois à virgule': report({ count: 1.5 }),
    'aucune fois': report({ count: 0 }),
    'trop de fois': report({ count: 1000001 }),
    'version vide': report({ version: '' }),
    'version longue': report({ version: '1'.repeat(21) }),
    'plateforme inconnue': report({ platform: 'Jeanne' }),
    'type vide': report({ type: '' }),
    'type de 101 caractères': report({ type: 'x'.repeat(101) }),
    'type en nombre': report({ type: 3 }),
    'pile de 4 001 caractères': report({ stack: 'x'.repeat(4001) }),
    'pile en liste': report({ stack: ['x'] }),
  })) {
    it(`refusée : ${what}`, () => refusedBoth(as('cai'), 'cai_0', data));
  }

  it('acceptée aux limites', async () => {
    const ref = as('cai').doc(`${REPORTS}/cai_0`);
    await assertSucceeds(ref.set(report({
      type: 'x'.repeat(100), stack: 'x'.repeat(4000), count: 1000000,
    })));
    await assertSucceeds(ref.set(report({ stack: '' })));
    for (const platform of ['web', 'android', 'macos', 'windows']) {
      await assertSucceeds(ref.set(report({ platform })));
    }
  });
});

describe('Rapports de plantage : lecture', () => {
  it('Directeur seul, une par une ou en liste', async () => {
    await seed('cai_0');
    assert.equal(
      (await assertSucceeds(as('dir').collection(REPORTS).get())).size, 1,
    );
    await assertSucceeds(as('dir').doc(`${REPORTS}/cai_0`).get());
    await assertSucceeds(
      as('dir').collection(REPORTS).where('at', '<', 9e12).get(),
    );
  });

  it('refusée à tous les autres, même pour les siennes', async () => {
    for (const uid of [...ACTIVE.slice(1), ...OUTSIDE]) {
      await seed(`${uid}_0`);
      await assertFails(as(uid).collection(REPORTS).get());
      await assertFails(as(uid).doc(`${REPORTS}/${uid}_0`).get());
    }
    await assertFails(anon().collection(REPORTS).get());
    await assertFails(anon().doc(`${REPORTS}/cai_0`).get());
  });
});

describe('Rapports de plantage : suppression', () => {
  it('chacun supprime les siennes, même absentes', async () => {
    for (const uid of ACTIVE) {
      const ref = as(uid).doc(`${REPORTS}/${uid}_9`);
      await assertSucceeds(ref.delete());
      await seed(`${uid}_9`);
      await assertSucceeds(ref.delete());
    }
  });

  it('le Directeur supprime toutes les autres', async () => {
    await seed('cai_0');
    await assertSucceeds(as('dir').doc(`${REPORTS}/cai_0`).delete());
    await assertSucceeds(as('dir').doc(`${REPORTS}/parti_3`).delete());
  });

  it("refusée pour celles d'un autre, et sans compte", async () => {
    await seed('dir_0');
    for (const uid of ['dirBis', 'fin', 'cai', ...OUTSIDE]) {
      await assertFails(as(uid).doc(`${REPORTS}/dir_0`).delete());
    }
    await assertFails(as('cai').doc(`${REPORTS}/cai_10`).delete());
    await assertFails(anon().doc(`${REPORTS}/dir_0`).delete());
  });

  it('partir supprime sa fiche et ses dix rapports ensemble', async () => {
    await seed('cai_0');
    const db = as('cai');
    await assertSucceeds(db.runTransaction(async (tx) => {
      await tx.get(db.doc(`${WS}/members/cai`));
      for (let i = 0; i < 10; i++) tx.delete(db.doc(`${REPORTS}/cai_${i}`));
      tx.delete(db.doc(`${WS}/members/cai`));
    }));
    await admin(async (all) => {
      assert.equal((await all.collection(REPORTS).get()).size, 0);
    });
  });

  it('fiche déjà partie : ses dix rapports partent encore', async () => {
    await seed('cai_0');
    await admin((all) => all.doc(`${WS}/members/cai`).delete());
    const db = as('cai');
    await assertSucceeds(db.runTransaction(async (tx) => {
      const me = await tx.get(db.doc(`${WS}/members/cai`));
      assert.equal(me.exists, false);
      for (let i = 0; i < 10; i++) tx.delete(db.doc(`${REPORTS}/cai_${i}`));
    }));
    await admin(async (all) => {
      assert.equal((await all.collection(REPORTS).get()).size, 0);
    });
  });
});
