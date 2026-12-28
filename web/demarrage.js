// Démarrage du site, seul script de la page : la politique de contenu
// (firebase.json) refuse tout script écrit dans la page. Versions comparées aux
// paquets installés par test/web_files_test.dart.

const FIREBASE = '13.4.0';
const FAILED =
  "L'application n'a pas pu se charger. Vérifiez la connexion, puis rechargez la page.";

// L'aperçu des PDF (paquet `printing`) prend son lecteur ici. Le numéro dans
// l'adresse permet de le garder en mémoire sans mélanger deux versions.
window.dartPdfJsBaseUrl = '/pdfjs/6.2.108/';

const firebase = (file) => import(`https://www.gstatic.com/firebasejs/${FIREBASE}/${file}`);

/**
 * Firebase, posé là où le paquet le cherche : il n'injecte alors plus rien.
 * Le cœur d'abord, comme le paquet : Safari se trompe si tout part ensemble.
 */
async function loadFirebase() {
  const core = await firebase('firebase-app.js');
  const [auth, firestore] = await Promise.all([
    firebase('firebase-auth.js'),
    firebase('firebase-firestore-pipelines.js'),
  ]);
  // Sur téléphone et dans Safari, Firebase prépare d'avance la connexion par
  // fenêtre Google, avec un script d'apis.google.com. L'application ne s'en
  // sert pas : on s'en passe plutôt que d'ouvrir cette adresse.
  class NoEarlyPopup extends auth.browserPopupRedirectResolver {
    get _shouldInitProactively() {
      return false;
    }
  }
  window.firebase_auth = { ...auth, browserPopupRedirectResolver: NoEarlyPopup };
  window.firebase_firestore = firestore;
  // En dernier : sa présence dit au paquet que tout est là.
  window.firebase_core = core;
}

function loadApp() {
  return new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = 'flutter_bootstrap.js';
    script.onload = resolve;
    script.onerror = reject;
    document.body.append(script);
  });
}

try {
  await loadFirebase();
  await loadApp();
} catch (error) {
  console.error(error);
  // Flutter pose d'habitude cette balise : sans elle, un téléphone écrit tout petit.
  const viewport = document.createElement('meta');
  viewport.name = 'viewport';
  viewport.content = 'width=device-width, initial-scale=1';
  document.head.append(viewport);
  const message = document.createElement('p');
  message.setAttribute('role', 'alert');
  message.style.cssText = 'margin: 25vh auto; max-width: 28rem; padding: 0 1rem; font: 1.125rem sans-serif; text-align: center';
  message.textContent = FAILED;
  document.body.append(message);
}
