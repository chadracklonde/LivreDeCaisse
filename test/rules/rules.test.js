// Tests des règles de sécurité Firestore (firestore.rules).
//
// Lancement (depuis la racine du dépôt) :
//   npx firebase emulators:exec --only firestore --project demo-livre-de-caisse \
//     "npm test --prefix test/rules"
//
// Les documents écrits ici reproduisent exactement ceux de
// lib/data/workspace_repository.dart (createWorkspace, createInvite,
// claimInvite) : les règles doivent accepter ces écritures-là et rien d'autre.
//
// Bornes de l'intérim : l'émulateur ne permet pas de fixer `request.time`. Les
// cas « dans la période » / « avant » / « après » sont donc placés autour de
// l'heure réelle (maintenant ± 1 h, fin = maintenant − 1 s). La borne exacte à
// la milliseconde (début inclus, fin exclue) est couverte par les tests Dart
// de la tâche 3 (Member.interimActiveAt) ; la règle utilise la même
// comparaison (>= début, < fin).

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
const { getCountFromServer } = require('firebase/firestore');
const { DAY, INTERIM_CASES, interimCase } = require('./interim_cases.js');

const PROJECT_ID = 'demo-livre-de-caisse';
const WS = 'wsA';
const WS_B = 'wsB';
const HOUR = 60 * 60 * 1000;

let testEnv;

// --- Données ---------------------------------------------------------------

/** Même forme que Member.toMap() en Dart. */
function member({
  displayName = 'Nom',
  email,
  phone = null,
  role,
  status = 'active',
  interimFrom = null,
  interimUntil = null,
  bookIds = [],
}) {
  return {
    displayName,
    email,
    phone,
    role,
    status,
    interimFrom,
    interimUntil,
    bookIds,
  };
}

/** Même forme que Invite.toMap() en Dart. */
function invite({
  email,
  createdByUid = 'dir',
  role,
  status = 'pending',
  bookIds = [],
  interimFrom = null,
  interimUntil = null,
  claimedByUid = null,
}) {
  return {
    email,
    createdByUid,
    role,
    status,
    bookIds,
    interimFrom,
    interimUntil,
    claimedByUid,
  };
}

/** Délais d'intérim permis et refusés (interimGraceDays). */
const GRACE_OK = [0, 7, 30];
const GRACE_BAD = [-1, 31, 2.5, '7', null, true];

const ws = (id = WS) => `workspaces/${id}`;
const memberPath = (uid, id = WS) => `${ws(id)}/members/${uid}`;
const invitePath = (code, id = WS) => `${ws(id)}/invites/${code}`;
const orgPath = (id = WS) => `${ws(id)}/organization/profile`;
const brandingPath = (id = WS) => `${ws(id)}/branding/assets`;

/** Espace A complet (et un espace B séparé), écrit sans règles. */
async function seed() {
  const now = Date.now();
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await db.doc('config/app').set({ workspaceId: WS });
    await db.doc(ws()).set({ name: 'Radio', ownerId: 'dir' });
    await db
      .doc(memberPath('dir'))
      .set(member({ email: 'dir@radio.cd', role: 'directeur' }));
    await db
      .doc(memberPath('fin'))
      .set(member({ email: 'fin@radio.cd', role: 'chargeFinances' }));
    await db
      .doc(memberPath('cai'))
      .set(member({ email: 'cai@radio.cd', role: 'caissier', bookIds: ['b1'] }));
    await db.doc(memberPath('rev')).set(
      member({ email: 'rev@radio.cd', role: 'caissier', status: 'revoked' }),
    );
    await db.doc(memberPath('intIn')).set(
      member({
        email: 'in@radio.cd',
        role: 'caissierInterim',
        interimFrom: now - HOUR,
        interimUntil: now + HOUR,
      }),
    );
    await db.doc(memberPath('intPast')).set(
      member({
        email: 'past@radio.cd',
        role: 'caissierInterim',
        interimFrom: now - 2 * HOUR,
        interimUntil: now - 1000,
      }),
    );
    await db.doc(memberPath('intFuture')).set(
      member({
        email: 'future@radio.cd',
        role: 'caissierInterim',
        interimFrom: now + HOUR,
        interimUntil: now + 2 * HOUR,
      }),
    );
    await db.doc(invitePath('CODECAISSE')).set(
      invite({ email: 'marie@radio.cd', role: 'caissier', bookIds: ['b1', 'b2'] }),
    );
    await db.doc(invitePath('CODEINTERI')).set(
      invite({
        email: 'paul@radio.cd',
        role: 'caissierInterim',
        bookIds: ['b1'],
        interimFrom: now - HOUR,
        interimUntil: now + 24 * HOUR,
      }),
    );
    await db.doc(invitePath('CODEUTILIS')).set(
      invite({
        email: 'luc@radio.cd',
        role: 'caissier',
        status: 'used',
        claimedByUid: 'quelquun',
      }),
    );
    // Invitation « Directeur » glissée hors règles : elle ne doit jamais servir.
    await db.doc(invitePath('CODEDIRECT')).set(
      invite({ email: 'pirate@radio.cd', role: 'directeur' }),
    );
    // Invitation au nom de l'adresse d'un membre existant.
    await db.doc(invitePath('CODEEXISTE')).set(
      invite({ email: 'cai@radio.cd', role: 'chargeFinances' }),
    );
    await db.doc(orgPath()).set({ legalName: 'RTC-MALI asbl' });
    await db.doc(brandingPath()).set({ stampUrl: 'x' });

    await db.doc(ws(WS_B)).set({ name: 'Autre', ownerId: 'dirB' });
    await db
      .doc(memberPath('dirB', WS_B))
      .set(member({ email: 'dirb@autre.cd', role: 'directeur' }));
    await db.doc(orgPath(WS_B)).set({ legalName: 'Autre' });
    await db.doc(invitePath('CODEAUTREB', WS_B)).set(
      invite({ email: 'x@autre.cd', createdByUid: 'dirB', role: 'caissier' }),
    );
  });
}

const EMAILS = {
  dir: 'dir@radio.cd',
  fin: 'fin@radio.cd',
  cai: 'cai@radio.cd',
  rev: 'rev@radio.cd',
  intIn: 'in@radio.cd',
  intPast: 'past@radio.cd',
  intFuture: 'future@radio.cd',
  dirB: 'dirb@autre.cd',
};

/** Firestore (compat) vu par l'utilisateur `uid`. */
function as(uid, email = EMAILS[uid] ?? `${uid}@exemple.cd`) {
  return testEnv.authenticatedContext(uid, { email }).firestore();
}

function anon() {
  return testEnv.unauthenticatedContext().firestore();
}

/** Lot d'adhésion, exactement comme claimInvite en Dart. */
function claimBatch(db, { uid, code, memberData }) {
  return db
    .batch()
    .set(db.doc(memberPath(uid)), { ...memberData, inviteCode: code })
    .update(db.doc(invitePath(code)), { status: 'used', claimedByUid: uid });
}

/** Lot de première installation, exactement comme createWorkspace en Dart. */
function bootstrapBatch(db, { uid, email, wsId = 'wsNew', role = 'directeur' }) {
  return db
    .batch()
    .set(db.doc(`workspaces/${wsId}`), { name: 'Radio', ownerId: uid })
    .set(
      db.doc(`workspaces/${wsId}/members/${uid}`),
      member({ displayName: 'Directeur', email, role }),
    )
    .set(db.doc('config/app'), { workspaceId: wsId });
}

// --- Cycle de vie ---------------------------------------------------------

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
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
});

// --- 1. Sans authentification ---------------------------------------------

describe('1. Sans authentification', () => {
  beforeEach(seed);

  it('toute lecture est refusée', async () => {
    const db = anon();
    await assertFails(db.doc('config/app').get());
    await assertFails(db.doc(ws()).get());
    await assertFails(db.doc(memberPath('dir')).get());
    await assertFails(db.collection(`${ws()}/members`).get());
    await assertFails(db.doc(invitePath('CODECAISSE')).get());
    await assertFails(db.doc(orgPath()).get());
    await assertFails(db.doc(brandingPath()).get());
  });

  it('toute écriture est refusée', async () => {
    const db = anon();
    await assertFails(db.doc('config/app').set({ workspaceId: 'x' }));
    await assertFails(db.doc(orgPath()).set({ legalName: 'x' }));
    await assertFails(
      db.doc(memberPath('anon')).set(member({ email: 'a@b.cd', role: 'caissier' })),
    );
    await assertFails(db.doc(invitePath('CODECAISSE')).delete());
  });

  it('la première installation est refusée', async () => {
    await testEnv.clearFirestore();
    await assertFails(
      bootstrapBatch(anon(), { uid: 'x', email: 'x@radio.cd' }).commit(),
    );
  });
});

// --- 2. Utilisateur connecté non membre -----------------------------------

describe('2. Utilisateur connecté non membre', () => {
  beforeEach(seed);

  it('peut lire config/app', async () => {
    await assertSucceeds(as('stranger').doc('config/app').get());
  });

  it('ne peut lire ni les membres ni l\'espace', async () => {
    const db = as('stranger');
    await assertFails(db.collection(`${ws()}/members`).get());
    await assertFails(db.doc(memberPath('dir')).get());
    await assertFails(db.doc(ws()).get());
  });

  it('ne peut lire ni organization ni branding', async () => {
    const db = as('stranger');
    await assertFails(db.doc(orgPath()).get());
    await assertFails(db.doc(brandingPath()).get());
  });

  it('ne peut pas écrire organization', async () => {
    await assertFails(as('stranger').doc(orgPath()).set({ legalName: 'x' }));
  });

  // Sans fiche, le get() de sa propre fiche échoue dans les règles : l'erreur
  // ne doit ni ouvrir un accès, ni fermer celui qu'une autre branche de `||`
  // accorde.
  it('fiche absente : lit la sienne (vide), rien d\'autre ne s\'ouvre', async () => {
    const db = as('stranger');
    const own = await assertSucceeds(db.doc(memberPath('stranger')).get());
    assert.equal(own.exists, false);
    await assertFails(db.doc(memberPath('stranger')).update({ displayName: 'x' }));
    await assertFails(db.doc(memberPath('cai')).update({ displayName: 'x' }));
    await assertFails(db.doc(memberPath('cai')).delete());
    await assertFails(db.doc(ws()).update({ name: 'x' }));
    await assertFails(db.collection(`${ws()}/invites`).get());
    await assertFails(db.doc(invitePath('CODECAISSE')).update({ bookIds: [] }));
    await assertFails(db.doc(invitePath('CODECAISSE')).delete());
    for (const name of ['books', 'rates', 'audit']) {
      await assertFails(db.collection(`${ws()}/${name}`).get());
      await assertFails(db.doc(`${ws()}/${name}/x`).get());
      await assertFails(db.doc(`${ws()}/${name}/x`).set({ name: 'x' }));
    }
  });
});

// --- 3. Première installation ---------------------------------------------

describe('3. Première installation', () => {
  it('le lot config/app + espace + Directeur est accepté', async () => {
    await assertSucceeds(
      bootstrapBatch(as('boss', 'Boss@Radio.cd'), {
        uid: 'boss',
        email: 'boss@radio.cd',
      }).commit(),
    );
  });

  it('le même lot une seconde fois est refusé', async () => {
    await assertSucceeds(
      bootstrapBatch(as('boss', 'boss@radio.cd'), {
        uid: 'boss',
        email: 'boss@radio.cd',
      }).commit(),
    );
    await assertFails(
      bootstrapBatch(as('boss', 'boss@radio.cd'), {
        uid: 'boss',
        email: 'boss@radio.cd',
        wsId: 'wsNew2',
      }).commit(),
    );
    await assertFails(
      bootstrapBatch(as('other', 'other@radio.cd'), {
        uid: 'other',
        email: 'other@radio.cd',
        wsId: 'wsNew3',
      }).commit(),
    );
  });

  it('un second espace est refusé (espace existant)', async () => {
    await seed();
    await assertFails(
      bootstrapBatch(as('stranger', 'stranger@radio.cd'), {
        uid: 'stranger',
        email: 'stranger@radio.cd',
      }).commit(),
    );
    // Même sans toucher config/app : espace + Directeur seuls.
    const db = as('stranger', 'stranger@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc('workspaces/wsNew'), { name: 'X', ownerId: 'stranger' })
        .set(
          db.doc('workspaces/wsNew/members/stranger'),
          member({ email: 'stranger@radio.cd', role: 'directeur' }),
        )
        .commit(),
    );
  });

  it('la fiche du Directeur doit porter l\'adresse du jeton (toute casse)', async () => {
    await assertFails(
      bootstrapBatch(as('boss', 'boss@radio.cd'), {
        uid: 'boss',
        email: 'usurpe@radio.cd',
      }).commit(),
    );
    await assertSucceeds(
      bootstrapBatch(as('boss', 'BOSS@Radio.CD'), {
        uid: 'boss',
        email: 'boss@radio.cd',
      }).commit(),
    );
  });

  it('un jeton sans adresse ne peut pas créer le premier espace', async () => {
    const db = testEnv.authenticatedContext('boss').firestore();
    await assertFails(
      bootstrapBatch(db, { uid: 'boss', email: 'boss@radio.cd' }).commit(),
    );
  });

  it('le nom du Directeur est limité à 100 caractères', async () => {
    const db = as('boss', 'boss@radio.cd');
    const batchWithName = (name) =>
      db
        .batch()
        .set(db.doc('workspaces/wsNew'), { name: 'Radio', ownerId: 'boss' })
        .set(
          db.doc('workspaces/wsNew/members/boss'),
          member({ displayName: name, email: 'boss@radio.cd', role: 'directeur' }),
        )
        .set(db.doc('config/app'), { workspaceId: 'wsNew' });
    await assertFails(batchWithName('x'.repeat(200000)).commit());
    await assertFails(batchWithName('x'.repeat(101)).commit());
    await assertFails(batchWithName('').commit());
    await assertSucceeds(batchWithName('x'.repeat(100)).commit());
  });

  it('config/app ne se modifie ni ne se supprime, même par le Directeur', async () => {
    await seed();
    await assertFails(as('dir').doc('config/app').set({ workspaceId: WS_B }));
    await assertFails(as('dir').doc('config/app').update({ workspaceId: WS_B }));
    await assertFails(as('dir').doc('config/app').delete());
  });

  it('config/app seul (sans espace ni Directeur) est refusé', async () => {
    await assertFails(
      as('boss', 'boss@radio.cd').doc('config/app').set({ workspaceId: 'wsNew' }),
    );
  });

  it('un lot dont le membre n\'est pas Directeur est refusé', async () => {
    await assertFails(
      bootstrapBatch(as('boss', 'boss@radio.cd'), {
        uid: 'boss',
        email: 'boss@radio.cd',
        role: 'caissier',
      }).commit(),
    );
  });

  it('un lot dont l\'espace appartient à un autre est refusé', async () => {
    const db = as('boss', 'boss@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc('workspaces/wsNew'), { name: 'Radio', ownerId: 'autre' })
        .set(
          db.doc('workspaces/wsNew/members/boss'),
          member({ email: 'boss@radio.cd', role: 'directeur' }),
        )
        .set(db.doc('config/app'), { workspaceId: 'wsNew' })
        .commit(),
    );
  });

  it('un lot dont config/app désigne un autre espace est refusé', async () => {
    const db = as('boss', 'boss@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc('workspaces/wsNew'), { name: 'Radio', ownerId: 'boss' })
        .set(
          db.doc('workspaces/wsNew/members/boss'),
          member({ email: 'boss@radio.cd', role: 'directeur' }),
        )
        .set(db.doc('config/app'), { workspaceId: 'wsAutre' })
        .commit(),
    );
  });
});

// --- 4. Lecture des membres, membre révoqué --------------------------------

describe('4. Membres actifs et révoqués', () => {
  beforeEach(seed);

  it('un membre actif lit les membres de son espace', async () => {
    await assertSucceeds(as('cai').collection(`${ws()}/members`).get());
    await assertSucceeds(as('cai').doc(memberPath('dir')).get());
    await assertSucceeds(as('fin').collection(`${ws()}/members`).get());
  });

  it('un membre actif lit le document de l\'espace', async () => {
    await assertSucceeds(as('cai').doc(ws()).get());
  });

  it('un membre révoqué lit toujours sa propre fiche', async () => {
    await assertSucceeds(as('rev').doc(memberPath('rev')).get());
  });

  it('un membre révoqué est refusé partout ailleurs', async () => {
    const db = as('rev');
    await assertFails(db.collection(`${ws()}/members`).get());
    await assertFails(db.doc(memberPath('dir')).get());
    await assertFails(db.doc(ws()).get());
    await assertFails(db.doc(orgPath()).get());
    await assertFails(db.doc(brandingPath()).get());
    await assertFails(db.collection(`${ws()}/invites`).get());
    await assertFails(db.doc(memberPath('rev')).update({ displayName: 'x' }));
  });
});

// --- 5. Modification des membres ------------------------------------------

