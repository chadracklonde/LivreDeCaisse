import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'backup.dart';
import 'book.dart';
import 'member.dart';
import 'money.dart';
import 'operation.dart';
import 'truncate.dart';

/// Début des identifiants d'opérations remises en place depuis une sauvegarde.
/// Ceux que tire Firestore n'ont pas de `_`.
const String restoredIdPrefix = 'rs_';

/// Opérations restaurées au plus en une fois : deux écritures chacune, sur les
/// 20 000 gratuites du jour. Le reste va à la radio.
const int restorePerDay = 9000;

const _maxId = 128, _maxNote = 500, _maxBookName = 60;

/// Identifiant de l'opération [oldId] une fois restaurée, toujours le même :
/// c'est lui qui empêche de la compter deux fois. Ne jamais changer ce calcul.
String restoredOperationId(String oldId) {
  final id = '$restoredIdPrefix$oldId';
  if (id.length <= _maxId) return id;
  // Couper ferait se confondre deux longs identifiants.
  return '$restoredIdPrefix${sha256.convert(utf8.encode(oldId))}';
}

/// [old] comme une ligne simple du livre [bookId], écrite par [by] : les règles
/// l'exigent, et refusent un lien vers un transfert ou un paiement d'avant. La
/// note nomme l'auteur d'origine.
Operation restoredOperation(
  Operation old, {
  required String bookId,
  required Member by,
  required DateTime at,
}) => Operation(
  id: restoredOperationId(old.id),
  bookId: bookId,
  kind: old.kind,
  title: old.title,
  currency: old.currency,
  amountCents: old.amountCents,
  rateX100: old.rateX100,
  date: old.date,
  categoryId: old.categoryId,
  note: _restoredNote(old),
  status: OpStatus.active,
  createdByUid: by.uid,
  createdByName: by.displayName,
  createdAt: at,
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: old.toCurrency,
  toAmountCents: old.toAmountCents,
);

String _restoredNote(Operation old) {
  const start = "Saisi à l'origine par ";
  final note = old.note.trimRight();
  // Déjà restaurée une fois : son auteur d'alors n'est que celui qui restaurait.
  if (old.id.startsWith(restoredIdPrefix) &&
      note.endsWith('.') &&
      note.contains(start)) {
    return note;
  }
  // 100 signes : la longueur permise d'un nom.
  final origin = '$start${truncate(old.createdByName, 100)}.';
  if (note.isEmpty) return origin;
  return '${truncate(note, _maxNote - origin.length - 1).trimRight()} $origin';
}

/// Nom du livre où [name] est restauré, dans la longueur permise.
String restoredBookName(String name) {
  const suffix = ' (restauré)';
  return truncate(name, _maxBookName - suffix.length).trimRight() + suffix;
}

/// Ce qu'une sauvegarde permet de remettre en place d'un livre.
class BookRestore {
  BookRestore._(this.saved, this.operations, this.deleted, this.problem);

  factory BookRestore._of(Backup b, Book saved) {
    final docs = b.collections['operations'];
    final root = 'books/${saved.id}/operations/';
    final active = <Operation>[];
    var deleted = 0, unreadable = 0;
    for (final (:path, :data) in docs ?? const <BackupDoc>[]) {
      if (!path.startsWith(root)) continue;
      try {
        final op = Operation.fromMap(
          saved.id,
          path.substring(root.length),
          data,
        );
        op.status == OpStatus.active ? active.add(op) : deleted++;
      } on Object {
        unreadable++;
      }
    }
    active.sort((x, y) {
      final byDate = x.date.compareTo(y.date);
      if (byDate != 0) return byDate;
      final byEntry = x.createdAt.compareTo(y.createdAt);
      return byEntry != 0 ? byEntry : x.id.compareTo(y.id);
    });
    return BookRestore._(
      saved,
      active,
      deleted,
      docs == null
          ? "Cette copie ne contient pas les opérations : ce livre ne peut pas "
                'être restauré.'
          : unreadable > 0
          ? "Des opérations de ce livre ($unreadable) sont illisibles dans la "
                'sauvegarde : il ne peut pas être restauré.'
          : null,
    );
  }

  /// Le livre tel qu'il était.
  final Book saved;

  /// Opérations actives, dans l'ordre du livre.
  final List<Operation> operations;

  /// Opérations supprimées, laissées de côté.
  final int deleted;

  /// Pourquoi ce livre ne peut pas être restauré, ou `null`.
  final String? problem;

  late final Set<String> ids = {
    for (final op in operations) restoredOperationId(op.id),
  };
}

/// Livres de [b], par nom ; `unreadable` compte ceux qui sont illisibles.
({List<BookRestore> books, int unreadable}) bookRestores(Backup b) {
  final docs = b.collections['books'] ?? const <BackupDoc>[];
  final books = <BookRestore>[];
  for (final (:path, :data) in docs) {
    final Book saved;
    try {
      saved = Book.fromMap(path.split('/').last, data);
    } on Object {
      continue;
    }
    books.add(BookRestore._of(b, saved));
  }
  books.sort(
    (x, y) => x.saved.name.toLowerCase().compareTo(y.saved.name.toLowerCase()),
  );
  return (books: books, unreadable: docs.length - books.length);
}

/// Les deux soldes, jamais additionnés : `10,00 $ et 5 000 FC`.
String balancesText(Book b) =>
    [for (final c in Currency.values) formatMoney(b.balanceIn(c), c)]
        .join(' et ');

/// L'écart entre le livre restauré [got] et le livre sauvegardé, ou `null`.
String? restoredBalanceProblem(Book got, Book saved) =>
    Currency.values.every((c) => got.balanceIn(c) == saved.balanceIn(c))
    ? null
    : 'Le solde obtenu (${balancesText(got)}) diffère de celui de la '
          'sauvegarde (${balancesText(saved)}).';
