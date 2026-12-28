// Tests de la page publique de vérification (web/verification.html et .js).
//
// Les premiers groupes n'ont besoin de rien : réponses REST enregistrées
// (verification_responses.json), DOM minimal ci-dessous, aucun réseau :
//   node --test verification_page.test.js
// Le dernier lit de vraies fiches à l'émulateur, avec les règles ; il est
// sauté si l'émulateur n'est pas lancé.

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it, before, after } = require('node:test');

const ROOT = path.join(__dirname, '..', '..');
const SCRIPT = path.join(ROOT, 'web', 'verification.js');
const html = readFileSync(path.join(ROOT, 'web', 'verification.html'), 'utf8');
const source = readFileSync(SCRIPT, 'utf8');
const {
  BASE, idFromPath, recordUrl, profileUrl, decode, viewOf, contactsOf, start,
} = require(SCRIPT);
const responses = require('./verification_responses.json');

const HOUR = 3600000;
const now = Date.parse('2026-12-24T10:00:00Z');
const at = (s) => Date.parse(s);
const NB = '\u202f'; // séparateur des milliers, comme dans l'application

const facture = decode(responses.invoice);
const profil = decode(responses.profile);
const fiche = (over = {}) => ({ ...facture, ...over });
const recu = (over = {}) => fiche({
  kind: 'receipt', number: '0151/DR/RTC-MALI/2026', lines: [], discountCents: 0,
  deposit: '', warranty: '', docNumber: '145/DR-RTCMALI/2026', ...over,
});

const ATTACKS = [
  '<img src=x onerror=alert(1)>', '"><script>alert(1)</script>',
  'javascript:alert(1)', 'data:text/html,<script>alert(1)</script>',
  '\' onmouseover=\'alert(1)', '&lt;b&gt;',
];

// --- Page simulée -----------------------------------------------------------

/** Juste ce que la page emploie ; toute écriture en HTML lève une erreur. */
class El {
  constructor(tag) {
    Object.assign(this, {
      tag, children: [], own: '', attributes: {}, className: '', hidden: false, on: {},
    });
  }

  get textContent() {
    return this.own + this.children.map((c) => c.textContent).join('');
  }

  set textContent(text) {
    this.children = [];
    this.own = String(text);
  }

  append(...nodes) {
    for (const n of nodes) {
      assert.ok(n instanceof El);
      this.children.push(n);
    }
  }

  setAttribute(name, v) {
    this.attributes[name] = String(v);
  }

  addEventListener(name, f) {
    this.on[name] = f;
  }

  all() {
    return [this, ...this.children.flatMap((c) => c.all())];
  }
}
for (const name of ['innerHTML', 'outerHTML', 'insertAdjacentHTML', 'href', 'onclick']) {
  Object.defineProperty(El.prototype, name, {
    get() { throw new Error(name); },
    set() { throw new Error(name); },
  });
}

/** Valeur simple -> valeur REST. */
function encode(v) {
  if (v === null) return { nullValue: null };
  if (typeof v === 'string') return { stringValue: v };
  if (typeof v === 'boolean') return { booleanValue: v };
  if (typeof v === 'number') return { integerValue: String(v) };
  if (Array.isArray(v)) {
    return { arrayValue: v.length ? { values: v.map(encode) } : {} };
  }
  return { mapValue: { fields: encodeFields(v) } };
}
const encodeFields = (o) =>
  Object.fromEntries(Object.entries(o).map(([k, v]) => [k, encode(v)]));
const rest = (template, data) => ({ ...template, fields: encodeFields(data) });

const memory = () => {
  const map = new Map();
  return {
    map,
    getItem: (k) => map.get(k) ?? null,
    setItem: (k, v) => void map.set(k, v),
  };
};

/**
 * Page ouverte : `record` et `profile` sont [état HTTP, corps] ou une fonction
 * qui échoue. Un corps en texte n'est pas du JSON.
 */