describe('5. Modification des membres', () => {
  beforeEach(seed);

  it('le Directeur change le rôle d\'un autre membre', async () => {
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({ role: 'chargeFinances' }),
    );
  });

  it('le Directeur révoque un autre membre', async () => {
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({ status: 'revoked' }),
    );
  });

  it('le Directeur change les livres d\'un autre membre', async () => {
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({ bookIds: ['b1', 'b3'] }),
    );
  });

  it('le Directeur fixe la période d\'intérim d\'un autre membre', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir').doc(memberPath('intPast')).update({
        interimFrom: now,
        interimUntil: now + 7 * 24 * HOUR,
      }),
    );
  });

  it('le Directeur ne peut nommer personne Directeur', async () => {
    await assertFails(
      as('dir').doc(memberPath('fin')).update({ role: 'directeur' }),
    );
  });

  it('le Directeur ne peut pas écrire un statut ou un rôle inconnu', async () => {
    await assertFails(as('dir').doc(memberPath('cai')).update({ status: 'banni' }));
    await assertFails(as('dir').doc(memberPath('cai')).update({ role: 'admin' }));
  });

  it('le Directeur ne peut pas changer l\'adresse d\'un autre membre', async () => {
    await assertFails(
      as('dir').doc(memberPath('cai')).update({ email: 'autre@radio.cd' }),
    );
  });

  it('le Chargé des finances ne peut pas modifier un autre membre', async () => {
    const db = as('fin');
    await assertFails(db.doc(memberPath('cai')).update({ role: 'chargeFinances' }));
    await assertFails(db.doc(memberPath('cai')).update({ status: 'revoked' }));
    await assertFails(db.doc(memberPath('cai')).update({ bookIds: [] }));
  });

  it('un caissier ne peut pas modifier un autre membre', async () => {
    await assertFails(
      as('cai').doc(memberPath('fin')).update({ status: 'revoked' }),
    );
  });

  it('un membre ne peut pas modifier son propre rôle', async () => {
    await assertFails(
      as('cai').doc(memberPath('cai')).update({ role: 'chargeFinances' }),
    );
  });

  it('un membre ne peut modifier ni son statut, ni ses livres, ni son intérim', async () => {
    await assertFails(as('rev').doc(memberPath('rev')).update({ status: 'active' }));
    await assertFails(as('cai').doc(memberPath('cai')).update({ bookIds: ['b9'] }));
    await assertFails(
      as('intPast')
        .doc(memberPath('intPast'))
        .update({ interimUntil: Date.now() + 365 * 24 * HOUR }),
    );
  });

  it('un intérimaire dans sa période ne modifie pas ses propres dates', async () => {
    const db = as('intIn');
    await assertFails(
      db.doc(memberPath('intIn')).update({ interimUntil: Date.now() + 365 * 24 * HOUR }),
    );
    await assertFails(
      db.doc(memberPath('intIn')).update({ interimFrom: Date.now() - 365 * 24 * HOUR }),
    );
  });

  it('un caissier ne se donne pas de dates d\'intérim', async () => {
    const db = as('cai');
    await assertFails(db.doc(memberPath('cai')).update({ interimFrom: Date.now() }));
    await assertFails(
      db.doc(memberPath('cai')).update({ interimUntil: Date.now() + HOUR }),
    );
  });

  it('un membre actif peut modifier son propre nom, et rien d\'autre avec', async () => {
    await assertSucceeds(
      as('cai').doc(memberPath('cai')).update({ displayName: 'Jean' }),
    );
    await assertFails(
      as('cai')
        .doc(memberPath('cai'))
        .update({ displayName: 'Jean', email: 'x@radio.cd' }),
    );
  });

  describe('délai d\'envoi de l\'intérim (interimGraceDays)', () => {
    const setGrace = (uid, n) =>
      as(uid).doc(memberPath('intIn')).update({ interimGraceDays: n });

    it('le Directeur le fixe de 0 à 30, en entier', async () => {
      for (const n of GRACE_OK) await assertSucceeds(setGrace('dir', n));
      for (const n of GRACE_BAD) await assertFails(setGrace('dir', n));
    });

    it('le Directeur le retire', async () => {
      await assertSucceeds(setGrace('dir', 3));
      await assertSucceeds(
        setGrace('dir', firebase.firestore.FieldValue.delete()),
      );
    });

    it('l\'intérimaire en période ne le change pas, seul ou avec son nom', async () => {
      const mine = as('intIn').doc(memberPath('intIn'));
      // Fiche sans le champ, puis avec un délai de 3 jours.
      for (const n of [undefined, 3]) {
        if (n !== undefined) await assertSucceeds(setGrace('dir', n));
        await assertFails(mine.update({ interimGraceDays: 30 }));
        await assertFails(
          mine.update({ displayName: 'Autre', interimGraceDays: 30 }),
        );
      }
      await assertFails(
        mine.update({ interimGraceDays: firebase.firestore.FieldValue.delete() }),
      );
      await assertSucceeds(mine.update({ displayName: 'Autre' }));
    });

    it('l\'intérimaire hors période ne le change pas', () =>
      assertFails(
        as('intPast').doc(memberPath('intPast')).update({ interimGraceDays: 30 }),
      ));

    it('le Chargé des finances et le Caissier ne le changent pas', async () => {
      await assertFails(setGrace('fin', 30));
      await assertFails(setGrace('cai', 30));
    });

    it('fiche sans le champ : renommage et révocation acceptés', async () => {
      await assertSucceeds(
        as('intIn').doc(memberPath('intIn')).update({ displayName: 'Autre' }),
      );
      await assertSucceeds(
        as('dir').doc(memberPath('intIn')).update({ status: 'revoked' }),
      );
    });
  });

  it('le Directeur supprime la fiche d\'un autre membre, pas les autres', async () => {
    await assertFails(as('fin').doc(memberPath('cai')).delete());
    await assertSucceeds(as('dir').doc(memberPath('cai')).delete());
  });
});

// --- 6. Le Directeur ne peut être ni révoqué ni rétrogradé -----------------

describe('6. Protection du Directeur', () => {
  beforeEach(seed);

  it('le Directeur ne peut pas se révoquer', async () => {
    await assertFails(
      as('dir').doc(memberPath('dir')).update({ status: 'revoked' }),
    );
  });

  it('le Directeur ne peut pas se rétrograder', async () => {
    await assertFails(
      as('dir').doc(memberPath('dir')).update({ role: 'chargeFinances' }),
    );
  });

  it('personne d\'autre ne peut révoquer ou rétrograder le Directeur', async () => {
    await assertFails(as('fin').doc(memberPath('dir')).update({ status: 'revoked' }));
    await assertFails(as('cai').doc(memberPath('dir')).update({ role: 'caissier' }));
  });

  it('la fiche du Directeur ne peut pas être supprimée', async () => {
    await assertFails(as('dir').doc(memberPath('dir')).delete());
    await assertFails(as('fin').doc(memberPath('dir')).delete());
  });

  // Une seconde fiche « directeur » ne peut pas naître par les règles ; on la
  // glisse hors règles pour vérifier que les protections ne reposent pas
  // seulement sur l'unicité du Directeur.
  async function seedSecondDirector() {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx
        .firestore()
        .doc(memberPath('dir2'))
        .set(member({ email: 'dir2@radio.cd', role: 'directeur' }));
    });
  }

  it('aucune fiche « directeur » n\'est modifiable ni supprimable, même par le Directeur', async () => {
    await seedSecondDirector();
    await assertFails(as('dir').doc(memberPath('dir2')).update({ status: 'revoked' }));
    await assertFails(as('dir').doc(memberPath('dir2')).update({ role: 'caissier' }));
    await assertFails(as('dir').doc(memberPath('dir2')).delete());
  });

  it('une fiche « directeur » qui n\'est pas propriétaire de l\'espace n\'a pas les droits du Directeur', async () => {
    await seedSecondDirector();
    const db = as('dir2', 'dir2@radio.cd');
    await assertFails(
      db
        .doc(invitePath('NOUVEAU0D2'))
        .set(invite({ email: 'n@radio.cd', createdByUid: 'dir2', role: 'caissier' })),
    );
    await assertFails(db.doc(orgPath()).set({ legalName: 'x' }));
    await assertFails(db.doc(memberPath('cai')).update({ status: 'revoked' }));
    await assertFails(db.collection(`${ws()}/invites`).get());
  });

  it('le Directeur ne peut pas changer le propriétaire de l\'espace', async () => {
    await assertFails(as('dir').doc(ws()).update({ ownerId: 'fin' }));
    await assertSucceeds(as('dir').doc(ws()).update({ name: 'RTC-MALI' }));
    await assertFails(as('fin').doc(ws()).update({ name: 'X' }));
    await assertFails(as('dir').doc(ws()).delete());
  });
});

// --- 7. Adhésion par invitation --------------------------------------------

describe('6 bis. Supprimer sa propre fiche', () => {
  beforeEach(seed);

  // Hors période aussi : un intérim terminé peut supprimer son compte.
  for (const uid of ['fin', 'cai', 'intIn', 'intPast', 'intFuture']) {
    it(`${uid} supprime la sienne, puis ne lit plus rien`, async () => {
      const db = as(uid);
      await assertSucceeds(db.doc(memberPath(uid)).delete());
      // L'absence se lit : l'application y reconnaît une fiche supprimée.
      assert.equal((await assertSucceeds(db.doc(memberPath(uid)).get())).exists, false);
      await assertFails(db.doc(ws()).get());
      await assertFails(db.collection(`${ws()}/members`).get());
      await assertFails(db.doc(memberPath('dir')).get());
      await assertFails(db.doc(orgPath()).get());
      await assertFails(db.doc(`${ws()}/books/b1`).get());
      await assertFails(db.collection(`${ws()}/books/b1/operations`).get());
    });
  }

  it("le Directeur, la sienne : refusé, même s'il n'est pas propriétaire", async () => {
    await assertFails(as('dir').doc(memberPath('dir')).delete());
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx
        .firestore()
        .doc(memberPath('dir2'))
        .set(member({ email: 'dir2@radio.cd', role: 'directeur' }));
    });
    await assertFails(as('dir2').doc(memberPath('dir2')).delete());
  });

  it("celle d'un autre : refusé, sauf au Directeur", async () => {
    for (const uid of ['fin', 'rev', 'intIn', 'stranger']) {
      await assertFails(as(uid).doc(memberPath('cai')).delete());
    }
    await assertFails(
      testEnv.unauthenticatedContext().firestore().doc(memberPath('cai')).delete(),
    );
    await assertSucceeds(as('dir').doc(memberPath('cai')).delete());
  });

  it("une fiche absente ne se supprime pas", async () => {
    await assertFails(as('stranger').doc(memberPath('stranger')).delete());
  });

  it('une invitation déjà utilisée ne permet pas de revenir', async () => {
    const marie = member({
      displayName: 'Marie',
      email: 'marie@radio.cd',
      role: 'caissier',
      bookIds: ['b1', 'b2'],
    });
    const db = as('u2', 'marie@radio.cd');
    const claim = () =>
      claimBatch(db, { uid: 'u2', code: 'CODECAISSE', memberData: marie }).commit();
    await assertSucceeds(claim());
    await assertSucceeds(db.doc(memberPath('u2')).delete());
    await assertFails(claim());
    await assertFails(
      db.doc(memberPath('u2')).set({ ...marie, inviteCode: 'CODECAISSE' }),
    );
  });

  describe('une invitation plus ancienne, oubliée en attente', () => {
    const NEW_UID = 'nouveauCompte';

    /** Invitation en attente à l'adresse de [uid], avec un rôle plus large. */
    async function forgotten(uid) {
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        await ctx
          .firestore()
          .doc(invitePath('CODEOUBLIE'))
          .set(invite({ email: EMAILS[uid], role: 'chargeFinances', bookIds: ['b1'] }));
      });
    }

    const claim = (uid, as_ = uid) =>
      claimBatch(as(as_, EMAILS[uid]), {
        uid: as_,
        code: 'CODEOUBLIE',
        memberData: member({
          email: EMAILS[uid],
          role: 'chargeFinances',
          bookIds: ['b1'],
        }),
      }).commit();

    /** Lot de TeamRepository : la fiche, et l'invitation en attente. */
    const changeAccess = (uid, data) => {
      const db = as('dir');
      return db
        .batch()
        .update(db.doc(memberPath(uid)), data)
        .delete(db.doc(invitePath('CODEOUBLIE')))
        .commit();
    };

    it('révoqué : ne supprime pas sa fiche, donc ne revient pas', async () => {
      await forgotten('rev');
      await assertFails(as('rev').doc(memberPath('rev')).delete());
      await assertFails(claim('rev'));
      const db = as('rev');
      await assertFails(
        db
          .batch()
          .delete(db.doc(memberPath('rev')))
          .update(db.doc(invitePath('CODEOUBLIE')), { status: 'used', claimedByUid: 'rev' })
          .commit(),
      );
    });

    // La même adresse, avec un compte de connexion supprimé puis recréé, a un
    // autre identifiant et aucune fiche : seule l'invitation retirée la bloque.
    it('retirer l\'accès retire l\'invitation : aucun compte ne revient', async () => {
      await forgotten('cai');
      await assertSucceeds(changeAccess('cai', { status: 'revoked' }));
      await assertFails(claim('cai'));
      await assertFails(claim('cai', NEW_UID));
    });

    it('intérim terminé : part, mais ne revient pas', async () => {
      await forgotten('intPast');
      const now = Date.now();
      await assertSucceeds(
        changeAccess('intPast', {
          interimFrom: now - 2 * HOUR,
          interimUntil: now - 1000,
          interimGraceDays: 0,
        }),
      );
      await assertSucceeds(as('intPast').doc(memberPath('intPast')).delete());
      await assertFails(claim('intPast'));
      await assertFails(claim('intPast', NEW_UID));
    });

    it('un autre que le Directeur ne retire pas l\'invitation', async () => {
      await forgotten('cai');
      for (const uid of ['fin', 'cai', 'rev']) {
        await assertFails(as(uid).doc(invitePath('CODEOUBLIE')).delete());
      }
    });

    it('une nouvelle invitation remplace l\'ancienne, dans le même lot', async () => {
      await forgotten('cai');
      const db = as('dir');
      await assertSucceeds(
        db
          .batch()
          .delete(db.doc(invitePath('CODEOUBLIE')))
          .set(
            db.doc(invitePath('CODENOUVEA')),
            invite({ email: EMAILS.cai, role: 'caissier' }),
          )
          .commit(),
      );
      await assertFails(claim('cai', NEW_UID));
    });
  });

  it('partir et revenir dans le même lot, avec un autre code : refusé', async () => {
    const db = as('cai');
    const data = member({ email: 'cai@radio.cd', role: 'chargeFinances' });
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx
        .firestore()
        .doc(invitePath('CODEMIEUX0'))
        .set(invite({ email: 'cai@radio.cd', role: 'chargeFinances' }));
    });
    const batch = db.batch();
    batch.delete(db.doc(memberPath('cai')));
    batch.set(db.doc(memberPath('cai')), { ...data, inviteCode: 'CODEMIEUX0' });
    batch.update(db.doc(invitePath('CODEMIEUX0')), { status: 'used', claimedByUid: 'cai' });
    await assertFails(batch.commit());
  });
});

