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
