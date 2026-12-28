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
//
// Limites du compte : seuls les lots de BATCHES sont comptés, tout nouveau
// genre de lot s'y ajoute ; d'un `a ? b : c`, on garde la branche qui lit le
// plus à elle seule, même si l'autre coûterait plus une fois réunie au reste.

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
const {
  ficheOf, ficheChanges, fichePath, receiptOf, receiptFicheOf,
} = require('./fiches');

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
//
// Au moindre doute, ce lecteur lève une erreur : il ne doit jamais compter
// moins que les règles en silence.

const READS = ['exists', 'existsAfter', 'get', 'getAfter'];
/** Appels des règles qui ne lisent aucun document. */
const BUILTINS = ['path', 'string', 'int', 'float', 'bool', 'debug'];
/** Mots qui précèdent une parenthèse sans être des appels. */
const KEYWORDS = ['in', 'is'];

const STRING = String.raw`'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"`;

/**
 * Règles sans commentaires ; la ponctuation des chaînes y est codée, et
 * `firestore.get(` y devient `get(`, la même lecture. Les autres appels
 * pointés (`.keys().hasAll(`, `.get('clé', défaut)` d'une table) ne lisent
 * aucun document et ne sont pas comptés.
 */
function clean(source) {
  const pattern = new RegExp(
    `(${STRING})|//.*$|/\\*[\\s\\S]*?\\*/`, 'gm',
  );
  const code = source.replace(pattern, (_, string) =>
    string === undefined
      ? ' '
      : `'${string.slice(1, -1).replace(/[^\w./-]/g, (c) => `_${c.charCodeAt(0).toString(16)}_`)}'`,
  );
  return code.replace(
    new RegExp(`${STRING}|(?<![\\w.])firestore\\b(?:\\s*\\.\\s*(\\w+))?`, 'g'),
    (text, name) => {
      if (/^['"]/.test(text) || READS.includes(name)) return name ?? text;
      throw new Error(`Emploi inconnu dans les règles : ${text}`);
    },
  );
}

/** Position de ce qui ferme la parenthèse ou l'accolade ouverte en `open`. */
function closing(text, open) {
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if ('([{'.includes(text[i])) depth++;
    if (')]}'.includes(text[i]) && --depth === 0) return i;
  }
  throw new Error(`Bloc non fermé : ${text.slice(open, open + 60)}`);
}

/** Morceaux de `text` séparés par `separator`, hors de tout bloc. */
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

/** Remplace dans `text` chaque nom de `values` par sa valeur. */
function substitute(text, values) {
  return text.replace(
    new RegExp(`${STRING}|(?<![\\w.])\\w+`, 'g'),
    (word) => {
      if (!values.has(word)) return word;
      const value = values.get(word);
      return /^('[^']*'|[\w.]+)$/.test(value) ? value : `(${value})`;
    },
  );
}

/** Fonctions des règles : nom -> { params, statements }. */
function parseFunctions(source) {
  const code = clean(source);
  const functions = new Map();
  for (const m of code.matchAll(/\bfunction\s+(\w+)\s*\(([^)]*)\)\s*\{/g)) {
    const open = m.index + m[0].length - 1;
    functions.set(m[1], {
      params: splitTop(m[2], ',').filter(Boolean),
      statements: splitTop(
        code.slice(open + 1, closing(code, open)), ';',
      ).filter(Boolean),
    });
  }
  const keywords = code.match(/\bfunction\b/g)?.length ?? 0;
  if (functions.size !== keywords) {
    throw new Error(`${keywords} fonctions écrites, ${functions.size} comprises`);
  }
  return functions;
}

/** Expressions d'un appel, paramètres et `let` remplacés par leur valeur. */
function bodyOf(name, { params, statements }, args) {
  if (args.length !== params.length) {
    throw new Error(`${name} : ${args.length} arguments pour ${params.length}`);
  }
  const values = new Map(params.map((param, i) => [param, args[i]]));
  return statements.map((statement) => {
    const m = /^(?:return\b|let\s+(\w+)\s*=)([\s\S]+)$/.exec(statement);
    if (!m) throw new Error(`${name} : instruction non comprise : ${statement}`);
    const value = substitute(m[2].trim(), values);
    if (m[1]) values.set(m[1], value);
    return value;
  });
}

/**
 * Appels de lecture différents que `expression` peut faire, toutes branches de
 * && et || comprises ; d'un `a ? b : c`, seule la branche la plus chère.
 */
function reads(functions, expression) {
  const [condition, ...rest] = splitTop(expression, '?');
  if (rest.length > 0) {
    const branches = splitTop(rest[0], ':');
    if (rest.length > 1 || branches.length !== 2) {
      throw new Error(`Conditions en chaîne, à mettre entre parenthèses : ${expression}`);
    }
    const [yes, no] = branches.map(
      (branch) =>
        new Set([...reads(functions, condition), ...reads(functions, branch)]),
    );
    return yes.size >= no.size ? yes : no;
  }
  const found = new Set();
  for (const call of expression.matchAll(/(?<![\w.])(\w+)\s*\(/g)) {
    const [text, name] = call;
    const open = call.index + text.length - 1;
    const inside = expression.slice(open + 1, closing(expression, open));
    if (READS.includes(name)) {
      found.add(`${name}(${inside.replace(/\s+/g, '')})`);
    } else if (functions.has(name)) {
      const args = splitTop(inside, ',').filter(Boolean);
      for (const part of bodyOf(name, functions.get(name), args)) {
        for (const read of reads(functions, part)) found.add(read);
      }
    } else if (![...BUILTINS, ...KEYWORDS].includes(name)) {
      throw new Error(`Appel inconnu dans les règles : ${name}`);
    }
  }
  return found;
}

/**
 * Condition des lignes `allow <operation>` du bloc `match` de la collection
 * `collection`, telle qu'écrite dans les règles.
 */
function allowCondition(source, collection, operation) {
  const code = clean(source);
  const blocks = [
    ...code.matchAll(
      new RegExp(`\\bmatch\\s+\\S*/${collection}/\\{\\w+\\}\\s*\\{`, 'g'),
    ),
  ];
  if (blocks.length !== 1) {
    throw new Error(`${blocks.length} blocs match pour ${collection}`);
  }
  const open = blocks[0].index + blocks[0][0].length - 1;
  let block = code.slice(open + 1, closing(code, open));
  // Sans les blocs match imbriqués.
  for (let m; (m = /\bmatch\s+\S+\s*\{/.exec(block)); ) {
    const end = closing(block, m.index + m[0].length - 1);
    block = block.slice(0, m.index) + block.slice(end + 1);
  }
  const conditions = [];
  for (const [, names, condition] of block.matchAll(
    /\ballow\s+([^:;]+?)\s*(?::\s*if\b([^;]*))?;/g,
  )) {
    const operations = names.split(',').map((n) => n.trim());
    if (operations.includes(operation) || operations.includes('write')) {
      conditions.push((condition ?? 'true').trim().replace(/\s+/g, ' '));
    }
  }
  if (conditions.length === 0) {
    throw new Error(`Aucun allow ${operation} pour ${collection}`);
  }
  return conditions.length === 1
    ? conditions[0]
    : conditions.map((c) => `(${c})`).join(' || ');
}

/** Lectures de chaque écriture du lot `writes`, au pire, avec `source`. */
function countBatch(source, writes) {
  // Un autre joker ajouterait ses propres lectures à toutes les écritures.
  const wildcards = clean(source).match(/=\*\*\}\s*\{[^}]*\}/g) ?? [];
  if (
    clean(source).split('=**').length !== 2 ||
    !/^=\*\*\}\s*\{\s*allow read, write: if false;\s*\}$/.test(wildcards[0])
  ) {
    throw new Error('Le seul joker attendu est le refus par défaut');
  }
  const functions = parseFunctions(source);
  return writes.map(({ match, operation, allow, evaluated }) => {
    const condition = allowCondition(source, match, operation);
    if (evaluated && condition !== allow) {
      throw new Error(
        `allow ${operation} de ${match} a changé, revoir BATCHES : ${condition}`,
      );
    }
    return reads(functions, evaluated ?? condition).size;
  });
}