describe('7. Adhésion', () => {
  beforeEach(seed);

  const marie = () =>
    member({
      displayName: 'Marie',
      email: 'marie@radio.cd',
      role: 'caissier',
      bookIds: ['b1', 'b2'],
    });

  it('accepte le lot conforme à l\'invitation (adresse en casse mixte)', async () => {
    await assertSucceeds(
      claimBatch(as('u2', 'Marie@Radio.CD'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    // Le nouveau membre lit alors les membres.
    await assertSucceeds(as('u2', 'marie@radio.cd').collection(`${ws()}/members`).get());
  });

  it('accepte une invitation d\'intérim avec la même période', async () => {
    let data;
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      data = (await ctx.firestore().doc(invitePath('CODEINTERI')).get()).data();
    });
    await assertSucceeds(
      claimBatch(as('u3', 'paul@radio.cd'), {
        uid: 'u3',
        code: 'CODEINTERI',
        memberData: member({
          displayName: 'Paul',
          email: 'paul@radio.cd',
          role: 'caissierInterim',
          bookIds: data.bookIds,
          interimFrom: data.interimFrom,
          interimUntil: data.interimUntil,
        }),
      }).commit(),
    );
  });

  it('refuse une invitation déjà utilisée (course perdue)', async () => {
    await assertSucceeds(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    await assertFails(
      claimBatch(as('u9', 'marie@radio.cd'), {
        uid: 'u9',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    await assertFails(
      claimBatch(as('u8', 'luc@radio.cd'), {
        uid: 'u8',
        code: 'CODEUTILIS',
        memberData: member({ email: 'luc@radio.cd', role: 'caissier' }),
      }).commit(),
    );
  });

  it('refuse un rôle différent de l\'invitation', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: { ...marie(), role: 'chargeFinances' },
      }).commit(),
    );
  });

  it('refuse des livres différents de l\'invitation', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: { ...marie(), bookIds: ['b1', 'b2', 'b3'] },
      }).commit(),
    );
  });

  it('refuse une période d\'intérim différente de l\'invitation', async () => {
    let data;
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      data = (await ctx.firestore().doc(invitePath('CODEINTERI')).get()).data();
    });
    await assertFails(
      claimBatch(as('u3', 'paul@radio.cd'), {
        uid: 'u3',
        code: 'CODEINTERI',
        memberData: member({
          email: 'paul@radio.cd',
          role: 'caissierInterim',
          bookIds: data.bookIds,
          interimFrom: data.interimFrom,
          interimUntil: data.interimUntil + 365 * 24 * HOUR,
        }),
      }).commit(),
    );
  });

  describe('délai d\'envoi : celui de l\'invitation', () => {
    /** Adhésion à CODEINTERI ; `undefined` : sans le champ. */
    async function claimWithGrace(invited, claimed) {
      const field = (n) => (n === undefined ? {} : { interimGraceDays: n });
      let data;
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        const ref = ctx.firestore().doc(invitePath('CODEINTERI'));
        await ref.update(field(invited));
        data = (await ref.get()).data();
      });
      return claimBatch(as('u3', 'paul@radio.cd'), {
        uid: 'u3',
        code: 'CODEINTERI',
        memberData: {
          ...member({
            displayName: 'Paul',
            email: 'paul@radio.cd',
            role: 'caissierInterim',
            bookIds: data.bookIds,
            interimFrom: data.interimFrom,
            interimUntil: data.interimUntil,
          }),
          ...field(claimed),
        },
      }).commit();
    }

    it('invitation de 3 jours : 3 accepté, toute autre valeur refusée', async () => {
      for (const n of [30, 7, undefined]) {
        await assertFails(claimWithGrace(3, n));
      }
      await assertSucceeds(claimWithGrace(3, 3));
    });

    it('invitation sans le champ : 30 refusé, sans le champ accepté', async () => {
      await assertFails(claimWithGrace(undefined, 30));
      await assertSucceeds(claimWithGrace(undefined, undefined));
    });

    // Une application d'avant le champ recopie une fiche sans lui.
    it('invitation à 7, fiche sans le champ : acceptée', () =>
      assertSucceeds(claimWithGrace(7, undefined)));
  });

  it('refuse une autre adresse que celle de l\'invitation', async () => {
    await assertFails(
      claimBatch(as('u2', 'autre@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    await assertFails(
      claimBatch(as('u2', 'autre@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: { ...marie(), email: 'autre@radio.cd' },
      }).commit(),
    );
  });

  it('refuse un statut autre que actif', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: { ...marie(), status: 'revoked' },
      }).commit(),
    );
  });

  it('refuse d\'écraser un membre existant', async () => {
    // cai possède déjà une fiche ; une invitation à son adresse ne doit pas
    // la remplacer (ni la réactiver, ni changer son rôle).
    await assertFails(
      claimBatch(as('cai'), {
        uid: 'cai',
        code: 'CODEEXISTE',
        memberData: member({ email: 'cai@radio.cd', role: 'chargeFinances' }),
      }).commit(),
    );
  });

  it('refuse de réactiver un membre révoqué par une invitation', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx
        .firestore()
        .doc(invitePath('CODEREVOQU'))
        .set(invite({ email: 'rev@radio.cd', role: 'caissier' }));
    });
    await assertFails(
      claimBatch(as('rev'), {
        uid: 'rev',
        code: 'CODEREVOQU',
        memberData: member({ email: 'rev@radio.cd', role: 'caissier' }),
      }).commit(),
    );
  });

  it('refuse de créer la fiche d\'un autre utilisateur', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u7',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
  });

  it('refuse une invitation Directeur, même glissée dans la base', async () => {
    await assertFails(
      claimBatch(as('u5', 'pirate@radio.cd'), {
        uid: 'u5',
        code: 'CODEDIRECT',
        memberData: member({ email: 'pirate@radio.cd', role: 'directeur' }),
      }).commit(),
    );
  });

  it('refuse la fiche seule, sans passer l\'invitation à « used »', async () => {
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db.doc(memberPath('u2')).set({ ...marie(), inviteCode: 'CODECAISSE' }),
    );
    await assertFails(db.doc(memberPath('u2')).set(marie()));
  });

  it('refuse une invitation inexistante', async () => {
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db.doc(memberPath('u2')).set({ ...marie(), inviteCode: 'INCONNU000' }),
    );
  });

  it('refuse de passer l\'invitation à « used » sans créer la fiche', async () => {
    await assertFails(
      as('u2', 'marie@radio.cd')
        .doc(invitePath('CODECAISSE'))
        .update({ status: 'used', claimedByUid: 'u2' }),
    );
  });

  it('refuse un claimedByUid qui n\'est pas l\'appelant', async () => {
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('u2')), { ...marie(), inviteCode: 'CODECAISSE' })
        .update(db.doc(invitePath('CODECAISSE')), {
          status: 'used',
          claimedByUid: 'quelquun',
        })
        .commit(),
    );
  });

  it('refuse de changer autre chose que status et claimedByUid', async () => {
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('u2')), {
          ...marie(),
          role: 'chargeFinances',
          inviteCode: 'CODECAISSE',
        })
        .update(db.doc(invitePath('CODECAISSE')), {
          status: 'used',
          claimedByUid: 'u2',
          role: 'chargeFinances',
        })
        .commit(),
    );
  });
});

// --- 7 bis. Adhésion : invitations croisées et forme de la fiche ----------

describe('7 bis. Adhésion : attaques croisées', () => {
  beforeEach(async () => {
    await seed();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      // Invitation de rang supérieur pour quelqu'un d'autre.
      await db
        .doc(invitePath('CODECHEFFI'))
        .set(invite({ email: 'chef@radio.cd', role: 'chargeFinances' }));
      // Deux invitations en attente pour l'attaquant.
      await db
        .doc(invitePath('CODEATTCAI'))
        .set(invite({ email: 'att@radio.cd', role: 'caissier' }));
      await db
        .doc(invitePath('CODEATTFIN'))
        .set(invite({ email: 'att@radio.cd', role: 'chargeFinances' }));
      // Seconde invitation pour l'adresse de Marie.
      await db
        .doc(invitePath('CODEMARIE2'))
        .set(invite({ email: 'marie@radio.cd', role: 'chargeFinances' }));
    });
  });

  const marie = (over = {}) => ({
    ...member({
      displayName: 'Marie',
      email: 'marie@radio.cd',
      role: 'caissier',
      bookIds: ['b1', 'b2'],
    }),
    ...over,
  });
  const att = () => as('att', 'att@radio.cd');

  /** Lot légitime de Marie, mais l'invitation change aussi `extra`. */
  function claimChangingInvite(extra) {
    const db = as('u2', 'marie@radio.cd');
    return db
      .batch()
      .set(db.doc(memberPath('u2')), { ...marie(), inviteCode: 'CODECAISSE' })
      .update(db.doc(invitePath('CODECAISSE')), {
        status: 'used',
        claimedByUid: 'u2',
        ...extra,
      })
      .commit();
  }

  it('refuse une adhésion qui change aussi les livres de l\'invitation', async () => {
    await assertFails(claimChangingInvite({ bookIds: ['b9'] }));
  });

  it('refuse une adhésion qui change aussi l\'adresse de l\'invitation', async () => {
    await assertFails(claimChangingInvite({ email: 'autre@radio.cd' }));
  });

  it('refuse une adhésion qui change aussi le rôle de l\'invitation', async () => {
    await assertFails(claimChangingInvite({ role: 'chargeFinances' }));
  });

  it('refuse une adhésion qui change aussi l\'auteur de l\'invitation', async () => {
    await assertFails(claimChangingInvite({ createdByUid: 'u2' }));
  });

  it('(a) refuse la fiche pointant l\'invitation supérieure d\'un autre, basculée', async () => {
    const db = att();
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('att')), {
          ...member({ email: 'chef@radio.cd', role: 'chargeFinances' }),
          inviteCode: 'CODECHEFFI',
        })
        .update(db.doc(invitePath('CODECHEFFI')), {
          status: 'used',
          claimedByUid: 'att',
        })
        .commit(),
    );
  });

  it('(b) refuse la fiche pointant l\'invitation d\'un autre, sa propre invitation basculée', async () => {
    const db = att();
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('att')), {
          ...member({ email: 'chef@radio.cd', role: 'chargeFinances' }),
          inviteCode: 'CODECHEFFI',
        })
        .update(db.doc(invitePath('CODEATTCAI')), {
          status: 'used',
          claimedByUid: 'att',
        })
        .commit(),
    );
  });

  it('(c) refuse la fiche pointant sa propre invitation supérieure, l\'inférieure basculée', async () => {
    const db = att();
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('att')), {
          ...member({ email: 'att@radio.cd', role: 'chargeFinances' }),
          inviteCode: 'CODEATTFIN',
        })
        .update(db.doc(invitePath('CODEATTCAI')), {
          status: 'used',
          claimedByUid: 'att',
        })
        .commit(),
    );
  });

  it('(d) refuse une adhésion légitime qui consomme aussi une seconde invitation', async () => {
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('u2')), { ...marie(), inviteCode: 'CODECAISSE' })
        .update(db.doc(invitePath('CODECAISSE')), {
          status: 'used',
          claimedByUid: 'u2',
        })
        .update(db.doc(invitePath('CODEMARIE2')), {
          status: 'used',
          claimedByUid: 'u2',
        })
        .commit(),
    );
  });

  it('(e) refuse la réutilisation d\'une invitation utilisée par un autre uid de même adresse', async () => {
    await assertSucceeds(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    const db = as('u9', 'marie@radio.cd');
    await assertFails(
      claimBatch(db, { uid: 'u9', code: 'CODECAISSE', memberData: marie() }).commit(),
    );
    await assertFails(
      db.doc(memberPath('u9')).set({ ...marie(), inviteCode: 'CODECAISSE' }),
    );
  });

  it('(f) après l\'adhésion, refuse un second inviteCode sur sa propre fiche', async () => {
    await assertSucceeds(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie(),
      }).commit(),
    );
    const db = as('u2', 'marie@radio.cd');
    await assertFails(
      db
        .batch()
        .update(db.doc(memberPath('u2')), {
          inviteCode: 'CODEMARIE2',
          role: 'chargeFinances',
        })
        .update(db.doc(invitePath('CODEMARIE2')), {
          status: 'used',
          claimedByUid: 'u2',
        })
        .commit(),
    );
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('u2')), {
          ...marie({ role: 'chargeFinances', bookIds: [] }),
          inviteCode: 'CODEMARIE2',
        })
        .update(db.doc(invitePath('CODEMARIE2')), {
          status: 'used',
          claimedByUid: 'u2',
        })
        .commit(),
    );
    await assertFails(
      db.doc(memberPath('u2')).update({ inviteCode: 'CODEMARIE2' }),
    );
  });

  it('le nom à l\'adhésion : 100 caractères acceptés', async () => {
    await assertSucceeds(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie({ displayName: 'x'.repeat(100) }),
      }).commit(),
    );
  });

  it('le nom à l\'adhésion : 101 caractères refusés', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie({ displayName: 'x'.repeat(101) }),
      }).commit(),
    );
  });

  it('le nom à l\'adhésion : 200 000 caractères refusés', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie({ displayName: 'x'.repeat(200000) }),
      }).commit(),
    );
  });

  it('le téléphone à l\'adhésion : 32 caractères au plus', async () => {
    await assertFails(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie({ phone: '1'.repeat(33) }),
      }).commit(),
    );
    await assertSucceeds(
      claimBatch(as('u2', 'marie@radio.cd'), {
        uid: 'u2',
        code: 'CODECAISSE',
        memberData: marie({ phone: '+243812345678' }),
      }).commit(),
    );
  });
});

// --- 8. Invitations --------------------------------------------------------

describe('8. Invitations', () => {
  beforeEach(seed);

  const newInvite = (over = {}) =>
    invite({ email: 'neuf@radio.cd', role: 'caissier', bookIds: ['b1'], ...over });

  it('le Directeur crée une invitation', async () => {
    await assertSucceeds(as('dir').doc(invitePath('NOUVEAU001')).set(newInvite()));
  });

  it('le Directeur crée une invitation d\'intérim avec sa période', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir')
        .doc(invitePath('NOUVEAU002'))
        .set(
          newInvite({
            role: 'caissierInterim',
            interimFrom: now,
            interimUntil: now + 7 * 24 * HOUR,
          }),
        ),
    );
  });

  it('délai d\'envoi d\'une invitation : 0 à 30, en entier', async () => {
    const now = Date.now();
    const created = (n) =>
      as('dir').doc(invitePath(`DELAI${String(n)}`)).set({
        ...newInvite({
          role: 'caissierInterim',
          interimFrom: now,
          interimUntil: now + 7 * 24 * HOUR,
        }),
        interimGraceDays: n,
      });
    const updated = (n) =>
      as('dir').doc(invitePath('CODEINTERI')).update({ interimGraceDays: n });
    for (const setGrace of [created, updated]) {
      for (const n of GRACE_OK) await assertSucceeds(setGrace(n));
      for (const n of GRACE_BAD) await assertFails(setGrace(n));
    }
  });

  it('l\'invité ne change pas le délai de son invitation', () =>
    assertFails(
      as('stranger', 'paul@radio.cd')
        .doc(invitePath('CODEINTERI'))
        .update({ interimGraceDays: 30 }),
    ));

  it('le Directeur ne peut pas créer d\'invitation Directeur', async () => {
    await assertFails(
      as('dir').doc(invitePath('NOUVEAU003')).set(newInvite({ role: 'directeur' })),
    );
  });

  it('une invitation doit être « pending », non réclamée, au nom de son auteur', async () => {
    const db = as('dir');
    await assertFails(db.doc(invitePath('NOUVEAU004')).set(newInvite({ status: 'used' })));
    await assertFails(
      db.doc(invitePath('NOUVEAU005')).set(newInvite({ claimedByUid: 'x' })),
    );
    await assertFails(
      db.doc(invitePath('NOUVEAU006')).set(newInvite({ createdByUid: 'fin' })),
    );
  });

  it('l\'adresse d\'une invitation est en minuscules', async () => {
    await assertFails(
      as('dir').doc(invitePath('NOUVEAU007')).set(newInvite({ email: 'Neuf@Radio.cd' })),
    );
  });

  it('le Chargé des finances et le caissier ne créent pas d\'invitation', async () => {
    await assertFails(as('fin').doc(invitePath('NOUVEAU008')).set(newInvite()));
    await assertFails(as('cai').doc(invitePath('NOUVEAU009')).set(newInvite()));
  });

  it('le Directeur liste les invitations', async () => {
    await assertSucceeds(as('dir').collection(`${ws()}/invites`).get());
  });

  it('les autres ne listent pas les invitations', async () => {
    await assertFails(as('fin').collection(`${ws()}/invites`).get());
    await assertFails(as('cai').collection(`${ws()}/invites`).get());
    await assertFails(as('stranger').collection(`${ws()}/invites`).get());
  });

  it('un candidat connecté obtient l\'invitation dont il connaît le code', async () => {
    await assertSucceeds(
      as('stranger', 'marie@radio.cd').doc(invitePath('CODECAISSE')).get(),
    );
  });

  it('le Directeur supprime une invitation, les autres non', async () => {
    await assertFails(as('fin').doc(invitePath('CODECAISSE')).delete());
    await assertFails(as('stranger').doc(invitePath('CODECAISSE')).delete());
    await assertSucceeds(as('dir').doc(invitePath('CODECAISSE')).delete());
  });

  it('seul le Directeur modifie une invitation hors adhésion', async () => {
    await assertFails(
      as('stranger', 'marie@radio.cd')
        .doc(invitePath('CODECAISSE'))
        .update({ role: 'chargeFinances' }),
    );
    await assertFails(
      as('fin').doc(invitePath('CODECAISSE')).update({ bookIds: ['b9'] }),
    );
    await assertSucceeds(
      as('dir').doc(invitePath('CODECAISSE')).update({ bookIds: ['b9'] }),
    );
    await assertFails(
      as('dir').doc(invitePath('CODECAISSE')).update({ role: 'directeur' }),
    );
  });
});

// --- 9. Organisation et identité visuelle ---------------------------------

describe('9. organization et branding', () => {
  beforeEach(seed);

  it('tout membre actif lit organization', async () => {
    await assertSucceeds(as('cai').doc(orgPath()).get());
    await assertSucceeds(as('fin').doc(orgPath()).get());
    await assertSucceeds(as('dir').doc(orgPath()).get());
  });

  it('seul le Directeur écrit organization', async () => {
    await assertSucceeds(as('dir').doc(orgPath()).set({ legalName: 'RTC-MALI' }));
    await assertFails(as('fin').doc(orgPath()).set({ legalName: 'x' }));
    await assertFails(as('cai').doc(orgPath()).update({ legalName: 'x' }));
  });

  it('tout membre actif lit branding', async () => {
    await assertSucceeds(as('cai').doc(brandingPath()).get());
    await assertSucceeds(as('fin').doc(brandingPath()).get());
  });

  it('seul le Directeur écrit branding', async () => {
    await assertSucceeds(as('dir').doc(brandingPath()).set({ stampUrl: 'y' }));
    await assertFails(as('fin').doc(brandingPath()).set({ stampUrl: 'z' }));
    await assertFails(as('cai').doc(brandingPath()).delete());
  });

  it('branding est refusé à tout non-membre', async () => {
    await assertFails(as('stranger').doc(brandingPath()).get());
    await assertFails(as('stranger').doc(brandingPath()).set({ stampUrl: 'z' }));
  });
});

// --- 10. Caissier par intérim ---------------------------------------------

