import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

/// Essai hors ligne de Windows, avec les émulateurs seulement, lancé par
/// `tool/essai_hors_ligne.ps1` sur la machine de construction. Il passe par les
/// mêmes dépôts et le même cache que l'application. Trois ouvertures :
///
/// 1. `ecrire` : connexion, livre créé, réseau coupé, une entrée, arrêt brutal ;
/// 2. `rouvrir` : aucun serveur joignable ; la session et l'entrée sont là ;
/// 3. `relire` : l'entrée est encore là, le réseau revient, elle arrive au
///    serveur une seule fois ; puis déconnexion et effacement.
///
/// `tool/essai_installateur.ps1` s'en sert aussi, sans aucun serveur : `laisser`
/// met une entrée en attente, et `retrouver` la relit après la désinstallation.
///
/// Ne pas le lancer sur un poste où l'application sert : il partage son dossier.
const _project = 'demo-livre-de-caisse';
const _password = 'essai-1234';
const _amount = 12345;
const _day = Duration(days: 1);
const _limit = Duration(seconds: 60);
final _state = File('essai_hors_ligne.json');
final _log = File('essai_hors_ligne.log');

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  final mode = args.firstOrNull ?? '';
  _say('--- $mode');
  Timer(const Duration(minutes: 4), () {
    _say('HORS LIGNE ECHOUE : sans réponse après 4 minutes');
    _stop(2);
  });
  try {
    final essai = await _Essai.open(
      reachable: mode == 'ecrire' || mode == 'relire',
    );
    switch (mode) {
      case 'ecrire':
        await essai.write();
      case 'rouvrir':
        await essai.checkCache();
      case 'relire':
        await essai.checkCache();
        await essai.send();
        _say('HORS LIGNE REUSSI');
        await essai.leave();
        _say('DECONNEXION REUSSIE');
      case 'laisser':
        await essai.leavePending();
      case 'retrouver':
        await essai.checkCache(signedIn: false);
      default:
        throw StateError('mode inconnu');
    }
    // Les scripts exigent cette ligne : une seconde copie de l'application se
    // ferme avec le code 0 sans rien essayer.
    _say('ESSAI REUSSI : $mode');
  } catch (e, stack) {
    _say('HORS LIGNE ECHOUE : $e\n$stack');
    _stop(1);
  }
  // Même après un succès : une fermeture ordinaire laisserait à Firebase le
  // temps de ranger ses fichiers, pas une coupure de courant.
  _stop(0);
}

class _Essai {
  _Essai(this.db, this.outbox)
    : cash = CashServices.fromFirestore(db, outbox: outbox);

  final FirebaseFirestore db;
  final Outbox outbox;
  final CashServices cash;
  final auth = FirebaseAuthService();

