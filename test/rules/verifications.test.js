// Tests des règles des fiches publiques (`verifications/{id}`), lues sans
// compte par la page du code QR (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'un lot complet, accepté
// tel quel (cas de base), dont une seule chose change. Les entiers à virgule de
// la fiche, que ce SDK ne sait pas écrire, sont dans doubles.test.js ; les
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
const { ficheOf, ficheChanges, fichePath } = require('./fiches');

const { FieldValue } = firebase.firestore;
const DAY = 24 * 60 * 60 * 1000;
const TODAY = 19700 * DAY;
const WS = 'workspaces/wsA';
const docPath = (id) => `${WS}/documents/${id}`;
const auditPath = (id) => `${WS}/audit/${id}`;

const MEMBERS = {
  dir: 'directeur', fin: 'chargeFinances', cai: 'caissier',
  int: 'caissierInterim', rev: 'chargeFinances',
};
const WRITERS = ['dir', 'fin'];
/** Révoqué, Caissier, intérimaire, et un compte sans fiche de membre. */
const NON_WRITERS = ['rev', 'cai', 'int', 'inconnu'];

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

// --- Données ----------------------------------------------------------------

const line = (over = {}) => ({
  qtyHundredths: 100, unit: 'mois', designation: 'Spot', unitPriceCents: 9500,
  ...over,
});
/** `n` lignes identiques, sauf la ligne d'indice `at`, qui reçoit `over`. */
const lines = (n, at, over) =>
  Array.from({ length: n }, (_, i) => line(i === at ? over : {}));

const document = (uid, over = {}) => ({
  type: 'invoice', number: '145/DR-RTCMALI/2026', dateMs: TODAY,
  currency: 'USD', clientId: 'c1', clientName: 'Étoile ONG', title: '',
  subject: 'Diffusion', intro: 'Privé', validUntilMs: TODAY + 30 * DAY,
  dueMs: null, discountCents: 500, showWords: true, footnote: 'Privé',
  deposit: '50 %', delay: '10 jours', warranty: '1 an', sourceDocId: null,
  lines: lines(60), sections: [], status: 'pending', totalCents: 569500,
  createdByUid: uid, createdByName: 'Nom', createdAsInterim: false,
  createdAt: 1700000000000, updatedAt: null, lastAuditId: 'aNew', rev: 1,
  ...over,
});
const QUOTE = {
  type: 'quote', status: 'sent', lines: [], discountCents: 0,
  sections: [{ name: 'Studio', items: lines(2) }], totalCents: 19000,
};

const entry = (uid, action, targetId, over = {}) => ({
  at: FieldValue.serverTimestamp(), uid, name: 'Nom',
  role: MEMBERS[uid] ?? 'chargeFinances', asInterim: MEMBERS[uid] === 'caissierInterim',
  action, bookId: null, targetId, detail: 'Facture 145', ...over,
});

/**
 * Crée `dNew` et sa fiche : `d` change le document (et la fiche qui le copie),
 * `f` change la fiche seule ; `fiche: null` ou `doc: null` l'omet.
 */
function create(uid, { d = {}, f = {}, without, fiche, doc } = {}) {
  const db = as(uid);
  const data = document(uid, d);
  const copy = ficheOf(data, f);
  if (without) delete copy[without];
  const batch = db.batch();
  if (doc !== null) batch.set(db.doc(docPath('dNew')), data);
  if (fiche !== null) batch.set(db.doc(fichePath('dNew')), copy);
  return batch
    .set(db.doc(auditPath('aNew')), entry(uid, 'documentCreated', 'dNew'))
    .commit();
}

/**
 * Révision suivante du document `id` et de sa fiche ; `f` change la fiche
 * seule ; `fiche: null` ou `doc: null` l'omet.
 */
function step(uid, {
  id = 'inv', d = { subject: 'Corrigé' }, f = {}, rev = 2, fiche, doc,
} = {}) {
  const db = as(uid);
  const changes = {
    ...d, updatedAt: 1700000000001, lastAuditId: 'aNew', rev,
  };
  const action =
    d.status === 'cancelled' ? 'documentCancelled' : 'documentEdited';
  const batch = db.batch();
  if (doc !== null) batch.update(db.doc(docPath(id)), changes);
  if (fiche !== null) {
    batch.update(db.doc(fichePath(id)), { ...ficheChanges(changes), ...f });
  }
  return batch
    .set(db.doc(auditPath('aNew')), entry(uid, action, id))
    .commit();
}
const CANCELLED = { status: 'cancelled' };

