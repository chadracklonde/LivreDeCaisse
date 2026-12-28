# Plan 4c — Réponses du propriétaire — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** appliquer les réponses du propriétaire aux huit questions du bilan du plan 4 : délai d'envoi propre à chaque intérim, accès permanent aux paiements annulés, une ligne par facture à examiner, écarts de taux marqués « vus », « Payée (non confirmé) », et trois textes corrigés.

**Architecture:** le délai est un champ entier facultatif `interimGraceDays` de la fiche du membre et de l'invitation. Les règles lisent déjà cette fiche dans `canRecordIn` : aucune lecture de plus. Le reste est dans l'application : une fonction pure (`invoicesToReview`) alimente l'accueil et une nouvelle page, et une mémoire de l'appareil (`SeenRateGaps`) retient les écarts vus.

**Tech Stack:** Flutter 3.50 / Dart 3.14, cloud_firestore, shared_preferences, pdf ; tests avec fake_cloud_firestore et l'émulateur Firestore (Node 22, Java 21). Aucun paquet nouveau.

**Spec:** `docs/cahier-des-charges.md` (§3, §4.6, §4.11, §5.2, §5.3) et `docs/superpowers/plans/2026-12-23-04b-bilan-decisions.md` (§5, questions 1 à 8), avec les décisions R54 à R58 ci-dessous.

## Décisions

| N° | Décision | Coût si elle est fausse |
|---|---|---|
| Q1 | Bouton permanent « Voir les paiements annulés » à l'accueil, pour le Directeur et le Chargé des finances. | Un bouton de plus à l'accueil. |
| Q4 | Délai par intérim, `interimGraceDays`, entier de 0 à 30, choisi par le Directeur avec la période. **Absent = 7.** | Trop court : des saisies faites hors ligne sont refusées. Trop long : un intérimaire qui recule l'horloge de son téléphone peut saisir plus longtemps. |
| Q5 | Une ligne par facture à examiner ; 5 au plus à l'accueil, puis « Voir tout ». | Au-delà de 5, un appui de plus. |
| R54 | PDF du client : « à vérifier » disparaît de la ligne d'un paiement dans l'autre devise ; « non déduit du reste » reste. | Le client lit « non déduit » sans savoir que la radio vérifie. |
| R55 | Limite des annulations : 50 → 300. Fenêtre de 30 jours et moins de 10 opérations par jour : aucun effet sur l'offre gratuite. | Au pire 300 lectures à une ouverture. |
| R56 | « Payée (non confirmé) » et « Partiellement payée (non confirmé) » tant que le serveur n'a pas confirmé les paiements. PDF inchangé. | Une pastille plus longue. |
| R57 | **Aucune limite de `rateX100` dans les règles. Rien à construire.** Le taux est fixé à la main, selon son évolution ; une limite refuserait les paiements faits hors ligne à l'ancien taux. | Une application modifiée peut enregistrer un faux taux sans alerte. Risque accepté et écrit dans le bilan. |
| R58 | L'alerte d'écart de taux a une liste « vu » **par personne et par appareil**. Aucune règle ne change. | Deux responsables marquent chacun de leur côté, et une personne aussi sur chacun de ses appareils. |
| R61 | Ajoutée à la relecture de la tâche 3 : la facture annulée avec un paiement est le **premier** motif et la première ligne. | Aucun : ce motif ne se combine avec aucun autre. |

Choix faits à la lecture du code :

- **C1 — Pas de `null` en base.** `interimGraceDays` est écrit seulement s'il existe : `m.get('interimGraceDays', 7)` rendrait `null` pour un champ nul, et toute saisie serait refusée. Quitter le rôle d'intérimaire l'efface (`FieldValue.delete()`).
- **C2 — L'invitation porte aussi le délai.** L'adhésion doit recopier la même valeur ; l'absence y vaut 7.
- **C3 — Rétention des écarts vus.** Une purge simple à 30 jours ferait revenir chaque mois un taux négocié. La date d'une marque est donc renouvelée tant que son paiement est parmi les factures chargées ; sinon elle expire après 30 jours. 300 marques au plus, les plus récentes.
- **C4 — Une facture, une ligne**, même avec deux motifs : les motifs sont réunis dans la ligne.
- **C5 — Modifier le délai ne rejoue rien.** L'allonger n'envoie pas de nouveau une saisie déjà refusée ; le raccourcir peut refuser des saisies en attente.
- **C6 — Livre.** La tuile sait qu'un paiement est annulé si sa contre-écriture est dans le **mois affiché**. Annulé un autre mois, la phrase reste : le savoir coûterait une lecture de plus.

## Global Constraints

