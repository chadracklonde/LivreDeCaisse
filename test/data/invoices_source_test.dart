import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/invoices_source.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/payment.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';

const _ws = 'w1';

/// Abonnement dont le test dicte les réponses.
class _Sub<T> {
  _Sub(this.request);

  /// Limite ou identifiants demandés.
  final Object request;
  final _ctrl = StreamController<Loaded<T>>(sync: true);
  Stream<Loaded<T>> get stream => _ctrl.stream;
  bool get open => _ctrl.hasListener;

  void emit(
    T value, {
    bool cache = false,
    bool incomplete = false,
    int skipped = 0,
  }) => _ctrl.add(
    Loaded(value, fromCache: cache, incomplete: incomplete, skipped: skipped),
  );

  /// Firestore ferme un abonnement en erreur.
  void fail() {
    _ctrl.addError(StateError('refusé'));
    unawaited(_ctrl.close());
  }
}

class _Docs implements DocumentRepository {
  final subs = <_Sub<List<Document>>>[];

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) {
    expect(ws, _ws);
    subs.add(_Sub(limit));
    return subs.last.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Payments implements PaymentRepository {
  final subs = <_Sub<List<Payment>>>[];

  List<_Sub<List<Payment>>> get open => [
    for (final s in subs)
      if (s.open) s,
  ];

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    expect(ws, _ws);
    expect(docIds.length, inInclusiveRange(1, PaymentRepository.maxDocIds));
    subs.add(_Sub(docIds));
    return subs.last.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Document> _invoices(int n, [String prefix = 'f']) => [
  for (var i = 0; i < n; i++) doc(id: '$prefix$i', number: '$i/$prefix'),
];

void main() {
  group('stableChunks', () {
    test('les groupes ne changent pas quand une facture s\'ajoute', () {
      final first = stableChunks(const [], [
        for (var i = 0; i < 31; i++) 'f$i',
      ]);
      expect([for (final c in first) c.length], [30, 1]);
      final next = stableChunks(first, ['f0', 'nouvelle']);
      expect(next.first, first.first);
      expect(next.last, ['f30', 'nouvelle']);
    });

    test('un ajout remplit le dernier groupe, puis en ouvre d\'autres', () {
      final first = stableChunks(const [], ['a', 'b', 'c'], size: 2);
      final next = stableChunks(first, ['x', 'a', 'y', 'z', 'x'], size: 2);
      expect(next, [
        ['a', 'b'],
        ['c', 'x'],
        ['y', 'z'],
      ]);
      expect(first, [
        ['a', 'b'],
        ['c'],
      ], reason: 'les groupes reçus ne sont pas modifiés');
    });

    test('aucun identifiant : aucun groupe', () {
      expect(stableChunks(const [], const []), isEmpty);
    });
  });

  group('InvoicesSource', () {
    late _Docs docs;
    late _Payments payments;
    late InvoicesSource source;
    late int notified;

    setUp(() {
      docs = _Docs();
      payments = _Payments();
      notified = 0;
      source = InvoicesSource(
        documents: docs,
        payments: payments,
        workspaceId: _ws,
      )..addListener(() => notified++);
    });

    test('150 documents dont 60 factures : 3 abonnements', () {
      source
        ..start()
        ..start();
      expect(docs.subs.single.request, 150);
      expect(source.snapshot.documents, isNull);
      docs.subs.single.emit([
        ..._invoices(60),
        for (var i = 0; i < 45; i++) doc(id: 'p$i', type: DocType.proforma),
        for (var i = 0; i < 45; i++) doc(id: 'q$i', type: DocType.quote),
      ]);
      expect(payments.subs, hasLength(2));
      expect(
        [for (final s in payments.subs) ...s.request as List<String>],
        [for (var i = 0; i < 60; i++) 'f$i'],
      );
      // La même liste, confirmée ensuite, ne relit rien.
      docs.subs.single.emit([..._invoices(60)]);
      expect(payments.subs, hasLength(2));
    });

    test('pro forma et devis seuls : aucune lecture de paiement', () {
      source.start();
      docs.subs.single.emit([
        doc(id: 'p', type: DocType.proforma),
        doc(id: 'q', type: DocType.quote),
      ]);
      expect(payments.subs, isEmpty);
      expect(source.snapshot.paymentsConfirmed, isTrue);
      expect(source.snapshot.partial, isFalse);
    });

    test('une facture annulée est suivie aussi', () {
      source.start();
      docs.subs.single.emit([doc(id: 'a', status: DocStatus.cancelled)]);
      expect(payments.subs.single.request, ['a']);
    });

    test('une facture de plus ne relance que le dernier groupe, et garde ses '
        'paiements connus', () {
      source.start();
      docs.subs.single.emit(_invoices(31));
      payments.subs[0].emit([pay(id: 'x', docId: 'f0')]);
      payments.subs[1].emit([pay(id: 'y', docId: 'f30')]);
      expect(source.snapshot.paymentsConfirmed, isTrue);

      docs.subs.single.emit([doc(id: 'n'), ..._invoices(30)]);
      expect(payments.subs, hasLength(3));
      expect(payments.subs[2].request, ['f30', 'n']);
      expect(payments.subs[0].open, isTrue);
      expect(payments.subs[1].open, isFalse);
      final s = source.snapshot;
      expect(s.byDoc['f0']!.single.id, 'x');
      expect(s.byDoc['f30']!.single.id, 'y');
      expect(s.paymentsConfirmed, isFalse);
      expect(s.paymentsConfirmedFor('f0'), isTrue);
      expect(s.paymentsConfirmedFor('f30'), isFalse);
      expect(s.paymentsConfirmedFor('n'), isFalse);

      payments.subs[2].emit([
        pay(id: 'y', docId: 'f30'),
        pay(id: 'z', docId: 'n'),
      ]);
      expect(source.snapshot.byDoc['n']!.single.id, 'z');
      expect(source.snapshot.paymentsConfirmed, isTrue);
    });

    test('les paiements d\'une facture gardent leur ordre', () {
      source.start();
      docs.subs.single.emit([doc(id: 'a'), doc(id: 'b')]);
      payments.subs.single.emit([
        pay(id: '1', docId: 'a'),
        pay(id: '2', docId: 'b'),
        pay(id: '3', docId: 'a', cancelled: true),
      ]);
      expect([for (final p in source.snapshot.byDoc['a']!) p.id], ['1', '3']);
    });

    test('paiements non confirmés : manquants, du cache, incomplets, '
        'illisibles ou en erreur', () {
      source.start();
      docs.subs.single.emit([doc(id: 'a')]);
      final sub = payments.subs.single;
      void uncertain(String why) {
        final s = source.snapshot;
        expect(s.paymentsConfirmed, isFalse, reason: why);
        expect(s.paymentsConfirmedFor('a'), isFalse, reason: why);
        expect(s.partial, isTrue, reason: why);
      }

      void sure() {
        sub.emit([pay(docId: 'a')]);
        expect(source.snapshot.paymentsConfirmed, isTrue);
        expect(source.snapshot.partial, isFalse);
      }

      uncertain('pas encore reçus');
      sure();
      sub.emit([pay(docId: 'a')], cache: true);
      uncertain('cache');
      sure();
      sub.emit([pay(docId: 'a')], incomplete: true);
      uncertain('incomplets');
      sure();
      sub.emit([pay(docId: 'a')], skipped: 1);
      uncertain('illisible');
      sure();
      sub.fail();
      uncertain('erreur');
      expect(source.snapshot.byDoc['a'], hasLength(1), reason: 'gardés');
    });

    test('un groupe en erreur est relu à la réponse suivante des '
        'documents', () {
      source.start();
      docs.subs.single.emit([doc(id: 'a')]);
      payments.subs.single.fail();
      docs.subs.single.emit([doc(id: 'a')]);
      expect(payments.subs, hasLength(2));
      payments.subs[1].emit(const []);
      expect(source.snapshot.paymentsConfirmed, isTrue);
    });

    test('retry ne relit que le groupe en erreur, et garde ses paiements', () {
      source.start();
      docs.subs.single.emit(_invoices(31));
      payments.subs[0].emit([pay(id: 'x', docId: 'f0')]);
      payments.subs[1].emit([pay(id: 'y', docId: 'f30')]);
      expect(source.snapshot.canRetry, isFalse);
      source.retry();
      expect((docs.subs.length, payments.subs.length), (1, 2));

      payments.subs[1].fail();
      expect(source.snapshot.canRetry, isTrue);
      source.retry();
      expect((docs.subs.length, payments.subs.length), (1, 3));
      expect(payments.subs[2].request, ['f30']);
      expect(source.snapshot.byDoc['f30']!.single.id, 'y');
      expect(source.snapshot.paymentsConfirmedFor('f30'), isFalse);
      expect(source.snapshot.canRetry, isFalse, reason: 'déjà en cours');
      payments.subs[2].emit(const []);
      expect(source.snapshot.paymentsConfirmed, isTrue);
      expect(source.snapshot.byDoc['f30'], isNull);
    });

    test('retry relit les documents refusés ou périmés, à la même limite', () {
      source.start();
      docs.subs.single.fail();
      expect(source.snapshot.canRetry, isTrue);
      source.retry();
      expect(source.snapshot.failed, isFalse);
      docs.subs[1].emit(_invoices(150));
      expect(source.snapshot.canRetry, isFalse);
      source.loadMore();
      docs.subs[2].fail();
      expect(source.snapshot.canRetry, isTrue);
      source.retry();
      expect(docs.subs[3].request, 150);
      expect(source.snapshot.documents!.value, hasLength(150));
      docs.subs[3].emit(_invoices(150));
      expect(source.snapshot.stale, isFalse);
    });

    test('retry : rien avant start ni après la fermeture', () {
      source.retry();
      expect(docs.subs, isEmpty);
      source
        ..start()
        ..dispose()
        ..retry();
      expect(docs.subs, hasLength(1));
    });

    test('partiel : limite atteinte, illisibles comptés', () {
      source.start();
      docs.subs.single.emit([
        for (var i = 0; i < 149; i++) doc(id: 'p$i', type: DocType.proforma),
      ]);
      expect(source.snapshot.limitReached, isFalse);
      expect(source.snapshot.partial, isFalse);
      docs.subs.single.emit([
        for (var i = 0; i < 149; i++) doc(id: 'p$i', type: DocType.proforma),
      ], skipped: 1);
      expect(source.snapshot.limitReached, isTrue);
      expect(source.snapshot.partial, isTrue);
    });

    test('partiel : document illisible, du cache, ou rien de reçu', () {
      source.start();
      expect(source.snapshot.partial, isTrue);
      expect(source.snapshot.paymentsConfirmed, isFalse);
      docs.subs.single.emit([doc(type: DocType.quote)], skipped: 1);
      expect(source.snapshot.partial, isTrue);
      docs.subs.single.emit(const [], cache: true);
      expect(source.snapshot.partial, isTrue);
      docs.subs.single.emit(const []);
      expect(source.snapshot.partial, isFalse);
    });

    test('loadMore ajoute 150 ; la limite suit la réponse ; les groupes '
        'pleins restent', () {
      source.start();
      docs.subs.single.emit(_invoices(150));
      expect(payments.subs, hasLength(5));
      source.loadMore();
      expect(docs.subs, hasLength(2));
      expect(docs.subs[0].open, isFalse);
      expect(docs.subs[1].request, 300);
      expect(source.snapshot.limit, 150);
      expect(source.snapshot.limitReached, isTrue);
      docs.subs[1].emit([..._invoices(150), ..._invoices(10, 'g')]);
      expect(source.snapshot.limit, 300);
      expect(source.snapshot.limitReached, isFalse);
      expect(payments.subs, hasLength(6));
    });

    test('loadMore refusé : les lignes restent, périmées ; un nouvel essai '
        'redemande la même limite', () {
      source.start();
      docs.subs.single.emit(_invoices(150));
      source.loadMore();
      docs.subs[1].fail();
      var s = source.snapshot;
      expect((s.failed, s.stale, s.limit), (false, true, 150));
      expect(s.partial, isTrue);
      expect(s.documents!.value, hasLength(150));
      source.loadMore();
      expect(docs.subs[2].request, 300);
      docs.subs[2].emit(_invoices(150));
      s = source.snapshot;
      expect((s.failed, s.stale, s.limit), (false, false, 300));
    });

    test('première lecture en erreur : échec', () {
      source.start();
      docs.subs.single.fail();
      final s = source.snapshot;
      expect((s.failed, s.stale, s.documents), (true, false, null));
      expect(s.partial, isTrue);
      expect(notified, 1);
    });

    test('une facture sortie de la fenêtre reste dans son groupe', () {
      source.start();
      docs.subs.single.emit([doc(id: 'a'), doc(id: 'b')]);
      docs.subs.single.emit([doc(id: 'b')]);
      expect(payments.subs, hasLength(1));
      expect(payments.subs.single.open, isTrue);
    });

    test('fermée, elle coupe tout', () {
      source.start();
      docs.subs.single.emit(_invoices(31));
      expect(payments.open, hasLength(2));
      source.dispose();
      expect(payments.open, isEmpty);
      expect(docs.subs.single.open, isFalse);
    });
  });
}
