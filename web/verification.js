'use strict';
// Page publique ouverte par le code QR d'un document ou d'un reçu (/v/{id}).
// Elle lit sans compte la fiche `verifications/{id}`, puis les coordonnées
// `publicProfiles/{ws}`. Tout ce qu'elles contiennent est saisi à la main : ne
// l'insérer que comme texte, et n'écrire les liens qu'ici.
// Dans le doute, le verdict est « impossible », jamais « valide ».

const BASE = 'https://firestore.googleapis.com/v1/projects/livredecaissertcmali/databases/(default)/documents/';
const RADIO = 'Radio Maniema Libertés';
const HOUR = 3600000;
const DAY = 24 * HOUR;
const CONTACTS_TTL = 6 * HOUR;
const TIMEOUT = 20000;

// Sans prototype : « constructor » n'est ni un type, ni une devise.
const KINDS = {
  __proto__: null,
  invoice: ['Facture', '✕ Facture annulée'],
  proforma: ['Facture pro forma', '✕ Facture pro forma annulée'],
  quote: ['Devis', '✕ Devis annulé'],
  receipt: ['Reçu', '✕ Reçu annulé'],
};
const SYMBOLS = { __proto__: null, USD: '$', CDF: 'FC' };

// ------------------------------------------------------------------ Adresses

function idFromPath(pathname) {
  const m = /^\/v\/([A-Za-z0-9_-]{1,128})$/.exec(pathname);
  return m ? m[1] : null;
}
const recordUrl = (id) => BASE + 'verifications/' + encodeURIComponent(id);
const profileUrl = (ws) => BASE + 'publicProfiles/' + encodeURIComponent(ws);

// ------------------------------------------------------------------- Lecture

/** Valeur REST de Firestore ; `undefined` pour un type absent des fiches. */
function value(v) {
  if (!isObject(v)) return undefined;
  if ('nullValue' in v) return null;
  if ('stringValue' in v) return v.stringValue;
  if ('booleanValue' in v) return v.booleanValue;
  if ('integerValue' in v) {
    const n = /^-?\d+$/.test(v.integerValue) ? Number(v.integerValue) : NaN;
    return Number.isSafeInteger(n) ? n : undefined;
  }
  if ('arrayValue' in v) {
    const values = isObject(v.arrayValue) ? v.arrayValue.values : null;
    if (values === undefined) return [];
    return Array.isArray(values) ? values.map(value) : undefined;
  }
  if ('mapValue' in v) return isObject(v.mapValue) ? decode(v.mapValue) : undefined;
  return undefined;
}

/** Champs d'un document de l'API REST, en valeurs simples. */
function decode(restDocument) {
  const fields = isObject(restDocument) && isObject(restDocument.fields)
    ? restDocument.fields : {};
  return Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, value(v)]));
}

const isObject = (v) => typeof v === 'object' && v !== null && !Array.isArray(v);
const isText = (v) => typeof v === 'string';
const isCount = (v) => Number.isSafeInteger(v) && v >= 0;
const isDate = (v) => Number.isSafeInteger(v) && Math.abs(v) <= 8.64e15;
const isLines = (v) => Array.isArray(v) && v.every((l) => isObject(l)
  && isCount(l.qtyHundredths) && isCount(l.unitPriceCents)
  && isText(l.unit) && isText(l.designation));

/** Fiche complète et bien formée ; une clé de plus est ignorée. */
function isRecord(r) {
  return isObject(r)
    && isText(r.ws) && /^[A-Za-z0-9_-]{1,128}$/.test(r.ws)
    && isText(r.kind) && r.kind in KINDS
    && isText(r.currency) && r.currency in SYMBOLS
    && isText(r.number) && r.number.trim() !== ''
    && [r.client, r.subject, r.deposit, r.delay, r.warranty, r.signer].every(isText)
    && isDate(r.dateMs)
    && (r.validUntilMs === null || isDate(r.validUntilMs))
    && isCount(r.amountCents) && isCount(r.discountCents)
    && isLines(r.lines)
    && Array.isArray(r.sections)
    && r.sections.every((s) => isObject(s) && isText(s.name) && isLines(s.items))
    && (r.docNumber === null || isText(r.docNumber))
    && (r.replacedBy === null || isText(r.replacedBy))
    && (r.withdrawAuditId === null || isText(r.withdrawAuditId))
    && typeof r.withdrawn === 'boolean'
    && isCount(r.rev) && r.rev >= 1
    && (r.status === 'valid' || r.status === 'cancelled'
      || (r.status === 'replaced' && r.kind === 'receipt'));
}

// ------------------------------------------------------------------ Écriture