- **Offre gratuite Firebase (Spark) seulement** : ni facturation, ni Cloud Functions, ni SMS, ni Storage. **Ne jamais déployer.**
- Tout champ entier est contrôlé par `is int` dans les règles, même inchangé (`9500.0 == 9500` pour elles).
- Montants : entiers en centimes, au plus `maxAmountCents` (100000000000). Taux : entier ×100, au plus 10000000.
- Dates de jour à minuit UTC (`dayStart`). Les bornes d'intérim restent des instants, inchangées.
- Lectures des règles : 10 par écriture et 18 par lot au plus. Encaisser 15, annuler 14, accepter un excédent 2 : ces chiffres ne montent pas. Limite de 1000 expressions par requête : la marge reste d'au moins 11.
- Honnêteté : ce que le serveur n'a pas confirmé ne se donne pas pour certain (R38, R46) ; une liste pleine ou partielle le dit ; R56 remplace R52 pour l'affichage.
- Tous les textes de l'interface sont en français. Import d'interface : `package:material_ui/material_ui.dart`.
- Chaque écran modifié tient à **400 px de large avec un texte à 1,6**, sans débordement ; cibles d'appui d'au moins 48 px.
- Fin de tâche : `dart format lib test && flutter analyze && flutter test`, sans erreur ; suite des règles si elles changent.
- Commits en français, au nom de Chadrack Londe (identité du dépôt), **sans ligne ajoutée en fin de message**.

Commandes :

```bash
export PATH=/opt/flutter/bin:$PATH
flutter test <fichiers>
npx --prefix test/rules firebase emulators:exec --only firestore --project demo-livre-de-caisse "npm test --prefix test/rules"
```

## Review Focus

1. **Délai de 0 jour** : la saisie encore en attente à la fin est perdue. L'intérimaire doit être prévenu **pendant** sa période, et aucun texte ne doit dire « 0 jours après la fin » → tâche 1.
2. **L'intérimaire, ou l'invité, allonge son propre délai** : refusé par les règles, seul ou avec un changement de nom, et à l'adhésion → tâche 1.
3. **Ancienne fiche ou invitation sans le champ** : tout continue à 7 jours, renommage, révocation et adhésion compris → tâche 1.
4. **Beaucoup de factures à examiner** (40) : cinq lignes à l'accueil, un seul « Voir tout », les soldes restent accessibles → tâche 3.
5. **« Partiellement payée (non confirmé) » avec « En retard » et « Payé en trop »** à 400 px et texte 1,6 : retour à la ligne, aucun débordement → tâche 4.

## File Structure

| Fichier | Rôle | Tâche |
|---|---|---|
| `firestore.rules` | `isGraceDays`, délai lu dans la fiche | 1 |
| `lib/domain/member.dart`, `lib/domain/invite.dart` | champ, constantes, échéance, texte du délai | 1 |
| `lib/data/team_repository.dart`, `lib/data/workspace_repository.dart` | écriture du délai | 1 |
| `lib/ui/team_page.dart` | saisie et affichage par le Directeur | 1 |
| `lib/ui/refused_entries_page.dart` | textes du refus | 1 |
| `lib/ui/home_shell.dart` | bandeau (1), « vu » (2), page à examiner (3) | 1, 2, 3 |
| `lib/data/seen_cancellations.dart`, `lib/data/payment_repository.dart` | limite de 300 | 2 |
| **Créer** `lib/data/seen_rate_gaps.dart` | écarts vus sur l'appareil | 2 |
| `lib/ui/payments_section.dart`, `document_detail_page.dart`, `documents_page.dart` | marquer vu (2), pastilles (4) | 2, 4 |
| `lib/ui/dashboard_panel.dart` | bouton permanent (2), lignes (3) | 2, 3 |
| **Créer** `lib/domain/invoice_review.dart` | factures à examiner, fonction pure | 3 |
| **Créer** `lib/ui/invoice_review_tile.dart`, `lib/ui/invoices_to_review_page.dart` | ligne partagée, page « Voir tout » | 3 |
| `lib/ui/settlement_badge.dart`, `lib/pdf/invoice_pdf.dart`, `lib/ui/book_page.dart` | textes | 4 |
| `docs/cahier-des-charges.md`, bilan 04b | documentation | 4 |

---

### Task 1: Délai d'envoi propre à chaque intérim

**Files:**
- Modify: `firestore.rules` (`interimGraceMs` l.81, `wroteInInterim`, `isInterimInt`, `isMemberShape`, `isInviteShape`, `claimMatchesInvite`, `isDirectorEditingOther`, commentaire des marges au-dessus de `canRecordIn`)
- Modify: `lib/domain/member.dart`, `lib/domain/invite.dart`, `lib/data/team_repository.dart`, `lib/data/workspace_repository.dart`, `lib/ui/team_page.dart`, `lib/ui/home_shell.dart` (`_Home._unsentNotice`, `build`), `lib/ui/refused_entries_page.dart` (`_msgInterimRule`, `_interimNote`)
- Test: `test/rules/{interim_cases,rules.test,doubles.test,closures.test}.js`, `test/rules_parity_test.dart`, `test/domain/member_test.dart`, `test/data/{team_repository,workspace_repository}_test.dart`, `test/ui/{team_page,refused_entries_page,home_shell_cash}_test.dart`

**Interfaces:**
- Consumes: rien.
- Produces (`lib/domain/member.dart`) :
  - `const interimSyncGrace = Duration(days: 7);` gardé : c'est le délai par défaut.
  - `const maxInterimGraceDays = 30;`
  - `Member.interimGraceDays` (`int?`, paramètre nommé facultatif) ; `int get graceDays => interimGraceDays ?? interimSyncGrace.inDays;` ; `interimSyncDeadline` = fin + `graceDays` jours. `fromMap` et `toMap` le suivent (clé absente si `null`).
  - `String graceText(int days)` : `0` → `jusqu'à la fin de la période`, `1` → `jusqu'à 1 jour après la fin`, `7` → `jusqu'à 7 jours après la fin`.
