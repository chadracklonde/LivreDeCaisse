// Sauvegarde : le Directeur liste et compte chaque collection copiée
// (lib/domain/backup.dart), vide ou non. Un seul refus, et aucune sauvegarde ne
// se ferait.
//
// Même lancement que rules.test.js.

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { it, before, after } = require('node:test');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');

const WS = 'workspaces/wsA';
const root = path.join(__dirname, '..', '..');
const source = readFileSync(path.join(root, 'lib/domain/backup.dart'), 'utf8');

/** Noms de la liste Dart `name`. */
const names = (name) => [
  ...source.match(new RegExp(`const ${name} = \\[([^\\]]*)\\]`))[1]
    .matchAll(/'(\w+)'/g),
].map((m) => m[1]);
const photos = source.match(/const backupPhotos = '(\w+)'/)[1];

const paths = [
  ...names('backupCollections').map((n) => `${WS}/${n}`),
  ...[...names('backupBookCollections'), photos]
    .map((n) => `${WS}/books/b1/${n}`),
];

let testEnv;
before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'demo-livre-de-caisse',
    firestore: {
      rules: readFileSync(path.join(root, 'firestore.rules'), 'utf8'),
    },
  });
  await testEnv.clearFirestore();
});
after(() => testEnv.cleanup());

const db = (uid) =>
  testEnv.authenticatedContext(uid, { email: `${uid}@radio.cd` }).firestore();
/** Une page, triée comme dans l'application. */
const list = (uid, p) => db(uid).collection(p).orderBy('__name__').limit(500).get();

async function checkAll() {
  const { getCountFromServer } = require('firebase/firestore');
  for (const p of paths) {
    await assertSucceeds(list('dir', p));
    // L'API de compatibilité ne compte pas : la requête modulaire dessous.
    await assertSucceeds(getCountFromServer(db('dir').collection(p)._delegate));
  }
}

it('le Directeur liste et compte tout, vide puis rempli', async () => {
  assert.equal(paths.length, 24);
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const admin = ctx.firestore();
    await admin.doc(WS).set({ name: 'Radio', ownerId: 'dir' });
    for (const [uid, role] of [['dir', 'directeur'], ['fin', 'chargeFinances']]) {
      await admin.doc(`${WS}/members/${uid}`).set({
        displayName: 'Nom', email: `${uid}@radio.cd`, phone: null, role,
        status: 'active', interimFrom: null, interimUntil: null,
        bookIds: role === 'directeur' ? [] : ['b1'],
      });
    }
  });
  await checkAll();
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    for (const p of paths) await ctx.firestore().doc(`${p}/x1`).set({ n: 1 });
  });
  await checkAll();
});

it('le Chargé des finances ne liste ni les livres ni le journal', async () => {
  await assertFails(list('fin', `${WS}/books`));
  await assertFails(list('fin', `${WS}/audit`));
});
