# Livre de Caisse — Plan 2b : la caisse, suite — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fermer les points qui bloquent une mise en ligne réelle (file d'attente durable des saisies refusées, marge des règles, flux tolérants aux documents illisibles), puis ajouter les changes USD↔CDF, les transferts entre livres, le déplacement ou la copie d'une opération, et les clôtures de caisse.

**Architecture:** Tout reste dans Firestore (offre Spark, aucun code serveur). Un **change** est **une seule opération** de sorte `exchange` : un seul livre, une seule mise à jour de solde, donc l'invariant « une opération par mise à jour de livre » des règles reste vrai. Un **transfert** touche deux livres : il se fait en **deux lots** (envoi dans le livre source, réception dans le livre destination) reliés par un document `transfers/{id}` ; l'argent « en transit » est visible tant que la réception n'a pas eu lieu. Un lot à deux livres dépasserait le plafond de 20 lectures de documents des règles. Une **clôture** est un document par livre qui ne touche à aucun solde.

**Tech Stack:** Flutter 3.50 / Dart 3.14, `cloud_firestore`, `shared_preferences`, `fake_cloud_firestore`, règles Firestore testées à l'émulateur (Node 22, Java 21).

**Spec:** `docs/cahier-des-charges.md` (§3 droits, §4.4 déplacer ou copier, §4.6 transferts et changes, §4.7 clôture, §4.12 audit, §9 hors ligne). Décisions et points reportés du plan 2 : `docs/superpowers/plans/2026-12-21-02-bilan-decisions.md`. Plans précédents : `2026-12-21-02-caisse-livres-operations.md`.

## Global Constraints

