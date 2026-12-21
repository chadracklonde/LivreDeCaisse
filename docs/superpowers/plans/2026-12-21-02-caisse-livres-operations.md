# Caisse — livres, accès, taux, opérations, audit — Plan d'implémentation (plan 2)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal :** Un caissier saisit des entrées et des sorties dans les livres de caisse que le Directeur lui a ouverts ; le Directeur voit le consolidé, fixe le taux, et le journal d'audit trace ce qui est modifié.

**Architecture :** Tout vit sous `workspaces/{ws}` dans Firestore (cache hors ligne intégré, aucun code serveur). Le **solde de chaque livre est stocké sur le livre** et mis à jour **dans le même lot** que l'opération, avec `FieldValue.increment` ; les règles de sécurité vérifient que le solde bouge exactement du montant de l'opération (essai fait sur l'émulateur : `getAfter` voit bien les incréments, refuse une opération sans mise à jour du solde et refuse un incrément faux). Le tableau de bord ne lit donc que les fiches des livres, pas les opérations : c'est ce qui garde la lecture sous le quota gratuit.

**Tech Stack :** Flutter 3.50.3 / Dart 3.14.3, `material_ui`, `cloud_firestore`, `fake_cloud_firestore` (tests), émulateur Firestore + `@firebase/rules-unit-testing` (règles), `image` (compression des photos, ajouté à la tâche 7).

**Spec :** `docs/cahier-des-charges.md` §3 (droits), §4.3 (taux), §4.4 (livres), §4.5 (opérations), §4.12 (audit), §8 et §9. **Hors de ce plan, volontairement** : transferts, changes, déplacer/copier une opération et clôtures de caisse (plan 2b, qui réutilise le journal d'audit et les soldes de ce plan) ; budgets, récurrences, rapports (plan 6) ; liens avec les factures (plan 4).

## Décisions prises pour ce plan (à contester avant d'exécuter)

- **D1. Soldes sur le livre, vérifiés par les règles** (voir Architecture). Un livre porte `balanceUsdCents` et `balanceCdfCents` ; l'opération et la mise à jour du solde partent dans le même lot.
- **D2. Pas de suppression physique.** « Supprimer » une opération = passer son `status` à `deleted` (le solde est corrigé, la ligne reste, l'audit aussi). Une opération supprimée ne revient pas.
- **D3. Pièce justificative dans Firestore**, pas dans Cloud Storage (Storage demande l'offre payante). Une photo réduite à 250 Ko au plus est stockée en octets dans `books/{b}/attachments/{opId}`, comme les images du profil.
- **D4. Accès par livre = `Member.bookIds`** (déjà présent depuis le plan 1). Le Directeur a tous les livres. Un non-Directeur ne peut **pas lister** la collection `books` (une règle de liste ne peut pas filtrer par identifiant) : il lit chaque livre de sa liste par son identifiant. Le raccourci « reprendre les livres de… » de l'intérim copie la liste d'un autre membre ; il n'y a pas d'automatisme.
- **D5. Taux = entier `rateX100`** : francs congolais pour 1 USD, multipliés par 100 (2 845,50 FC → `284550`). Montants en centimes entiers. Conversion en `BigInt`, arrondi à la moitié supérieure.
- **D6. Les 12 catégories du cahier sont une constante** (`categories.dart`) ; les rendre modifiables est un point ouvert du cahier (§11), pas de ce plan.
- **D7. Lecture hors période d'intérim** : un intérimaire hors période garde la lecture des livres qui lui sont ouverts (droit `viewBooks`), sans écriture.
- **D8. Journal d'audit** : seules les actions du cahier « tracées » le sont — création et modification d'un livre, changement d'accès, taux fixé, modification ou suppression d'une opération. Une simple saisie n'est pas tracée mais porte `createdAsInterim`.
- **D9. Aucun taux, aucune saisie.** Tant qu'aucun taux n'est fixé, personne ne peut enregistrer d'opération (le taux est figé sur chaque opération).

## Global Constraints

- Argent : **centimes entiers**, jamais de `double`. Montant d'une opération : `1 ≤ amountCents ≤ 100000000000`. Taux : `1 ≤ rateX100 ≤ 10000000`.
- Devises : `USD` et `CDF` seulement (valeurs `'USD'` et `'CDF'` dans les documents).
- Offre **Spark uniquement** : aucun code serveur, aucune Cloud Function, aucun Cloud Storage, aucune dépendance qui en demande.
- Tout le code importe `package:material_ui/material_ui.dart` (jamais `flutter/material.dart`). Tout le texte affiché est en **français**.
- Les dates sont des millisecondes UTC entières (`dateToMs` / `dateFromMs` de `lib/domain/member.dart`). La date d'une opération est le minuit **local** du jour choisi.
- Tests : `flutter test` (Dart), règles : `npx --prefix test/rules firebase emulators:exec --only firestore --project demo-livre-de-caisse "npm test --prefix test/rules"`. Avant chaque commit : `dart format`, `flutter analyze` sans message.
- Commits : auteur **Chadrack Londe**, aucune ligne `Co-Authored-By`, aucun lien de session.
- Les règles `firestore.rules` restent « refus par défaut » ; chaque nouveau chemin est décrit explicitement.

## Review Focus

1. **Deux caissiers hors ligne sur le même livre** : leurs lots arrivent l'un après l'autre ; les soldes **s'additionnent**, aucun n'écrase l'autre (tâches 4 et 6).
2. **Montants limites** : `0`, négatif, au-dessus du plafond, trois décimales, virgule ou point, grands montants convertis (précision sur le web) (tâches 1, 4 et 10).
3. **Saisie interdite** : taux jamais fixé, intérimaire hors période, membre révoqué, livre archivé (tâches 4, 6 et 10).
4. **Livre non ouvert** : lecture directe d'une opération ou d'une photo d'un autre livre refusée ; le consolidé n'additionne pas ce que le membre ne voit pas (tâches 3, 4 et 8).
5. **Suppression et modification** : le solde est restitué ; une opération supprimée ne revient pas ; une modification par le Chargé des finances sans entrée d'audit est refusée ; une photo énorme ou illisible est refusée proprement (tâches 4, 6, 7 et 10).

---

## Carte des fichiers

| Fichier | Responsabilité |
|---|---|
| `lib/domain/money.dart` | `Currency`, conversion, mise en forme, lecture d'un montant saisi, consolidation |
| `lib/domain/book.dart` | `BookType`, `Book` |
| `lib/domain/operation.dart` | `OpKind`, `OpStatus`, `Operation`, effet sur le solde, `monthRange` |
| `lib/domain/categories.dart` | les 12 catégories |
| `lib/domain/audit_entry.dart` | `AuditAction`, `AuditEntry` |
| `lib/domain/exchange_rate.dart` | `ExchangeRate` |
| `lib/data/audit_log.dart` | construction et lecture des entrées d'audit |
| `lib/data/book_repository.dart` | livres et accès par livre |
| `lib/data/rate_repository.dart` | taux courant et historique |
| `lib/data/operation_repository.dart` | opérations et photos, lots atomiques |
| `lib/data/cash_services.dart` | regroupe les quatre dépôts pour `AppServices` |
| `lib/domain/receipt_photo.dart` | réduction d'une photo à 250 Ko |
| `lib/ui/books_page.dart`, `book_form.dart`, `rate_sheet.dart`, `book_page.dart`, `operation_form.dart`, `audit_page.dart` | écrans |
| `firestore.rules`, `test/rules/rules.test.js` | règles et leurs tests |

---

### Task 1: Argent

**Files:**
- Create: `lib/domain/money.dart`
- Test: `test/domain/money_test.dart`

**Interfaces:**
- Produces :
  - `enum Currency { usd, cdf }` avec `String get code` (`'USD'`, `'CDF'`), `String get symbol` (`'$'`, `'FC'`) et `static Currency fromCode(String code)` (lève `ArgumentError`).
  - `int convertCents(int amountCents, {required Currency from, required Currency to, required int rateX100})`.
  - `String formatMoney(int cents, Currency currency)`.
  - `int? parseAmount(String input, Currency currency)`.
  - `int consolidateCents({required int usdCents, required int cdfCents, required Currency into, required int rateX100})`.
  - Constantes `maxAmountCents = 100000000000`, `maxRateX100 = 10000000`.

- [ ] **Step 1: Écrire les tests.** Conversion : `convertCents(1000, from: usd, to: cdf, rateX100: 280000) == 2800000` ; l'inverse `convertCents(2800000, from: cdf, to: usd, rateX100: 280000) == 1000` ; même devise → inchangé ; arrondi à la moitié supérieure (`convertCents(1399, from: cdf, to: usd, rateX100: 280000)` vaut `0`, `convertCents(1400, from: cdf, to: usd, rateX100: 280000)` vaut `1`, et `convertCents(-1400, …)` vaut `-1`) ; un montant `maxAmountCents` en USD avec `maxRateX100` ne déborde pas (résultat exact `100000000000 * 10000000 ~/ 100`) ; montant négatif converti avec le même arrondi que son opposé, au signe près. `parseAmount` : `'1250,50'`, `'1 250.5'`, `'1250'`, `' 7 '` donnent `125050`, `125050`, `125000`, `700` ; `''`, `'0'`, `'-5'`, `'1,234'` (trois décimales), `'abc'`, `'1,2,3'`, un montant supérieur à `maxAmountCents` donnent `null`. `formatMoney(125050, usd)` et `formatMoney(280000000, cdf)` : en remplaçant toute espace (y compris insécable) par un espace simple, `'1 250,50 $'` et `'2 800 000 FC'` (le CDF s'affiche sans décimales quand elles sont nulles, avec `,50` sinon). `consolidateCents(usdCents: 1000, cdfCents: 2800000, into: usd, rateX100: 280000) == 2000`, et la même chose `into: cdf` donne `5600000`.
- [ ] **Step 2: Lancer** `flutter test test/domain/money_test.dart` ; attendu : échec (fichier absent).
- [ ] **Step 3: Implémenter `lib/domain/money.dart`** avec les signatures ci-dessus. `convertCents` passe par `BigInt` (exact sur le web) ; `formatMoney` s'appuie sur `intl` (`NumberFormat` en locale `fr`).
- [ ] **Step 4: Lancer** le test ; attendu : tous passent.
- [ ] **Step 5: Commit** `Ajoute les calculs d'argent (devises, taux, conversions)`.

---

### Task 2: Livres, opérations, catégories, taux et audit (domaine)

**Files:**
- Create: `lib/domain/book.dart`, `lib/domain/operation.dart`, `lib/domain/categories.dart`, `lib/domain/audit_entry.dart`, `lib/domain/exchange_rate.dart`
- Test: `test/domain/book_test.dart`, `test/domain/operation_test.dart`, `test/domain/audit_entry_test.dart`

**Interfaces:**
- Consumes : `Currency`, `maxAmountCents` (tâche 1) ; `dateToMs`, `dateFromMs`, `Member`, `Role` (plan 1).
- Produces :
  - `enum BookType { caisseBanque, reserveEpargne, caisseEspeces, capitalProjets }` avec `labelFr` (« Caisse / Banque », « Réserve / Épargne », « Caisse espèces », « Capital / Projets »).
  - `class Book { id, name, type, color (int ARVB), archived, openingUsdCents, openingCdfCents, balanceUsdCents, balanceCdfCents, createdAt (DateTime) }` ; `Map<String,Object?> toCreateMap({required String lastAuditId})` (solde = ouverture) ; `factory Book.fromMap(String id, Map<String,Object?>)` ; `int balanceIn(Currency c)`.
  - `enum OpKind { entree, sortie }` (valeurs dans les documents : `'in'`, `'out'`) ; `enum OpStatus { active, deleted }`.
  - `class Operation { id, bookId, kind, title, currency, amountCents, rateX100, date, categoryId, note, status, createdByUid, createdByName, createdAt, createdAsInterim, updatedAt, lastAuditId, hasAttachment, rev }` ; `toMap()` / `fromMap(String bookId, String id, Map)` ; `int effectCents(Currency c)` (montant signé dans la devise `c`, `0` pour l'autre devise et `0` si supprimée).
  - `({DateTime from, DateTime to}) monthRange(int year, int month)` (minuit local, `to` exclu) ; `DateTime dayStart(DateTime d)`.
  - `class Category { id, labelFr }` ; `const List<Category> categories` (12 éléments, ordre du cahier §4.5) ; `Category categoryById(String id)`. Identifiants : `loyerLocaux, stockAchats, transportLogistique, restaurationMission, santeSocial, equipementDivers, fournitures, facturesTaxes, ventesRecettes, prestations, apportFinancement, autre`.
  - `enum AuditAction { bookCreated, bookUpdated, bookAccessChanged, rateSet, operationEdited, operationDeleted }` ; `class AuditEntry { id, at (DateTime?), uid, name, role, asInterim, action, bookId, targetId, detail }` ; `fromMap(String id, Map)`.
  - `class ExchangeRate { id, rateX100, at (DateTime?), setByName, note }` ; `fromMap`.

- [ ] **Step 1: Écrire les tests.** `Book` : aller-retour `toCreateMap` / `fromMap` ; à la création `balance == opening` dans les deux devises. `Operation` : `effectCents` d'une entrée de 500 USD vaut `500` en USD et `0` en CDF ; d'une sortie de 300 CDF vaut `-300` en CDF ; une opération `deleted` vaut `0` partout ; aller-retour `toMap` / `fromMap`, y compris `kind` sur `'in'`/`'out'` et `date` en millisecondes UTC. `monthRange(2026, 12)` : `from` = `DateTime(2026, 12, 1)`, `to` = `DateTime(2027, 1, 1)` (décembre passe bien à janvier). `categories` : exactement 12, identifiants uniques, `categoryById('autre').labelFr == 'Autre'`, identifiant inconnu → `ArgumentError`. `AuditEntry.fromMap` lit `role`, `action` et un `at` absent (`null`, écriture hors ligne pas encore synchronisée).
- [ ] **Step 2: Lancer** `flutter test test/domain` ; attendu : échec.
- [ ] **Step 3: Implémenter** les cinq fichiers. Les clés des documents sont exactement celles des tableaux « Documents » : livres, taux et audit dans la tâche 3, opérations dans la tâche 4.
- [ ] **Step 4: Lancer** le test ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute le domaine des livres, opérations, taux et audit`.

---

### Task 3: Règles — livres, taux, audit

**Files:**
- Modify: `firestore.rules`, `test/rules/rules.test.js`

**Interfaces — Documents** (sous `workspaces/{ws}/`, chaque clé est obligatoire sauf mention) :

| Chemin | Clés |
|---|---|
| `books/{b}` | `name` (1 à 60 caractères), `type` (un des 4 `BookType.name`), `color` (entier), `archived` (booléen), `openingUsdCents`, `openingCdfCents`, `balanceUsdCents`, `balanceCdfCents` (entiers), `createdAt` (entier), `lastAuditId` (chaîne), `lastOpId` (chaîne ; **absent à la création**, posé ensuite par les écritures de solde, tâche 4) |
| `rates/{id}` | `at` (horodatage serveur), `rateX100`, `setByUid`, `setByName`, `note` (≤ 200), `lastAuditId` |
| `audit/{id}` | `at` (horodatage serveur), `uid`, `name`, `role`, `asInterim` (booléen), `action` (un des 6 `AuditAction.name`), `bookId` (chaîne ou `null`), `targetId` (chaîne ou `null`), `detail` (≤ 300) |

- Produces : trois fonctions d'aide réutilisées par la tâche 4 : `hasBook(ws, b)` (Directeur, ou `b` dans `bookIds` du membre), `canReadBook(ws, b)` (non révoqué et `hasBook`), `auditCreatedWith(ws, id, targetId)` (l'entrée d'audit `id` n'existait pas avant le lot, existe après, a pour `uid` l'appelant et pour `targetId` la cible).

- [ ] **Step 1: Écrire les tests d'émulateur** (nouveau bloc `describe('12. Livres, taux, audit')`, graine : Directeur `dir`, Chargé `fin`, Caissier `cai` avec `bookIds: ['b1']`, Caissier `cai2` sans livre, intérimaire dans sa période `intIn` avec `bookIds: ['b1']`, intérimaire hors période `intPast`, révoqué `rev`).
  - *Livres* : le Directeur crée un livre (lot : livre + entrée d'audit `bookCreated`) ; refusé sans audit, avec un audit d'un autre `targetId`, avec un audit qui existait déjà, avec `balance` différent de `opening`, avec un type inconnu, avec un nom vide ou de 61 caractères, par le Chargé, par le Caissier. Lecture d'un livre (`get`) : le Directeur oui ; `fin` seulement si `bookIds` le contient ; `cai` sur `b1` oui, sur `b2` non ; `cai2` non ; `rev` non ; l'intérimaire hors période oui sur `b1` (D7). **Liste** de `books` : le Directeur oui ; `fin`, `cai` non. Mise à jour par le Directeur de `name`, `color`, `archived` avec audit : oui ; en touchant au solde sans opération : non ; suppression : non pour tous.
  - *Taux* : le Directeur et le Chargé créent un taux (lot : taux + audit `rateSet`) ; refusés pour `cai` et `intIn`, avec `at` différent de l'heure du serveur, `rateX100` à `0`, négatif ou supérieur à `10000000`, un `setByUid` qui n'est pas l'appelant, sans audit. Mise à jour et suppression : non pour tous. Lecture : tout membre actif oui, révoqué et intérimaire hors période non, non connecté non.
  - *Audit* : lecture et liste pour le Directeur et le Chargé seulement ; création seulement avec `uid` = l'appelant, `at` = heure du serveur, `asInterim` égal à « mon rôle est intérim », une `action` connue, `detail` ≤ 300 ; mise à jour et suppression : non pour tous, Directeur compris.
- [ ] **Step 2: Lancer** les tests d'émulateur ; attendu : les nouveaux tests échouent.
- [ ] **Step 3: Ajouter à `firestore.rules`** les chemins `books/{b}`, `rates/{id}`, `audit/{id}` sous `workspaces/{ws}` et les trois fonctions d'aide, sans toucher aux règles du plan 1. L'accès aux membres passe par les fonctions déjà présentes (`isActiveMember`, `isNotRevokedMember`, `memberRole`, `myMember`, `isDirector`).
- [ ] **Step 4: Lancer** toute la suite d'émulateur ; attendu : les 112 tests du plan 1 et les nouveaux passent.
- [ ] **Step 5: Commit** `Ajoute les règles des livres, du taux et du journal d'audit`.

---

### Task 4: Règles — opérations et pièces justificatives

**Files:**
- Modify: `firestore.rules`, `test/rules/rules.test.js`
- Create: `test/rules_parity_test.dart`

**Interfaces — Documents** :

| Chemin | Clés |
|---|---|
| `books/{b}/operations/{op}` | `kind` (`'in'`/`'out'`), `title` (1 à 120), `currency`, `amountCents`, `rateX100`, `date` (entier), `categoryId` (un des 12 identifiants), `note` (≤ 500), `status` (`'active'`/`'deleted'`), `createdByUid`, `createdByName`, `createdAt` (entier), `createdAsInterim` (booléen), `updatedAt` (entier ou `null`), `lastAuditId` (chaîne ou `null`), `hasAttachment` (booléen), `rev` (entier) |
| `books/{b}/attachments/{op}` | `bytes` (octets, ≤ 256000), `contentType` (`'image/jpeg'`) |

- Consumes : `hasBook`, `canReadBook`, `auditCreatedWith` (tâche 3).
- Règles de fond à écrire (le **solde du livre** est le cœur) :
  - **Création d'une opération** : par un membre actif (intérimaire dans sa période), avec accès au livre, livre non archivé, `createdByUid` = l'appelant, `createdAsInterim` = « rôle intérim », `status = 'active'`, `rev = 1`, `updatedAt` et `lastAuditId` à `null`, montants et taux dans les bornes, catégorie connue ; **et** `getAfter(livre).balance… == get(livre).balance… + effet` dans la devise de l'opération, l'autre devise inchangée, **et** le livre mis à jour dans ce lot porte `lastOpId` = cette opération.
  - **Mise à jour** : seulement le Directeur et le Chargé (accès au livre, livre non archivé) ; clés modifiables = toutes sauf `createdByUid`, `createdByName`, `createdAt`, `createdAsInterim` ; `rev = ancien + 1` ; l'opération doit être `active` avant (une supprimée ne revient pas) ; solde final = solde initial + effet nouveau − effet ancien, dans chaque devise (un changement de devise ou de montant touche donc les deux champs) ; `lastAuditId` change et `auditCreatedWith(…, id de l'opération)` est vrai. Suppression physique : jamais.
  - **Mise à jour du livre par solde** : par un membre habilité à écrire dans ce livre, **seules** les clés `balanceUsdCents`, `balanceCdfCents`, `lastOpId` changent, et l'opération nommée par `lastOpId` a bien changé dans ce lot (`rev` après = `rev` avant + 1, ou 1 si elle n'existait pas).
  - **Photo** : création par qui peut enregistrer dans le livre, si l'opération du lot porte `hasAttachment = true` ; remplacement par le Directeur et le Chargé seulement ; jamais de suppression ; lecture comme `canReadBook`.

- [ ] **Step 1: Écrire les tests d'émulateur** (bloc `describe('13. Opérations')`, mêmes membres que la tâche 3, plus un livre `b1` à solde `balanceUsdCents: 1000, balanceCdfCents: 0` et `b2` archivé). Écrire d'abord **le cas de base** : lot { création de l'opération entrée 500 USD + `update` du livre avec `increment(500)` et `lastOpId` } accepté par `cai` ; puis :
  - *Soldes* : refus sans mise à jour du solde ; refus avec un incrément faux (300 pour 500) ; refus si l'autre devise bouge ; refus d'un `update` de livre par `cai` sans opération dans le lot ; sortie de 300 acceptée avec `increment(-300)` ; **deux lots successifs d'incréments de deux caissiers** (`cai` puis `intIn`, calculés chacun sur l'état de départ) : le solde final est la somme des deux (Review Focus 1).
  - *Qui et quand* : refus pour `cai2` (pas ce livre), `rev` (révoqué), `intPast` (hors période), `intIn` sur un livre non ouvert, livre archivé `b2`, `createdByUid` d'un autre, `createdAsInterim` faux (vrai exigé pour `intIn`, faux pour `cai`), `status = 'deleted'` à la création, `rev` ≠ 1.
  - *Bornes* : `amountCents` à `0`, `-1`, `100000000001`, `1.5` ; `rateX100` à `0` ; devise `'EUR'` ; catégorie inconnue ; titre vide ou de 121 caractères ; note de 501.
  - *Modification* : le Chargé modifie un montant de 500 à 800 (lot : opération + `increment(300)` + audit `operationEdited`) ; refusé sans audit, avec un audit réutilisé d'un lot précédent, avec `rev` inchangé, par `cai` ou `intIn`, pour une opération déjà `deleted` ; changement de devise USD → CDF corrige les deux soldes ; suppression logique (`status = 'deleted'`, `increment(-500)`, audit `operationDeleted`) acceptée, puis réactivation refusée ; suppression physique refusée pour tous, Directeur compris.
  - *Photo* : `cai` ajoute une photo de 256000 octets dans un lot qui crée l'opération avec `hasAttachment = true` ; refusé à 256001 octets, sans `hasAttachment`, par `cai2` ; lecture refusée à `cai2` et aux autres livres (Review Focus 4) ; remplacement par `fin` accepté, par `cai` refusé.
  - *Plafond d'accès aux documents* : le lot le plus lourd (modification avec changement de devise + audit + photo remplacée) passe sans dépasser la limite de lectures de documents des règles.
- [ ] **Step 2: Lancer** les tests ; attendu : les nouveaux échouent.
- [ ] **Step 3: Ajouter à `firestore.rules`** les chemins et les règles décrits. Si l'émulateur refusait de comparer `getAfter` à un incrément pour une raison nouvelle, s'arrêter et le signaler plutôt que d'affaiblir la règle.
- [ ] **Step 4: Écrire `test/rules_parity_test.dart`** : lit `firestore.rules` et vérifie que chacun des 12 `categories[i].id`, des 4 `BookType.name` et des 6 `AuditAction.name` y figure ; ainsi une catégorie ajoutée côté Dart sans les règles fait échouer la suite.
- [ ] **Step 5: Lancer** la suite d'émulateur complète et `flutter test test/rules_parity_test.dart` ; attendu : tout passe.
- [ ] **Step 6: Commit** `Ajoute les règles des opérations avec soldes vérifiés`.

---

### Task 5: Dépôts — audit, livres, taux

**Files:**
- Create: `lib/data/audit_log.dart`, `lib/data/book_repository.dart`, `lib/data/rate_repository.dart`
- Test: `test/data/audit_log_test.dart`, `test/data/book_repository_test.dart`, `test/data/rate_repository_test.dart`

**Interfaces:**
- Consumes : domaine des tâches 1 et 2 ; `Member`, `CannotModifyDirector` (plan 1) ; les documents de la tâche 3.
- Produces :
  - `class AuditLog { AuditLog(FirebaseFirestore db); String newId(String ws); Map<String,Object?> entryMap({required Member by, required AuditAction action, String? bookId, String? targetId, String detail = ''}); void addTo(WriteBatch batch, String ws, String id, Map<String,Object?> entry); Stream<List<AuditEntry>> watchRecent(String ws, {int limit = 100}); }` — `at` vaut `FieldValue.serverTimestamp()`, `asInterim` vaut « `by.role == Role.caissierInterim` », `watchRecent` trie du plus récent au plus ancien.
  - `class BookRepository { BookRepository(FirebaseFirestore db, AuditLog audit); Stream<List<Book>> watchBooks(String ws, Member me); Future<String> createBook(String ws, Member by, {required String name, required BookType type, required int color, int openingUsdCents = 0, int openingCdfCents = 0}); Future<void> updateBook(String ws, Member by, String bookId, {String? name, int? color, bool? archived}); Future<void> setAccess(String ws, Member by, String uid, List<String> bookIds); }`
    - `watchBooks` : pour le Directeur, un flux sur la collection ; pour les autres, un flux par identifiant de `me.bookIds` (D4), recombinés en une liste triée par nom, un livre absent ou refusé étant ignoré.
    - `setAccess` refuse le Directeur (`CannotModifyDirector`), et écrit dans **un seul lot** la liste d'accès et une entrée `bookAccessChanged`.
  - `class RateRepository { RateRepository(FirebaseFirestore db, AuditLog audit); Stream<ExchangeRate?> watchCurrent(String ws); Stream<List<ExchangeRate>> watchHistory(String ws, {int limit = 50}); Future<void> setRate(String ws, Member by, int rateX100, {String note = ''}); }` — `setRate` refuse hors `1…maxRateX100` (`ArgumentError`) et écrit taux + audit `rateSet` dans un lot.

- [ ] **Step 1: Écrire les tests** (`FakeFirebaseFirestore`). `createBook` : écrit le livre (`balance == opening`, `archived == false`, `lastAuditId` = identifiant de l'entrée) et l'entrée d'audit `bookCreated` de `by`, dans le même lot. `watchBooks` : le Directeur voit tout ; un caissier dont `bookIds = ['b1']` ne voit que `b1` ; un identifiant de la liste sans document est ignoré ; l'ajout d'un livre à la liste apparaît dans le flux. `updateBook` : n'écrit que les champs donnés, change `lastAuditId`, ajoute l'audit. `setAccess` : met à jour `bookIds` et trace l'audit ; sur le Directeur lève `CannotModifyDirector`. `setRate` : `rateX100: 0` et `10000001` lèvent `ArgumentError` ; un taux valide écrit le taux et son audit ; `watchCurrent` rend le plus récent des deux taux successifs et `null` quand il n'y en a aucun ; `watchHistory` les rend du plus récent au plus ancien. `AuditLog.entryMap` pour un intérimaire donne `asInterim: true`.
- [ ] **Step 2: Lancer** `flutter test test/data` ; attendu : les nouveaux échouent.
- [ ] **Step 3: Implémenter** les trois dépôts ; un écrivain d'un lot ne contient que les champs que les règles de la tâche 3 acceptent.
- [ ] **Step 4: Lancer** le test ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute les dépôts de l'audit, des livres et du taux`.

---

### Task 6: Dépôt — opérations

**Files:**
- Create: `lib/data/operation_repository.dart`, `lib/data/cash_services.dart`
- Test: `test/data/operation_repository_test.dart`

**Interfaces:**
- Consumes : tâches 1, 2 et 5 ; documents de la tâche 4.
- Produces :
  - `class OperationRepository { OperationRepository(FirebaseFirestore db, AuditLog audit); Stream<List<Operation>> watchMonth(String ws, String bookId, int year, int month); Future<String> record(String ws, Member by, {required String bookId, required OpKind kind, required String title, required Currency currency, required int amountCents, required int rateX100, required DateTime date, required String categoryId, String note = '', Uint8List? photo}); Future<void> edit(String ws, Member by, {required Operation before, required Operation after, Uint8List? newPhoto}); Future<void> delete(String ws, Member by, Operation op); Future<Uint8List?> loadPhoto(String ws, String bookId, String opId); }`
  - `class OperationException implements Exception { final String messageFr; }` pour les refus côté client : montant hors bornes, taux absent, titre vide.
  - `class CashServices { const CashServices({required this.books, required this.operations, required this.rates, required this.audit}); }` avec `factory CashServices.fromFirestore(FirebaseFirestore db)`.

- [ ] **Step 1: Écrire les tests** (`FakeFirebaseFirestore`, livre de départ à 1000 USD). `record` : un seul lot écrit l'opération (`rev: 1`, `status: 'active'`, `createdByName`, `createdAsInterim`, `hasAttachment`) et fait `increment` du solde dans la **bonne devise seulement**, avec `lastOpId` ; une entrée de 500 USD donne 1500, une sortie de 300 CDF laisse le solde USD intact et met le CDF à −300. **Deux appels `record` successifs** s'additionnent (Review Focus 1). `record` avec `photo` écrit `books/{b}/attachments/{op}` et `hasAttachment: true`. Validation côté client avant toute écriture : `amountCents` à `0`, négatif ou au-dessus de `maxAmountCents`, `rateX100` à `0`, titre vide, catégorie inconnue → `OperationException`, rien d'écrit. `edit` : opération 500 → 800 USD donne un solde de +300, `rev` passe à 2, `lastAuditId` change, une entrée `operationEdited` est ajoutée ; changement de devise USD → CDF corrige les deux soldes. `delete` : `status: 'deleted'`, solde restitué, `rev + 1`, entrée `operationDeleted` ; supprimer deux fois la même opération n'applique la restitution qu'une fois (la seconde lève `OperationException`). `watchMonth` : ne rend que les opérations du mois demandé, de la plus récente à la plus ancienne, suppressions comprises ; décembre 2026 n'inclut ni le 30 novembre ni le 1er janvier ; la fin de mois à 23 h 59 reste dans le mois. `loadPhoto` rend les octets ou `null`.
- [ ] **Step 2: Lancer** `flutter test test/data/operation_repository_test.dart` ; attendu : échec.
- [ ] **Step 3: Implémenter** les deux fichiers. Les écritures de solde utilisent `FieldValue.increment` (jamais une valeur absolue) ; `watchMonth` interroge `date >= from` et `date < to` sans filtre sur `status` (pas d'index composite à déployer).
- [ ] **Step 4: Lancer** le test ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute le dépôt des opérations avec soldes atomiques`.

---

### Task 7: Photo de pièce justificative

**Files:**
- Modify: `pubspec.yaml` (ajouter `image`, la dernière version stable de la série 4)
- Create: `lib/domain/receipt_photo.dart`
- Test: `test/domain/receipt_photo_test.dart`

**Interfaces:**
- Produces : `Uint8List compressReceiptPhoto(Uint8List bytes)` — rend un JPEG d'au plus `maxImageBytes` (250 × 1024, déjà défini dans `lib/domain/organization.dart`), côté le plus long limité à 1280 px ; lève `ReceiptPhotoException` (`messageFr` : « Cette image est illisible. ») si les octets ne sont pas une image.

- [ ] **Step 1: Écrire les tests.** Une image générée de 4000 × 3000 pixels bruités donne un JPEG ≤ 256000 octets dont le plus long côté est ≤ 1280 ; une petite image de 100 × 80 reste à ses dimensions ; une image déjà petite et légère n'est pas agrandie ; des octets quelconques (`[1, 2, 3]`) et un tableau vide lèvent `ReceiptPhotoException` ; une image qu'aucune qualité ne ramène sous 250 Ko (bruit pur 1280 × 1280) est réduite davantage plutôt que refusée (Review Focus 5).
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.** Réduire d'abord la taille, puis baisser la qualité par paliers (de 80 vers 40), puis réduire encore la taille si besoin.
- [ ] **Step 4: Lancer** ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute la réduction des photos de pièces justificatives`.

---

### Task 8: Écran d'accueil — livres et consolidé

**Files:**
- Create: `lib/ui/books_page.dart`, `lib/ui/book_form.dart`
- Test: `test/ui/books_page_test.dart`

**Interfaces:**
- Consumes : `BookRepository`, `RateRepository`, `Member`, `Permission.manageBooks` / `viewBooks`, `consolidateCents`, `formatMoney`.
- Produces : `class BooksPage extends StatefulWidget` avec `BooksPage({required Member me, required String workspaceId, required BookRepository books, required RateRepository rates, required void Function(Book) onOpenBook, DateTime Function() now = DateTime.now})` ; `Future<void> showBookForm(BuildContext, {Book? existing, required BookRepository books, required String workspaceId, required Member me})`.

- [ ] **Step 1: Écrire les tests de widget.** Un caissier ouvert sur `b1` ne voit **que** `b1` (aucune trace du nom ni du solde des autres) ; le Directeur voit tout et le bouton « Nouveau livre » ; le Chargé et le Caissier ne l'ont pas. Le consolidé additionne seulement les livres **affichés** (Review Focus 4), converti avec le taux courant dans la devise choisie ; basculer USD ↔ CDF le recalcule et le choix est mémorisé (`shared_preferences`, clé `displayCurrency`). Sans taux fixé, le consolidé affiche chaque devise séparément avec « Taux du jour non fixé ». Un livre archivé est masqué, avec un interrupteur « Afficher les archivés » pour le Directeur seulement. Toucher une ligne appelle `onOpenBook`. Le formulaire exige un nom, refuse un nom de plus de 60 caractères et des soldes d'ouverture mal saisis ; à la création il appelle `createBook`, à la modification `updateBook` (nom, couleur, archivage).
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** les deux fichiers.
- [ ] **Step 4: Lancer** ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute l'accueil des livres avec le solde consolidé`.

---

### Task 9: Taux du jour

**Files:**
- Create: `lib/ui/rate_sheet.dart`
- Test: `test/ui/rate_sheet_test.dart`

**Interfaces:**
- Consumes : `RateRepository`, `parseAmount`, `Permission.setExchangeRate`.
- Produces : `Future<void> showRateSheet(BuildContext, {required RateRepository rates, required String workspaceId, required Member me})` ; `class RateBadge extends StatelessWidget` (`RateBadge({required Stream<ExchangeRate?> current, required bool canEdit, required VoidCallback onEdit})`) affichant « 1 USD = 2 845,50 FC » ou « Taux du jour non fixé ».

- [ ] **Step 1: Écrire les tests.** Le badge n'a de bouton de modification que si `canEdit` ; la feuille affiche l'historique (qui, quand, note) du plus récent au plus ancien ; elle refuse `0`, un texte, trois décimales et un taux de plus de 100 000 FC ; `2845,50` appelle `setRate` avec `284550` ; le Caissier et l'intérimaire ne voient pas le champ de saisie, seulement l'historique.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.**
- [ ] **Step 4: Lancer** ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute la saisie du taux du jour et son historique`.

---

### Task 10: Opérations d'un livre

**Files:**
- Create: `lib/ui/book_page.dart`, `lib/ui/operation_form.dart`
- Test: `test/ui/book_page_test.dart`, `test/ui/operation_form_test.dart`

**Interfaces:**
- Consumes : `OperationRepository`, `RateRepository`, `Operation`, `categories`, `compressReceiptPhoto`, `PickImage`, `PickDate` (plan 1), `Permission.recordCash` / `editOrDeleteCash`.
- Produces : `class BookPage extends StatefulWidget` avec `BookPage({required Book book, required Member me, required String workspaceId, required OperationRepository operations, required RateRepository rates, PickImage? pickImage, PickDate? pickDate, DateTime Function() now = DateTime.now})` ; `Future<void> showOperationForm(BuildContext, {required OpKind kind, Operation? existing, required Book book, required Member me, required String workspaceId, required OperationRepository operations, required int rateX100, PickImage? pickImage, PickDate? pickDate})`.

- [ ] **Step 1: Écrire les tests.** *Liste* : opérations du mois courant, flèches pour changer de mois, total du mois ; la recherche filtre sur le titre, la note et la catégorie ; une opération supprimée apparaît barrée et ne compte pas dans le total ; la mention « intérim » apparaît sur celles de `createdAsInterim` ; l'icône de pièce jointe ouvre la photo. *Droits* : les boutons « Entrée » et « Sortie » n'existent que si `me.can(recordCash, now)` (donc pas pour un intérimaire hors période, qui voit la liste en lecture seule, ni pour un livre archivé) ; les actions « Modifier » et « Supprimer » seulement avec `editOrDeleteCash` (Directeur, Chargé) ; sans taux fixé, les boutons sont remplacés par « Fixez d'abord le taux du jour » (D9). *Formulaire* : le titre, le montant et la catégorie sont obligatoires ; le montant est lu avec `parseAmount` (« 1 250,5 » accepté, « 0 », « -3 », « 1,234 » refusés avec un message) ; la devise USD/CDF se choisit ; la date par défaut est aujourd'hui et ne peut pas dépasser demain ; le taux affiché est celui du jour, figé à l'enregistrement ; une photo passe par `compressReceiptPhoto` et une image illisible affiche « Cette image est illisible. » sans rien enregistrer ; un double appui sur « Enregistrer » n'écrit qu'**une** opération ; à la modification le formulaire pré-remplit `existing`. La suppression demande une confirmation.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** les deux fichiers.
- [ ] **Step 4: Lancer** ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute la saisie et la liste des opérations d'un livre`.

---

### Task 11: Accès par livre, dans l'équipe

**Files:**
- Modify: `lib/ui/team_page.dart`, `lib/ui/home_shell.dart`, `lib/ui/app_root.dart`, `lib/app.dart`, `lib/main.dart`, et les tests existants qui construisent `AppServices` ou `HomeShell`
- Test: `test/ui/team_books_test.dart`

**Interfaces:**
- Consumes : `BookRepository.setAccess` et `watchBooks` (tâche 5), `Permission.manageTeam`.
- Produces : une action « Livres » sur chaque membre non-Directeur de `TeamPage`, qui ouvre une feuille avec une case par livre non archivé, un bouton « Reprendre les livres de… » (liste des autres membres non révoqués) et « Enregistrer ». `TeamPage` reçoit un paramètre `BookRepository books`. **Câblage commun fait ici** pour que l'application compile : `AppServices` et `HomeShell` reçoivent `final CashServices cash`, `main.dart` construit `CashServices.fromFirestore(db)`, `app_root.dart` le transmet, `HomeShell` passe `cash.books` à `TeamPage` ; les doublures de test utilisent un `FakeFirebaseFirestore`.

- [ ] **Step 1: Écrire les tests.** L'action n'existe pas pour le Directeur ; cocher deux livres puis enregistrer appelle `setAccess` avec ces deux identifiants ; « Reprendre les livres de… » coche exactement les livres de l'autre membre ; les livres archivés ne sont pas proposés mais ceux déjà accordés et archivés restent listés (grisés) ; la feuille indique le nombre de livres accordés sur la ligne du membre ; un caissier sans aucun livre est signalé « Aucun livre ».
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter** dans `team_page.dart` et adapter les appels existants (tests du plan 1 compris).
- [ ] **Step 4: Lancer** toute la suite Dart ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute le choix des livres accessibles à chaque membre`.

---

### Task 12: Journal d'audit

**Files:**
- Create: `lib/ui/audit_page.dart`
- Test: `test/ui/audit_page_test.dart`

**Interfaces:**
- Consumes : `AuditLog.watchRecent` (tâche 5).
- Produces : `class AuditPage extends StatefulWidget` avec `AuditPage({required String workspaceId, required AuditLog audit})` — liste du plus récent au plus ancien : date et heure, nom, rôle, phrase en français de l'action, détail ; mention « intérim » si `asInterim` ; « Voir plus » charge 100 entrées de plus ; une entrée dont l'heure n'est pas encore connue (écriture hors ligne) affiche « En attente de synchronisation ».

- [ ] **Step 1: Écrire les tests.** Ordre décroissant ; les six actions ont chacune une phrase française distincte ; la mention intérim ; « Voir plus » n'apparaît que s'il reste des entrées ; liste vide → « Aucune action tracée pour l'instant ».
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Implémenter.**
- [ ] **Step 4: Lancer** ; attendu : tout passe.
- [ ] **Step 5: Commit** `Ajoute la page du journal d'audit`.

---

### Task 13: Assemblage et navigation par droits

**Files:**
- Modify: `lib/ui/home_shell.dart`
- Test: `test/ui/home_shell_cash_test.dart`

**Interfaces:**
- Consumes : tout ce qui précède.
- Consumes aussi : le câblage `cash` de la tâche 11.
- Produces : destinations : **Accueil** = `BooksPage` (remplace `_HomePlaceholder`) avec `RateBadge` et ouverture de `BookPage`, **Journal** (droit `viewAudit`), en plus d'Équipe et du Profil de la radio déjà présents.

- [ ] **Step 1: Écrire les tests** reprenant le tableau des droits du cahier §3 : le Directeur voit Accueil, Équipe, Profil, Journal ; le Chargé voit Accueil, Profil, Journal ; le Caissier et l'intérimaire dans sa période ne voient qu'Accueil (donc pas de barre de navigation) ; l'intérimaire hors période voit l'accueil en lecture seule, sans boutons de saisie ; un membre révoqué pendant l'affichage retombe sur l'écran du plan 1. Un parcours complet avec les doublures : le Directeur crée un livre, fixe le taux, ouvre le livre au caissier ; le caissier enregistre une entrée de 500 USD ; le solde du livre et le consolidé du Directeur affichent 500 USD.
- [ ] **Step 2: Lancer** ; attendu : échec.
- [ ] **Step 3: Brancher** les destinations dans `home_shell.dart`.
- [ ] **Step 4: Lancer** `dart format`, `flutter analyze`, `flutter test`, puis la suite d'émulateur ; attendu : tout passe, aucun message d'analyse.
- [ ] **Step 5: Commit** `Branche la caisse dans l'application et la navigation par droits`.

---

## Après l'exécution (hors tâches)

Les règles et la version web ne sont publiées qu'avec l'accord du propriétaire : `firebase_deploy` pour `firestore` (règles), puis reconstruction et publication de l'hébergement. Les règles de ce plan **ajoutent** des chemins sans modifier ceux du plan 1 : un client du plan 1 reste valable.

## Autocontrôle

- **Couverture du cahier** : §3 (droits : tâches 3, 4, 13), §4.3 (taux : 5, 9), §4.4 (livres, accès, consolidé : 3, 5, 8, 11), §4.5 (opérations, catégories, photo, modification, liste, recherche, mois : 2, 4, 6, 7, 10), §4.12 (audit : 3, 5, 12). Écarts assumés : transferts, changes, clôtures (2b) ; modifier la liste des catégories (§11 du cahier) ; « déplacer ou copier une opération » (2b).
- **Cohérence des noms** : `rateX100`, `lastAuditId`, `lastOpId`, `rev`, `effectCents`, `balanceUsdCents` et `balanceCdfCents` sont les mêmes dans les tâches 2, 3, 4, 5, 6.
- **Proportion** : les corps de fonctions ne sont pas écrits ; chaque tâche fixe signatures, documents, valeurs du cahier et tests.
