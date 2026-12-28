# Bilan du plan 7 : diffusion (version 0.9.0)

Le code est construit et ses tests passent. **Rien n'est publié**, et aucun installateur n'a été ouvert sur un appareil de la radio. La construction `tout`, qui devait clore le plan, **n'a pas été lancée** : il n'existe pas encore trois fichiers au même numéro, issus du même commit. La 0.9.0 n'a encore été construite pour aucun appareil.

## Ce qui est livré
- Un seul numéro de version pour les quatre plateformes.
- Une construction lancée à la main pour l'APK, le `.dmg` et le `Setup.exe`, avec leurs empreintes.
- Avis de nouvelle version et page « Télécharger ».
- Rapports de plantage lus par le Directeur, avec un interrupteur.
- Politique de contenu du site ; plus de code chargé depuis `unpkg.com`.
- Raccourcis `N`, `S` et Échap sur ordinateur.
- Marche à suivre : `docs/livraison.md`.

## Prouvé, et où
| Sujet | Preuve |
|---|---|
| Mac | `.dmg` 0.8.0 construit sur GitHub (commit `21a8f83`) : processeurs Intel et Apple, signature locale valide, connexion essayée contre un émulateur, application ouverte 20 s |
| Windows | `Setup.exe` 0.8.0 construit sur GitHub (commit `1ad15ad`) : saisie hors ligne gardée après un arrêt brutal, puis envoyée une seule fois ; installation, réinstallation et désinstallation sans perdre une saisie en attente |
| Android | APK 0.8.0 de 78,5 Mo construit en local, avec le bon certificat. La construction sur GitHub n'a jamais tourné : les secrets manquent |
| Avis et page | Émulateur d'hébergement et Chrome, 400 px, texte à 160 % |
| Plantages | Site compilé, Chrome et émulateurs : aucun nom ni montant gardé ou envoyé |
| Politique de contenu | Chromium sans violation avec la politique finale (connexion, saisie, aperçu, impression, coupure du réseau, pages publiques) ; Firefox avec la politique d'avant la dernière retouche |
| Raccourcis | Tests, pour Windows et Mac. Dans Chrome sous Linux, sur une page d'essai : `Ctrl S` n'ouvre pas la fenêtre du navigateur, même gardé enfoncé ; `Ctrl N` lui est laissé |

Les fichiers 0.8.0 ne sont pas à remettre : ils viennent de deux commits différents, d'avant la fin du plan.

## Pas prouvé
- **Aucun appareil réel** : ni téléphone Android, ni Mac d'un utilisateur, ni Windows 10 ou 11 ordinaire.
- **Windows** : SmartScreen, antivirus, compte sans droits d'administrateur, poste réellement sans Visual C++, session de plus d'une heure hors ligne, PDF, impression, photo.
- **Mac** : avertissement d'ouverture, mise à jour par-dessus, trousseau.
- **Android** : mise à jour par-dessus l'application installée.
- **Site** : Safari, iPhone, vrai hébergement et ses en-têtes.
- **GitHub** : la préparation automatique de `versions.json`, et les liens de téléchargement.
- **Raccourcis** : sur un vrai Mac ou un vrai Windows, et `⌘S` dans Safari.

## Coût d'une version complète
Gratuit tant que le dépôt est public. S'il devient privé, au tarif du plan :

| Construction | Durée | Coût |
|---|---|---|
| Mac (mesurée une fois) | 49 min, dont 31 pour l'essai de connexion | 3,04 $ |
| Windows (mesurée) | 10 min | 0,10 $ |
| Android et `versions` | jamais lancées | inconnu ; 0,06 $ pour 10 min |

**L'objectif de moins de 3 $ n'est pas tenu** : le Mac le dépasse à lui seul. Supprimer le « témoin » n'a pas raccourci la construction. Piste : ne faire l'essai de connexion que si Firebase ou Flutter a changé.

## Décisions
D52 à D63 du plan sont appliquées. Celles qui changent le cahier des charges ou qui ont été prises en route :

| Décision | Ce que cela coûte si elle est mauvaise |
|---|---|
| D60 : rapports de plantage dans Firestore, à la place de Crashlytics | un plantage du système lui-même n'est pas vu |
| D57 : l'essai hors ligne de Windows a réussi, l'installateur est donc fait | la radio renonce au `.exe` et garde le site |
| Version sans fichier pour l'appareil : l'application le dit, au lieu de « à jour » | un texte |
| « Recharger la page » attend le réseau et l'envoi des saisies | une condition |
| Retour, sur ordinateur, pose la question avant de perdre une opération commencée ; sur téléphone, il ferme sans question, comme avant | une condition |

## Limites connues
- Échap ne ferme que les formulaires d'opération et de document, et les fenêtres de question. Les autres formulaires se ferment par leur bouton.
- Android : sans la clé, `flutter build apk` signe avec la clé d'essai, sans erreur. `docs/livraison.md` fait contrôler le certificat.
- Après un retour du site à la version précédente, un appareil peut annoncer la version retirée pendant 24 heures.
- Suppression de compte : si la fiche de membre est déjà partie, un nouvel essai n'efface pas les rapports de plantage de la personne. Le Directeur peut les supprimer.
- Sans le dossier `plans-du-site/` de la version, un plantage venu du site est illisible.
- Windows : un composant (`local_auth_windows`) ne se compile que grâce à une exemption, qu'une version future de Visual Studio retirera.
- Tableau à colonnes sur grand écran : pas construit.

## Ce qui attend le propriétaire
Les accords de publication, le lieu de dépôt, la clé Android et ses secrets, l'avis sur Windows et sur les rapports de plantage, et les essais sur de vrais appareils : liste dans `docs/livraison.md`. Les versions 0.4.0 à 0.6.0 ne sont pas en ligne non plus : publier la 0.9.0 les apporte toutes. Pour les publier une à une, suivre leurs bilans, dans l'ordre.

## Retour arrière
Remettre le site précédent et **garder les règles**. Un APK plus ancien ne s'installe pas par-dessus un plus récent : corriger par une version suivante.