describe('10. Caissier par intérim', () => {
  beforeEach(seed);

  it('après sa période (fin exclue) : lit sa fiche et organization', async () => {
    await assertSucceeds(as('intPast').doc(memberPath('intPast')).get());
    await assertSucceeds(as('intPast').doc(orgPath()).get());
  });

  it('après sa période : rien d\'autre', async () => {
    const db = as('intPast');
    await assertFails(db.collection(`${ws()}/members`).get());
    await assertFails(db.doc(memberPath('dir')).get());
    await assertFails(db.doc(ws()).get());
    await assertFails(db.doc(brandingPath()).get());
    await assertFails(db.collection(`${ws()}/invites`).get());
  });

  it('avant sa période : lit sa fiche et organization, rien d\'autre', async () => {
    const db = as('intFuture');
    await assertSucceeds(db.doc(memberPath('intFuture')).get());
    await assertSucceeds(db.doc(orgPath()).get());
    await assertFails(db.collection(`${ws()}/members`).get());
    await assertFails(db.doc(brandingPath()).get());
  });

  it('dans sa période (début inclus) : lit les membres comme un membre actif', async () => {
    const db = as('intIn');
    await assertSucceeds(db.collection(`${ws()}/members`).get());
    await assertSucceeds(db.doc(memberPath('dir')).get());
    await assertSucceeds(db.doc(brandingPath()).get());
  });

  it('un intérim sans période n\'a que sa fiche et organization', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx
        .firestore()
        .doc(memberPath('intNone'))
        .set(member({ email: 'none@radio.cd', role: 'caissierInterim' }));
    });
    const db = as('intNone', 'none@radio.cd');
    await assertSucceeds(db.doc(memberPath('intNone')).get());
    await assertFails(db.collection(`${ws()}/members`).get());
  });

  it('un intérim révoqué ne lit plus organization', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().doc(memberPath('intIn')).update({ status: 'revoked' });
    });
    await assertSucceeds(as('intIn').doc(memberPath('intIn')).get());
    await assertFails(as('intIn').doc(orgPath()).get());
  });
});

// --- Isolation entre espaces et refus par défaut ---------------------------

describe('Isolation et refus par défaut', () => {
  beforeEach(seed);

  it('un membre de l\'espace A ne lit pas l\'espace B', async () => {
    const db = as('dir');
    await assertFails(db.doc(ws(WS_B)).get());
    await assertFails(db.collection(`${ws(WS_B)}/members`).get());
    await assertFails(db.doc(memberPath('dirB', WS_B)).get());
    await assertFails(db.doc(orgPath(WS_B)).get());
    await assertFails(db.collection(`${ws(WS_B)}/invites`).get());
  });

  it('le Directeur de A n\'écrit pas dans l\'espace B', async () => {
    const db = as('dir');
    await assertFails(
      db.doc(invitePath('NOUVEAUB01', WS_B)).set(
        invite({ email: 'n@autre.cd', role: 'caissier' }),
      ),
    );
    await assertFails(db.doc(orgPath(WS_B)).set({ legalName: 'x' }));
    await assertFails(db.doc(memberPath('dirB', WS_B)).update({ status: 'revoked' }));
  });

  it('une adhésion ne peut viser l\'espace A avec un code de l\'espace B', async () => {
    const db = as('u2', 'x@autre.cd');
    await assertFails(
      db
        .batch()
        .set(db.doc(memberPath('u2')), {
          ...member({ email: 'x@autre.cd', role: 'caissier' }),
          inviteCode: 'CODEAUTREB',
        })
        .update(db.doc(invitePath('CODEAUTREB', WS_B)), {
          status: 'used',
          claimedByUid: 'u2',
        })
        .commit(),
    );
  });

  it('toute autre collection est fermée, même au Directeur', async () => {
    await assertFails(as('dir').doc('autre/doc').get());
    await assertFails(as('dir').doc('autre/doc').set({ a: 1 }));
    await assertFails(as('dir').doc(`${ws()}/inconnu/doc`).get());
    await assertFails(as('dir').doc(`${ws()}/inconnu/doc`).set({ a: 1 }));
  });
});

// --- 11. Écritures de TeamRepository (filet de non-régression) -------------
//
// Mêmes mises à jour que lib/data/team_repository.dart, et la requête
// d'invitations en attente de WorkspaceRepository.watchPendingInvites.

describe('11. Équipe : écritures du dépôt et invitations en attente', () => {
  beforeEach(seed);

  it('setRole : rôle changé et période effacée (intérim -> caissier)', async () => {
    await assertSucceeds(
      as('dir').doc(memberPath('intIn')).update({
        role: 'caissier',
        interimFrom: null,
        interimUntil: null,
      }),
    );
  });

  it('setInterim : rôle et période en une seule écriture', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({
        role: 'caissierInterim',
        interimFrom: now,
        interimUntil: now + 7 * 24 * HOUR,
      }),
    );
  });

  it('délai : fixé avec le rôle et la période, effacé avec eux', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({
        role: 'caissierInterim',
        interimFrom: now,
        interimUntil: now + HOUR,
        interimGraceDays: 3,
      }),
    );
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({
        role: 'caissier',
        interimFrom: null,
        interimUntil: null,
        interimGraceDays: firebase.firestore.FieldValue.delete(),
      }),
    );
  });

  it('setInterimWindow : période seule', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir').doc(memberPath('intPast')).update({
        interimFrom: now,
        interimUntil: now + HOUR,
      }),
    );
  });

  it('revoke puis restore', async () => {
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({ status: 'revoked' }),
    );
    await assertSucceeds(
      as('dir').doc(memberPath('rev')).update({ status: 'active' }),
    );
  });

  it('le Directeur ne se révoque pas lui-même', async () => {
    await assertFails(
      as('dir').doc(memberPath('dir')).update({ status: 'revoked' }),
    );
  });

  it('le Directeur ne nomme pas de Directeur', async () => {
    await assertFails(
      as('dir').doc(memberPath('cai')).update({ role: 'directeur' }),
    );
  });

  it('un Caissier ne révoque personne', async () => {
    await assertFails(
      as('cai').doc(memberPath('fin')).update({ status: 'revoked' }),
    );
  });

  it('le Directeur liste les invitations en attente', async () => {
    const snap = await assertSucceeds(
      as('dir')
        .collection(`${ws()}/invites`)
        .where('status', '==', 'pending')
        .get(),
    );
    if (snap.size < 1) throw new Error('aucune invitation en attente lue');
  });

  it('un Chargé des finances ne liste pas les invitations', async () => {
    await assertFails(
      as('fin')
        .collection(`${ws()}/invites`)
        .where('status', '==', 'pending')
        .get(),
    );
  });

  it('le Directeur annule (supprime) une invitation', async () => {
    await assertSucceeds(as('dir').doc(invitePath('CODECAISSE')).delete());
  });

  it('un Caissier n\'annule pas une invitation', async () => {
    await assertFails(as('cai').doc(invitePath('CODECAISSE')).delete());
  });
});

// --- 12 et 13. Aides communes ---------------------------------------------

const serverNow = () => firebase.firestore.FieldValue.serverTimestamp();
const bookPath = (id) => `${ws()}/books/${id}`;
const ratePath = (id) => `${ws()}/rates/${id}`;
const auditPath = (id) => `${ws()}/audit/${id}`;

const ROLES = {
  dir: 'directeur',
  fin: 'chargeFinances',
  cai: 'caissier',
  cai2: 'caissier',
  rev: 'caissier',
  intIn: 'caissierInterim',
  intPast: 'caissierInterim',
};
const EVERYONE = Object.keys(ROLES);
/** Heure de saisie : un intérimaire saisit dans sa période, donc maintenant. */
const writtenAt = (uid) =>
  ROLES[uid] === 'caissierInterim' ? Date.now() : 1700000000000;

/** Même forme que Book.toCreateMap() en Dart. */
const book = (over = {}) => ({
  name: 'Caisse principale',
  type: 'caisseEspeces',
  color: 0xff112233,
  archived: false,
  openingUsdCents: 1000,
  openingCdfCents: 500,
  balanceUsdCents: 1000,
  balanceCdfCents: 500,
  createdAt: 1700000000000,
  lastAuditId: 'aNew',
  ...over,
});

const audit = (uid, over = {}) => ({
  at: serverNow(),
  uid,
  name: 'Nom',
  role: ROLES[uid],
  asInterim: ROLES[uid] === 'caissierInterim',
  action: 'bookCreated',
  bookId: 'bNew',
  targetId: 'bNew',
  detail: '',
  ...over,
});

const without = (data, key) => {
  const copy = { ...data };
  delete copy[key];
  return copy;
};

// --- 12. Livres, taux, audit ------------------------------------------------
//
// Chaque refus ne change qu'une chose par rapport à un lot de base accepté
// (premier test de chaque groupe).