- Produces : `Invite.interimGraceDays` (`int?`, mêmes règles) ; `TeamRepository.setInterim(ws, uid, from, until, {int graceDays = 7})` et `setInterimWindow(ws, uid, from, until, {int graceDays = 7})` ; `WorkspaceRepository.createInvite({…, int graceDays = 7})`.

- [ ] **Step 1: Tests des règles qui échouent**

Dans `interim_cases.js`, un cas peut porter `grace` ; `interimCase` l'ajoute à `member` sous `interimGraceDays` **seulement s'il est défini**. Les huit cas actuels gardent leur nom et n'ont pas de `grace` : ils prouvent le défaut. Ajouter :

```js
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
```

Ces cas s'exécutent déjà pour les saisies, transferts, clôtures et paiements.

Dans `rules.test.js`, sections des membres (§5), de l'adhésion (§7) et des invitations (§8) :

```js
// Directeur, sur la fiche d'un intérimaire puis sur une invitation (création et modification)
for (const n of [0, 7, 30]) await assertSucceeds(setGrace(n));
for (const n of [-1, 31, 2.5, '7', null, true]) await assertFails(setGrace(n));
```

- Le Directeur retire le champ (`deleteField()`) : accepté.
- L'intérimaire en période : `{ interimGraceDays: 30 }` refusé ; `{ displayName: 'Autre', interimGraceDays: 30 }` refusé.
- Le Chargé des finances et le Caissier, sur la fiche de l'intérimaire : refusés.
- Adhésion à une invitation de 3 jours : fiche à 3 acceptée ; à 30, à 7 ou sans le champ, refusée.
- Adhésion à une invitation sans le champ : fiche sans le champ acceptée ; à 30 refusée.
- Fiche sans le champ : renommage par l'intérimaire et révocation par le Directeur acceptés.

Dans `doubles.test.js` : ajouter `interimGraceDays: 7` à `PERIOD` (l.37), qui sert à la fiche et à l'invitation ; chaque entier y est réécrit à virgule automatiquement. Dans `closures.test.js`, « la plus grande passe pour un intérimaire » s'exécute sans le champ et avec `interimGraceDays: 30`, dans les deux situations déjà là.

- [ ] **Step 2: Lancer la suite des règles**

Expected: FAIL sur les nouveaux cas ; les cas de 7 jours passent.

- [ ] **Step 3: Écrire les règles**

- Remplacer `interimGraceMs()` par `isGraceDays(d)` : `d.get('interimGraceDays', 7)` est `int`, `>= 0` et `<= 30`.
- `wroteInInterim` : la dernière ligne devient `request.time.toMillis() < m.interimUntil + m.get('interimGraceDays', 7) * 86400000`. Mettre à jour les deux commentaires « 7 jours ».
- `isMemberShape` : clé facultative, à côté de `inviteCode`, et `isGraceDays(d)`. `isInviteShape` : `hasOnly(inviteKeys().concat(['interimGraceDays']))` et `isGraceDays(d)`. Ne pas l'ajouter à `memberKeys()` ni à `inviteKeys()` : `hasAll` refuserait les anciennes fiches.
- `isInterimInt(d, old)` : ajouter `isGraceDays(d)`.
- `isDirectorEditingOther` : ajouter `'interimGraceDays'` aux clés permises. `isSelfRename` ne change pas.
- `claimMatchesInvite` : `d.get('interimGraceDays', 7) == before.get('interimGraceDays', 7)`.

- [ ] **Step 4: Lancer la suite des règles**

Expected: PASS, `budget.test.js` compris et sans y changer un chiffre : **aucun `get()` de plus**, `canRecordIn` lit déjà cette fiche par `myMember(ws)`.

- [ ] **Step 5: Mesurer la marge des 1000 expressions**

Aucun test permanent ne donne la marge : celui de `closures.test.js` dit seulement que la plus grande clôture passe. Dans une **copie temporaire** des règles, ajouter N fois `&& d.note != 'x'` à la fin de `isClosureCreate`, soumettre la clôture de ce test, et chercher le plus grand N accepté.

Mesure faite pour ce plan, intérimaire en période (le cas le plus serré), sur les seules lignes de `wroteInInterim` :

| Variante | Marge |
|---|---|
| Règles actuelles | 11 |
| Calcul en place, comme à l'étape 3, champ absent ou présent | **11** |
| Même calcul dans une fonction à part | 10 |
| Étape 3, sans les deux tests `m.get('interimFrom' / 'interimUntil', null) is int` | 13 |

Expected: 11 ou plus. Si la mesure donne moins, retirer ces deux tests : une période absente y fait échouer la comparaison, donc refuse encore, et le test « intérim sans période : refusé » le garde. Écrire la marge mesurée dans le commentaire au-dessus de `canRecordIn`.

- [ ] **Step 6: Tests Dart qui échouent (domaine, dépôts, parité)**

