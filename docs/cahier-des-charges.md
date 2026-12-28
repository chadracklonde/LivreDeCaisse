# Cahier des charges — **Livre de Caisse**, application de gestion financière de la Radio Maniema Libertés

> Version 1.2 — nom de l'application : **Livre de Caisse** (décidé) ; nom technique du dépôt et de l'adresse web : `livre-de-caisse` · rédigé à partir de l'inventaire des deux dépôts existants : **LivrePME** (livre de caisse et budget) et **MPS Invoices / Factures MPS** (factures, pro forma, devis).
> Les points marqués **[PROPOSITION]** sont des choix de ma part, à confirmer ou corriger. Les points marqués **[À DÉCIDER]** attendent votre réponse.

---

## 1. Contexte et but

La Radio Maniema Libertés gère aujourd'hui ses finances avec deux outils séparés : un livre de caisse avec budgets (LivrePME) et un générateur de factures (MPS Invoices). Le but est **un seul outil**, où :

- tout ce que font les deux applications est conservé intégralement ;
- la radio peut en plus **émettre ses reçus** sur ses propres modèles ;
- facturation, encaissements, caisse et reçus sont **reliés** : une information n'est saisie qu'une fois.

**Utilisateurs :** plusieurs personnes avec des rôles, suivant la structure de la radio : **Directeur, Chargé des finances, Caissier, Caissier par intérim**.
**Devises :** franc congolais (CDF) et dollar américain (USD), avec taux du jour.
**Langue :** français.

## 2. Non-objectifs

- Pas de comptabilité en partie double ni de plan comptable OHADA complet. **[À DÉCIDER]** si le Chargé des finances en a besoin plus tard.
- Pas de TVA (absente des deux applications). **[À DÉCIDER]** si la radio y est assujettie.
- Pas d'iOS (absent des deux dépôts).
- Pas de paie ni de gestion de stocks.

## 3. Rôles et droits

Structure de la radio : **Directeur · Chargé des finances · Caissier · Caissier par intérim**. Ces quatre rôles remplacent les trois de LivrePME (Administrateur, Opérateur, Lecteur).

**Caissier par intérim** : il remplace le caissier pendant son absence. **[PROPOSITION]** Il a les droits du caissier, mais uniquement **pendant une période fixée par le Directeur** (date de début et de fin) : à la fin, son accès repasse automatiquement en lecture limitée, sans intervention. **Délai d'envoi — [DÉCIDÉ, D4 du plan 4, puis plan 4c]** : ce qu'il a saisi **pendant** sa période est encore accepté s'il arrive au serveur dans le **délai choisi par le Directeur pour cet intérim**, de **0 à 30 jours** après la fin, **7 par défaut** (détail en 4.6) ; il ne peut rien saisir de nouveau après la fin. Ses opérations sont marquées « intérim » dans le journal d'audit et sur les reçus. Les dates d'intérim nouvellement écrites doivent tomber entre le 1er janvier 1970 et la fin de 2099 ; un début à `interimFrom: 0` (le 1er janvier 1970 à 0 h UTC exactement) est désormais refusé. Une date hors bornes déjà enregistrée reste en place jusqu'à sa correction et ne bloque ni un changement de nom, ni une révocation, ni une adhésion.

