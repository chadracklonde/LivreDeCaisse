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

// --- 12. Livres, taux, audit ------------------------------------------------
//
// Chaque refus ne change qu'une chose par rapport à un lot de base accepté
// (premier test de chaque groupe).

describe('12. Livres, taux, audit', () => {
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

  const rate = (uid, over = {}) => ({
    at: serverNow(),
    rateX100: 284550,
    setByUid: uid,
    setByName: 'Nom',
    note: '',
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
      await assertFails(
        setRate('dir', { data: rate('dir', { setByName: '' }) }),
      );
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
    it('le Directeur et le Chargé lisent et listent', async () => {
      for (const uid of ['dir', 'fin']) {
        await assertSucceeds(as(uid).doc(auditPath('aOld')).get());
        await assertSucceeds(
          as(uid)
            .collection(`${ws()}/audit`)
            .orderBy('at', 'desc')
            .limit(100)
            .get(),
        );
      }
    });

    it('personne d\'autre ne lit ni ne liste', async () => {
      const others = ['cai', 'cai2', 'rev', 'intIn', 'intPast', 'stranger'];
      for (const db of [...others.map((u) => as(u)), anon()]) {
        await assertFails(db.doc(auditPath('aOld')).get());
        await assertFails(db.collection(`${ws()}/audit`).get());
      }
    });

    it('un Chargé révoqué ne lit plus le journal', async () => {
      await testEnv.withSecurityRulesDisabled((ctx) =>
        ctx.firestore().doc(memberPath('fin')).update({ status: 'revoked' }),
      );
      await assertFails(as('fin').doc(auditPath('aOld')).get());
    });

    const BOOK_ACTIONS = ['bookCreated', 'bookUpdated', 'bookAccessChanged'];
    const MANAGER_ACTIONS = ['rateSet', 'operationEdited', 'operationDeleted'];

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