```dart
// member_test.dart ; « dernier jour pour synchroniser : 7 jours après la fin » ne change pas
expect(interim(graceDays: 0).interimSyncDeadline, DateTime.utc(2026, 12, 22));
expect(interim(graceDays: 30).interimSyncDeadline, DateTime.utc(2027, 1, 21));
expect(interim().toMap().containsKey('interimGraceDays'), isFalse);
expect(Member.fromMap('u', interim(graceDays: 3).toMap()).interimGraceDays, 3);
expect([0, 1, 7].map(graceText), [
  "jusqu'à la fin de la période",
  "jusqu'à 1 jour après la fin",
  "jusqu'à 7 jours après la fin",
]);
// team_repository_test.dart, pour setInterim et setInterimWindow
await repo.setInterimWindow(_ws, 'int', from, until, graceDays: 3);
expect((await raw('int'))['interimGraceDays'], 3);
for (final n in [-1, 31]) {
  expect(() => repo.setInterimWindow(_ws, 'int', from, until, graceDays: n),
      throwsArgumentError);
}
await repo.setRole(_ws, 'int', Role.caissier);
expect((await raw('int')).containsKey('interimGraceDays'), isFalse);
// rules_parity_test.dart, « le délai de grâce de l'intérim est celui des règles »
expect(_rules, contains(
  "m.get('interimGraceDays', ${interimSyncGrace.inDays}) * ${Duration.millisecondsPerDay}"));
expect(_body('isGraceDays'), contains('<= $maxInterimGraceDays'));
```

`workspace_repository_test.dart` : une invitation d'intérim à 3 jours porte 3, et l'adhésion le recopie dans la fiche ; hors intérim, la clé est absente ; −1 et 31 lèvent `ArgumentError` ; une invitation sans le champ donne une fiche sans le champ. Dans « ne modifie que des champs permis par les règles », ajouter la clé à `allowed`.

- [ ] **Step 7: Lancer, écrire, relancer**

Run: `flutter test test/domain/member_test.dart test/data/team_repository_test.dart test/data/workspace_repository_test.dart test/rules_parity_test.dart` — FAIL, puis implémenter les signatures ci-dessus, puis PASS.

- [ ] **Step 8: Tests de l'interface qui échouent**

`team_page_test.dart` — après les deux dates, un dialogue « Délai d'envoi » : champ `interim-grace` (chiffres seulement, valeur actuelle ou 7), aide « Jours laissés après la fin pour envoyer les saisies faites hors ligne, de 0 à 30. », boutons `interim-grace-ok` (« Enregistrer ») et « Annuler ». Le formulaire d'invitation a le champ `invite-grace`, visible pour l'intérim seulement, même aide.

- « modifie la période d'un intérimaire » et « passer un membre en intérim demande la période » : valider le dialogue ; `interimGraceDays` vaut 7. Avec `3` saisi, il vaut 3.
- `31` ou champ vide : « Entrez un nombre de jours de 0 à 30. », rien n'est écrit. « Annuler » : rien n'est écrit, le rôle ne change pas.
- Membre et invitation en attente affichent `Envoi possible jusqu'à 3 jours après la fin` ; à 0, `Envoi possible jusqu'à la fin de la période` ; sans le champ, 7 jours.
- 400 px, texte 1,6 : page, dialogue et formulaire sans exception.

`home_shell_cash_test.dart`, groupe « saisies d'un intérim terminé » (`pumpInterim` reçoit `int? graceDays`) ; le test « le 29/12/2026 » ne change pas :

```dart
// délai 3, le 23/12 : la date suit le délai
expect(find.textContaining('Connectez-vous avant le 25/12/2026.'), findsOneWidget);
// délai 0, encore en période (now: 21/12/2026 16 h), une saisie en attente
expect(find.textContaining('Connectez-vous avant le 22/12/2026.'), findsOneWidget);
expect(find.textContaining('lecture seule'), findsNothing);
// délai 0, le 23/12 : lecture seule. Délai 7, en période : aucun bandeau, comme aujourd'hui
```

`refused_entries_page_test.dart` : sans le champ, le texte actuel reste au mot près. À 1 : « …, jusqu'à 1 jour après la fin. Remettez-la à un responsable. » À 0 : « … sont acceptées, si elles sont envoyées avant la fin. Remettez-la à un responsable. » Cas « délai passé » à 3 jours : note affichée le 26/12, pas le 24/12.

- [ ] **Step 9: Lancer, écrire, relancer**

`_msgInterimRule` devient `String _interimRule(int days)`. `_unsentNotice()` commence à `until`, ou à `interimFrom` si `graceDays == 0` ; `build` l'affiche aussi hors lecture seule. Seul le Directeur ouvre « Équipe » : aucun droit nouveau.

Run: `flutter test test/ui/team_page_test.dart test/ui/home_shell_cash_test.dart test/ui/refused_entries_page_test.dart` — FAIL avant, PASS après. Puis les vérifications de fin de tâche.

- [ ] **Step 10: Commit**

```bash
git add firestore.rules lib test
git commit -m "Intérim : délai d'envoi choisi par le Directeur, 7 jours par défaut"
```

**À savoir pour la publication** : les règles passent avant l'application. Les anciennes règles refusent une fiche qui porte `interimGraceDays`, et une ancienne application ne peut pas accepter une invitation dont le délai n'est pas 7.

---

### Task 2: Accès permanent aux annulations, limite de 300, écarts de taux « vus »

