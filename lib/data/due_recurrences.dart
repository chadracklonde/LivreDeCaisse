import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/recurrence.dart';
import 'book_repository.dart';
import 'loaded.dart';
import 'recurrence_repository.dart';

/// Échéances à traiter à un jour donné. [more] : il y en a au moins [count] ;
/// [sure] : le serveur a tout confirmé ; [answered] : chaque lecture a répondu,
/// du cache ou du serveur, ou échoué.
typedef DueCount = ({int count, bool more, bool sure, bool answered});

class _Followed {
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
    if (_booksFailed) _followBooks();
    for (final MapEntry(key: id, value: f) in _byBook.entries) {
      if (f.failed) _follow(id, f);
    }
  }

  DueCount at(int todayMs) {
    final list = _books, followed = _byBook.values;
    var count = 0;
    var more = false;
    for (final f in followed) {
      for (final r in f.last?.value ?? const <Recurrence>[]) {
        final n = dueIndexes(r, todayMs).length;
        count += n;
        more |= n >= maxDueIndexes;
      }
    }
    return (
      count: count,
      more: more,
      sure:
          !_booksFailed &&
          list != null &&
          !list.fromCache &&
          !list.incomplete &&
          list.skipped == 0 &&
          followed.every((f) {
            final l = f.last;
            return l != null && !l.fromCache && !l.pending && l.skipped == 0;
          }),
      answered:
          (list != null || _booksFailed) &&
          followed.every((f) => f.last != null || f.failed),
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
                if (!b.archived) b.id,
            };
            final known = {for (final b in l.value) b.id};
            _byBook.removeWhere((id, f) {
              // Absent du cache n'est pas « retiré ».
              if (open.contains(id) || (l.fromCache && !known.contains(id))) {
                return false;
              }
              unawaited(f.sub?.cancel());
              return true;
            });
            for (final id in open) {
              if (_byBook.containsKey(id)) continue;
              _follow(id, _byBook[id] = _Followed());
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