- Tout le code UI importe `package:material_ui/material_ui.dart` (jamais `flutter/material.dart`) ; tout le texte visible est en français.
- **Spark uniquement** : aucune fonction serveur, aucun SMS, aucun Cloud Storage, aucun compte de facturation.
- `dart format` et `flutter analyze` sans message ; toute la suite Dart et la suite de règles passent à chaque tâche.
- Commits : auteur Chadrack Londe (identité locale du dépôt déjà réglée), **aucune ligne Co-Authored-By, aucun lien de session**, messages en français.
- **Plafond des règles : 10 lectures de documents par écriture, 20 par lot** (`exists`, `get` et `getAfter` comptent chacun). Après la tâche 1, toute règle ajoutée garde le pire lot légitime **à 18 au plus** ; un test le prouve.
- Montants en entiers (centimes), `BigInt` pour les conversions (`lib/domain/money.dart`). Dates d'opération : **jour du calendrier à minuit UTC** (`dayStart`), jamais `.toLocal()` sur une date d'opération.
- Devise par défaut d'une nouvelle opération : **CDF** (R19). La devise et le montant restent toujours visibles avant et après l'enregistrement.
- Les règles de ce plan **ajoutent** des chemins ; elles ne publient rien : le déploiement (règles d'abord, puis hébergement) exige l'accord du propriétaire. Le plan 2 n'est pas encore déployé : les formes de document peuvent donc changer sans migration.
- **Chaque tâche qui touche aux règles relance `test/rules/budget.test.js` (marge de deux lectures) et toute la suite de règles** ; une nouvelle action d'audit s'ajoute à la fois à l'énumération Dart, à `isAuditCreate`, à `audit_page.dart` et au test de parité.
- Dépôt de référence LivrePME et MPS Invoices : jamais modifiés.

## Review Focus

Entrées et conditions que les spécifications supposent mais qu'aucun test des tâches ne couvrirait sans ces lignes (chacune a son test dans la tâche indiquée) :

1. Un transfert dont le livre destination est archivé ou n'est plus ouvert à personne reste « en transit » : le Directeur et le Chargé peuvent l'annuler, et l'argent revient au livre source (tâche 7).
2. Deux personnes reçoivent le même transfert en même temps, dont l'une hors ligne : une seule réception réussit, l'autre est refusée en bloc, sans solde doublé (tâche 7).
3. Le même caissier envoie puis reçoit lui-même (deux livres à lui) hors ligne : les deux lots partent dans l'ordre et le transfert finit « reçu » (tâche 7).
4. Un change où l'un des montants est nul, négatif, énorme, ou où les deux devises sont identiques est refusé côté règles et côté écran (tâche 6).
5. Une clôture soumise puis le solde du livre qui bouge avant la validation : l'écart de contrôle affiché au valideur vient du solde du moment, pas du solde de la soumission (tâche 9).
6. Un intérim qui prend fin entre l'envoi et la réception d'un transfert : l'intérimaire ne peut plus recevoir, un autre membre ou le Directeur le peut (tâche 7).
7. Une saisie hors ligne refusée à la synchronisation après un redémarrage de l'application est quand même signalée à l'utilisateur (tâche 3).

## Décisions de conception (à valider par le propriétaire avant la tâche 5)

- **D1 — Transfert en deux étapes.** Envoi (sortie dans le livre source + document de transfert « envoyé »), puis réception (entrée dans le livre destination + transfert « reçu »). Quand la même personne a accès aux deux livres, l'écran enchaîne les deux lots seul. C'est aussi ce que fait vraiment une remise d'espèces entre deux caisses.
- **D2 — Change = une opération `exchange`** (livre unique, deux montants saisis, taux effectif affiché), supprimable (écriture inverse) mais **non modifiable** ; une opération liée à un transfert n'est **ni modifiable ni supprimable** isolément : on annule le transfert.
- **D3 — Annuler un transfert « envoyé »** : Directeur ou Chargé ; une entrée inverse revient dans le livre source ; si le plafond de lectures l'interdit avec une entrée d'audit, la trace est portée par le document de transfert lui-même (`cancelledByUid`, `cancelledByName`, `cancelledAt`). Un transfert déjà reçu ne s'annule pas : on fait un transfert inverse.
- **D4 — Déplacer ou copier** : réservé aux rôles qui modifient les opérations (Directeur, Chargé). Copie = nouvelle opération dans le livre cible (note « Copie de … »), la pièce jointe suit. Déplacement = copie, puis suppression de l'originale (tracée dans l'audit : « Déplacée vers … »). Les deux lots ne sont pas atomiques : si le second échoue, l'écran le dit et l'originale reste visible.
- **D5 — Clôture** : un document par livre, qui ne change aucun solde ; l'écart n'est jamais régularisé automatiquement. Le valideur est un autre membre que celui qui soumet, sauf le Directeur. Une clôture validée ne se supprime plus. Au moment de la validation, le solde réel du livre est enregistré à côté de la valeur « attendue » saisie, pour qu'un « attendu » trafiqué se voie.
- **D6 — File d'attente durable** : seules les créations d'opérations (saisies, jambes de transfert) y entrent. Aucune période de grâce après la fin d'un intérim n'est ajoutée : décision du propriétaire en attente, à noter dans le bilan.

---

### Task 1: Libérer des lectures dans les règles

**Files:**
- Modify: `firestore.rules`, `test/rules/rules.test.js`
- Test: `test/rules/budget.test.js`