describe('12. Livres, taux, audit', () => {
  const rate = (uid, over = {}) => ({
    at: serverNow(),
    rateX100: 284550,
    setByUid: uid,
    setByName: 'Nom',
    note: '',
    lastAuditId: 'aNew',
    ...over,
  });

  /** Lot de création d'un livre ; `entry: null` omet l'audit. */
  function createBook(uid, { data = book(), entry = audit(uid) } = {}) {
    const db = as(uid);
    const batch = db.batch().set(db.doc(bookPath('bNew')), data);
    if (entry) batch.set(db.doc(auditPath('aNew')), entry);
    return batch.commit();
  }

  /** Lot de mise à jour du livre b1 ; `entry: null` omet l'audit. */
  function updateBook(uid, changes, options = {}) {
    const {
      entry = audit(uid, { action: 'bookUpdated', bookId: 'b1', targetId: 'b1' }),
    } = options;
    const db = as(uid);
    const batch = db
      .batch()
      .update(db.doc(bookPath('b1')), { lastAuditId: 'aNew', ...changes });
    if (entry) batch.set(db.doc(auditPath('aNew')), entry);
    return batch.commit();
  }

  const rateAudit = (uid, over = {}) =>
    audit(uid, { action: 'rateSet', bookId: null, targetId: 'rNew', ...over });

  /** Lot de création d'un taux ; `entry: null` omet l'audit. */
  function setRate(uid, { data = rate(uid), entry = rateAudit(uid) } = {}) {
    const db = as(uid);
    const batch = db.batch().set(db.doc(ratePath('rNew')), data);
    if (entry) batch.set(db.doc(auditPath('aNew')), entry);
    return batch.commit();
  }

  // Taux : action permise au Directeur comme au Chargé.
  const addAudit = (uid, data = rateAudit(uid)) =>
    as(uid).doc(auditPath('aNew')).set(data);

  beforeEach(async () => {
    await seed();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      for (const uid of ['fin', 'rev', 'intIn', 'intPast']) {
        await db.doc(memberPath(uid)).update({ bookIds: ['b1'] });
      }
      await db
        .doc(memberPath('cai2'))
        .set(member({ email: 'cai2@exemple.cd', role: 'caissier' }));
      await db.doc(bookPath('b1')).set(book({ lastAuditId: 'aOld' }));
      await db.doc(bookPath('b2')).set(book({ lastAuditId: 'aOld' }));
      await db.doc(ratePath('r1')).set(rate('dir', { lastAuditId: 'aOld' }));
      // Entrées déjà présentes, chacune visant la bonne cible : seule leur
      // antériorité empêche de les réutiliser.
      await db.doc(auditPath('aOld')).set(audit('dir'));
      await db.doc(auditPath('aOldBook')).set(
        audit('dir', { action: 'bookUpdated', bookId: 'b1', targetId: 'b1' }),
      );
      await db.doc(auditPath('aOldRate')).set(rateAudit('dir'));
    });
  });

  describe('livres : création', () => {
    it('le Directeur crée un livre avec son entrée d\'audit', async () => {
      await assertSucceeds(createBook('dir'));
    });

    it('chacun des quatre types est accepté', async () => {
      for (const type of [
        'caisseBanque', 'reserveEpargne', 'caisseEspeces', 'capitalProjets',
      ]) {
        const db = as('dir');
        await assertSucceeds(
          db
            .batch()
            .set(db.doc(bookPath(type)), book({ type, lastAuditId: `a-${type}` }))
            .set(db.doc(auditPath(`a-${type}`)), audit('dir', { targetId: type }))
            .commit(),
        );
      }
    });

    it('un nom de 1 et de 60 caractères est accepté', async () => {
      await assertSucceeds(createBook('dir', { data: book({ name: 'a' }) }));
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        await ctx.firestore().doc(bookPath('bNew')).delete();
        await ctx.firestore().doc(auditPath('aNew')).delete();
      });
      await assertSucceeds(
        createBook('dir', { data: book({ name: 'a'.repeat(60) }) }),
      );
    });

    it('refusé sans entrée d\'audit', async () => {
      await assertFails(createBook('dir', { entry: null }));
    });

    it('refusé avec un audit d\'une autre cible', async () => {
      await assertFails(
        createBook('dir', { entry: audit('dir', { targetId: 'b2' }) }),
      );
    });

    it('refusé avec un audit d\'une autre action', async () => {
      await assertFails(
        createBook('dir', { entry: audit('dir', { action: 'rateSet' }) }),
      );
    });

    it('refusé avec un audit qui existait déjà', async () => {
      await assertFails(
        createBook('dir', { data: book({ lastAuditId: 'aOld' }), entry: null }),
      );
    });

    it('refusé si lastAuditId n\'est pas une chaîne', async () => {
      await assertFails(createBook('dir', { data: book({ lastAuditId: null }) }));
      await assertFails(createBook('dir', { data: book({ lastAuditId: 5 }) }));
    });

    it('refusé si le solde diffère de l\'ouverture', async () => {
      await assertFails(
        createBook('dir', { data: book({ balanceUsdCents: 1001 }) }),
      );
      await assertFails(
        createBook('dir', { data: book({ balanceCdfCents: 501 }) }),
      );
    });

    it('refusé si les montants ne sont pas entiers', async () => {
      await assertFails(
        createBook('dir', {
          data: book({ openingUsdCents: 1.5, balanceUsdCents: 1.5 }),
        }),
      );
      await assertFails(
        createBook('dir', {
          data: book({ openingCdfCents: '5', balanceCdfCents: '5' }),
        }),
      );
    });

    it('refusé avec un type inconnu', async () => {
      await assertFails(createBook('dir', { data: book({ type: 'autre' }) }));
    });

    it('refusé avec un nom vide, de 61 caractères ou non textuel', async () => {
      await assertFails(createBook('dir', { data: book({ name: '' }) }));
      await assertFails(
        createBook('dir', { data: book({ name: 'a'.repeat(61) }) }),
      );
      await assertFails(createBook('dir', { data: book({ name: ['a'] }) }));
    });

    it('refusé si color, archived ou createdAt est mal typé', async () => {
      await assertFails(createBook('dir', { data: book({ color: 'rouge' }) }));
      await assertFails(createBook('dir', { data: book({ archived: 'non' }) }));
      await assertFails(createBook('dir', { data: book({ createdAt: 'hier' }) }));
    });

    it('refusé avec une clé en trop (dont lastOpId) ou une clé manquante', async () => {
      await assertFails(createBook('dir', { data: book({ extra: 1 }) }));
      await assertFails(createBook('dir', { data: book({ lastOpId: 'op' }) }));
      for (const key of Object.keys(book())) {
        await assertFails(createBook('dir', { data: without(book(), key) }));
      }
    });

    it('refusé hors de l\'espace, même avec un lot bien formé', async () => {
      for (const uid of ['stranger', 'dirB']) {
        const entry = audit(uid, { role: 'directeur' });
        await assertFails(createBook(uid, { entry }));
      }
    });

    it('refusé pour tous les autres que le Directeur', async () => {
      for (const uid of EVERYONE.filter((u) => u !== 'dir')) {
        await assertFails(createBook(uid));
      }
    });
  });

  describe('livres : lecture', () => {
    it('le Directeur lit tous les livres, sans bookIds', async () => {
      await assertSucceeds(as('dir').doc(bookPath('b1')).get());
      await assertSucceeds(as('dir').doc(bookPath('b2')).get());
    });

    it('le Chargé et le Caissier ne lisent que les livres ouverts', async () => {
      for (const uid of ['fin', 'cai']) {
        await assertSucceeds(as(uid).doc(bookPath('b1')).get());
        await assertFails(as(uid).doc(bookPath('b2')).get());
      }
    });

    it('un Caissier sans livre ne lit rien', async () => {
      await assertFails(as('cai2').doc(bookPath('b1')).get());
    });

    it('un révoqué ne lit pas, même un livre de sa liste', async () => {
      await assertFails(as('rev').doc(bookPath('b1')).get());
    });

    it('un intérimaire, même hors période, lit ses livres seulement', async () => {
      for (const uid of ['intIn', 'intPast']) {
        await assertSucceeds(as(uid).doc(bookPath('b1')).get());
        await assertFails(as(uid).doc(bookPath('b2')).get());
      }
    });

    it('non connecté, non membre et Directeur d\'un autre espace : non', async () => {
      await assertFails(anon().doc(bookPath('b1')).get());
      await assertFails(as('stranger').doc(bookPath('b1')).get());
      await assertFails(as('dirB').doc(bookPath('b1')).get());
    });

    it('seul le Directeur liste les livres', async () => {
      await assertSucceeds(as('dir').collection(`${ws()}/books`).get());
      for (const uid of EVERYONE.filter((u) => u !== 'dir')) {
        await assertFails(as(uid).collection(`${ws()}/books`).get());
      }
    });
  });

  describe('livres : mise à jour et suppression', () => {
    it('le Directeur change nom, couleur et archivage avec audit', async () => {
      await assertSucceeds(
        updateBook('dir', { name: 'Nouveau', color: 7, archived: true }),
      );
    });

    it('refusé sans audit, avec un audit déjà présent ou lastAuditId inchangé', async () => {
      await assertFails(updateBook('dir', { name: 'x' }, { entry: null }));
      await assertFails(
        updateBook(
          'dir', { name: 'x', lastAuditId: 'aOldBook' }, { entry: null },
        ),
      );
      await assertFails(updateBook('dir', { name: 'x', lastAuditId: 'aOld' }));
    });

    it('refusé avec un audit d\'une autre cible ou d\'une autre action', async () => {
      const ok = { action: 'bookUpdated', bookId: 'b1', targetId: 'b1' };
      await assertFails(
        updateBook(
          'dir', { name: 'x' }, { entry: audit('dir', { ...ok, targetId: 'b2' }) },
        ),
      );
      await assertFails(
        updateBook(
          'dir', { name: 'x' }, { entry: audit('dir', { ...ok, action: 'rateSet' }) },
        ),
      );
    });

    it('refusé en touchant au solde sans opération', async () => {
      await assertFails(updateBook('dir', { balanceUsdCents: 2000 }));
      await assertFails(updateBook('dir', { balanceCdfCents: 2000 }));
    });

    it('refusé en touchant à l\'ouverture, au type, à la date ou à lastOpId', async () => {
      await assertFails(updateBook('dir', { openingUsdCents: 2000 }));
      await assertFails(updateBook('dir', { openingCdfCents: 2000 }));
      await assertFails(updateBook('dir', { type: 'caisseBanque' }));
      await assertFails(updateBook('dir', { createdAt: 1 }));
      await assertFails(updateBook('dir', { lastOpId: 'op' }));
    });

    it('refusé avec un nom, une couleur ou un archivage invalide', async () => {
      await assertFails(updateBook('dir', { name: '' }));
      await assertFails(updateBook('dir', { name: 'a'.repeat(61) }));
      await assertFails(updateBook('dir', { color: 'rouge' }));
      await assertFails(updateBook('dir', { archived: 'oui' }));
    });

    it('refusé pour tous les autres que le Directeur', async () => {
      for (const uid of EVERYONE.filter((u) => u !== 'dir')) {
        await assertFails(updateBook(uid, { name: 'x' }));
      }
    });

    it('la suppression est refusée à tous, Directeur compris', async () => {
      for (const uid of EVERYONE) {
        await assertFails(as(uid).doc(bookPath('b1')).delete());
      }
    });
  });

  describe('taux', () => {
    it('le Directeur fixe un taux avec son entrée d\'audit', async () => {
      await assertSucceeds(setRate('dir'));
    });

    it('le Chargé des finances fixe un taux avec son entrée d\'audit', async () => {
      await assertSucceeds(setRate('fin'));
    });

    it('les bornes 1 et 10000000 et une note de 200 sont acceptées', async () => {
      await assertSucceeds(
        setRate('dir', { data: rate('dir', { rateX100: 1 }) }),
      );
      const db = as('fin');
      await assertSucceeds(
        db
          .batch()
          .set(
            db.doc(ratePath('rMax')),
            rate('fin', {
              rateX100: 10000000,
              note: 'a'.repeat(200),
              lastAuditId: 'aMax',
            }),
          )
          .set(db.doc(auditPath('aMax')), rateAudit('fin', { targetId: 'rMax' }))
          .commit(),
      );
    });

    it('refusé hors de l\'espace, même avec un lot bien formé', async () => {
      for (const uid of ['stranger', 'dirB']) {
        const entry = rateAudit(uid, { role: 'directeur' });
        await assertFails(setRate(uid, { entry }));
      }
    });

    it('refusé aux Caissiers, aux intérimaires et au révoqué', async () => {
      for (const uid of ['cai', 'cai2', 'intIn', 'intPast', 'rev']) {
        await assertFails(setRate(uid));
      }
    });

    it('refusé si at n\'est pas l\'heure du serveur', async () => {
      const past = firebase.firestore.Timestamp.fromMillis(Date.now() - HOUR);
      await assertFails(setRate('dir', { data: rate('dir', { at: past }) }));
      await assertFails(
        setRate('dir', { data: rate('dir', { at: Date.now() }) }),
      );
    });

    it('refusé si rateX100 est nul, négatif, trop grand ou non entier', async () => {
      for (const rateX100 of [0, -1, 10000001, 1.5, '284550']) {
        await assertFails(setRate('dir', { data: rate('dir', { rateX100 }) }));
      }
    });

    it('refusé si setByUid n\'est pas l\'appelant', async () => {
      await assertFails(
        setRate('fin', { data: rate('fin', { setByUid: 'dir' }) }),
      );
    });

    it('refusé si setByName ou note est invalide', async () => {
      for (const setByName of ['', 'Autre']) {
        await assertFails(
          setRate('dir', { data: rate('dir', { setByName }) }),
        );
      }
      await assertFails(
        setRate('dir', { data: rate('dir', { note: 'a'.repeat(201) }) }),
      );
      await assertFails(setRate('dir', { data: rate('dir', { note: null }) }));
      await assertFails(setRate('dir', { data: rate('dir', { note: ['x'] }) }));
    });

    it('refusé avec une clé en trop ou une clé manquante', async () => {
      await assertFails(setRate('dir', { data: rate('dir', { extra: 1 }) }));
      for (const key of Object.keys(rate('dir'))) {
        await assertFails(setRate('dir', { data: without(rate('dir'), key) }));
      }
    });

    it('refusé sans audit, ou avec un audit déjà présent', async () => {
      await assertFails(setRate('dir', { entry: null }));
      await assertFails(
        setRate('dir', {
          data: rate('dir', { lastAuditId: 'aOldRate' }),
          entry: null,
        }),
      );
    });

    it('refusé avec un audit d\'une autre cible ou d\'une autre action', async () => {
      await assertFails(
        setRate('dir', { entry: rateAudit('dir', { targetId: 'r1' }) }),
      );
      await assertFails(
        setRate('dir', { entry: rateAudit('dir', { action: 'bookUpdated' }) }),
      );
    });

    it('mise à jour et suppression refusées à tous', async () => {
      for (const uid of EVERYONE) {
        await assertFails(as(uid).doc(ratePath('r1')).update({ note: 'x' }));
        await assertFails(as(uid).doc(ratePath('r1')).delete());
      }
    });

    it('la mise à jour est refusée même avec un audit valable', async () => {
      const db = as('dir');
      await assertFails(
        db
          .batch()
          .set(db.doc(ratePath('r1')), rate('dir'))
          .set(db.doc(auditPath('aNew')), rateAudit('dir', { targetId: 'r1' }))
          .commit(),
      );
    });

    it('tout membre actif lit et liste les taux', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'cai2', 'intIn']) {
        await assertSucceeds(as(uid).doc(ratePath('r1')).get());
        await assertSucceeds(
          as(uid).collection(`${ws()}/rates`).orderBy('at', 'desc').limit(1).get(),
        );
      }
    });

    it('révoqué, intérimaire hors période, non membre, non connecté : non', async () => {
      for (const db of [as('rev'), as('intPast'), as('stranger'), anon()]) {
        await assertFails(db.doc(ratePath('r1')).get());
        await assertFails(db.collection(`${ws()}/rates`).get());
      }
    });
  });

  describe('audit', () => {
    const listAudit = (db) =>
      db.collection(`${ws()}/audit`).orderBy('at', 'desc').limit(100).get();

    it('le Directeur lit et liste', async () => {
      await assertSucceeds(as('dir').doc(auditPath('aOld')).get());
      await assertSucceeds(listAudit(as('dir')));
    });

    it('personne d\'autre ne lit ni ne liste', async () => {
      const others = [
        'fin', 'cai', 'cai2', 'rev', 'intIn', 'intPast', 'stranger',
      ];
      for (const db of [...others.map((u) => as(u)), anon()]) {
        await assertFails(db.doc(auditPath('aOld')).get());
        await assertFails(listAudit(db));
        await assertFails(db.collection(`${ws()}/audit`).get());
      }
    });

    it('le Chargé ne lit pas l\'entrée que son propre lot a créée', async () => {
      const db = as('fin');
      await assertSucceeds(
        db
          .batch()
          .set(db.doc(ratePath('rNew')), rate('fin'))
          .set(db.doc(auditPath('aNew')), rateAudit('fin'))
          .commit(),
      );
      await assertFails(db.doc(auditPath('aNew')).get());
      await assertSucceeds(as('dir').doc(auditPath('aNew')).get());
    });

    const BOOK_ACTIONS = ['bookCreated', 'bookUpdated', 'bookAccessChanged'];
    const MANAGER_ACTIONS = [
      'rateSet', 'operationEdited', 'operationDeleted',
      'documentCreated', 'documentEdited', 'documentCancelled',
    ];

    it('le Directeur et le Chargé créent une entrée rateSet à leur nom', async () => {
      await assertSucceeds(addAudit('fin'));
      await assertSucceeds(
        as('dir').doc(auditPath('aDir')).set(rateAudit('dir')),
      );
    });

    it('le Chargé trace aussi la modification et la suppression d\'opération', async () => {
      for (const action of MANAGER_ACTIONS) {
        await assertSucceeds(
          as('fin')
            .doc(auditPath(`a-${action}`))
            .set(rateAudit('fin', { action })),
        );
      }
    });

    it('les actions de livre sont refusées au Chargé', async () => {
      for (const action of BOOK_ACTIONS) {
        await assertFails(addAudit('fin', rateAudit('fin', { action })));
      }
    });

    it('un Caissier ne crée aucune entrée', async () => {
      for (const action of [...BOOK_ACTIONS, ...MANAGER_ACTIONS]) {
        await assertFails(addAudit('cai', rateAudit('cai', { action })));
      }
    });

    it('un intérimaire dans sa période ne crée aucune entrée', async () => {
      for (const action of [...BOOK_ACTIONS, ...MANAGER_ACTIONS]) {
        await assertFails(addAudit('intIn', rateAudit('intIn', { action })));
      }
    });

    it('un Chargé révoqué ne crée plus d\'entrée', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('fin')).update({ status: 'revoked' }),
      );
      await assertFails(addAudit('fin'));
    });

    it('le Directeur : six actions acceptées, bookId et targetId nuls aussi', async () => {
      for (const action of [...BOOK_ACTIONS, ...MANAGER_ACTIONS]) {
        await assertSucceeds(
          as('dir')
            .doc(auditPath(`a-${action}`))
            .set(audit('dir', { action, bookId: null, targetId: null })),
        );
      }
    });

    it('refusé au révoqué, à l\'intérimaire hors période et au non-membre', async () => {
      await assertFails(addAudit('rev'));
      await assertFails(addAudit('intPast'));
      await assertFails(
        addAudit('stranger', rateAudit('stranger', { role: 'chargeFinances' })),
      );
      await assertFails(anon().doc(auditPath('aNew')).set(rateAudit('dir')));
    });

    it('refusé si uid n\'est pas l\'appelant', async () => {
      await assertFails(addAudit('fin', rateAudit('fin', { uid: 'dir' })));
    });

    it('refusé si at n\'est pas l\'heure du serveur', async () => {
      const past = firebase.firestore.Timestamp.fromMillis(Date.now() - HOUR);
      await assertFails(addAudit('fin', rateAudit('fin', { at: past })));
    });

    it('refusé si asInterim est vrai pour le Directeur ou le Chargé', async () => {
      await assertFails(addAudit('dir', rateAudit('dir', { asInterim: true })));
      await assertFails(addAudit('fin', rateAudit('fin', { asInterim: true })));
    });

    it('refusé si role n\'est pas celui de l\'appelant', async () => {
      await assertFails(addAudit('fin', rateAudit('fin', { role: 'directeur' })));
    });

    it('refusé avec une action inconnue', async () => {
      await assertFails(addAudit('fin', rateAudit('fin', { action: 'autre' })));
    });

    it('detail : 300 caractères acceptés, 301 ou non textuel refusés', async () => {
      await assertFails(
        addAudit('fin', rateAudit('fin', { detail: 'a'.repeat(301) })),
      );
      await assertFails(addAudit('fin', rateAudit('fin', { detail: null })));
      await assertFails(addAudit('fin', rateAudit('fin', { detail: ['x'] })));
      await assertSucceeds(
        addAudit('fin', rateAudit('fin', { detail: 'a'.repeat(300) })),
      );
    });

    it('refusé si name, bookId ou targetId est invalide', async () => {
      await assertFails(addAudit('fin', rateAudit('fin', { name: '' })));
      await assertFails(addAudit('fin', rateAudit('fin', { name: 'Autre' })));
      await assertFails(addAudit('fin', rateAudit('fin', { bookId: 5 })));
      await assertFails(addAudit('fin', rateAudit('fin', { targetId: 5 })));
    });

    it('refusé avec une clé en trop ou une clé manquante', async () => {
      await assertFails(addAudit('fin', rateAudit('fin', { extra: 1 })));
      for (const key of Object.keys(rateAudit('fin'))) {
        await assertFails(addAudit('fin', without(rateAudit('fin'), key)));
      }
    });

    it('mise à jour et suppression refusées à tous, Directeur compris', async () => {
      for (const uid of EVERYONE) {
        await assertFails(
          as(uid).doc(auditPath('aOld')).update({ detail: 'réécrit' }),
        );
        await assertFails(as(uid).doc(auditPath('aOld')).set(rateAudit(uid)));
        await assertFails(as(uid).doc(auditPath('aOld')).delete());
      }
    });
  });
});

// --- 13. Opérations ---------------------------------------------------------
//
// b1 : livre ouvert aux membres ; b2 : archivé, ouvert lui aussi ; b3 : actif,
// ouvert au seul Directeur. Chaque refus ne change qu'une chose par rapport à
// un lot accepté ; le solde envoyé suit le montant (sauf quand c'est lui qu'on
// fausse), pour que le refus vienne bien de la chose changée.