**Files:**
- Create: `lib/data/seen_rate_gaps.dart`, `test/data/seen_rate_gaps_test.dart`
- Modify: `lib/data/seen_cancellations.dart` (`cancelledLimit`), `lib/data/payment_repository.dart` (`watchCancelled`), `lib/ui/dashboard_panel.dart`, `lib/ui/home_shell.dart`, `lib/ui/payments_section.dart` (`_row`), `lib/ui/document_detail_page.dart`, `lib/ui/documents_page.dart`
- Test: `test/data/{seen_cancellations,payment_repository}_test.dart`, `test/ui/{cancelled_payments_page,dashboard_panel,home_shell_cash,document_detail_page}_test.dart`

**Interfaces:**
- Consumes: `rateGapOf(Payment)` (`lib/domain/settlement.dart`), `InvoicesSnapshot.documentsUncertain`, `.paymentsConfirmed`, `.byDoc`.
- Produces :

```dart
const seenRateGapsLimit = 300;
const seenRateGapsDays = 30;

class SeenRateGaps extends ChangeNotifier {
  SeenRateGaps({required String uid, required String workspaceId,
      Future<SharedPreferences> Function() prefs});
  bool get loaded;
  Future<void> load();
  bool isSeen(String paymentId);
  Future<void> mark(String paymentId, DateTime now);
  Future<void> unmark(String paymentId);
  /// Renouvelle les marques de [present], puis oublie celles de plus de 30 jours.
  Future<void> keepAlive(Iterable<String> present, DateTime now);
}
```

  Clé : `vu_ecarts_taux_<ws>_<uid>` ; valeur : objet JSON `{paymentId: ms}`.
- Produces : paramètre facultatif `SeenRateGaps? seenRateGaps` sur `PaymentsSection`, `DocumentDetailPage`, `DocumentsPage` et `DashboardPanel`.

- [ ] **Step 1: Tests de la limite qui échouent**

`expect(cancelledLimit, 300);`. Reprendre à 299 / 300, et 299 + une illisible, le test « 50 annulations reçues » de `cancelled_payments_page_test.dart`, avec la note :

`Les 300 plus récentes ; les autres sont sur la fiche de chaque facture.`

Dans `home_shell_cash_test.dart`, « 50+ » et « Au moins 50 » deviennent « 300+ » et « Au moins 300 ». Dans `payment_repository_test.dart` : 301 annulations, 300 rendues sans donner de limite.

- [ ] **Step 2: Lancer, écrire, relancer**

`cancelledLimit = 300` ; `watchCancelled` prend cette constante par défaut. Expected: FAIL puis PASS. À savoir : à la mise à jour, les annulations au-delà des 50 premières peuvent être signalées une fois comme nouvelles.

- [ ] **Step 3: Tests de l'accès permanent qui échouent**

Bouton `open-cancelled-payments`, « Voir les paiements annulés », dans la colonne de `DashboardPanel`, juste après `_Invoices` et hors de la condition des alertes.

- `dashboard_panel_test.dart` : pour le Directeur et le Chargé, `pump(tester, unseen: 0)` montre le bouton **avant** toute réponse des documents ; l'appui donne `actions == ['annulations']` ; hauteur ≥ 48. Aussi présent avec `unavailable: true`. Absent pour le Caissier et l'intérimaire.
- `home_shell_cash_test.dart` : sans annulation, le bouton ouvre la page et montre « Aucun paiement annulé depuis 30 jours. » ; après avoir vu une annulation et fermé, il la rouvre ; annulations toutes illisibles (`Loaded([], skipped: 2)`), la page s'ouvre sur `cancelled-skipped`.
- 400 px, texte 1,6 : `tester.takeException()` est nul.

- [ ] **Step 4: Lancer, écrire, relancer** — `flutter test test/ui/dashboard_panel_test.dart test/ui/home_shell_cash_test.dart`, FAIL puis PASS.

- [ ] **Step 5: Tests de `SeenRateGaps` qui échouent** (`FlakyPrefs`, comme `seen_cancellations_test.dart`)

```dart
await s.mark('p1', d0);
expect((s.isSeen('p1'), (await reopened()).isSeen('p1')), (true, true));
await s.unmark('p1');
expect((s.isSeen('p1'), (await reopened()).isSeen('p1')), (false, false));
// Rétention : p1 toujours chargé, p2 disparu
await s.mark('p1', d0); await s.mark('p2', d0);
await s.keepAlive(['p1'], d0.add(const Duration(days: 31)));
expect((s.isSeen('p1'), s.isSeen('p2')), (true, false));
await s.keepAlive(['p1'], d0.add(const Duration(days: 62)));
expect(s.isSeen('p1'), isTrue);
// Limite : 301 marques, la plus ancienne sort
expect((s.isSeen('m0'), s.isSeen('m1'), s.isSeen('m300')), (false, true, true));
```

Aussi : une liste par personne et par espace ; mémoire illisible → `loaded` vrai et rien de vu ; écriture refusée → vu pour cette ouverture, sans exception ; `keepAlive` avec une marque de moins d'un jour n'écrit rien.

- [ ] **Step 6: Lancer, écrire, relancer** — `flutter test test/data/seen_rate_gaps_test.dart`, FAIL puis PASS.

- [ ] **Step 7: Tests de la ligne du paiement qui échouent** (`document_detail_page_test.dart`)

