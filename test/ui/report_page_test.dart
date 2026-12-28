import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/report_source.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document_report.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/domain/report_wording.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/export/file_actions.dart';
import 'package:livre_de_caisse/ui/report_page.dart';

import '../domain/doc_fixtures.dart' as docs;
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';

const _ws = 'w1';

Member _member(Role role, [List<String> bookIds = const ['b1', 'b2']]) =>
    Member(
      uid: 'u',
      displayName: 'Awa',
      email: 'awa@radio.cd',
      role: role,
      bookIds: bookIds,
    );

Book _book(String id, String name, {int usd = 0, bool archived = false}) =>
    Book(
      id: id,
      name: name,
      type: BookType.caisseEspeces,
      color: 1,
      archived: archived,
      openingUsdCents: 0,
      openingCdfCents: 0,
      balanceUsdCents: usd,
      balanceCdfCents: 0,
      createdAt: DateTime.utc(2026),
    );

Operation _op(int amount, DateTime date, {String title = 'Vente'}) => Operation(
  id: 'o$amount',
  bookId: 'b1',
  kind: OpKind.entree,
  title: title,
  currency: Currency.usd,
  amountCents: amount,
  rateX100: 280000,
  date: date,
  categoryId: 'ventesRecettes',
  note: '',
  status: OpStatus.active,
  createdByUid: 'u',
  createdByName: 'Awa',
  createdAt: date,
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

class _Books extends BookRepository {
  _Books(super.db, super.audit);

  final out = StreamController<Loaded<List<Book>>>.broadcast();
  Loaded<List<Book>>? last;

  void put(Loaded<List<Book>> l) => out.add(last = l);

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) async* {
    if (last case final l?) yield l;
    yield* out.stream;
  }
}

class _Reports extends ReportSource {
  _Reports(super.operations, super.books);

  final asked = <String>[];
  Future<void>? gate;
  Object? error;
  bool partial = false;

  /// Livres dont les opérations ont été comptées.
  final counted = <List<String>>[];
  int count = 0;
  Object? countError;
  String? name;
  List<Operation> ops = [];
  DocumentReport Function(ReportPeriod)? documentReport;

  @override
  Future<int> countOperations(
    String ws,
    List<String> bookIds,
    ReportPeriod period,
  ) async {
    counted.add(bookIds);
    if (countError case final e?) throw e;
    return count;
  }

  @override
  Future<BookReport> load(
    String ws,
    Member me,
    String bookId,
    ReportPeriod period,
  ) async {
    asked.add('$bookId ${period.fileSlug}');
    await gate;
    if (error case final e?) throw e;
    return buildBookReport(
      _book(bookId, name ?? 'Livre $bookId', usd: 10000),
      ops,
      period,
      partial: partial,
    );
  }

  @override
  Future<DocumentReport> loadDocuments(
    String ws,
    Member me,
    ReportPeriod period,
  ) async {
    asked.add('pièces ${period.fileSlug}');
    await gate;
    if (error case final e?) throw e;
    return documentReport?.call(period) ??
        buildDocumentReport(period, [], [], [], partial: partial);
  }
}

class _Files implements FilePlatform {
  final done = <(String, Uint8List, String)>[];
  Object? shareError;
  SaveOutcome outcome = SaveOutcome.saved;
  Future<void>? gate;

  @override
  Future<void> share(Uint8List bytes, String fileName, String mimeType) async {
    if (shareError case final e?) throw e;
    done.add(('partage', bytes, fileName));
    await gate;
  }

  @override
  Future<SaveOutcome> save(
    Uint8List bytes,
    String fileName,
    String mimeType,
  ) async {
    done.add(('enregistrement', bytes, fileName));
    return outcome;
  }
}