describe('13. Opérations', () => {
  const { FieldValue, Blob } = firebase.firestore;
  const opPath = (id, b = 'b1') => `${bookPath(b)}/operations/${id}`;
  const photoPath = (id, b = 'b1') => `${bookPath(b)}/attachments/${id}`;

  const CATEGORIES = [
    'loyerLocaux', 'stockAchats', 'transportLogistique', 'restaurationMission',
    'santeSocial', 'equipementDivers', 'fournitures', 'facturesTaxes',
    'ventesRecettes', 'prestations', 'apportFinancement', 'autre',
  ];

  /** Même forme que Operation.toMap() en Dart. */
  const operation = (uid, over = {}) => ({
    kind: 'in',
    title: 'Vente',
    currency: 'USD',
    amountCents: 500,
    rateX100: 284550,
    date: 1700006400000,
    categoryId: 'ventesRecettes',
    note: '',
    status: 'active',
    createdByUid: uid,
    createdByName: 'Nom',
    createdAt: writtenAt(uid),
    createdAsInterim: ROLES[uid] === 'caissierInterim',
    updatedAt: null,
    lastAuditId: null,
    hasAttachment: false,
    rev: 1,
    transferId: null,
    paymentId: null,
    toCurrency: null,
    toAmountCents: null,
    ...over,
  });

  /** Change de 10,00 $ contre 28 000,00 FC. */
  const exchange = (uid, over = {}) =>
    operation(uid, {
      kind: 'exchange', title: 'Change USD → CDF', currency: 'USD',
      amountCents: 1000, toCurrency: 'CDF', toAmountCents: 2800000,
      categoryId: 'autre', ...over,
    });

  const photo = (size = 1000, over = {}) => ({
    bytes: Blob.fromUint8Array(new Uint8Array(size).fill(7)),
    contentType: 'image/jpeg',
    ...over,
  });

  /** Montant signé par devise, comme Operation.effectCents en Dart. */
  function effect(op) {
    const signed = op.kind === 'in' ? op.amountCents : -op.amountCents;
    const cents = op.status === 'deleted' ? 0 : signed;
    const other =
      op.kind === 'exchange' && op.status !== 'deleted' ? op.toAmountCents : 0;
    return op.currency === 'CDF'
      ? { usd: other, cdf: cents }
      : { usd: cents, cdf: other };
  }

  /** Mise à jour du livre avec `increment` ; une devise à 0 n'est pas écrite. */
  function moveOf({ usd, cdf }, lastOpId) {
    const move = { lastOpId };
    if (usd !== 0) move.balanceUsdCents = FieldValue.increment(usd);
    if (cdf !== 0) move.balanceCdfCents = FieldValue.increment(cdf);
    return move;
  }

  /**
   * Lot de saisie (non envoyé). `move` remplace la mise à jour du livre
   * (`null` l'omet), `picture` ajoute une photo.
   */
  function recordBatch(uid, options = {}) {
    const { b = 'b1', id = 'opNew', data = operation(uid), picture } = options;
    const { move = moveOf(effect(data), id) } = options;
    const db = as(uid);
    const batch = db.batch().set(db.doc(opPath(id, b)), data);
    if (move) batch.update(db.doc(bookPath(b)), move);
    if (picture) batch.set(db.doc(photoPath(id, b)), picture);
    return batch;
  }
  const record = (uid, options) => recordBatch(uid, options).commit();
  const recordWith = (over, uid = 'cai') =>
    record(uid, { data: operation(uid, over) });

  /** Opérations de départ, telles qu'écrites par `beforeEach`. */
  const SEEDED = {
    op1: operation('cai'),
    opPhoto: operation('cai', { hasAttachment: true }),
    opGone: operation('cai', {
      status: 'deleted', rev: 2, updatedAt: 1700000000001, lastAuditId: 'aGone',
    }),
    opEx: exchange('cai'),
    opLinked: operation('cai', { transferId: 't1' }),
  };

  /**
   * Lot de modification de `id`. `entry` remplace l'audit (`null` l'omet) ;
   * `move` remplace la mise à jour du livre (`null` l'omet).
   */
  function change(uid, changes = {}, options = {}) {
    const { b = 'b1', id = 'op1', from = SEEDED[id], picture } = options;
    const { auditId = 'aNew' } = options;
    const patch = {
      updatedAt: 1700000000002,
      lastAuditId: auditId,
      rev: from.rev + 1,
      ...changes,
    };
    const next = { ...from, ...patch };
    const [was, now] = [effect(from), effect(next)];
    const {
      move = moveOf({ usd: now.usd - was.usd, cdf: now.cdf - was.cdf }, id),
      entry = opAudit(uid, {
        bookId: b,
        targetId: id,
        action: next.status === 'deleted' ? 'operationDeleted' : 'operationEdited',
      }),
    } = options;
    const db = as(uid);
    const batch = db.batch().update(db.doc(opPath(id, b)), patch);
    if (move) batch.update(db.doc(bookPath(b)), move);
    if (entry) batch.set(db.doc(auditPath(auditId)), entry);
    if (picture) batch.set(db.doc(photoPath(id, b)), picture);
    return batch.commit();
  }

  const opAudit = (uid, over = {}) =>
    audit(uid, {
      action: 'operationEdited', bookId: 'b1', targetId: 'op1', ...over,
    });

  /** Soldes réels du livre, lus sans règles. */
  async function balances(b = 'b1') {
    let data;
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      data = (await ctx.firestore().doc(bookPath(b)).get()).data();
    });
    return [data.balanceUsdCents, data.balanceCdfCents];
  }

  beforeEach(async () => {
    await seed();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      for (const uid of ['fin', 'cai', 'rev', 'intIn', 'intPast']) {
        await db.doc(memberPath(uid)).update({ bookIds: ['b1', 'b2'] });
      }
      await db
        .doc(memberPath('cai2'))
        .set(member({ email: 'cai2@exemple.cd', role: 'caissier' }));
      const base = {
        balanceUsdCents: 1000, balanceCdfCents: 0,
        lastAuditId: 'aOld', lastOpId: 'opOther',
      };
      await db.doc(bookPath('b1')).set(book(base));
      await db.doc(bookPath('b2')).set(book({ ...base, archived: true }));
      await db.doc(bookPath('b3')).set(book(base));
      for (const b of ['b1', 'b2', 'b3']) {
        for (const [id, data] of Object.entries(SEEDED)) {
          await db.doc(opPath(id, b)).set(data);
        }
        await db.doc(photoPath('opPhoto', b)).set(photo());
      }
      // Entrée antérieure, visant pourtant la bonne opération.
      await db.doc(auditPath('aOldOp')).set(opAudit('fin'));
    });
  });

  describe('saisie : soldes', () => {
    it('cas de base : entrée de 500 USD avec increment(500)', async () => {
      await assertSucceeds(record('cai'));
      assert.deepEqual(await balances(), [1500, 0]);
    });

    it('sortie de 300 avec increment(-300)', async () => {
      await assertSucceeds(recordWith({ kind: 'out', amountCents: 300 }));
      assert.deepEqual(await balances(), [700, 0]);
    });

    it('une sortie en CDF ne touche que le solde CDF', async () => {
      await assertSucceeds(
        recordWith({ kind: 'out', currency: 'CDF', amountCents: 300 }),
      );
      assert.deepEqual(await balances(), [1000, -300]);
    });

    it('la première opération d\'un livre sans lastOpId est acceptée', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(bookPath('b1')).update({ lastOpId: FieldValue.delete() }),
      );
      await assertSucceeds(record('cai'));
    });

    it('refusé sans mise à jour du livre', async () => {
      await assertFails(record('cai', { move: null }));
    });

    it('refusé si seul lastOpId change', async () => {
      await assertFails(record('cai', { move: { lastOpId: 'opNew' } }));
    });

    it('refusé avec un incrément faux ou de signe contraire', async () => {
      for (const usd of [300, 501, -500]) {
        await assertFails(
          record('cai', { move: moveOf({ usd, cdf: 0 }, 'opNew') }),
        );
      }
    });

    it('refusé si l\'autre devise bouge, ou si elle bouge à la place', async () => {
      await assertFails(
        record('cai', { move: moveOf({ usd: 500, cdf: 1 }, 'opNew') }),
      );
      await assertFails(
        record('cai', { move: moveOf({ usd: 0, cdf: 500 }, 'opNew') }),
      );
      await assertFails(
        record('cai', {
          data: operation('cai', { currency: 'CDF' }),
          move: moveOf({ usd: 1, cdf: 500 }, 'opNew'),
        }),
      );
    });

    it('refusé si un solde cesse d\'être un entier (-0 est un double)', async () => {
      const move = moveOf({ usd: 500, cdf: 0 }, 'opNew');
      await assertSucceeds(record('cai', { move: { ...move, balanceCdfCents: 0 } }));
      await assertFails(
        record('cai', {
          id: 'opNew2',
          move: { ...move, lastOpId: 'opNew2', balanceCdfCents: -0 },
        }),
      );
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(bookPath('b1')).update({ balanceUsdCents: 0 }),
      );
      const data = operation('cai', { currency: 'CDF' });
      const cdf = moveOf({ usd: 0, cdf: 500 }, 'opNew2');
      await assertFails(
        record('cai', {
          id: 'opNew2', data, move: { ...cdf, balanceUsdCents: -0 },
        }),
      );
      await assertSucceeds(
        record('cai', {
          id: 'opNew2', data, move: { ...cdf, balanceUsdCents: 0 },
        }),
      );
    });

    it('nom d\'un autre refusé, le sien accepté', async () => {
      for (const uid of ['cai', 'fin', 'dir']) {
        await assertFails(recordWith({ createdByName: 'Autre' }, uid));
      }
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('cai')).update({ displayName: 'Jean' }),
      );
      await assertFails(recordWith({}));
      await assertSucceeds(recordWith({ createdByName: 'Jean' }));
      // Qui corrige ensuite laisse le nom de l'auteur.
      await assertSucceeds(change('fin', { amountCents: 800 }, {
        id: 'opNew', from: operation('cai', { createdByName: 'Jean' }),
      }));
    });

    it('refusé si lastOpId manque ou nomme une autre opération', async () => {
      const { lastOpId, ...move } = moveOf({ usd: 500, cdf: 0 }, 'opNew');
      await assertFails(record('cai', { move }));
      await assertFails(record('cai', { move: { ...move, lastOpId: 'op1' } }));
      await assertFails(record('cai', { move: { ...move, lastOpId: null } }));
    });

    it('refusé si le livre change aussi d\'une autre clé', async () => {
      const move = moveOf({ usd: 500, cdf: 0 }, 'opNew');
      for (const extra of [
        { name: 'x' }, { archived: true }, { openingUsdCents: 5 },
        { lastAuditId: 'x' }, { extra: 1 },
      ]) {
        for (const uid of ['cai', 'dir']) {
          await assertFails(record(uid, { move: { ...move, ...extra } }));
        }
      }
    });

    it('mise à jour du livre sans opération dans le lot : refusée à tous', async () => {
      for (const uid of EVERYONE) {
        // op1 est à la révision 1, opGone à la révision 2.
        for (const lastOpId of ['op1', 'opGone', 'opAbsent', 'opOther']) {
          await assertFails(
            as(uid).doc(bookPath('b1')).update(moveOf({ usd: 500, cdf: 0 }, lastOpId)),
          );
        }
      }
    });

    it('deux opérations dans un lot ne partagent pas une mise à jour', async () => {
      for (const usd of [500, 1000]) {
        const db = as('cai');
        await assertFails(
          db
            .batch()
            .set(db.doc(opPath('opNew')), operation('cai'))
            .set(db.doc(opPath('opNew2')), operation('cai'))
            .update(db.doc(bookPath('b1')), moveOf({ usd, cdf: 0 }, 'opNew'))
            .commit(),
        );
      }
    });

    it('créer puis modifier la même opération dans un lot est refusé', async () => {
      const db = as('dir');
      await assertFails(
        db
          .batch()
          .set(db.doc(opPath('opNew')), operation('dir'))
          .update(db.doc(opPath('opNew')), {
            amountCents: 1000, rev: 2, updatedAt: 1, lastAuditId: 'aNew',
          })
          .set(db.doc(auditPath('aNew')), opAudit('dir', { targetId: 'opNew' }))
          .update(db.doc(bookPath('b1')), moveOf({ usd: 500, cdf: 0 }, 'opNew'))
          .commit(),
      );
    });

    it('les lots de deux caissiers préparés hors ligne s\'additionnent', async () => {
      const first = recordBatch('cai', { id: 'opA' });
      const second = recordBatch('intIn', {
        id: 'opB', data: operation('intIn', { kind: 'out', amountCents: 200 }),
      });
      await assertSucceeds(first.commit());
      await assertSucceeds(second.commit());
      assert.deepEqual(await balances(), [1300, 0]);
    });
  });

  describe('saisie : qui et quand', () => {
    it('Directeur, Chargé, Caissier et intérimaire en période : oui', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'intIn']) {
        await assertSucceeds(record(uid, { id: `op-${uid}` }));
      }
      assert.deepEqual(await balances(), [3000, 0]);
    });

    it('le Directeur saisit dans un livre absent de sa liste', async () => {
      await assertSucceeds(record('dir', { b: 'b3' }));
    });

    it('sans ce livre, révoqué ou hors période : non', async () => {
      for (const uid of ['cai2', 'rev', 'intPast']) {
        await assertFails(record(uid));
      }
    });

    it('intérimaire pas encore en période : non', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('intFuture')).update({ bookIds: ['b1'] }),
      );
      await assertFails(
        record('intFuture', {
          data: operation('intFuture', {
            createdAsInterim: true, createdAt: Date.now(),
          }),
        }),
      );
    });

    it('non-membre, Directeur d\'un autre espace, non connecté : non', async () => {
      await assertFails(record('stranger'));
      await assertFails(record('dirB'));
      const db = anon();
      await assertFails(
        db
          .batch()
          .set(db.doc(opPath('opNew')), operation('cai'))
          .update(db.doc(bookPath('b1')), moveOf({ usd: 500, cdf: 0 }, 'opNew'))
          .commit(),
      );
    });

    it('livre non ouvert : refusé à tout autre que le Directeur', async () => {
      for (const uid of ['fin', 'cai', 'intIn']) {
        await assertFails(record(uid, { b: 'b3' }));
      }
    });

    it('livre archivé : refusé à tous, Directeur compris', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'intIn']) {
        await assertFails(record(uid, { b: 'b2' }));
      }
    });

    it('livre inexistant : refusé', async () => {
      const db = as('dir');
      await assertFails(db.doc(opPath('opNew', 'bNone')).set(operation('dir')));
    });

    it('createdByUid d\'un autre : refusé', async () => {
      await assertFails(recordWith({ createdByUid: 'fin' }));
    });

    it('createdAsInterim ne correspondant pas au rôle : refusé', async () => {
      await assertFails(recordWith({ createdAsInterim: true }, 'cai'));
      await assertFails(recordWith({ createdAsInterim: false }, 'intIn'));
    });

    it('état de départ : status, rev, updatedAt et lastAuditId imposés', async () => {
      await assertFails(recordWith({ status: 'deleted' }));
      for (const rev of [0, 2, '1']) await assertFails(recordWith({ rev }));
      await assertFails(recordWith({ updatedAt: 1700000000000 }));
      await assertFails(recordWith({ lastAuditId: 'aOldOp' }));
    });
  });

  describe('saisie : délai de grâce de l\'intérim', () => {
    const setInterim = (fields) =>
      testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('intIn')).update(fields),
      );
    /** Saisies de l'intérimaire à l'heure `at` : simple, change, avec photo. */
    const KINDS = {
      'saisie': (createdAt) =>
        record('intIn', { data: operation('intIn', { createdAt }) }),
      'change': (createdAt) =>
        record('intIn', { data: exchange('intIn', { createdAt }) }),
      'saisie avec photo': (createdAt) =>
        record('intIn', {
          data: operation('intIn', { createdAt, hasAttachment: true }),
          picture: photo(),
        }),
    };
    for (const [kind, write] of Object.entries(KINDS)) {
      for (const c of INTERIM_CASES) {
        it(`${kind}, ${c.name} : ${c.ok ? 'accepté' : 'refusé'}`, async () => {
          const { member: fields, at } = interimCase(c);
          await setInterim(fields);
          await (c.ok ? assertSucceeds : assertFails)(write(at));
        });
      }
    }

    it('bornes de la période : début inclus, fin exclue', async () => {
      const now = Date.now();
      const from = now - 5 * DAY, until = now - DAY;
      await setInterim({ interimFrom: from, interimUntil: until });
      const at = (createdAt, id) =>
        record('intIn', { id, data: operation('intIn', { createdAt }) });
      await assertFails(at(from - 1, 'op1a'));
      await assertFails(at(until, 'op2a'));
      await assertSucceeds(at(from, 'op3a'));
      await assertSucceeds(at(until - 1, 'op4a'));
    });

    it('intérim sans période : refusé', async () => {
      for (const fields of [
        { interimFrom: null, interimUntil: null },
        { interimFrom: Date.now() - DAY, interimUntil: null },
        { interimFrom: null, interimUntil: Date.now() + DAY },
      ]) {
        await setInterim(fields);
        await assertFails(record('intIn'));
      }
    });

    it('un Caissier ordinaire n\'est pas concerné', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('cai')).update({
          interimFrom: Date.now() - 9 * DAY, interimUntil: Date.now() - 8 * DAY,
        }),
      );
      await assertSucceeds(recordWith({ createdAt: 1700000000000 }));
    });

    it('le délai n\'ouvre rien d\'autre : ni taux lu, ni cachet, ni livre', async () => {
      const { member: fields, at } = interimCase(INTERIM_CASES[1]);
      await setInterim(fields);
      const db = as('intIn');
      await assertFails(db.collection(`${ws()}/rates`).get());
      await assertFails(db.doc(brandingPath()).get());
      await assertFails(record('intIn', {
        b: 'b3', data: operation('intIn', { createdAt: at }),
      }));
      await assertFails(record('intIn', {
        b: 'b2', data: operation('intIn', { createdAt: at }),
      }));
    });
  });

  describe('saisie : bornes et forme', () => {
    it('les valeurs limites sont acceptées', async () => {
      const limits = [
        { amountCents: 1 }, { amountCents: 100000000000 },
        { rateX100: 1 }, { rateX100: 10000000 },
        { title: 'a' }, { title: 'a'.repeat(120) }, { note: 'a'.repeat(500) },
        { date: 86400000 }, { date: 4102358400000 },
        { createdAt: 1 }, { createdAt: 4102444799999 },
      ];
      for (const [i, over] of limits.entries()) {
        await assertSucceeds(
          record('cai', { id: `op-${i}`, data: operation('cai', over) }),
        );
      }
    });

    it('chacune des 12 catégories est acceptée', async () => {
      for (const categoryId of CATEGORIES) {
        await assertSucceeds(
          record('cai', {
            id: categoryId, data: operation('cai', { categoryId }),
          }),
        );
      }
    });

    const refused = {
      amountCents: [0, -1, 100000000001, 1.5],
      rateX100: [0, -1, 10000001, 1.5, null],
      status: ['autre', null],
      categoryId: ['inconnue', '', null],
      title: ['', 'a'.repeat(121), null, ['a']],
      note: ['a'.repeat(501), null, ['a']],
      // Un jour, pas une heure : minuit UTC seulement.
      date: [
        'hier', null, 1.5, 0, -1, 4102444800000, 1, 1700000000000,
        1700006399999, 1700006400001, 1700002800000, 4102444799999,
      ],
      createdAt: ['hier', null, 0, -1, 4102444800000],
      createdByName: ['', 'a'.repeat(101), null],
      hasAttachment: ['oui', null],
    };
    for (const [key, values] of Object.entries(refused)) {
      it(`${key} hors bornes ou mal typé : refusé`, async () => {
        for (const value of values) {
          await assertFails(recordWith({ [key]: value }));
        }
      });
    }

    it('devise ou sens inconnu : refusé, quel que soit le solde envoyé', async () => {
      const moves = [500, -500, 0].map((usd) => moveOf({ usd, cdf: 0 }, 'opNew'));
      for (const over of [
        { currency: 'EUR' }, { currency: 'usd' }, { currency: null },
        { kind: 'entree' }, { kind: null },
      ]) {
        for (const move of moves) {
          await assertFails(
            record('cai', { data: operation('cai', over), move }),
          );
        }
      }
    });

    it('un montant textuel est refusé', async () => {
      await assertFails(
        record('cai', {
          data: operation('cai', { amountCents: '500' }),
          move: moveOf({ usd: 500, cdf: 0 }, 'opNew'),
        }),
      );
    });

    it('clé en trop ou clé manquante : refusé', async () => {
      await assertFails(recordWith({ extra: 1 }));
      const move = moveOf({ usd: 500, cdf: 0 }, 'opNew');
      for (const key of Object.keys(operation('cai'))) {
        await assertFails(
          record('cai', { data: without(operation('cai'), key), move }),
        );
      }
    });
  });

  describe('modification et suppression', () => {
    it('le Chargé passe un montant de 500 à 800 avec audit', async () => {
      await assertSucceeds(change('fin', { amountCents: 800 }));
      assert.deepEqual(await balances(), [1300, 0]);
    });

    it('le Directeur aussi, même dans un livre absent de sa liste', async () => {
      await assertSucceeds(change('dir', { amountCents: 200 }, { b: 'b3' }));
      assert.deepEqual(await balances('b3'), [700, 0]);
    });

    it('un changement de devise corrige les deux soldes', async () => {
      await assertSucceeds(change('fin', { currency: 'CDF', amountCents: 900 }));
      assert.deepEqual(await balances(), [500, 900]);
    });

    it('un changement de sens compte double', async () => {
      await assertSucceeds(change('fin', { kind: 'out' }));
      assert.deepEqual(await balances(), [0, 0]);
    });

    it('un changement sans effet sur le solde nomme quand même l\'opération', async () => {
      await assertFails(change('fin', { title: 'Autre' }, { move: null }));
      await assertSucceeds(change('fin', { title: 'Autre' }));
      assert.deepEqual(await balances(), [1000, 0]);
    });

    it('refusé si le solde ne suit pas l\'écart exact', async () => {
      const wrong = [
        null,
        { lastOpId: 'op1' },
        moveOf({ usd: 800, cdf: 0 }, 'op1'),
        moveOf({ usd: -300, cdf: 0 }, 'op1'),
        moveOf({ usd: 300, cdf: 1 }, 'op1'),
      ];
      for (const move of wrong) {
        await assertFails(change('fin', { amountCents: 800 }, { move }));
      }
    });

    it('changement de devise : refusé si un seul des deux soldes suit', async () => {
      for (const delta of [
        { usd: -500, cdf: 0 }, { usd: 0, cdf: 500 }, { usd: 500, cdf: 500 },
      ]) {
        await assertFails(
          change('fin', { currency: 'CDF' }, { move: moveOf(delta, 'op1') }),
        );
      }
    });

    it('refusé sans audit, avec un ancien audit ou lastAuditId nul', async () => {
      const c = { amountCents: 800 };
      await assertFails(change('fin', c, { entry: null }));
      await assertFails(
        change('fin', { ...c, lastAuditId: 'aOldOp' }, { entry: null }),
      );
      await assertFails(change('fin', { ...c, lastAuditId: null }));
    });

    it('un audit ne sert pas deux modifications successives', async () => {
      await assertSucceeds(change('fin', { amountCents: 800 }));
      await assertFails(
        change('fin', { amountCents: 900 }, {
          from: { ...SEEDED.op1, amountCents: 800, rev: 2 }, entry: null,
        }),
      );
    });

    it('refusé si l\'audit vise une autre opération ou un autre livre', async () => {
      for (const over of [
        { targetId: 'opPhoto' }, { targetId: null },
        { bookId: 'b3' }, { bookId: null },
      ]) {
        await assertFails(
          change('fin', { amountCents: 800 }, { entry: opAudit('fin', over) }),
        );
      }
    });

    it('refusé si l\'action de l\'audit ne correspond pas', async () => {
      for (const action of ['operationDeleted', 'rateSet']) {
        await assertFails(
          change('fin', { amountCents: 800 }, { entry: opAudit('fin', { action }) }),
        );
      }
      await assertFails(
        change('fin', { status: 'deleted' }, { entry: opAudit('fin') }),
      );
    });

    it('refusé si rev n\'avance pas d\'exactement 1', async () => {
      for (const rev of [1, 3, 0]) {
        await assertFails(change('fin', { amountCents: 800, rev }));
      }
    });

    it('updatedAt : entier entre 1970 et 2100, sinon refusé', async () => {
      for (const updatedAt of [null, 'hier', 1.5, 0, -1, 4102444800000]) {
        await assertFails(change('fin', { amountCents: 800, updatedAt }));
      }
      await assertSucceeds(
        change('fin', { amountCents: 800, updatedAt: 4102444799999 }),
      );
    });

    it('l\'auteur et la date de saisie ne changent jamais', async () => {
      for (const over of [
        { createdByUid: 'fin' }, { createdByName: 'Autre' },
        { createdAt: 1 }, { createdAsInterim: true },
      ]) {
        await assertFails(change('fin', over));
      }
    });

    it('les autres clés se modifient ensemble', async () => {
      await assertSucceeds(
        change('fin', {
          kind: 'out', title: 'T', currency: 'CDF', amountCents: 7,
          rateX100: 300000, date: 1700092800000, categoryId: 'autre', note: 'n',
        }),
      );
      assert.deepEqual(await balances(), [500, -7]);
    });

    it('les bornes valent aussi à la modification', async () => {
      for (const over of [
        { amountCents: 0 }, { amountCents: -1 }, { amountCents: 100000000001 },
        { rateX100: 0 }, { currency: 'EUR' }, { categoryId: 'inconnue' },
        { title: '' }, { note: 'a'.repeat(501) }, { status: 'autre' },
        { date: 0 }, { date: 4102444800000 }, { date: 1700002800000 },
        { extra: 1 }, { note: FieldValue.delete() },
      ]) {
        await assertFails(change('fin', over));
      }
    });

    it('refusé aux Caissiers, intérimaires et révoqué, même à l\'auteur', async () => {
      for (const uid of ['cai', 'cai2', 'intIn', 'intPast', 'rev']) {
        await assertFails(change(uid, { amountCents: 800 }));
        // Sans audit, qui leur est de toute façon refusé.
        await assertFails(change(uid, { amountCents: 800 }, { entry: null }));
        await assertFails(change(uid, { status: 'deleted' }));
      }
    });

    it('refusé au Chargé dans un livre non ouvert, à tous s\'il est archivé', async () => {
      await assertFails(change('fin', { amountCents: 800 }, { b: 'b3' }));
      await assertFails(change('fin', { amountCents: 800 }, { b: 'b2' }));
      await assertFails(change('dir', { amountCents: 800 }, { b: 'b2' }));
    });

    // Quand le livre nomme déjà l'opération et que le solde ne bouge pas, le
    // livre n'est pas écrit : l'opération doit se défendre seule.
    it('sans écriture du livre, les règles de l\'opération suffisent', async () => {
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        for (const b of ['b1', 'b2', 'b3']) {
          await ctx.firestore().doc(bookPath(b)).update({ lastOpId: 'op1' });
        }
      });
      const c = { title: 'Autre' };
      await assertFails(change('fin', { ...c, rev: 3 }, { move: null }));
      await assertFails(change('fin', { ...c, rev: 1 }, { move: null }));
      await assertFails(change('cai', c, { move: null }));
      await assertFails(change('fin', c, { move: null, b: 'b3' }));
      await assertFails(change('fin', c, { move: null, b: 'b2' }));
      await assertFails(change('dir', c, { move: null, b: 'b2' }));
      await assertFails(change('fin', { amountCents: 501 }, { move: null }));
      await assertSucceeds(change('fin', c, { move: null }));
    });

    it('la suppression logique restitue le solde, sans retour possible', async () => {
      await assertSucceeds(change('fin', { status: 'deleted' }));
      assert.deepEqual(await balances(), [500, 0]);
      const from = { ...SEEDED.op1, status: 'deleted', rev: 2 };
      await assertFails(
        change('fin', { status: 'active' }, { from, auditId: 'aNew2' }),
      );
      assert.deepEqual(await balances(), [500, 0]);
    });

    it('une suppression ne réécrit rien d\'autre sur la ligne', async () => {
      for (const over of [
        { title: 'Autre' }, { amountCents: 800 }, { kind: 'out' },
        { currency: 'CDF' }, { rateX100: 300000 }, { date: 1700092800000 },
        { categoryId: 'autre' }, { note: 'n' }, { hasAttachment: true },
      ]) {
        await assertFails(change('fin', { status: 'deleted', ...over }));
      }
      await assertSucceeds(change('fin', { status: 'deleted' }));
    });

    it('supprimer sans restituer le solde est refusé', async () => {
      for (const move of [null, { lastOpId: 'op1' }]) {
        await assertFails(change('fin', { status: 'deleted' }, { move }));
      }
    });

    it('une opération supprimée ne revient pas et ne se modifie plus', async () => {
      for (const uid of ['dir', 'fin']) {
        for (const over of [
          { status: 'active' }, { title: 'Autre' }, { amountCents: 800 },
        ]) {
          await assertFails(change(uid, over, { id: 'opGone' }));
        }
      }
    });

    it('recréer une opération existante ou supprimée est refusé', async () => {
      for (const id of ['op1', 'opGone']) {
        await assertFails(record('cai', { id }));
        await assertFails(record('dir', { id }));
      }
    });

    it('la suppression physique est refusée à tous, Directeur compris', async () => {
      for (const uid of EVERYONE) {
        await assertFails(as(uid).doc(opPath('op1')).delete());
        await assertFails(as(uid).doc(opPath('opGone')).delete());
      }
      const db = as('dir');
      await assertFails(
        db
          .batch()
          .delete(db.doc(opPath('op1')))
          .update(db.doc(bookPath('b1')), moveOf({ usd: -500, cdf: 0 }, 'op1'))
          .set(
            db.doc(auditPath('aNew')),
            opAudit('dir', { action: 'operationDeleted' }),
          )
          .commit(),
      );
    });
  });

  describe('change USD-CDF', () => {
    const recordEx = (over = {}, options = {}, uid = 'cai') =>
      record(uid, { data: exchange(uid, over), ...options });

    it('10,00 $ contre 28 000,00 FC : les deux soldes bougent', async () => {
      await assertSucceeds(recordEx());
      assert.deepEqual(await balances(), [0, 2800000]);
    });

    it('dans l\'autre sens aussi', async () => {
      await assertSucceeds(
        recordEx({
          currency: 'CDF', amountCents: 2800000,
          toCurrency: 'USD', toAmountCents: 1000,
        }),
      );
      assert.deepEqual(await balances(), [2000, -2800000]);
    });

    it('qui saisit une opération saisit un change, personne d\'autre', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'intIn']) {
        await assertSucceeds(recordEx({}, { id: `op-${uid}` }, uid));
      }
      for (const uid of ['cai2', 'rev', 'intPast', 'stranger']) {
        await assertFails(recordEx({}, {}, uid));
      }
      await assertFails(recordEx({}, { b: 'b3' }));
      await assertFails(recordEx({}, { b: 'b2' }));
    });

    it('avec photo', async () => {
      await assertSucceeds(
        recordEx({ hasAttachment: true }, { picture: photo() }),
      );
    });

    it('mêmes devises : refusé, quel que soit le solde envoyé', async () => {
      for (const [currency, key] of [['USD', 'usd'], ['CDF', 'cdf']]) {
        const data = exchange('cai', { currency, toCurrency: currency });
        for (const cents of [-1000, 2800000, 2799000, 0]) {
          await assertFails(
            record('cai', {
              data, move: moveOf({ usd: 0, cdf: 0, [key]: cents }, 'opNew'),
            }),
          );
        }
      }
    });

    it('montants limites acceptés', async () => {
      for (const [i, over] of [
        { amountCents: 1 }, { amountCents: 100000000000 },
        { toAmountCents: 1 }, { toAmountCents: 100000000000 },
      ].entries()) {
        await assertSucceeds(recordEx(over, { id: `op-${i}` }));
      }
    });

    it('montant nul, négatif, énorme ou non entier : refusé', async () => {
      for (const key of ['amountCents', 'toAmountCents']) {
        for (const value of [0, -1, 100000000001, 1.5]) {
          await assertFails(recordEx({ [key]: value }));
        }
        for (const value of [null, '1000']) {
          for (const usd of [-1000, 0]) {
            for (const cdf of [2800000, 1000, 0]) {
              await assertFails(
                recordEx({ [key]: value }, { move: moveOf({ usd, cdf }, 'opNew') }),
              );
            }
          }
        }
      }
    });

    it('toCurrency absente ou inconnue : refusé', async () => {
      for (const toCurrency of [null, 'EUR', 'cdf', '', 1, ['CDF']]) {
        for (const cdf of [2800000, 0]) {
          await assertFails(
            recordEx({ toCurrency }, { move: moveOf({ usd: -1000, cdf }, 'opNew') }),
          );
        }
      }
    });

    it('toCurrency ou toAmountCents sur une entrée ou une sortie : refusé', async () => {
      for (const kind of ['in', 'out']) {
        const usd = kind === 'in' ? 500 : -500;
        for (const over of [
          { toCurrency: 'CDF' }, { toCurrency: 'USD' }, { toCurrency: 'EUR' },
          { toAmountCents: 900 }, { toAmountCents: 0 },
          { toCurrency: 'CDF', toAmountCents: 900 },
          { toCurrency: 'USD', toAmountCents: 900 },
        ]) {
          for (const cdf of [0, 900, -900]) {
            await assertFails(
              record('cai', {
                data: operation('cai', { kind, ...over }),
                move: moveOf({ usd, cdf }, 'opNew'),
              }),
            );
          }
        }
      }
    });

    it('refusé si les soldes ne bougent pas des deux montants exacts', async () => {
      const wrong = [
        null,
        { lastOpId: 'opNew' },
        ...[
          { usd: -1000, cdf: 0 }, { usd: 0, cdf: 2800000 },
          { usd: 1000, cdf: 2800000 }, { usd: -1000, cdf: -2800000 },
          { usd: 1000, cdf: -2800000 }, { usd: 2800000, cdf: -1000 },
          { usd: -1000, cdf: 2800001 }, { usd: -1000, cdf: 2799999 },
          { usd: -999, cdf: 2800000 }, { usd: -1001, cdf: 2800000 },
        ].map((delta) => moveOf(delta, 'opNew')),
      ];
      for (const move of wrong) await assertFails(recordEx({}, { move }));
      assert.deepEqual(await balances(), [1000, 0]);
    });

    it('livre archivé : refusé à tous, Directeur compris', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'intIn']) {
        await assertFails(recordEx({}, { b: 'b2' }, uid));
      }
      assert.deepEqual(await balances('b2'), [1000, 0]);
    });

    it('createdByUid d\'un autre : refusé', async () => {
      for (const forged of ['fin', 'dir', 'cai2']) {
        await assertFails(recordEx({ createdByUid: forged }));
      }
      await assertFails(recordEx({ createdByUid: 'cai' }, {}, 'fin'));
      assert.deepEqual(await balances(), [1000, 0]);
    });

    it('createdAsInterim ne correspondant pas au rôle : refusé', async () => {
      await assertFails(recordEx({ createdAsInterim: true }, {}, 'cai'));
      await assertFails(recordEx({ createdAsInterim: true }, {}, 'fin'));
      await assertFails(recordEx({ createdAsInterim: false }, {}, 'intIn'));
      await assertSucceeds(recordEx({}, { id: 'opInterim' }, 'intIn'));
      assert.deepEqual(await balances(), [0, 2800000]);
    });

    describe('valeur à virgule flottante, par l\'API REST', () => {
      // Le SDK JavaScript écrit tout nombre entier comme un entier : seule
      // l'API REST peut envoyer 2800000.0 (doubleValue), comme un autre client.
      const root = `projects/${PROJECT_ID}/databases/(default)/documents`;
      const url = (action) =>
        `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/${root}:${action}`;

      const fieldOf = (v) => {
        if (v === null) return { nullValue: null };
        if (typeof v === 'string') return { stringValue: v };
        if (typeof v === 'boolean') return { booleanValue: v };
        if (typeof v === 'object') return { doubleValue: v.double };
        return { integerValue: String(v) };
      };

      /** Jeton non signé, accepté par l'émulateur, avec les règles appliquées. */
      const token = (uid) => {
        const part = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
        const claims = { user_id: uid, sub: uid, email: EMAILS[uid] };
        return `${part({ alg: 'none', typ: 'JWT' })}.${part(claims)}.`;
      };

      /** Lot du change `id` (10,00 $ → 28 000 FC), avec `over` pour l'opération. */
      async function commit(uid, id, over = {}) {
        const data = { ...exchange(uid), ...over };
        const book = `${root}/${bookPath('b1')}`;
        const body = {
          writes: [
            {
              update: {
                name: `${root}/${opPath(id)}`,
                fields: Object.fromEntries(
                  Object.entries(data).map(([k, v]) => [k, fieldOf(v)]),
                ),
              },
              currentDocument: { exists: false },
            },
            {
              update: { name: book, fields: { lastOpId: { stringValue: id } } },
              updateMask: { fieldPaths: ['lastOpId'] },
              updateTransforms: [
                { fieldPath: 'balanceUsdCents', increment: { integerValue: '-1000' } },
                { fieldPath: 'balanceCdfCents', increment: { integerValue: '2800000' } },
              ],
              currentDocument: { exists: true },
            },
          ],
        };
        const res = await fetch(url('commit'), {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token(uid)}`,
          },
          body: JSON.stringify(body),
        });
        return res.status;
      }

      it('contrôle : le même lot en entiers est accepté par l\'API REST', async () => {
        assert.equal(await commit('cai', 'opRest'), 200);
        assert.deepEqual(await balances(), [0, 2800000]);
      });

      it('toAmountCents ou amountCents en nombre à virgule : refusé', async () => {
        assert.equal(
          await commit('cai', 'opD1', { toAmountCents: { double: 2800000 } }),
          403,
        );
        assert.equal(
          await commit('cai', 'opD2', { amountCents: { double: 1000 } }),
          403,
        );
        assert.equal(
          await commit('cai', 'opD3', { rateX100: { double: 284550 } }),
          403,
        );
        assert.deepEqual(await balances(), [1000, 0]);
      });
    });

    it('la suppression rend les deux montants', async () => {
      for (const [uid, b] of [['fin', 'b1'], ['dir', 'b3']]) {
        await assertSucceeds(
          change(uid, { status: 'deleted' }, { b, id: 'opEx', auditId: `a-${uid}` }),
        );
        assert.deepEqual(await balances(b), [2000, -2800000]);
      }
      const from = { ...SEEDED.opEx, status: 'deleted', rev: 2 };
      await assertFails(
        change('fin', { status: 'active' }, { id: 'opEx', from, auditId: 'aNew2' }),
      );
    });

    it('suppression refusée si un seul des deux soldes est rendu', async () => {
      for (const move of [
        null,
        { lastOpId: 'opEx' },
        moveOf({ usd: 1000, cdf: 0 }, 'opEx'),
        moveOf({ usd: 0, cdf: -2800000 }, 'opEx'),
        moveOf({ usd: -1000, cdf: 2800000 }, 'opEx'),
        moveOf({ usd: 1000, cdf: -2799999 }, 'opEx'),
      ]) {
        await assertFails(change('fin', { status: 'deleted' }, { id: 'opEx', move }));
      }
    });

    it('suppression refusée sans audit, aux Caissiers, ou en réécrivant', async () => {
      const gone = { status: 'deleted' };
      await assertFails(change('fin', gone, { id: 'opEx', entry: null }));
      await assertFails(change('dir', gone, { id: 'opEx', b: 'b2' }));
      for (const uid of ['cai', 'cai2', 'intIn', 'intPast', 'rev']) {
        await assertFails(change(uid, gone, { id: 'opEx' }));
      }
      for (const over of [
        { toAmountCents: 1 }, { toCurrency: null }, { title: 'Autre' },
        { transferId: 't1' }, { kind: 'in', toCurrency: null, toAmountCents: null },
      ]) {
        await assertFails(change('fin', { ...gone, ...over }, { id: 'opEx' }));
      }
    });

    it('un change ne se modifie pas, même par le Directeur', async () => {
      for (const uid of ['dir', 'fin']) {
        for (const over of [
          {}, { title: 'Autre' }, { note: 'n' }, { date: 1700092800000 },
          { rateX100: 300000 }, { categoryId: 'transportLogistique' },
          { amountCents: 800 }, { toAmountCents: 2900000 },
          { currency: 'CDF', toCurrency: 'USD' }, { transferId: 't1' },
          { kind: 'in', toCurrency: null, toAmountCents: null },
          { kind: 'out', toCurrency: null, toAmountCents: null },
        ]) {
          await assertFails(change(uid, over, { id: 'opEx' }));
        }
        await assertFails(
          change(uid, { hasAttachment: true }, { id: 'opEx', picture: photo() }),
        );
      }
    });

    it('un change ne se modifie pas non plus sans écriture du livre', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(bookPath('b1')).update({ lastOpId: 'opEx' }),
      );
      await assertFails(
        change('fin', { title: 'Autre' }, { id: 'opEx', move: null }),
      );
    });

    it('une entrée ne devient pas un change', async () => {
      for (const over of [
        { kind: 'exchange', toCurrency: 'CDF', toAmountCents: 2800000 },
        { toCurrency: 'CDF', toAmountCents: 2800000 },
        { toCurrency: 'CDF' }, { toAmountCents: 1 },
      ]) {
        await assertFails(change('fin', over));
      }
      await assertFails(
        change('fin', { kind: 'exchange' }, {
          move: moveOf({ usd: -1000, cdf: 0 }, 'op1'),
        }),
      );
    });
  });

  describe('lien de transfert', () => {
    // Seule exception : une jambe, avec son transfert (transfers.test.js).
    it('une saisie ne porte pas de transferId', async () => {
      for (const transferId of ['t1', '', 1]) {
        await assertFails(recordWith({ transferId }));
        await assertFails(recordWith({ transferId }, 'dir'));
        await assertFails(
          record('cai', { data: exchange('cai', { transferId }) }),
        );
      }
    });

    it('une opération liée ne se modifie ni ne se supprime seule', async () => {
      for (const uid of ['dir', 'fin']) {
        for (const over of [
          { status: 'deleted' }, { title: 'Autre' }, { amountCents: 800 },
          { transferId: null }, { transferId: 't2' }, {},
        ]) {
          await assertFails(change(uid, over, { id: 'opLinked' }));
        }
      }
    });

    it('une modification n\'ajoute pas de lien', async () => {
      await assertFails(change('fin', { transferId: 't1' }));
      await assertFails(change('fin', { status: 'deleted', transferId: 't1' }));
    });
  });

  describe('lecture', () => {
    const month = (db, b) =>
      db
        .collection(`${bookPath(b)}/operations`)
        .where('date', '>=', 1)
        .where('date', '<', 1800000000000);

    it('livre ouvert : opérations et photos, même hors période d\'intérim', async () => {
      for (const uid of ['dir', 'fin', 'cai', 'intIn', 'intPast']) {
        const db = as(uid);
        await assertSucceeds(db.doc(opPath('op1')).get());
        await assertSucceeds(month(db, 'b1').get());
        await assertSucceeds(db.doc(photoPath('opPhoto')).get());
        await assertSucceeds(db.doc(opPath('op1', 'b2')).get());
      }
      await assertSucceeds(as('dir').doc(opPath('op1', 'b3')).get());
    });

    it('rapport : le compte des opérations suit le droit de lecture', async () => {
      // Même requête que OperationRepository.countSince.
      const count = (uid, b) =>
        getCountFromServer(
          as(uid).collection(`${bookPath(b)}/operations`)
            .where('date', '>=', 1).orderBy('date')._delegate,
        );
      for (const uid of ['dir', 'fin']) {
        const snap = await assertSucceeds(count(uid, 'b1'));
        assert.ok(snap.data().count > 0);
      }
      await assertFails(count('fin', 'b3'));
      await assertFails(count('rev', 'b1'));
    });

    it('livre non ouvert : ni opération ni photo', async () => {
      for (const uid of ['fin', 'cai', 'intIn', 'intPast']) {
        const db = as(uid);
        await assertFails(db.doc(opPath('op1', 'b3')).get());
        await assertFails(month(db, 'b3').get());
        await assertFails(db.doc(photoPath('opPhoto', 'b3')).get());
      }
    });

    it('sans livre, révoqué, non-membre, non connecté : rien', async () => {
      for (const db of [
        as('cai2'), as('rev'), as('stranger'), as('dirB'), anon(),
      ]) {
        await assertFails(db.doc(opPath('op1')).get());
        await assertFails(month(db, 'b1').get());
        await assertFails(db.doc(photoPath('opPhoto')).get());
      }
    });

    it('sans livre, tous rôles : ni livre ni opération ; le profil et le taux '
        + 'du jour restent lisibles', async () => {
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        const db = ctx.firestore();
        await db.doc(ratePath('r1')).set({ at: new Date(), rateX100: 280000 });
        for (const uid of ['fin', 'cai', 'intIn', 'dir']) {
          await db.doc(memberPath(uid)).update({ bookIds: [] });
        }
      });
      for (const uid of ['fin', 'cai', 'intIn', 'dir']) {
        const db = as(uid);
        const check = uid === 'dir' ? assertSucceeds : assertFails;
        await check(db.doc(bookPath('b1')).get());
        await check(db.doc(opPath('op1')).get());
        await check(month(db, 'b1').get());
        await check(db.doc(photoPath('opPhoto')).get());
        await assertSucceeds(db.doc(orgPath()).get());
        await assertSucceeds(db.collection(`${ws()}/rates`).get());
      }
    });

    it('pas de requête sur les opérations de tous les livres', async () => {
      for (const uid of ['dir', 'cai']) {
        await assertFails(as(uid).collectionGroup('operations').get());
      }
    });
  });

  describe('photo', () => {
    const withPhoto = (uid, picture = photo(), over = {}) =>
      record(uid, {
        data: operation(uid, { hasAttachment: true, ...over }), picture,
      });

    it('cai ajoute une photo de 256000 octets avec l\'opération', async () => {
      await assertSucceeds(withPhoto('cai', photo(256000)));
    });

    it('intIn aussi, dans sa période', async () => {
      await assertSucceeds(withPhoto('intIn'));
    });

    it('refusé à 256001 octets', async () => {
      await assertFails(withPhoto('cai', photo(256001)));
    });

    it('refusé si l\'opération ne porte pas hasAttachment', async () => {
      await assertFails(withPhoto('cai', photo(), { hasAttachment: false }));
    });

    it('refusé à cai2, au révoqué et hors période', async () => {
      for (const uid of ['cai2', 'rev', 'intPast']) {
        await assertFails(withPhoto(uid));
      }
    });

    it('refusé si la forme est mauvaise', async () => {
      for (const over of [
        { bytes: 'texte' }, { bytes: null },
        { contentType: 'image/png' }, { extra: 1 },
      ]) {
        await assertFails(withPhoto('cai', photo(10, over)));
      }
      for (const key of ['bytes', 'contentType']) {
        await assertFails(withPhoto('cai', without(photo(), key)));
      }
    });

    it('refusé hors du lot de l\'opération, ou sans opération', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(photoPath('opPhoto')).delete(),
      );
      for (const uid of ['cai', 'fin', 'dir']) {
        await assertFails(as(uid).doc(photoPath('opPhoto')).set(photo()));
        await assertFails(as(uid).doc(photoPath('opAbsent')).set(photo()));
      }
      // Même refus pour une opération déjà modifiée (révision 2).
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(opPath('opPhoto')).update({ rev: 2 }),
      );
      for (const uid of ['cai', 'fin', 'dir']) {
        await assertFails(as(uid).doc(photoPath('opPhoto')).set(photo()));
      }
    });

    it('fin et dir remplacent la photo en modifiant l\'opération', async () => {
      await assertSucceeds(
        change('fin', {}, { id: 'opPhoto', picture: photo(20) }),
      );
      await assertSucceeds(
        change('dir', {}, {
          id: 'opPhoto', b: 'b3', picture: photo(20), auditId: 'aNew2',
        }),
      );
    });

    it('fin ajoute une photo à une opération qui n\'en avait pas', async () => {
      await assertSucceeds(
        change('fin', { hasAttachment: true }, { picture: photo() }),
      );
    });

    it('remplacement refusé sans modification tracée de l\'opération', async () => {
      for (const uid of EVERYONE) {
        await assertFails(as(uid).doc(photoPath('opPhoto')).set(photo(20)));
        await assertFails(
          as(uid).doc(photoPath('opPhoto')).update({ bytes: photo(20).bytes }),
        );
      }
    });

    it('remplacement refusé à cai et intIn', async () => {
      for (const uid of ['cai', 'intIn']) {
        await assertFails(change(uid, {}, { id: 'opPhoto', picture: photo(20) }));
      }
    });

    it('un caissier ne reprend pas une photo orpheline de même nom', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(photoPath('opNew')).set(photo()),
      );
      await assertFails(withPhoto('cai', photo(20)));
    });

    it('remplacement trop lourd ou lors d\'une suppression : refusé', async () => {
      await assertFails(
        change('fin', {}, { id: 'opPhoto', picture: photo(256001) }),
      );
      await assertFails(
        change('fin', { status: 'deleted' }, { id: 'opPhoto', picture: photo(20) }),
      );
    });

    it('la suppression d\'une photo est refusée à tous', async () => {
      for (const uid of EVERYONE) {
        await assertFails(as(uid).doc(photoPath('opPhoto')).delete());
      }
    });
  });

  // L'émulateur ne recompte pas un chemin déjà lu par une autre écriture du
  // lot : ces deux tests montrent que les lots passent ici, pas le compte
  // au pire (16) expliqué dans firestore.rules et vérifié par budget.test.js.
  it('Directeur, photo seule, lastOpId déjà sur cette opération', async () => {
    await testEnv.withSecurityRulesDisabled((ctx) =>
      ctx.firestore().doc(bookPath('b3')).update({ lastOpId: 'opPhoto' }),
    );
    await assertSucceeds(
      change('dir', {}, { b: 'b3', id: 'opPhoto', picture: photo(256000) }),
    );
    assert.deepEqual(await balances('b3'), [1000, 0]);
  });

  it('changement de devise, audit et photo remplacée dans un même lot', async () => {
    for (const [uid, b] of [['fin', 'b1'], ['dir', 'b3']]) {
      await assertSucceeds(
        change(uid, { currency: 'CDF', amountCents: 900 }, {
          b, id: 'opPhoto', picture: photo(256000),
          entry: opAudit(uid, { bookId: b, targetId: 'opPhoto' }),
          auditId: `a-${uid}`,
        }),
      );
      assert.deepEqual(await balances(b), [500, 900]);
    }
  });
});

// --- 16. Dates bornées (intérim et création de livre) ------------------------
//
// Une date hors de 1970–2099 ferait lever DateTime.fromMillisecondsSinceEpoch
// dans l'application : les règles la refusent comme isDateMs partout ailleurs.

describe('16. Dates d\'intérim et de création de livre bornées', () => {
  beforeEach(seed);

  // Entier sûr pour le SDK de test (au-delà de 2^53 il part en flottant) et déjà
  // hors des bornes de DateTime (8,64e15).
  const ABSURD = 9000000000000000;
  const newInvite = (over = {}) =>
    invite({ email: 'neuf@radio.cd', role: 'caissier', bookIds: ['b1'], ...over });

  it('dates valides acceptées : fiche (Directeur) et invitation', async () => {
    const now = Date.now();
    await assertSucceeds(
      as('dir').doc(memberPath('cai')).update({
        role: 'caissierInterim',
        interimFrom: now,
        interimUntil: now + 7 * 24 * HOUR,
      }),
    );
    await assertSucceeds(
      as('dir').doc(invitePath('DATESOK001')).set(
        newInvite({
          role: 'caissierInterim',
          interimFrom: now,
          interimUntil: now + 7 * 24 * HOUR,
        }),
      ),
    );
  });

  it('Directeur : une date d\'intérim absurde sur une fiche est refusée', async () => {
    const now = Date.now();
    for (const over of [
      { interimFrom: now, interimUntil: ABSURD },
      { interimFrom: ABSURD, interimUntil: ABSURD + 1 },
      { interimFrom: -1, interimUntil: now },
      { interimFrom: 0, interimUntil: now },
      { interimFrom: now, interimUntil: 4102444800000 },
    ]) {
      await assertFails(
        as('dir').doc(memberPath('cai')).update({ role: 'caissierInterim', ...over }),
      );
      await assertFails(as('dir').doc(memberPath('intPast')).update(over));
    }
  });

  it('une date d\'intérim absurde sur une invitation est refusée', async () => {
    const now = Date.now();
    await assertFails(
      as('dir').doc(invitePath('DATESKO001')).set(
        newInvite({ role: 'caissierInterim', interimFrom: now, interimUntil: ABSURD }),
      ),
    );
    await assertFails(
      as('dir').doc(invitePath('DATESKO002')).set(
        newInvite({ role: 'caissierInterim', interimFrom: ABSURD, interimUntil: ABSURD + 1 }),
      ),
    );
  });

  // Dates écrites avant ces bornes : elles restent jusqu'à ce qu'on les
  // corrige, sans bloquer les autres changements.
  const OLD = {
    'fin absurde': (now) => ({ interimFrom: now - HOUR, interimUntil: ABSURD }),
    'début à 0': (now) => ({ interimFrom: 0, interimUntil: now + 24 * HOUR }),
  };
  for (const [name, dates] of Object.entries(OLD)) {
    it(`fiche déjà enregistrée, ${name} : changement de nom, révocation`, async () => {
      const now = Date.now();
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('intIn')).update(dates(now)),
      );
      const own = as('intIn').doc(memberPath('intIn'));
      const byDir = as('dir').doc(memberPath('intIn'));
      await assertSucceeds(own.update({ displayName: 'Jean' }));
      // Une nouvelle date absurde reste refusée, l'autre fût-elle ancienne.
      await assertFails(byDir.update({ interimUntil: ABSURD - 1 }));
      await assertFails(byDir.update({ interimFrom: -1 }));
      await assertFails(
        byDir.update({ status: 'revoked', interimUntil: 4102444800000 }),
      );
      await assertSucceeds(byDir.update({ bookIds: ['b1'] }));
      await assertSucceeds(byDir.update({ status: 'revoked' }));
      await assertSucceeds(
        byDir.update({ interimFrom: now, interimUntil: now + HOUR }),
      );
      // Une fois corrigée, l'ancienne valeur ne revient pas.
      await assertFails(byDir.update(dates(now)));
    });
  }

  it('adhésion : dates d\'une ancienne invitation gardées, jamais d\'autres', async () => {
    const now = Date.now();
    const dates = { interimFrom: now, interimUntil: ABSURD };
    const claim = (code, over) =>
      claimBatch(as('u9', 'zoe@radio.cd'), {
        uid: 'u9',
        code,
        memberData: member({
          displayName: 'Zoé',
          email: 'zoe@radio.cd',
          role: 'caissierInterim',
          bookIds: ['b1'],
          ...over,
        }),
      }).commit();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      for (const [code, over] of [
        ['CODEABSURD', dates],
        ['CODEVALIDE', { interimFrom: now, interimUntil: now + HOUR }],
      ]) {
        await ctx.firestore().doc(invitePath(code)).set(
          invite({
            email: 'zoe@radio.cd', role: 'caissierInterim', bookIds: ['b1'],
            ...over,
          }),
        );
      }
    });
    await assertFails(claim('CODEVALIDE', dates));
    await assertFails(claim('CODEABSURD', { ...dates, interimUntil: ABSURD - 1 }));
    await assertSucceeds(claim('CODEABSURD', dates));
  });

  it('livre : createdAt valide accepté, absurde refusé', async () => {
    const batchBook = (createdAt) => {
      const db = as('dir');
      return db
        .batch()
        .set(db.doc(bookPath('bNew')), book({ createdAt }))
        .set(db.doc(auditPath('aNew')), audit('dir'))
        .commit();
    };
    await assertFails(batchBook(ABSURD));
    await assertFails(batchBook(4102444800000));
    await assertFails(batchBook(0));
    await assertSucceeds(batchBook(Date.now()));
  });
});