Sous `payment-gap-<id>`, pour qui a `Permission.editOrDeleteCash` et si `seenRateGaps` est donné :

- Pas encore vu : bouton `payment-gap-seen-<id>`, « Marquer comme vu ». Appui : l'écart **reste écrit**, avec la ligne « Vu sur cet appareil. » et le bouton `payment-gap-unseen-<id>`, « Signaler à nouveau ». Appui : retour au premier état.
- Caissier : le texte de l'écart, aucun bouton. Paiement sans écart ou annulé : rien.
- À 400 px, texte 1,6 : sans débordement, boutons ≥ 48.

`dashboard_panel_test.dart` : `alert-rate-gap` disparaît quand tous les écarts de la facture sont vus, reste s'il y en a un non vu, revient après `unmark`, et n'apparaît pas tant que `loaded` est faux. `home_shell_cash_test.dart` : marquer depuis une facture ouverte par l'accueil, puis par la liste des documents, retire l'alerte ; une autre personne sur le même appareil la voit encore.

- [ ] **Step 8: Écrire**

`HomeShell` crée un `SeenRateGaps` par couple personne / espace, pour tous les rôles (les boutons, eux, vérifient le droit), et le passe à `_Home`, à `_pushDocument` et à `DocumentsPage`. Il est recréé si `uid` ou `workspaceId` change. `_Home` appelle `keepAlive` avec les paiements à écart de l'instantané, seulement si `!documentsUncertain && paymentsConfirmed` : une liste partielle ne prouve pas une disparition.

- [ ] **Step 9: Lancer les tests des fichiers touchés, puis les vérifications de fin de tâche** — PASS.

- [ ] **Step 10: Commit**

```bash
git add lib test
git commit -m "Paiements annulés toujours accessibles, 300 au plus ; écart de taux marqué vu sur l'appareil"
```

---

### Task 3: Une ligne par facture à examiner

**Files:**
- Create: `lib/domain/invoice_review.dart`, `lib/ui/invoice_review_tile.dart`, `lib/ui/invoices_to_review_page.dart`, `test/domain/invoice_review_test.dart`, `test/ui/invoices_to_review_page_test.dart`
- Modify: `lib/ui/dashboard_panel.dart` (`_invoiceAlerts` ; retirer `_numbers`, `_maxNumbers`, `_reviewText`), `lib/ui/home_shell.dart` (`_Home`)
- Test: `test/ui/dashboard_panel_test.dart`, `test/ui/home_shell_cash_test.dart`

**Interfaces:**
- Consumes: `SeenRateGaps` (tâche 2), `settlementOf`, `rateGapOf`, `InvoicesNotes`, `InvoicesRetry`.
- Produces :

```dart
// R61 : la facture annulée avec un paiement passe en premier.
enum ReviewReason { cancelledPaid, overpaid, mismatched, rateGap }

class InvoiceReview {
  final Document invoice;
  final Settlement settlement;
  final List<ReviewReason> reasons; // dans l'ordre de l'énumération, jamais vide
}

/// [manager] faux : seulement les factures annulées avec un paiement.
List<InvoiceReview> invoicesToReview(
  List<Document> docs, Map<String, List<Payment>> byDoc,
  {required bool manager, required bool Function(String paymentId) gapSeen});

const maxReviewRows = 5; // dashboard_panel.dart

class InvoiceReviewTile extends StatelessWidget {
  const InvoiceReviewTile(this.review, {required this.onOpen, super.key});
}

class InvoicesToReviewPage extends StatefulWidget {
  const InvoicesToReviewPage({required this.invoices, required this.member,
      required this.seenRateGaps, required this.onOpen, required this.now,
      this.showSeen = false, super.key});
}
```

  `DashboardPanel` reçoit `void Function({bool showSeen}) onOpenReview`.

**Textes** — titre : `n° 12/X/2026 · 500,00 $` (numéro, total de la facture) ; puis le client s'il est connu ; puis un motif par ligne :

| Motif | Texte |
|---|---|
| `cancelledPaid` | `Facture annulée avec un paiement` |
| `overpaid` | `Payée en trop de 20,00 $ — à examiner` |
| `mismatched` | `À vérifier : paiement imputé dans une autre devise que la facture` |
| `rateGap` | `Paiement à écart de taux — à examiner` |

- [ ] **Step 1: Tests du domaine qui échouent**

```dart
expect([for (final r in review) (r.invoice.id, r.reasons)], [
  ('annulee', [ReviewReason.cancelledPaid]),
  ('trop', [ReviewReason.overpaid]),
  ('deux', [ReviewReason.overpaid, ReviewReason.rateGap]),
  ('devise', [ReviewReason.mismatched]),
  ('taux', [ReviewReason.rateGap]),
]);
```

