// Délai de grâce de l'intérim : les mêmes cas pour chaque genre de saisie.
//
// Une saisie est jugée sur son heure (donnée par l'appareil), qui doit tomber
// dans la période ; elle doit arriver au plus tard 7 jours après la fin
// (interimGraceMs des règles). `from`, `until` et `at` : millisecondes par
// rapport à maintenant.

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
];

/** Champs de la fiche de l'intérimaire et heure de saisie du cas `c`. */
function interimCase(c) {
  const now = Date.now();
  return {
    member: {
      interimFrom: now + c.from, interimUntil: now + c.until,
      status: c.status ?? 'active',
    },
    at: now + c.at,
  };
}

module.exports = { DAY, INTERIM_CASES, interimCase };
