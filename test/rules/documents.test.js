// Tests des règles des documents (factures, pro forma, devis), des clients,
// des articles, de la numérotation et des réglages (firestore.rules).
//
// Même lancement que rules.test.js. Chaque refus part d'une écriture complète
// et bien formée, acceptée telle quelle (premier test de chaque groupe), dont
// une seule chose change : un refus ne peut donc pas venir d'un document mal
// formé. Les entiers réécrits à virgule sont dans doubles.test.js. Chaque
// écriture part avec sa fiche publique, qui suit le document même quand il est
// faux ; la fiche a ses propres tests dans verifications.test.js.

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
const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const WS = 'workspaces/wsA';
const MAX = 100000000000;
/** Première date refusée : 1er janvier 2100. */
const Y2100 = 4102444800000;
const TODAY = 19700 * DAY;
const docPath = (id) => `${WS}/documents/${id}`;
const auditPath = (id) => `${WS}/audit/${id}`;

const MEMBERS = {
  dir: { role: 'directeur' },
  fin: { role: 'chargeFinances', bookIds: ['b1'] },
  revFin: { role: 'chargeFinances', status: 'revoked', bookIds: ['b1'] },
  cai: { role: 'caissier', bookIds: ['b1'] },
  rev: { role: 'caissier', status: 'revoked', bookIds: ['b1'] },
  intIn: { role: 'caissierInterim', bookIds: ['b1'], from: -HOUR, until: HOUR },
  intPast: {
    role: 'caissierInterim', bookIds: ['b1'], from: -2 * HOUR, until: -1000,
  },
  intFuture: {
    role: 'caissierInterim', bookIds: ['b1'], from: HOUR, until: 2 * HOUR,
  },
  finNo: { role: 'chargeFinances' },
  caiNo: { role: 'caissier' },
  intNo: { role: 'caissierInterim', from: -HOUR, until: HOUR },
};
const WRITERS = ['dir', 'fin'];
/** Membres sans aucun livre : aucun montant ne leur est ouvert. */
const BOOKLESS = ['finNo', 'caiNo', 'intNo'];
/** Membres non révoqués, ayant un livre, qui n'écrivent rien ici. */
const READERS = ['cai', 'intIn', 'intPast', 'intFuture'];
/** Ni lecture ni écriture ; `inconnu` a un compte mais pas de fiche. */
const OUTSIDERS = ['rev', 'revFin', 'inconnu'];
const NON_WRITERS = [...READERS, ...OUTSIDERS];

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

// --- Documents, comme les écrit Document.toMap ------------------------------

const member = ({ role, status = 'active', bookIds = [], from, until }) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role, status,
  interimFrom: from === undefined ? null : Date.now() + from,
  interimUntil: until === undefined ? null : Date.now() + until,
  bookIds,
});

const line = (over = {}) => ({
  qtyHundredths: 100, unit: 'mois', designation: 'Spot', unitPriceCents: 9500,
  ...over,
});
const section = (name = 'Studio') => ({ name, items: [line()] });
const times = (n, value) => Array.from({ length: n }, () => value);

/** Ce qui change d'un type à l'autre. */
const BY_TYPE = {
  invoice: { lines: [line()], sections: [], status: 'pending' },
  proforma: { lines: [line()], sections: [], status: 'sent' },
  quote: { lines: [], sections: [section()], status: 'sent' },
};
const TYPES = Object.keys(BY_TYPE);

const document = (uid, type = 'invoice', over = {}) => ({
  type, number: '145/DR-RTCMALI/2026', dateMs: TODAY, currency: 'USD',
  clientId: 'c1', clientName: 'Étoile ONG', title: '', subject: 'Diffusion',
  intro: '', validUntilMs: null, dueMs: null, discountCents: 0,
  showWords: true, footnote: '', deposit: '', delay: '', warranty: '',
  sourceDocId: null, totalCents: 9500,
  createdByUid: uid, createdByName: 'Nom',
  createdAsInterim: MEMBERS[uid]?.role === 'caissierInterim',
  createdAt: 1700000000000, updatedAt: null, lastAuditId: 'aNew', rev: 1,
  ...BY_TYPE[type], ...over,
});

const auditEntry = (uid, action, targetId, over = {}) => ({
  at: FieldValue.serverTimestamp(), uid, name: 'Nom',
  role: MEMBERS[uid]?.role ?? 'chargeFinances',
  asInterim: MEMBERS[uid]?.role === 'caissierInterim',
  action, bookId: null, targetId, detail: 'Facture 145', ...over,
});

/**
 * Lot {document et sa fiche, audit}. `entry` modifie l'audit (`null` l'omet).
 */
function commit(uid, action, write, { id, entry = {}, auditId = 'aNew' }) {
  const db = as(uid);
  const batch = db.batch();
  write(batch, db.doc(docPath(id)), db.doc(fichePath(id)));
  if (entry !== null) {
    batch.set(db.doc(auditPath(auditId)), auditEntry(uid, action, id, entry));
  }
  return batch.commit();
}