  /// Sans [reachable], les adresses ne mènent à aucun serveur.
  static Future<_Essai> open({required bool reachable}) async {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaSyD-essai-0000000000000000000000000',
        appId: '1:123456789012:web:0123456789abcdef',
        messagingSenderId: '123456789012',
        projectId: _project,
      ),
    );
    await FirebaseAuth.instance.useAuthEmulator(
      '127.0.0.1',
      reachable ? 9099 : 9,
    );
    // Comme dans lib/main.dart.
    final db = FirebaseFirestore.instance
      ..settings = const Settings(persistenceEnabled: true)
      ..useFirestoreEmulator('127.0.0.1', reachable ? 8080 : 9);
    return _Essai(db, Outbox(await SharedPreferences.getInstance()));
  }

  Future<void> write() async {
    final email = 'essai${DateTime.now().microsecondsSinceEpoch}@example.com';
    await auth.createAccountWithEmail(email, _password);
    await auth.signOut();
    try {
      await auth.signInWithEmail(email, 'pas-le-bon');
      throw StateError('mauvais mot de passe accepté');
    } on AuthFailure catch (e) {
      _check(e.wrongCredentials, 'mauvais mot de passe dit (${e.code})');
    }
    final user = await auth.signInWithEmail(email, _password).timeout(_limit);
    final ws = await WorkspaceRepository(db)
        .createWorkspace(
          director: user,
          name: 'Espace d\'essai',
          displayName: 'Essai',
        )
        .timeout(_limit);
    final me = _director(user);
    final book = await cash.books
        .createBook(
          ws,
          me,
          name: 'Livre d\'essai',
          type: BookType.caisseEspeces,
          color: 0xFF00A806,
        )
        .timeout(_limit);
    _check((await _onServer(ws, book)).isEmpty, 'aucune entrée au départ');

    await db.disableNetwork().timeout(_limit);
    await _record(ws, me, book);
    _check((await _onServer(ws, book)).isEmpty, 'entrée pas encore au serveur');
  }

  /// Entrée en attente, sans session ni serveur.
  Future<void> leavePending() async {
    await db.disableNetwork().timeout(_limit);
    const user = AuthUser(uid: 'essai', email: 'essai@example.com');
    await _record('espace', _director(user), 'livre');
  }

  /// Saisit une entrée sans réseau et note où la retrouver.
  Future<void> _record(String ws, Member me, String book) async {
    // Hors ligne, l'enregistrement n'aboutit pas avant le retour du réseau.
    unawaited(
      cash.operations.record(
        ws,
        me,
        bookId: book,
        bookName: 'Livre d\'essai',
        kind: OpKind.entree,
        title: 'Entrée hors ligne',
        currency: Currency.usd,
        amountCents: _amount,
        rateX100: 280000,
        date: DateTime.now(),
        categoryId: 'autre',
      ),
    );
    final id = await _cached(ws, book);
    _state.writeAsStringSync(
      jsonEncode({'uid': me.uid, 'ws': ws, 'book': book, 'op': id}),
      flush: true,
    );
  }

  late final _saved = jsonDecode(_state.readAsStringSync()) as Map;
  String get _ws => _saved['ws'] as String;
  String get _book => _saved['book'] as String;
  String get _op => _saved['op'] as String;

  Future<void> checkCache({bool signedIn = true}) async {
    await db.disableNetwork().timeout(_limit);
    if (signedIn) {
      final user = await auth
          .authStateChanges()
          .firstWhere((u) => u != null)
          .timeout(_limit);
      _check(user!.uid == _saved['uid'], 'session toujours là');
      final book = await cash.books.fromCache(_ws, _book);
      _check(book?.balanceUsdCents == _amount, 'solde relu du cache');
    }
    _check(await _cached(_ws, _book) == _op, 'entrée relue du cache');
    _check(
      outbox.pending.map((e) => e.opId).join() == _op,
      'entrée toujours dans la file durable',
    );
  }

  Future<void> send() async {
    _check(
      (await _onServer(_ws, _book)).isEmpty,
      'entrée pas arrivée avant le retour du réseau',
    );
    await db.enableNetwork().timeout(_limit);
    final refused = await outbox
        .reconcile(
          waitForPendingWrites: db.waitForPendingWrites,
          existsOnServer: (book, op) =>
              cash.operations.existsOnServer(_ws, book, op),
          byUid: _saved['uid'] as String,
          stillSignedIn: () => FirebaseAuth.instance.currentUser != null,
        )
        .timeout(_limit);
    _check(refused == 0 && outbox.pending.isEmpty, 'entrée confirmée');

    final found = await _onServer(_ws, _book);
    _check(
      found.length == 1 && (found.single['name'] as String).endsWith('/$_op'),
      'une seule entrée au serveur',
    );
    _check(
      found.single['createTime'] == found.single['updateTime'],
      'écrite une seule fois',
    );
    final book = await _get('workspaces/$_ws/books/$_book');
    final balance = ((book['fields'] as Map)['balanceUsdCents'] as Map).values;
    _check('${balance.single}' == '$_amount', 'solde augmenté une seule fois');
  }

  Future<void> leave() async {
    await auth.signOut().timeout(_limit);
    await FirestoreLocalWipe(db, onWiped: cash.onWiped).wipe().timeout(_limit);
  }

  /// Identifiant de la seule entrée du cache, écrite mais pas encore envoyée.
  Future<String> _cached(String ws, String book) async {
    // Un jour de marge : l'essai peut passer minuit entre deux ouvertures.
    final now = DateTime.now();
    for (final at in {
      (now.year, now.month),
      (now.subtract(_day).year, now.subtract(_day).month),
    }) {
      try {
        final month = await cash.operations
            .watchMonthLoaded(ws, book, at.$1, at.$2)
            .firstWhere((l) => l.pending && l.value.isNotEmpty)
            .timeout(const Duration(seconds: 20));
        final op = month.value.single;
        _check(op.amountCents == _amount, 'montant exact dans le cache');
        return op.id;
      } on TimeoutException {
        continue;
      }
    }
    throw StateError('entrée absente du cache');
  }

  static Member _director(AuthUser user) => Member(
    uid: user.uid,
    displayName: 'Essai',
    email: user.email,
    role: Role.directeur,
  );
}

/// Opérations du livre, lues au serveur sans passer par l'application.
Future<List<Map<String, dynamic>>> _onServer(String ws, String book) async {
  final body = await _get('workspaces/$ws/books/$book/operations');
  return ((body['documents'] as List?) ?? []).cast<Map<String, dynamic>>();
}

/// L'émulateur donne tous les droits à « owner ».
Future<Map<String, dynamic>> _get(String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse(
        'http://127.0.0.1:8080/v1/projects/$_project/databases/(default)'
        '/documents/$path',
      ),
    );
    request.headers.set('Authorization', 'Bearer owner');
    final response = await request.close().timeout(_limit);
    final text = await utf8.decodeStream(response);
    if (response.statusCode != 200) throw StateError('$path : $text');
    return jsonDecode(text) as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

void _check(bool ok, String what) {
  if (!ok) throw StateError('faux : $what');
  _say('vrai : $what');
}

void _say(String line) =>
    _log.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);

/// Arrêt immédiat, sans rien ranger, comme depuis le gestionnaire des tâches.
Never _stop(int code) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final self = kernel.lookupFunction<IntPtr Function(), int Function()>(
    'GetCurrentProcess',
  )();
  kernel.lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
    'TerminateProcess',
  )(self, code);
  exit(code);
}
