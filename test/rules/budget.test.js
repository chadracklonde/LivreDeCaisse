// Budget de lectures de documents des règles (firestore.rules) : limites de
// Firestore, 10 par écriture et 20 par lot.
//
// Deux jeux de règles sont comparés : les règles réelles, et les mêmes où le
// marqueur MARGE-TEST de canRecordIn devient deux lectures de plus, sur deux
// chemins différents (l'émulateur ne compte qu'une fois un appel répété).
//
// Deux mesures, car l'émulateur est plus indulgent que le compte au pire : il
// ne recompte pas un appel déjà fait par une autre écriture du lot, ni la
// lecture d'un document que le lot écrit.
//   1. Émulateur : les pires lots légitimes passent avec les deux jeux.
//   2. Compte au pire, fait sur le texte des règles : dans une écriture, chaque
//      appel différent (exists, get, getAfter, par chemin) compte pour un ;
//      rien n'est partagé entre les écritures du lot. Le pire lot des règles
//      réelles doit rester à 18 au plus, donc garder deux lectures de marge.

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it, before, after, beforeEach } = require('node:test');
const {
  initializeTestEnvironment,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');
const firebase = require('firebase/compat/app').default;
require('firebase/compat/firestore');

const PER_WRITE = 10;
const PER_BATCH = 20;
const MARGIN = 2;

const MARKER = '// MARGE-TEST';
const REAL = readFileSync(
  path.join(__dirname, '..', '..', 'firestore.rules'),
  'utf8',
);
const WITH_MARGIN = REAL.replace(
  MARKER,
  '&& exists(configPath()) && exists(wsPath(ws))',
);
const RULESETS = {
  'règles réelles': REAL,
  'règles réelles et deux lectures de plus': WITH_MARGIN,
};

// --- Compte au pire ---------------------------------------------------------

/** Position de la parenthèse qui ferme celle ouverte en `open`. */
function closing(text, open) {
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if (text[i] === '(') depth++;
    if (text[i] === ')' && --depth === 0) return i;
  }
  throw new Error(`Parenthèse non fermée : ${text.slice(open, open + 60)}`);
}

/** Morceaux de `text` séparés par `separator`, hors de toute parenthèse. */
function splitTop(text, separator) {
  const parts = [''];
  let depth = 0;
  for (const c of text) {
    if ('([{'.includes(c)) depth++;
    if (')]}'.includes(c)) depth--;
    if (c === separator && depth === 0) parts.push('');
    else parts[parts.length - 1] += c;
  }
  return parts.map((part) => part.trim());
}

/** Fonctions des règles : nom -> { params, statements }. */
function parseFunctions(source) {
  const code = source.replace(/\/\/.*$/gm, '');
  const functions = new Map();
  const pattern = /function (\w+)\(([^)]*)\) \{(.*?)\n\s*\}/gs;
  for (const [, name, params, body] of code.matchAll(pattern)) {
    functions.set(name, {
      params: params.split(',').map((p) => p.trim()).filter(Boolean),
      statements: splitTop(body, ';')
        .filter(Boolean)
        .map((s) => s.replace(/^(return|let \w+ =)\s+/, '')),
    });
  }
  return functions;
}

/**
 * Appels de lecture différents que `expression` peut faire, toutes branches de
 * && et || comprises ; d'un `a ? b : c`, seule la branche la plus chère.
 */