/** `d` modifie le document ; `without` en ôte une clé. */
function create(uid, { type, d = {}, without, id = 'dNew', ...rest } = {}) {
  const data = document(uid, type, d);
  if (without) delete data[without];
  return commit(
    uid,
    'documentCreated',
    (batch, ref, fiche) => batch.set(ref, data).set(fiche, ficheOf(data)),
    { id, ...rest },
  );
}

const change = (action, base) =>
  (uid, { d = {}, id = 'invoice', auditId = 'aNew', ...rest } = {}) => {
    const changes = {
      updatedAt: 1700000000001, lastAuditId: auditId, rev: 2, ...base, ...d,
    };
    return commit(
      uid,
      action,
      (batch, ref, fiche) =>
        batch.update(ref, changes).update(fiche, ficheChanges(changes)),
      { id, auditId, ...rest },
    );
  };
const edit = change('documentEdited', { subject: 'Corrigé' });
const cancel = change('documentCancelled', { status: 'cancelled' });

async function read(name) {
  let data;
  await admin(async (db) => {
    data = (await db.doc(name).get()).data();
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

const CLIENT = {
  name: 'Étoile ONG', address: 'Kindu', phone: '+243810000000',
  kind: 'customer',
};
const ARTICLE = {
  designation: 'Spot', unit: 'mois', unitPriceCents: 9500, currency: 'USD',
};
const numbering = (uid, over = {}) => ({
  lastNumber: '145/DR-RTCMALI/2026', setByUid: uid, setAt: 1700000000000,
  ...over,
});
const SETTINGS = {
  showWordsDefault: true, strikeEmptyRows: true,
  signOffLabel: 'POUR LA RADIO MALI',
};

beforeEach(async () => {
  await testEnv.clearFirestore();
  await admin(async (db) => {
    await db.doc('config/app').set({ workspaceId: 'wsA' });
    await db.doc(WS).set({ name: 'Radio', ownerId: 'dir' });
    for (const [uid, m] of Object.entries(MEMBERS)) {
      await db.doc(`${WS}/members/${uid}`).set(member(m));
    }
    const old = { lastAuditId: 'aOld' };
    for (const type of TYPES) {
      for (const [id, over] of [
        [type, old], [`${type}Off`, { ...old, status: 'cancelled' }],
      ]) {
        const data = document('fin', type, over);
        await db.doc(docPath(id)).set(data);
        await db.doc(fichePath(id)).set(ficheOf(data));
      }
    }
    await db.doc(`${WS}/clients/c1`).set(CLIENT);
    await db.doc(`${WS}/articles/a1`).set(ARTICLE);
    await db.doc(`${WS}/numbering/invoice`).set(numbering('fin'));
    await db.doc(`${WS}/docSettings/main`).set(SETTINGS);
    // Entrées anciennes, pour les mêmes cibles : elles ne resservent pas.
    for (const [id, action, targetId] of [
      ['aOld', 'documentEdited', 'invoice'],
      ['aOldNew', 'documentCreated', 'dNew'],
      ['aOldOff', 'documentCancelled', 'invoice'],
    ]) {
      await db.doc(auditPath(id)).set({
        ...auditEntry('fin', action, targetId), at: new Date(),
      });
    }
  });
});

// --- Documents --------------------------------------------------------------

describe('Documents : lecture', () => {
  const list = (db) =>
    db.collection(`${WS}/documents`).orderBy('dateMs', 'desc').limit(150).get();
  const lastOf = (db) =>
    db.collection(`${WS}/documents`).where('type', '==', 'invoice')
      .orderBy('createdAt', 'desc').limit(1).get();

  for (const uid of [...WRITERS, ...READERS]) {
    it(`${uid} lit un document et la liste`, async () => {
      await assertSucceeds(as(uid).doc(docPath('invoice')).get());
      assert.equal((await assertSucceeds(list(as(uid)))).size, 6);
      assert.equal((await assertSucceeds(lastOf(as(uid)))).size, 1);
    });
  }

  for (const uid of OUTSIDERS) {
    it(`refusée pour ${uid}`, async () => {
      await assertFails(as(uid).doc(docPath('invoice')).get());
      await assertFails(list(as(uid)));
    });
  }

  for (const uid of BOOKLESS) {
    it(`refusée sans livre (${uid}), pour toute sorte et tout état`, async () => {
      for (const type of TYPES) {
        await assertFails(as(uid).doc(docPath(type)).get());
        await assertFails(as(uid).doc(docPath(`${type}Off`)).get());
      }
      await assertFails(as(uid).doc(docPath('absent')).get());
      await assertFails(list(as(uid)));
      await assertFails(lastOf(as(uid)));
    });
  }

  it('le livre attribué ouvre la lecture, le livre retiré la ferme', async () => {
    const give = (bookIds) =>
      admin((db) => db.doc(`${WS}/members/caiNo`).update({ bookIds }));
    await give(['b1']);
    await assertSucceeds(as('caiNo').doc(docPath('invoice')).get());
    await assertSucceeds(list(as('caiNo')));
    await give([]);
    await assertFails(as('caiNo').doc(docPath('invoice')).get());
    await assertFails(list(as('caiNo')));
  });

  it('fiche sans champ bookIds : refusée, sauf au Directeur', async () => {
    for (const uid of ['fin', 'cai', 'intIn', 'dir']) {
      await admin((db) => db.doc(`${WS}/members/${uid}`)
        .update({ bookIds: FieldValue.delete() }));
      const check = uid === 'dir' ? assertSucceeds : assertFails;
      const refused = await check(as(uid).doc(docPath('invoice')).get());
      await check(list(as(uid)));
      // Un refus net : la règle rend faux, elle ne bute pas sur le champ.
      if (uid !== 'dir') assert.doesNotMatch(refused.message, /is undefined/);
    }
  });

  it('refusée sans compte', async () => {
    await assertFails(anon().doc(docPath('invoice')).get());
    await assertFails(list(anon()));
  });
});

describe('Documents : création', () => {
  for (const uid of WRITERS) {
    for (const type of TYPES) {
      it(`cas de base : ${uid} crée (${type}), avec audit`, async () => {
        await assertSucceeds(create(uid, { type }));
        assert.equal((await read(docPath('dNew'))).type, type);
        assert.equal((await read(auditPath('aNew'))).action, 'documentCreated');
      });
    }
  }

  for (const uid of NON_WRITERS) {
    it(`refusée pour ${uid}`, () => assertFails(create(uid)));
  }

  it('Chargé sans livre : acceptée comme avant, sans pouvoir la relire', async () => {
    await assertSucceeds(create('finNo'));
    await assertFails(as('finNo').doc(docPath('dNew')).get());
  });

  it('refusée au Caissier avec une entrée d\'audit déjà écrite', async () => {
    await assertFails(
      create('cai', { entry: null, d: { lastAuditId: 'aOldNew' } }),
    );
  });

  it('refusée sans compte', () =>
    assertFails(anon().doc(docPath('dNew')).set(document('dir'))));

  const ACCEPTED = {
    'textes au plafond': ['invoice', {
      number: 'n'.repeat(60), clientName: 'c'.repeat(120),
      title: 't'.repeat(120), subject: 's'.repeat(300), intro: 'i'.repeat(500),
      footnote: 'f'.repeat(500), deposit: 'a'.repeat(120),
      delay: 'd'.repeat(120), warranty: 'g'.repeat(120),
    }],
    'textes au plus court': ['invoice', {
      number: '1', clientName: 'c', subject: '', clientId: null,
    }],
    'facture avec remise': ['invoice', {
      discountCents: 500, totalCents: 9000,
    }],
    'échéance le jour même': ['invoice', { dueMs: TODAY }],
    'échéance plus tard': ['invoice', { dueMs: TODAY + 30 * DAY }],
    'total nul, remise entière': ['proforma', {
      discountCents: 9500, totalCents: 0,
    }],
    'total au plafond': ['invoice', { totalCents: MAX }],
    '100 lignes': ['invoice', { lines: times(100, line()) }],
    '26 rubriques': ['quote', { sections: times(26, section()) }],
    'devis sans client, accepté, avec validité': ['quote', {
      clientId: null, clientName: '', status: 'accepted',
      validUntilMs: TODAY + 30 * DAY,
    }],
    'pro forma acceptée, en francs, tirée d\'un devis': ['proforma', {
      status: 'accepted', currency: 'CDF', sourceDocId: 'quote',
    }],
    'sans montant en lettres': ['invoice', { showWords: false }],
  };
  for (const [name, [type, d]] of Object.entries(ACCEPTED)) {
    it(`acceptée : ${name}`, () =>
      assertSucceeds(create('fin', { type, d })));
  }

  const REFUSED = {
    'clé en trop': ['invoice', { approved: true }],
    'id dans le document': ['invoice', { id: 'dNew' }],
    'type inconnu': ['invoice', { type: 'receipt' }],
    'type nul': ['invoice', { type: null }],
    'facture marquée payée': ['invoice', { status: 'paid' }],
    'devis payé': ['quote', { status: 'paid' }],
    'devis en attente': ['quote', { status: 'pending' }],
    'pro forma payée': ['proforma', { status: 'paid' }],
    'facture envoyée': ['invoice', { status: 'sent' }],
    'facture acceptée': ['invoice', { status: 'accepted' }],
    'statut inconnu': ['invoice', { status: 'autre' }],
    'facture déjà annulée': ['invoice', { status: 'cancelled' }],
    'devis déjà annulé': ['quote', { status: 'cancelled' }],
    'facture sans ligne': ['invoice', { lines: [] }],
    'pro forma sans ligne': ['proforma', { lines: [] }],
    '101 lignes': ['invoice', { lines: times(101, line()) }],
    'lignes en table': ['invoice', { lines: { 0: line() } }],
    'lignes en texte': ['invoice', { lines: 'x' }],
    'facture avec rubriques': ['invoice', { sections: [section()] }],
    'rubriques nulles': ['invoice', { sections: null }],
    'devis sans rubrique': ['quote', { sections: [] }],
    '27 rubriques': ['quote', { sections: times(27, section()) }],
    'rubriques en table': ['quote', { sections: { 0: section() } }],
    'devis avec lignes': ['quote', { lines: [line()] }],
    'total négatif': ['invoice', { totalCents: -1 }],
    'total au-dessus du plafond': ['invoice', { totalCents: MAX + 1 }],
    'total décimal': ['invoice', { totalCents: 9500.5 }],
    'total en texte': ['invoice', { totalCents: '9500' }],
    'remise négative': ['invoice', { discountCents: -1 }],
    'remise au-dessus du plafond': ['invoice', { discountCents: MAX + 1 }],
    'remise sur un devis': ['quote', { discountCents: 1 }],
    'ancien acompte': ['invoice', { depositCents: 0 }],
    'échéance la veille': ['invoice', { dueMs: TODAY - DAY }],
    'échéance sur une pro forma': ['proforma', { dueMs: TODAY }],
    'échéance sur un devis': ['quote', { dueMs: TODAY }],
    'échéance hors bornes': ['invoice', { dueMs: Y2100 }],
    'échéance décimale': ['invoice', { dueMs: TODAY + 0.5 }],
    'échéance en texte': ['invoice', { dueMs: '2026' }],
    'date nulle': ['invoice', { dateMs: null }],
    'date à zéro': ['invoice', { dateMs: 0 }],
    'date négative': ['invoice', { dateMs: -DAY }],
    'date en 2100': ['invoice', { dateMs: Y2100 }],
    'date hors minuit UTC': ['invoice', { dateMs: TODAY + HOUR }],
    'validité hors bornes': ['quote', { validUntilMs: Y2100 }],
    'validité en texte': ['quote', { validUntilMs: '2026' }],
    'numéro vide': ['invoice', { number: '' }],
    'numéro de 61 caractères': ['invoice', { number: 'n'.repeat(61) }],
    'numéro entier': ['invoice', { number: 145 }],
    'devise inconnue': ['invoice', { currency: 'EUR' }],
    'facture sans client': ['invoice', { clientName: '' }],
    'pro forma sans client': ['proforma', { clientName: '' }],
    'client de 121 caractères': ['invoice', { clientName: 'c'.repeat(121) }],
    'client de devis de 121 caractères': ['quote', { clientName: 'c'.repeat(121) }],
    'client de devis nul': ['quote', { clientName: null }],
    'identifiant de client vide': ['invoice', { clientId: '' }],
    'identifiant de client avec barre': ['invoice', { clientId: 'a/b' }],
    'titre trop long': ['invoice', { title: 't'.repeat(121) }],
    'titre nul': ['invoice', { title: null }],
    'objet trop long': ['invoice', { subject: 's'.repeat(301) }],
    'objet nul': ['invoice', { subject: null }],
    'introduction trop longue': ['invoice', { intro: 'i'.repeat(501) }],
    'introduction en liste': ['invoice', { intro: ['x'] }],
    'mention trop longue': ['invoice', { footnote: 'f'.repeat(501) }],
    'mention en liste': ['invoice', { footnote: ['x'] }],
    'acompte en nombre': ['invoice', { deposit: 50 }],
    'acompte nul': ['invoice', { deposit: null }],
    'acompte en liste': ['invoice', { deposit: ['50 %'] }],
    'garantie nulle': ['invoice', { warranty: null }],
    'délai en nombre': ['quote', { delay: 10 }],
    'acompte, délai et garantie en nombres': ['invoice', {
      deposit: 1, delay: 2, warranty: 3,
    }],
    'acompte, délai et garantie en listes': ['invoice', {
      deposit: [], delay: [], warranty: [],
    }],
    'acompte, délai et garantie de 361 caractères': ['invoice', {
      deposit: 'a'.repeat(120), delay: 'd'.repeat(120), warranty: 'g'.repeat(121),
    }],
    'montant en lettres non booléen': ['invoice', { showWords: 1 }],
    'source vide': ['invoice', { sourceDocId: '' }],
    'source entière': ['invoice', { sourceDocId: 1 }],
    'nom d\'un autre': ['invoice', { createdByName: 'Autre' }],
    'au nom d\'un autre': ['invoice', { createdByUid: 'dir' }],
    'intérim inventé': ['invoice', { createdAsInterim: true }],
    'création nulle': ['invoice', { createdAt: null }],
    'création hors bornes': ['invoice', { createdAt: Y2100 }],
    'création en horodatage serveur': ['invoice', {
      createdAt: FieldValue.serverTimestamp(),
    }],
    'déjà modifié': ['invoice', { updatedAt: 1700000000001 }],
    'révision 0': ['invoice', { rev: 0 }],
    'révision 2': ['invoice', { rev: 2 }],
    'entrée d\'audit nulle': ['invoice', { lastAuditId: null }],
    'autre entrée d\'audit': ['invoice', { lastAuditId: 'aAutre' }],
  };
  for (const [name, [type, d]] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(create('fin', { type, d })));
  }

  for (const key of Object.keys(document('fin'))) {
    it(`refusée : clé ${key} absente`, () =>
      assertFails(create('fin', { without: key })));
  }

  const BAD_AUDIT = {
    'sans entrée d\'audit': { entry: null },
    'ancienne entrée d\'audit': { entry: null, d: { lastAuditId: 'aOldNew' } },
    'audit d\'une modification': { entry: { action: 'documentEdited' } },
    'audit d\'une annulation': { entry: { action: 'documentCancelled' } },
    'audit d\'un autre document': { entry: { targetId: 'invoice' } },
  };
  for (const [name, options] of Object.entries(BAD_AUDIT)) {
    it(`refusée : ${name}`, () => assertFails(create('fin', options)));
  }

  it('refusée : identifiant de document avec un point', () =>
    assertFails(create('fin', { id: 'a.b' })));

  // Le tiret est réservé aux reçus : `{source}-{rang}`.
  it('refusée : identifiant de document avec un tiret', async () => {
    for (const id of ['pay-1', '-pay', 'pay-']) {
      await assertFails(create('fin', { id }));
    }
  });

  it('acceptée : identifiant tiré par Firestore', () =>
    assertSucceeds(create('fin', {
      id: as('fin').collection(`${WS}/documents`).doc().id,
    })));

  it('ne remplace pas un document existant, même annulé', async () => {
    await assertFails(create('dir', { id: 'invoice' }));
    await assertFails(create('dir', { id: 'invoiceOff' }));
  });
});

describe('Documents : modification', () => {
  for (const uid of WRITERS) {
    for (const type of TYPES) {
      it(`cas de base : ${uid} modifie (${type}), avec audit`, async () => {
        await assertSucceeds(edit(uid, { id: type }));
        const d = await read(docPath(type));
        assert.equal(d.subject, 'Corrigé');
        assert.equal(d.createdByUid, 'fin');
      });
    }
  }

  for (const uid of NON_WRITERS) {
    it(`refusée pour ${uid}`, async () => {
      await assertFails(edit(uid));
      await assertFails(edit(uid, { d: { status: 'cancelled' } }));
    });
  }

  it('tout le contenu change, numéro compris', () =>
    assertSucceeds(edit('fin', {
      d: {
        number: '146/DR-RTCMALI/2026', dateMs: TODAY + DAY, currency: 'CDF',
        clientId: null, clientName: 'Autre', lines: [line(), line()],
        title: 'T', intro: 'I', validUntilMs: TODAY + DAY, discountCents: 1000,
        dueMs: TODAY + 2 * DAY, showWords: false, footnote: 'F', totalCents: 18000,
        deposit: '50 %', delay: '10 jours', warranty: '1 an',
      },
    })));

  it('un auteur renommé depuis n\'empêche rien', async () => {
    await admin((db) =>
      db.doc(docPath('invoice')).update({ createdByName: 'Ancien nom' }));
    await assertSucceeds(edit('fin'));
  });

  it('statut : aller et retour, révision après révision', async () => {
    await assertSucceeds(edit('fin', {
      id: 'quote', auditId: 'aNew3', d: { status: 'accepted' },
    }));
    await assertSucceeds(edit('fin', {
      id: 'quote', auditId: 'aNew4', d: { status: 'sent', rev: 3 },
    }));
  });

  const REFUSED = {
    'type changé (pro forma)': ['invoice', { type: 'proforma', status: 'sent' }],
    'pro forma devenue facture': ['proforma', { type: 'invoice', status: 'pending' }],
    'auteur changé': ['invoice', { createdByUid: 'dir' }],
    'nom d\'auteur changé': ['invoice', { createdByName: 'Autre' }],
    'intérim changé': ['invoice', { createdAsInterim: true }],
    'création changée': ['invoice', { createdAt: 1700000000001 }],
    'source changée': ['invoice', { sourceDocId: 'quote' }],
    'révision inchangée': ['invoice', { rev: 1 }],
    'révision sautée': ['invoice', { rev: 3 }],
    'révision en arrière': ['invoice', { rev: 0 }],
    'sans date de modification': ['invoice', { updatedAt: null }],
    'date de modification hors bornes': ['invoice', { updatedAt: Y2100 }],
    'clé en trop': ['invoice', { approved: true }],
    'clé ôtée': ['invoice', { footnote: FieldValue.delete() }],
    'acompte en nombre': ['invoice', { deposit: 50 }],
    'acompte, délai et garantie de 361 caractères': ['invoice', {
      warranty: 'g'.repeat(361),
    }],
    'statut d\'un autre type': ['invoice', { status: 'accepted' }],
    'facture marquée payée': ['invoice', { status: 'paid' }],
    'devis payé': ['quote', { status: 'paid' }],
    'lignes vidées': ['invoice', { lines: [] }],
    '101 lignes': ['invoice', { lines: times(101, line()) }],
    'rubriques vidées': ['quote', { sections: [] }],
    'numéro vidé': ['invoice', { number: '' }],
    'client vidé': ['invoice', { clientName: '' }],
    'total négatif': ['invoice', { totalCents: -1 }],
    'total au-dessus du plafond': ['invoice', { totalCents: MAX + 1 }],
    'ancien acompte': ['invoice', { depositCents: 0 }],
    'échéance la veille': ['invoice', { dueMs: TODAY - DAY }],
    'date avancée après l\'échéance': ['invoice', {
      dateMs: TODAY + DAY, dueMs: TODAY,
    }],
    'échéance sur une pro forma': ['proforma', { dueMs: TODAY }],
    'échéance sur un devis': ['quote', { dueMs: TODAY }],
    'annulation avec l\'audit d\'une modification': ['invoice', { status: 'cancelled' }],
  };
  for (const [name, [id, d]] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(edit('dir', { id, d })));
  }

  const BAD_AUDIT = {
    'sans entrée d\'audit': { entry: null },
    'ancienne entrée d\'audit': { entry: null, auditId: 'aOld' },
    'audit d\'une création': { entry: { action: 'documentCreated' } },
    'audit d\'une annulation': { entry: { action: 'documentCancelled' } },
    'audit d\'un autre document': { entry: { targetId: 'quote' } },
  };
  for (const [name, options] of Object.entries(BAD_AUDIT)) {
    it(`refusée : ${name}`, () => assertFails(edit('fin', options)));
  }
});

describe('Documents : transformation', () => {
  /** Nouvelle facture tirée du devis, qui passe à « Accepté » : un seul lot. */
  function transform(uid, { source = 'quote', second = true } = {}) {
    const db = as(uid);
    const data = document(uid, 'invoice', { sourceDocId: source });
    const changes = {
      status: 'accepted', updatedAt: 1700000000001,
      lastAuditId: second ? 'aNew2' : 'aNew', rev: 2,
    };
    const batch = db.batch()
      .set(db.doc(docPath('dNew')), data)
      .set(db.doc(fichePath('dNew')), ficheOf(data))
      .set(db.doc(auditPath('aNew')), auditEntry(uid, 'documentCreated', 'dNew'))
      .update(db.doc(docPath(source)), changes)
      .update(db.doc(fichePath(source)), ficheChanges(changes));
    if (second) {
      batch.set(db.doc(auditPath('aNew2')), auditEntry(uid, 'documentEdited', source));
    }
    return batch.commit();
  }

  for (const uid of WRITERS) {
    it(`${uid} : deux documents et deux entrées d'audit`, async () => {
      await assertSucceeds(transform(uid));
      assert.equal((await read(docPath('quote'))).status, 'accepted');
      assert.equal((await read(docPath('dNew'))).sourceDocId, 'quote');
    });
  }

  it('refusée au Caissier, à l\'intérimaire et depuis un document annulé', async () => {
    await assertFails(transform('cai'));
    await assertFails(transform('intIn'));
    await assertFails(transform('dir', { source: 'quoteOff' }));
  });

  it('une seule entrée d\'audit ne sert pas aux deux documents', () =>
    assertFails(transform('fin', { second: false })));
});

describe('Documents : annulation', () => {
  for (const uid of WRITERS) {
    for (const id of TYPES) {
      it(`cas de base : ${uid} annule (${id}), le numéro reste`, async () => {
        await assertSucceeds(cancel(uid, { id }));
        const d = await read(docPath(id));
        assert.equal(d.status, 'cancelled');
        assert.equal(d.number, '145/DR-RTCMALI/2026');
      });
    }
  }

  for (const uid of NON_WRITERS) {
    it(`refusée pour ${uid}`, () => assertFails(cancel(uid)));
  }

  const REFUSED = {
    'révision inchangée': { d: { rev: 1 } },
    'révision sautée': { d: { rev: 3 } },
    'sans date de modification': { d: { updatedAt: null } },
    'numéro changé en même temps': { d: { number: '1' } },
    'total changé en même temps': { d: { totalCents: 1 } },
    'auteur changé en même temps': { d: { createdByUid: 'dir' } },
    'clé en trop': { d: { approved: true } },
    'sans changer le statut': { d: { status: 'pending' } },
    'sans entrée d\'audit': { entry: null },
    'ancienne entrée d\'audit': { entry: null, auditId: 'aOldOff' },
    'audit d\'une modification': { entry: { action: 'documentEdited' } },
    'audit d\'un autre document': { entry: { targetId: 'quote' } },
  };
  for (const [name, options] of Object.entries(REFUSED)) {
    it(`refusée : ${name}`, () => assertFails(cancel('dir', options)));
  }

  for (const uid of WRITERS) {
    it(`un document annulé est figé pour ${uid}`, async () => {
      for (const [id, status] of [
        ['invoiceOff', 'pending'], ['proformaOff', 'sent'], ['quoteOff', 'sent'],
      ]) {
        await assertFails(cancel(uid, { id }));
        await assertFails(edit(uid, { id }));
        await assertFails(edit(uid, { id, d: { status } }));
        await assertFails(cancel(uid, { id, d: { status } }));
        // Même réécrit tel quel, ou sans aucun changement.
        await assertFails(
          as(uid).doc(docPath(id)).set(await read(docPath(id))),
        );
        await assertFails(as(uid).doc(docPath(id)).delete());
      }
    });
  }

  it('figé aussi juste après son annulation', async () => {
    await assertSucceeds(cancel('fin'));
    await assertFails(cancel('fin', { auditId: 'aNew2', d: { rev: 3 } }));
    await assertFails(edit('dir', {
      auditId: 'aNew3', d: { status: 'pending', rev: 3 },
    }));
  });
});

describe('Documents : suppression', () => {
  for (const uid of [...WRITERS, ...NON_WRITERS]) {
    it(`refusée pour ${uid}`, async () => {
      for (const id of [...TYPES, 'invoiceOff']) {
        await assertFails(as(uid).doc(docPath(id)).delete());
      }
    });
  }
});

describe('Documents : journal', () => {
  const ACTIONS = ['documentCreated', 'documentEdited', 'documentCancelled'];
  it('ni Caissier ni intérimaire ne crée d\'entrée de document', async () => {
    for (const action of ACTIONS) {
      for (const uid of ['cai', 'intIn']) {
        await assertFails(
          as(uid).doc(auditPath('aSeul')).set(auditEntry(uid, action, 'invoice')),
        );
      }
    }
  });
});

// --- Clients, articles, numérotation et réglages ----------------------------

/**
 * Un chemin existant (`old`) et un nouveau (`fresh`), la fiche valide écrite
 * par `uid`, ce qui passe et ce qui est refusé.
 */
const PLACES = {
  clients: {
    old: 'c1', fresh: 'cNew', removable: true, data: () => CLIENT,
    accepted: {
      'textes au plafond': {
        name: 'n'.repeat(120), address: 'a'.repeat(300), phone: '1'.repeat(32),
      },
      'textes au plus court': { name: 'n', address: '', phone: '' },
      'fournisseur': { kind: 'supplier' },
      'client et fournisseur': { kind: 'both' },
    },
    refused: {
      'nom vide': { name: '' },
      'nom de 121 caractères': { name: 'n'.repeat(121) },
      'nom nul': { name: null },
      'nom en liste': { name: ['x'] },
      'adresse trop longue': { address: 'a'.repeat(301) },
      'adresse nulle': { address: null },
      'téléphone de 33 caractères': { phone: '1'.repeat(33) },
      'téléphone nul': { phone: null },
      'téléphone entier': { phone: 243 },
      'sorte inconnue': { kind: 'x' },
      'sorte nulle': { kind: null },
    },
  },
  articles: {
    old: 'a1', fresh: 'aNew', removable: true, data: () => ARTICLE,
    accepted: {
      'textes et prix au plafond': {
        designation: 'd'.repeat(300), unit: 'u'.repeat(20), unitPriceCents: MAX,
      },
      'prix nul, sans unité, en francs': {
        designation: 'd', unit: '', unitPriceCents: 0, currency: 'CDF',
      },
    },
    refused: {
      'désignation vide': { designation: '' },
      'désignation de 301 caractères': { designation: 'd'.repeat(301) },
      'désignation nulle': { designation: null },
      'unité trop longue': { unit: 'u'.repeat(21) },
      'unité nulle': { unit: null },
      'prix négatif': { unitPriceCents: -1 },
      'prix au-dessus du plafond': { unitPriceCents: MAX + 1 },
      'prix décimal': { unitPriceCents: 10.5 },
      'prix en texte': { unitPriceCents: '9500' },
      'devise inconnue': { currency: 'EUR' },
    },
  },
  numbering: {
    old: 'invoice', fresh: 'quote', data: numbering,
    accepted: {
      'numéro de 60 caractères': { lastNumber: 'n'.repeat(60) },
      'numéro d\'un caractère': { lastNumber: '1' },
    },
    refused: {
      'numéro vide': { lastNumber: '' },
      'numéro de 61 caractères': { lastNumber: 'n'.repeat(61) },
      'numéro entier': { lastNumber: 145 },
      'au nom d\'un autre': { setByUid: 'cai' },
      'date nulle': { setAt: null },
      'date à zéro': { setAt: 0 },
      'date en 2100': { setAt: Y2100 },
      'date en horodatage serveur': { setAt: FieldValue.serverTimestamp() },
    },
  },
  docSettings: {
    // Tout membre non révoqué lit les réglages ; seuls les gérants écrivent.
    everyoneReads: true,
    old: 'main', fresh: 'main', data: () => SETTINGS,
    accepted: {
      'mention de 60 caractères': { signOffLabel: 'm'.repeat(60) },
      'tout désactivé, mention vide': {
        showWordsDefault: false, strikeEmptyRows: false, signOffLabel: '',
      },
    },
    refused: {
      'mention de 61 caractères': { signOffLabel: 'm'.repeat(61) },
      'mention nulle': { signOffLabel: null },
      'mention en liste': { signOffLabel: ['x'] },
      'lettres non booléen': { showWordsDefault: 1 },
      'trait non booléen': { strikeEmptyRows: 'oui' },
    },
  },
};

for (const [name, place] of Object.entries(PLACES)) {
  const { old, fresh, data, accepted, refused, removable, everyoneReads } =
    place;
  const ref = (uid, id) => as(uid).doc(`${WS}/${name}/${id}`);
  const clear = () => admin((db) => db.doc(`${WS}/${name}/${fresh}`).delete());
  /** La même fiche en création puis en modification. */
  const both = async (check, uid, fiche) => {
    await clear();
    await check(ref(uid, fresh).set(fiche));
    await admin((db) => db.doc(`${WS}/${name}/${old}`).set(data('fin')));
    await check(ref(uid, old).set(fiche));
  };

  describe(`Répertoire et réglages : ${name}`, () => {
    for (const uid of WRITERS) {
      it(`${uid} lit, crée et modifie`, async () => {
        await assertSucceeds(ref(uid, old).get());
        await assertSucceeds(as(uid).collection(`${WS}/${name}`).get());
        await both(assertSucceeds, uid, data(uid));
      });

      it(`${uid} : suppression ${removable ? 'permise' : 'refusée'}`, () =>
        (removable ? assertSucceeds : assertFails)(ref(uid, old).delete()));
    }

    for (const uid of NON_WRITERS) {
      const reads = everyoneReads && READERS.includes(uid);
      it(`${uid} : ${reads ? 'lit, n\'écrit pas' : 'ni lecture ni écriture'}`, async () => {
        await (reads ? assertSucceeds : assertFails)(ref(uid, old).get());
        await (reads ? assertSucceeds : assertFails)(
          as(uid).collection(`${WS}/${name}`).get(),
        );
        await assertFails(ref(uid, old).delete());
        await both(assertFails, uid, data(uid));
      });
    }

    it('sans livre : lecture, écriture et suppression', async () => {
      // Clients et articles portent des montants ; les deux autres, aucun.
      const closed = name === 'clients' || name === 'articles';
      for (const uid of BOOKLESS) {
        const manages = uid === 'finNo';
        const reads = !closed && (manages || everyoneReads);
        const read = reads ? assertSucceeds : assertFails;
        await read(ref(uid, old).get());
        await read(as(uid).collection(`${WS}/${name}`).get());
        await both(manages ? assertSucceeds : assertFails, uid, data(uid));
        await (manages && removable ? assertSucceeds : assertFails)(
          ref(uid, old).delete(),
        );
      }
    });

    it('rien sans compte', async () => {
      const mine = anon().doc(`${WS}/${name}/${old}`);
      await assertFails(mine.get());
      await assertFails(mine.set(data('fin')));
      await assertFails(mine.delete());
    });

    for (const [title, over] of Object.entries(accepted)) {
      it(`acceptée : ${title}`, () =>
        both(assertSucceeds, 'fin', { ...data('fin'), ...over }));
    }
    for (const [title, over] of Object.entries({
      ...refused, 'clé en trop': { approved: true },
    })) {
      it(`refusée : ${title}`, () =>
        both(assertFails, 'fin', { ...data('fin'), ...over }));
    }
    for (const key of Object.keys(data('fin'))) {
      it(`refusée : clé ${key} absente`, async () => {
        const fiche = { ...data('fin') };
        delete fiche[key];
        await both(assertFails, 'fin', fiche);
      });
    }
  });
}

it('numérotation : les trois types et les reçus, et aucun autre', async () => {
  for (const type of [...TYPES, 'receipt']) {
    await assertSucceeds(
      as('fin').doc(`${WS}/numbering/${type}`).set(numbering('fin')),
    );
  }
  for (const type of ['receipts', 'main', 'Invoice']) {
    await assertFails(
      as('dir').doc(`${WS}/numbering/${type}`).set(numbering('dir')),
    );
  }
});

it('réglages : le seul document est « main »', async () => {
  await assertFails(as('dir').doc(`${WS}/docSettings/autre`).set(SETTINGS));
});

// Lots exacts de DocumentRepository, dans l'ordre : devis créé, modifié,
// transformé en facture ; second devis créé, accepté ; facture recopiée,
// copie annulée. Le même
// fichier est comparé à ce que le code Dart écrit
// (test/data/document_repository_test.dart).
it('les lots du dépôt Dart passent, chacun en entier', async () => {
  const batches = JSON.parse(
    readFileSync(path.join(__dirname, 'document_batches.json'), 'utf8'),
  );
  assert.deepEqual(batches.map((writes) => writes.length), [3, 3, 6, 3, 3, 3, 3]);
  const send = (writes) => {
    const db = as('fin');
    const batch = db.batch();
    for (const { op, path: target, data } of writes) {
      const value = data.at === '@serverTimestamp'
        ? { ...data, at: FieldValue.serverTimestamp() }
        : data;
      batch[op](db.doc(target), value);
    }
    return batch.commit();
  };
  for (const writes of batches) {
    // Sans sa dernière entrée d'audit, le lot est refusé.
    await assertFails(send(writes.slice(0, -1)));
    // Ni sans l'une de ses fiches publiques.
    for (const write of writes) {
      if (!write.path.startsWith('verifications/')) continue;
      await assertFails(send(writes.filter((w) => w !== write)));
    }
    await assertSucceeds(send(writes));
  }
  const status = async (id) =>
    (await as('fin').doc(docPath(id)).get()).data().status;
  assert.equal(await status('documents1'), 'accepted');
  assert.equal(await status('documents2'), 'pending');
  assert.equal(await status('documents3'), 'accepted');
  assert.equal(await status('documents4'), 'cancelled');
  const fiche = async (id) => (await anon().doc(fichePath(id)).get()).data();
  assert.equal((await fiche('documents1')).status, 'valid');
  assert.equal((await fiche('documents4')).status, 'cancelled');
});
