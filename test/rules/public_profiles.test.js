// Tests des règles des coordonnées publiques de la radio
// (`publicProfiles/{ws}`, firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part de l'écriture complète
// que le Directeur a le droit de faire (premier test), dont une seule chose
// change. Un `create` et un `update` passent par les mêmes contrôles : chaque
// cas est essayé sur les deux.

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

const { FieldValue } = firebase.firestore;
const HOUR = 60 * 60 * 1000;
const PROFILE = 'publicProfiles/wsA';

/** Fiche de chaque personne dans l'espace wsA. */
const MEMBERS = {
  dir: { role: 'directeur' },
  // Le rôle sans être propriétaire de l'espace.
  dirBis: { role: 'directeur' },
  fin: { role: 'chargeFinances' },
  cai: { role: 'caissier' },
  intIn: { role: 'caissierInterim', from: -HOUR, until: HOUR },
  rev: { role: 'chargeFinances', status: 'revoked' },
};
/** `dirB` dirige un autre espace, `inconnu` a un compte sans fiche. */
const OTHERS = ['dirBis', 'fin', 'cai', 'intIn', 'rev', 'dirB', 'inconnu'];

const member = ({ role, status = 'active', from, until }) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role, status,
  interimFrom: from === undefined ? null : Date.now() + from,
  interimUntil: until === undefined ? null : Date.now() + until,
  bookIds: [],
});

/** Comme PublicProfile.toMap. */
const profile = (over = {}) => ({
  name: 'Radio Maniema Libertés', phone: '+243812345678',
  whatsapp: '243812345678', email: 'contact@radio.cd', address: 'Kindu',
  rccm: 'CD/KIN/1', idNat: '01-93', ...over,
});

let testEnv;
const as = (uid) => testEnv.authenticatedContext(uid).firestore();
const anon = () => testEnv.unauthenticatedContext().firestore();
const admin = (action) =>
  testEnv.withSecurityRulesDisabled((ctx) => action(ctx.firestore()));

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
    await db.doc('workspaces/wsA').set({ name: 'Radio', ownerId: 'dir' });
    await db.doc('workspaces/wsB').set({ name: 'Autre', ownerId: 'dirB' });
    for (const [uid, m] of Object.entries(MEMBERS)) {
      await db.doc(`workspaces/wsA/members/${uid}`).set(member(m));
    }
    await db.doc('workspaces/wsB/members/dirB').set(member(MEMBERS.dir));
    await db.doc('workspaces/wsA/organization/main').set({ legalName: 'R' });
  });
});

const seed = () => admin((db) => db.doc(PROFILE).set(profile()));

/** `data` est refusé à la création, puis en remplacement de la fiche. */
async function refusedBoth(uid, data) {
  await assertFails(as(uid).doc(PROFILE).set(data));
  await seed();
  await assertFails(as(uid).doc(PROFILE).set(data));
}

describe('Coordonnées publiques : lecture', () => {
  it('sans compte, une par une ; absente, elle se lit comme telle', async () => {
    assert.equal((await assertSucceeds(anon().doc(PROFILE).get())).exists, false);
    await seed();
    const snap = await assertSucceeds(anon().doc(PROFILE).get());
    assert.deepEqual(snap.data(), profile());
  });

  it('avec un compte, membre ou non', async () => {
    await seed();
    for (const uid of ['dir', ...OTHERS]) {
      await assertSucceeds(as(uid).doc(PROFILE).get());
    }
  });

  it('jamais listées ni cherchées, même par le Directeur', async () => {
    await seed();
    for (const db of [anon(), as('dir')]) {
      const all = db.collection('publicProfiles');
      await assertFails(all.get());
      await assertFails(all.limit(1).get());
      await assertFails(all.where('phone', '==', '+243812345678').get());
    }
  });

  it('le profil de la radio reste illisible sans connexion', async () => {
    const org = anon().collection('workspaces/wsA/organization');
    await assertFails(org.doc('main').get());
    await assertFails(org.get());
    await assertFails(anon().doc('workspaces/wsA').get());
    await assertSucceeds(as('cai').doc('workspaces/wsA/organization/main').get());
  });
});