async function open({
  record = [200, responses.invoice], profile = [200, responses.profile],
  storage = memory(), time = now, pathname = '/v/inv1',
  seen = () => {},
} = {}) {
  const ids = [...html.matchAll(/<(\w+)[^>]* id="([^"]+)"([^>]*)>/g)];
  const elements = Object.fromEntries(ids.map(([tag, name, id]) => {
    const e = new El(name);
    e.hidden = / hidden/.test(tag);
    return [id, e];
  }));
  const reads = [];
  const page = {
    elements, reads, storage, record, profile, time,
    text: (id) => elements[id].textContent,
    shown: () => Object.values(elements).filter((e) => !e.hidden)
      .map((e) => e.textContent).join('\n'),
    links: () => Object.values(elements).flatMap((e) => e.all())
      .filter((e) => 'href' in e.attributes).map((e) => e.attributes.href),
    env: {
      document: {
        getElementById: (id) => elements[id],
        createElement: (tag) => new El(tag),
      },
      pathname,
      now: () => page.time,
      storage: () => {
        if (storage === null) throw new Error('SecurityError');
        return storage;
      },
      fetch: async (url, options) => {
        reads.push(url);
        assert.equal(options.credentials, 'omit');
        assert.equal(options.referrerPolicy, 'no-referrer');
        const answer = url.includes('/verifications/') ? page.record : page.profile;
        if (typeof answer === 'function') return answer(options);
        const [status, body] = answer;
        const text = typeof body === 'string' ? body : JSON.stringify(body);
        return { status, json: async () => JSON.parse(text) };
      },
    },
  };
  const started = start(page.env);
  seen(page);
  await started;
  return page;
}
const withRecord = (data) => ({ record: [200, rest(responses.invoice, data)] });
const withProfile = (data) => ({ profile: [200, rest(responses.profile, data)] });

const IMPOSSIBLE = 'Vérification impossible pour l\'instant';
const labels = (p, id) => p.elements[id].children
  .filter((e) => e.tag === 'dt').map((e) => e.textContent);

// --- Adresses et lecture ----------------------------------------------------

describe('Adresses et décodage', () => {
  it('identifiant tiré de l\'adresse', () => {
    assert.equal(idFromPath('/v/AbC123_-x-1'), 'AbC123_-x-1');
    for (const p of ['/v/', '/v/a/b', '/v/a%2Fb', '/v/' + 'a'.repeat(129),
      '/v/<b>', '/v/..', '/v/a\n', '/verification.html', '/x/v/a']) {
      assert.equal(idFromPath(p), null, p);
    }
  });

  it('adresses lues', () => {
    assert.equal(recordUrl('a-1'), 'https://firestore.googleapis.com/v1/projects/'
      + 'livredecaissertcmali/databases/(default)/documents/verifications/a-1');
    assert.equal(profileUrl('wsA'), `${BASE}publicProfiles/wsA`);
  });

  it('valeurs REST', () => {
    const one = (v) => decode({ fields: { x: v } }).x;
    assert.equal(one({ integerValue: '-12' }), -12);
    assert.equal(one({ nullValue: null }), null);
    assert.deepEqual(one({ arrayValue: {} }), []);
    // Un nombre à virgule, trop grand, ou un type inattendu n'est pas lu.
    for (const v of [{ doubleValue: 5 }, { integerValue: '9007199254740993' },
      { integerValue: '1e3' }, { integerValue: '' }, { timestampValue: 'x' },
      { arrayValue: null }, { arrayValue: { values: 'x' } }, {}, null, 'x']) {
      assert.equal(one(v), undefined, JSON.stringify(v));
    }
    for (const d of [undefined, null, 'x', [], {}, { fields: null }]) {
      assert.deepEqual(decode(d), {});
    }
  });
});

// --- Verdict ----------------------------------------------------------------