| Droit | Directeur | Chargé des finances | Caissier | Caissier par intérim |
|---|---|---|---|---|
| Gérer l'équipe (inviter, changer le rôle, fixer la période d'intérim, retirer) | Oui | Non | Non | Non |
| Créer, archiver un livre de caisse et **décider qui y accède** | Oui | Non | Non | Non |
| Profil de la radio (nom légal, logo, cachet, signature, mentions) | Oui | Lecture | Non | Non |
| Fixer le taux du jour CDF/USD | Oui | Oui | Non | Non |
| Enregistrer une entrée ou une sortie de caisse (dans les livres auxquels on a accès) | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Modifier ou supprimer une opération | Oui | Oui (tracé dans l'audit) | Non | Non |
| Importer un historique CashBook dans un livre (section 4.5) | Oui | Non | Non | Non |
| Transferts entre livres et changes | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Clôture de caisse : soumettre | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Clôture de caisse : valider | Oui | Oui | Non | Non |
| Créer, modifier et annuler factures, pro forma, devis | Oui | Oui | Non | Non |
| Lire les factures, pro forma et devis, et sortir leur PDF (dès qu'un livre au moins est attribué) | Oui, même sans livre | Oui | Oui | Oui (gardé hors période d'intérim) |
| Répertoire des clients et des articles (dès qu'un livre au moins est attribué), numéros de départ, réglages des documents | Oui, même sans livre | Oui | Non | Non |
| Encaisser une facture non annulée (dans un livre auquel on a accès) | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Annuler un paiement, avec un motif obligatoire (dans un livre auquel on a accès) ; le Directeur et le Chargé des finances en sont avertis | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Accepter un excédent (facture payée en trop) | Oui | Oui | Non | Non |
| Voir les paiements d'une facture (dès qu'un livre au moins est attribué) | Oui, même sans livre | Oui | Oui | Oui (gardé hors période d'intérim) |
| Émettre un reçu (dans un livre auquel on a accès) | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Voir les reçus et sortir leur PDF (dès qu'un livre au moins est attribué) | Oui, même sans livre | Oui | Oui | Oui (gardé hors période d'intérim) |
| Mettre le cachet et les signatures sur le PDF d'une facture, d'une pro forma ou d'un devis | Oui | Oui | Non | Non |
| Mettre le cachet et la signature sur le PDF d'un reçu | Oui | Oui | Oui | Oui (pendant l'intérim) |
| Annuler un reçu | **Seul** : oui ; avec son paiement : comme le paiement | Avec son paiement seulement | Avec son paiement seulement | Avec son paiement seulement (pendant l'intérim) |
| Corriger le numéro d'un reçu | Oui | Oui | Non | Non |
| Retirer un document ou un reçu de la vérification publique, ou l'y rétablir | Oui | Oui | Non | Non |
| Coordonnées publiques de la radio (page de vérification) | Oui | Non | Non | Non |
| Budgets, objectifs, opérations récurrentes | Oui | Oui | Non | Non |
| Créances et dettes (saisie et paiements) | Oui | Oui | Paiements seulement | Paiements seulement (pendant l'intérim) |
| Exports (PDF, Excel, Google Sheets) | Oui | Oui | Non | Non |
| Journal d'audit | Oui | Non | Non | Non |
| Assistant IA | Oui | Oui | Non | Non |
| Accès web par lien | Oui | Oui | Oui | Oui |

Le journal est réservé au Directeur tant qu'il n'est pas filtré par livre : il contient les titres, montants et noms de tous les livres, ce que le Chargé des finances ne doit pas voir sans accès (§4.4).

**Droits sur les documents — [PROPOSITION, D1 du plan 3], en place** : tout membre non révoqué **à qui un livre au moins est attribué** **lit** les documents, anciens compris, et sort leur PDF (le caissier doit retrouver une facture pour l'encaisser) ; seuls le Directeur et le Chargé des finances les créent, les modifient et les annulent. Personne ne les supprime. Un intérimaire hors période ne peut lire ni le logo, ni le cachet, ni les signatures : son PDF sort sans cachet ni signatures, avec le logo de l'application, et l'écran d'une facture, d'une pro forma, d'un devis ou d'un reçu le dit. La ligne « Exports » du tableau concerne les rapports, pas le PDF d'un document.

**Cachet et signatures — [D6 à D8 du plan 5d]**, en place : deux cases, « Mettre le cachet » et « Mettre les signatures », sur l'écran de la facture, de la pro forma, du devis et du reçu. Elles valent pour l'écran ouvert et ne sont pas mémorisées.
- **Factures, pro forma, devis** : le Directeur et le Chargé des finances. Le Caissier, titulaire ou par intérim, n'a pas de case : son PDF sort sans cachet ni signatures.
- **Reçus** : les quatre rôles, sauf l'intérimaire hors période.
- **Limite connue** : l'interdiction sur les factures vient **de l'application**, pas du serveur. Un caissier en activité peut techniquement lire ces images, puisqu'il les met sur les reçus ; une règle ne sait pas à quel PDF servira l'image.

**Droits sur les paiements — [DÉCIDÉ, D1 à D3 du plan 4]** :
- **Encaisser** : n'importe quelle facture non annulée, dans un livre ouvert à la personne. La facture ne désigne pas de livre d'encaissement.
- **Annuler** : « même le caissier peut annuler un paiement, mais cela doit envoyer une notification au directeur et au chargé de finances ». Un Caissier peut donc annuler aussi un paiement encaissé par un autre. L'avertissement est **dans l'application** (§4.11), pas sur le téléphone.
- **Voir** : tout membre non révoqué **à qui un livre au moins est attribué**. Pour un livre qui n'est pas ouvert au lecteur, l'écran écrit « Autre livre » ; l'opération et le solde de ce livre restent illisibles.

**Droits sur les reçus — [D7, D8 et D10 du plan 5]**, en place :
- **Émettre** : quiconque peut encaisser dans ce livre. Un livre archivé n'empêche pas d'émettre un reçu pour de l'argent déjà entré.
- **Annuler avec le paiement** : annuler un paiement annule son reçu dans le même envoi (I9), par quiconque peut annuler ce paiement. **Annuler un reçu seul**, sans toucher au paiement ni à l'entrée de caisse, est réservé au Directeur, avec un motif et une trace au journal.
- **Voir — [DÉCIDÉ]** : tout membre non révoqué **à qui un livre au moins est attribué** voit tous les reçus, car la série est commune. Pour un livre fermé au lecteur, l'écran écrit « Autre livre ».
- **Corriger** : le numéro seulement, avec trace. Pour toute autre erreur, on annule le reçu et on en émet un autre.

**[PROPOSITION]** : ce tableau est ma lecture de ce que fait chaque fonction. **[À DÉCIDER]** : la validation des clôtures par le Chargé des finances, ~~l'accès du caissier aux factures~~ (réglé par D1 du plan 3 : lecture seule), la durée maximale d'un intérim, et la possibilité d'avoir plusieurs caissiers (chacun avec sa caisse).

## 4. Fonctions reprises de LivrePME (toutes conservées)

### 4.1 Compte et équipe
- Connexion par **e-mail et mot de passe**, ou par **numéro de téléphone et mot de passe** (sans SMS : voir section 9), et Google là où il est disponible ; **connexion unique et permanente**, révocable par le Directeur.
- Espace de travail partagé : création, **rejoindre par code**, invitation par e-mail ou par numéro de téléphone avec rôle, annulation d'invitation, acceptation d'invitation.
- Changement de rôle, retrait d'un membre, changement d'espace actif. Maximum 50 membres.
- Profil utilisateur : nom, devise d'affichage (CDF ou USD).
- Politique de confidentialité intégrée et **suppression du compte** (exigence Google Play) : **fait (plan 6e, §4.16)**.

### 4.2 Identité de la radio
- Nom légal (« Radio Télé Communautaire Maniema Libertés — RTC-MALI asbl »), pays, province, ville, **fréquence** (105.1 MHz), slogan, adresse du siège (une ligne par ligne du pied de page), **boîte postale**, **plusieurs téléphones**, **plusieurs adresses e-mail**, site web, RCCM, numéro d'impôt, ID NAT, mention de bas de page, logo.
- **Signataires** : jusqu'à deux signataires, chacun avec nom et fonction (dans les modèles : l'Assistant Financier et le Directeur de la Radio), avec signature ; cachet de la radio.
- Seuils d'alerte de solde bas, en USD et en CDF. **Fait (plan 6c)**, mais **par livre** et non pour toute la radio (D26, §4.11).

### 4.3 Taux de change
- Taux du jour CDF/USD, avec **historique** (qui, quand, note).
- Le taux utilisé est **figé sur chaque opération** ; les soldes se consolident dans la devise d'affichage.
- **Le franc congolais (CDF) est la devise par défaut** (affichage des totaux consolidés comme saisie), l'USD restant un choix en un geste ; le choix de l'utilisateur est mémorisé.

### 4.4 Livres de caisse (plusieurs)
- **Plusieurs livres de caisse** dans la même radio, comme Cashbook : par exemple « Caisse principale », « Studio », « Publicité », « Projet X ». Chaque livre a **ses propres opérations**, son solde en USD et en CDF, sa couleur ; création, modification, archivage.
- Les **quatre types** de LivrePME (Caisse/Banque, Réserve/Épargne, Caisse espèces, Capital/Projets) restent disponibles comme **type de livre**. **[PROPOSITION]** : le « compte » de LivrePME **devient** un livre de caisse ; les deux notions n'en font qu'une.
- **Accès par livre — [DÉCIDÉ]** : **le Directeur choisit qui peut accéder à quel livre**, pour chaque membre, y compris le Chargé des finances. Le Directeur a toujours accès à tous les livres. Un membre ne voit **que** les livres qu'on lui a ouverts : les autres n'apparaissent pas, ni leurs soldes, ni leurs opérations. Exception : les factures, leurs paiements et les reçus sont lisibles par tout membre non révoqué **à qui un livre au moins est attribué**, quel que soit ce livre (D1 du plan 3, D3 du plan 4, D1 à D3 du plan 5d), sans le nom du livre fermé. Les **droits d'un rôle restent les mêmes dans chaque livre** (section 3) ; l'accès décide *où* ils s'appliquent. **[PROPOSITION]** Le **caissier par intérim** reçoit l'accès au livre du caissier absent pendant la période d'intérim fixée, et le perd ensuite. La règle est appliquée **côté serveur** (règles Firestore), pas seulement masquée dans l'écran.
- **Aucun livre attribué — [DÉCIDÉ, plan 5d]**, en place : rejoindre avec un code d'invitation n'ouvre aucune information d'argent. Sauf pour le Directeur, qui voit toujours tout, une personne sans livre ne lit ni livre, ni facture, ni pro forma, ni devis, ni paiement, ni reçu, ni client, ni article : l'accueil lui dit de demander un livre au Directeur. Un livre archivé compte comme un livre attribué. Le taux du jour, le profil de la radio, les réglages et la numérotation restent lisibles : ils ne portent aucun montant de la radio. Une saisie ou un document refusé reste ouvert à son auteur ; recopier le document demande d'avoir de nouveau un livre. La règle est appliquée **côté serveur**. Deux limites :
  - ce que l'appareil avait déjà reçu reste dans son cache jusqu'à la déconnexion ; l'application ne le montre plus ;
  - un livre effacé à la main dans la console laisse son identifiant dans les fiches : la personne compte encore comme ayant un livre. Retirer l'accès dans « Équipe » suffit.
- **Tableau de bord** : solde de chaque livre et **solde consolidé** de tous les livres auxquels l'utilisateur a accès.
- **Opérations entre livres** : déplacer ou copier une opération d'un livre à un autre ; transfert d'argent d'un livre à l'autre (voir 4.6).
  - **Déplacer ou copier — [PROPOSITION, D4]** : réservé aux rôles qui modifient les opérations (Directeur, Chargé des finances) ; jamais proposé au caissier ni à l'intérimaire. La **copie** crée une nouvelle opération dans le livre cible (note « Copie de … »), la pièce jointe suit. Le **déplacement** est une copie puis la suppression de l'originale, tracée dans l'audit (« Déplacée vers … »). Les deux lots ne sont pas atomiques : si le second échoue, l'écran le dit et l'originale reste visible.
- **Rapports** par livre ou consolidés (voir 4.13). Clôture, budgets et récurrences se font **par livre**.

### 4.5 Opérations
- Entrée ou sortie, titre, montant dans la devise d'origine, date, note. **Le franc congolais (CDF) est préchoisi à la saisie** ; l'USD se choisit d'un geste ; la modification garde la devise de l'opération.
- **12 catégories** : Loyer & Locaux, Stock & Achats, Transport & Logistique, Restauration & Mission, Santé & Social, Équipement & Divers, Fournitures, Factures & Taxes, Ventes & Recettes, Prestations, Apport/Financement, Autre. Ces catégories sont à adapter à la radio. **[À DÉCIDER]**
- **Photo de pièce justificative** jointe, avec visionneuse. **Toujours facultative [DÉCIDÉ]** : aucune opération (entrée, sortie, change, transfert, clôture) n'exige une photo, et une règle ne doit jamais la rendre obligatoire.
- Modification et suppression, avec contrôle des droits. Une opération liée à un paiement de facture ne se modifie, ne se supprime, ne se déplace ni ne se copie : on annule le paiement depuis la facture (§7, I9), et le livre le dit. Une entrée de caisse qui a un **reçu actif** ne se modifie, ne se supprime ni ne se déplace : on annule d'abord le reçu, et l'entrée reste bloquée tant que le serveur n'a pas confirmé cette annulation. C'est l'application qui l'empêche, pas le serveur (D12 du plan 5) ; si cela arrive quand même hors ligne, la fiche du reçu affiche « À vérifier ».
- Liste avec recherche et navigation par mois.
- **Import d'un historique CashBook** (fichier CSV exporté), dans un livre non archivé, par le **Directeur seul** ; c'est l'application qui l'impose (D17 du plan 5d). Un aperçu montre d'abord les lignes, les totaux et le solde obtenu. Les lignes partent ensuite une à une, écran ouvert et connecté ; arrêté, l'import se reprend avec le même fichier, sans compter une ligne deux fois. Un fichier douteux (ligne illisible, colonne Balance fausse) est refusé en entier.
  - Montants en francs congolais. Catégories : Carburant → Transport & Logistique, Emprunt → Apport/Financement, Couverture médiatique → Prestations, toute autre → Autre. L'auteur, l'heure et la catégorie d'origine sont dans la note.
  - Toutes les lignes portent le taux du jour de l'import : une équivalence en dollars sur 2023 est indicative.
  - Une ligne dont la date, l'heure, la remarque ou le montant change dans CashBook après l'import revient comme une ligne nouvelle.
  - Une ligne importée se corrige ou se supprime une à une, avec trace ; il n'y a pas d'annulation d'ensemble. Conseil affiché : importer dans un livre neuf, sans solde d'ouverture.

### 4.6 Transferts et changes
- Transfert **entre livres de caisse** ; **change USD ↔ CDF** au taux utilisé, avec les deux montants.
- **Transfert en deux étapes — [PROPOSITION, D1]** : l'**envoi** (sortie dans le livre source, transfert « envoyé ») puis la **réception** (entrée dans le livre destination, transfert « reçu »). Tant que rien n'est reçu, l'argent est **« en transit »** : il n'est dans aucun solde et s'affiche à part, par devise. Quand la même personne a accès aux deux livres, l'écran enchaîne les deux lots. Le plafond de lectures des règles interdit un lot à deux livres.
- **Change — [PROPOSITION, D2]** : une seule opération de sorte « change » dans un seul livre, avec les deux montants saisis et le taux effectif affiché. Elle se supprime (écriture inverse) mais ne se modifie pas. Une opération liée à un transfert n'est ni modifiable ni supprimable isolément : on annule le transfert.
- **Annuler un transfert « envoyé » — [PROPOSITION, D3]** : Directeur ou Chargé des finances ; l'argent revient dans le livre source par une entrée inverse. La trace est double, dans le même lot : une entrée d'audit `transferCancelled` et, sur le transfert lui-même, qui et quand (`cancelledByUid`, `cancelledByName`, `cancelledAtMs`). Un transfert déjà reçu ne s'annule pas : on fait un transfert inverse. Un transfert vers un livre archivé ou fermé à tous reste « en transit » et peut être annulé.
- **Hors ligne — [PROPOSITION, D6]** : seules les créations d'opérations (saisies, jambes de transfert, paiements de factures et leurs annulations) entrent dans la file durable de l'appareil. Une saisie refusée à la synchronisation, même après un redémarrage, est signalée par un bandeau et listée dans « saisies refusées ». Le nom écrit sur une opération, un transfert, une clôture, un taux ou une entrée d'audit doit être celui de la fiche du membre au moment où le serveur reçoit l'écriture : une saisie faite hors ligne **avant** que la personne change son propre nom est donc refusée, et listée dans « saisies refusées ».
- **Délai de grâce de l'intérim — [DÉCIDÉ, D4 du plan 4]**, à la place de « aucune période de grâce » : « jusqu'à ce que le dernier élément sera synchronisé ». Le serveur ne peut pas savoir que la file d'un téléphone est vide ; la borne est donc un **délai après la fin de la période**, propre à chaque intérim : le Directeur le choisit avec la période, dès l'invitation, de **0 à 30 jours**, **7 par défaut** (plan 4c). Une fiche ou une invitation d'avant ce choix vaut 7 jours. Avant cette borne, une saisie faite pendant la période est acceptée ; après, elle est refusée et montrée à son auteur. Une saisie faite après la fin est toujours refusée. Cela vaut pour les opérations, changes, photos, envois et réceptions de transfert, soumissions de clôture, paiements et annulations de paiement. Tant que des saisies attendent, l'accueil de l'intérimaire donne leur nombre et la date limite, après la fin de sa période. Avec un délai de 0 jour, il le dit **pendant** la période : ce qui attend encore à la fin est refusé.
  - **Limite** : l'heure de saisie est celle de l'appareil. Un intérimaire qui recule l'horloge de son téléphone pourrait encore saisir pendant toute la durée de **ce** délai, donc jusqu'à 30 jours si le Directeur en a choisi 30. **Révoquer** le membre coupe tout de suite, saisies en attente comprises.
  - **Changer le délai ne rejoue rien** : l'allonger n'envoie pas de nouveau une saisie déjà refusée ; le raccourcir peut faire refuser des saisies en attente.

### 4.7 Clôture de caisse
- Montant attendu et montant compté, en USD et en CDF ; **écart** calculé ; détail des billets ; note.
- Statut « soumis » puis **validation** par un responsable ; suppression. La **validation** et la **suppression** sont tracées dans l'audit ; la **soumission** ne l'est pas (un caissier ne peut pas écrire dans l'audit) : la clôture porte elle-même qui l'a soumise, quand, et si c'était en intérim, sans changement possible ensuite.
- **Clôture — [PROPOSITION, D5]** : un document par livre, qui **ne change aucun solde** ; l'écart n'est jamais régularisé automatiquement. Le valideur (Directeur ou Chargé des finances ayant accès au livre) est **un autre membre** que celui qui soumet, sauf le Directeur. Une clôture validée ne se supprime plus. À la validation, le **solde réel** du livre est enregistré à côté de la valeur « attendue » saisie, pour qu'un « attendu » trafiqué se voie ; la validation est refusée si le solde a bougé entre-temps.

### 4.8 Créances et dettes — **fait (plans 4 et 6b ; rappels : plan 6d, §4.15)**
- **Fait** : une facture non réglée est une créance ; elle apparaît d'elle-même dans « À encaisser » (§5.4). Ce qui suit concerne les créances et dettes **sans facture**.
- **À encaisser** (client) et **à payer** (fournisseur) : tiers, téléphone, devise, montant, échéance, description.
- **Paiements partiels** ; reste à payer calculé ; statut ouvert/soldé.
- **Reçu de paiement PDF** partageable (déjà dans LivrePME, pour les paiements de créances et dettes). **Fait** pour les remboursements reçus, depuis la fiche de la dette ; un remboursement versé par la radio n'a pas de reçu.
- Depuis l'accueil, « Pilotage », « Dettes et créances » : reste total par devise, retards d'abord, dettes classées à la demande.
- **Fiche d'un tiers** : dans « Clients, tiers et articles », un appui sur un tiers ouvre sa fiche (le crayon le modifie) : coordonnées, factures avec leur reste, pro forma et devis, dettes, et montants dus par devise. Réservée à qui a le répertoire et un livre au moins.
  - Un document ou une dette saisi sans choisir le tiers dans la liste n'y est pas, et la fiche le dit.
  - À partir de 100 documents, seuls les 100 derniers sont montrés, sans aucun total.
  - Hors ligne, ou si une lecture n'est pas confirmée, les montants sont « à confirmer » ; si une lecture échoue, aucun total n'est donné.
- **Décisions du plan 6b — [PROPOSITION]** :
  - **D11** : une dette appartient à un livre ; seuls ceux qui ont ce livre la voient, y compris dans la fiche d'un tiers.
  - **D12** : créer une dette ne bouge pas la caisse ; l'argent prêté ou reçu se saisit comme une opération.
  - **D13, D14** : le montant remboursé est la somme des opérations rattachées, actives, dans la devise de la dette ; il n'est stocké nulle part. Corriger ou supprimer l'opération corrige la dette.
  - **D15** : dépasser le reste est refusé par l'application, pas par le serveur ; deux appareils hors ligne peuvent dépasser, et la dette s'affiche « Remboursée en trop ».
  - **D16** : créer, corriger, annuler, classer : Directeur et Chargé des finances. Rembourser : aussi le Caissier, et l'intérimaire en période.
  - **D17** : un remboursement n'écrit rien dans le journal, car un Caissier ne peut pas y écrire ; l'opération garde qui et quand. Corriger ou annuler une dette s'écrit au journal.
  - **D18** : déplacer l'opération d'un remboursement vers un autre livre la détache de la dette ; l'écran prévient.

### 4.9 Opérations récurrentes — **fait (plan 6c ; rappels : plan 6d, §4.15)**
- Hebdomadaire, mensuelle, trimestrielle ; activer/suspendre ; **valider l'occurrence échue** pour créer l'opération ; suppression.
- Depuis l'accueil, « Pilotage », « Récurrences », livre par livre, avec le nombre d'échéances à valider. Réservé au Directeur et au Chargé des finances.
- Les échéances oubliées se traitent **une par une, dans l'ordre** : valider, ou passer. Reprendre une récurrence suspendue demande ce qu'il faut faire des échéances manquées.
- **Décisions du plan 6c — [PROPOSITION]** :
  - **D23** : une échéance validée s'enregistre à la date du jour ; le montant et la date se modifient avant. Rien ne s'enregistre tout seul. La note de l'opération garde la date de l'échéance.
  - **D24** : les échéances se comptent depuis la date de départ : le 31 donne le 28 février, puis le 31 mars.
  - **Départ et fréquence figés** dès la première échéance traitée, sinon une même échéance pourrait être payée deux fois. Pour changer de rythme : suspendre, puis créer une autre récurrence.
  - **Pas de doublon** : l'opération a un identifiant calculé. Validée sur deux appareils, même hors ligne, l'échéance n'est enregistrée qu'une fois, et le second appareil lit « Cette échéance était déjà enregistrée. »
  - Une échéance ne se valide pas tant qu'une correction de la même récurrence, faite sur cet appareil, attend le serveur.
  - **Échéance pas encore confirmée : ni modifiable, ni déplaçable, ni supprimable.** Son identifiant est le même sur tous les appareils : si un collègue a validé la même échéance avant, notre création est refusée, mais la correction partie derrière elle toucherait la sienne. L'application la refuse donc jusqu'à la réponse du serveur, même après un redémarrage, et le dit. La copier vers un autre livre, ou lui émettre un reçu, reste possible : la copie a son propre identifiant, et le serveur n'accepte le reçu que s'il correspond à l'opération enregistrée.
- **Limites connues** :
  - au-delà de 24 échéances en retard, l'écran dit « 24 ou plus » ;
  - une validation partie hors ligne passe même si un collègue a, entre-temps, suspendu la récurrence ou changé son montant : l'application l'empêche quand elle le sait, pas le serveur ;
  - après un redémarrage hors ligne, une récurrence déjà corrigée une fois attend la connexion pour être validée ;
  - passer, suspendre ou corriger hors ligne : un refus reçu après la fermeture de l'application n'est pas signalé ;
  - sur un appareil partagé, deux personnes qui valident la même échéance hors ligne n'ont qu'une ligne dans la file d'attente : celle de la seconde ;
  - le nombre de l'accueil n'est pas recompté à minuit, mais au prochain changement affiché.

### 4.10 Budgets et objectifs — **fait (plan 6c)**
- Budget par catégorie et par devise, avec jauge de consommation.
- Objectifs d'épargne : cible, montant mis de côté, apports.
- Depuis l'accueil, « Pilotage », « Budgets » et « Objectifs », livre par livre. Réservés au Directeur et au Chargé des finances. Dans un livre archivé, ils se lisent seulement.
- **Décisions du plan 6c — [PROPOSITION]** :
  - **D19** : un budget vaut pour un livre, un mois, une catégorie et une devise. « Reprendre le mois précédent » recopie ceux qui manquent, sans rien écraser ; il faut une connexion.
  - **D20** : le dépensé est la somme des sorties actives du mois, remboursements de dettes compris, sans transferts ni changes. **L'annulation d'un paiement de facture n'est pas une dépense** : elle rend une recette.
  - **D21** : la jauge prévient dès 80 %, puis au dépassement ; elle n'empêche aucune dépense.
  - **D22** : un apport à un objectif **ne bouge pas la caisse** : il réserve une part du solde. L'écran montre « Mis de côté » et « Disponible », qui peut devenir négatif ; l'application demande alors une confirmation. Archiver un objectif rend son montant disponible.
  - **D25** : budgets, objectifs et récurrences n'écrivent rien au journal (§4.12).
- **Limites connues** :
  - **chaque ouverture de la page « Objectifs » lit tous les apports et retraits du livre**, objectifs archivés compris : le coût en lectures grandit avec l'historique ;
  - deux personnes qui fixent le même budget, ou corrigent la même valeur d'un objectif, en même temps : la dernière reçue gagne, sans avertissement ;
  - deux retraits hors ligne sur deux appareils peuvent dépasser le montant mis de côté ; l'objectif s'affiche alors « à examiner » ;
  - si le montant mis de côté n'est pas connu, un apport inférieur au solde part sans question ;
  - un seul mouvement illisible rend tous les objectifs du livre « à confirmer » ;
  - un refus reçu après la fermeture de l'application n'est pas signalé, et l'écran le dit.

### 4.11 Tableau de bord
- Solde consolidé, indicateurs, répartition des dépenses, **comparaison mensuelle** (graphique), **alertes intelligentes** (trésorerie basse, échéances, récurrences à valider).
- **Fait (plan 4)** : l'accueil réunit les soldes des livres et les chiffres des factures (§5.4), et affiche ces alertes, chacune ouvrant la page concernée :

| Alerte | Qui la voit |
|---|---|
| Paiements annulés à voir | Directeur, Chargé des finances |
| Factures à examiner, **une ligne par facture** : annulée avec un paiement (en premier) | Tous |
| Factures à examiner, à la suite : payée en trop ; paiement imputé dans une autre devise ; paiement à écart de taux (plus de 5 % du taux du jour enregistré) | Directeur, Chargé des finances |
| Factures en retard, avec le montant | Ceux qui peuvent encaisser |
| Devis expirés | Tous |
| Clôtures à valider, par livre | Ceux qui peuvent les valider |

- **Factures à examiner — [DÉCIDÉ, plan 4c]** : chaque ligne donne le numéro, le total, le client et **tous** les motifs de la facture, et ouvre la facture. L'accueil en montre **cinq** au plus, puis « Voir tout », qui ouvre la page « Factures à examiner ». La facture annulée qui garde un paiement passe en premier : son argent est dans la caisse pour une facture qui n'existe plus.
- **Écart de taux déjà vu — [DÉCIDÉ, plan 4c]** : sur la fiche de la facture, le Directeur ou le Chargé des finances marque l'écart comme vu ; l'accueil n'en parle plus. « Vu » est retenu **par personne et par appareil** : l'autre responsable, ou la même personne sur un autre appareil, garde son alerte. L'écart reste écrit sur la ligne du paiement, un lien de l'accueil rouvre les écarts vus, et « Signaler à nouveau » rallume l'alerte. Au plus 300 marques ; une marque s'efface après 30 jours si son paiement n'est plus parmi les factures chargées.
- **Paiements annulés — [DÉCIDÉ, D1 du plan 4]** : un bouton **permanent** à l'accueil, « Voir les paiements annulés », ouvre leur page pour le Directeur et le Chargé des finances, même sans nouvelle annulation (plan 4c). L'alerte, avec une pastille sur l'onglet, mène à la même page, qui dit qui a annulé, quand, combien, sur quelle facture et pour quel motif. Elle couvre les **30 derniers jours** et les **300 annulations les plus récentes** ; à 300, l'application écrit « Au moins … ». Les plus anciennes restent sur la fiche de leur facture. « Vu » est retenu **par personne et par appareil** ; on n'est pas averti de ses propres annulations. La date retenue pour l'alerte est celle du **serveur** : une horloge fausse ne la cache pas.
- **Ces alertes se voient seulement dans l'application ouverte et connectée** : l'offre gratuite n'a pas de serveur pour prévenir un téléphone éteint ou une application fermée. Les rappels que l'appareil programme lui-même (plan 6d, §4.15) couvrent les échéances et les soldes bas, pas ces alertes-ci.
- **Solde bas et échéances — fait (plan 6c)** : deux alertes de plus à l'accueil.

| Alerte | Qui la voit |
|---|---|
| Solde passé **sous** son seuil, une ligne par livre et par devise ; ouvre le livre | Toute personne qui a ce livre |
| Échéances à valider, une ligne par livre ; ouvre les récurrences de ce livre | Directeur, Chargé des finances |

  - **D26 — [PROPOSITION]** : les seuils se fixent par livre et par devise, dans le formulaire du livre, par le Directeur. Seuls ceux qui ont le livre les lisent. Un livre archivé n'alerte jamais.
  - Ce que le serveur n'a pas confirmé est suivi de « à confirmer ». Si une lecture échoue, l'accueil dit que des alertes n'ont pas pu être vérifiées.
  - **Limites connues** : deux personnes qui changent le même seuil en même temps, la dernière reçue gagne ; sur Android, les seuils d'un livre à peine créé hors ligne peuvent être refusés s'ils arrivent avant lui ; la liste des livres, les rapports et les totaux des dettes ne signalent pas encore, pour un membre autre que le Directeur, un livre dont la lecture a échoué.
- **Analyse — fait (plan 6c)** : depuis l'accueil, « Pilotage », « Analyse », pour un livre et un mois. Réservée au Directeur et au Chargé des finances, comme les rapports.
  - Budgets dépassés du mois, dans toutes les devises ; dépenses par catégorie (cinq, puis « Autres catégories ») ; entrées et sorties du mois et des cinq mois d'avant, en barres, une devise à la fois. Chaque montant est aussi écrit.
  - **D27 — [PROPOSITION]** : elle se lit **à la demande** ; l'accueil garde les soldes et les alertes. La charger à l'accueil coûterait plusieurs centaines de lectures par ouverture, sur les 50 000 du jour. Mêmes confirmations que les rapports au-delà de 12 mois en arrière ou de 3 000 opérations (D1 et D7 du plan 6a).
  - **Paiement de facture annulé** : ni son entrée ni la sortie qui la rend ne comptent, même s'il est annulé un autre mois. Les barres diffèrent donc du rapport de caisse, qui montre les deux mouvements ; l'écran l'explique. Annuler un paiement change ainsi un mois déjà analysé.
  - Sans confirmation du serveur, l'analyse est dite incomplète, et un zéro s'écrit « à confirmer ».

### 4.12 Journal d'audit
- Toute action sensible est tracée : qui, quand, quoi (clôtures, corrections et annulations de dettes, profil de l'organisation, lancement d'un import CashBook, etc.).
- **Exception — [PROPOSITION, D12 du plan 4]** : les **paiements de factures** n'écrivent rien dans le journal, quel que soit le rôle, car un Caissier ne peut pas y écrire. Le paiement porte lui-même, sans changement possible, qui l'a encaissé, qui l'a annulé, quand, pourquoi, et si c'était en intérim ; un excédent accepté garde qui l'a accepté et quand. La fiche de la facture montre tout cela.
- **Même exception pour les reçus — [PROPOSITION, D9 du plan 5]** : émettre un reçu, ou l'annuler avec son paiement, n'écrit rien dans le journal ; le reçu garde lui-même ces traces. Annuler un reçu seul, corriger son numéro, retirer une fiche de la vérification ou l'y rétablir s'écrivent dans le journal (I8).
- **Budgets, objectifs, récurrences et seuils — [PROPOSITION, D25 du plan 6c]** : rien au journal ; chacun porte son dernier auteur et l'heure. L'opération créée par une échéance garde qui l'a validée et quand.

### 4.13 Rapports et exports — **fait (plan 6a)**, sauf la création en ligne d'une feuille Google Sheets
- Depuis l'accueil, « Pilotage », « Rapports » : pour un livre ou pour « Tous mes livres » (archivés compris). Réservé au Directeur et au Chargé des finances, dans les livres qui leur sont ouverts.
- Périodes : jour, mois, année, personnalisée.
- Formats : **PDF** (avec en-tête de la radio), **Excel (.xlsx)**, proposé d'abord et conseillé aussi pour **Google Sheets**, et **CSV** (point-virgule et virgule décimale, pour Excel en français). *La création en ligne d'une feuille Google Sheets n'est pas faite.* Les trois formats portent les mêmes chiffres.
- Partage par les moyens de l'appareil, ou enregistrement. Si le navigateur ne sait pas partager, le fichier est téléchargé, et l'écran le dit.
- **Rapport de caisse** : solde d'ouverture, entrées, sorties, transferts, changes, solde de clôture, puis les opérations. **Factures et reçus** : rapport séparé, pour toute la radio, car la série est commune (I7, D9).
- **Décisions du plan 6a — [PROPOSITION]** :
  - **D1** : le solde d'ouverture se calcule depuis le solde actuel, en retirant les opérations datées du début de la période ou d'après. Aucun solde passé n'est stocké : un ancien rapport relit tout ce qui suit, et au-delà de 12 mois l'écran le demande d'abord (**D7**). Avant de lire, le serveur compte les opérations : au-delà de 3 000, l'écran demande aussi une confirmation, avec leur nombre, car la limite gratuite du jour est commune à toute la radio. Limite atteinte : l'écran le dit et renvoie au lendemain.
  - **D2** : une opération corrigée ou supprimée après coup change un rapport déjà sorti ; le PDF, les feuilles Excel, le CSV et le nom du fichier portent la date de lecture. Le nom dit aussi le livre (ou `tous`) et `incomplet` s'il y a lieu.
  - **D3, D4** : transferts et changes à part, jamais dans « Entrées » ni « Sorties » ; USD et CDF côte à côte, sans total converti.
  - **D5, D6** : les opérations supprimées sont absentes, leur nombre est dit en note ; un remboursement de facture est une sortie.
  - **D10** : le droit d'exporter est appliqué par l'application, pas par le serveur : un caissier peut déjà lire son livre.
- **Rapport incomplet** : hors ligne, ou si le livre change pendant la lecture, le rapport le dit à l'écran et dans le fichier, au bas de chaque page du PDF compris, et prévient que les soldes de caisse peuvent être faux ; il n'écrit jamais « aucune » quand il ne sait pas.
- **Total de plusieurs livres** : titré « TOTAL DES N LIVRES », car un membre n'a pas toujours tous les livres. Dans Excel et le CSV, les pièces annulées ont leurs propres colonnes de montants : additionner une colonne redonne le total écrit.
- **Limite connue** : avec plusieurs livres, un transfert fait pendant la lecture peut n'apparaître que d'un côté.

### 4.14 Assistant financier (IA)
- Analyse des finances du tableau de bord par Gemini, réponse en flux, avec modèle de secours en cas d'échec ou de lenteur.

### 4.15 Sécurité et fonctionnement
- **Verrouillage par code et empreinte — fait (plan 6d)**, dans « Réglages » (l'engrenage de l'accueil). Décisions — **[PROPOSITION]** :
  - **D28** : le code est **facultatif**, choisi par chaque personne sur chaque appareil.
  - **D29** : **6 chiffres**, gardés hachés avec un sel dans la mémoire de l'application. Il arrête un curieux, pas quelqu'un qui copie les fichiers d'un appareil volé et déverrouillé ; l'écran le dit. La sauvegarde Android de l'application, quand elle est active, contient ce code haché.
  - **D30** : après 5 erreurs, attente de 30 secondes, doublée à chaque erreur, 15 minutes au plus. Jamais d'effacement automatique.
  - **D31** : « Code oublié » déconnecte, avec la question habituelle sur les saisies non envoyées ; on revient par son mot de passe. Le code n'est retiré qu'une fois la déconnexion réussie.
  - **D32** : code demandé à l'ouverture, puis après **1 minute** hors de l'application. Sur ordinateur et dans un navigateur, une fenêtre laissée **visible** ne se verrouille pas, même sans le focus.
  - **Empreinte** : facultative, en plus du code, sur Android et Mac. Toute empreinte enregistrée sur l'appareil ouvre l'application, même celle d'une autre personne ; l'écran le dit. Pas de Windows Hello.
  - Tant qu'un code est actif, Android cache l'application dans la liste des applications ouvertes ; avant Android 13, les captures d'écran sont aussi bloquées.
- **Rappels en notification — fait (plan 6d)** : factures à échéance ou en retard, dettes et créances à échéance, récurrences à valider, soldes bas. Chacun ne reçoit que ce que ses droits et ses livres lui montrent. C'est l'appareil qui les programme, pour les 30 prochains jours : aucun serveur n'est nécessaire. Décisions — **[PROPOSITION]** :
  - **D33** : **éteints par défaut**, activés par chaque personne sur chaque appareil ; l'autorisation n'est demandée qu'à ce moment. Une notification ne donne **ni montant ni nom**.
  - **D34** : vers **8 h**, à l'heure de l'appareil. Sans alarme exacte : l'heure peut glisser. Un téléphone éteint affiche ses rappels au rallumage : une échéance ou un retard y porte donc sa **date** (« 2 factures à échéance le 3 janvier. »), jamais « aujourd'hui ».
  - **D35** : ils datent de la dernière ouverture avec une connexion. Une facture payée depuis un autre appareil peut donc encore être rappelée.
  - **D36** : un **paiement annulé** reste une alerte dans l'application (§4.11) : le rappeler demanderait un serveur.
  - **Recalcul** à l'ouverture et au retour dans l'application, au plus toutes les **6 heures** ; après un échec, au plus tous les quarts d'heure ; tout de suite si les droits ou les livres changent. Chaque calcul remplace tous les rappels.
  - **Retirés** à la déconnexion, à la révocation, à la perte du dernier livre et quand une autre personne se connecte. Si l'appareil refuse de les retirer, l'application réessaie à l'ouverture suivante. Un appareil resté hors ligne garde les siens jusqu'à sa prochaine synchronisation (§9).
  - **Limites connues** : seules les factures parmi les **150 documents les plus récents** sont rappelées, une facture impayée plus ancienne ne l'est pas. **Une seule donnée illisible** (un document, par exemple) empêche tout recalcul. « Réglages » dit la date du dernier calcul, ou que le calcul n'a pas pu se faire, et ne donne jamais dans ce cas les rappels pour actifs.

| Appareil | Code | Empreinte | Rappels |
|---|---|---|---|
| Android | oui | oui | oui |
| Mac | oui | oui (Touch ID) | oui ; à essayer, l'application n'étant pas signée par Apple |
| Windows | oui ; compilé, jamais essayé sur un poste ordinaire (plan 7) | non | non |
| Navigateur | oui | non | non |

- **Déconnexion** : pendant l'effacement, l'écran n'affiche plus que « Déconnexion en cours… » et un indicateur.
- **Hors ligne** : les écritures sont conservées localement puis synchronisées ; bandeau d'état de connexion.
- Règles de sécurité serveur par espace de travail et par rôle (règles Firestore, test fourni).

### 4.16 Sauvegarde, confidentialité et suppression du compte — **fait (plan 6e)**

Décisions D37 à D45 du plan 6e — **[PROPOSITION]**.

- **Sauvegarder** (« Réglages », Directeur seul, D37) : toutes les données de l'espace dans un fichier JSON, avec le nombre de lectures annoncé avant de commencer. Les photos de reçus sont facultatives ; les invitations n'y sont **jamais** (D39). N'y sont pas non plus : les fiches de vérification publique et les coordonnées de la page publique.
  - Le fichier **n'est pas chiffré** (D38) : l'écran dit de le garder en lieu sûr.
  - Une copie incomplète est refusée : le serveur compte les données avant et après la lecture.
  - Une **empreinte couvre tout le fichier** (date, auteur, options, comptes et données) : un fichier modifié ou abîmé est refusé à l'ouverture. Ce n'est pas une signature : quelqu'un qui la recalcule peut fabriquer un faux.
- **Consulter une sauvegarde** : le contenu du fichier se lit et s'exporte en Excel, sans rien écrire sur le serveur ; les quantités et les prix des lignes de facture y sont en décimales. Un tableau de plus de 1 048 576 lignes ou 16 384 colonnes, limites d'Excel, est refusé avec un message.
- **Restaurer un livre** : dans un **nouveau livre** « … (restauré) », jamais par-dessus l'ancien (D40). Une restauration interrompue se reprend sans doublon ; la reprendre avec une sauvegarde d'une autre date demande confirmation. Au plus 9 000 lignes à la fois, à cause du quota gratuit ; le solde est comparé à la fin.
- **Ajouter ce qui manque** : clients, articles, réglages des documents et profil, jamais remplacés (D41).
- **Pas remis en place** (D42) : factures, paiements, reçus, clôtures, dettes, budgets et journal se consultent et s'exportent seulement.
- **Fond transparent** du cachet et des signatures (D43) : §5.7.
- **Confidentialité** : la page se lit dans « Réglages » et, sans connexion, à l'adresse `/confidentialite.html`. Le texte est à relire par la radio.
- **Supprimer son compte** (D44) : chaque membre, dans « Réglages ». Il faut une connexion, son mot de passe et le mot `SUPPRIMER`. Des saisies non envoyées ou refusées font d'abord poser la question. Puis, dans l'ordre : mot de passe vérifié, fiche de membre supprimée, compte supprimé, données effacées de l'appareil, code et rappels retirés.
  - Les saisies et documents que l'appareil gardait pour cette personne (non envoyés ou refusés) sont **effacés aussi**, ceux des autres personnes restent. Si l'appareil refuse, l'écran le dit et propose de réessayer. À la simple déconnexion, ils restent, comme avant.
  - Son **nom reste** sur les écritures et dans le journal.
  - Un mot de passe faux ne supprime rien. Si la suppression s'arrête après la fiche, l'écran le dit ; à la connexion suivante, l'application propose de la finir.
  - Une personne **révoquée** ne peut pas supprimer sa fiche elle-même, et les règles du serveur le refusent : elle écrit à l'adresse de contact. Un intérimaire dont la période est finie le peut.
  - Une **invitation oubliée** à la même adresse ne doit pas faire revenir quelqu'un : §9, « Révocation ».
  - Le **Directeur ne peut pas** se supprimer (D45), et les règles du serveur le refusent aussi : l'espace n'aurait plus de responsable. L'écran donne l'adresse à contacter.

## 5. Fonctions reprises de MPS Invoices (toutes conservées)

> **État au 28 décembre 2026.** Le plan 3 a construit les documents (5.1 à 5.4 et une partie de 5.7) ; le plan 4 y a ajouté les paiements, l'échéance, « À encaisser » et l'accueil unique ; le plan 5, les reçus, le code QR et la page publique de vérification. Le plan 6a a ensuite construit les rapports et leurs exports (§4.13), le plan 6b les dettes et créances sans facture (§4.8), le plan 6c les budgets, objectifs, récurrences, alertes et l'analyse (§4.9 à 4.11), le plan 6d le verrouillage et les rappels sur l'appareil (§4.15), et le plan 6e la sauvegarde, la confidentialité et la suppression du compte (§4.16). **Publication** : le 27 décembre 2026, l'application web et les règles de sécurité de la version 0.3.0 ont été publiées (jusqu'au plan 6b compris : retours d'essai, rapports, dettes). Les applications Android et Mac déjà installées sont plus anciennes. Les plans 6c (version 0.4.0), 6d (version 0.5.0), 6e (version 0.6.0) et 7 (version 0.9.0) ne sont pas publiés. Reste : l'assistant de saisie (plan 6). Les installateurs, l'avis de mise à jour et les rapports de plantage sont construits (plan 7, §5.8), mais aucun n'a été essayé sur un appareil de la radio. Sauf mention contraire, les décisions D1 à D10 citées dans cette section sont celles **du plan 3** (à ne pas confondre avec D1 à D6 du plan 2b, en 4.4 à 4.7, ni avec celles des plans 4 et 5, toujours signalées) ; voir `docs/superpowers/plans/2026-12-22-03-bilan-decisions.md`, `docs/superpowers/plans/2026-12-23-04b-bilan-decisions.md` et `docs/superpowers/plans/2026-12-24-05b-bilan-decisions.md`.

### 5.1 Documents — **fait (plans 3, 4 et 5)**
- Trois types : **Facture**, **Facture pro forma**, **Devis / État de besoin**.
- Champs : client, date au choix, numéro proposé automatiquement et modifiable, lignes **Qté / Désignation / Prix unitaire**, P.T de chaque ligne et total calculés en direct.
- Quantité avec unité (`150 kg`, `2,5 m`) ; devise USD ou CDF par document ; **remise** facultative (Sous-total / Remise / Total) ; **montant en lettres** facultatif ; mention libre sous le tableau.
- Devis : titre libre (par défaut « ÉTAT DE BESOIN »), objet, phrase d'introduction, client facultatif, **rubriques A, B…** avec sous-totaux et « TOTAL GÉNÉRAL », date de validité (« Expiré » signalé).
- Numérotation **séparée par type**, numéro déjà utilisé refusé, détection des numéros en double entre appareils.
- Les montants sont stockés en entiers (centimes) : jamais d'erreur d'arrondi.
- **Plafonds** : 100 lignes par document, 26 rubriques par devis (A à Z), désignation 300 caractères, unité 20, nom de client 120, numéro 60, mention libre 500, titre 120, objet 300, introduction 500, nom de rubrique 120. Un montant ne dépasse pas 1 000 000 000 (USD ou CDF).
- **Remise** : sur la facture et la pro forma seulement, pas sur le devis. Le montant unique d'acompte du plan 3 (D6) a disparu : la **liste des paiements** le remplace (§5.3).
- **Échéance** : facultative, sur la facture seulement, jamais avant la date de la facture. Sans elle, la facture est due **30 jours** après sa date (D6 du plan 4).
- **Conditions — [D19 du plan 5]** : trois champs facultatifs, sur les trois types : **acompte demandé**, **délai d'exécution**, **garantie**. Ce sont des textes de 120 caractères au plus. Remplis, ils sont imprimés sur le PDF et montrés par la page de vérification ; vides, rien n'apparaît. L'acompte est une condition écrite, **pas un paiement** : il ne change ni le total ni le reste à payer. Dupliquer ou transformer un document reprend ses conditions.
- **Après un paiement** (D10 du plan 4) : le total de la facture reste modifiable et le reste à payer se recalcule ; la **devise** ne change plus à l'écran. Une facture dont les paiements n'ont pas pu être chargés ne se modifie pas tant qu'aucun paiement actif n'est connu de l'appareil.
- **Annuler, jamais supprimer — [PROPOSITION, D2 du plan 3]** : un document annulé garde son numéro, reste lisible et exportable (son PDF porte « ANNULÉE », ou « ANNULÉ » pour un devis), ne compte plus dans les totaux et ne peut plus être modifié, copié ni transformé. L'annulation est définitive. Une facture qui a un paiement actif ne s'annule pas à l'écran : il faut d'abord annuler le paiement. Si les deux se croisent hors ligne, l'alerte « Facture annulée avec un paiement » le montre. Les clients et les articles, eux, se suppriment du répertoire sans toucher aux documents déjà émis.
- **Ce que le serveur contrôle — [PROPOSITION, D3 du plan 3]** : qui écrit, la forme du document, le nombre de lignes et le plafond du total ; il ne vérifie pas chaque ligne. C'est l'application qui recalcule le total et refuse un document dont le total ne correspond pas.
- **Hors ligne, documents refusés — [DÉCIDÉ, D10 du plan 3]** : un document créé ou modifié est gardé en entier sur l'appareil jusqu'à la réponse du serveur. S'il est refusé, il apparaît dans « Documents refusés » avec la raison, reste lisible, se sort en PDF (marqué « BROUILLON », sans cachet ni signatures), et ne disparaît que lorsque son auteur le ferme. Une création ou une modification refusée peut être recopiée dans un nouveau document.

### 5.2 PDF — **fait (plans 3 et 4)**
- PDF A4 **fidèle aux modèles** de la radio : en-tête (logo, encadré légal), tableau, total, mention « POUR … », signature et cachet, nom et fonction du signataire.
- Plusieurs pages : logo et encadré légal sur la première page seulement, titres de colonnes répétés, pagination.
- **Aperçu brouillon** filigrané « BROUILLON », sans cachet ni signature, non enregistré.
- Aperçu en direct à côté du formulaire sur grand écran.
- Partager, imprimer, enregistrer.
- **Format A4 — [PROPOSITION, D9 du plan 3]**, alors que le modèle fourni est au format Letter.
- **Cachet et signatures** : au choix, par deux cases au-dessus de l'aperçu, qui les suit (qui peut les cocher : §3). Au départ, elles sont cochées dans l'application installée et décochées sur le web. Les noms et fonctions des signataires restent toujours. Un document **annulé**, un **brouillon** et un reçu **provisoire** n'en portent **jamais**. Un document que le serveur n'a pas (disparu, ou création refusée) sort « BROUILLON ». Une modification refusée ne change rien au document que le serveur confirme.
- **Version web** : cachet et signatures **absents du code et des fichiers publics** de la version web ; téléchargés, après connexion, seulement quand la personne coche « Mettre le cachet » ou « Mettre les signatures » (ou ouvre le profil de la radio, pour qui en a le droit) ; effacés du navigateur à la déconnexion, tous onglets fermés. L'aperçu à l'écran y demande une connexion.
- **Paiements sur la facture (plan 4)** : après le total, les **5 derniers paiements** (date, mode, et montant reçu s'il est dans l'autre devise), les précédents réunis en une ligne, puis le **reste à payer**. L'échéance est imprimée si la facture en porte une. Une facture sans paiement garde la présentation du modèle.
  - **Jamais imprimés** : les paiements annulés (D14 du plan 4) et un excédent encore à examiner. Un excédent accepté s'imprime « Trop-perçu (avoir) ». Un paiement imputé dans une autre devise que la facture s'imprime sur une ligne à part, « non déduit du reste » ; que la radio doive le vérifier est une question interne, qui n'est pas imprimée.
  - **Paiements non confirmés** : le PDF sort sans les paiements ni le reste à payer, et l'application le dit avant l'export. La facture porte alors « Paiements non joints à cette copie. », comme un brouillon ou la copie d'une facture refusée. Un paiement que le serveur n'a pas encore accepté compte comme non confirmé : il n'est jamais imprimé.
- **Logo manquant (plan 6a)** : quand une case est cochée et que le serveur confirme qu'aucun logo n'est enregistré, l'écran dit que celui de l'application sera imprimé.
- **PDF incomplet** : si le profil, une image cochée (cachet, signatures) ou les réglages n'ont pas pu être lus, l'application le dit avant l'export et propose « Réessayer » ou « Exporter quand même ».

### 5.3 Cycle de vie et paiements — **fait (plans 3 et 4)**
- Statuts : pro forma et devis Envoyé ⇄ Accepté, à la main. L'état d'une facture **se calcule** à partir de ses paiements et ne se bascule plus à la main (D9 du plan 4) : **En attente**, **Partiellement payée**, **Payée** ; « En retard » s'y ajoute (voir plus bas). Une facture réglée hors de l'application doit donc être encaissée dans un livre pour passer à « Payée ».
- **Encaisser** : livre qui reçoit l'argent, date, montant, devise (celle de la facture est préchoisie), mode (Espèces, Virement, Mobile money, Chèque, Autre), payeur et note facultatifs. En une ou plusieurs fois. Le paiement, l'entrée de caisse et le solde du livre sont écrits **ensemble** : jamais une moitié.
- **Dans l'autre devise** : le montant retiré de la facture est proposé au taux du jour, corrigeable, puis figé avec ce taux ; l'écran avertit d'un écart de plus de 5 %. Cet écart reste ensuite écrit sur la ligne du paiement, et le Directeur et le Chargé des finances en sont alertés (§4.11) ; les écarts dus au seul arrondi sont ignorés. Régler le montant proposé solde la facture au centime. Un montant qui vaut zéro dans la devise de la facture est refusé.
- **Annuler un paiement** : motif obligatoire ; une **contre-écriture du jour**, du même montant, sort l'argent du même livre. Les deux lignes et le paiement annulé restent visibles. Une clôture déjà validée ne change pas. Un livre archivé doit d'abord être rouvert.
- **Payé en trop — [DÉCIDÉ, D5 du plan 4]** : « on signale et on va voir si on accepte ». Le paiement est toujours enregistré, puisque l'argent est dans la caisse ; la facture porte « Payé en trop de … — à examiner ». Le Directeur ou le Chargé des finances **accepte l'excédent** (qui et quand sont gardés ; il devient « Trop-perçu (avoir) ») ou un paiement est annulé. Un nouvel excédent rallume l'alerte. Aucun remboursement ni report sur une autre facture ne se fait tout seul.
- **En retard — [DÉCIDÉ, D6 du plan 4]** : reste à payer et échéance passée ; le jour même n'est pas en retard.
- **Hors ligne** : on peut encaisser et annuler. Si les paiements ne sont pas confirmés, la feuille « Encaisser » le dit (« … le reste à payer est calculé d'après cet appareil, et la facture peut avoir changé ») et **ne propose aucun montant**. Si deux appareils encaissent la même facture, les deux paiements restent et l'excédent est signalé. Un paiement refusé par le serveur (facture annulée ou modifiée entre-temps, accès retiré) ne laisse ni paiement, ni opération, ni solde changé ; son auteur le retrouve dans « Saisies refusées », avec le détail de ce qu'il avait saisi et un bouton vers la facture.
- **Ce que l'écran ne sait pas, il le dit** : sans réponse sur les paiements, une facture affiche « Paiements non chargés », jamais « En attente » ni « En retard » ; une facture dont un paiement est imputé dans une autre devise est « **À vérifier** », jamais en retard, et ce paiement n'est pas déduit ; un paiement dans la devise de la facture, connu de l'appareil mais pas encore confirmé, compte dans l'état affiché, qui le dit : « **Payée (non confirmé)** » ou « **Partiellement payée (non confirmé)** », sur la fiche, dans la liste et sur les lignes des factures à examiner, où une facture annulée avec un paiement et un paiement imputé dans une autre devise portent la même mention (plan 4c) ; dans « À encaisser », la ligne dit alors « Paiements non confirmés » ; un excédent ne s'accepte que sur des paiements confirmés.
- **Transformations** : devis → pro forma ou facture ; pro forma → facture (client et lignes repris, nouveau numéro).
  - **[PROPOSITION, D5 du plan 3]** : les articles d'un devis sont repris dans l'ordre, sans les noms de rubrique ni les sous-totaux ; le nouveau document est daté du jour et garde la référence de son origine ; le document d'origine passe à « Accepté ». La remise d'une pro forma est reprise sur la facture ; les paiements ne sont jamais repris.
- **Dupliquer** et **dupliquer pour le mois suivant** (date +1 mois, libellés « mois année » avancés, nouveau numéro).
- Les pro forma et devis ne comptent pas dans les totaux.

### 5.4 Accueil et mémoire — **fait (plans 3 et 4)**
- **À l'accueil**, avec la caisse : encaissé, à encaisser, chiffre d'affaires du mois, par devise de facture (sans conversion entre USD et CDF).
- **« À encaisser »** : les factures qui ont un reste à payer, de la plus ancienne échéance à la plus récente, avec un filtre « En retard ». Le chiffre de l'accueil est la somme exacte de ces lignes. Une facture « à vérifier » y compte pour tout son reste, et l'écran le dit.
- Dans l'onglet « Documents » : recherche sans accents, filtres (type, statut, dont l'état de règlement des factures, mois).
- **Clients** et **articles** mémorisés (proposés à la frappe, prix et unité préremplis) ; ajout, renommage, suppression.
  - Un client nouveau est ajouté au répertoire à la création du document ; un article s'ajoute à la main dans « Clients, tiers et articles ».
  - **Tiers (plan 4)** : chaque fiche porte aussi un **téléphone** facultatif et une **sorte** : Client, Fournisseur, ou Client et fournisseur. On cherche par nom, adresse ou téléphone (`0812…` et `+243 812…` se retrouvent). Un fournisseur n'est pas proposé à la saisie d'un document.
- Les chiffres et la recherche portent sur les documents affichés (les 150 plus récents, puis 150 de plus à chaque « Voir plus ») ; l'écran le dit quand la limite est atteinte. L'accueil et « À encaisser » portent aussi sur les 150 documents les plus récents ; « Voir plus », dans « À encaisser », en lit 150 de plus et élargit les chiffres des deux. Un chiffre incomplet est marqué « total partiel », un zéro incertain s'écrit « Non connu », et un nombre de retards incertain commence par « Au moins ».

### 5.5 Vérification par QR code — **fait (plan 5)**
- Chaque facture, pro forma, devis et reçu porte un **code QR** (25,4 mm de côté) qui ouvre une **page publique**, `https://livredecaissertcmali.web.app/v/…`, sans connexion ni installation. **Par défaut, tous les documents l'ont** (D4 du plan 5).
- **Ce que la page montre — [DÉCIDÉ, D16 du plan 5]**, selon le modèle fourni par le propriétaire (`assets/source/modele_verification_mps.html`) : l'état, le type, le numéro, le client ou le payeur, l'objet ou le motif, la facture liée à un reçu, la date, la validité, le montant, **chaque ligne avec sa quantité et son prix**, la remise, les conditions (§5.1), le signataire à l'émission et les contacts de la radio. Cela **remplace** « pas les lignes ni les coordonnées ».
- **Jamais sur la page** : introduction et notes, échéance, état du règlement, paiements, livre, encaisseur, auteur. On ne peut ni lister ni chercher : il faut le code.
- **La fiche brute contient un peu plus que la page** : l'identifiant de l'espace (`ws`), le numéro de révision (`rev`), l'identifiant de la trace de retrait au journal (`withdrawAuditId`) et, pour un reçu remplacé, celui du nouveau reçu (`replacedBy`). Ils n'ouvrent rien de privé ; `replacedBy` mène à la fiche publique du nouveau reçu.
- **Les prix sont donc lisibles par toute personne qui tient le papier ou une photo du code**, sans limite de durée. Le formulaire le dit à la saisie.
- **États** : « Document authentique et valide » (avec une mention si le document a été modifié depuis sa création), « Offre expirée » (devis ou pro forma dont la date est passée), document ou reçu annulé, « Reçu remplacé », « Vérification non disponible », « Document introuvable », et « Vérification impossible pour l'instant » pour toute réponse absente ou illisible. **Dans le doute, la page ne dit jamais « valide ».** L'expiration suit l'horloge du téléphone du visiteur, et la page le dit.
- **Une copie prouvée** (D2 du plan 5) : le serveur n'accepte la fiche publique que si elle est la copie exacte du document, et n'accepte pas une modification ou une annulation dont la fiche ne suit pas.
- **Retrait** : le Directeur ou le Chargé des finances peut retirer un document ou un reçu de la vérification, puis l'y rétablir, avec trace au journal. La page dit alors « La radio a retiré ce document de la vérification publique » et le PDF suivant sort sans code.
- **Coordonnées publiques — [D17 et D18 du plan 5]** : nom, téléphone, WhatsApp, e-mail, adresse, RCCM et Id. Nat. sont saisis et publiés par le Directeur seul, dans un écran à part ; le profil de la radio, lui, reste privé. La page montre les contacts **d'aujourd'hui**, avec un retard possible de 6 heures, et le signataire **du jour de l'émission**.
- **Pas de code** tant que le serveur n'a pas confirmé le document et sa fiche, ou si une partie du profil de la radio n'a pas pu être lue ; l'application le dit avant l'export. Des paiements non confirmés, eux, n'enlèvent pas le code : il atteste le document, pas son règlement.
- **Pas de téléchargement du PDF** depuis la page (D21 du plan 5) : l'offre gratuite n'héberge pas de fichiers. Le visiteur compare la page avec son papier.

### 5.6 Assistant de saisie (IA) — *reste à faire (plan 6)*
- Un texte, ou une photo, est converti en brouillon de document (client, lignes, rubriques de devis).

### 5.7 Réglages — *fait en partie (plan 3)*
- Signataire, fonction, mention légale de l'en-tête, logo et cachet/signature personnalisés, montant en lettres par défaut.
- **Fond blanc rendu transparent** pour le cachet et les signatures : **fait (plan 6e, D43)**. Un aperçu avant et après permet de garder l'original. Un papier photographié dans l'ombre peut garder un voile.
- **Sauvegarde et restauration** (fichier JSON), **export Excel** : **fait (plan 6e, §4.16)**.
- Verrouillage par code de l'application et empreinte (Touch ID sur Mac), reverrouillage après 1 minute : **fait (plan 6d, §4.15)**. Le code du téléphone et Windows Hello ne servent pas.
- **Fait — [PROPOSITION, D9 du plan 3]** : trois réglages communs à toute la radio (montant en lettres par défaut, trait de clôture, mention de signature « POUR LA RADIO MALI »), modifiables par le Directeur et le Chargé des finances ; signataires, logo, cachet et signatures viennent du profil de la radio (plan 1).

### 5.8 Plateformes et diffusion — *construit (plan 7), ni publié ni essayé sur un appareil de la radio*
- **Android, Windows, Mac** et **version web sécurisée** (connexion obligatoire ; cachet et signatures **absents du code et des fichiers publics** de la version web ; téléchargés, après connexion, seulement quand la personne coche « Mettre le cachet » ou « Mettre les signatures » (ou ouvre le profil de la radio, pour qui en a le droit) ; effacés du navigateur à la déconnexion, tous onglets fermés ; rien ne reste dans le navigateur après déconnexion, **sauf** les écritures que le serveur n'a pas confirmées, voir §9 ; en-têtes de sécurité).
  - **En-têtes et politique de contenu — fait (D62 du plan 7)** : le site ne charge du code que de lui-même et de Firebase. `eval` reste permis, l'impression des PDF en a besoin.
- Disposition adaptée au grand écran : barre latérale, **faite** ; **tableau à colonnes : pas construit**, à demander à part.
- **Raccourcis — fait (D63 du plan 7)**, sur ordinateur : `Ctrl N` / `⌘N` ouvre une entrée neuve dans un livre et une facture neuve dans « Documents » ; `Ctrl S` / `⌘S` enregistre une opération ou un document ; Échap ferme ces deux formulaires, avec la question habituelle si la saisie a changé. Les fenêtres qui se ferment en touchant à côté (taux, livre, tiers, article, réglages, numérotation…) posent la même question avant de perdre une saisie. Dans un navigateur, `N` n'est pas proposé : il appartient au navigateur.
- **Installateurs — faits (D52 à D58 du plan 7)** : APK, `.dmg` et `Setup.exe`, construits à la main au même numéro. Ceux du Mac et de Windows ne sont pas signés : chaque système affiche un avertissement, expliqué sur la page « Télécharger ». Windows repose sur un composant que Firebase réserve au développement.
- **Avis de mise à jour — fait (D59 du plan 7)** : l'application prévient et renvoie à la page « Télécharger » ; elle n'installe rien et ne bloque jamais. Sans réponse sûre, elle dit qu'elle n'a pas pu vérifier, jamais « à jour ».
- **Rapports de plantage — faits (D60 et D61 du plan 7)**, dans l'espace de la radio et lus par le Directeur, **à la place de Crashlytics**, qui n'existe ni sur Windows ni sur le web. Ni montant, ni nom, ni message d'erreur. Actifs d'office, coupés par un interrupteur. Un plantage du système lui-même n'est pas vu.
- Compte en ligne et **synchronisation** entre appareils (hors ligne d'abord).

## 6. Fonctions nouvelles

### 6.1 Reçus de la radio — **fait (plan 5 ; remboursements de créances, plan 6b)**
Modèle fourni : `assets/source/modele_recu.pdf` (reçu n° 0150/DR/RTC-MALI/2026). Mise en page à reproduire :
- En-tête (logo vert, République Démocratique du Congo, Province du Maniema, Kindu/Maniema, nom de la radio, fréquence), trait double.
- **Montant dans un encadré**, en grand, en haut à droite (ex. « 180 USD »).
- Titre souligné « RECU N°… ».
- Lignes à compléter : **« Reçu de : »**, **« La somme de : (en toutes lettres) »**, **« Pour : »** (motif, sur deux lignes).
- Date (« Kindu, le jj / mm / aaaa »), puis **signature et cachet** dans un cadre.
- Pied de page : **le même que celui des factures** (§6.2), avec les mêmes coordonnées. **Siège long (plan 6a)** : la signature ne bouge pas ; le texte du pied de page est réduit jusqu'à 6 points, puis coupé avec « … ».

Règles :
- Un reçu est émis depuis : un paiement sur une facture, une entrée de caisse, le remboursement d'une créance (plan 6b). Une entrée qui vient d'un transfert ou d'un change n'en a pas.
- **En un geste** : après un paiement, l'application propose le reçu déjà rempli (numéro suivant, payeur, motif, somme en lettres) ; on l'émet, on le relit d'abord, ou on le fait plus tard depuis le paiement. Le montant et la devise viennent du paiement et ne se changent pas.
- **Un seul reçu actif par paiement ou par entrée**, garanti par le serveur (D5 du plan 5). Un nouveau reçu n'est possible qu'après l'annulation du précédent.
- Le **montant en lettres est généré automatiquement** (« Cent Quatre Vingt Dollars Américains. ») dans la devise du paiement (USD ou CDF), et reste modifiable.
- Données conservées en plus, **non imprimées** **[PROPOSITION]** : mode de paiement, livre de caisse, personne qui a encaissé. Le reçu imprime en revanche, en petit, la **facture liée** et la date du paiement (ou « Entrée de caisse du … »), et le nom de la personne en intérim qui a encaissé ou établi le reçu.
- **Sans trou** : un reçu émis ne se supprime jamais, il s'annule (avec motif) et reste visible, marqué « ANNULÉ ». Les numéros se suivent parce que l'application propose le suivant ; un numéro sauté à la main n'est pas signalé.
- **Signature — [DÉCIDÉ, D24 du plan 5]** : le reçu porte la signature du **dernier signataire** du profil (le Directeur) et le cachet, chacun si sa case est cochée ; un reçu annulé ou provisoire n'en porte jamais. Sur le web, ils sont **absents du code et des fichiers publics** de la version web ; téléchargés, après connexion, seulement quand la personne coche « Mettre le cachet » ou « Mettre les signatures » (ou ouvre le profil de la radio, pour qui en a le droit) ; effacés du navigateur à la déconnexion, tous onglets fermés.
- **Hors ligne — [DÉCIDÉ, D11 du plan 5]** : un reçu que le serveur n'a pas confirmé sort marqué **« PROVISOIRE »**, sans code QR, cachet ni signature, avec la phrase « Reçu non confirmé par le serveur : à remplacer par le reçu définitif. » Un reçu refusé se retrouve dans « Saisies refusées ».
- PDF partageable, imprimable, avec **QR de vérification** comme les factures (§5.5).
- **[À DÉCIDER]** : reçu pour les sorties de caisse (« bon de sortie »). Non fait au plan 5, faute de modèle (D15).

### 6.2 Modèles de documents
Modèles fournis : **facture** (`assets/source/modele_facture.pdf`, facture n° 145/DR-RTCMALI/2026) et **reçu** (voir 6.1). Éléments de la facture à reproduire :
- Même en-tête que le reçu ; « Kindu, le jj/mm/aaaa » en haut à droite ; titre « Facture » suivi du numéro.
- Ligne **« Organisation, Monsieur, Madame : »** + nom du client.
- Tableau **Qté / Désignation / P.U / P.T**, une ligne **Total**, montants avec la devise (« 180 USD »).
- Bloc de signature : « POUR LA RADIO MALI », **deux signataires** (nom et fonction), cachet.
- Pied de page, sous un double filet noir (le fin au-dessus de l'épais) : à gauche le siège, sur ses lignes (« Siège : MALI ONGDH », « N° 7, Av. Okenge », « Commune de Kasuku », « KINDU/MANIEMA ») ; à droite, alignés sur le bord droit, « Contact : Poste : B.P. 47 », les téléphones, les e-mails et le site. Les adresses e-mail et le site sont en bleu, soulignés. Le bouton « Reprendre le modèle de la radio », dans le profil, remplit ces coordonnées ; le Directeur les relit et les enregistre.
- **Trait de clôture** : sur le modèle, un trait tracé à la main barre les lignes vides du tableau pour empêcher tout ajout. **[PROPOSITION]** : l'application le trace automatiquement sur les lignes inutilisées ; cette option se désactive. **Fait au plan 3**, réglage « Barrer les lignes vides du tableau ».
- Pro forma et devis : à dériver de la facture (titre et statuts différents), comme dans MPS Invoices ; **[À DÉCIDER]** : fournir des modèles pour ces deux types. *Au plan 3, ils sont dérivés de la facture ; un modèle fourni plus tard pourra encore les remplacer.*
- Le modèle de facture est dans le **profil de la radio**, pas dans le code : logo, cachet, signatures, coordonnées, mentions.

**Points relevés dans les deux modèles, à trancher** :
1. **Coordonnées différentes d'un modèle à l'autre** : siège « MALI ONGDH, N° 7, Av. Okenge » sur la facture, « RTC-MALI, N° 8, Av. Okenge » sur le reçu ; téléphones, site web (maniemalibertes.org / radiomali.unblog.fr) et e-mails ne sont pas les mêmes. **[DÉCIDÉ]** : **un seul jeu de coordonnées**, celui de la facture, reçu compris, modifiable dans le profil ; le site retenu est **fm.maniemalibertes.org**.
2. **Fonction du signataire** : « Assistant Financier » sur la facture, « Chargé des finances » dans la structure donnée pour les rôles. Le titre imprimé est un champ libre du signataire, **indépendant du rôle** dans l'application.
3. **Nom du client** : « WCS/PNKB » sur la facture, « WCS / PKB » sur le reçu : le répertoire de clients évite ces écarts (un seul nom, proposé à la frappe).
4. **Mois du reçu** : le reçu daté du 04/12/2026 parle de « octobre 2026 » ; le lien reçu ↔ facture est donc **explicite** dans l'application, avec les deux références.

### 6.3 Numérotation — [DÉCIDÉ]
- **Numéro automatique, modifiable**, appuyé sur **la série du document précédent du même type**.
- **Séries séparées** : factures, pro forma, devis, reçus (sur les modèles, la facture est au n° 145 et le reçu au n° 0150 : ce sont bien deux séries).
- **Modèle des factures et des reçus — [DÉCIDÉ]** : `NNNN/DR-RTC-MALI/AAAA`, par exemple `0146/DR-RTC-MALI/2026` : quatre chiffres (cinq après 9999), `/DR-RTC-MALI/`, puis l'année. Le numéro proposé le suit toujours, même après un document à un ancien format (`145/DR-RTCMALI/2026` → `0146/DR-RTC-MALI/2026`), et **un numéro saisi ou corrigé à la main doit le suivre aussi** : sinon il est refusé, avec un message sous le champ. Le contrôle est fait par l'application, pas par le serveur. Un numéro déjà enregistré à un ancien format reste valable tant qu'on ne le change pas. Une facture et un reçu peuvent porter le même numéro : le mot « Facture » ou « Reçu » les distingue.
- **Pro forma et devis** gardent leur série et leur format, et leur numéro reste libre : le modèle ne dit pas le type, et l'imposer donnerait le même numéro à quatre papiers différents.
- Pour une **pro forma ou un devis**, le numéro proposé est celui du **dernier document du même type, augmenté de 1, en gardant son format** : préfixe, séparateurs, suffixe de l'année et **nombre de chiffres**. Exemples : `145/PF/2026` → `146/PF/2026` ; `0150/PF/2026` → `0151/PF/2026`.
- L'utilisateur peut **modifier** le numéro proposé ; les suivants s'appuient alors sur ce nouveau numéro.
- **Première utilisation** : l'utilisateur saisit une fois le dernier numéro déjà émis (ou le premier voulu) pour chaque type.
- Un numéro déjà utilisé pour le même type est **refusé**. Un document annulé garde son numéro.
- **Comment l'unicité est contrôlée — [PROPOSITION, D4 du plan 3]** : par l'application, au moment d'enregistrer, et non par le serveur. Un doublon fait hors ligne (ou une variante d'espaces ou de majuscules inconnue de l'appareil) est donc accepté, puis **signalé « Doublon »** sur les deux documents ; aucun n'est perdu ni écrasé.
- Le « document précédent » est le dernier **créé**, annulés compris, et non celui dont la date est la plus récente.
- **Changement d'année — [DÉCIDÉ, D22 du plan 5]** : **le compteur repart à 1 au 1er janvier, toujours sur 4 chiffres et pour toutes les séries** : `0150/DR-RTC-MALI/2026` → `0001/DR-RTC-MALI/2027`, et, pour une pro forma, `145/PF/2026` → `0001/PF/2027`. L'année du suffixe est mise à jour. Le numéro reste modifiable, et chaque série (factures, pro forma, devis, reçus) repart séparément. Cela remplace la règle « année sans zéros » (D7 du plan 3), qui donnait `1/DR-RTCMALI/2027`. Une série à 3 chiffres passe donc à 4 au 1er janvier. Le nombre de chiffres est une seule constante de l'application (`yearStartWidth = 4`).
- **Limite connue au changement d'année** : une facture datée du 31/12/2026 mais saisie après `0001/DR-RTC-MALI/2027` se voit proposer `0001/DR-RTC-MALI/2026`, car la suite part du dernier document créé. Si ce numéro existe déjà, il est refusé comme doublon ; il faut alors saisir soi-même le bon numéro de 2026.
- **Reçus** : le Directeur (ou le Chargé des finances) saisit une fois le dernier numéro de reçu utilisé ; aucun numéro n'est écrit dans le code (D23 du plan 5). Le numéro proposé reste modifiable avant l'émission ; ensuite, seul un responsable le corrige, avec trace.
- **État** : fait au plan 3 pour les factures, pro forma et devis, au plan 5 pour les reçus.
- **Risque à connaître** : deux personnes qui émettent un document au même moment, l'une hors ligne, peuvent obtenir le même numéro. À la synchronisation, l'application **signale le doublon** (comme MPS Invoices) et le Directeur ou le Chargé des finances le corrige ; un reçu n'est jamais supprimé, il est renuméroté ou annulé avec trace.

## 7. Interconnexion des deux moitiés

Une seule base de données, un seul tableau de bord.

*Le plan 3 a déjà posé la référence d'un document à son origine (I5, de devis à facture), les traces d'audit des documents (I8) et le répertoire de clients (I10). Le plan 4 a construit les liens avec la caisse : I2, I3 (factures), I10 (répertoire), et I1, I6, I9 sauf ce qui est indiqué dans le tableau. Le plan 5 a ajouté les reçus : I4, I5, I9 et la part des reçus dans I8. Ces trois plans sont en ligne avec la version 0.3.0, publiée le 27 décembre 2026.*

| # | Règle |
|---|---|
| I1 | **Facture payée → écriture de caisse.** Un paiement sur une facture propose le **livre de caisse** destinataire et crée une **entrée liée** à la facture, au bon taux, dans la bonne devise. **Fait (plan 4)** : la personne choisit parmi les livres qui lui sont ouverts ; un livre n'est préchoisi que s'il est seul. |
| I2 | **Paiements partiels.** Une facture porte une liste de paiements ; le reste à payer se calcule ; l'état passe de « En attente » à « Partiellement payée », puis à « Payée » quand tout est réglé. **Fait (plan 4).** |
| I3 | **Facture = créance.** Une facture émise et non payée apparaît dans « À encaisser » sans double saisie. **Fait (plan 4).** Les créances libres (sans facture) sont suivies à part, par livre. **Fait (plan 6b, §4.8).** |
| I4 | **Chaque paiement = un reçu** proposé automatiquement, lié au paiement et à la facture. **Fait (plan 5)** : proposé, jamais imposé ; le serveur refuse un second reçu actif pour le même paiement. |
| I5 | **Chaîne commerciale** : devis → pro forma → facture → paiement(s) → reçu(s), chaque étape gardant sa référence à la précédente. **Fait (plans 3 à 5).** |
| I6 | **Tableau de bord unique** : soldes des caisses, encaissé et à encaisser des factures, budgets, alertes (factures impayées, devis expirés). **Fait (plan 4)** ; budgets à part, dans « Pilotage » (plan 6c, §4.10). |
| I7 | **Rapports et exports** incluant factures et reçus. **Fait (plan 6a)** : rapport séparé de celui de la caisse, pour toute la radio (§4.13). |
| I8 | **Journal d'audit unique** : création, modification, annulation de documents et de reçus tracées au même titre que la caisse. **Fait, avec un écart assumé (D9 du plan 5)** : émettre un reçu et l'annuler avec son paiement ne s'écrivent pas dans le journal, car un Caissier ne peut pas y écrire et un journal partiel tromperait. Le reçu garde, sans changement possible, qui l'a émis ou annulé, quand, en intérim ou non, et le motif ; la liste des reçus en est le registre. S'écrivent dans le journal : l'annulation d'un reçu seul, la correction d'un numéro, le retrait et le rétablissement d'une fiche publique. |
| I9 | **Annulation** : annuler un paiement annule le reçu (conservé, marqué annulé) et passe une **contre-écriture** en caisse ; rien ne disparaît. **Fait (plans 4 et 5)** : le paiement, la contre-écriture, le solde, le reçu et sa fiche publique changent **ensemble**, ou pas du tout. |
| I10 | **Clients et tiers unifiés** : les clients mémorisés des factures et les tiers des créances forment un seul répertoire. **Répertoire fait (plan 4)**, avec téléphone et sorte ; **créances et dettes libres et fiche d'un tiers faites (plan 6b, §4.8)**. |
| I11 | **Assistant IA** : analyse financière et aide à la saisie des documents dans la même interface. |

## 8. Données (vue d'ensemble)

Espace de travail (radio) · Membres et rôles · Profil utilisateur · Taux de change (historique) · **Livres de caisse** (et accès par livre) · Opérations · Transferts et changes · Clôtures · Créances/dettes et paiements · Récurrences · Budgets · Objectifs · Journal d'audit · **Clients/tiers** · **Articles** · **Documents** (facture, pro forma, devis) et leurs lignes · **Paiements** · **Reçus** · **Modèles** · Réglages d'organisation (signataire, mentions, logo, cachet) · Vérifications publiques · Coordonnées publiques.

Règles : montants **toujours en entiers** (centimes) ; taux figé sur chaque opération ; chaque donnée appartient à **l'espace de travail de la radio**, avec droits par rôle, plus à un utilisateur isolé.

## 9. Exigences non fonctionnelles

- **Hors ligne possible** : une fois connecté, toute la saisie fonctionne sans réseau et se synchronise **instantanément** au retour de la connexion. Un bandeau indique l'état (connecté, hors ligne, synchronisation en cours, opérations en attente).
- **Plateformes** : Android, Windows, Mac, et **accès web par lien**, comme MPS Invoices aujourd'hui : on ouvre une adresse dans le navigateur, sans installation.
- **Livraison** : à chaque version, APK, installateur Windows et .dmg Mac **ensemble, au même numéro de version**, celui de `pubspec.yaml` (plan 7). Marche à suivre : `docs/livraison.md`.
- **Connexion obligatoire partout** (Android, Windows, Mac, web) : sans utilisateur connecté, seul l'écran de connexion s'affiche et **aucune donnée n'est accessible**. Les **droits sont identiques sur toutes les plateformes** : le rôle suit la personne, pas l'appareil.
- **Connexion unique, session permanente** (comme l'application Cashbook) : l'utilisateur se connecte **une seule fois** par appareil, puis l'application reste ouverte **pour toujours**, sans nouvelle saisie de mot de passe ni de code. La session ne se termine que si **le Directeur révoque son accès**, ou si l'utilisateur se déconnecte lui-même.
- **Hors ligne après connexion** : l'utilisateur connecté travaille sans réseau ; ses écritures sont conservées sur l'appareil. **Dès que la connexion revient, la synchronisation est immédiate et automatique**, dans les deux sens. Seule la **première connexion** sur un appareil demande le réseau.
- **Révocation** : le Directeur retire l'accès d'un membre (ou le suspend) ; l'effet est **immédiat dès que l'appareil du membre est en ligne** : sa session est fermée et les données locales de l'appareil sont effacées ; si l'effacement échoue ou dépasse 10 secondes, la session se ferme quand même et l'écran le dit. Un appareil resté hors ligne garde l'accès jusqu'à sa prochaine synchronisation (limite inévitable d'un fonctionnement hors ligne). Le verrouillage par PIN ou biométrie de l'appareil reste conseillé pour ce cas.
  - **Invitations oubliées — [PROPOSITION, plan 6e]** : retirer l'accès, changer le rôle ou fixer une période d'intérim annule dans le même envoi les invitations encore en attente à l'adresse de la personne, et la question posée avant de retirer l'accès le dit. Une nouvelle invitation remplace aussi l'ancienne à la même adresse. Rien ne s'exécute à la fin d'un intérim : une invitation à l'adresse d'un membre porte donc un **avertissement** dans « Équipe », et le Directeur l'annule s'il ne veut pas de retour.
- **Modes de connexion, sans aucun frais** : **adresse e-mail + mot de passe**, ou **numéro de téléphone + mot de passe**. Le numéro sert d'identifiant ; **aucun SMS n'est envoyé** (les SMS de Firebase sont payants). Google reste possible là où il fonctionne. **[PROPOSITION]**
- **Mot de passe oublié** : **une adresse e-mail de secours est obligatoire** pour chaque utilisateur, y compris celui qui se connecte avec son numéro de téléphone. Elle est demandée à la première connexion (et vérifiée) ; le mot de passe se réinitialise ensuite par un lien envoyé à cette adresse, sans frais et sans intervention du Directeur. **[DÉCIDÉ]**
- **Accès web par lien**, ouvert à **tous les utilisateurs, quel que soit leur rôle** : on ouvre l'adresse dans le navigateur, sans installation ; pas de création de compte depuis la page publique, seul le Directeur invite ; cachet et signatures **absents du code et des fichiers publics** de la version web ; téléchargés, après connexion, seulement quand la personne coche « Mettre le cachet » ou « Mettre les signatures » (ou ouvre le profil de la radio, pour qui en a le droit) ; effacés du navigateur à la déconnexion, tous onglets fermés (si un autre onglet de l'application est ouvert, l'effacement échoue ou ne finit pas : au bout de 10 secondes, la déconnexion a lieu quand même et l'écran le dit) ; **rien ne reste dans le navigateur** après déconnexion, **sauf** (D10 du plan 3) la copie complète des documents non confirmés ou refusés par le serveur, et la liste des opérations de caisse dans le même cas, paiements de factures compris (livre, libellé, montant, date ; pour un paiement, aussi le mode, le payeur, la note et le montant imputé), et les reçus dans le même cas (numéro, payeur, montant en chiffres et en lettres, motif, date, livre) : ces données restent sur l'appareil, non chiffrées, pour ne pas être perdues, et l'application ne les montre qu'au même membre reconnecté ; en-têtes de sécurité ; droits par rôle identiques aux autres plateformes.
- **Page publique de vérification** (plan 5) : c'est la seule partie lisible **sans connexion**. Elle ne donne accès qu'à une fiche dont on a le code, et aux coordonnées que le Directeur a publiées (§5.5). Elle n'utilise aucun service extérieur ni mesure d'audience, et demande aux moteurs de recherche de ne pas l'indexer. Elle garde dans le navigateur du visiteur, 6 heures au plus, les seules coordonnées publiques de la radio.
- **Limite de 50 000 lectures par jour** (offre gratuite), **commune** à l'application et à la page publique. Une vérification coûte **deux** lectures (la fiche et les contacts), puis **une** pendant les 6 heures où le navigateur garde les contacts. 500 vérifications par an, soit 1 000 lectures au plus, ne comptent pas. Mais rien ne limite le rythme d'un visiteur : quelqu'un qui recharge la page sans fin peut épuiser le quota, et l'application ne lit alors plus rien sur le serveur jusqu'au lendemain. La parade est décrite dans le bilan du plan 5.
- **Sécurité** : verrouillage PIN et biométrie ; droits par rôle appliqués aussi **côté serveur** ; cachet et signatures jamais exposés sur le web public ; journal d'audit inaltérable pour les utilisateurs ; sauvegarde et restauration.
- **Performance** : saisie fluide sur téléphone d'entrée de gamme ; PDF généré en moins de quelques secondes.
- **Conformité** : politique de confidentialité, suppression de compte, notifications avec consentement, rapports de plantage sans donnée de la radio (plan 7).
- **Qualité** : tests automatiques des calculs d'argent (arrondis, change, soldes), des PDF et des règles de sécurité.

## 10. Choix techniques — **[PROPOSITION]**, pas encore décidés

- **Une seule application Flutter** pour Android, Windows, Mac et web, sur la base de MPS Invoices : c'est la seule des deux à couvrir les trois plateformes, et elle contient déjà les PDF fidèles aux modèles. Les fonctions de LivrePME (environ 7 400 lignes de Kotlin) sont **réécrites en Dart**.
- **Firebase** (authentification, Firestore, hébergement web du lien d'accès), comme les deux applications aujourd'hui. **[À DÉCIDER]** : nouveau projet Firebase dédié à la radio (recommandé, pour ne pas mélanger les données) ou réutilisation d'un projet existant.
- **Base locale SQLite** avec synchronisation Firestore par espace de travail ; règles de sécurité Firestore **réécrites** (MPS Invoices est cloisonné par utilisateur, LivrePME par espace de travail : c'est la partie la plus délicate).
- PDF avec le paquet `pdf` (comme MPS Invoices) ; QR et page publique de vérification comme aujourd'hui.

- **Coût zéro — contrainte absolue** : le projet reste sur l'offre gratuite **Spark** de Firebase, **sans carte bancaire ni compte de facturation lié** (lier un compte de facturation fait passer le projet en offre payante). Conséquences vérifiées : **pas de connexion par SMS** (réservée à l'offre payante Blaze) ; **pas de Cloud Functions** (code serveur), donc **toute la logique de sécurité passe par les règles Firestore** (droits par rôle, révocation, période d'intérim) ; les images (pièces justificatives, logo) restent compressées dans la base, comme dans LivrePME, sans stockage de fichiers payant ; l'hébergement web et Firestore restent dans les quotas gratuits ; Crashlytics n'est pas utilisé (D60 du plan 7). L'hébergement gratuit refuse les `.exe` et les `.apk` : les installateurs sont déposés ailleurs, par défaut dans les « Releases » du dépôt public (D58). Les quotas gratuits (environ 50 000 lectures et 20 000 écritures par jour pour Firestore) sont **largement suffisants pour une radio**, mais une **jauge de consommation** sera suivie.
- **Assistant IA** : il reste gratuit tant qu'il utilise l'offre gratuite de Gemini (comme aujourd'hui) ; si ce quota change ou devient payant, la fonction est **désactivée plutôt que facturée**.
- **Session permanente** : l'application garde la session de l'utilisateur et la renouvelle d'elle-même en arrière-plan ; la révocation par le Directeur coupe l'accès par les règles Firestore.

## 11. Points à décider avant la construction

1. ~~Nom de l'application~~ : **décidé, « Livre de Caisse »**. Reste la création du dépôt dédié `livre-de-caisse` par vous. Le nom est très générique : prévoir un **sous-titre ou un logo distinctif** (« Radio Maniema Libertés ») dans les boutiques d'applications et sur les écrans, pour ne pas être confondu avec d'autres applications du même nom.
2. **Modèles** : facture et reçu **reçus** (annexe : `assets/source/`). ~~Pro forma, devis~~ : **dérivés de la facture** au plan 3 (section 6.2). Reste le bon de sortie.
3. Matrice des **droits par rôle** (section 3), dont les règles du **caissier par intérim**. ~~Accès du caissier aux factures~~ : lecture seule (D1 du plan 3).
4. ~~Numérotation~~ : **décidé**, automatique, modifiable, appuyée sur la série du document précédent (section 6.3).
5. **Catégories** d'opérations propres à la radio (section 4.5).
6. ~~Reprise des données existantes~~ : **décidé, on repart de zéro**. Aucun import depuis LivrePME ni MPS Invoices. Seul l'historique **CashBook** s'importe, dans un livre, par le Directeur (section 4.5). Les **deux dépôts ne sont pas modifiés** : ils servent uniquement de **référence et d'inspiration** (fonctions, écrans, PDF). Les soldes d'ouverture, les clients et le dernier numéro de chaque série sont saisis à la main au démarrage.
12. ~~Coordonnées de la radio à imprimer~~ : **décidé**, voir 6.2.
7. **Adresse web** de l'application.
8. ~~Mot de passe oublié~~ : **décidé**, e-mail de secours obligatoire (section 9).
9. **Projet Firebase** : nouveau projet gratuit dédié à la radio (recommandé), pour ne pas mélanger les données ; à confirmer.
10. TVA et besoins du Chargé des finances (exports particuliers).
11. **Livres de caisse** : lesquels créer au départ (l'accès par membre est décidé : c'est le Directeur qui le règle).

## 12. Découpage proposé pour la construction — **[PROPOSITION]**

1. **Fondations** : nouveau projet, espace de travail, **connexion obligatoire**, rôles, profil de la radio, règles de sécurité.
2. **Caisse** : comptes, opérations, taux, transferts et changes, clôtures, audit.
3. **Documents** : factures, pro forma, devis, PDF aux modèles de la radio, clients et articles. **Construit (plan 3), en ligne.**
4. **Liens** : paiements, créances automatiques, écritures de caisse liées, tableau de bord unique. **Construit (plan 4), en ligne.**
5. **Reçus** : modèles, numérotation, annulation, QR, page publique de vérification. **Construit (plan 5), en ligne.**
6. **Le reste** : budgets, objectifs, récurrences, rapports, assistant IA, rappels, sauvegarde. **Rapports (plan 6a) et dettes (plan 6b) construits**, version `0.3.0+3`, **application web et règles publiées le 27 décembre 2026** (les applications Android et Mac installées sont plus anciennes) ; **budgets, objectifs, récurrences, alertes et analyse (plan 6c) construits, pas encore publiés**, version `0.4.0+4`. Le plan 6c demande de publier d'abord ses nouvelles règles de sécurité. **Verrouillage et rappels sur l'appareil (plan 6d) construits, pas encore publiés**, version `0.5.0+5`, sans nouvelle règle de sécurité. **Sauvegarde, confidentialité et suppression du compte (plan 6e) construites, pas encore publiées**, version `0.6.0+6` ; les règles de sécurité sont à publier **avant** l'application, sinon la suppression du compte est refusée. La dernière tâche de chaque phase du plan 6 monte la version d'un cran.
7. **Diffusion** : installateurs Android, Windows, Mac, mises à jour, accès web par lien. **Construite (plan 7), pas encore publiée**, version `0.9.0+9` ; règles de sécurité à publier **avant** l'application. Bilan : `docs/superpowers/plans/2026-12-28-07-bilan-diffusion.md`.