describe('Coordonnées publiques : écriture', () => {
  it('cas de base : le Directeur publie, puis corrige', async () => {
    await assertSucceeds(as('dir').doc(PROFILE).set(profile()));
    await assertSucceeds(as('dir').doc(PROFILE).set(profile({ name: 'Autre' })));
    await assertSucceeds(as('dir').doc(PROFILE).update({ phone: '' }));
  });

  for (const uid of OTHERS) {
    it(`refusée pour ${uid}`, async () => {
      await refusedBoth(uid, profile());
      await assertFails(as(uid).doc(PROFILE).update({ phone: '' }));
    });
  }

  it('refusée sans compte', async () => {
    await assertFails(anon().doc(PROFILE).set(profile()));
    await seed();
    await assertFails(anon().doc(PROFILE).set(profile()));
    await assertFails(anon().doc(PROFILE).update({ phone: '' }));
  });

  it('refusée pour un autre espace, ou un espace absent', async () => {
    for (const ws of ['wsB', 'wsZ']) {
      await assertFails(as('dir').doc(`publicProfiles/${ws}`).set(profile()));
    }
    await assertFails(as('dir').doc(`${PROFILE}/x/y`).set(profile()));
  });

  it('suppression refusée à tous', async () => {
    await seed();
    for (const db of [as('dir'), as('fin'), as('cai'), anon()]) {
      await assertFails(db.doc(PROFILE).delete());
    }
  });

  const ACCEPTED = {
    'seul le nom': {
      phone: '', whatsapp: '', email: '', address: '', rccm: '', idNat: '',
    },
    'textes au plafond': {
      name: 'é'.repeat(120), email: 'e'.repeat(120), address: 'a'.repeat(300),
      rccm: 'r'.repeat(60), idNat: 'i'.repeat(60),
    },
    'nom d\'un caractère, numéros de 8 chiffres': {
      name: 'R', phone: '+12345678', whatsapp: '12345678',
    },
    'numéros de 15 chiffres': {
      phone: `+${'1'.repeat(15)}`, whatsapp: '1'.repeat(15),
    },
  };
  for (const [name, over] of Object.entries(ACCEPTED)) {
    it(`acceptée : ${name}`, async () => {
      await assertSucceeds(as('dir').doc(PROFILE).set(profile(over)));
      await assertSucceeds(as('dir').doc(PROFILE).set(profile(over)));
    });
  }

  const REFUSED = {
    'clé en trop': { uid: 'dir' },
    'adresse d\'un membre': { createdByEmail: 'dir@radio.cd' },
    'note interne': { note: '' },
    'nom vide': { name: '' },
    'nom de 121 caractères': { name: 'n'.repeat(121) },
    'téléphone en lien': { phone: 'javascript:x' },
    'téléphone sans +': { phone: '243812345678' },
    'téléphone avec espaces': { phone: '+243 812 345 678' },
    'téléphone commençant par 0': { phone: '+0812345678' },
    'téléphone de 7 chiffres': { phone: '+1234567' },
    'téléphone de 16 chiffres': { phone: `+${'1'.repeat(16)}` },
    'téléphone suivi d\'une ligne': { phone: '+243812345678\n' },
    'téléphone suivi d\'un lien': { phone: '+243812345678\njavascript:x' },
    'WhatsApp avec +': { whatsapp: '+243812345678' },
    'WhatsApp en lien': { whatsapp: '243812345678?text=x' },
    'WhatsApp commençant par 0': { whatsapp: '08123456789' },
    'WhatsApp de 7 chiffres': { whatsapp: '1234567' },
    'WhatsApp de 16 chiffres': { whatsapp: '1'.repeat(16) },
    'WhatsApp suivi d\'une ligne': { whatsapp: '243812345678\n' },
    'e-mail de 121 caractères': { email: 'e'.repeat(121) },
    'adresse de 301 caractères': { address: 'a'.repeat(301) },
    'RCCM de 61 caractères': { rccm: 'r'.repeat(61) },
    'Id. Nat. de 61 caractères': { idNat: 'i'.repeat(61) },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => refusedBoth('dir', profile(over)));
  }

  for (const key of Object.keys(profile())) {
    it(`refusée : clé ${key} absente, ou d'un autre type`, async () => {
      const data = profile();
      delete data[key];
      await refusedBoth('dir', data);
      for (const wrong of [null, 243812345678, true, ['x'], { a: 'x' },
        FieldValue.serverTimestamp()]) {
        await assertFails(as('dir').doc(PROFILE).set(profile({ [key]: wrong })));
        await assertFails(as('dir').doc(PROFILE).update({ [key]: wrong }));
      }
      await assertFails(
        as('dir').doc(PROFILE).update({ [key]: FieldValue.delete() }));
    });
  }
});