describe('Verdict', () => {
  const state = (record, time = now) => viewOf(200, record, time).state;

  it('valide, avec la note d\'une modification', () => {
    const view = viewOf(200, facture, now);
    assert.deepEqual([view.state, view.tone, view.pill, view.note],
      ['valid', 'ok', '✓ Document authentique et valide', '']);
    assert.equal(viewOf(200, fiche({ rev: 2 }), now).note,
      'Ce document a été modifié depuis sa création : en cas de différence avec '
      + 'votre papier, demandez la dernière version.');
  });

  it('offre expirée à la fin du jour, à Kindu', () => {
    for (const kind of ['quote', 'proforma']) {
      const devis = fiche({ kind, validUntilMs: Date.UTC(2026, 11, 31) });
      assert.equal(state(devis, at('2026-12-31T21:59:59Z')), 'valid');
      const late = viewOf(200, devis, at('2026-12-31T22:00:00Z'));
      assert.deepEqual([late.state, late.tone, late.pill],
        ['expired', 'ko', 'Offre expirée']);
      assert.equal(state({ ...devis, status: 'cancelled' }, at('2027-02-01T00:00:00Z')),
        'cancelled');
    }
  });

  it('l\'heure du téléphone est dite là où elle décide, et seulement là', () => {
    const CLOCK = 'Validité vérifiée selon l\'heure de votre téléphone.';
    const note = (over) => viewOf(200, fiche(over), now).note;
    const devis = { kind: 'quote', validUntilMs: Date.UTC(2026, 11, 31) };
    const past = { ...devis, validUntilMs: Date.UTC(2026, 11, 1) };
    assert.equal(note(past),
      `Document authentique, mais l'offre n'est plus valable. ${CLOCK}`);
    assert.equal(note(devis), CLOCK);
    assert.match(note({ ...devis, rev: 2 }), /dernière version\. Validité vérifiée/);
    for (const over of [{}, { ...devis, validUntilMs: null },
      { ...past, status: 'cancelled' }, { validUntilMs: past.validUntilMs }]) {
      assert.doesNotMatch(note(over), /téléphone/);
    }
  });

  it('annulé, accordé au type', () => {
    for (const [kind, pill] of [['invoice', '✕ Facture annulée'],
      ['proforma', '✕ Facture pro forma annulée'], ['quote', '✕ Devis annulé'],
      ['receipt', '✕ Reçu annulé']]) {
      const view = viewOf(200, fiche({ kind, status: 'cancelled' }), now);
      assert.deepEqual([view.state, view.tone, view.pill, view.note],
        ['cancelled', 'ko', pill, 'Ce document n\'est plus valable.']);
    }
  });

  it('reçu remplacé, sans dire par lequel', () => {
    const view = viewOf(200, recu({ status: 'replaced', replacedBy: 'p1-2' }), now);
    assert.deepEqual([view.state, view.tone, view.pill],
      ['replaced', 'ko', '✕ Reçu remplacé']);
    assert.ok(!JSON.stringify(view).includes('p1-2'));
    assert.equal(state(fiche({ status: 'replaced' })), 'unavailable');
  });

  it('retiré, introuvable', () => {
    assert.equal(viewOf(403, undefined, now).state, 'withdrawn');
    assert.equal(viewOf(404, undefined, now).state, 'missing');
    const hidden = viewOf(200, fiche({ withdrawn: true }), now);
    assert.equal(hidden.state, 'withdrawn');
    assert.deepEqual(hidden.rows, []);
  });

  it('état HTTP inattendu : impossible, même avec une fiche', () => {
    for (const s of [0, 201, 204, 302, 400, 401, 429, 500, 503, undefined]) {
      assert.equal(viewOf(s, facture, now).state, 'unavailable', String(s));
    }
    assert.equal(state(facture, NaN), 'unavailable');
  });

  it('fiche vide, état ou type inconnu : jamais « valide » par défaut', () => {
    for (const r of [undefined, null, {}, [], 'x']) {
      assert.equal(state(r), 'unavailable');
    }
    for (const key of ['status', 'kind', 'currency']) {
      for (const wrong of ['autre', 'constructor', '__proto__', 'toString',
        'Valid', '', null, ['valid']]) {
        assert.equal(state(fiche({ [key]: wrong })), 'unavailable', `${key} ${wrong}`);
      }
    }
  });

  it('chaque clé absente ou d\'un autre type : impossible', () => {
    assert.equal(Object.keys(facture).length, 22);
    for (const key of Object.keys(facture)) {
      for (const wrong of [undefined, 1.5, -1.5, { a: 1 }, [1]]) {
        assert.equal(state(fiche({ [key]: wrong })), 'unavailable', `${key} ${wrong}`);
      }
    }
    for (const over of [{ rev: 0 }, { amountCents: -1 }, { discountCents: -1 },
      { dateMs: 9e15 }, { number: ' ' }, { ws: 'a/b' }]) {
      assert.equal(state(fiche(over)), 'unavailable', JSON.stringify(over));
    }
  });

  it('une ligne mal formée : impossible, dans une rubrique aussi', () => {
    const line = facture.lines[0];
    for (const bad of [null, 'x', {}, { ...line, qtyHundredths: undefined },
      { ...line, unitPriceCents: '300' }, { ...line, designation: null },
      { ...line, unit: 1 }, { ...line, qtyHundredths: -1 }]) {
      assert.equal(state(fiche({ lines: [line, bad] })), 'unavailable');
      assert.equal(state(fiche({ sections: [{ name: 'A', items: [bad] }] })),
        'unavailable');
    }
    assert.equal(state(fiche({ sections: [{ items: [] }] })), 'unavailable');
  });
});

