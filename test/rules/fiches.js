// Fiche publique d'un document ou d'un reçu (`verifications/{id}`), telle que
// l'écrit lib/domain/verification.dart, et reçu tiré de sa source, pour les tests
// des règles.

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

/**
 * Reçu actif (Receipt.toMap, 30 clés) du paiement `p`, ou de l'entrée de caisse
 * `p` si `entry` ; `uid` l'émet.
 */
const receiptOf = (p, sourceId, uid, { entry = false, issue = 1, ...over } = {}) => ({
  number: '0151/DR/RTC-MALI/2026', dateMs: entry ? p.date : p.dateMs,
  sourceKind: entry ? 'entry' : 'payment', sourceId, issue,
  bookId: entry ? 'b1' : p.bookId, docId: entry ? null : p.docId,
  docNumber: entry ? null : p.docNumber,
  sourceDateMs: entry ? p.date : p.dateMs, method: entry ? null : p.method,
  payer: 'Étoile ONG', purpose: 'Diffusion de spots', currency: p.currency,
  amountCents: p.amountCents, amountWords: 'Cinq dollars américains.',
  collectedByName: p.createdByName, collectedAsInterim: p.createdAsInterim,
  createdByUid: uid, createdByName: 'Nom', createdAsInterim: false,
  createdAt: 1700000000000, status: 'active', cancelReason: null,
  cancelledByUid: null, cancelledByName: null, cancelledAtMs: null,
  cancelledAsInterim: null, cancelStampedAt: null, lastAuditId: null, rev: 1,
  ...over,
});

/** Fiche complète du reçu `r`. */
const receiptFicheOf = (r, over = {}) => ({
  ws: 'wsA', kind: 'receipt', number: r.number, dateMs: r.dateMs,
  currency: r.currency, amountCents: r.amountCents, client: r.payer,
  subject: r.purpose, validUntilMs: null, lines: [], sections: [],
  discountCents: 0, deposit: '', delay: '', warranty: '',
  docNumber: r.docNumber, signer: 'Awa, Directeur', status: publicStatus(r),
  replacedBy: null, withdrawn: false, withdrawAuditId: null, rev: r.rev, ...over,
});

module.exports = {
  COPIED, ficheOf, ficheChanges, fichePath, receiptOf, receiptFicheOf,
};
