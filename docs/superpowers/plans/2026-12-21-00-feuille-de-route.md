# Livre de Caisse — feuille de route des plans

Le cahier des charges (`docs/cahier-des-charges.md`) couvre sept sous-projets. Chaque plan ci-dessous produit un logiciel **testable seul** ; on les exécute dans l'ordre, chacun après validation du précédent. Les plans 1, 2, 2b, 3, 4 et 5 sont terminés, sauf la tâche 11 du plan 1 (connexion par numéro de téléphone), qui attend toujours une décision du propriétaire. Le plan 1 est en ligne depuis le 21 décembre 2026 (https://livredecaissertcmali.web.app). **Au 28 décembre 2026** : les plans 1 à 6b sont en ligne (version 0.3.0) ; 6c, 6d, 6e et 7 sont construits, pas publiés. Les autres sont rédigés quand le précédent est terminé, avec ce qu'on aura appris.

| # | Plan | Contenu (sections du cahier) | Dépend de | Livrable testable |
|---|------|------------------------------|-----------|-------------------|
| 1 | **Fondations** (`2026-12-21-01-fondations.md`) | Projet Flutter, connexion obligatoire et session permanente, équipe et rôles, invitations, révocation, intérim, profil de la radio, règles de sécurité (§3, §4.1, §4.2, §9) | — | Une personne invitée se connecte, voit les écrans que son rôle permet ; le Directeur la révoque ; rien n'est lisible sans connexion |
| 2 | **Caisse** (`2026-12-21-02-caisse-livres-operations.md`) | Livres de caisse et accès par livre, taux de change, opérations avec pièce justificative, journal d'audit (§3, §4.3–4.5, §4.12) | 1 | Un caissier saisit des opérations dans son livre ; le Directeur voit le consolidé |
| 2b | **Caisse, suite** — **terminé** (`2026-12-21-02b-caisse-suite.md`) | Transferts et changes entre livres, déplacer ou copier une opération, clôtures de caisse (§4.6, §4.7), file durable des saisies refusées | 2 | Un transfert entre deux livres garde les deux soldes justes ; une clôture soumise est validée par le Chargé des finances |
| 3 | **Documents** — **terminé** (`2026-12-22-03-documents.md`, bilan : `2026-12-22-03-bilan-decisions.md`) | Factures, pro forma, devis, PDF aux modèles, clients et articles, numérotation, file durable des documents refusés (§5.1 à 5.4, §5.7 en partie, §6.2, §6.3) | 1 | Une facture PDF fidèle au modèle `assets/source/modele_facture.pdf`, numérotée 146/DR-RTCMALI/2026 après la 145 |
| 4 | **Liens** — **terminé** (`2026-12-23-04-liens.md`, bilan : `2026-12-23-04b-bilan-decisions.md` ; suite, le plan 4c, `2026-12-23-04c-reponses-du-proprietaire.md`) | Paiements des factures et leur annulation, écritures de caisse liées, échéance, « À encaisser », accueil unique avec alertes, téléphone et sorte des tiers, délai d'envoi après un intérim, de 0 à 30 jours, 7 par défaut, choisi par le Directeur (plan 4c) (§4.6, §4.11, §5.1 à 5.4, §7 I1, I2, I3, I6, I9, I10) | 2, 3 | Payer une facture crée l'entrée de caisse au bon taux dans le bon livre |
| 5 | **Reçus** — **terminé** (`2026-12-24-05-recus.md`, bilan : `2026-12-24-05b-bilan-decisions.md`) | Modèle de reçu, numérotation, reçu proposé après un paiement ou émis depuis une entrée de caisse, annulé avec son paiement, code QR et page publique de vérification des reçus et des documents, coordonnées publiques, conditions des documents, année nouvelle sur 4 chiffres (§3, §5.1, §5.5, §6.1, §6.3, §7 I4, I5, I8, I9) | 4 | Un reçu PDF fidèle à `assets/source/modele_recu.pdf`, lié à sa facture |
| 6 | **Le reste** — **construit sauf l'assistant IA** (6a et 6b en ligne ; 6c, 6d et 6e non publiés ; assistant : `2026-12-26-06f-assistant.md`) | Budgets, objectifs, récurrences, créances et dettes libres, rapports (PDF, Excel, Sheets), assistant IA, PIN et biométrie, rappels, sauvegarde (§4.5 à 4.15, §5.6) | 2 à 5 | Chaque fonction reprise de LivrePME et MPS Invoices a son test |
| 7 | **Diffusion** — **construit, non publié** (`2026-12-28-07-diffusion.md`, bilan : `2026-12-28-07-bilan-diffusion.md`) | Installateurs Android, Windows, Mac au même numéro de version, accès web par lien (en-têtes de sécurité), mises à jour, rapport de plantages (§5.8, §9) | 1 à 6 | APK, Setup.exe et .dmg de la même version, plus l'adresse web |