// --- Contenu ----------------------------------------------------------------

describe('Contenu', () => {
  it('lignes : quantité, unité, arrondi à la moitié supérieure', () => {
    const { lines } = viewOf(200, facture, now);
    assert.deepEqual(lines[0], ['Diffusion du segment radio', '60', '3,00 $', '180,00 $']);
    assert.deepEqual(lines[1], ['Studio', '2,5 h', '3,33 $', '8,33 $']);
    assert.deepEqual(lines[2], ['Remise', '-5,00 $']);
    assert.equal(lines.length, 3);
  });

  it('quantité et prix au maximum : total exact', () => {
    const { lines } = viewOf(200, fiche({
      currency: 'CDF', discountCents: 0,
      lines: [{ designation: 'X', unit: '', qtyHundredths: 9999999999, unitPriceCents: 99999999999 }],
    }), now);
    // 9999999999 × 99999999999 / 100, arrondi : 9999999998900000000,00 centimes
    assert.deepEqual(lines[0], ['X', '99999999,99',
      ['999', '999', '999,99 FC'].join(NB),
      ['99', '999', '999', '989', '000', '000 FC'].join(NB)]);
  });

  it('francs congolais : décimales seulement si besoin', () => {
    const amount = (amountCents) => viewOf(200, fiche({ currency: 'CDF', amountCents }), now)
      .rows.find(([l]) => l === 'Montant')[1];
    assert.equal(amount(280000000), `2${NB}800${NB}000 FC`);
    assert.equal(amount(280000050), `2${NB}800${NB}000,50 FC`);
  });

  it('rubriques d\'un devis en sous-titres', () => {
    const items = [facture.lines[0]];
    const { lines } = viewOf(200, fiche({
      kind: 'quote', lines: [], discountCents: 0,
      sections: [{ name: 'Studio', items }, { name: ' ', items }],
    }), now);
    assert.deepEqual(lines.map((l) => l[0]),
      ['A. Studio', 'Diffusion du segment radio', 'Diffusion du segment radio']);
  });

  it('reçu : payeur, motif, facture liée ; ni détail ni conditions', () => {
    const view = viewOf(200, recu({
      lines: facture.lines, discountCents: 5, deposit: 'x',
    }), now);
    assert.deepEqual(view.rows.map(([l]) => l), ['Type', 'Numéro', 'Reçu de',
      'Pour', 'Facture liée', 'Date', 'Montant', 'Émis par', 'Signataire à l\'émission']);
    assert.deepEqual([view.lines, view.conditions], [[], []]);
    assert.ok(!viewOf(200, recu({ docNumber: null }), now).rows
      .some(([l]) => l === 'Facture liée'));
  });

  it('la date ne dépend pas du fuseau du visiteur', () => {
    const code = `const p = require(${JSON.stringify(SCRIPT)});
      const r = require(${JSON.stringify(path.join(__dirname, 'verification_responses.json'))});
      const v = p.viewOf(200, p.decode(r.invoice), ${now});
      process.stdout.write(v.rows.find(([l]) => l === 'Date')[1]);`;
    for (const TZ of ['America/New_York', 'Asia/Tokyo', 'Africa/Lubumbashi']) {
      const env = { ...process.env, TZ };
      assert.equal(execFileSync(process.execPath, ['-e', code], { env }).toString(),
        '04/12/2026', TZ);
    }
  });
});