/** Jour stocké à minuit UTC : jamais converti au fuseau du visiteur. */
function day(ms) {
  const d = new Date(ms);
  const two = (n) => String(n).padStart(2, '0');
  return `${two(d.getUTCDate())}/${two(d.getUTCMonth() + 1)}/${d.getUTCFullYear()}`;
}

/** Comme formatMoney de l'application ; `cents` peut être un BigInt. */
function money(cents, currency) {
  const n = BigInt(cents);
  const abs = n < 0n ? -n : n;
  const whole = String(abs / 100n).replace(/\B(?=(\d{3})+$)/g, '\u202f');
  const frac = abs % 100n;
  const decimals = currency === 'USD' || frac !== 0n
    ? ',' + String(frac).padStart(2, '0') : '';
  return `${n < 0n ? '-' : ''}${whole}${decimals} ${SYMBOLS[currency]}`;
}

/** Comme formatQuantity : 250 et « m » donnent « 2,5 m ». */
function quantity(hundredths, unit) {
  const frac = String(hundredths % 100).padStart(2, '0').replace(/0+$/, '');
  const number = Math.floor(hundredths / 100) + (frac && ',' + frac);
  return `${number} ${unit.trim()}`.trim();
}

/** Article, quantité, prix, total arrondi à la moitié supérieure. */
function lineCells(l, currency) {
  const total = (BigInt(l.qtyHundredths) * BigInt(l.unitPriceCents) * 2n + 100n) / 200n;
  return [
    l.designation, quantity(l.qtyHundredths, l.unit),
    money(l.unitPriceCents, currency), money(total, currency),
  ];
}

const filled = (rows) => rows.filter(([, text]) => isText(text) && text.trim() !== '');

// ------------------------------------------------------------------- Verdict

const verdict = (state, tone, pill, note) =>
  ({ state, pill, tone, rows: [], lines: [], conditions: [], note });
const unavailable = () => verdict('unavailable', 'wa',
  'Vérification impossible pour l\'instant',
  'Vérifiez votre connexion et réessayez. Cela ne dit rien de l\'authenticité du document.');
const withdrawn = () => verdict('withdrawn', 'wa', 'Vérification non disponible',
  'La radio a retiré ce document de la vérification publique. Contactez-la directement.');
const missing = () => verdict('missing', 'wa', 'Document introuvable',
  'Aucun document de la radio ne correspond à ce code. S\'il vient d\'un papier, contactez la radio.');

/**
 * Ce que la page montre. `lines` : quatre cellules pour un article, une pour le
 * titre d'une rubrique, deux pour la remise.
 */
function viewOf(httpStatus, record, nowMs) {
  if (httpStatus === 404) return missing();
  if (httpStatus === 403) return withdrawn();
  if (httpStatus !== 200 || !Number.isFinite(nowMs) || !isRecord(record)) {
    return unavailable();
  }
  if (record.withdrawn) return withdrawn();
  return { ...stateOf(record, nowMs), ...contentOf(record) };
}

function stateOf(r, nowMs) {
  if (r.status === 'replaced') {
    return verdict('replaced', 'ko', '✕ Reçu remplacé',
      'Un nouveau reçu a été émis : demandez-le à la radio.');
  }
  if (r.status === 'cancelled') {
    return verdict('cancelled', 'ko', KINDS[r.kind][1], 'Ce document n\'est plus valable.');
  }
  const offer = (r.kind === 'quote' || r.kind === 'proforma') && r.validUntilMs !== null;
  const clock = 'Validité vérifiée selon l\'heure de votre téléphone.';
  // Fin du jour de validité à Kindu (UTC+2).
  if (offer && nowMs >= r.validUntilMs + DAY - 2 * HOUR) {
    return verdict('expired', 'ko', 'Offre expirée',
      `Document authentique, mais l'offre n'est plus valable. ${clock}`);
  }
  return verdict('valid', 'ok', '✓ Document authentique et valide', [
    ...(r.rev > 1 ? ['Ce document a été modifié depuis sa création : en cas de différence avec votre papier, demandez la dernière version.'] : []),
    ...(offer ? [clock] : []),
  ].join(' '));
}