String _norm(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  final now = DateTime(2026, 12, 26, 14, 5);
  late CashServices cash;
  late _Books books;
  late _Reports reports;
  late _Files files;
  late OrganizationRepository organizations;
  late ValueNotifier<Member> me;
  DateTime? picked;

  setUp(() {
    final db = FakeFirebaseFirestore();
    final real = CashServices.fromFirestore(db);
    organizations = OrganizationRepository(db);
    books = _Books(db, real.audit)
      ..last = Loaded([_book('b1', 'Caisse'), _book('b2', 'Banque')]);
    reports = _Reports(real.operations, books);
    cash = CashServices(
      books: books,
      operations: real.operations,
      transfers: real.transfers,
      payments: real.payments,
      receipts: real.receipts,
      closures: real.closures,
      debts: real.debts,
      planning: real.planning,
      recurrences: real.recurrences,
      alertSettings: real.alertSettings,
      backups: real.backups,
      rates: real.rates,
      directory: real.directory,
      documents: real.documents,
      verifications: real.verifications,
      publicProfiles: real.publicProfiles,
      audit: real.audit,
      pendingWrites: real.pendingWrites,
      reports: reports,
    );
    files = _Files();
    final old = filePlatform;
    filePlatform = files;
    addTearDown(() => filePlatform = old);
    me = ValueNotifier(_member(Role.directeur));
    picked = null;
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(800, 2000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ValueListenableBuilder(
                  valueListenable: me,
                  builder: (_, m, _) => ReportPage(
                    me: m,
                    workspaceId: _ws,
                    cash: cash,
                    organizations: organizations,
                    pickDate: (_, {required initial, required help}) async =>
                        picked,
                    now: () => now,
                  ),
                ),
              ),
            ),
            child: const Text('ouvrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
  }

  Finder key(String k) => find.byKey(Key(k));

  Future<void> tap(WidgetTester tester, String k) async {
    await tester.ensureVisible(key(k));
    await tester.pumpAndSettle();
    await tester.tap(key(k));
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String k, DateTime day) async {
    picked = day;
    await tap(tester, k);
  }

  Future<void> openBooks(WidgetTester tester) async {
    await tester.tap(
      find.byWidgetPredicate((w) => w is DropdownButtonFormField<String?>),
    );
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester, String k) =>
      _norm(tester.widget<Text>(key(k)).data!);

  bool enabled(WidgetTester tester, String k) =>
      tester.widget<ButtonStyleButton>(key(k)).enabled;

  final result = key('report-result');

  group('choix', () {
    testWidgets('livres ouverts seulement, tous en premier, rien n’est lu', (
      tester,
    ) async {
      await open(tester);
      await openBooks(tester);
      final items = [
        for (final w in tester.widgetList<Text>(
          find.descendant(
            of: find.byWidgetPredicate((w) => w is DropdownMenuItem),
            matching: find.byType(Text),
          ),
        ))
          w.data,
      ];
      expect(items.toSet().toList(), ['Tous mes livres', 'Caisse', 'Banque']);
      expect(reports.asked, isEmpty);
      expect(result, findsNothing);
    });

    testWidgets('tous les livres du mois en cours, puis un seul', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, 'report-show');
      expect(reports.asked, ['b1 2026-12', 'b2 2026-12']);
      expect(text(tester, 'report-cash-USD-6'), '200,00 \$');
      reports.asked.clear();
      await openBooks(tester);
      await tester.tap(find.text('Banque').last);
      await tester.pumpAndSettle();
      expect(result, findsNothing);
      await tap(tester, 'report-show');
      expect(reports.asked, ['b2 2026-12']);
      expect(text(tester, 'report-cash-USD-6'), '100,00 \$');
    });

    testWidgets('livre archivé : proposé, et dit', (tester) async {
      books.last = Loaded([_book('b1', 'Vieux', archived: true)]);
      await open(tester);
      expect(key('report-archived-note'), findsOneWidget);
      await openBooks(tester);
      expect(find.text('Vieux (archivé)'), findsWidgets);
    });

    testWidgets('jour, année et période libre', (tester) async {
      await open(tester);
      await tap(tester, 'report-kind-day');
      await tap(tester, 'report-previous');
      await tap(tester, 'report-show');
      await tap(tester, 'report-kind-year');
      await tap(tester, 'report-show');
      await tap(tester, 'report-kind-custom');
      await pick(tester, 'report-from', DateTime(2026, 11, 3));
      await pick(tester, 'report-to', DateTime(2026, 11, 5));
      await tap(tester, 'report-show');
      expect(reports.asked.where((a) => a.startsWith('b1')), [
        'b1 2026-12-25',
        'b1 2026',
        'b1 2026-11-03_2026-11-05',
      ]);
      // Une fin avant le début déplace le début.
      await pick(tester, 'report-to', DateTime(2026, 10, 1));
      await tap(tester, 'report-show');
      expect(reports.asked.last, 'b2 2026-10-01_2026-10-01');
    });

    testWidgets('mois choisi par une date, et mois voisins', (tester) async {
      await open(tester);
      await pick(tester, 'report-date', DateTime(2026, 3, 31));
      await tap(tester, 'report-previous');
      await tap(tester, 'report-show');
      expect(reports.asked.first, 'b1 2026-02');
    });
  });

  testWidgets('plus de 12 mois : question avant de lire', (tester) async {
    await open(tester);
    await pick(tester, 'report-date', DateTime(2025, 11, 1));
    await tap(tester, 'report-show');
    expect(
      find.text(
        "Ce rapport relit tout l'historique depuis cette date. Continuer ?",
      ),
      findsOneWidget,
    );
    await tap(tester, 'report-old-no');
    expect(reports.asked, isEmpty);
    await tap(tester, 'report-show');
    await tap(tester, 'report-old-yes');
    expect(reports.asked, hasLength(2));
    // Les factures ne relisent que leur période.
    await tap(tester, 'report-content-documents');
    await tap(tester, 'report-show');
    expect(reports.asked.last, 'pièces 2025-11');
  });

  group('coût de la lecture', () {
    final question = find.textContaining('opérations à lire');
    FirebaseException failure(String code) =>
        FirebaseException(plugin: 'x', code: code);

    testWidgets('au-delà de 3000 opérations : question avec le nombre', (
      tester,
    ) async {
      reports.count = 3000;
      await open(tester);
      await tap(tester, 'report-show');
      expect(question, findsNothing);
      expect(reports.counted.single, ['b1', 'b2']);
      expect(reports.asked, hasLength(2));

      reports
        ..asked.clear()
        ..count = 12345;
      await tap(tester, 'report-show');
      expect(_norm(tester.widget<Text>(question).data!), contains('12 345'));
      await tap(tester, 'report-many-no');
      expect(reports.asked, isEmpty);
      expect(result, findsNothing);
      expect(key('report-error'), findsNothing);
      expect(enabled(tester, 'report-show'), isTrue);
      await tap(tester, 'report-show');
      await tap(tester, 'report-many-yes');
      expect(reports.asked, hasLength(2));
      expect(result, findsOneWidget);
    });

    testWidgets('factures et reçus : rien à compter', (tester) async {
      reports.count = 5000;
      await open(tester);
      await tap(tester, 'report-content-documents');
      await tap(tester, 'report-show');
      expect(reports.counted, isEmpty);
      expect(result, findsOneWidget);
    });

    testWidgets('compte impossible : le rapport est lu sans question', (
      tester,
    ) async {
      await open(tester);
      for (final e in [
        failure('unavailable'),
        TimeoutException('x'),
        StateError('x'),
      ]) {
        reports
          ..asked.clear()
          ..countError = e;
        await tap(tester, 'report-show');
        expect(question, findsNothing);
        expect(reports.asked, hasLength(2));
        expect(result, findsOneWidget);
      }
    });

    testWidgets('limite du jour atteinte : dite, sans « Réessayez »', (
      tester,
    ) async {
      await open(tester);
      // Au compte : rien d'autre n'est lu.
      reports.countError = failure('resource-exhausted');
      await tap(tester, 'report-show');
      expect(text(tester, 'report-error'), contains('Limite gratuite du jour'));
      expect(text(tester, 'report-error'), isNot(contains('Réessayez')));
      expect(reports.asked, isEmpty);
      // À la lecture, de la caisse comme des pièces.
      reports
        ..countError = null
        ..error = failure('resource-exhausted');
      for (final content in ['cash', 'documents']) {
        await tap(tester, 'report-content-$content');
        await tap(tester, 'report-show');
        expect(
          text(tester, 'report-error'),
          contains('Limite gratuite du jour'),
        );
        expect(text(tester, 'report-error'), isNot(contains('Réessayez')));
        expect(result, findsNothing);
      }
    });
  });

  group('lecture', () {
    testWidgets('progression, et aucun second lancement', (tester) async {
      final gate = Completer<void>();
      reports.gate = gate.future;
      await open(tester);
      await tester.tap(key('report-show'));
      await tester.tap(key('report-show'), warnIfMissed: false);
      await tester.pump();
      expect(key('report-loading'), findsOneWidget);
      expect(enabled(tester, 'report-show'), isFalse);
      await tester.tap(key('report-show'), warnIfMissed: false);
      await tester.tap(key('report-kind-year'), warnIfMissed: false);
      await tester.pump();
      expect(reports.asked, hasLength(2));
      gate.complete();
      await tester.pumpAndSettle();
      expect(result, findsOneWidget);
      expect(find.text('décembre 2026'), findsWidgets);
      expect(enabled(tester, 'report-show'), isTrue);
    });

    testWidgets('page quittée pendant la lecture : rien ne casse', (
      tester,
    ) async {
      final gate = Completer<void>();
      reports.gate = gate.future;
      await open(tester);
      await tester.tap(key('report-show'));
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('refus et panne : un message, aucun montant', (tester) async {
      await open(tester);
      for (final (error, message) in [
        (const OperationException('Demande une connexion.'), 'connexion'),
        (FirebaseException(plugin: 'x', code: 'permission-denied'), 'refusé'),
        (StateError('boom'), 'Réessayez'),
      ]) {
        reports.error = error;
        await tap(tester, 'report-show');
        expect(text(tester, 'report-error'), contains(message));
        expect(find.textContaining('boom'), findsNothing);
        expect(result, findsNothing);
      }
    });

    testWidgets('partiel : dit avant les boutons, jamais « aucune »', (
      tester,
    ) async {
      reports.partial = true;
      await open(tester);
      await tap(tester, 'report-show');
      expect(find.text(cashPartialNotice), findsOneWidget);
      expect(
        tester.getTopLeft(key('report-partial')).dy,
        lessThan(tester.getTopLeft(key('report-share')).dy),
      );
      expect(find.text(noOperationNotice), findsNothing);
      await tap(tester, 'report-content-documents');
      expect(result, findsNothing);
      await tap(tester, 'report-show');
      expect(find.text(reportPartialNotice), findsOneWidget);
      expect(find.textContaining('Aucun'), findsNothing);
      expect(find.textContaining('(0)'), findsNothing);
    });

    testWidgets('sûr et vide : « aucune » est dit', (tester) async {
      await open(tester);
      await tap(tester, 'report-show');
      expect(find.text(noOperationNotice), findsOneWidget);
      expect(key('report-partial'), findsNothing);
      await tap(tester, 'report-content-documents');
      await tap(tester, 'report-show');
      expect(find.text(noInvoiceNotice(partial: false)), findsOneWidget);
      expect(find.text(noReceiptNotice(partial: false)), findsOneWidget);
    });

    testWidgets('liste des livres incertaine : « tous » est incomplet', (
      tester,
    ) async {
      final list = books.last!.value;
      for (final uncertain in [
        Loaded(list, fromCache: true),
        Loaded(list, incomplete: true),
        Loaded(list, skipped: 1),
      ]) {
        books.last = uncertain;
        await open(tester);
        await tap(tester, 'report-show');
        expect(key('report-partial'), findsOneWidget);
        await tap(tester, 'report-format-csv');
        await tap(tester, 'report-save');
        expect(utf8.decode(files.done.last.$2), contains(cashPartialNotice));
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      // Un livre refusé manque à la liste sans autre signe.
      me.value = _member(Role.chargeFinances, ['b1', 'b2', 'b3']);
      books.last = Loaded(list);
      await open(tester);
      await tap(tester, 'report-show');
      expect(key('report-partial'), findsOneWidget);
    });

    testWidgets('livres illisibles ou pas reçus : dit, puis réessayé', (
      tester,
    ) async {
      books.last = const Loaded([], fromCache: true);
      await open(tester);
      expect(key('report-books-unknown'), findsOneWidget);
      expect(enabled(tester, 'report-show'), isFalse);
      books.out.addError(StateError('refus'));
      await tester.pumpAndSettle();
      books.last = Loaded([_book('b1', 'Caisse')]);
      await tap(tester, 'report-books-retry');
      expect(enabled(tester, 'report-show'), isTrue);
    });

    testWidgets('seul livre illisible : pas « aucun livre », et réessayé', (
      tester,
    ) async {
      me.value = _member(Role.chargeFinances, ['b1']);
      books.last = const Loaded([], failed: {'b1'});
      await open(tester);
      expect(find.textContaining('Aucun livre'), findsNothing);
      books.last = Loaded([_book('b1', 'Caisse')]);
      await tap(tester, 'report-books-retry');
      expect(enabled(tester, 'report-show'), isTrue);
    });
  });

  testWidgets(
    'factures : totaux par devise et paiement dans une autre devise',
    (tester) async {
      reports.documentReport = (p) => buildDocumentReport(
        p,
        [docs.doc()],
        <Payment>[pay(creditCurrency: Currency.cdf)],
        [receipt(dateMs: docs.day(2026, 12, 20))],
      );
      await open(tester);
      await tap(tester, 'report-content-documents');
      expect(find.text('Tous mes livres'), findsNothing);
      await tap(tester, 'report-show');
      expect(text(tester, 'report-invoices-USD-2'), '100,00 \$');
      expect(find.textContaining('1 facture à vérifier'), findsOneWidget);
      expect(key('report-receipts-USD-0'), findsOneWidget);
    },
  );

  group('fichiers', () {
    setUp(() => reports.ops = [_op(2500, DateTime.utc(2026, 12, 5))]);

    testWidgets('Excel par défaut, nom avec période et jour de sortie', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-share');
      final (how, bytes, name) = files.done.single;
      expect(how, 'partage');
      expect(name, 'Rapport-caisse-tous-2026-12-sorti-le-2026-12-26.xlsx');
      expect(String.fromCharCodes(bytes.take(2)), 'PK');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('nom du fichier : livre nettoyé, et « incomplet »', (
      tester,
    ) async {
      reports
        ..partial = true
        ..name = 'Caisse n° 1 : "été" / <siège>';
      books.last = Loaded([_book('b1', 'Caisse')]);
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-save');
      expect(
        files.done.single.$3,
        'Rapport-caisse-Caisse-n-1-été-siège-2026-12-incomplet'
        '-sorti-le-2026-12-26.xlsx',
      );
    });

    testWidgets('CSV : une feuille par livre à la suite', (tester) async {
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-format-csv');
      await tap(tester, 'report-save');
      final (how, bytes, name) = files.done.single;
      expect(how, 'enregistrement');
      expect(name, endsWith('.csv'));
      final csv = utf8.decode(bytes);
      expect(cashReportTitle.allMatches(csv), hasLength(3));
      expect('Lu le 26/12/2026 à 14:05'.allMatches(csv), hasLength(3));
      expect(csv, contains('\r\n\r\n$cashReportTitle'));
      expect(csv, isNot(contains(documentReportTitle)));
      expect(find.textContaining(name), findsOneWidget);
    });

    testWidgets('factures : PDF nommé, à l’heure de l’appareil', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, 'report-content-documents');
      await tap(tester, 'report-show');
      expect(find.textContaining('26/12/2026 à 14:05'), findsOneWidget);
      await tap(tester, 'report-format-pdf');
      await tester.runAsync(() async {
        await tester.tap(key('report-save'));
        await tester.pump();
        for (var i = 0; i < 50 && files.done.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      final (_, bytes, name) = files.done.single;
      expect(name, 'Rapport-factures-tous-2026-12-sorti-le-2026-12-26.pdf');
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    testWidgets('changer la période, le livre ou le contenu retire le '
        'résultat', (tester) async {
      await open(tester);
      for (final change in [
        'report-previous',
        'report-kind-year',
        'report-content-documents',
      ]) {
        await tap(tester, 'report-show');
        expect(result, findsOneWidget);
        await tap(tester, change);
        expect(result, findsNothing);
        expect(key('report-share'), findsNothing);
      }
    });

    testWidgets('partage impossible : enregistré, et dit', (tester) async {
      files
        ..shareError = const ShareUnavailable()
        ..outcome = SaveOutcome.downloaded;
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-share');
      expect(files.done.single.$1, 'enregistrement');
      expect(
        find.text(
          "Le partage n'est pas possible ici : le fichier a été téléchargé.",
        ),
        findsOneWidget,
      );
    });

    testWidgets('dans un navigateur : téléchargé, et dit', (tester) async {
      files.outcome = SaveOutcome.downloaded;
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-save');
      expect(find.textContaining('Fichier téléchargé : '), findsOneWidget);
    });

    testWidgets('renoncer ne dit rien, échouer le dit', (tester) async {
      files.outcome = SaveOutcome.cancelled;
      await open(tester);
      await tap(tester, 'report-show');
      await tap(tester, 'report-save');
      expect(find.byType(SnackBar), findsNothing);
      files.shareError = StateError('boom');
      await tap(tester, 'report-share');
      expect(find.textContaining('pas pu être partagé'), findsOneWidget);
    });

    testWidgets('un seul partage à la fois', (tester) async {
      final gate = Completer<void>();
      files.gate = gate.future;
      await open(tester);
      await tap(tester, 'report-show');
      await tester.tap(key('report-share'));
      await tester.pump();
      await tester.pump();
      for (final k in ['report-share', 'report-save', 'report-show']) {
        expect(enabled(tester, k), isFalse, reason: k);
      }
      gate.complete();
      await tester.pumpAndSettle();
      expect(files.done, hasLength(1));
      expect(enabled(tester, 'report-share'), isTrue);
    });
  });

  group('droit perdu, page ouverte', () {
    for (final (name, after) in [
      ('dernier livre retiré', _member(Role.chargeFinances, [])),
      ('devenu caissier', _member(Role.caissier)),
    ]) {
      testWidgets('$name : page fermée, aucun montant', (tester) async {
        me.value = _member(Role.chargeFinances);
        await open(tester);
        await tap(tester, 'report-show');
        expect(find.textContaining('\$'), findsWidgets);
        me.value = after;
        await tester.pump();
        expect(find.textContaining('\$'), findsNothing);
        await tester.pumpAndSettle();
        expect(find.byType(ReportPage), findsNothing);
        expect(find.text('ouvrir'), findsOneWidget);
      });
    }

    testWidgets('pendant la lecture : le résultat n’arrive jamais', (
      tester,
    ) async {
      final gate = Completer<void>();
      reports.gate = gate.future;
      me.value = _member(Role.chargeFinances);
      await open(tester);
      await tester.tap(key('report-show'));
      await tester.pump();
      me.value = _member(Role.chargeFinances, ['b1']);
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(result, findsNothing);
      expect(find.byType(ReportPage), findsOneWidget);
    });

    testWidgets('livre choisi retiré de la liste pendant la lecture ou le '
        'partage : rien ne reste bloqué', (tester) async {
      Future<void> choose() async {
        books.put(Loaded([_book('b1', 'Caisse'), _book('b2', 'Banque')]));
        await tester.pumpAndSettle();
        await openBooks(tester);
        await tester.tap(find.text('Banque').last);
        await tester.pumpAndSettle();
      }

      await open(tester);
      await choose();
      final reading = Completer<void>();
      reports.gate = reading.future;
      await tester.tap(key('report-show'));
      await tester.pump();
      expect(enabled(tester, 'report-show'), isFalse);
      books.put(Loaded([_book('b1', 'Caisse')]));
      await tester.pumpAndSettle();
      expect(key('report-loading'), findsNothing);
      expect(enabled(tester, 'report-show'), isTrue);
      reading.complete();
      await tester.pumpAndSettle();
      expect(result, findsNothing);

      reports.gate = null;
      await choose();
      await tap(tester, 'report-show');
      final sharing = Completer<void>();
      files.gate = sharing.future;
      await tester.tap(key('report-share'));
      await tester.pump();
      await tester.pump();
      expect(enabled(tester, 'report-show'), isFalse);
      books.put(Loaded([_book('b1', 'Caisse')]));
      await tester.pumpAndSettle();
      expect(result, findsNothing);
      expect(enabled(tester, 'report-show'), isTrue);
      sharing.complete();
      await tester.pumpAndSettle();
      await tap(tester, 'report-show');
      expect(result, findsOneWidget);
    });

    testWidgets('liste vidée pendant la question des 12 mois : refus dit', (
      tester,
    ) async {
      await open(tester);
      await pick(tester, 'report-date', DateTime(2025, 1, 1));
      await tap(tester, 'report-show');
      books.put(const Loaded([]));
      await tester.pumpAndSettle();
      await tap(tester, 'report-old-yes');
      expect(tester.takeException(), isNull);
      expect(reports.asked, isEmpty);
      expect(result, findsNothing);
      expect(text(tester, 'report-error'), contains('liste de vos livres'));
    });

    testWidgets('question ouverte par-dessus : fermée aussi', (tester) async {
      me.value = _member(Role.chargeFinances);
      await open(tester);
      await pick(tester, 'report-date', DateTime(2025, 1, 1));
      await tap(tester, 'report-show');
      me.value = _member(Role.caissier);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(ReportPage), findsNothing);
      expect(reports.asked, isEmpty);
    });

    testWidgets('caissier ou membre sans livre : rien n’est montré ni lu', (
      tester,
    ) async {
      for (final m in [
        _member(Role.caissier),
        _member(Role.chargeFinances, []),
      ]) {
        me.value = m;
        await open(tester);
        expect(find.byType(ReportPage), findsNothing);
      }
      expect(reports.asked, isEmpty);
    });
  });

  testWidgets('400 px, texte à 1,6 : aucun débordement, cibles de 48 px', (
    tester,
  ) async {
    reports
      ..partial = true
      ..ops = [_op(99999999999, DateTime.utc(2026, 12, 5))]
      ..documentReport = (p) => buildDocumentReport(
        p,
        [
          docs.doc(lines: [docs.line(100, 99999999999)]),
        ],
        [pay(creditCurrency: Currency.cdf)],
        [receipt(dateMs: docs.day(2026, 12, 20))],
        partial: true,
      );
    await open(tester, size: const Size(400, 700), textScale: 1.6);
    for (final k in ['day', 'month', 'year', 'custom']) {
      await tap(tester, 'report-kind-$k');
      expect(tester.takeException(), isNull);
    }
    for (final content in ['cash', 'documents']) {
      await tap(tester, 'report-content-$content');
      await tap(tester, 'report-show');
      for (final k in ['report-share', 'report-save', 'report-show']) {
        await tester.ensureVisible(key(k));
        await tester.pumpAndSettle();
        expect(tester.getSize(key(k)).height, greaterThanOrEqualTo(48));
      }
      expect(tester.takeException(), isNull);
    }
  });
}