describe('Contacts', () => {
  it('liens d\'un profil bien formé', () => {
    const c = contactsOf(profil);
    assert.equal(c.call, 'tel:+243812345678');
    assert.equal(c.whatsapp, 'https://wa.me/243812345678');
    assert.equal(c.email, 'mailto:contact@radio.cd');
    assert.deepEqual(c.rows.map(([l]) => l),
      ['Téléphone', 'E-mail', 'Adresse', 'RCCM', 'Id. Nat.']);
  });

  it('un numéro vide n\'a pas de lien', () => {
    const c = contactsOf({ phone: '', whatsapp: '243812345678' });
    assert.equal(c.call, null);
    assert.equal(c.whatsapp, 'https://wa.me/243812345678');
    assert.deepEqual(c.rows, []);
  });

  it('un format inattendu ne donne aucun lien', () => {
    const BAD = [...ATTACKS, null, 243812345678, ['+243812345678'],
      '+243 812 345 678', '+0812345678', '08123456789', '+1234567', '1234567',
      `+${'1'.repeat(16)}`, '1'.repeat(16), '+243812345678\n', '243812345678\n',
      '+243812345678;ext=1', '243812345678?text=x', '+243812345678\njavascript:x'];
    for (const v of BAD) {
      const c = contactsOf({ phone: v, whatsapp: v, email: v });
      assert.deepEqual([c.call, c.whatsapp, c.email], [null, null, null], String(v));
    }
    assert.equal(contactsOf({ phone: '243812345678' }).call, null);
    assert.equal(contactsOf({ whatsapp: '+243812345678' }).whatsapp, null);
  });

  it('une adresse e-mail n\'ajoute ni destinataire ni en-tête', () => {
    const email = (v) => contactsOf({ email: v }).email;
    for (const v of ['a@b.cd?bcc=x%40y.z', 'a@b.cd,x@y.z', 'a@b.cd&cc=x', 'a@b',
      'a b@c.d', 'a@b.cd\nbcc:x@y.z', 'a@@b.cd', '@b.cd']) {
      assert.equal(email(v), null, v);
    }
    assert.equal(email('a+b%c@d-e.cd'), 'mailto:a%2Bb%25c@d-e.cd');
  });
});

// --- Page entière -----------------------------------------------------------

