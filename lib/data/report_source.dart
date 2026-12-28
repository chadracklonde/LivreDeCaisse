import '../domain/book.dart';
import '../domain/document.dart';
import '../domain/document_report.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/receipt.dart';
import '../domain/report.dart';
import '../domain/role.dart';
import 'book_repository.dart';
import 'document_repository.dart';
import 'loaded.dart';
import 'operation_repository.dart';
import 'payment_repository.dart';
import 'receipt_repository.dart';

/// Ce que le serveur a dit d'un livre.
enum _Answer {
  confirmed,

  /// Une écriture de cet appareil attend encore : le solde lu n'est pas sûr.
  pending,
  unreachable,
}

/// Lectures ponctuelles d'un rapport, avec contrôle du solde.
///
/// Le livre et ses opérations se lisent en deux requêtes : une opération saisie
/// entre les deux fausserait l'ouverture. Le livre est donc relu après.
class ReportSource {
  /// Les trois derniers dépôts ne servent qu'à [loadDocuments].
  ReportSource(
    this._operations,
    this._books, {
    this.documents,
    this.payments,
    this.receipts,
  });

  final OperationRepository _operations;
  final BookRepository _books;
  final DocumentRepository? documents;
  final PaymentRepository? payments;
  final ReceiptRepository? receipts;

  /// Rapport du livre [bookId] sur [period]. Sans certitude (hors ligne, solde
  /// qui bouge, opération illisible), il est [BookReport.partial].
  ///
  /// Lève [OperationException] si [me] n'y a pas droit ou si le livre n'est ni
  /// joignable ni sur cet appareil ; un refus du serveur ressort tel quel.
  Future<BookReport> load(
    String ws,
    Member me,
    String bookId,
    ReportPeriod period,
  ) async {
    _checkRight(me);
    // Hors ligne, les règles ne protègent pas un livre resté dans le cache.
    if (me.role != Role.directeur && !me.bookIds.contains(bookId)) {
      throw const OperationException('Vous n\'avez pas accès à ce livre.');
    }

    for (var retried = false; ; retried = true) {
      final (before, first) = await _read(ws, bookId);
      final ops = await _operations.readSince(
        ws,
        bookId,
        period.from,
        cacheOnly: first == _Answer.unreachable,
      );
      final after = before == null || ops.fromCache
          ? null
          : (await _read(ws, bookId)).$1;
      if (before == null || after == null) {
        final book = await _cached(ws, bookId);
        return buildBookReport(book, ops.value, period, partial: true);
      }
      // Deux mouvements qui s'annulent laissent le solde égal, mais pas la
      // dernière opération.
      final moved =
          before.lastOpId != after.lastOpId ||
          Currency.values.any((c) => before.balanceIn(c) != after.balanceIn(c));
      if (moved && !retried) continue;
      return buildBookReport(
        after,
        ops.value,
        period,
        partial: moved || ops.skipped > 0,
      );
    }
  }

  /// Opérations que [load] lirait pour tous les livres [bookIds] : elles
  /// comptent dans la limite gratuite du jour. Toute erreur ressort.
  Future<int> countOperations(
    String ws,
    List<String> bookIds,
    ReportPeriod period,
  ) async {
    final counts = await Future.wait([
      for (final id in bookIds) _operations.countSince(ws, id, period.from),
    ]);
    return counts.fold<int>(0, (a, b) => a + b);
  }

  /// Factures et reçus de toute la radio datés de [period]. Dès qu'une des trois
  /// lectures n'est pas confirmée par le serveur, ou qu'une pièce est illisible,
  /// il est [DocumentReport.partial].
  ///
  /// Lève [OperationException] si [me] n'y a pas droit ou n'a aucun livre ; un
  /// refus du serveur ressort tel quel.
  Future<DocumentReport> loadDocuments(
    String ws,
    Member me,
    ReportPeriod period,
  ) async {
    _checkRight(me);
    // Hors ligne, les règles ne protègent pas ce qui est resté dans le cache.
    if (!me.hasAnyBook) {
      throw const OperationException('Aucun livre ne vous est attribué.');
    }
    final (documents, payments, receipts) = (
      this.documents!,
      this.payments!,
      this.receipts!,
    );

    late Loaded<List<Document>> docs;
    late Loaded<List<Payment>> paid;
    late Loaded<List<Receipt>> given;
    Future<void> readInvoices() async {
      docs = await documents.readPeriod(ws, period.from, period.end);
      paid = await payments.readForDocs(ws, [
        for (final d in docs.value)
          if (d.type == DocType.invoice) d.id,
      ]);
    }

    Future<void> readReceipts() async =>
        given = await receipts.readPeriod(ws, period.from, period.end);

    await Future.wait([readInvoices(), readReceipts()]);
    return buildDocumentReport(
      period,
      docs.value,
      paid.value,
      given.value,
      partial: [docs, paid, given].any((l) => l.fromCache || l.skipped > 0),
    );
  }

  static void _checkRight(Member me) {
    if (me.can(Permission.exportReports, DateTime.now())) return;
    throw const OperationException(
      'Les rapports sont réservés au Directeur et au Chargé des finances.',
    );
  }

  /// Livre lu sur le serveur ; `null` s'il n'est pas confirmé.
  Future<(Book?, _Answer)> _read(String ws, String bookId) async {
    final Book? book;
    try {
      book = await _decoded(
        _books.fromServer(ws, bookId).timeout(serverReadLimit),
      );
    } on StateError catch (_) {
      return (null, _Answer.pending);
    } catch (e) {
      if (!isServerUnreachable(e)) rethrow;
      return (null, _Answer.unreachable);
    }
    if (book == null) {
      throw const OperationException('Ce livre est introuvable.');
    }
    return (book, _Answer.confirmed);
  }

  Future<Book> _cached(String ws, String bookId) async =>
      await _decoded(_books.fromCache(ws, bookId)) ??
      (throw const OperationException(
        'Ce rapport demande une connexion : cet appareil n\'a pas ce livre.',
      ));

  /// Un livre illisible (donnée corrompue ou d'une version future) devient un
  /// refus que l'écran sait dire ; toute autre erreur ressort.
  static Future<Book?> _decoded(Future<Book?> read) async {
    const unreadable = OperationException(
      'Ce livre n\'a pas pu être lu. Mettez l\'application à jour, puis '
      'réessayez.',
    );
    try {
      return await read;
    } on ArgumentError catch (_) {
      throw unreadable;
    } on TypeError catch (_) {
      throw unreadable;
    } on FormatException catch (_) {
      throw unreadable;
    }
  }
}