const sum = (counts) => counts.reduce((total, count) => total + count, 0);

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
  transferId: null, paymentId: null, toCurrency: null, toAmountCents: null,
});

/** Change de 5,00 $ contre 14 000,00 FC. */
const exchange = (uid) => ({
  ...operation(uid), kind: 'exchange', toCurrency: 'CDF', toAmountCents: 1400000,
});

const photo = () => ({
  bytes: Blob.fromUint8Array(new Uint8Array(1000).fill(7)),
  contentType: 'image/jpeg',
});

const directorAudit = (action, targetId) => ({
  at: FieldValue.serverTimestamp(), uid: 'dir', name: 'Nom', role: 'directeur',
  asInterim: false, action, bookId: 'b1', targetId, detail: '',
});

/** Lot du Directeur : `write` ajoute l'écriture tracée par l'audit `entry`. */
const traced = (write, entry) => (db) =>
  write(db.batch(), db).set(db.doc(AUDIT), entry);

/** Comme CrashReport.toMap. */
const crashReport = (over = {}) => ({
  at: 1798444800000, version: '0.8.0', platform: 'web', type: 'StateError',
  stack: 'package:livre_de_caisse/app.dart:12:5', count: 1, ...over,
});

const setRate = (uid, role) =>
  traced(
    (batch, db) => batch.set(db.doc(`${WS}/rates/rNew`), {
      at: FieldValue.serverTimestamp(), rateX100: 284550, setByUid: uid,
      setByName: 'Nom', note: '', lastAuditId: 'aNew',
    }),
    { ...directorAudit('rateSet', 'rNew'), bookId: null, uid, role },
  );
const RATE_WRITES = [
  { match: 'rates', operation: 'create' },
  { match: 'audit', operation: 'create' },
];

const createWithPhoto = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${BOOK}/operations/opNew`), operation(uid))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    })
    .set(db.doc(`${BOOK}/attachments/opNew`), photo());

const exchangeWithPhoto = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${BOOK}/operations/opNew`), exchange(uid))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(-500),
      balanceCdfCents: FieldValue.increment(1400000),
      lastOpId: 'opNew',
    })
    .set(db.doc(`${BOOK}/attachments/opNew`), photo());

/** Livre destination des transferts ; `tSent` est en attente, de b1 vers b2. */
const BOOK2 = `${WS}/books/b2`;

const transfer = (uid, over = {}) => ({
  fromBookId: 'b1', fromBookName: 'Caisse', toBookId: 'b2',
  toBookName: 'Studio', currency: 'USD', amountCents: 500, note: '',
  status: 'sent', sentByUid: uid, sentByName: 'Nom', sentAtMs: 1700000000000,
  sendOpId: 'opSend', receiveOpId: null, receivedByUid: null,
  receivedByName: null, receivedAtMs: null, cancelOpId: null,
  cancelledByUid: null, cancelledByName: null, cancelledAtMs: null, ...over,
});

const leg = (uid, over) => ({
  ...operation(uid), categoryId: 'autre', hasAttachment: false, ...over,
});