/** Retire (ou rétablit) une fiche ; `over` modifie l'audit, `null` l'omet. */
function toggle(uid, withdrawn, {
  id = withdrawn ? 'inv' : 'hidden', f = {}, over = {}, auditId = 'aNew',
} = {}) {
  const db = as(uid);
  const batch = db.batch().update(db.doc(fichePath(id)), {
    withdrawn, withdrawAuditId: auditId, ...f,
  });
  if (over !== null) {
    const action = withdrawn ? 'verificationWithdrawn' : 'verificationRestored';
    batch.set(db.doc(auditPath(auditId)), entry(uid, action, id, over));
  }
  return batch.commit();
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
    const now = Date.now();
    for (const [uid, role] of Object.entries(MEMBERS)) {
      const interim = role === 'caissierInterim';
      await db.doc(`${WS}/members/${uid}`).set({
        displayName: 'Nom', email: 'nom@radio.cd', phone: null, role,
        status: uid === 'rev' ? 'revoked' : 'active',
        interimFrom: interim ? now - DAY : null,
        interimUntil: interim ? now + DAY : null, bookIds: ['b1'],
      });
    }
    // Facture, facture annulée, devis, et facture dont la fiche est retirée.
    const old = { lastAuditId: 'aOld' };
    for (const [id, d, f] of [
      ['inv', old, {}],
      ['off', { ...old, status: 'cancelled' }, {}],
      ['quo', { ...old, ...QUOTE }, {}],
      ['hidden', old, { withdrawn: true, withdrawAuditId: 'aOld' }],
    ]) {
      const data = document('fin', d);
      await db.doc(docPath(id)).set(data);
      await db.doc(fichePath(id)).set(ficheOf(data, f));
    }
    // Entrée ancienne, pour la même cible : elle ne ressert pas.
    await db.doc(auditPath('aOld')).set({
      ...entry('fin', 'verificationWithdrawn', 'inv'), at: new Date(),
    });
  });
});

// --- Lecture ----------------------------------------------------------------

describe('Fiches : lecture', () => {
  it('sans compte : valide, annulée, absente', async () => {
    const get = async (id) =>
      assertSucceeds(anon().doc(fichePath(id)).get());
    assert.equal((await get('inv')).data().status, 'valid');
    assert.equal((await get('off')).data().status, 'cancelled');
    assert.equal((await get('absente')).exists, false);
  });

  it('fiche retirée : refusée sans compte, à un inconnu et à un révoqué', async () => {
    await assertFails(anon().doc(fichePath('hidden')).get());
    await assertFails(as('inconnu').doc(fichePath('hidden')).get());
    await assertFails(as('rev').doc(fichePath('hidden')).get());
  });

  for (const uid of ['dir', 'fin', 'cai', 'int']) {
    it(`fiche retirée : lue par ${uid}`, () =>
      assertSucceeds(as(uid).doc(fichePath('hidden')).get()));
  }

  it('sans livre : la fiche retirée est refusée, la fiche publique se lit', async () => {
    const member = (uid) => `${WS}/members/${uid}`;
    await admin(async (db) => {
      for (const uid of ['fin', 'cai', 'int', 'dir']) {
        await db.doc(member(uid)).update({ bookIds: [] });
      }
    });
    for (const uid of ['fin', 'cai', 'int']) {
      await assertFails(as(uid).doc(fichePath('hidden')).get());
      await assertSucceeds(as(uid).doc(fichePath('inv')).get());
      const none = await assertSucceeds(as(uid).doc(fichePath('absente')).get());
      assert.equal(none.exists, false);
    }
    // Le Directeur n'a pas besoin de liste de livres.
    await assertSucceeds(as('dir').doc(fichePath('hidden')).get());
    // Un livre rendu, la fiche se relit.
    await admin((db) => db.doc(member('cai')).update({ bookIds: ['b1'] }));
    await assertSucceeds(as('cai').doc(fichePath('hidden')).get());
  });

  it('ni liste ni recherche, même pour le Directeur', async () => {
    for (const db of [anon(), as('dir'), as('fin')]) {
      const all = db.collection('verifications');
      await assertFails(all.get());
      await assertFails(all.limit(1).get());
      await assertFails(all.where('withdrawn', '==', false).get());
      await assertFails(
        all.where('number', '==', '145/DR-RTCMALI/2026').get(),
      );
      await assertFails(
        all.where(firebase.firestore.FieldPath.documentId(), '==', 'inv').get(),
      );
    }
  });

  it('l\'identifiant de la fiche n\'ouvre pas le document', async () => {
    await assertFails(anon().doc(docPath('inv')).get());
    await assertFails(as('inconnu').doc(docPath('inv')).get());
  });
});