describe('Page', () => {
  it('sans son script, elle dit « impossible » et propose de recharger', () => {
    const { pill, tone, note } = viewOf(0, undefined, now);
    assert.ok(html.includes(`<h1 id="pill" class="${tone}">${pill}</h1>`));
    assert.ok(html.includes(`<p id="note">${note}</p>`));
    assert.match(html, /<a id="reload" class="b" href="">Réessayer<\/a>/);
    assert.doesNotMatch(html, /en cours/);
    // Rien d'autre n'est montré : ni bouton sans effet, ni bloc vide.
    assert.match(html, /<button id="retry"[^>]* hidden>/);
    for (const [tag] of html.matchAll(/<details[^>]*>/g)) assert.match(tag, / hidden>/);
  });

  it('dès son départ, le script remplace cet état par « en cours »', async () => {
    let answer;
    const opened = new Promise((resolve) => {
      open({ record: () => new Promise((r) => { answer = r; }), seen: resolve });
    });
    const page = await opened;
    assert.equal(page.text('pill'), 'Vérification en cours…');
    assert.equal(page.elements.pill.className, 'at');
    assert.ok(page.elements.reload.hidden && page.elements.note.hidden);
    answer({ status: 500, json: async () => ({}) });
  });

  it('les titres de colonnes le sont pour les lecteurs d\'écran', () => {
    assert.equal(html.match(/<th scope="col">/g).length, 4);
    assert.doesNotMatch(html, /<th>/);
  });

  it('facture valide', async () => {
    const p = await open();
    assert.equal(p.text('pill'), '✓ Document authentique et valide');
    assert.equal(p.elements.pill.className, 'ok');
    // Exactement les libellés prévus.
    assert.deepEqual(labels(p, 'infos'), ['Type', 'Numéro', 'Client', 'Objet',
      'Date', 'Montant', 'Émis par', 'Signataire à l\'émission']);
    assert.deepEqual(labels(p, 'conditions'), ['Acompte', 'Garantie']);
    assert.deepEqual(labels(p, 'contacts'),
      ['Téléphone', 'E-mail', 'Adresse', 'RCCM', 'Id. Nat.']);
    assert.ok(p.text('infos').includes('Émis parRadio Maniema Libertés ASBL'));
    assert.deepEqual(p.links().sort(), ['https://wa.me/243812345678',
      'mailto:contact@radio.cd', 'tel:+243812345678']);
    assert.match(p.text('when'), /^Vérification effectuée le .*2026.*document original\.$/);
    assert.ok(p.elements.retry.hidden && p.elements.note.hidden);
  });

  it('une clé inconnue n\'apparaît nulle part, d\'un type inconnu non plus', async () => {
    const record = rest(responses.invoice, fiche({ notes: 'SECRET', dueMs: 1 }));
    record.fields.geo = { geoPointValue: 'SECRET' };
    const p = await open({
      record: [200, record], ...withProfile({ ...profil, note: 'SECRET' }),
    });
    assert.equal(p.elements.pill.className, 'ok');
    assert.ok(!p.shown().includes('SECRET'));
    assert.ok(!p.storage.map.values().next().value.includes('SECRET'));
  });

  it('blocs vides absents, boutons grisés sans lien', async () => {
    const empty = { phone: '', whatsapp: '', email: '', address: '', rccm: '', idNat: '' };
    const p = await open({ ...withRecord(recu()), ...withProfile({ ...profil, ...empty }) });
    assert.ok(p.elements.detail.hidden && p.elements.terms.hidden);
    assert.deepEqual(p.elements.buttons.children.map((b) => [b.tag, b.textContent]),
      [['div', 'Appeler (non renseigné)'], ['div', 'WhatsApp (non renseigné)']]);
    assert.deepEqual(p.links(), []);
    assert.match(p.text('about'), /le statut du reçu, son numéro, le payeur/);
  });

  const OTHER = [
    ['retirée', [403, responses.refused[0]], 'Vérification non disponible'],
    ['retirée, serveur réel', [403, responses.refused[1]], 'Vérification non disponible'],
    ['absente', [404, responses.absent[0]], 'Document introuvable'],
    ['absente, serveur réel', [404, responses.absent[1]], 'Document introuvable'],
  ];
  const denied = responses.refused[1].error;
  const UNCLEAR = [
    ['réseau coupé', () => Promise.reject(new TypeError('Failed to fetch'))],
    ['portail Wi-Fi', [200, '<html>Connexion</html>']],
    ['404 d\'un portail', [404, '<html>404</html>']],
    ['404 sans code Firestore', [404, { error: { code: 404 } }]],
    ['base absente', [404, { error: { status: 'NOT_FOUND',
      message: 'The database (default) does not exist for project x' } }]],
    ['403 d\'un portail', [403, {}]],
    ['clé d\'accès exigée', [403, { error: { ...denied,
      message: 'The request is missing a valid API key.' } }]],
    ['403 formulé autrement', [403, { error: { ...denied,
      message: 'Permission denied on resource project livredecaissertcmali.' } }]],
    ['403 sans message', [403, { error: { code: 403, status: 'PERMISSION_DENIED' } }]],
    ['service fermé', [403, { error: { ...denied, details: [{ reason: 'SERVICE_DISABLED' }] } }]],
    ['quota épuisé', [429, { error: { code: 429, status: 'RESOURCE_EXHAUSTED' } }]],
    ['panne', [500, {}]],
    ['corps vide', [200, '']], ['null', [200, 'null']], ['liste', [200, '[]']],
    ['fiche sans champs', [200, { name: responses.invoice.name }]],
    ['autre fiche', [200, { ...responses.invoice,
      name: responses.invoice.name.replace('inv1', 'inv2') }]],
    ['sans nom', [200, { fields: responses.invoice.fields }]],
    ['champs en texte', [200, { ...responses.invoice, fields: 'valid' }]],
    ['montant à virgule', [200, { ...responses.invoice, fields: {
      ...responses.invoice.fields, amountCents: { doubleValue: 18333 } } }]],
    ['état inconnu', withRecord(fiche({ status: 'autre' })).record],
  ];
  for (const [name, record, pill] of [
    ...OTHER, ...UNCLEAR.map((c) => [...c, IMPOSSIBLE]),
  ]) {
    it(`${name} : « ${pill} », une seule lecture, rien d'autre`, async () => {
      const p = await open({ record });
      assert.equal(p.text('pill'), pill);
      assert.equal(p.elements.pill.className, 'wa');
      assert.equal(p.reads.length, 1);
      for (const id of ['infos', 'lines', 'conditions', 'contacts', 'buttons']) {
        assert.equal(p.text(id), '', id);
      }
      assert.ok(p.elements.detail.hidden && p.elements.reach.hidden);
      assert.equal(p.elements.retry.hidden, pill !== IMPOSSIBLE);
      assert.equal(p.elements.when.hidden, pill === IMPOSSIBLE);
      assert.ok(!/valide/.test(p.text('pill') + p.text('note')));
    });
  }

  it('sans réponse, la lecture s\'arrête', async (t) => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const opening = open({
      record: ({ signal }) => new Promise((_, reject) => {
        signal.addEventListener('abort', () => reject(new Error('abort')));
      }),
    });
    t.mock.timers.tick(20000);
    assert.equal((await opening).text('pill'), IMPOSSIBLE);
  });

  it('adresse sans identifiant : aucune lecture', async () => {
    const p = await open({ pathname: '/v/a%2Fb' });
    assert.equal(p.text('pill'), IMPOSSIBLE);
    assert.deepEqual(p.reads, []);
  });

  it('« Réessayer » relit la fiche', async () => {
    const p = await open({ record: [500, {}] });
    p.record = [200, responses.invoice];
    await p.elements.retry.on.click();
    assert.equal(p.text('pill'), '✓ Document authentique et valide');
    assert.ok(p.elements.retry.hidden);
    assert.equal(p.reads.length, 3);
  });

  it('contacts en échec : verdict gardé, et dit', async () => {
    const BAD = [() => Promise.reject(new Error('x')), [404, responses.absent[1]],
      [500, {}], [200, '<html>'], [200, { ...responses.profile, fields: {} }],
      withProfile({ ...profil, phone: 5 }).profile];
    for (const profile of BAD) {
      const p = await open({ profile });
      assert.equal(p.elements.pill.className, 'ok');
      assert.ok(!p.elements.reach.hidden && !p.elements.nocontact.hidden);
      assert.equal(p.text('buttons'), '');
      assert.equal(p.storage.map.size, 0);
    }
    assert.ok(html.includes('Contacts indisponibles pour l\'instant'));
  });
});

