import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/recurrence.dart';
import 'book_repository.dart';
import 'loaded.dart';
import 'recurrence_repository.dart';

/// Échéances à traiter à un jour donné. [more] : il y en a au moins [count] ;
/// [sure] : le serveur a tout confirmé, et rien ne manque au total ; [answered] : chaque lecture a répondu,
/// du cache ou du serveur, ou échoué.
typedef DueCount = ({int count, bool more, bool sure, bool answered});

/// Échéances d'un livre. [failed] : sa lecture a échoué, rien n'est compté ;
/// [unreadable] : une récurrence au moins est illisible. Celle-ci ne rend pas le
/// compte des autres moins sûr : [due] ne la signale pas.
typedef BookDue = ({Book book, DueCount due, bool failed, bool unreadable});

class _Followed {
  _Followed(this.book);

  Book book;
  StreamSubscription<Object?>? sub;

  /// Nulle avant la première réponse, et après une erreur.
  Loaded<List<Recurrence>>? last;
  bool failed = false;
}

/// Récurrences de tous les livres non archivés de [me], pour l'accueil : une
/// écoute par livre. Un livre retiré, ou dont la lecture échoue, ne compte plus.
class DueRecurrences extends ChangeNotifier {
  DueRecurrences({
    required this.books,
    required this.recurrences,
    required this.workspaceId,
    required this.me,
  });

  final BookRepository books;
  final RecurrenceRepository recurrences;
  final String workspaceId;
  final Member me;

  StreamSubscription<Object?>? _booksSub;
  Loaded<List<Book>>? _books;
  bool _booksFailed = false, _disposed = false;
  final _byBook = <String, _Followed>{};

  void start() {
    if (_booksSub == null && !_disposed) _followBooks();
  }

  /// Refait les seules lectures en erreur, qui ne reprennent pas d'elles-mêmes.
  void retry() {
    if (_disposed) return;
    if (booksFailed) _followBooks();
    for (final MapEntry(key: id, value: f) in _byBook.entries) {
      if (f.failed) _follow(id, f);
    }
  }

  /// La lecture de la liste des livres, ou d'un livre, a échoué : il en manque,
  /// ou elle n'est plus à jour.
  bool get booksFailed => _booksFailed || (_books?.failed.isNotEmpty ?? false);

  /// Le serveur a confirmé les livres reçus.
  bool get _booksConfirmed {
    final list = _books;
    return !_booksFailed && list != null && !list.fromCache && !list.incomplete;
  }

  DueCount at(int todayMs) {
    var count = 0;
    var more = false;
    var sure = _booksConfirmed && !booksFailed && (_books?.skipped ?? 0) == 0;
    var answered = _books != null || _booksFailed;
    for (final f in _byBook.values) {
      final d = _dueOf(f, todayMs);
      count += d.count;
      more |= d.more;
      sure &= d.sure && (f.last?.skipped ?? 0) == 0;
      answered &= d.answered;
    }
    return (count: count, more: more, sure: sure, answered: answered);
  }

  /// Les mêmes, livre par livre, dans l'ordre des noms.
  List<BookDue> byBook(int todayMs) {
    String name(_Followed f) => f.book.name.toLowerCase();
    final followed = _byBook.values.toList()
      ..sort((a, b) => name(a).compareTo(name(b)));
    return [
      for (final f in followed)
        (
          book: f.book,
          due: _dueOf(f, todayMs),
          failed: f.failed,
          unreadable: (f.last?.skipped ?? 0) > 0,
        ),
    ];
  }

  DueCount _dueOf(_Followed f, int todayMs) {
    final l = f.last;
    var count = 0;
    var more = false;
    for (final r in l?.value ?? const <Recurrence>[]) {
      final n = dueIndexes(r, todayMs).length;
      count += n;
      more |= n >= maxDueIndexes;
    }
    return (
      count: count,
      more: more,
      sure: _booksConfirmed && l != null && !l.fromCache && !l.pending,
      answered: l != null || f.failed,
    );
  }

  void _followBooks() {
    unawaited(_booksSub?.cancel());
    _booksSub = books
        .watchBooksLoaded(workspaceId, me)
        .listen(
          (l) {
            _books = l;
            _booksFailed = false;
            final open = {
              for (final b in l.value)
                if (!b.archived) b.id: b,
            };
            final known = {for (final b in l.value) b.id};
            _byBook.removeWhere((id, f) {
              // Absent du cache n'est pas « retiré ».
              if (open.containsKey(id) ||
                  (l.fromCache && !known.contains(id))) {
                return false;
              }
              unawaited(f.sub?.cancel());
              return true;
            });
            for (final MapEntry(key: id, value: b) in open.entries) {
              if (_byBook[id] case final f?) {
                f.book = b;
              } else {
                _follow(id, _byBook[id] = _Followed(b));
              }
            }
            _changed();
          },
          onError: (Object _) {
            _booksFailed = true;
            _changed();
          },
        );
  }

  void _follow(String bookId, _Followed f) {
    unawaited(f.sub?.cancel());
    f
      ..last = null
      ..failed = false
      ..sub = recurrences
          .watch(workspaceId, bookId)
          .listen(
            (l) {
              f
                ..last = l
                ..failed = false;
              _changed();
            },
            onError: (Object _) {
              f
                ..last = null
                ..failed = true;
              _changed();
            },
          );
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_booksSub?.cancel());
    for (final f in _byBook.values) {
      unawaited(f.sub?.cancel());
    }
    _byBook.clear();
    _books = null;
    super.dispose();
  }
}