const sendTransfer = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${WS}/transfers/tNew`), transfer(uid, { sendOpId: 'opNew' }))
    .set(db.doc(`${BOOK}/operations/opNew`), leg(uid, {
      kind: 'out', title: 'Transfert vers Studio', transferId: 'tNew',
    }))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(-500), lastOpId: 'opNew',
    });

const receiveTransfer = (uid) => (db) =>
  db
    .batch()
    .update(db.doc(`${WS}/transfers/tSent`), {
      status: 'received', receiveOpId: 'opNew', receivedByUid: uid,
      receivedByName: 'Nom', receivedAtMs: 1700000000002,
    })
    .set(db.doc(`${BOOK2}/operations/opNew`), leg(uid, {
      title: 'Transfert depuis Caisse', transferId: 'tSent',
    }))
    .update(db.doc(BOOK2), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    });

const cancelTransfer = (uid, role) => (db) =>
  db
    .batch()
    .update(db.doc(`${WS}/transfers/tSent`), {
      status: 'cancelled', cancelOpId: 'opNew', cancelledByUid: uid,
      cancelledByName: 'Nom', cancelledAtMs: 1700000000002,
    })
    .set(db.doc(`${BOOK}/operations/opNew`), leg(uid, {
      title: 'Annulation du transfert vers Studio', transferId: 'tSent',
    }))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    })
    .set(db.doc(`${WS}/audit/opNew`), {
      ...directorAudit('transferCancelled', 'tSent'), uid, role,
    });

/** Clôture d'un livre : `cSub` attend sa validation. */
const closure = (uid) => ({
  expectedUsdCents: 1000, expectedCdfCents: 0, countedUsdCents: 900,
  countedCdfCents: 0, billsUsd: { 5: 1, 1: 4 }, billsCdf: {}, note: '',
  status: 'submitted', submittedByUid: uid, submittedByName: 'Nom',
  submittedAsInterim: false, submittedAtMs: 1700000000000,
  validatedByUid: null, validatedByName: null, validatedAtMs: null,
  validatedBalanceUsdCents: null, validatedBalanceCdfCents: null,
  lastAuditId: null, rev: 1,
});

const submitClosure = (uid) => (db) =>
  db.batch().set(db.doc(`${BOOK}/closures/cNew`), closure(uid));

const closureStep = (action, change) => (uid, role) => (db) =>
  db
    .batch()
    .update(db.doc(`${BOOK}/closures/cSub`), {
      ...change(uid), lastAuditId: 'aNew', rev: 2,
    })
    .set(db.doc(AUDIT), { ...directorAudit(action, 'cSub'), uid, role });
const validateClosure = closureStep('closureValidated', (uid) => ({
  status: 'validated', validatedByUid: uid, validatedByName: 'Nom',
  validatedAtMs: 1700000000002, validatedBalanceUsdCents: 1000,
  validatedBalanceCdfCents: 0,
}));
const deleteClosure = closureStep('closureDeleted', () => ({
  status: 'deleted',
}));

/** Facture `dInv` en attente et devis `dQuo` envoyé. */
const document = (uid, over = {}) => ({
  type: 'invoice', number: '145/2026', dateMs: 1700006400000, currency: 'USD',
  clientId: 'c1', clientName: 'Client',
  lines: [{
    qtyHundredths: 100, unit: '', designation: 'Spot', unitPriceCents: 500,
  }],
  sections: [], title: '', subject: '', intro: '', validUntilMs: null,
  dueMs: null, discountCents: 0, showWords: true, footnote: '', deposit: '',
  delay: '', warranty: '', sourceDocId: null, status: 'pending', totalCents: 500, createdByUid: uid,
  createdByName: 'Nom', createdAsInterim: false, createdAt: 1700000000000,
  updatedAt: null, lastAuditId: 'aNew', rev: 1, ...over,
});
const quote = (uid) => document(uid, {
  type: 'quote', status: 'sent', lines: [],
  sections: [{ name: 'Studio', items: document(uid).lines }],
});

const documentAudit = (uid, role, action, targetId) => ({
  ...directorAudit(action, targetId), bookId: null, uid, role,
});
const createDocument = (uid, role) => traced(
  (batch, db) => batch
    .set(db.doc(`${WS}/documents/dNew`), document(uid))
    .set(db.doc(fichePath('dNew')), ficheOf(document(uid))),
  documentAudit(uid, role, 'documentCreated', 'dNew'),
);
const documentStep = (action, change) => (uid, role) => traced(
  (batch, db) => batch
    .update(db.doc(`${WS}/documents/dInv`), {
      ...change, updatedAt: 1700000000002, lastAuditId: 'aNew', rev: 2,
    })
    .update(db.doc(fichePath('dInv')), ficheChanges({ ...change, rev: 2 })),
  documentAudit(uid, role, action, 'dInv'),
);
const editDocument = documentStep('documentEdited', { subject: 'Autre' });
const cancelDocument = documentStep('documentCancelled', {
  status: 'cancelled',
});
/** Facture tirée du devis, qui passe à « Accepté » : deux entrées d'audit. */
const transformDocument = (uid, role) => (db) =>
  db
    .batch()
    .set(db.doc(`${WS}/documents/dNew`), document(uid, { sourceDocId: 'dQuo' }))
    .set(db.doc(fichePath('dNew')), ficheOf(document(uid)))
    .set(db.doc(AUDIT), documentAudit(uid, role, 'documentCreated', 'dNew'))
    .update(db.doc(`${WS}/documents/dQuo`), {
      status: 'accepted', updatedAt: 1700000000002, lastAuditId: 'aNew2',
      rev: 2,
    })
    .update(db.doc(fichePath('dQuo')), { status: 'valid', rev: 2 })
    .set(
      db.doc(`${WS}/audit/aNew2`),
      documentAudit(uid, role, 'documentEdited', 'dQuo'),
    );
/** La fiche de `dInv` est visible, celle de `dQuo` est retirée. */
const withdrawFiche = (uid, role) => traced(
  (batch, db) => batch.update(db.doc(fichePath('dInv')), {
    withdrawn: true, withdrawAuditId: 'aNew',
  }),
  documentAudit(uid, role, 'verificationWithdrawn', 'dInv'),
);
const restoreFiche = (uid, role) => traced(
  (batch, db) => batch.update(db.doc(fichePath('dQuo')), {
    withdrawn: false, withdrawAuditId: 'aNew',
  }),
  documentAudit(uid, role, 'verificationRestored', 'dQuo'),
);

/**
 * Paiement de `dInv`, encaissé dans b1. Actifs tous les trois : `pOld` sans reçu,
 * `pRec` avec son reçu, `pRe` dont le reçu a été annulé seul.
 */
const payment = (uid, over = {}) => ({
  docId: 'dInv', docNumber: '145/2026', clientId: 'c1', payer: '',
  bookId: 'b1', method: 'cash', currency: 'USD', amountCents: 500,
  creditCurrency: 'USD', creditCents: 500, rateX100: 284550,
  dateMs: 1700006400000, note: '', opId: 'opNew', createdByUid: uid,
  createdByName: 'Nom', createdAsInterim: false, createdAt: 1700000000000,
  status: 'active', cancelOpId: null, cancelReason: null, cancelledByUid: null,
  cancelledByName: null, cancelledAtMs: null, cancelledAsInterim: null,
  cancelStampedAt: null,
  excessAcceptedCents: null, excessAcceptedByUid: null,
  excessAcceptedByName: null, excessAcceptedAtMs: null, receiptId: null, ...over,
});
const paymentOp = (uid, over) => ({
  ...operation(uid), hasAttachment: false, ...over,
});

const collectPayment = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${WS}/payments/pNew`), payment(uid))
    .set(db.doc(`${BOOK}/operations/opNew`), paymentOp(uid, {
      title: 'Paiement facture 145/2026', paymentId: 'pNew',
    }))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    });

const cancelStamp = (uid) => ({
  status: 'cancelled', cancelReason: 'Erreur', cancelledByUid: uid,
  cancelledByName: 'Nom', cancelledAtMs: 1700000000002,
  cancelledAsInterim: false, cancelStampedAt: FieldValue.serverTimestamp(),
});
const cancelPayment = (uid, pid = 'pOld') => (db) =>
  db
    .batch()
    .update(db.doc(`${WS}/payments/${pid}`), {
      ...cancelStamp(uid), cancelOpId: 'opNew',
    })
    .set(db.doc(`${BOOK}/operations/opNew`), paymentOp(uid, {
      kind: 'out', title: 'Annulation du paiement facture 145/2026',
      paymentId: pid,
    }))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(-500), lastOpId: 'opNew',
    });
const cancelWithReceipt = (uid) => (db) =>
  cancelPayment(uid, 'pRec')(db)
    .update(db.doc(`${WS}/receipts/pRec-1`), {
      ...cancelStamp(uid), rev: FieldValue.increment(1),
    })
    .update(db.doc(fichePath('pRec-1')), {
      status: 'cancelled', rev: FieldValue.increment(1),
    });

/** Émet le reçu de rang `issue` du paiement `pid`. */
const issueReceipt = (uid, pid = 'pOld', issue = 1) => (db) => {
  const id = `${pid}-${issue}`;
  const receipt = receiptOf(payment('fin'), pid, uid, { issue });
  return db
    .batch()
    .set(db.doc(`${WS}/receipts/${id}`), receipt)
    .set(db.doc(fichePath(id)), receiptFicheOf(receipt))
    .update(db.doc(`${WS}/payments/${pid}`), { receiptId: id });
};
const replaceReceipt = (uid) => (db) =>
  issueReceipt(uid, 'pRe', 2)(db).update(db.doc(fichePath('pRe-1')), {
    status: 'replaced', replacedBy: 'pRe-2',
  });
const issueEntryReceipt = (uid) => (db) => {
  const receipt = receiptOf(operation('cai'), 'op1', uid, { entry: true });
  return db
    .batch()
    .set(db.doc(`${WS}/receipts/op1-1`), receipt)
    .set(db.doc(fichePath('op1-1')), receiptFicheOf(receipt));
};
const receiptStep = (action, change, fiche) => (uid, role) => traced(
  (batch, db) => batch
    .update(db.doc(`${WS}/receipts/pRec-1`), {
      ...change(uid), lastAuditId: 'aNew', rev: 2,
    })
    .update(db.doc(fichePath('pRec-1')), { ...fiche, rev: 2 }),
  { ...directorAudit(action, 'pRec-1'), uid, role },
);
const cancelReceipt = receiptStep(
  'receiptCancelled', cancelStamp, { status: 'cancelled' },
);
const renumberReceipt = receiptStep(
  'receiptRenumbered', () => ({ number: '0152' }), { number: '0152' },
);