describe('Lectures : contacts gardés 6 h (R64)', () => {
  it('deux lectures la première fois, une ensuite', async () => {
    const { storage, reads, time } = await open();
    assert.deepEqual(reads, [recordUrl('inv1'), profileUrl('wsA')]);
    const later = (ms) => open({ storage, time: time + ms });
    const warm = await later(6 * HOUR - 1);
    assert.deepEqual(warm.reads, [recordUrl('inv1')]);
    assert.equal(warm.links().length, 3);
    // Périmés, ou horloge reculée : relus.
    assert.equal((await later(6 * HOUR)).reads.length, 2);
    assert.equal((await open({ storage, time: time - 1 })).reads.length, 2);
  });

  it('gardés par espace', async () => {
    const { storage } = await open();
    assert.equal((await open({ storage, ...withRecord(fiche({ ws: 'wsB' })) })).reads.length, 2);
  });

  it('stockage fermé ou plein : lecture en direct, sans erreur', async () => {
    const full = { ...memory(), setItem() { throw new Error('QuotaExceededError'); } };
    for (const storage of [null, full]) {
      const p = await open({ storage });
      assert.equal(p.reads.length, 2);
      assert.equal(p.links().length, 3);
    }
  });

  it('contenu gardé illisible : relu', async () => {
    for (const kept of ['', '{', 'null', '[]', '{}', `{"at":${now}}`,
      `{"at":${now},"profile":{"phone":"+243812345678"}}`,
      JSON.stringify({ at: 'x', profile: profil })]) {
      const storage = memory();
      storage.getItem = () => kept;
      assert.equal((await open({ storage })).reads.length, 2, kept);
    }
  });
});