function reads(functions, expression) {
  const [condition, ...rest] = splitTop(expression, '?');
  if (rest.length > 0) {
    const branches = splitTop(rest.join('?'), ':');
    const sets = [branches[0], branches.slice(1).join(':')].map(
      (branch) =>
        new Set([
          ...reads(functions, condition),
          ...reads(functions, branch),
        ]),
    );
    return sets[0].size >= sets[1].size ? sets[0] : sets[1];
  }
  const found = new Set();
  for (const call of expression.matchAll(/(?<![\w.])(\w+)\(/g)) {
    const open = call.index + call[0].length - 1;
    const inside = expression.slice(open + 1, closing(expression, open));
    const name = call[1];
    if (['exists', 'existsAfter', 'get', 'getAfter'].includes(name)) {
      found.add(`${name}(${inside.replace(/\s+/g, '')})`);
    } else if (functions.has(name)) {
      const { params, statements } = functions.get(name);
      const args = splitTop(inside, ',');
      for (const statement of statements) {
        const bound = statement.replace(/(?<![\w.'])\w+(?![\w'])/g, (word) =>
          params.includes(word) ? args[params.indexOf(word)] : word,
        );
        for (const read of reads(functions, bound)) found.add(read);
      }
    }
  }
  return found;
}

// --- Lots -------------------------------------------------------------------

const { FieldValue, Blob } = firebase.firestore;
const WS = 'workspaces/wsA';
const BOOK = `${WS}/books/b1`;
const AUDIT = `${WS}/audit/aNew`;

const member = (role, bookIds = []) => ({
  displayName: 'Nom', email: 'nom@radio.cd', phone: null, role,
  status: 'active', interimFrom: null, interimUntil: null, bookIds,
});

const operation = (uid) => ({
  kind: 'in', title: 'Vente', currency: 'USD', amountCents: 500,
  rateX100: 284550, date: 1700006400000, categoryId: 'ventesRecettes',
  note: '', status: 'active', createdByUid: uid, createdByName: 'Nom',
  createdAt: 1700000000000, createdAsInterim: false, updatedAt: null,
  lastAuditId: null, hasAttachment: true, rev: 1,
});

const photo = () => ({
  bytes: Blob.fromUint8Array(new Uint8Array(1000).fill(7)),
  contentType: 'image/jpeg',
});

const directorAudit = (action, targetId) => ({
  at: FieldValue.serverTimestamp(), uid: 'dir', name: 'Nom', role: 'directeur',
  asInterim: false, action, bookId: 'b1', targetId, detail: '',
});

const createWithPhoto = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${BOOK}/operations/opNew`), operation(uid))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    })
    .set(db.doc(`${BOOK}/attachments/opNew`), photo());

const CREATE_WRITES = {
  opération: 'isOperationCreate(ws, b, op)',
  livre: 'isBalanceMove(ws, b)',
  photo: 'isPhotoWrite(ws, b, op)',
};

/**
 * Pires lots légitimes. `writes` : pour chaque écriture, la condition que les
 * règles évaluent.
 */
const BATCHES = [
  {
    name: 'le Directeur modifie une opération, avec audit et photo',
    uid: 'dir',
    batch: (db) =>
      db
        .batch()
        .update(db.doc(`${BOOK}/operations/op1`), {
          amountCents: 800, updatedAt: 1700000000002, lastAuditId: 'aNew',
          rev: 2,
        })
        .update(db.doc(BOOK), {
          balanceUsdCents: FieldValue.increment(300), lastOpId: 'op1',
        })
        .set(db.doc(AUDIT), directorAudit('operationEdited', 'op1'))
        .set(db.doc(`${BOOK}/attachments/op1`), photo()),
    writes: {
      opération: 'isOperationEdit(ws, b, op)',
      livre: 'isBalanceMove(ws, b)',
      audit: 'isAuditCreate(ws)',
      photo: 'isFinanceManager(ws) && isPhotoWrite(ws, b, op)',
    },
  },
  {
    name: 'le Caissier crée une opération avec photo',
    uid: 'cai',
    batch: createWithPhoto('cai'),
    writes: CREATE_WRITES,
  },
  {
    name: 'le Directeur crée une opération avec photo',
    uid: 'dir',
    batch: createWithPhoto('dir'),
    writes: CREATE_WRITES,
  },
  {
    name: 'le Directeur modifie un livre, avec audit',
    uid: 'dir',
    batch: (db) =>
      db
        .batch()
        .update(db.doc(BOOK), { name: 'Nouveau', lastAuditId: 'aNew' })
        .set(db.doc(AUDIT), directorAudit('bookUpdated', 'b1')),
    writes: {
      // isBalanceMove, essayée d'abord, s'arrête après canRecordIn.
      livre: 'canRecordIn(ws, b) && isBookEdit(ws, b)',
      audit: 'isAuditCreate(ws)',
    },
  },
];

// --- Tests ------------------------------------------------------------------

it('le marqueur de marge est présent une fois, dans canRecordIn', () => {
  assert.equal(REAL.split(MARKER).length, 2);
  const count = (source) =>
    reads(parseFunctions(source), 'canRecordIn(ws, b)').size;
  assert.equal(count(WITH_MARGIN), count(REAL) + MARGIN);
});

it('le compte distingue les appels, pas les répétitions', () => {
  const functions = parseFunctions(`
    function p(a) {
      return /x/$(a);
    }
    function f(a) {
      let r = getAfter(p(a)).data.rev; // get(p(z))
      return r == 1 ? !exists(p(a)) : (get(p(a)).data.v == 1 && get(p(b)).data.get('a', 0) == r);
    }
  `);
  assert.deepEqual(
    [...reads(functions, 'f(u) || f(u)')].sort(),
    ['get(p(b))', 'get(p(u))', 'getAfter(p(u))'],
  );
});

for (const [title, rules] of Object.entries(RULESETS)) {
  describe(`Budget de lectures : ${title}`, () => {
    let testEnv;

    before(async () => {
      testEnv = await initializeTestEnvironment({
        projectId: 'demo-livre-de-caisse',
        firestore: { rules },
      });
    });

    after(async () => {
      if (testEnv) await testEnv.cleanup();
    });

    beforeEach(async () => {
      await testEnv.clearFirestore();
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        const db = ctx.firestore();
        await db.doc('config/app').set({ workspaceId: 'wsA' });
        await db.doc(WS).set({ name: 'Radio', ownerId: 'dir' });
        await db.doc(`${WS}/members/dir`).set(member('directeur'));
        await db.doc(`${WS}/members/cai`).set(member('caissier', ['b1']));
        await db.doc(BOOK).set({
          name: 'Caisse', type: 'caisseEspeces', color: 1, archived: false,
          openingUsdCents: 1000, openingCdfCents: 0,
          balanceUsdCents: 1000, balanceCdfCents: 0,
          createdAt: 1700000000000, lastAuditId: 'aOld', lastOpId: 'opOther',
        });
        await db.doc(`${BOOK}/operations/op1`).set(operation('cai'));
        await db.doc(`${BOOK}/attachments/op1`).set(photo());
      });
    });

    for (const { name, uid, batch, writes } of BATCHES) {
      it(`émulateur : ${name}`, async () => {
        const db = testEnv.authenticatedContext(uid).firestore();
        await assertSucceeds(batch(db).commit());
      });
    }
  });
}

describe('Compte au pire des règles réelles', () => {
  const functions = parseFunctions(REAL);

  for (const { name, writes } of BATCHES) {
    it(name, () => {
      const counts = Object.entries(writes).map(([write, condition]) => [
        write, reads(functions, condition).size,
      ]);
      const total = counts.reduce((sum, [, count]) => sum + count, 0);
      const detail = `${JSON.stringify(counts)}, total ${total}`;
      const limit = PER_BATCH - MARGIN;
      assert.ok(total <= limit, `plus de ${limit} lectures : ${detail}`);
      for (const [write, count] of counts) {
        assert.ok(count > 0 && count <= PER_WRITE, `${write} : ${detail}`);
      }
    });
  }
});
