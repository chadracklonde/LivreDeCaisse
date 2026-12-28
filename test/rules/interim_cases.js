// Délai de grâce de l'intérim : les mêmes cas pour chaque genre de saisie.
//
// Une saisie est jugée sur son heure (donnée par l'appareil), qui doit tomber
// dans la période ; elle doit arriver avant la fin du délai de la fiche
// (`interimGraceDays`, en jours), 7 jours quand le champ est absent. `from`,
// `until` et `at` : millisecondes par rapport à maintenant. `grace` : délai de
// la fiche ; un cas sans `grace` a une fiche sans le champ.

const MINUTE = 60 * 1000;
const DAY = 24 * 60 * MINUTE;

const INTERIM_CASES = [
  { name: 'en période, saisi maintenant',
    from: -5 * DAY, until: DAY, at: 0, ok: true },
  { name: 'saisi en période, reçu 1 jour après la fin',
    from: -5 * DAY, until: -DAY, at: -2 * DAY, ok: true },
  { name: 'saisi en période, reçu 1 minute avant la fin du délai',
    from: -20 * DAY, until: -7 * DAY + MINUTE, at: -9 * DAY, ok: true },
  { name: 'saisi en période, reçu 8 jours après la fin',
    from: -20 * DAY, until: -8 * DAY, at: -9 * DAY, ok: false },
  { name: 'saisi après la fin, pendant le délai',
    from: -5 * DAY, until: -DAY, at: 0, ok: false },
  { name: 'antidaté avant le début',
    from: -5 * DAY, until: -DAY, at: -6 * DAY, ok: false },
  { name: 'période future',
    from: DAY, until: 3 * DAY, at: 2 * DAY, ok: false },
  { name: 'saisi en période, révoqué depuis',
    from: -5 * DAY, until: -DAY, at: -2 * DAY, status: 'revoked', ok: false },
  { name: 'délai de 0 jour, reçu 1 minute avant la fin',
    from: -5 * DAY, until: MINUTE, at: -DAY, grace: 0, ok: true },
  { name: 'délai de 0 jour, reçu 1 minute après la fin',
    from: -5 * DAY, until: -MINUTE, at: -DAY, grace: 0, ok: false },
  { name: 'délai de 3 jours, reçu 1 minute avant la fin du délai',
    from: -20 * DAY, until: -3 * DAY + MINUTE, at: -4 * DAY, grace: 3, ok: true },
  { name: 'délai de 3 jours, reçu 1 minute après la fin du délai',
    from: -20 * DAY, until: -3 * DAY - MINUTE, at: -4 * DAY, grace: 3, ok: false },
  { name: 'délai de 30 jours, reçu 1 minute avant la fin du délai',
    from: -40 * DAY, until: -30 * DAY + MINUTE, at: -31 * DAY, grace: 30, ok: true },
  { name: 'délai de 30 jours, reçu 1 minute après la fin du délai',
    from: -40 * DAY, until: -30 * DAY - MINUTE, at: -31 * DAY, grace: 30, ok: false },
];

/** Champs de la fiche de l'intérimaire et heure de saisie du cas `c`. */
function interimCase(c) {
  const now = Date.now();
  return {
    member: {
      interimFrom: now + c.from, interimUntil: now + c.until,
      status: c.status ?? 'active',
      ...(c.grace !== undefined && { interimGraceDays: c.grace }),
    },
    at: now + c.at,
  };
}

module.exports = { DAY, INTERIM_CASES, interimCase };