**Interfaces:**
- Produces: deux lectures de documents de marge sur le pire lot légitime (modification par le Directeur avec audit et photo, aujourd'hui exactement 20).

- [ ] **Step 1: Écrire les tests.** `budget.test.js` charge deux jeux de règles : les règles réelles, et les règles réelles où le marqueur `// MARGE-TEST` (à ajouter dans `canRecordIn`) est remplacé par `&& exists(configPath()) && exists(configPath())`. Le lot « Directeur modifie une opération, avec audit et photo » doit passer avec les deux. Un lot « Caissier crée une opération avec photo » aussi.
- [ ] **Step 2: Lancer** : `npx --prefix test/rules firebase emulators:exec --only firestore --project demo-livre-de-caisse "npm test --prefix test/rules"` ; attendu : le test de marge échoue (20 + 2 lectures).
- [ ] **Step 3: Implémenter** : dans `isMember`, retirer `exists(memberPath(...))` partout où un `get(memberPath(...))` suit (`myMember`), car un `get` sur un document absent refuse déjà la règle ; vérifier que chaque test existant garde le même verdict. Mettre à jour le commentaire du budget (nouveau pire cas, marge).
- [ ] **Step 4: Lancer** la suite complète de règles ; attendu : tout passe, aucun verdict ancien ne change.
- [ ] **Step 5: Commit** `Libère deux lectures de documents dans les règles`.

### Task 2: Flux tolérants aux documents illisibles

**Files:**
- Modify: `lib/data/book_repository.dart`, `lib/data/operation_repository.dart`, `lib/data/rate_repository.dart`
- Test: `test/data/book_repository_test.dart`, `test/data/operation_repository_test.dart`, `test/data/rate_repository_test.dart`

**Interfaces:**
- Produces : `watchBooks`, `watchBooksLoaded`, `watchMonth`, `watchMonthLoaded`, `watchCurrent`, `watchHistoryLoaded` ignorent un document illisible (même garde que `AuditLog.watchRecentPage`) au lieu de faire échouer tout le flux ; `fetched` n'est pas utilisé ici.

- [ ] **Step 1: Écrire les tests.** Pour chaque dépôt : un instantané avec un document à action ou sens inconnu et deux bons documents émet les deux bons, dans l'ordre, sans erreur. Pour un non-Directeur, un livre illisible ne bloque pas le chargement des autres (`seen` se complète).
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** un `try/catch` par document autour du `fromMap`, en ne capturant que `ArgumentError`, `StateError`, `TypeError` et `FormatException` (pas `catch (_)`), avec `debugPrint` de l'identifiant du document ignoré.
- [ ] **Step 4: Lancer** toute la suite Dart ; attendu : tout passe.
- [ ] **Step 5: Commit** `Rend les flux de livres, d'opérations et de taux tolérants aux documents illisibles`.

### Task 3: File d'attente durable des saisies refusées

**Files:**
- Create: `lib/data/outbox.dart`, `lib/ui/refused_entries_page.dart`
- Modify: `lib/data/operation_repository.dart`, `lib/data/cash_services.dart`, `lib/ui/home_shell.dart`, `lib/main.dart`
- Test: `test/data/outbox_test.dart`, `test/ui/refused_entries_page_test.dart`

**Interfaces:**
- Produces : `class OutboxEntry { String opId; String bookId; String bookName; String label; /* « Entrée « X » de 10,00 $ » */ String dateLabel; int firedAtMs; }`.
- Produces : `class Outbox { Outbox(SharedPreferences prefs); List<OutboxEntry> get pending; List<OutboxEntry> get refused; Future<void> add(OutboxEntry e); Future<void> acknowledge(String opId); Future<int> reconcile({required Future<void> Function() waitForPendingWrites, required Future<bool> Function(String bookId, String opId) existsOnServer}); Future<void> dismiss(String opId); Stream<List<OutboxEntry>> get refusedChanges; }`.
- Consumes : `OperationRepository.record` appelle `outbox.add` avant d'envoyer, et `acknowledge` quand l'écriture est confirmée par le serveur.

- [ ] **Step 1: Écrire les tests.** Ajout puis confirmation : l'entrée disparaît. Au démarrage, `reconcile` attend la fin des écritures en attente (`waitForPendingWrites`), puis interroge le serveur : une opération présente est retirée, une opération absente passe dans `refused` et le reste jusqu'à `dismiss`. Hors ligne (l'attente ne se termine pas) : rien ne passe en `refused`. Persistance : une nouvelle instance relit les entrées. La page liste les saisies refusées avec livre, libellé et date, et un bouton « Fermer » par ligne ; vide → « Aucune saisie refusée ».
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** `Outbox` sur `SharedPreferences` (JSON) ; `reconcile` est appelé une fois par session, après l'ouverture de session et en ligne. `existsOnServer` lit le document avec `GetOptions(source: Source.server)`. Une saisie refusée affiche, sur l'accueil, un bandeau « N saisies n'ont pas été acceptées » qui ouvre la page, et reste jusqu'à ce que chaque ligne soit fermée.
- [ ] **Step 4: Lancer** toute la suite ; attendu : tout passe.
- [ ] **Step 5: Commit** `Garde les saisies refusées jusqu'à ce que l'utilisateur les ferme`.

### Task 4: Petits durcissements de mise en ligne

**Files:**
- Modify: `lib/ui/home_shell.dart`, `lib/ui/operation_form.dart`, `lib/ui/connection_banner.dart`, `lib/domain/receipt_photo.dart`, `firebase.json`
- Test: `test/ui/sign_out_pending_test.dart`, `test/ui/connection_banner_test.dart`, `test/domain/receipt_photo_test.dart`

**Interfaces:** aucune nouvelle.

- [ ] **Step 1: Écrire les tests.** Après une déconnexion, aucune barre de message n'est affichée (`clearSnackBars`). La mention « Hors ligne » n'apparaît qu'après 1,5 s de perte de réseau continue. La photo compressée vise environ 100 Ko (borne dure inchangée à 256 000 octets) et reste lisible (dimensions minimales). `firebase.json` : `Cache-Control: no-cache` pour `/main.dart.js`.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.** Un message d'échec de saisie ne bloque plus les confirmations suivantes (elles s'affichent au-dessus, la file garde au plus une barre d'échec visible).
  Reste de la relecture du logo et de la devise par défaut (mineurs) : corriger le commentaire périmé « Aucune devise par défaut » dans `operation_form.dart` ; retirer la branche `currency == null` devenue morte de `amountError` (après vérification des tests) ; ne déclarer dans `pubspec.yaml` que `assets/brand/logo.png` au lieu de tout le dossier ; ajouter un test « on tape 50 000, on change de puce, le montant est enregistré dans la nouvelle devise » ; effacer le message d'erreur du montant quand on change de devise.
- [ ] **Step 4: Lancer** toute la suite ; attendu : tout passe.
- [ ] **Step 5: Commit** `Durcit la déconnexion, la mention hors ligne, la taille des photos et le cache web`.

### Task 5: Modèle étendu des opérations (change, lien de transfert)

**Files:**
- Modify: `lib/domain/operation.dart`, `firestore.rules`, `test/rules_parity_test.dart`, et tout fichier qui contient un `switch` exhaustif sur `OpKind` (le compilateur les signale : `grep -rn "OpKind" lib`, par exemple `lib/data/operation_repository.dart` `_kindFr`, `lib/ui/book_page.dart`, `lib/ui/operation_form.dart`) pour y traiter `change` (libellé « Change », icône, couleur neutre)
- Test: `test/domain/operation_test.dart`, `test/rules/rules.test.js`, `test/rules/budget.test.js` (les fiches de test des règles reçoivent les trois nouvelles clés, à `null`)

**Interfaces:**
- Produces : `enum OpKind { entree('in'), sortie('out'), change('exchange') }`.
- Produces : `Operation` reçoit `String? transferId`, `Currency? toCurrency`, `int? toAmountCents` (nuls hors change et hors transfert) ; `int effectCents(Currency c)` vaut, pour un change, `-amountCents` dans `currency` et `+toAmountCents` dans `toCurrency`.
- Produces (règles) : `opKeys()` gagne `transferId`, `toCurrency`, `toAmountCents` ; `opEffect(d, currency)` gère `exchange` ; un change exige `toCurrency in ['USD','CDF']`, `toCurrency != currency`, `toAmountCents` entre 1 et 100 000 000 000 ; hors change `toCurrency` et `toAmountCents` valent `null`.

- [ ] **Step 1: Écrire les tests.** Dart : effet d'un change USD→CDF (−10,00 $ et +28 000,00 FC), `fromMap`/`toMap` aller-retour, `transferId` conservé. Règles : création d'un change valide par un caissier du livre (passe) ; mêmes devises, montant nul, montant énorme, `toAmountCents` présent sur une entrée simple (refusés) ; le solde du livre doit bouger des **deux** montants exacts ; un change supprimé annule les deux effets ; **un change ne se modifie pas** (seule la suppression passe) ; une opération portant un `transferId` ne se modifie ni ne se supprime isolément ; parité `rules_parity_test` (clés).
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** domaine et règles ; `isOperationEdit` : `old.kind != 'exchange' || d.status == 'deleted'` et `old.transferId == null`.
- [ ] **Step 4: Lancer** les deux suites ; attendu : tout passe, pire lot toujours ≤ 18.
- [ ] **Step 5: Commit** `Étend l'opération : change USD-CDF et lien de transfert`.

### Task 6: Change USD↔CDF dans un livre

**Files:**
- Modify: `lib/data/operation_repository.dart`, `lib/ui/book_page.dart`
- Create: `lib/ui/exchange_form.dart`
- Test: `test/data/operation_repository_exchange_test.dart`, `test/ui/exchange_form_test.dart`

**Interfaces:**
- Consumes : tâche 5.
- Produces : `Future<String> OperationRepository.recordExchange(String ws, Member by, {required String bookId, required Currency from, required int fromAmountCents, required Currency to, required int toAmountCents, required int rateX100, required DateTime date, String note = ''})` ; un lot (opération + solde, deux devises), nécessite `Permission.transfers`.
- Produces : `Future<void> showExchangeForm(BuildContext, {required Book book, required Member me, required String workspaceId, required OperationRepository operations, required Future<ExchangeRate?> currentRate, DateTime Function()? now})`.

- [ ] **Step 1: Écrire les tests.** Dépôt : après `recordExchange` de 10,00 $ contre 28 000,00 FC, le livre vaut −10,00 $ et +28 000,00 FC ; mêmes devises, montant nul, droit manquant, livre archivé → `OperationException`. Écran : deux champs de montant avec leurs devises, **taux effectif** affiché (« 1 $ = 2 800 FC »), avertissement (sans blocage) si le taux effectif s'écarte de plus de 5 % du taux du jour, devise de départ CDF par défaut, bouton « Changer » dans la page du livre pour qui a le droit ; sans taux du jour, le message habituel ; aucun débordement à 360×640 en texte ×1,5.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter**, titre automatique « Change USD → CDF », catégorie `autre`, suivi par `PendingWrites` et par l'outbox (tâche 3) comme `record`.
- [ ] **Step 4: Lancer** toute la suite ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute le change USD-CDF dans un livre de caisse`.

### Task 7: Transferts entre livres

**Files:**
- Create: `lib/domain/transfer.dart`, `lib/data/transfer_repository.dart`, `lib/ui/transfer_form.dart`, `lib/ui/transfers_sheet.dart`
- Modify: `firestore.rules` (dont la liste des actions de `isAuditCreate`, groupe Directeur-ou-Chargé), `lib/domain/audit_entry.dart`, `lib/ui/audit_page.dart` (phrase française de la nouvelle action : le `switch` est exhaustif), `lib/data/cash_services.dart`, `lib/ui/book_page.dart`, `lib/ui/books_page.dart`, `lib/data/audit_log.dart`, `test/rules_parity_test.dart`
- Test: `test/rules/transfers.test.js`, `test/domain/transfer_test.dart`, `test/data/transfer_repository_test.dart`, `test/ui/transfer_form_test.dart`, `test/ui/transfers_sheet_test.dart`

**Interfaces:**
- Produces : `enum TransferStatus { sent, received, cancelled }`.
- Produces : `class Transfer { String id; String fromBookId; String toBookId; Currency currency; int amountCents; String note; TransferStatus status; String sentByUid; String sentByName; int sentAtMs; String sendOpId; String? receiveOpId; String? receivedByUid; String? receivedByName; int? receivedAtMs; String? cancelledByUid; String? cancelledByName; int? cancelledAtMs; String? cancelOpId; }` avec `fromMap`/`toMap`.
- Produces : `class TransferRepository { TransferRepository(FirebaseFirestore db, AuditLog audit, PendingWrites pending, Outbox outbox); Stream<Loaded<List<Transfer>>> watchForBook(String ws, String bookId); Future<String> send(String ws, Member by, {required Book from, required Book to, required Currency currency, required int amountCents, required int rateX100, required DateTime date, String note = ''}); Future<void> receive(String ws, Member by, Transfer t, {required Book to, required int rateX100, required DateTime date}); Future<void> cancel(String ws, Member by, Transfer t, {required Book from, required int rateX100, required DateTime date}); }` ; `send` + `receive` dans un seul appel côté écran quand le membre a accès aux deux livres.
- Produces (règles) : chemin `workspaces/{ws}/transfers/{id}` ; lecture si le membre actif a accès à `fromBookId` **ou** `toBookId` (requêtes `where fromBookId == b` et `where toBookId == b`, prouvées à l'émulateur ; sinon repli : un miroir sous `books/{b}/transfers`) ; création = lot {transfert `sent`, sortie dans le livre source portant `transferId`, solde source} ; réception = lot {transfert `sent`→`received`, entrée dans le livre destination portant `transferId`, solde destination} ; annulation = lot {transfert `sent`→`cancelled`, entrée inverse dans le livre source, solde source} par un gestionnaire des finances.
- Produces : `AuditAction.transferCancelled` si le budget le permet (D3), sinon le document porte la trace.

- [ ] **Step 1: Écrire les tests.** Règles : l'envoi valide passe ; livre source = livre destination, montant nul, devise inconnue, livre destination archivé ou inexistant, envoi par un membre sans accès au livre source (refusés) ; la jambe de sortie sans transfert créé dans le même lot est refusée ; la réception par un membre sans accès au livre destination est refusée ; **deux réceptions du même transfert** : la seconde est refusée en bloc (statut déjà `received`) ; l'annulation d'un transfert déjà reçu est refusée ; l'annulation par un Caissier est refusée, par le Chargé passe ; l'intérimaire hors période ne reçoit pas ; lecture : membre sans accès aux deux livres refusé, avec accès à l'un des deux accepté (listes par `fromBookId` et par `toBookId`) ; **pire lot ≤ 18 lectures**. Dépôt : l'envoi baisse le livre source, la réception monte le livre destination, le total des deux livres ne change qu'à la réception puis redevient identique ; l'annulation rend le montant ; hors ligne, `send` puis `receive` partent dans l'ordre. Écran : le formulaire propose les livres accessibles, montant, devise (CDF par défaut), note ; « En transit » listé avec « Recevoir » sur le livre destination et « Annuler » pour les gestionnaires ; la page des livres affiche le total « en transit » ; aucun débordement.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.** Titres des jambes : « Transfert vers … » et « Transfert depuis … », catégorie `autre`. Le montant « en transit » du tableau de bord est la somme des transferts `sent` visibles par le membre, par devise.
- [ ] **Step 4: Lancer** les deux suites ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute les transferts entre livres, en deux étapes`.

### Task 8: Déplacer ou copier une opération

**Files:**
- Modify: `lib/data/operation_repository.dart`, `lib/ui/book_page.dart`, `lib/ui/operation_form.dart`
- Create: `lib/ui/move_copy_sheet.dart`
- Test: `test/data/operation_repository_move_test.dart`, `test/ui/move_copy_sheet_test.dart`

**Interfaces:**
- Consumes : `record`, `delete`, `loadPhoto` existants.
- Produces : `Future<String> OperationRepository.copyTo(String ws, Member by, Operation op, {required Book target})` ; `Future<void> OperationRepository.moveTo(String ws, Member by, Operation op, {required Book target})`. Réservés à `Permission.editOrDeleteCash`. Une opération liée à un transfert ou un change ne se déplace pas.

- [ ] **Step 1: Écrire les tests.** Copie : nouvelle opération dans le livre cible avec le même montant, la même devise, le même taux, la même date, la note « Copie de « titre » (livre X, jj/MM/aaaa) » et la pièce jointe ; l'originale ne bouge pas ; les deux soldes sont justes. Déplacement : copie puis suppression de l'originale, avec audit « Déplacée vers … » ; si la suppression échoue après la copie, l'exception le dit (« copiée, mais l'originale n'a pas pu être supprimée »). Livre cible archivé, sans accès, ou même livre : refusé. Caissier : refusé. Écran : l'action apparaît dans le menu d'une opération pour Directeur et Chargé, liste seulement les livres accessibles autres que celui-ci.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** dans cet ordre : créer dans la cible, puis supprimer la source.
- [ ] **Step 4: Lancer** toute la suite ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute le déplacement et la copie d'une opération entre livres`.

### Task 9: Clôtures de caisse

**Files:**
- Create: `lib/domain/closure.dart`, `lib/data/closure_repository.dart`, `lib/ui/closure_form.dart`, `lib/ui/closures_page.dart`
- Modify: `firestore.rules` (liste des actions de `isAuditCreate`, groupe Directeur-ou-Chargé), `lib/domain/audit_entry.dart`, `lib/ui/audit_page.dart` (phrases françaises : `switch` exhaustif), `lib/data/cash_services.dart`, `lib/ui/book_page.dart`, `test/rules_parity_test.dart`
- Test: `test/rules/closures.test.js`, `test/domain/closure_test.dart`, `test/data/closure_repository_test.dart`, `test/ui/closure_form_test.dart`, `test/ui/closures_page_test.dart`

**Interfaces:**
- Produces : `enum ClosureStatus { submitted, validated, deleted }`.
- Produces : `class Closure { String id; String bookId; int expectedUsdCents; int expectedCdfCents; int countedUsdCents; int countedCdfCents; Map<int,int> billsUsd; Map<int,int> billsCdf; /* coupure → nombre */ String note; ClosureStatus status; String submittedByUid; String submittedByName; bool submittedAsInterim; int submittedAtMs; String? validatedByUid; String? validatedByName; int? validatedAtMs; int? validatedBalanceUsdCents; int? validatedBalanceCdfCents; int rev; int get gapUsdCents; int get gapCdfCents; /* compté − attendu */ }`.
- Produces : `class ClosureRepository { ClosureRepository(FirebaseFirestore db, AuditLog audit, PendingWrites pending); Stream<Loaded<List<Closure>>> watchForBook(String ws, String bookId); Future<String> submit(String ws, Member by, {required Book book, required int countedUsdCents, required int countedCdfCents, Map<int,int> billsUsd = const {}, Map<int,int> billsCdf = const {}, String note = ''}); Future<void> validate(String ws, Member by, Closure c, {required Book book}); Future<void> delete(String ws, Member by, Closure c); }`.
- Produces (règles) : chemin `books/{b}/closures/{id}` ; création par un membre actif du livre avec `Permission.closingSubmit` (statut `submitted`, `rev` 1, `validated*` nuls) ; validation par Directeur ou Chargé ayant accès au livre, **autre que celui qui a soumis sauf le Directeur**, qui enregistre `validatedBalance*` égal aux soldes réels du livre (une lecture) et une entrée d'audit `closureValidated` ; suppression logique d'une clôture **non validée** par Directeur ou Chargé avec audit `closureDeleted` ; lecture par tout membre ayant accès au livre. `AuditAction` gagne `closureValidated` et `closureDeleted`. **La soumission n'a pas d'entrée d'audit** : `isAuditCreate` réserve la création d'une entrée au Directeur et au Chargé, et un Caissier doit pouvoir soumettre ; le document de clôture porte lui-même qui, quand et en intérim ou non (`submittedBy*`, `submittedAtMs`, `submittedAsInterim`), et il est inaltérable à ces champs.

- [ ] **Step 1: Écrire les tests.** Règles : la soumission valide passe ; montants négatifs ou énormes, coupures négatives, statut ou `rev` forgés, livre archivé, membre sans accès (refusés) ; la validation par le soumetteur Chargé est refusée, par le Directeur ou un autre Chargé passe ; `validatedBalance*` différent du solde réel refusé ; validation d'une clôture déjà validée refusée ; suppression d'une clôture validée refusée ; un Caissier ne valide ni ne supprime ; **pire lot ≤ 18**. Dépôt : écart = compté − attendu, calculé dans les deux devises ; le solde du livre ne change pas. Écran : saisie du compté et du détail des billets avec total recalculé et écart affiché en couleur ; liste des clôtures du livre avec statut ; « Valider » seulement pour qui en a le droit ; aucun débordement.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.** Coupures USD 100, 50, 20, 10, 5, 1 ; coupures CDF 20 000, 10 000, 5 000, 1 000, 500, 200, 100, 50 ; saisie libre du total quand le détail est vide.
- [ ] **Step 4: Lancer** les deux suites ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute les clôtures de caisse et leur validation`.

### Task 10: Assemblage, droits et documents

**Files:**
- Modify: `lib/ui/book_page.dart`, `lib/ui/books_page.dart`, `lib/ui/home_shell.dart`, `docs/cahier-des-charges.md`, `docs/superpowers/plans/2026-12-21-00-feuille-de-route.md`
- Test: `test/ui/home_shell_cash_test.dart`

**Interfaces:**
- Consumes : tâches 3 à 9.

- [ ] **Step 1: Écrire les tests.** Le tableau des droits du cahier §3 par rôle : Caissier et intérimaire (dans leur période) voient « Changer », « Transférer », « Clôture » dans leurs livres, jamais « Déplacer » ni « Copier » ; Directeur et Chargé voient tout ; l'intérimaire hors période n'en voit aucun. Parcours complet avec les doublures : le Directeur crée deux livres et un taux, ouvre un livre au caissier, le caissier change 10 $ en francs, envoie 5 $ vers l'autre livre, le Directeur reçoit, le caissier soumet une clôture, le Chargé la valide ; soldes et totaux « en transit » justes à chaque étape. Une saisie refusée hors ligne apparaît dans la page des saisies refusées au redémarrage.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Brancher** les actions, mettre à jour le cahier (§4.4, §4.6, §4.7 : décisions D1 à D6) et la feuille de route (plan 2b terminé, plan 3 suivant).
- [ ] **Step 4: Lancer** `dart format`, `flutter analyze`, `flutter test`, la suite de règles et `flutter build web --release` ; attendu : tout passe, aucun message d'analyse.
- [ ] **Step 5: Commit** `Branche changes, transferts, déplacements et clôtures dans l'application`.

---

## Après l'exécution (hors tâches)

Les règles et la version web ne sont publiées qu'avec l'accord du propriétaire : règles d'abord (`firebase deploy --only firestore:rules --project livredecaissertcmali`), puis reconstruction et publication de l'hébergement. Avant de publier : purger toute opération de test qui n'est pas à minuit UTC, vérifier que chaque membre a ses livres ouverts, et décider du **journal** (réservé au Directeur aujourd'hui) et de la **période de grâce** après une fin d'intérim.

## Autocontrôle

- **Couverture du cahier** : §4.4 déplacer ou copier (tâche 8) ; §4.6 transferts (tâche 7) et changes (tâches 5 et 6) ; §4.7 clôture (tâche 9) ; §4.12 audit des clôtures et des annulations (tâches 7 et 9) ; §9 hors ligne (tâche 3). Écarts assumés : régularisation automatique de l'écart d'une clôture, catégories modifiables, période de grâce de l'intérim.
- **Cohérence des noms** : `transferId`, `toCurrency`, `toAmountCents`, `sendOpId`, `receiveOpId`, `validatedBalanceUsdCents` et `validatedBalanceCdfCents` sont les mêmes aux tâches 5, 7 et 9.
- **Proportion** : les corps de fonctions ne sont pas écrits ; chaque tâche fixe signatures, documents, valeurs et tests.