const acceptExcess = (uid) => (db) =>
  db.batch().update(db.doc(`${WS}/payments/pOld`), {
    excessAcceptedCents: 500, excessAcceptedByUid: uid,
    excessAcceptedByName: 'Nom', excessAcceptedAtMs: 1700000000002,
  });

/** Dette `debt1` du livre b1, à encaisser. */
const debt = (uid) => ({
  side: 'receivable', party: 'Tiers', clientId: 'c1', phone: '',
  description: '', currency: 'USD', amountCents: 10000,
  dateMs: 1700006400000, dueMs: null, status: 'open', createdByUid: uid,
  createdByName: 'Nom', createdAt: 1700000000000, lastAuditId: null, rev: 1,
});
const createDebt = (uid) => (db) =>
  db.batch().set(db.doc(`${BOOK}/debts/debtNew`), debt(uid));
const debtStep = (action, change) => (uid, role) => traced(
  (batch, db) => batch.update(db.doc(`${BOOK}/debts/debt1`), {
    ...change, lastAuditId: 'aNew', rev: 2,
  }),
  { ...directorAudit(action, 'debt1'), uid, role },
);
const editDebt = debtStep('debtEdited', { amountCents: 12000 });
const cancelDebt = debtStep('debtCancelled', { status: 'cancelled' });
const closeDebt = (db) =>
  db.batch().update(db.doc(`${BOOK}/debts/debt1`), { status: 'closed', rev: 2 });
const repayDebt = (uid) => (db) =>
  db
    .batch()
    .set(db.doc(`${BOOK}/operations/opNew`), paymentOp(uid, {
      title: 'Remboursement — Tiers',
    }))
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(500), lastOpId: 'opNew',
    })
    .set(db.doc(`${BOOK}/debtPayments/opNew`), {
      debtId: 'debt1', createdByUid: uid, createdAt: 1700000000000,
    });

