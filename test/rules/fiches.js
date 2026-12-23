// Fiche publique d'un document (`verifications/{id}`), telle que l'écrit
// lib/domain/verification.dart, pour les tests des règles.

/** Champ de la fiche -> champ du document copié. */
const COPIED = {
  kind: 'type', number: 'number', dateMs: 'dateMs', currency: 'currency',
  amountCents: 'totalCents', client: 'clientName', subject: 'subject',
  validUntilMs: 'validUntilMs', lines: 'lines', sections: 'sections',
  discountCents: 'discountCents', deposit: 'deposit', delay: 'delay',
  warranty: 'warranty', rev: 'rev',
};

const publicStatus = (d) => (d.status === 'cancelled' ? 'cancelled' : 'valid');

/** Fiche complète du document `d` ; une clé absente de `d` y est nulle. */
const ficheOf = (d, over = {}) => ({
  ws: 'wsA',
  ...Object.fromEntries(
    Object.entries(COPIED).map(([key, from]) => [key, d[from] ?? null]),
  ),
  docNumber: null, signer: 'Awa, Directeur', status: publicStatus(d),
  replacedBy: null, withdrawn: false, withdrawAuditId: null, ...over,
});

/** Ce qui change dans la fiche quand `changes` change dans le document. */
const ficheChanges = (changes) => ({
  ...Object.fromEntries(
    Object.entries(COPIED)
      .filter(([key, from]) => key !== 'kind' && from in changes)
      .map(([key, from]) => [key, changes[from]]),
  ),
  ...('status' in changes && { status: publicStatus(changes) }),
});

const fichePath = (id) => `verifications/${id}`;

module.exports = { COPIED, ficheOf, ficheChanges, fichePath };