function contentOf(r) {
  const receipt = r.kind === 'receipt';
  const cells = (l) => lineCells(l, r.currency);
  const lines = receipt ? [] : [
    ...r.lines.map(cells),
    ...r.sections.flatMap((s, i) => [
      ...(s.name.trim() ? [[`${String.fromCharCode(65 + i)}. ${s.name}`]] : []),
      ...s.items.map(cells),
    ]),
  ];
  if (!receipt && r.discountCents > 0) {
    lines.push(['Remise', money(-r.discountCents, r.currency)]);
  }
  return {
    rows: filled([
      ['Type', KINDS[r.kind][0]],
      ['Numéro', r.number],
      [receipt ? 'Reçu de' : 'Client', r.client],
      [receipt ? 'Pour' : 'Objet', r.subject],
      ['Facture liée', receipt ? r.docNumber : null],
      ['Date', day(r.dateMs)],
      ['Offre valable jusqu\'au', r.validUntilMs === null ? null : day(r.validUntilMs)],
      ['Montant', money(r.amountCents, r.currency)],
      ['Émis par', RADIO],
      ['Signataire à l\'émission', r.signer],
    ]),
    lines,
    conditions: receipt ? [] : filled([
      ['Acompte', r.deposit],
      ['Délai d\'exécution', r.delay],
      ['Garantie', r.warranty],
    ]),
  };
}

// ------------------------------------------------------------------ Contacts

const PROFILE_KEYS = ['name', 'phone', 'whatsapp', 'email', 'address', 'rccm', 'idNat'];
const isProfile = (p) => isObject(p) && PROFILE_KEYS.every((k) => isText(p[k]));

/** Contacts à montrer. Un lien vaut `null` si sa valeur n'a pas le bon format. */
function contactsOf(profile) {
  const text = (key) => (isText(profile[key]) ? profile[key] : '');
  const phone = text('phone');
  const whatsapp = text('whatsapp');
  const email = /^([A-Za-z0-9._%+-]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)$/.exec(text('email'));
  return {
    name: text('name').trim(),
    rows: filled([
      ['Téléphone', phone],
      ['E-mail', text('email')],
      ['Adresse', text('address')],
      ['RCCM', text('rccm')],
      ['Id. Nat.', text('idNat')],
    ]),
    call: /^\+[1-9][0-9]{7,14}$/.test(phone) ? 'tel:' + phone : null,
    whatsapp: /^[1-9][0-9]{7,14}$/.test(whatsapp) ? 'https://wa.me/' + whatsapp : null,
    email: email
      ? `mailto:${encodeURIComponent(email[1])}@${encodeURIComponent(email[2])}` : null,
  };
}

// -------------------------------------------------------------------- Réseau

/**
 * Une lecture. `status` vaut 0 si la réponse ne vient pas clairement de
 * Firestore : portail Wi-Fi, clé d'accès exigée, service coupé, base absente.
 * Un refus des règles n'a que deux textes : serveur réel, émulateur.
 */