// --- Création ---------------------------------------------------------------

describe('Fiches : création', () => {
  for (const uid of WRITERS) {
    it(`cas de base : ${uid} crée une facture, puis un devis`, async () => {
      await assertSucceeds(create(uid));
      const fiche = await read(fichePath('dNew'));
      assert.equal(Object.keys(fiche).length, 22);
      assert.equal(fiche.amountCents, 569500);
      await admin(async (db) => {
        for (const p of [docPath, fichePath, auditPath]) {
          await db.doc(p(p === auditPath ? 'aNew' : 'dNew')).delete();
        }
      });
      await assertSucceeds(create(uid, { d: QUOTE }));
    });
  }

  it('un document sans sa fiche, une fiche sans document : refusés', async () => {
    await assertFails(create('fin', { fiche: null }));
    await assertFails(create('fin', { doc: null }));
    await assertFails(
      as('dir').doc(fichePath('dNew')).set(ficheOf(document('dir'))),
    );
  });

  // Une valeur plausible par clé, différente de celle du document.
  const DIFFERENT = {
    ws: 'wsB', kind: 'proforma', number: '146/DR-RTCMALI/2026',
    dateMs: TODAY + DAY, currency: 'CDF', amountCents: 569501,
    client: 'Autre', subject: '', validUntilMs: null, lines: lines(59),
    sections: [{ name: 'x', items: [] }], discountCents: 0, deposit: '',
    delay: '11 jours', warranty: '', docNumber: '145', status: 'cancelled',
    replacedBy: 'inv', withdrawn: true, withdrawAuditId: 'aNew', rev: 2,
  };
  it('chaque clé a son cas de refus, sauf le signataire', () => {
    assert.deepEqual(
      Object.keys({ ...DIFFERENT, signer: '' }).sort(),
      Object.keys(ficheOf(document('fin'))).sort(),
    );
  });
  for (const [key, value] of Object.entries(DIFFERENT)) {
    it(`refusée : ${key} diffère du document`, () =>
      assertFails(create('fin', { f: { [key]: value } })));
  }

  const REFUSED = {
    'un seul prix changé, sur la 51ᵉ ligne': {
      lines: lines(60, 50, { unitPriceCents: 9501 }),
    },
    'une désignation changée, sur la dernière ligne': {
      lines: lines(60, 59, { designation: 'Spots' }),
    },
    'une clé de plus dans une ligne': { lines: lines(60, 3, { note: 'x' }) },
    'introduction en trop': { intro: 'Privé' },
    'auteur en trop': { createdByName: 'Nom' },
    'client du répertoire en trop': { clientId: 'c1' },
    'signataire de 251 caractères': { signer: 's'.repeat(251) },
    'signataire nul': { signer: null },
    'signataire en liste': { signer: ['Awa'] },
    'statut « replaced »': { status: 'replaced' },
    'statut du document': { status: 'pending' },
    'type « receipt »': { kind: 'receipt' },
    'espace en chemin': { ws: 'wsA/documents/x' },
    'espace nul': { ws: null },
  };
  for (const [name, f] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(create('fin', { f })));
  }

  it('refusée : une rubrique de devis altérée', () =>
    assertFails(create('fin', {
      d: QUOTE,
      f: { sections: [{ name: 'Studio', items: lines(2, 1, { unit: '' }) }] },
    })));

  for (const key of Object.keys(ficheOf(document('fin')))) {
    it(`refusée : clé ${key} absente`, () =>
      assertFails(create('fin', { without: key })));
  }

  it('signataire vide ou de 250 caractères : permis', async () => {
    await assertSucceeds(create('fin', { f: { signer: 'é'.repeat(250) } }));
    await admin((db) => Promise.all([
      db.doc(docPath('dNew')).delete(), db.doc(fichePath('dNew')).delete(),
      db.doc(auditPath('aNew')).delete(),
    ]));
    await assertSucceeds(create('fin', { f: { signer: '' } }));
  });

  it('document de 100 lignes aux textes maximaux accentués : permis', async () => {
    const e = (n) => 'é'.repeat(n);
    const d = {
      number: e(60), clientName: e(120), title: e(120), subject: e(300),
      intro: e(500), footnote: e(500), deposit: e(120), delay: e(120),
      warranty: e(120), totalCents: 100000000000,
      lines: Array.from({ length: 100 }, () =>
        line({ unit: e(20), designation: e(300) })),
    };
    await assertSucceeds(create('fin', { d, f: { signer: e(250) } }));
    const size = Buffer.byteLength(JSON.stringify(await read(fichePath('dNew'))));
    assert.ok(size > 65000 && size < 90000, `${size} octets`);
  });

  for (const uid of NON_WRITERS) {
    it(`refusée pour ${uid}, avec ou sans le document`, async () => {
      await assertFails(create(uid));
      await assertFails(create(uid, { doc: null }));
    });
  }

  it('refusée sans compte', () =>
    assertFails(
      anon().doc(fichePath('dNew')).set(ficheOf(document('fin'))),
    ));

  it('une fiche existante n\'est ni recréée ni supprimée', async () => {
    for (const uid of [...WRITERS, ...NON_WRITERS]) {
      const ref = as(uid).doc(fichePath('inv'));
      await assertFails(ref.set(ficheOf(document('fin'))));
      await assertFails(ref.delete());
    }
    await assertFails(anon().doc(fichePath('inv')).delete());
  });
});