Ordre : premier motif, puis ordre reçu (R61, corrigé à la relecture : `annulee` venait en dernier, et disparaissait de l'accueil derrière cinq autres factures). Aussi : excédent accepté → absente ; excédent à examiner et autre devise → les deux motifs ; écart vu → absente, ou sans ce motif s'il y en a un autre ; deux écarts dont un vu → présente ; devis, pro forma et facture saine → absents ; facture annulée → seul `cancelledPaid` ; `manager: false` → seulement `annulee`.

- [ ] **Step 2: Lancer, écrire, relancer** — `flutter test test/domain/invoice_review_test.dart`, FAIL puis PASS.

- [ ] **Step 3: Tests de l'accueil qui échouent**

Les clés `alert-overpaid`, `alert-rate-gap` et `alert-cancelled-paid` disparaissent ; les lignes sont dans `alert-review`, chacune `alert-review-<id>`. Réécrire les tests de ces trois alertes en gardant leurs cas (rôles, montants, espaces insécables).

```dart
// 5 factures : 5 lignes, pas de « Voir tout »
expect(find.byKey(const Key('review-see-all')), findsNothing);
// 40 factures : 5 lignes, un bouton
expect(find.byType(InvoiceReviewTile), findsNWidgets(5));
expect(find.text('Voir tout (40)'), findsOneWidget);
await tap(tester, 'review-see-all');
expect(actions, ['examiner']);
// Une ligne ouvre SA facture
await tap(tester, 'alert-review-d3');
expect(actions, ['facture d3']);
```

- Instantané partiel : `Voir tout (au moins 40)`.
- Un caissier ne voit que la facture annulée avec un paiement.
- Écarts tous vus : aucune ligne pour eux, mais le lien `rate-gap-seen`, « 1 facture à écart de taux déjà vu » / « 2 factures à écart de taux déjà vus », pour les responsables ; il ouvre la page avec `showSeen: true`.
- 400 px, texte 1,6, numéro et client longs, montants maximaux, 40 factures : `takeException()` nul, lignes ≥ 48.

- [ ] **Step 4: Tests de la page qui échouent**

Titre « Factures à examiner ». Elle partage l'`InvoicesSource` de l'accueil : aucune requête à l'ouverture, source non fermée au retour.

- 40 factures : toutes accessibles en défilant ; un appui ouvre la bonne ; un double appui n'ouvre qu'une fois.
- Filtre `review-show-seen`, « Afficher les écarts déjà vus », pour les responsables : coché, `gapSeen` rend toujours faux ; décoché, les vus sont cachés. `showSeen: true` l'ouvre coché.
- Marquer un écart depuis la facture ouverte, puis revenir : la ligne n'est plus là.
- `InvoicesNotes`, `InvoicesRetry` et `review-load-more` (« Voir plus ») si `limitReached`, comme « À encaisser ».
- Vide : « Aucune facture à examiner. » si l'instantané est complet ; « Aucune facture à examiner parmi celles chargées. » sinon ; « Factures non chargées. » avant la première réponse.
- 400 px, texte 1,6 : sans débordement.

- [ ] **Step 5: Lancer, écrire, relancer** — `flutter test test/ui/dashboard_panel_test.dart test/ui/invoices_to_review_page_test.dart test/ui/home_shell_cash_test.dart`, FAIL puis PASS. La page est poussée par `_Home`, sur le modèle de `_openReceivables`, avec `onPushInvoice`. Les alertes « en retard », « devis expirés » et « clôtures » ne changent pas. Puis les vérifications de fin de tâche.

- [ ] **Step 6: Commit**

```bash
git add lib test
git commit -m "Accueil : une ligne par facture à examiner, avec son numéro et son montant"
```

---

### Task 4: « (non confirmé) », textes et documentation

**Files:**
- Modify: `lib/ui/settlement_badge.dart`, `lib/ui/documents_page.dart` (`_Paid`, `_paidOf`, tuile), `lib/ui/document_detail_page.dart` (pastille, `_msgPaymentsNotLoaded` l.45), `lib/ui/invoice_review_tile.dart`, `lib/ui/dashboard_panel.dart`, `lib/ui/invoices_to_review_page.dart`, `lib/pdf/invoice_pdf.dart` (l.98-107), `lib/ui/book_page.dart` (l.895)
- Modify: `docs/cahier-des-charges.md`, `docs/superpowers/plans/2026-12-23-04b-bilan-decisions.md`
- Test: `test/ui/{settlement_badge,documents_page,document_detail_page,payment_flow,dashboard_panel,book_page}_test.dart`, `test/pdf/invoice_pdf_test.dart`

**Interfaces:**
- Consumes: `InvoiceReviewTile` (tâche 3), `InvoicesSnapshot.paymentsConfirmedFor(String)`.
- Produces : `String settlementLabel(Settlement s, {required bool confirmed})` dans `settlement_badge.dart` ; `SettlementBadge(settlement, {required docId, overdue, bool confirmed = true})` ; `InvoiceReviewTile(review, {required bool confirmed, required onOpen})`.

- [ ] **Step 1: Tests des pastilles qui échouent**

```dart
expect(settlementLabel(paid, confirmed: true), 'Payée');
expect(settlementLabel(paid, confirmed: false), 'Payée (non confirmé)');
expect(settlementLabel(partial, confirmed: true), 'Partiellement payée');
expect(settlementLabel(partial, confirmed: false), 'Partiellement payée (non confirmé)');
expect(settlementLabel(unpaid, confirmed: false), 'En attente');
```

- Fiche et liste : paiement local non confirmé → texte long ; réponse confirmée → texte court, sans rouvrir. Lecteur d'écran de la liste (`_Paid.spoken`) : les mêmes mots. Le filtre « Payée » compte toujours ces factures.
- Rien d'imputé et rien de confirmé : « Paiements non chargés », inchangé.
- Accueil et page « Factures à examiner » : une ligne non confirmée, hors facture annulée, ajoute `Payée (non confirmé)` ou `Partiellement payée (non confirmé)` ; confirmée, elle n'ajoute rien.
- 400 px, texte 1,6 : « Partiellement payée (non confirmé) », « En retard » et « Payé en trop de … — à examiner » ensemble, sur la fiche et la liste, sans débordement.
- Le PDF d'une facture aux paiements non confirmés ne change pas : les tests actuels passent tels quels.

- [ ] **Step 2: Lancer, écrire, relancer** — `flutter test test/ui`, FAIL sur ces cas puis PASS. Des tests actuels attendent « Payée » sur un paiement non confirmé : corriger seulement ceux-là, et les nommer dans le compte rendu.

- [ ] **Step 3: Tests du PDF qui échouent**

```dart
'Paiement (autre devise) non déduit du reste'          // un paiement
'3 paiements (autre devise) non déduits du reste'      // plusieurs
```

Aucun texte du PDF ne contient « à vérifier ». Le test de largeur (1, 2, 10 et 40 paiements, fin avant `tableCols[2]`) garde ses mesures.

- [ ] **Step 4: Lancer, écrire, relancer** — `flutter test test/pdf/invoice_pdf_test.dart`, FAIL puis PASS.

- [ ] **Step 5: Tests des petits textes qui échouent**

- `book_page_test.dart` : entrée liée seule dans le mois → « Lié à une facture : annulez le paiement depuis la facture. » ; entrée et contre-écriture (`OpKind.sortie`, même `paymentId`) dans le mois → la phrase n'est nulle part ; deux paiements dont un annulé → une seule fois ; contre-écriture un autre mois → la phrase reste (C6) ; contre-écriture cachée par la recherche → la phrase reste absente.
- `document_detail_page_test.dart` (l.1397) : « Les paiements de cette facture ne sont pas encore confirmés. Réessayez quand la connexion est revenue. » Le texte est exact : le message ne sort que si les paiements ne sont pas confirmés.

- [ ] **Step 6: Lancer, écrire, relancer** — la page du livre calcule une fois les `paymentId` des sorties de la liste **complète** du mois, et passe à la tuile un booléen. Aucune lecture de plus. FAIL puis PASS.

- [ ] **Step 7: Documentation**

`docs/cahier-des-charges.md` :
- §3 et §4.6 : délai par intérim, de 0 à 30 jours, 7 par défaut, choisi par le Directeur ; l'horloge reculée compte pour la durée de **ce** délai ; C5.
- §4.11 : table des alertes (une ligne par facture, cinq puis « Voir tout ») ; bouton permanent ; 300 annulations ; écarts « vus » par personne et par appareil.
- §5.2 : « non déduit du reste ». §5.3 : « (non confirmé) ».

Bilan 04b : section « Plan 4c » avec le tableau des décisions ci-dessus et leur coût, C1 à C6, la marge mesurée à la tâche 1 et les nombres de tests **relevés à l'exécution** ; réponse sous chacune des huit questions du §5 ; retirer des points ouverts ce qui est réglé ; au §4, l'ordre « règles avant application » et l'essai d'un intérim à 0 et à 3 jours.

- [ ] **Step 8: Vérifications complètes**

`dart format lib test && flutter analyze && flutter test`, la suite des règles, et `flutter build web --release` (sans publier). Expected: tout passe.

- [ ] **Step 9: Commit**

```bash
git add lib test docs
git commit -m "Règlement « non confirmé », textes du PDF et du livre, bilan du plan 4c"
```

---

## Auto-relecture

**Couverture**

| Demande | Tâche |
|---|---|
| 1. Accès permanent, sans nouveauté et tout illisible | 2 (étapes 3-4) |
| 2. R54, PDF | 4 (étapes 3-4) |
| 3. R55, limite de 300 et note | 2 (étapes 1-2) |
| 4. Délai par intérim, règles, budgets, textes | 1 |
| 5. Une ligne par facture, « Voir tout » | 3 |
| 6. R56 sur la fiche, la liste et l'accueil | 4 (étapes 1-2) |
| 7. R57 | Décisions ; rien à construire ; bilan (4, étape 7) |
| 8. R58, vu, revoir, deux responsables | 2 (étapes 5-8), 3 (filtre et lien) |
| a. « à examiner » pour l'écart de taux | 3 (texte du motif) |
| b. Livre, paiement déjà annulé | 4 (étapes 5-6), limite C6 |
| c. « pas encore confirmés » | 4 (étapes 5-6) |

**Étapes** : chaque étape de test donne ses valeurs ; aucun corps de fonction n'est transcrit.

**Noms** : `graceDays` et `interimGraceDays` (1), `SeenRateGaps` (2, repris en 3), `InvoiceReviewTile` (3, paramètre `confirmed` ajouté en 4) sont les mêmes partout.

**Review Focus** : points 1 à 3 → tâche 1, étapes 1, 6 et 8 ; point 4 → tâche 3, étapes 3 et 4 ; point 5 → tâche 4, étape 1.

**Non vérifié en écrivant ce plan** : la marge a été mesurée sur `wroteInInterim` seule, en période, pas sur l'ensemble des changements de la tâche 1 ; les suites de tests n'ont pas été lancées.
