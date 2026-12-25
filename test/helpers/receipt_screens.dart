import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';

const ws = 'w1';
const root = 'workspaces/$ws';

/// Midi, le 22 décembre 2026 : l'heure des écrans.
final receiptNow = DateTime(2026, 12, 22, 12);

/// Membre du [role] ; l'intérim couvre [receiptNow] sauf si [over].
Member member(
  Role role, {
  List<String> books = const ['b1'],
  bool over = false,
}) {
  final interim = role == Role.caissierInterim;
  return Member(
    uid: role.name,
    displayName: 'Awa',
    email: 'awa@radio.cd',
    role: role,
    bookIds: role == Role.directeur ? const [] : books,
    interimFrom: interim ? DateTime.utc(2026, 11, 1) : null,
    interimUntil: interim
        ? DateTime.utc(2026, over ? 11 : 12, over ? 30 : 31)
        : null,
  );
}

Book book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 0xFF1565C0,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

/// Profil jamais reçu du serveur, tant que [offline].
class _CachedOrganizations extends OrganizationRepository {
  _CachedOrganizations(super.db);

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) => offline
      ? Stream.value(const Loaded(null, fromCache: true))
      : super.watchLoaded(ws);

  bool offline = true;
}

/// Les dépôts des écrans de reçus, tous sur la même base.
class ReceiptRepos {
  ReceiptRepos(this.db, {this.outbox, bool profileFromCache = false}) {
    final audit = AuditLog(db);
    final pending = PendingWrites();
    directory = DirectoryRepository(db);
    organizations = profileFromCache
        ? _CachedOrganizations(db)
        : OrganizationRepository(db);
    books = BookRepository(db, audit);
    operations = OperationRepository(
      db,
      audit,
      pending: pending,
      outbox: outbox,
    );
    verifications = VerificationRepository(db, audit, pending);
    receipts = ReceiptRepository(
      db,
      audit,
      pending,
      outbox,
      directory: directory,
      verifications: verifications,
      organizations: organizations,
      now: () => receiptNow,
    );
  }

  /// Le serveur répond enfin pour le profil : la prochaine lecture l'aura.
  void profileArrives() =>
      (organizations as _CachedOrganizations).offline = false;

  final FirebaseFirestore db;
  final Outbox? outbox;
  late final DirectoryRepository directory;
  late final OrganizationRepository organizations;
  late final BookRepository books;
  late final OperationRepository operations;
  late final VerificationRepository verifications;
  late final ReceiptRepository receipts;
}

/// Retire les espaces insécables.
String plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

/// Taille de l'écran pour voir toute une page sans défiler.
const tall = Size(400, 3000);

Finder k(String key) => find.byKey(Key(key));

/// Texte dont une partie est [part], espaces ordinaires.
Finder saying(String part) => find.byWidgetPredicate(
  (w) => w is Text && plain(w.data ?? '').contains(part),
);

/// Une demi-seconde d'images. `pumpAndSettle` attendrait sans fin un indicateur
/// d'attente.
Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Laisse répondre la base factice, qui utilise de vraies tâches.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await frames(tester);
}

Future<void> pumpHome(
  WidgetTester tester,
  Widget home, {
  Size size = const Size(400, 800),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  await tester.pumpWidget(LivreDeCaisseApp(key: UniqueKey(), home: home));
  await tester.pump();
}

/// Écran avec un bouton « ouvrir » qui lance [open].
Future<void> pumpOpener(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  double scale = 1,
}) async {
  await pumpHome(
    tester,
    Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => open(context),
          child: const Text('ouvrir'),
        ),
      ),
    ),
    scale: scale,
  );
  await tester.tap(find.text('ouvrir'));
  await settle(tester);
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(k(key));
  await frames(tester);
  await tester.tap(k(key));
  await settle(tester);
}

bool enabled(WidgetTester tester, String key) =>
    tester.widget<ButtonStyleButton>(k(key)).onPressed != null;

String typed(WidgetTester tester, String key) =>
    tester.widget<TextField>(k(key)).controller!.text;

/// Aucun débordement, et chaque cible de [keys] tient dans 400 px de large et
/// fait au moins 48 px.
Future<void> expectUsable(WidgetTester tester, List<String> keys) async {
  expect(tester.takeException(), isNull);
  for (final key in keys) {
    await tester.ensureVisible(k(key));
    await frames(tester);
    final r = tester.getRect(k(key));
    expect(r.height, greaterThanOrEqualTo(48), reason: key);
    expect(r.width, greaterThanOrEqualTo(48), reason: key);
    expect(r.left, greaterThanOrEqualTo(0), reason: key);
    expect(r.right, lessThanOrEqualTo(400), reason: key);
  }
  expect(tester.takeException(), isNull);
}