**En attente depuis le plan 1** : la tâche 11, connexion par numéro de téléphone. Le propriétaire doit choisir entre les deux solutions décrites dans `2026-12-21-01-fondations.md`.

**Reporté vers les plans suivants** (plans 3, 4 et 5) :
- **Plan 6** :
  - Assistant de saisie, export Excel/CSV, sauvegarde JSON, verrouillage biométrique (D8 du plan 3).
  - Rappels en notification locale : factures en retard et paiements annulés, aujourd'hui signalés seulement dans l'application (D1 et D6 du plan 4). Ils ne partiront pas sans que l'application ait synchronisé.
  - Créances et dettes libres liées à un tiers, historique d'un tiers, budgets à l'accueil (D15 du plan 4). À savoir : taper à la main le nom exact d'un fournisseur sur une facture la lie à ce tiers, quelle que soit sa sorte.
  - **Reçu d'un paiement de créance** (D13 du plan 5) : ajouter la source `sourceKind: 'debt'` aux deux existantes (`payment`, `entry`), dans la fonction `matchesSource` des règles et dans l'application, sans migration.
  - **Rapports et exports des reçus** (I7), à partir de `ReceiptRepository.watch` : reçus annulés compris et marqués, montants **par devise**, jamais additionnés entre USD et CDF. Cette lecture est limitée aux 150 reçus les plus récents par défaut : un rapport doit demander toute sa période, ou dire qu'il est partiel.
  - **Bon de sortie** pour les sorties de caisse (D15 du plan 5), seulement si la radio fournit un modèle.
- **Plan 7** : mises à jour dans l'application et rapport de plantages (D8 du plan 3) : **faits**. Le tableau à colonnes sur grand écran (§5.8) n'est pas construit.
- **Avant toute nouvelle condition dans les règles** d'une clôture ou de `canRecordIn` : les alléger d'abord. La soumission d'une clôture par un intérimaire n'a plus que 11 conditions de marge, et l'opération d'une annulation de paiement 13.
- **Lectures des règles** : annuler un paiement qui a un reçu en demande 18, le plafond par lot. Ce lot ne peut plus rien lire de plus.

**Décisions d'architecture communes** (valables pour tous les plans, à contester avant le plan 1 si besoin) :
- **Données dans Firestore avec son cache hors ligne intégré** (comme LivrePME), **pas de SQLite ni de synchronisation maison** (MPS Invoices en avait une, coûteuse à maintenir). Les écritures hors ligne sont mises en file et envoyées au retour du réseau.
- **Un seul espace de travail** : l'application est dédiée à la radio (le document `config/app` désigne son identifiant).
- **Un seul Directeur** (le propriétaire de l'espace), non révocable. Les autres rôles sont attribués par invitation.
- **Aucun code serveur** : tout le contrôle passe par les règles Firestore (offre gratuite Spark uniquement).