describe('Injection', () => {
  const TEXTS = ['number', 'client', 'subject', 'deposit', 'delay', 'warranty', 'signer'];
  const allowed = /^(tel:\+[0-9]+|https:\/\/wa\.me\/[0-9]+|mailto:[A-Za-z0-9._%-]+@[A-Za-z0-9.-]+)$/;
  /** Aucun élément ni attribut autre que ceux que la page crée. */
  function check(p) {
    for (const e of Object.values(p.elements).flatMap((x) => x.all())) {
      for (const [name, v] of Object.entries(e.attributes)) {
        assert.ok(['href', 'rel', 'data-l', 'colspan'].includes(name), name);
        if (name === 'href') assert.match(v, allowed);
      }
    }
  }

  for (const attack of ATTACKS) {
    it(`montré tel quel dans chaque champ : ${attack}`, async () => {
      const line = { ...facture.lines[0], designation: attack, unit: attack };
      const over = Object.fromEntries(TEXTS.map((k) => [k, attack]));
      const all = Object.fromEntries(Object.keys(profil).map((k) => [k, attack]));
      const p = await open({
        ...withRecord(fiche({
          ...over, lines: [line], sections: [{ name: attack, items: [line] }],
        })),
        ...withProfile(all),
      });
      assert.equal(p.elements.pill.className, 'ok');
      check(p);
      assert.deepEqual(p.links(), []);
      const count = (id) => p.text(id).split(attack).length - 1;
      // Numéro, client, objet, signataire et nom de la radio.
      assert.equal(count('infos'), 5);
      assert.equal(count('conditions'), 3);
      assert.equal(count('lines'), 5);
      assert.equal(count('contacts'), 5);

      const r = await open(withRecord(recu({ ...over, docNumber: attack, deposit: '' })));
      check(r);
      assert.equal(r.text('infos').split(attack).length - 1, 5);

      // Dans une valeur contrôlée, la fiche est refusée.
      for (const key of ['ws', 'kind', 'currency', 'status']) {
        const bad = await open(withRecord(fiche({ [key]: attack })));
        assert.equal(bad.text('pill'), IMPOSSIBLE, key);
        assert.equal(bad.reads.length, 1);
      }
    });

    it(`contacts gardés empoisonnés : ${attack}`, async () => {
      const storage = memory();
      storage.getItem = () => JSON.stringify({
        at: now, profile: Object.fromEntries(Object.keys(profil).map((k) => [k, attack])),
      });
      const p = await open({ storage });
      assert.equal(p.reads.length, 1);
      check(p);
      assert.deepEqual(p.links(), []);
    });
  }

  it('un client nommé comme un libellé ne déplace pas le nom de la radio', async () => {
    const p = await open(withRecord(fiche({ client: 'Émis par' })));
    assert.deepEqual(labels(p, 'infos')[3], 'Objet');
    assert.equal(p.elements.infos.children[5].textContent, 'Émis par');
  });

  it('ni HTML fabriqué, ni code évalué, ni script ou style venu d\'ailleurs', () => {
    assert.doesNotMatch(source,
      /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\b|Function\(|DOMParser/);
    assert.doesNotMatch(html, /\son\w+=|javascript:|https?:|@import|url\(/i);
    assert.deepEqual(html.match(/<script[^>]*>/g), ['<script src="/verification.js">']);
    assert.deepEqual(source.match(/https?:\/\/[^/']+/g),
      ['https://firestore.googleapis.com', 'https://wa.me']);
  });

  it('page ni indexée ni « valide » avant la réponse', () => {
    assert.match(html, /<meta name="robots" content="noindex/);
    assert.match(html, /<meta name="referrer" content="no-referrer">/);
    assert.doesNotMatch(html, /valide|authentique/);
    assert.ok(Buffer.byteLength(html) + Buffer.byteLength(source) < 30000);
  });
});

// --- Émulateur --------------------------------------------------------------

const emulator = process.env.FIRESTORE_EMULATOR_HOST;

describe('À l\'émulateur, sans compte', { skip: !emulator && 'émulateur absent' }, () => {
  const PROJECT = 'demo-livre-de-caisse';
  let testEnv;

  before(async () => {
    const { initializeTestEnvironment } = require('@firebase/rules-unit-testing');
    testEnv = await initializeTestEnvironment({
      projectId: PROJECT,
      firestore: { rules: readFileSync(path.join(ROOT, 'firestore.rules'), 'utf8') },
    });
    await testEnv.clearFirestore();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.doc('publicProfiles/wsA').set(profil);
      const set = (id, data) => db.doc(`verifications/${id}`).set(data);
      await set('valid', facture);
      await set('expired', fiche({ kind: 'quote', validUntilMs: Date.UTC(2026, 11, 1) }));
      await set('cancelled', fiche({ status: 'cancelled' }));
      await set('p1-1', recu({ status: 'replaced', replacedBy: 'p1-2' }));
      await set('withdrawn', fiche({ withdrawn: true, withdrawAuditId: 'a1' }));
      await set('broken', fiche({ status: 'autre' }));
    });
  });

  after(async () => {
    if (!testEnv) return;
    await testEnv.clearFirestore();
    await testEnv.cleanup();
  });

  const PILLS = {
    valid: '✓ Document authentique et valide', expired: 'Offre expirée',
    cancelled: '✕ Facture annulée', 'p1-1': '✕ Reçu remplacé',
    withdrawn: 'Vérification non disponible', none: 'Document introuvable',
    broken: IMPOSSIBLE, __reserved__: IMPOSSIBLE,
  };
  for (const [id, pill] of Object.entries(PILLS)) {
    it(`${id} : « ${pill} »`, async () => {
      const local = (url) => url
        .replace('https://firestore.googleapis.com', `http://${emulator}`)
        .replace('livredecaissertcmali', PROJECT);
      const p = await open({
        pathname: `/v/${id}`,
        record: (options) => fetch(local(recordUrl(id)), options),
        profile: (options) => fetch(local(profileUrl('wsA')), options),
      });
      assert.equal(p.text('pill'), pill);
      assert.equal(p.links().length, p.text('infos') === '' ? 0 : 3);
    });
  }
});