// --- Copie suivante ---------------------------------------------------------

describe('Fiches : copie d\'une modification ou d\'une annulation', () => {
  for (const uid of WRITERS) {
    it(`cas de base : ${uid} modifie, avec un nouveau signataire`, async () => {
      await assertSucceeds(step(uid, { f: { signer: 'Autre' } }));
      const fiche = await read(fichePath('inv'));
      assert.equal(fiche.subject, 'Corrigé');
      assert.equal(fiche.signer, 'Autre');
      assert.equal(fiche.rev, 2);
    });

    it(`cas de base : ${uid} annule`, async () => {
      await assertSucceeds(step(uid, { d: CANCELLED }));
      assert.equal((await read(fichePath('inv'))).status, 'cancelled');
    });
  }

  it('le document sans la fiche, la fiche sans le document : refusés', async () => {
    for (const d of [undefined, CANCELLED]) {
      await assertFails(step('fin', { d, fiche: null }));
      await assertFails(step('fin', { d, doc: null }));
    }
  });

  it('annuler en laissant la fiche « valid » : refusé', async () => {
    await assertFails(step('dir', { d: CANCELLED, f: { status: 'valid' } }));
    // Même sans toucher au statut de la fiche.
    const db = as('dir');
    await assertFails(
      db.batch()
        .update(db.doc(docPath('inv')), {
          ...CANCELLED, updatedAt: 1700000000001, lastAuditId: 'aNew', rev: 2,
        })
        .update(db.doc(fichePath('inv')), { rev: 2 })
        .set(db.doc(auditPath('aNew')), entry('dir', 'documentCancelled', 'inv'))
        .commit(),
    );
  });

  it('remettre « valid » une fiche annulée : refusé', async () => {
    for (const uid of WRITERS) {
      const ref = as(uid).doc(fichePath('off'));
      await assertFails(ref.update({ status: 'valid' }));
      await assertFails(ref.update({ status: 'valid', rev: 2 }));
      await assertFails(ref.set({ ...ficheOf(document('fin')), rev: 2 }));
      await assertFails(step(uid, { id: 'off', d: { status: 'pending' } }));
    }
  });

  const REFUSED = {
    'modification absente de la fiche': { subject: 'Diffusion' },
    'autre montant': { amountCents: 1 },
    'un seul prix changé, sur la 51ᵉ ligne': {
      lines: lines(60, 50, { unitPriceCents: 9501 }),
    },
    'statut annulé sans annulation': { status: 'cancelled' },
    'statut « replaced »': { status: 'replaced' },
    'révision inchangée': { rev: 1 },
    'révision sautée': { rev: 3 },
    'autre espace': { ws: 'wsB' },
    'autre type': { kind: 'quote' },
    'facture liée': { docNumber: '1' },
    'remplacée par': { replacedBy: 'off' },
    'retirée au passage': { withdrawn: true, withdrawAuditId: 'aNew' },
    'clé en trop': { intro: 'Privé' },
    'clé ôtée': { delay: FieldValue.delete() },
    'signataire de 251 caractères': { signer: 's'.repeat(251) },
    'signataire ôté': { signer: FieldValue.delete() },
  };
  for (const [name, f] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(step('fin', { f })));
  }

  for (const uid of NON_WRITERS) {
    it(`refusée pour ${uid}`, async () => {
      await assertFails(step(uid));
      await assertFails(step(uid, { doc: null }));
      await assertFails(step(uid, { d: CANCELLED }));
      await assertFails(as(uid).doc(fichePath('inv')).update({ signer: 'X' }));
    });
  }

  it('refusée sans compte', () =>
    assertFails(anon().doc(fichePath('inv')).update({ status: 'cancelled', rev: 2 })));

  it('le signataire ne se change pas seul', () =>
    assertFails(as('dir').doc(fichePath('inv')).update({ signer: 'X' })));

  it('fiche retirée : le document se modifie, elle reste retirée', async () => {
    await assertSucceeds(step('fin', { id: 'hidden' }));
    const fiche = await read(fichePath('hidden'));
    assert.equal(fiche.withdrawn, true);
    assert.equal(fiche.subject, 'Corrigé');
    await assertFails(anon().doc(fichePath('hidden')).get());
  });

  it('fiche retirée : modifier le document ne la rétablit pas', () =>
    assertFails(step('fin', { id: 'hidden', f: { withdrawn: false } })));
});

