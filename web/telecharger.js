'use strict';

// Page « Télécharger » : lit /versions.json, écrit par tool/versions.dart, avec
// les mêmes refus que lib/domain/release_info.dart. Tout est posé en texte,
// jamais en HTML.

const PLATFORMS = ['android', 'macos', 'windows'];
const MESSAGES = {
  loading: 'Lecture de la dernière version…',
  failed: 'Impossible de lire la dernière version. Réessayez avec une connexion.',
  ask: 'Demandez le fichier au Directeur.',
};

const isObject = (v) => typeof v === 'object' && v !== null && !Array.isArray(v);

/** Le fichier d'une plateforme, ou `undefined` s'il n'est pas sûr. */
function fileOf(data) {
  if (!isObject(data)) return undefined;
  const { url, sha256, bytes } = data;
  if (typeof url !== 'string' || !/^https:\/\/[^/@\s]+\/[^@\s]*$/i.test(url)) return undefined;
  if (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/i.test(sha256)) return undefined;
  if (!Number.isSafeInteger(bytes) || bytes < 0) return undefined;
  return { url, sha256, bytes };
}

/** `aaaa-mm-jj`, et un jour qui existe. */
function isDay(date) {
  if (typeof date !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return false;
  const day = new Date(`${date}T00:00:00Z`);
  return !Number.isNaN(day.getTime()) && day.toISOString().startsWith(date);
}

/** La version publiée, ou `null` au moindre doute. */
function releaseOf(data) {
  if (!isObject(data) || data.format !== 1 || !isObject(data.files)) return null;
  const { version, build, date, notes } = data;
  if (typeof version !== 'string' || !/^\d+\.\d+\.\d+$/.test(version)) return null;
  if (!Number.isSafeInteger(build) || build < 1) return null;
  if (!isDay(date)) return null;
  if (!Array.isArray(notes) || notes.some((n) => typeof n !== 'string')) return null;
  const files = {};
  for (const p of PLATFORMS) {
    const file = data.files[p] ?? null;
    files[p] = file === null ? null : fileOf(file);
    if (files[p] === undefined) return null;
  }
  return { version, date, notes, files };
}

const dayText = (date) => date.split('-').reverse().join('/');
const sizeText = (bytes) => `${(bytes / 1e6).toFixed(1).replace('.', ',')} Mo`;

/** Un Mac construit pour un seul processeur le dit dans son nom. */
function onlyFor(url) {
  if (url.endsWith('-arm64.dmg')) return 'Seulement pour les Mac à puce Apple (M1 et suivantes).';
  if (url.endsWith('-x86_64.dmg')) return 'Seulement pour les Mac à processeur Intel.';
  return null;
}

function start(env) {
  const get = (id) => env.document.getElementById(id);
  const make = (tag, text, className = '') => {
    const e = env.document.createElement(tag);
    e.textContent = text;
    e.className = className;
    return e;
  };

  function show(release) {
    get('status').textContent = `Version ${release.version}, du ${dayText(release.date)}.`;
    get('notes').textContent = '';
    get('notes').append(...release.notes.map((n) => make('li', n)));
    get('notes').hidden = release.notes.length === 0;
    for (const p of PLATFORMS) {
      const box = get(p);
      const file = release.files[p];
      box.textContent = '';
      if (file === null) {
        box.append(make('p', MESSAGES.ask));
        continue;
      }
      const link = make('a', `Télécharger la version ${release.version}`, 'b');
      link.setAttribute('href', file.url);
      box.append(link);
      const only = onlyFor(file.url);
      if (only !== null) box.append(make('p', only));
      box.append(make('p', `Taille : ${sizeText(file.bytes)}`, 'n'));
      const hash = make('p', 'Empreinte SHA-256 : ', 'n');
      hash.append(make('code', file.sha256));
      box.append(hash);
    }
  }

  async function load() {
    get('status').textContent = MESSAGES.loading;
    get('retry').hidden = true;
    let release = null;
    try {
      const answer = await env.fetch('/versions.json', { credentials: 'omit' });
      if (answer.status === 200) release = releaseOf(await answer.json());
    } catch (_) {
      // Hors ligne, ou la page d'accueil à la place du fichier.
    }
    if (release !== null) {
      show(release);
      return;
    }
    get('status').textContent = MESSAGES.failed;
    get('retry').hidden = false;
  }

  get('retry').addEventListener('click', load);
  return load();
}

if (typeof module === 'object') {
  module.exports = { releaseOf, start };
} else {
  start({ document, fetch: (url, options) => fetch(url, options) });
}
