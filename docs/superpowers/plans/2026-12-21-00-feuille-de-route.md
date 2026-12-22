# Livre de Caisse — feuille de route des plans

Le cahier des charges (`docs/cahier-des-charges.md`) couvre sept sous-projets. Chaque plan ci-dessous produit un logiciel **testable seul** ; on les exécute dans l'ordre, chacun après validation du précédent. Les plans 1, 2, 2b et 3 sont terminés. Le plan 1 est en ligne depuis le 21 décembre 2026 (https://livredecaissertcmali.web.app) ; les plans 2, 2b et 3 sont construits mais **non déployés** (leur déploiement, règles et index d'abord puis hébergement, attend l'accord du propriétaire) ; le plan 4 est le suivant. Les autres sont rédigés quand le précédent est terminé, avec ce qu'on aura appris.

| # | Plan | Contenu (sections du cahier) | Dépend de | Livrable testable |
|---|------|------------------------------|-----------|-------------------|
| 1 | **Fondations** (`2026-12-21-01-fondations.md`) | Projet Flutter, connexion obligatoire et session permanente, équipe et rôles, invitations, révocation, intérim, profil de la radio, règles de sécurité (§3, §4.1, §4.2, §9) | — | Une personne invitée se connecte, voit les écrans que son rôle permet ; le Directeur la révoque ; rien n'est lisible sans connexion |
| 2 | **Caisse** (`2026-12-21-02-caisse-livres-operations.md`) | Livres de caisse et accès par livre, taux de change, opérations avec pièce justificative, journal d'audit (§3, §4.3–4.5, §4.12) | 1 | Un caissier saisit des opérations dans son livre ; le Directeur voit le consolidé |
| 2b | **Caisse, suite** — **terminé** (`2026-12-21-02b-caisse-suite.md`) | Transferts et changes entre livres, déplacer ou copier une opération, clôtures de caisse (§4.6, §4.7), file durable des saisies refusées | 2 | Un transfert entre deux livres garde les deux soldes justes ; une clôture soumise est validée par le Chargé des finances |
| 3 | **Documents** — **terminé, non déployé** (`2026-12-22-03-documents.md`, bilan : `2026-12-22-03-bilan-decisions.md`) | Factures, pro forma, devis, PDF aux modèles, clients et articles, numérotation, file durable des documents refusés (§5.1 à 5.4, §5.7 en partie, §6.2, §6.3) | 1 | Une facture PDF fidèle au modèle `assets/source/modele_facture.pdf`, numérotée 146/DR-RTCMALI/2026 après la 145 |
| 4 | **Liens** — **suivant** | Paiements, créances automatiques, écritures de caisse liées, tableau de bord unique (§7 I1–I6, I9, I10) | 2, 3 | Payer une facture crée l'entrée de caisse au bon taux dans le bon livre |
| 5 | **Reçus** | Modèle de reçu, numérotation sans trou, annulation, QR, page de vérification (§6.1) | 4 | Un reçu PDF fidèle à `assets/source/modele_recu.pdf`, lié à sa facture |
| 6 | **Le reste** | Budgets, objectifs, récurrences, créances et dettes libres, rapports (PDF, Excel, Sheets), assistant IA, PIN et biométrie, rappels, sauvegarde (§4.5 à 4.15, §5.6) | 2 à 5 | Chaque fonction reprise de LivrePME et MPS Invoices a son test |
| 7 | **Diffusion** | Installateurs Android, Windows, Mac au même numéro de version, accès web par lien (en-têtes de sécurité), mises à jour, rapport de plantages (§5.8, §9) | 1 à 6 | APK, Setup.exe et .dmg de la même version, plus l'adresse web |

**Reporté du plan 3 vers les plans suivants** :
- **Plan 4** : l'acompte, aujourd'hui un simple montant sur la facture, devient la liste des paiements (D6 du plan 3) ; le statut « Payée », aujourd'hui basculé à la main, en découle ; le tableau de bord unique remplace celui des documents seuls. Il faudra mesurer à nouveau la marge des règles si les paiements touchent aux documents.
- **Plan 5** : QR code et page de vérification des documents, avec les reçus (D8 du plan 3).
- **Plan 6** : assistant de saisie, export Excel/CSV, sauvegarde JSON, verrouillage biométrique (D8).
- **Plan 7** : mises à jour dans l'application et rapport de plantages (D8).

**Décisions d'architecture communes** (valables pour tous les plans, à contester avant le plan 1 si besoin) :
- **Données dans Firestore avec son cache hors ligne intégré** (comme LivrePME), **pas de SQLite ni de synchronisation maison** (MPS Invoices en avait une, coûteuse à maintenir). Les écritures hors ligne sont mises en file et envoyées au retour du réseau.
- **Un seul espace de travail** : l'application est dédiée à la radio (le document `config/app` désigne son identifiant).
- **Un seul Directeur** (le propriétaire de l'espace), non révocable. Les autres rôles sont attribués par invitation.
- **Aucun code serveur** : tout le contrôle passe par les règles Firestore (offre gratuite Spark uniquement).