async function read(env, url) {
  const abort = new AbortController();
  const timer = setTimeout(() => abort.abort(), TIMEOUT);
  try {
    const response = await env.fetch(url, {
      cache: 'no-store', credentials: 'omit', referrerPolicy: 'no-referrer',
      signal: abort.signal,
    });
    const body = await response.json();
    if (response.status === 200) {
      const path = url.slice(url.indexOf('/documents/'));
      return isObject(body) && isText(body.name) && body.name.endsWith(path)
        ? { status: 200, data: decode(body) } : { status: 0 };
    }
    const error = isObject(body) && isObject(body.error) ? body.error : {};
    const message = String(error.message);
    const clear = response.status === 404
      ? error.status === 'NOT_FOUND' && /^Document .*not found/.test(message)
      : response.status === 403 && error.status === 'PERMISSION_DENIED'
        && !error.details
        && /^Missing or insufficient permissions\.$|\bfalse for 'get' @ L\d/.test(message);
    return { status: clear ? response.status : 0 };
  } catch (_) {
    return { status: 0 };
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Coordonnées de la radio, ou `null`. Gardées 6 h dans le navigateur : une page
 * ouverte ne coûte alors qu'une lecture. Sans stockage, elles sont relues.
 */
async function loadProfile(env, ws) {
  const key = 'verification.contacts.' + ws;
  const now = env.now();
  try {
    const kept = JSON.parse(env.storage().getItem(key));
    if (isObject(kept) && isProfile(kept.profile) && Number.isFinite(kept.at)
      && kept.at <= now && now - kept.at < CONTACTS_TTL) return kept.profile;
  } catch (_) { /* stockage fermé ou contenu illisible : lecture en direct */ }
  const { status, data } = await read(env, profileUrl(ws));
  if (status !== 200 || !isProfile(data)) return null;
  const profile = Object.fromEntries(PROFILE_KEYS.map((k) => [k, data[k]]));
  try {
    env.storage().setItem(key, JSON.stringify({ at: now, profile }));
  } catch (_) { /* stockage fermé ou plein */ }
  return profile;
}

// ----------------------------------------------------------------- Affichage

async function check(env) {
  const { document } = env;
  const $ = (id) => document.getElementById(id);
  const make = (tag, text, className) => {
    const e = document.createElement(tag);
    if (text !== undefined) e.textContent = text;
    if (className) e.className = className;
    return e;
  };
  const fill = (id, children) => {
    $(id).textContent = '';
    $(id).append(...children);
  };
  const link = (text, href, className) => {
    const a = make('a', text, className);
    a.setAttribute('href', href);
    a.setAttribute('rel', 'noopener noreferrer');
    return a;
  };
  /** Libellés et valeurs ; `links` donne le lien de la valeur d'un libellé. */
  const terms = (rows, links = {}) => rows.flatMap(([label, text]) => {
    const dd = make('dd', links[label] ? '' : text, label === 'Montant' ? 'm' : '');
    if (links[label]) dd.append(link(text, links[label]));
    if (label === 'Émis par') issuer = dd;
    return [make('dt', label), dd];
  });
  let issuer = null;

  function showLine(cells) {
    const tr = make('tr', undefined, ['', 's', 'r'][cells.length] || '');
    const labels = ['', 'Qté', 'Prix unitaire', 'Total'];
    tr.append(...cells.map((text, i) => {
      const td = make('td', text);
      if (cells.length === 4 && i > 0) td.setAttribute('data-l', labels[i]);
      if (cells.length < 4 && i === 0) {
        td.setAttribute('colspan', String(5 - cells.length));
      }
      return td;
    }));
    return tr;
  }

  function showView(view) {
    const about = view.rows.some(([label]) => label === 'Reçu de')
      ? 'le statut du reçu, son numéro, le payeur, le motif, la facture liée, la date, le montant, le signataire et nos contacts'
      : 'le statut du document, son type, son numéro, le client, l\'objet, la date, la validité, le montant, le détail, les conditions, le signataire et nos contacts';
    $('pill').textContent = view.pill;
    $('pill').className = view.tone;
    $('note').textContent = view.note;
    $('note').hidden = view.note === '';
    $('retry').hidden = view.state !== 'unavailable';
    fill('infos', terms(view.rows));
    fill('lines', view.lines.map(showLine));
    // Des nombres trop longs pour quatre colonnes : chaque ligne s'empile.
    const widest = Math.max(0, ...view.lines.filter((l) => l.length === 4)
      .map(([, ...numbers]) => numbers.join('').length));
    $('table').className = widest > 26 ? '' : 'w';
    $('detail').hidden = view.lines.length === 0;
    fill('conditions', terms(view.conditions));
    $('terms').hidden = view.conditions.length === 0;
    $('about').textContent = `Il ouvre cette page de la ${RADIO}. Elle affiche ${about}. Comparez ces informations avec le document en votre possession.`;
    $('reveal').hidden = false;
    $('when').textContent = `Vérification effectuée le ${new Date(env.now())
      .toLocaleString('fr-FR', { dateStyle: 'long', timeStyle: 'short' })}. Elle ne remplace pas le contrôle du document original.`;
    $('when').hidden = view.state === 'unavailable';
  }

  function showContacts(profile) {
    const contacts = profile && contactsOf(profile);
    $('reach').hidden = false;
    $('nocontact').hidden = contacts !== null;
    if (contacts === null) return;
    fill('contacts', terms(contacts.rows, { 'E-mail': contacts.email }));
    const button = (text, href) => (href
      ? link(text, href, 'b') : make('div', `${text} (non renseigné)`, 'b off'));
    fill('buttons', [
      button('Appeler', contacts.call), button('WhatsApp', contacts.whatsapp),
    ]);
    if (contacts.name) issuer.textContent = contacts.name;
  }

  $('pill').textContent = 'Vérification en cours…';
  $('pill').className = 'at';
  $('note').hidden = true;
  $('reload').hidden = true;
  $('retry').hidden = true;
  const id = idFromPath(env.pathname);
  const { status, data } = id ? await read(env, recordUrl(id)) : { status: 0 };
  let view = viewOf(status, data, env.now());
  try {
    showView(view);
  } catch (_) {
    view = unavailable();
    showView(view);
  }
  if (view.rows.length > 0) showContacts(await loadProfile(env, data.ws));
}

function start(env) {
  env.document.getElementById('retry').addEventListener('click', () => check(env));
  return check(env);
}

if (typeof module === 'object') {
  module.exports = {
    BASE, idFromPath, recordUrl, profileUrl, decode, viewOf, contactsOf, start,
  };
} else {
  start({
    document,
    pathname: location.pathname,
    fetch: (url, options) => fetch(url, options),
    storage: () => localStorage,
    now: () => Date.now(),
  });
}
