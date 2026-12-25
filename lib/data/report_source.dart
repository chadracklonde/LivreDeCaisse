import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import '../domain/report.dart';
import '../domain/role.dart';
import 'book_repository.dart';
import 'operation_repository.dart';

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
  ReportSource(this._operations, this._books);

  final OperationRepository _operations;
  final BookRepository _books;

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
    if (!me.can(Permission.exportReports, DateTime.now())) {
      throw const OperationException(
        'Les rapports sont réservés au Directeur et au Chargé des finances.',
      );
    }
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