/** Budget du livre b1, dont l'identifiant vient des champs. */
const budgetDoc = (uid, over = {}) => ({
  year: 2026, month: 12, categoryId: 'fournitures', currency: 'USD',
  amountCents: 10000, updatedByUid: uid, updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
const HELD_BUDGET = `${BOOK}/budgets/2026-11-fournitures-USD`;
/** « Reprendre le mois précédent » en écrit autant, un par envoi. */
const createBudget = (uid) => (db) => db.batch()
  .set(db.doc(`${BOOK}/budgets/2026-12-fournitures-USD`), budgetDoc(uid));
const editBudget = (uid) => (db) => db.batch()
  .set(db.doc(HELD_BUDGET), budgetDoc(uid, { month: 11, amountCents: 5 }));
const deleteBudget = (db) => db.batch().delete(db.doc(HELD_BUDGET));

/** Objectif d'épargne du livre b1. */
const goalDoc = (uid, over = {}) => ({
  name: 'Émetteur', currency: 'USD', targetCents: 50000, dueMs: null,
  archived: false, updatedByUid: uid, updatedByName: 'Nom',
  updatedAt: 1700000000000, ...over,
});
const saveGoal = (id, uid, over) => (db) =>
  db.batch().set(db.doc(`${BOOK}/goals/${id}`), goalDoc(uid, over));
const moveGoal = (uid) => (db) =>
  db.batch().set(db.doc(`${BOOK}/goalMoves/mNew`), {
    goalId: 'goal1', amountCents: 5000, byUid: uid, byName: 'Nom',
    at: 1700000000000,
  });

/** Seuils de solde bas du livre b1. */
const saveAlerts = (db) =>
  db.batch().set(db.doc(`${WS}/alertSettings/b1`), {
    lowUsdCents: 5000, lowCdfCents: null, updatedByUid: 'dir',
    updatedByName: 'Nom', updatedAt: 1700000000000,
  });

/** Récurrence du livre b1 ; `rec1` attend sa première échéance. */
const recurrenceDoc = (uid, over = {}) => ({
  title: 'Loyer', kind: 'out', categoryId: 'loyerLocaux', currency: 'USD',
  amountCents: 500, note: '', frequency: 'monthly', startMs: 1700006400000,
  nextIndex: 0, active: true, updatedByUid: uid, updatedByName: 'Nom',
  updatedAt: 1700000000000, rev: 1, ...over,
});
const REC1 = `${BOOK}/recurrences/rec1`;
const createRecurrence = (uid) => (db) =>
  db.batch().set(db.doc(`${BOOK}/recurrences/recNew`), recurrenceDoc(uid));
/** Corriger, suspendre et passer une échéance en écrivent autant. */
const skipOccurrence = (uid) => (db) =>
  db.batch().set(db.doc(REC1), recurrenceDoc(uid, { nextIndex: 1, rev: 2 }));
const deleteRecurrence = (db) => db.batch().delete(db.doc(REC1));
const validateOccurrence = (uid) => (db) =>
  skipOccurrence(uid)(db)
    .set(db.doc(`${BOOK}/operations/rec_rec1_0`), {
      ...operation(uid), kind: 'out', title: 'Loyer',
      categoryId: 'loyerLocaux', hasAttachment: false,
    })
    .update(db.doc(BOOK), {
      balanceUsdCents: FieldValue.increment(-500), lastOpId: 'rec_rec1_0',
    });

/** Coordonnées publiques déjà en ligne, corrigées. */
const publicProfile = (over = {}) => ({
  name: 'Radio', phone: '+243812345678', whatsapp: '243812345678',
  email: 'contact@radio.cd', address: 'Kindu', rccm: 'R1', idNat: 'N1', ...over,
});
const correctPublicProfile = (db) =>
  db.batch().set(db.doc('publicProfiles/wsA'), publicProfile({ phone: '' }));

/**
 * Mise à jour d'un livre : la règle s'arrête à la première branche vraie, donc
 * seule `evaluated` est comptée. `allow` recopie la ligne réelle : si elle
 * change, le test échoue et ces deux cas sont à revoir.
 */
const bookUpdate = (evaluated) => ({
  match: 'books',
  operation: 'update',
  allow: 'isBalanceMove(ws, b) || isBookEdit(ws, b)',
  evaluated,
});
const BALANCE_MOVE = bookUpdate('isBalanceMove(ws, b)');
// isBalanceMove, essayée d'abord, s'arrête sur les clés changées sans rien lire.
const BOOK_EDIT = bookUpdate('isBookEdit(ws, b)');

const CREATE_WRITES = [
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
  { match: 'attachments', operation: 'create' },
];

const SEND_WRITES = [
  { match: 'transfers', operation: 'create' },
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
];
// Même principe que pour un livre : la réception s'arrête à la première
// branche, l'annulation en sort après canRecordIn, sur les clés changées.
const transferUpdate = (evaluated) => ({
  match: 'transfers',
  operation: 'update',
  allow: 'isTransferReceive(ws, id) || isTransferCancel(ws, id)',
  evaluated,
});
const RECEIVE_WRITES = [
  transferUpdate('isTransferReceive(ws, id)'),
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
];
const CANCEL_WRITES = [
  transferUpdate(
    'canRecordIn(ws, resource.data.toBookId, request.resource.data.receivedAtMs)' +
      ' && isTransferCancel(ws, id)',
  ),
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
  { match: 'audit', operation: 'create' },
];

// Chaque branche compare d'abord les statuts et les clés changées : les autres
// sortent sans rien lire.
const paymentUpdate = (evaluated) => ({
  match: 'payments',
  operation: 'update',
  allow:
    'isPaymentCancel(ws, id) || isExcessAccept(ws) || isReceiptLink(ws, id)',
  evaluated,
});
const COLLECT_WRITES = [
  { match: 'payments', operation: 'create' },
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
];
const CANCEL_PAYMENT_WRITES = [
  paymentUpdate('isPaymentCancel(ws, id)'),
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
];

// Une correction s'arrête à la première branche ; un classement en sort sur les
// statuts, sans rien lire.
const debtUpdate = (evaluated) => ({
  match: 'debts',
  operation: 'update',
  allow: 'isDebtEdit(ws, b, id) || isDebtStatusMove(ws, b)',
  evaluated,
});
const DEBT_STEP_WRITES = [
  debtUpdate('isDebtEdit(ws, b, id)'), { match: 'audit', operation: 'create' },
];
const REPAY_DEBT_WRITES = [
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
  { match: 'debtPayments', operation: 'create' },
];
const VALIDATE_WRITES = [
  { match: 'recurrences', operation: 'update' },
  { match: 'operations', operation: 'create' },
  BALANCE_MOVE,
];

const SUBMIT_CLOSURE_WRITES = [{ match: 'closures', operation: 'create' }];
// Les deux branches de la ligne sont comptées ensemble.
const CLOSURE_STEP_WRITES = [
  { match: 'closures', operation: 'update' },
  { match: 'audit', operation: 'create' },
];

// La copie s'arrête à la première branche ; un remplacement ou un retrait en
// sort sur les clés changées, sans rien lire.
const ficheUpdate = (evaluated) => ({
  match: 'verifications',
  operation: 'update',
  allow:
    'isVerificationSync(id) || isVerificationReplace(id) || isVerificationToggle(id)',
  evaluated,
});
const FICHE_TOGGLE_WRITES = [
  ficheUpdate('isVerificationToggle(id)'),
  { match: 'audit', operation: 'create' },
];

// Une annulation avec le paiement s'arrête à la première branche ; les deux
// autres étapes en sortent sur lastAuditId, puis sur le statut, sans rien lire.
const receiptUpdate = (evaluated) => ({
  match: 'receipts',
  operation: 'update',
  allow:
    'isReceiptCascade(ws, id) || isReceiptCancel(ws, id) || isReceiptRenumber(ws, id)',
  evaluated,
});
const FICHE_SYNC = ficheUpdate('isVerificationSync(id)');
const CANCEL_WITH_RECEIPT_WRITES = [
  ...CANCEL_PAYMENT_WRITES,
  receiptUpdate('isReceiptCascade(ws, id)'),
  FICHE_SYNC,
];
const ENTRY_RECEIPT_WRITES = [
  { match: 'receipts', operation: 'create' },
  { match: 'verifications', operation: 'create' },
];
const RECEIPT_WRITES = [
  ...ENTRY_RECEIPT_WRITES, paymentUpdate('isReceiptLink(ws, id)'),
];
const REPLACE_RECEIPT_WRITES = [
  ...RECEIPT_WRITES, ficheUpdate('isVerificationReplace(id)'),
];
const receiptStepWrites = (evaluated) => [
  receiptUpdate(evaluated), FICHE_SYNC, { match: 'audit', operation: 'create' },
];

const DOCUMENT_CREATE_WRITES = [
  { match: 'documents', operation: 'create' },
  { match: 'verifications', operation: 'create' },
  { match: 'audit', operation: 'create' },
];
// Modification et annulation : les deux branches sont comptées ensemble.
const DOCUMENT_UPDATE_WRITES = [
  { match: 'documents', operation: 'update' },
  FICHE_SYNC,
  { match: 'audit', operation: 'create' },
];
const DOCUMENT_BATCHES = [
  ['dir', 'directeur', 'le Directeur'],
  ['fin', 'chargeFinances', 'le Chargé'],
].flatMap(([uid, role, who]) => [
  ['crée un document', createDocument, DOCUMENT_CREATE_WRITES, 8],
  ['modifie un document', editDocument, DOCUMENT_UPDATE_WRITES, 8],
  ['annule un document', cancelDocument, DOCUMENT_UPDATE_WRITES, 8],
  ['transforme un devis en facture', transformDocument,
    [...DOCUMENT_CREATE_WRITES, ...DOCUMENT_UPDATE_WRITES], 16],
  ['retire une fiche publique', withdrawFiche, FICHE_TOGGLE_WRITES, 6],
  ['rétablit une fiche publique', restoreFiche, FICHE_TOGGLE_WRITES, 6],
].map(([what, batch, writes, reads]) => ({
  name: `${who} ${what}, avec audit`, uid, batch: batch(uid, role), writes,
  reads,
})));

/**
 * Pires lots légitimes. `writes` : pour chaque écriture, la ligne `allow` dont
 * la condition est lue dans les règles.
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
    writes: [
      { match: 'operations', operation: 'update' },
      BALANCE_MOVE,
      { match: 'audit', operation: 'create' },
      { match: 'attachments', operation: 'update' },
    ],
  },
  {
    name: 'le Directeur modifie une opération et y joint une première photo',
    uid: 'dir',
    batch: (db) =>
      db
        .batch()
        .update(db.doc(`${BOOK}/operations/opBare`), {
          amountCents: 800, hasAttachment: true, updatedAt: 1700000000002,
          lastAuditId: 'aNew', rev: 2,
        })
        .update(db.doc(BOOK), {
          balanceUsdCents: FieldValue.increment(300), lastOpId: 'opBare',
        })
        .set(db.doc(AUDIT), directorAudit('operationEdited', 'opBare'))
        .set(db.doc(`${BOOK}/attachments/opBare`), photo()),
    writes: [
      { match: 'operations', operation: 'update' },
      BALANCE_MOVE,
      { match: 'audit', operation: 'create' },
      { match: 'attachments', operation: 'create' },
    ],
  },
  {
    name: 'le Directeur fixe le taux, avec audit',
    uid: 'dir',
    batch: setRate('dir', 'directeur'),
    writes: RATE_WRITES,
  },
  {
    name: 'le Chargé fixe le taux, avec audit',
    uid: 'fin',
    batch: setRate('fin', 'chargeFinances'),
    writes: RATE_WRITES,
  },
  {
    name: 'le Directeur crée un livre, avec audit',
    uid: 'dir',
    batch: traced(
      (batch, db) => batch.set(db.doc(`${WS}/books/bNew`), {
        name: 'Projet', type: 'caisseEspeces', color: 1, archived: false,
        openingUsdCents: 1000, openingCdfCents: 0, balanceUsdCents: 1000,
        balanceCdfCents: 0, createdAt: 1700000000000, lastAuditId: 'aNew',
      }),
      { ...directorAudit('bookCreated', 'bNew'), bookId: 'bNew' },
    ),
    writes: [
      { match: 'books', operation: 'create' },
      { match: 'audit', operation: 'create' },
    ],
  },
  {
    name: 'le Directeur change les livres d\'un membre, avec audit',
    uid: 'dir',
    batch: traced(
      (batch, db) => batch.update(db.doc(`${WS}/members/cai`), {
        bookIds: ['b1'],
      }),
      { ...directorAudit('bookAccessChanged', 'cai'), bookId: null },
    ),
    writes: [
      { match: 'members', operation: 'update' },
      { match: 'audit', operation: 'create' },
    ],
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
    name: 'le Caissier crée un change avec photo',
    uid: 'cai',
    batch: exchangeWithPhoto('cai'),
    writes: CREATE_WRITES,
  },
  {
    name: 'le Directeur crée un change avec photo',
    uid: 'dir',
    batch: exchangeWithPhoto('dir'),
    writes: CREATE_WRITES,
  },
  {
    name: 'le Directeur supprime un change, avec audit',
    uid: 'dir',
    batch: (db) =>
      db
        .batch()
        .update(db.doc(`${BOOK}/operations/opEx`), {
          status: 'deleted', updatedAt: 1700000000002, lastAuditId: 'aNew',
          rev: 2,
        })
        .update(db.doc(BOOK), {
          balanceUsdCents: FieldValue.increment(500),
          balanceCdfCents: FieldValue.increment(-1400000),
          lastOpId: 'opEx',
        })
        .set(db.doc(AUDIT), directorAudit('operationDeleted', 'opEx')),
    writes: [
      { match: 'operations', operation: 'update' },
      BALANCE_MOVE,
      { match: 'audit', operation: 'create' },
    ],
  },
  {
    name: 'le Directeur modifie un livre, avec audit',
    uid: 'dir',
    batch: (db) =>
      db
        .batch()
        .update(db.doc(BOOK), { name: 'Nouveau', lastAuditId: 'aNew' })
        .set(db.doc(AUDIT), directorAudit('bookUpdated', 'b1')),
    writes: [BOOK_EDIT, { match: 'audit', operation: 'create' }],
  },
  {
    name: 'le Caissier envoie un transfert',
    uid: 'cai',
    batch: sendTransfer('cai'),
    writes: SEND_WRITES,
  },
  {
    name: 'le Directeur envoie un transfert',
    uid: 'dir',
    batch: sendTransfer('dir'),
    writes: SEND_WRITES,
  },
  {
    name: 'le Caissier reçoit un transfert',
    uid: 'cai',
    batch: receiveTransfer('cai'),
    writes: RECEIVE_WRITES,
  },
  {
    name: 'le Directeur reçoit un transfert',
    uid: 'dir',
    batch: receiveTransfer('dir'),
    writes: RECEIVE_WRITES,
  },
  {
    name: 'le Chargé annule un transfert, avec audit',
    uid: 'fin',
    batch: cancelTransfer('fin', 'chargeFinances'),
    writes: CANCEL_WRITES,
  },
  {
    name: 'le Directeur annule un transfert, avec audit',
    uid: 'dir',
    batch: cancelTransfer('dir', 'directeur'),
    writes: CANCEL_WRITES,
  },
  {
    name: 'le Caissier soumet une clôture',
    uid: 'cai',
    batch: submitClosure('cai'),
    writes: SUBMIT_CLOSURE_WRITES,
  },
  {
    name: 'le Directeur soumet une clôture',
    uid: 'dir',
    batch: submitClosure('dir'),
    writes: SUBMIT_CLOSURE_WRITES,
  },
  {
    name: 'le Chargé valide une clôture, avec audit',
    uid: 'fin',
    batch: validateClosure('fin', 'chargeFinances'),
    writes: CLOSURE_STEP_WRITES,
  },
  {
    name: 'le Directeur valide une clôture, avec audit',
    uid: 'dir',
    batch: validateClosure('dir', 'directeur'),
    writes: CLOSURE_STEP_WRITES,
  },
  {
    name: 'le Chargé supprime une clôture, avec audit',
    uid: 'fin',
    batch: deleteClosure('fin', 'chargeFinances'),
    writes: CLOSURE_STEP_WRITES,
  },
  {
    name: 'le Directeur supprime une clôture, avec audit',
    uid: 'dir',
    batch: deleteClosure('dir', 'directeur'),
    writes: CLOSURE_STEP_WRITES,
  },
  ...DOCUMENT_BATCHES,
  // `reads` : compte exact prévu au plan.
  ...[['cai', 'le Caissier'], ['dir', 'le Directeur']].flatMap(([uid, who]) => [
    {
      name: `${who} encaisse`, uid, batch: collectPayment(uid),
      writes: COLLECT_WRITES, reads: 15,
    },
    {
      name: `${who} annule un paiement`, uid, batch: cancelPayment(uid),
      writes: CANCEL_PAYMENT_WRITES, reads: 15,
    },
    {
      name: `${who} annule un paiement et son reçu`, uid,
      batch: cancelWithReceipt(uid), writes: CANCEL_WITH_RECEIPT_WRITES,
      reads: 18,
    },
    {
      name: `${who} émet le reçu d'un paiement`, uid, batch: issueReceipt(uid),
      writes: RECEIPT_WRITES, reads: 8,
    },
    {
      name: `${who} émet un reçu qui en remplace un`, uid,
      batch: replaceReceipt(uid), writes: REPLACE_RECEIPT_WRITES, reads: 9,
    },
    {
      name: `${who} émet le reçu d'une entrée`, uid,
      batch: issueEntryReceipt(uid), writes: ENTRY_RECEIPT_WRITES, reads: 6,
    },
  ]),
  {
    name: 'le Chargé accepte un excédent',
    uid: 'fin',
    batch: acceptExcess('fin'),
    writes: [paymentUpdate('isExcessAccept(ws)')],
    reads: 2,
  },
  {
    name: 'le Directeur annule un reçu seul, avec audit',
    uid: 'dir',
    batch: cancelReceipt('dir', 'directeur'),
    writes: receiptStepWrites('isReceiptCancel(ws, id)'),
    reads: 8,
  },
  ...[['dir', 'directeur', 'le Directeur'], ['fin', 'chargeFinances', 'le Chargé']]
    .map(([uid, role, who]) => ({
      name: `${who} corrige le numéro d'un reçu, avec audit`,
      uid,
      batch: renumberReceipt(uid, role),
      writes: receiptStepWrites('isReceiptRenumber(ws, id)'),
      reads: 8,
    })),
  ...[['cai', 'le caissier'], ['dir', 'le Directeur']].map(([uid, who]) => ({
    name: `${who} rembourse une dette`, uid, batch: repayDebt(uid),
    writes: REPAY_DEBT_WRITES, reads: 15,
  })),
  ...[['fin', 'chargeFinances', 'le Chargé'], ['dir', 'directeur', 'le Directeur']]
    .flatMap(([uid, role, who]) => [
      {
        name: `${who} crée une dette`, uid, batch: createDebt(uid),
        writes: [{ match: 'debts', operation: 'create' }], reads: 3,
      },
      {
        name: `${who} corrige une dette, avec audit`, uid,
        batch: editDebt(uid, role), writes: DEBT_STEP_WRITES, reads: 6,
      },
      {
        name: `${who} annule une dette, avec audit`, uid,
        batch: cancelDebt(uid, role), writes: DEBT_STEP_WRITES, reads: 6,
      },
      {
        name: `${who} classe une dette`, uid, batch: closeDebt,
        writes: [debtUpdate('isDebtStatusMove(ws, b)')], reads: 2,
      },
      ...[
        ['fixe', 'create', createBudget(uid)],
        ['corrige', 'update', editBudget(uid)],
        ['supprime', 'delete', deleteBudget],
      ].map(([does, operation, batch]) => ({
        name: `${who} ${does} un budget`, uid, batch,
        writes: [{ match: 'budgets', operation }], reads: 3,
      })),
      {
        name: `${who} crée un objectif`, uid, batch: saveGoal('goalNew', uid),
        writes: [{ match: 'goals', operation: 'create' }], reads: 3,
      },
      {
        name: `${who} archive un objectif`, uid,
        batch: saveGoal('goal1', uid, { archived: true }),
        writes: [{ match: 'goals', operation: 'update' }], reads: 3,
      },
      {
        name: `${who} met de côté pour un objectif`, uid, batch: moveGoal(uid),
        writes: [{ match: 'goalMoves', operation: 'create' }], reads: 4,
      },
      ...[
        ['crée une récurrence', 'create', createRecurrence(uid)],
        ['passe une échéance', 'update', skipOccurrence(uid)],
        ['supprime une récurrence', 'delete', deleteRecurrence],
      ].map(([does, operation, batch]) => ({
        name: `${who} ${does}`, uid, batch,
        writes: [{ match: 'recurrences', operation }], reads: 3,
      })),
      {
        name: `${who} valide une échéance`, uid,
        batch: validateOccurrence(uid), writes: VALIDATE_WRITES, reads: 13,
      },
    ]),
  {
    name: 'le Directeur fixe les seuils de solde bas',
    uid: 'dir',
    batch: saveAlerts,
    writes: [{ match: 'alertSettings', operation: 'create' }],
    reads: 3,
  },
  {
    name: 'le Directeur corrige les coordonnées publiques',
    uid: 'dir',
    batch: correctPublicProfile,
    writes: [{ match: 'publicProfiles', operation: 'update' }],
    reads: 2,
  },
  {
    // Chaque ligne part ensuite comme une opération sans photo, seule dans son
    // envoi (CREATE_WRITES en compte davantage).
    name: 'le Directeur lance un import CashBook, au journal seul',
    uid: 'dir',
    batch: (db) =>
      db.batch().set(db.doc(AUDIT), directorAudit('operationsImported', 'b1')),
    writes: [{ match: 'audit', operation: 'create' }],
    reads: 2,
  },
  {
    // Une fiche par envoi, jamais plusieurs dans un lot.
    name: 'un membre envoie un rapport de plantage',
    uid: 'cai',
    batch: (db) => db.batch().set(db.doc(`${WS}/crashReports/cai_1`), crashReport()),
    writes: [{ match: 'crashReports', operation: 'create' }],
    reads: 1,
  },
  {
    name: 'un membre remplace un rapport de plantage',
    uid: 'cai',
    batch: (db) =>
      db.batch().set(db.doc(`${WS}/crashReports/cai_0`), crashReport({ count: 2 })),
    writes: [{ match: 'crashReports', operation: 'update' }],
    reads: 1,
  },
  {
    name: 'le Directeur supprime un rapport de plantage',
    uid: 'dir',
    batch: (db) => db.batch().delete(db.doc(`${WS}/crashReports/cai_0`)),
    writes: [{ match: 'crashReports', operation: 'delete' }],
    reads: 2,
  },
  {
    name: 'un membre part, avec ses dix rapports de plantage',
    uid: 'cai',
    batch: (db) => {
      const batch = db.batch().delete(db.doc(`${WS}/members/cai`));
      for (let i = 0; i < 10; i++) batch.delete(db.doc(`${WS}/crashReports/cai_${i}`));
      return batch;
    },
    writes: [
      { match: 'members', operation: 'delete' },
      ...Array(10).fill({
        match: 'crashReports',
        operation: 'delete',
        allow: 'isMyCrashReport(id) || isDirector(ws)',
        // Les siennes : la première moitié suffit, et ne lit rien.
        evaluated: 'isMyCrashReport(id)',
        free: true,
      }),
    ],
    reads: 2,
  },
];

// --- Tests ------------------------------------------------------------------

it('le marqueur de marge est présent une fois, dans canRecordIn', () => {
  assert.equal(REAL.split(MARKER).length, 2);
  const count = (source) =>
    reads(parseFunctions(source), 'canRecordIn(ws, b, at)').size;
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
        await db.doc(`${WS}/members/cai`).set(member('caissier', ['b1', 'b2']));
        await db.doc(`${WS}/members/fin`)
          .set(member('chargeFinances', ['b1']));
        for (const path of [BOOK, BOOK2]) {
          await db.doc(path).set({
            name: 'Caisse', type: 'caisseEspeces', color: 1, archived: false,
            openingUsdCents: 1000, openingCdfCents: 0,
            balanceUsdCents: 1000, balanceCdfCents: 0,
            createdAt: 1700000000000, lastAuditId: 'aOld', lastOpId: 'opOther',
          });
        }
        await db.doc(`${WS}/transfers/tSent`).set(transfer('cai'));
        await db.doc(`${BOOK}/closures/cSub`).set(closure('cai'));
        await db.doc(`${WS}/documents/dInv`)
          .set({ ...document('fin'), lastAuditId: 'aOld' });
        await db.doc(`${WS}/documents/dQuo`)
          .set({ ...quote('fin'), lastAuditId: 'aOld' });
        await db.doc(fichePath('dInv')).set(ficheOf(document('fin')));
        await db.doc(fichePath('dQuo')).set(
          ficheOf(quote('fin'), { withdrawn: true, withdrawAuditId: 'aOld' }),
        );
        await db.doc(`${WS}/payments/pOld`)
          .set(payment('fin', { opId: 'opPaid' }));
        for (const [pid, over] of [
          ['pRec', {}],
          ['pRe', { ...cancelStamp('dir'), lastAuditId: 'aOld', rev: 2 }],
        ]) {
          const paid = payment('fin', { opId: 'opPaid', receiptId: `${pid}-1` });
          const receipt = receiptOf(paid, pid, 'cai', over);
          await db.doc(`${WS}/payments/${pid}`).set(paid);
          await db.doc(`${WS}/receipts/${pid}-1`).set(receipt);
          await db.doc(fichePath(`${pid}-1`)).set(receiptFicheOf(receipt));
        }
        await db.doc(`${BOOK}/debts/debt1`).set(debt('fin'));
        await db.doc(HELD_BUDGET).set(budgetDoc('fin', { month: 11 }));
        await db.doc(`${BOOK}/goals/goal1`).set(goalDoc('fin'));
        await db.doc(REC1).set(recurrenceDoc('fin'));
        await db.doc(`${BOOK}/operations/op1`).set(operation('cai'));
        await db.doc(`${BOOK}/operations/opBare`)
          .set({ ...operation('cai'), hasAttachment: false });
        await db.doc(`${BOOK}/operations/opEx`).set(exchange('cai'));
        await db.doc(`${BOOK}/attachments/op1`).set(photo());
        await db.doc('publicProfiles/wsA').set(publicProfile());
        await db.doc(`${WS}/crashReports/cai_0`).set(crashReport());
      });
    });

    for (const { name, uid, batch } of BATCHES) {
      it(`émulateur : ${name}`, async () => {
        const db = testEnv.authenticatedContext(uid).firestore();
        await assertSucceeds(batch(db).commit());
      });
    }
  });
}

describe('Compte au pire des règles réelles', () => {
  for (const { name, writes, reads: expected } of BATCHES) {
    it(name, () => {
      const counts = countBatch(REAL, writes);
      const limit = PER_BATCH - MARGIN;
      const detail = `${counts.join(' + ')} = ${sum(counts)}`;
      assert.ok(sum(counts) <= limit, `plus de ${limit} lectures : ${detail}`);
      counts.forEach((count, i) => {
        // `free` : cette écriture ne lit vraiment rien.
        assert.ok(writes[i].free ? count === 0 : count > 0, detail);
        assert.ok(count <= PER_WRITE, detail);
      });
      if (expected !== undefined) assert.equal(sum(counts), expected, detail);
    });
  }

  it('première publication des coordonnées publiques', () => {
    const create = [{ match: 'publicProfiles', operation: 'create' }];
    assert.deepEqual(countBatch(REAL, create), [2]);
  });
});

// Chaque règle modifiée ci-dessous lit davantage : le compte doit monter du
// nombre exact, ou lever une erreur, jamais rester sous la limite.
describe('Le compte voit toute lecture ajoutée', () => {
  const EDIT = BATCHES[0].writes;
  const base = sum(countBatch(REAL, EDIT));
  const THREE =
    'exists(configPath()) && exists(wsPath(ws)) && exists(auditPath(ws, "z"))';

  function replaced(from, to) {
    assert.equal(REAL.split(from).length, 2, `texte introuvable : ${from}`);
    return REAL.replace(from, () => to);
  }
  /** Règles où canRecordIn appelle `extra(ws)`, avec `helpers` ajoutées. */
  const withExtra = (helpers) =>
    replaced(MARKER, '&& extra(ws)').replace(
      '    function canRecordIn(',
      () => `${helpers}\n    function canRecordIn(`,
    );

  // canRecordIn sert deux fois dans ce lot : livre et photo.
  const COUNTED = {
    'fonction sur une ligne': [
      withExtra(`    function extra(ws) { return ${THREE}; }`), 6,
    ],
    'accolade à la ligne': [
      withExtra(`    function extra(ws)\n    {\n      return ${THREE};\n    }`), 6,
    ],
    'accolade sans espace': [
      withExtra(`    function extra(ws){\n      return ${THREE};\n    }`), 6,
    ],
    'accolade fermante d\'une table seule sur sa ligne': [
      withExtra(
        `    function extra(ws) {\n      let m = {\n        'a': 1\n      };\n` +
          `      return ${THREE};\n    }`,
      ),
      6,
    ],
    'espace avant la parenthèse': [
      replaced(MARKER, '&& exists (configPath()) && exists (wsPath(ws))'), 4,
    ],
    'même nom de let dans deux fonctions': [
      withExtra(
        '    function g1(ws) { let d = request.resource.data; ' +
          'return exists(auditPath(ws, d.x)); }\n' +
          '    function g2(ws) { let d = resource.data; ' +
          'return exists(auditPath(ws, d.x)); }\n' +
          '    function extra(ws) { return g1(ws) && g2(ws); }',
      ),
      4,
    ],
    'ponctuation dans une chaîne ou un commentaire': [
      withExtra(
        `    function extra(ws) { // }\n      return ws != '}); // ?' && ${THREE};\n    }`,
      ),
      6,
    ],
  };
  for (const [name, [source, added]] of Object.entries(COUNTED)) {
    it(name, () => {
      const total = sum(countBatch(source, EDIT));
      assert.equal(total, base + added);
      assert.ok(total > PER_BATCH - MARGIN);
    });
  }

  it('appel d\'une fonction absente : erreur', () => {
    assert.throws(
      () => countBatch(replaced(MARKER, '&& extra(ws)'), EDIT),
      /Appel inconnu dans les règles : extra/,
    );
  });

  it('lectures ajoutées à une ligne allow', () => {
    for (const allow of [
      'allow update: if isOperationEdit(ws, b, op)',
      'allow create: if isAuditCreate(ws)',
      'allow update: if isFinanceManager(ws) && isPhotoWrite(ws, b, op)',
    ]) {
      const source = replaced(allow, `${allow} && ${THREE}`);
      assert.equal(sum(countBatch(source, EDIT)), base + 3, allow);
      assert.ok(base + 3 > PER_BATCH - MARGIN);
    }
  });

  const EDIT_ALLOW = 'allow update: if isOperationEdit(ws, b, op)';
  const withEdit = (added) => replaced(EDIT_ALLOW, `${EDIT_ALLOW} && ${added}`);

  it('lectures écrites firestore.get, exists, getAfter, existsAfter', () => {
    const two =
      'firestore.get(auditPath(ws, "q")) != null && ' +
      'firestore.exists(auditPath(ws, "r"))';
    assert.equal(sum(countBatch(withEdit(two), EDIT)), base + 2);
    const four =
      `${two} && firestore . getAfter (auditPath(ws, "s")) != null && ` +
      'firestore\n.existsAfter(auditPath(ws, "t"))';
    const total = sum(countBatch(withEdit(four), EDIT));
    assert.equal(total, base + 4);
    assert.ok(total > PER_BATCH - MARGIN);
    // Dans une fonction aussi ; même lecture que la forme sans point.
    const extra = 'return exists(auditPath(ws, "q"))';
    assert.equal(
      sum(countBatch(withExtra(
        `    function extra(ws) { ${extra} && firestore.${extra.slice(7)}; }`,
      ), EDIT)),
      base + 2,
    );
    assert.throws(
      () => countBatch(withEdit('firestore.autre(auditPath(ws, "q"))'), EDIT),
      /Emploi inconnu/,
    );
  });

  it('les appels pointés sur une table ne comptent pas', () => {
    const source = withEdit(
      "request.resource.data.get('note', '') is string && " +
        "resource.data\n.get('note', '') is string && " +
        "request.resource.data.keys().hasAll(['note'])",
    );
    assert.equal(sum(countBatch(source, EDIT)), base);
  });

  it('ligne allow des livres changée, bloc ou joker ajouté : erreur', () => {
    const allow = 'allow update: if isBalanceMove(ws, b) || isBookEdit(ws, b)';
    assert.throws(
      () => countBatch(replaced(allow, `${allow} && ${THREE}`), EDIT),
      /revoir BATCHES/,
    );
    const end = '    match /config/app {';
    assert.throws(
      () =>
        countBatch(
          replaced(end, `    match /x/{y}/operations/{op} { allow update: if ${THREE}; }\n${end}`),
          EDIT,
        ),
      /2 blocs match pour operations/,
    );
    assert.throws(
      () =>
        countBatch(
          replaced(end, `    match /{all=**} { allow write: if ${THREE}; }\n${end}`),
          EDIT,
        ),
      /joker/,
    );
  });
});