// --- Retrait ----------------------------------------------------------------

describe('Fiches : retrait', () => {
  for (const uid of WRITERS) {
    it(`${uid} retire puis rétablit, avec le journal`, async () => {
      await assertSucceeds(toggle(uid, true));
      await assertFails(anon().doc(fichePath('inv')).get());
      await assertSucceeds(toggle(uid, false, { id: 'inv', auditId: 'aNew2' }));
      await assertSucceeds(anon().doc(fichePath('inv')).get());
      assert.equal(
        (await read(auditPath('aNew2'))).action, 'verificationRestored',
      );
    });
  }

  for (const uid of NON_WRITERS) {
    it(`refusé pour ${uid}`, async () => {
      await assertFails(toggle(uid, true));
      await assertFails(toggle(uid, false));
      await assertFails(toggle(uid, true, { over: null }));
    });
  }

  it('refusé sans compte', () =>
    assertFails(anon().doc(fichePath('hidden')).update({
      withdrawn: false, withdrawAuditId: 'aOld',
    })));

  const REFUSED = {
    'sans journal': [true, { over: null }],
    'ancienne entrée du journal': [true, { over: null, auditId: 'aOld' }],
    'action inverse': [true, { over: { action: 'verificationRestored' } }],
    'rétablir avec l\'action du retrait': [
      false, { over: { action: 'verificationWithdrawn' } },
    ],
    'action d\'un document': [true, { over: { action: 'documentEdited' } }],
    'journal d\'une autre fiche': [true, { over: { targetId: 'quo' } }],
    'montant changé': [true, { f: { amountCents: 1 } }],
    'statut changé': [true, { f: { status: 'cancelled' } }],
    'révision avancée': [true, { f: { rev: 2 } }],
    'déjà retirée': [true, { id: 'hidden' }],
    'déjà visible': [false, { id: 'inv' }],
    'retrait non booléen': [true, { f: { withdrawn: 'oui' } }],
    'retrait nul': [true, { f: { withdrawn: null } }],
    'fiche absente': [true, { id: 'absente' }],
  };
  for (const [name, [withdrawn, options]] of Object.entries(REFUSED)) {
    it(`refusé : ${name}`, () =>
      assertFails(toggle('dir', withdrawn, options)));
  }

  it('ni Caissier ni intérimaire n\'écrit ces actions au journal', async () => {
    for (const uid of ['cai', 'int']) {
      for (const action of ['verificationWithdrawn', 'verificationRestored']) {
        await assertFails(
          as(uid).doc(auditPath('aSeul')).set(entry(uid, action, 'inv')),
        );
      }
    }
  });
});
