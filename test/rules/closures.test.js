// Tests des règles des clôtures de caisse (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'une écriture complète
// et bien formée, acceptée telle quelle (premier test de chaque groupe), dont
// une seule chose change : un refus ne peut donc pas venir d'un document mal
// formé.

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
const MAX = 100000000000;
const bookPath = (b) => `${WS}/books/${b}`;
const closurePath = (b, id) => `${bookPath(b)}/closures/${id}`;
const auditPath = (id) => `${WS}/audit/${id}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1', 'bArch'] },
  fin2: { role: 'chargeFinances', bookIds: ['b1'] },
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

// --- Documents, comme les écrit lib/data/closure_repository.dart ------------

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

/** 100 $ attendus, 95 $ comptés (détaillés) ; 200 FC des deux côtés. */
const closure = (uid, over = {}) => ({
  expectedUsdCents: 10000, expectedCdfCents: 20000,
  countedUsdCents: 9500, countedCdfCents: 20000,
  billsUsd: { 50: 1, 20: 2, 5: 1 }, billsCdf: {}, note: 'Manque 5 $',
  status: 'submitted', submittedByUid: uid, submittedByName: 'Nom',
  submittedAsInterim: MEMBERS[uid]?.role === 'caissierInterim',
  // Un intérimaire saisit dans sa période, donc maintenant.
  submittedAtMs: MEMBERS[uid]?.role === 'caissierInterim'
    ? Date.now() : 1700000000000,
  validatedByUid: null, validatedByName: null, validatedAtMs: null,
  validatedBalanceUsdCents: null, validatedBalanceCdfCents: null,
  lastAuditId: null, rev: 1, ...over,
});

const submit = (uid, over = {}, { b = 'b1', id = 'cNew' } = {}) =>
  as(uid).doc(closurePath(b, id)).set(closure(uid, over));

/** Lot {clôture, audit}. `c` modifie la clôture, `entry` l'audit (`null`
 * l'omet). */
function traced(uid, action, base, options = {}) {
  const { c = {}, entry = {}, b = 'b1', id = 'cSub', auditId = 'aNew' } = options;
  const db = as(uid);
  const batch = db.batch();
  batch.update(db.doc(closurePath(b, id)), {
    ...base, lastAuditId: auditId, rev: 2, ...c,
  });
  if (entry !== null) {
    batch.set(db.doc(auditPath(auditId)), {
      at: FieldValue.serverTimestamp(), uid, name: 'Nom',
      role: MEMBERS[uid].role,
      asInterim: MEMBERS[uid].role === 'caissierInterim',
      action, bookId: b, targetId: id, detail: 'Clôture', ...entry,
    });
  }
  return batch.commit();
}
const validate = (uid, options) =>
  traced(uid, 'closureValidated', {
    status: 'validated', validatedByUid: uid, validatedByName: 'Nom',
    validatedAtMs: 1700000000002,
    validatedBalanceUsdCents: 10000, validatedBalanceCdfCents: 20000,
  }, options);
const remove = (uid, options) =>
  traced(uid, 'closureDeleted', { status: 'deleted' }, options);

const VALIDATED = {
  status: 'validated', validatedByUid: 'fin2', validatedByName: 'Nom',
  validatedAtMs: 1700000000001, validatedBalanceUsdCents: 10000,
  validatedBalanceCdfCents: 20000, lastAuditId: 'aOld', rev: 2,
};
const DELETED = { status: 'deleted', lastAuditId: 'aOld2', rev: 2 };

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
    }
    for (const [b, id, data] of [
      ['b1', 'cSub', closure('cai')],
      ['b1', 'cFin', closure('fin')],
      ['b1', 'cDir', closure('dir')],
      ['b1', 'cVal', closure('cai', VALIDATED)],
      ['b1', 'cDel', closure('cai', DELETED)],
      ['b2', 'cSub', closure('other')],
      ['bArch', 'cSub', closure('cai')],
    ]) {
      await db.doc(closurePath(b, id)).set(data);
    }
    // Entrée ancienne, pour la même clôture : elle ne doit pas resservir.
    await db.doc(auditPath('aOld')).set({
      at: new Date(), uid: 'fin', name: 'Nom', role: 'chargeFinances',
      asInterim: false, action: 'closureValidated', bookId: 'b1',
      targetId: 'cSub', detail: '',
    });
  });
});

// --- Tests ------------------------------------------------------------------

describe('Clôtures : soumission', () => {
  it('cas de base : le Caissier soumet, le livre ne bouge pas', async () => {
    const before = await read(bookPath('b1'));
    await assertSucceeds(submit('cai'));
    assert.deepEqual(await read(bookPath('b1')), before);
    assert.equal((await read(closurePath('b1', 'cNew'))).status, 'submitted');
  });

  for (const uid of ['dir', 'fin', 'intIn']) {
    it(`${uid} soumet aussi`, () => assertSucceeds(submit(uid)));
  }

  it('sans détail, avec un écart nul, un compté nul ou un attendu négatif', async () => {
    await assertSucceeds(submit('cai', {
      countedUsdCents: 0, countedCdfCents: MAX, billsUsd: {}, billsCdf: {},
      note: '', expectedUsdCents: -500,
    }));
  });

  it('toutes les coupures, dans les deux devises', async () => {
    await assertSucceeds(submit('cai', {
      billsUsd: { 100: 1, 50: 1, 20: 1, 10: 1, 5: 1, 1: 1 },
      countedUsdCents: 18600,
      billsCdf: {
        20000: 1, 10000: 1, 5000: 1, 1000: 1, 500: 1, 200: 1, 100: 1, 50: 1,
      },
      countedCdfCents: 3685000,
    }));
  });

  for (const uid of ['other', 'none', 'finOther', 'rev', 'revFin', 'intPast', 'intFuture']) {
    it(`refusée pour ${uid}`, () => assertFails(submit(uid)));
  }

  for (const c of INTERIM_CASES) {
    it(`intérim, ${c.name} : ${c.ok ? 'acceptée' : 'refusée'}`, async () => {
      const { member: fields, at } = interimCase(c);
      await admin((db) => db.doc(`${WS}/members/intIn`).update(fields));
      const sent = submit('intIn', { submittedAtMs: at });
      await (c.ok ? assertSucceeds : assertFails)(sent);
    });
  }

  it('refusée sans compte ou sans fiche de membre', async () => {
    await assertFails(
      anon().doc(closurePath('b1', 'cNew')).set(closure('cai')),
    );
    const stranger = testEnv.authenticatedContext('inconnu').firestore();
    await assertFails(
      stranger.doc(closurePath('b1', 'cNew')).set(closure('inconnu')),
    );
  });

  it('refusée sur un livre archivé ou absent', async () => {
    await assertFails(submit('cai', {}, { b: 'bArch' }));
    await assertFails(submit('dir', {}, { b: 'bArch' }));
    await assertFails(submit('dir', {}, { b: 'inconnu' }));
  });

  const REFUSED = {
    'compté négatif en USD': { countedUsdCents: -1, billsUsd: {} },
    'compté négatif en CDF': { countedCdfCents: -1 },
    'compté énorme en USD': { countedUsdCents: MAX + 1, billsUsd: {} },
    'compté énorme en CDF': { countedCdfCents: MAX + 1 },
    'compté non entier': { countedCdfCents: 10.5 },
    'attendu non entier': { expectedUsdCents: '10000' },
    'attendu absent': { expectedCdfCents: null },
    'attendu énorme': { expectedUsdCents: 1e15 + 1 },
    'attendu très négatif': { expectedCdfCents: -1e15 - 1 },
    'nombre de billets négatif': { billsUsd: { 50: 2, 5: -1 } },
    'nombre de billets négatif en CDF': {
      billsCdf: { 100: 3, 50: -2 },
    },
    'nombre de billets énorme': {
      billsUsd: { 1: 100001 }, countedUsdCents: 10000100,
    },
    'nombre de billets non entier': { billsUsd: { 10: 9.5 } },
    'coupure USD inconnue': { billsUsd: { 50: 1, 20: 2, 5: 1, 2: 0 } },
    'coupure CDF inconnue': { billsCdf: { 200: 1, 25: 0 } },
    'coupure CDF dans le détail USD': {
      billsUsd: { 50: 1, 20: 2, 5: 1, 500: 0 },
    },
    'détail USD différent du total': { countedUsdCents: 9600 },
    'détail CDF différent du total': { billsCdf: { 100: 1 } },
    'détail qui n\'est pas une table': { billsUsd: [] },
    'note trop longue': { note: 'x'.repeat(501) },
    'note absente': { note: null },
    'note en liste': { note: ['x'] },
    'déjà validée': VALIDATED,
    'statut « validated » seul': { status: 'validated' },
    'statut « deleted »': { status: 'deleted' },
    'statut inconnu': { status: 'autre' },
    'révision 2': { rev: 2 },
    'révision 0': { rev: 0 },
    'soumise au nom d\'un autre': { submittedByUid: 'fin' },
    'nom vide': { submittedByName: '' },
    'nom d\'un autre': { submittedByName: 'Autre' },
    'intérim inventé': { submittedAsInterim: true },
    'date nulle': { submittedAtMs: 0 },
    'date non entière': { submittedAtMs: '1700000000000' },
    'date lointaine': { submittedAtMs: Date.now() + 48 * HOUR },
    'validateur renseigné': { validatedByUid: 'fin' },
    'nom de validateur renseigné': { validatedByName: 'Nom' },
    'date de validation renseignée': { validatedAtMs: 1700000000000 },
    'solde USD de validation renseigné': { validatedBalanceUsdCents: 10000 },
    'solde CDF de validation renseigné': { validatedBalanceCdfCents: 20000 },
    'entrée d\'audit renseignée': { lastAuditId: 'aOld' },
    'champ en trop': { approved: true },
  };
  for (const [name, over] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(submit('cai', over)));
  }

  // Total juste et positif : seul le nombre négatif est en faute.
  for (const [currency, values] of [
    ['Usd', [100, 50, 20, 10, 5, 1]],
    ['Cdf', [20000, 10000, 5000, 1000, 500, 200, 100, 50]],
  ]) {
    for (const v of values) {
      const other = v === values[0] ? values[1] : values[0];
      const detail = (n) => ({
        [`bills${currency}`]: { [other]: 3, [v]: n },
        [`counted${currency}Cents`]: 100 * (3 * other + n * v),
      });
      it(`refusée : −1 billet de ${v} (${currency})`, async () => {
        await assertFails(submit('cai', detail(-1)));
        await assertSucceeds(submit('cai', detail(1)));
      });
    }
  }

  it('refusée : champ manquant', async () => {
    const data = closure('cai');
    delete data.submittedAsInterim;
    await assertFails(as('cai').doc(closurePath('b1', 'cNew')).set(data));
  });

  it('refusée : intérim caché', () =>
    assertFails(submit('intIn', { submittedAsInterim: false })));

  it('ne remplace pas une clôture existante', async () => {
    await assertFails(submit('cai', { note: 'Autre' }, { id: 'cSub' }));
    await assertFails(submit('dir', {}, { id: 'cVal' }));
  });
});

// Le plus grand document valide, par l'appelant le plus coûteux : l'ajout d'une
// condition aux règles peut le refuser en dépassant 1000 expressions par requête.
describe('Clôtures : la plus grande passe pour un intérimaire', () => {
  for (const [name, { from, until, grace }] of Object.entries({
    'en période': { from: -20 * 24 * HOUR, until: 24 * HOUR },
    'en délai de grâce': { from: -20 * 24 * HOUR, until: -24 * HOUR },
  }).flatMap(([name, period]) => [
    [name, period],
    [`${name}, délai de 30 jours`, { ...period, grace: 30 }],
  ])) {
    it(name, async () => {
      const uid = 'intIn';
      const displayName = 'x'.repeat(100);
      const bookIds = Array.from({ length: 30 }, (_, i) => `z${i}`);
      await admin((db) => db.doc(`${WS}/members/${uid}`).set({
        ...member({
          role: 'caissierInterim', bookIds: [...bookIds, 'b1'], from, until,
        }),
        displayName,
        ...(grace !== undefined && { interimGraceDays: grace }),
      }));
      await assertSucceeds(as(uid).doc(closurePath('b1', 'cBig')).set(
        closure(uid, {
          billsUsd: { 100: 1, 50: 1, 20: 1, 10: 1, 5: 1, 1: 1 },
          countedUsdCents: 18600,
          billsCdf: {
            20000: 1, 10000: 1, 5000: 1, 1000: 1, 500: 1, 200: 1, 100: 1, 50: 1,
          },
          countedCdfCents: 3685000,
          note: 'x'.repeat(500),
          submittedByName: displayName,
          submittedAsInterim: true,
          submittedAtMs: Date.now() - 48 * HOUR,
        }),
      ));
    });
  }
});

describe('Clôtures : validation', () => {
  it('cas de base : le Chargé valide, le livre ne bouge pas', async () => {
    const before = await read(bookPath('b1'));
    await assertSucceeds(validate('fin'));
    assert.deepEqual(await read(bookPath('b1')), before);
    const c = await read(closurePath('b1', 'cSub'));
    assert.equal(c.status, 'validated');
    assert.equal(c.countedUsdCents, 9500);
    assert.equal((await read(auditPath('aNew'))).action, 'closureValidated');
  });

  it('le Directeur valide celle d\'un autre et la sienne', async () => {
    await assertSucceeds(validate('dir'));
    await assertSucceeds(validate('dir', { id: 'cDir', auditId: 'aNew2' }));
  });

  it('le Chargé ne valide pas la sienne, un autre Chargé si', async () => {
    await assertFails(validate('fin', { id: 'cFin' }));
    await assertSucceeds(validate('fin2', { id: 'cFin' }));
  });

  it('possible sur un livre archivé depuis la soumission', () =>
    assertSucceeds(validate('fin', { b: 'bArch' })));

  for (const uid of ['cai', 'intIn', 'none', 'finOther', 'revFin', 'other']) {
    it(`refusée pour ${uid}`, () => assertFails(validate(uid)));
  }

  it('le solde enregistré est celui du livre au moment de valider', async () => {
    await admin((db) =>
      db.doc(bookPath('b1')).update({ balanceUsdCents: 9500 }));
    // L'ancien solde, pourtant égal à l'attendu, ne passe plus.
    await assertFails(validate('fin'));
    await assertSucceeds(validate('fin', {
      c: { validatedBalanceUsdCents: 9500 },
    }));
  });

  const REFUSED = {
    'solde USD faux': { c: { validatedBalanceUsdCents: 9500 } },
    'solde CDF faux': { c: { validatedBalanceCdfCents: 0 } },
    'solde absent': {
      c: { validatedBalanceUsdCents: null, validatedBalanceCdfCents: null },
    },
    'au nom d\'un autre': { c: { validatedByUid: 'dir' } },
    'nom vide': { c: { validatedByName: '' } },
    'nom d\'un autre': { c: { validatedByName: 'Autre' } },
    'sans date': { c: { validatedAtMs: null } },
    'date lointaine': { c: { validatedAtMs: Date.now() + 48 * HOUR } },
    'révision inchangée': { c: { rev: 1 } },
    'révision sautée': { c: { rev: 3 } },
    'statut inchangé': { c: { status: 'submitted' } },
    'statut inconnu': { c: { status: 'autre' } },
    'compté changé': { c: { countedUsdCents: 10000, billsUsd: {} } },
    'attendu changé': { c: { expectedUsdCents: 9500 } },
    'détail changé': { c: { billsUsd: {} } },
    'note changée': { c: { note: 'Rien' } },
    'soumetteur changé': { c: { submittedByUid: 'dir' } },
    'date de soumission changée': { c: { submittedAtMs: 1700000000001 } },
    'intérim changé': { c: { submittedAsInterim: true } },
    'champ en trop': { c: { approved: true } },
    'sans entrée d\'audit': { entry: null },
    'ancienne entrée d\'audit': { entry: null, auditId: 'aOld' },
    'audit d\'une autre action': { entry: { action: 'closureDeleted' } },
    'audit d\'une autre clôture': { entry: { targetId: 'cFin' } },
    'audit d\'un autre livre': { entry: { bookId: 'b2' } },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(validate('fin', options)));
  }

  it('refusée si déjà validée ou supprimée, même par le Directeur', async () => {
    for (const id of ['cVal', 'cDel']) {
      await assertFails(validate('dir', { id, c: { rev: 3 } }));
    }
    await assertSucceeds(validate('fin'));
    await assertFails(validate('dir', { auditId: 'aNew2', c: { rev: 3 } }));
  });
});

describe('Clôtures : suppression', () => {
  it('cas de base : le Chargé supprime une clôture non validée', async () => {
    await assertSucceeds(remove('fin'));
    const c = await read(closurePath('b1', 'cSub'));
    assert.equal(c.status, 'deleted');
    assert.equal(c.validatedByUid, null);
  });

  it('le Directeur aussi, et le Chargé supprime la sienne', async () => {
    await assertSucceeds(remove('dir'));
    await assertSucceeds(remove('fin', { id: 'cFin', auditId: 'aNew2' }));
  });

  for (const uid of ['cai', 'intIn', 'none', 'finOther', 'revFin']) {
    it(`refusée pour ${uid}`, () => assertFails(remove(uid)));
  }

  it('une clôture validée ne se supprime plus', async () => {
    await assertFails(remove('dir', { id: 'cVal', c: { rev: 3 } }));
    await assertFails(remove('fin', { id: 'cVal', c: { rev: 3 } }));
  });

  it('une clôture supprimée ne change plus', async () => {
    await assertFails(remove('dir', { id: 'cDel', c: { rev: 3 } }));
    await assertFails(as('dir').doc(closurePath('b1', 'cDel'))
      .update({ status: 'submitted', rev: 3 }));
  });

  const REFUSED = {
    'révision inchangée': { c: { rev: 1 } },
    'champ changé en même temps': { c: { note: 'Rien' } },
    'validateur renseigné': { c: { validatedByUid: 'fin' } },
    'sans entrée d\'audit': { entry: null },
    'audit d\'une autre action': { entry: { action: 'closureValidated' } },
    'audit d\'une autre clôture': { entry: { targetId: 'cFin' } },
    'audit d\'un autre livre': { entry: { bookId: 'b2' } },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(remove('fin', options)));
  }

  for (const status of ['validated', 'submitted', 'autre']) {
    it(`refusée : statut « ${status} » avec l'audit d'une suppression`, () =>
      assertFails(remove('fin', { c: { status } })));
  }

  it('jamais de suppression physique', async () => {
    for (const id of ['cSub', 'cVal', 'cDel']) {
      await assertFails(as('dir').doc(closurePath('b1', id)).delete());
    }
  });

  it('une clôture soumise ne se corrige pas, même par son auteur', async () => {
    await assertFails(as('cai').doc(closurePath('b1', 'cSub'))
      .update({ note: 'Corrigée' }));
    await assertFails(as('dir').doc(closurePath('b1', 'cSub'))
      .update({ countedUsdCents: 10000, billsUsd: {}, rev: 2 }));
  });
});

describe('Clôtures : nombres à virgule flottante, par l\'API REST', () => {
  // Le SDK écrit tout nombre entier comme un entier ; un autre client peut
  // envoyer 10000.0 (doubleValue), égal à 10000 pour les règles, mais que
  // l'application ne sait pas relire. Voir aussi rules.test.js.
  const root = 'projects/demo-livre-de-caisse/databases/(default)/documents';
  const double = (v) => ({ double: v });

  const valueOf = (v) => {
    if (v === null) return { nullValue: null };
    if (typeof v === 'string') return { stringValue: v };
    if (typeof v === 'boolean') return { booleanValue: v };
    if (typeof v === 'number') return { integerValue: String(v) };
    if ('double' in v) return { doubleValue: v.double };
    return { mapValue: { fields: fieldsOf(v) } };
  };
  const fieldsOf = (data) => Object.fromEntries(
    Object.entries(data).map(([k, v]) => [k, valueOf(v)]),
  );

  /** Jeton non signé, accepté par l'émulateur, avec les règles appliquées. */
  const token = (uid) => {
    const part = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
    const claims = { user_id: uid, sub: uid, email: `${uid}@radio.cd` };
    return `${part({ alg: 'none', typ: 'JWT' })}.${part(claims)}.`;
  };

  async function commit(uid, writes) {
    const res = await fetch(
      `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/${root}:commit`,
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

  const submitRest = (over = {}) => commit('cai', [{
    update: {
      name: `${root}/${closurePath('b1', 'cNew')}`,
      fields: fieldsOf(closure('cai', over)),
    },
    currentDocument: { exists: false },
  }]);

  /** Étape sur cSub par le Chargé, avec son entrée d'audit. */
  const stepRest = (action, base, over) => {
    const data = { ...base, lastAuditId: 'aNew', rev: 2, ...over };
    return commit('fin', [
      {
        update: {
          name: `${root}/${closurePath('b1', 'cSub')}`,
          fields: fieldsOf(data),
        },
        updateMask: { fieldPaths: Object.keys(data) },
        currentDocument: { exists: true },
      },
      {
        update: {
          name: `${root}/${auditPath('aNew')}`,
          fields: fieldsOf({
            uid: 'fin', name: 'Nom', role: 'chargeFinances', asInterim: false,
            action, bookId: 'b1', targetId: 'cSub', detail: 'Clôture',
          }),
        },
        updateTransforms: [
          { fieldPath: 'at', setToServerValue: 'REQUEST_TIME' },
        ],
        currentDocument: { exists: false },
      },
    ]);
  };
  const validateRest = (over = {}) => stepRest('closureValidated', {
    status: 'validated', validatedByUid: 'fin', validatedByName: 'Nom',
    validatedAtMs: 1700000000002,
    validatedBalanceUsdCents: 10000, validatedBalanceCdfCents: 20000,
  }, over);
  const removeRest = (over = {}) =>
    stepRest('closureDeleted', { status: 'deleted' }, over);

  /** Champs de la soumission, réécrits à l'identique mais en virgule. */
  const SUBMITTED = {
    expectedUsdCents: double(10000), expectedCdfCents: double(20000),
    countedUsdCents: double(9500), countedCdfCents: double(20000),
    submittedAtMs: double(1700000000000),
    billsUsd: { 50: double(1), 20: 2, 5: 1 },
  };
  const CASES = [
    ['soumission', submitRest, {
      ...SUBMITTED,
      rev: double(1),
    }],
    ['validation', validateRest, {
      ...SUBMITTED,
      rev: double(2),
      validatedAtMs: double(1700000000002),
      validatedBalanceUsdCents: double(10000),
      validatedBalanceCdfCents: double(20000),
    }],
    ['suppression', removeRest, { ...SUBMITTED, rev: double(2) }],
  ];
  for (const [step, send, fields] of CASES) {
    it(`contrôle : ${step} en entiers acceptée`, async () => {
      assert.equal(await send(), 200);
    });
    for (const [field, value] of Object.entries(fields)) {
      it(`${step} refusée : ${field} à virgule`, async () => {
        assert.equal(await send({ [field]: value }), 403);
      });
    }
  }

  for (const [step, send] of [
    ['validation', validateRest], ['suppression', removeRest],
  ]) {
    it(`${step} : chaque coupure reste un entier`, async () => {
      const billsUsd = { 100: 1, 50: 1, 20: 1, 10: 1, 5: 1, 1: 1 };
      const billsCdf = {
        20000: 1, 10000: 1, 5000: 1, 1000: 1, 500: 1, 200: 1, 100: 1, 50: 1,
      };
      await admin((db) => db.doc(closurePath('b1', 'cSub')).update({
        billsUsd, countedUsdCents: 18600, billsCdf, countedCdfCents: 3685000,
      }));
      for (const [field, bills] of Object.entries({ billsUsd, billsCdf })) {
        for (const v of Object.keys(bills)) {
          const forged = { [field]: { ...bills, [v]: double(1) } };
          assert.equal(await send(forged), 403, `${field} ${v}`);
        }
      }
      assert.equal(await send({ billsUsd, billsCdf }), 200);
    });
  }

  it('contrôle : le détail CDF en entiers passe, à virgule non', async () => {
    assert.equal(await submitRest({ billsCdf: { 100: double(2) } }), 403);
    assert.equal(await submitRest({ billsCdf: { 100: 2 } }), 200);
  });
});

describe('Clôtures : journal et lecture', () => {
  it('un Caissier ne crée pas d\'entrée d\'audit de clôture', async () => {
    const entry = (uid, action) => as(uid).doc(auditPath('aSeul')).set({
      at: FieldValue.serverTimestamp(), uid, name: 'Nom',
      role: MEMBERS[uid].role, asInterim: false, action, bookId: 'b1',
      targetId: 'cSub', detail: '',
    });
    for (const action of ['closureValidated', 'closureDeleted']) {
      await assertFails(entry('cai', action));
    }
    await assertSucceeds(entry('fin', 'closureDeleted'));
  });

  const list = (db, b = 'b1') =>
    db.collection(`${bookPath(b)}/closures`)
      .orderBy('submittedAtMs', 'desc').limit(50).get();

  it('la liste triée de l\'application, pour qui a le livre', async () => {
    // Un intérimaire hors période garde ses livres en lecture.
    for (const uid of ['dir', 'fin', 'cai', 'intIn', 'intPast']) {
      const snap = await assertSucceeds(list(as(uid)));
      assert.equal(snap.size, 5, uid);
      await assertSucceeds(as(uid).doc(closurePath('b1', 'cSub')).get());
    }
  });

  it('refusée aux autres', async () => {
    for (const uid of ['other', 'none', 'finOther', 'rev', 'revFin']) {
      await assertFails(list(as(uid)));
      await assertFails(as(uid).doc(closurePath('b1', 'cSub')).get());
    }
    await assertFails(list(anon()));
  });
});
