// Démarrage du site, seul script de la page : la politique de contenu
// (firebase.json) refuse tout script écrit dans la page. Versions comparées aux
// paquets installés par test/web_files_test.dart.

const FIREBASE = '13.4.0';
// Sans première image de l'application après ce délai, la page dit l'échec.
const LIMIT_MS = 30000;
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

// Le texte « Chargement… » de index.html, seul visible jusqu'à la première
// image de l'application.
const loading = document.getElementById('chargement');

function fail() {
  loading.setAttribute('role', 'alert');
  loading.textContent = FAILED;
}

// Ni une adresse qui ne répond pas ni un main.dart.js en échec ne lèvent
// d'erreur ici : seul ce délai les montre. Une application qui arrive plus tard
// retire quand même le message.
const late = setTimeout(fail, LIMIT_MS);
window.addEventListener('flutter-first-frame', () => {
  clearTimeout(late);
  loading.remove();
}, { once: true });

try {
  await loadFirebase();
  await loadApp();
} catch (error) {
  console.error(error);
  clearTimeout(late);
  fail();
}
