/// Adresse à laquelle écrire au sujet de ses données.
const privacyContact = 'radio@maniemalibertes.org';

/// Texte de confidentialité, dans l'application et sur le site :
/// `web/confidentialite.html` le reprend mot pour mot (un test les compare).
/// Chaque phrase doit rester vraie de l'application publiée.
const List<({String title, String body})> privacySections = [
  (
    title: 'Qui tient cette application',
    body:
        'Livre de Caisse est l\'application de la Radio Maniema Libertés. '
        'Pour toute question sur vos données, écrivez à $privacyContact.\n'
        'Certaines demandes ne peuvent pas se faire dans l\'application : la '
        'personne qui gère l\'application les traite alors à la main.',
  ),
  (
    title: 'Les données gardées',
    body:
        'Pour chaque membre de l\'équipe : son nom, son adresse e-mail, son '
        'rôle, les livres qui lui sont attribués et, pour un caissier par '
        'intérim, les dates de l\'intérim. Une invitation garde aussi '
        'l\'adresse e-mail de la personne invitée, son rôle et ces dates.\n'
        'Pour la connexion : l\'adresse e-mail et le mot de passe. Le service '
        'de connexion de Google Firebase les garde, le mot de passe sous une '
        'forme illisible, avec les dates de création du compte et de dernière '
        'connexion, et des données techniques comme l\'adresse IP de '
        'l\'appareil.\n'
        'Pour les comptes : les écritures de caisse, les dettes, les factures '
        'et autres documents, les paiements, les reçus et les photos de '
        'reçus, avec le nom de la personne qui les a saisis, et un journal '
        'des actions.\n'
        'Pour les clients, les fournisseurs et les autres tiers : leur nom et, '
        's\'ils sont donnés, leur adresse et leur téléphone.\n'
        'Pour les signataires des documents : leur nom, leur fonction et '
        'l\'image de leur signature.',
  ),
  (
    title: 'À quoi elles servent',
    body:
        'À tenir la caisse et les documents de la radio, et à réparer '
        'l\'application quand elle plante. À rien d\'autre. '
        'Pas de publicité, pas de vente de données, pas de mesure '
        'd\'audience.',
  ),
  (
    title: 'Où elles sont',
    body:
        'Sur les serveurs de Google Firebase, et en copie sur l\'appareil de '
        'chaque membre connecté, pour travailler sans réseau.\n'
        'À la déconnexion, l\'application efface cette copie ; si elle n\'y '
        'arrive pas, elle le dit. Restent sur l\'appareil les saisies que le '
        'serveur n\'a pas confirmées ou a refusées, pour pouvoir les '
        'retrouver, les derniers rapports de plantage, et des réglages, comme '
        'le code de l\'application.\n'
        'Sur Android, si la sauvegarde de l\'appareil est active, elle peut '
        'aussi contenir une copie de ces données. Les fichiers enregistrés '
        'depuis l\'application (PDF, exports, sauvegardes) restent là où ils '
        'ont été mis.',
  ),
  (
    title: 'Qui voit quoi',
    body:
        'Le Directeur voit tout. Les autres membres voient la caisse des '
        'livres qui leur sont attribués, et ce que leur rôle permet. Les '
        'factures, les paiements et les reçus sont visibles de tout membre '
        'qui a au moins un livre.\n'
        'Chaque membre dont l\'accès est actif voit aussi le nom, l\'adresse '
        'e-mail et le rôle de ses collègues, avec les dates d\'un intérim, '
        'ainsi que le cachet et les signatures de la radio.\n'
        'Toute personne qui scanne le code QR d\'un document ou d\'un reçu '
        'voit la fiche de ce document, sans compte : notamment le nom du '
        'client, l\'objet, le montant, les articles et leurs prix, et le '
        'signataire. '
        'La radio peut retirer cette fiche.',
  ),
  (
    title: 'Combien de temps',
    body:
        'Les données sont gardées tant que la radio tient ses comptes. Le nom '
        'de la personne qui a saisi une écriture y reste après son départ, '
        'car c\'est une pièce comptable.',
  ),
  (
    title: 'Les rapports de plantage',
    body:
        'Quand l\'application plante, elle envoie un court rapport : le genre '
        'de l\'erreur, l\'endroit du programme, la version, le système (web, '
        'Android, Mac ou Windows), la date, le nombre de fois et le compte de '
        'la personne connectée au moment de l\'envoi. Ni montant, ni nom de '
        'client, ni texte saisi, ni message d\'erreur.\n'
        'Dans l\'application, seul le Directeur les lit. Il peut les copier, '
        'sans le compte, pour la personne qui répare l\'application.\n'
        'Chaque personne a dix rapports au plus : un nouveau remplace un '
        'ancien. Ceux de plus de 90 jours sont effacés quand le Directeur '
        'ouvre la page « Plantages ».\n'
        'Pour ne plus en envoyer depuis un appareil, ouvrez « Réglages » et '
        'coupez « Envoyer les rapports de plantage » : ce qui attendait sur '
        'l\'appareil est effacé, et rien n\'est plus noté. Les rapports déjà '
        'envoyés restent jusqu\'à leur effacement.',
  ),
  (
    title: 'Supprimer son compte',
    body:
        'Dans l\'application, ouvrez « Réglages », puis « Supprimer mon '
        'compte ». Votre compte de connexion, votre fiche de membre et vos '
        'rapports de plantage sont supprimés aussitôt, et l\'application efface la copie des données de '
        'cet appareil, y compris vos saisies non envoyées ou refusées ; si '
        'elle n\'y arrive pas, elle le dit.\n'
        'Le service de connexion (Google Firebase) peut garder ces informations '
        'jusqu\'à 180 jours dans ses sauvegardes avant de les effacer.\n'
        'Votre nom reste sur les écritures que vous avez saisies et dans le '
        'journal. L\'invitation que vous avez reçue, avec votre adresse '
        'e-mail, reste aussi, comme votre fiche dans les sauvegardes déjà '
        'faites : pour demander leur suppression, écrivez à $privacyContact.\n'
        'Le Directeur ne peut pas supprimer son compte dans l\'application : '
        'l\'espace n\'aurait plus de responsable. Il écrit à la même adresse, '
        'comme toute personne qui n\'a plus accès à l\'application.',
  ),
];
