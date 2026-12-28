// Tests de la page « Télécharger » (web/telecharger.html et .js) : ni réseau,
// ni émulateur.
//   node --test download_page.test.js

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { describe, it } = require('node:test');

const WEB = path.join(__dirname, '..', '..', 'web');
const html = readFileSync(path.join(WEB, 'telecharger.html'), 'utf8');
const { releaseOf, start } = require(path.join(WEB, 'telecharger.js'));

const HASH = 'a1'.repeat(32);
const ASK = 'Demandez le fichier au Directeur.';
const FAILED = 'Impossible de lire la dernière version. Réessayez avec une connexion.';
const file = (over = {}) => ({
  url: 'https://exemple.test/v0.9.0/Livre-de-Caisse-0.9.0.apk', sha256: HASH, bytes: 71950000, ...over,
});
const release = (over = {}) => ({
  format: 1, version: '0.9.0', build: 9, date: '2027-01-05', notes: ['Plus rapide.'],
  files: { android: file(), macos: null, windows: null }, ...over,
});
const android = (over) => release({ files: { android: file(over) } });

/** Juste ce que la page emploie ; toute écriture en HTML lève une erreur. */
class El {
  constructor(tag) {
    Object.assign(this, { tag, children: [], own: '', attributes: {}, hidden: false, on: {} });
  }

  get textContent() { return this.own + this.children.map((c) => c.textContent).join(''); }

  set textContent(text) { this.children = []; this.own = String(text); }

  append(...nodes) { this.children.push(...nodes); }

  setAttribute(name, v) { this.attributes[name] = v; }

  addEventListener(name, f) { this.on[name] = f; }

  get links() {
    return [...(this.attributes.href ? [this.attributes.href] : []),
      ...this.children.flatMap((c) => c.links)];
  }
}
for (const name of ['innerHTML', 'outerHTML', 'insertAdjacentHTML', 'href']) {
  Object.defineProperty(El.prototype, name, { set() { throw new Error(name); } });
}

async function open(answer) {
  const page = { answer, reads: [], elements: {} };
  for (const [tag, name, id] of html.matchAll(/<(\w+)[^>]* id="([^"]+)"[^>]*>/g)) {
    page.elements[id] = new El(name);
    page.elements[id].hidden = / hidden/.test(tag);
  }
  // Ce que la page dit avant toute lecture.
  for (const p of ['android', 'macos', 'windows']) page.elements[p].textContent = ASK;
  page.text = (id) => page.elements[id].textContent;
  await start({
    document: {
      getElementById: (id) => page.elements[id],
      createElement: (tag) => new El(tag),
    },
    fetch: async (url, options) => {
      page.reads.push([url, options]);
      if (page.answer === null) throw new TypeError('hors ligne');
      const [status, body] = page.answer;
      return { status, json: async () => JSON.parse(body) };
    },
  });
  return page;
}
const ok = (data) => [200, JSON.stringify(data)];

describe('Page « Télécharger »', () => {
  it('numéro, jour, nouveautés, lien, taille et empreinte', async () => {
    const page = await open(ok(release()));
    assert.deepEqual(page.reads, [['/versions.json', { credentials: 'omit' }]]);
    assert.equal(page.text('status'), 'Version 0.9.0, du 05/01/2027.');
    assert.equal(page.text('notes'), 'Plus rapide.');
    assert.equal(page.elements.notes.hidden, false);
    assert.equal(page.elements.retry.hidden, true);
    assert.deepEqual(page.elements.android.links, [file().url]);
    assert.match(page.text('android'), /Télécharger la version 0\.9\.0/);
    assert.match(page.text('android'), /Taille : 72,0 Mo/);
    assert.ok(page.text('android').endsWith(`Empreinte SHA-256 : ${HASH}`));
    for (const p of ['macos', 'windows']) {
      assert.equal(page.text(p), ASK);
      assert.deepEqual(page.elements[p].links, []);
    }
  });

  it('Mac pour un seul processeur : dit', async () => {
    const mac = async (name) => (await open(ok(release({
      files: { macos: file({ url: `https://exemple.test/${name}` }) },
    })))).text('macos');
    assert.match(await mac('L-0.9.0-arm64.dmg'), /puce Apple/);
    assert.match(await mac('L-0.9.0-x86_64.dmg'), /Intel/);
    assert.doesNotMatch(await mac('L-0.9.0.dmg'), /Seulement/);
  });

  it('illisible : le dit, sans lien, et se réessaie', async () => {
    for (const answer of [null, [404, JSON.stringify(release())],
      [200, '<!DOCTYPE html>'], ok(release({ format: 2 }))]) {
      const page = await open(answer);
      assert.equal(page.text('status'), FAILED);
      assert.equal(page.text('android'), ASK);
      assert.equal(page.elements.retry.hidden, false);
      page.answer = ok(release());
      await page.elements.retry.on.click();
      assert.equal(page.elements.retry.hidden, true);
      assert.deepEqual(page.elements.android.links, [file().url]);
    }
  });

  it('mêmes refus que l\'application', () => {
    assert.notEqual(releaseOf(release()), null);
    for (const bad of [null, [], 'x', {}, release({ build: -1 }), release({ build: 0 }),
      release({ version: '<b>0.9.0</b>' }), release({ date: 'hier' }),
      release({ date: '2027-02-31' }), release({ date: '2027-13-01' }),
      release({ notes: 'x' }), release({ notes: [1] }), release({ files: null }),
      release({ files: { android: 'https://exemple.test/a' } }),
      android({ url: 'http://exemple.test/a' }), android({ url: 'javascript:alert(1)' }),
      android({ url: 'https:///a' }), android({ url: 'https://web.app@mal.test/a' }),
      android({ url: '/a' }), android({ sha256: 'a1' }), android({ sha256: 'g1'.repeat(32) }),
      android({ bytes: -1 }), android({ bytes: '1' })]) {
      assert.equal(releaseOf(bad), null, JSON.stringify(bad));
    }
  });
});
