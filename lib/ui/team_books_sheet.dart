import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/team_repository.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import 'offline_notice.dart';

const _msgNoBooks =
    "Aucun livre n'a encore été créé. Créez-en un depuis l'accueil.";
const _msgBooksUnavailable = 'Les livres sont indisponibles pour le moment.';

/// « Aucun livre », « 1 livre », « 3 livres » : livres accordés à un membre.
String bookCountLabel(int count) => count <= 0
    ? 'Aucun livre'
    : count == 1
    ? '1 livre'
    : '$count livres';

/// Message français pour un échec d'enregistrement de l'accès aux livres.
String bookAccessErrorMessage(Object error) {
  if (error is CannotModifyDirector) {
    return 'Le Directeur a déjà accès à tous les livres.';
  }
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return "Action refusée : seul le Directeur peut changer l'accès aux "
            'livres.';
      case 'unavailable':
        return 'Connexion indisponible. Réessayez au retour du réseau.';
    }
  }
  return "L'enregistrement de l'accès aux livres a échoué. Réessayez.";
}

/// Ouvre la feuille d'accès aux livres de [member] (Directeur seulement).
///
/// L'enregistrement ne bloque pas : la feuille se ferme dès « Enregistrer »
/// et, si l'envoi échoue plus tard, un message s'affiche sur l'écran appelant.
/// [others] : les autres membres dont on peut reprendre la liste.
Future<void> showBookAccessSheet(
  BuildContext context, {
  required BookRepository books,
  required String workspaceId,
  required Member me,
  required Member member,
  required List<Member> others,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ids = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => _BookAccessSheet(
      member: member,
      others: others,
      books: books.watchBooksLoaded(workspaceId, me),
    ),
  );
  if (ids == null) return;

  void report(Object error) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text(bookAccessErrorMessage(error))),
    );
  }

  // Non bloquant : on n'attend pas la réponse du serveur.
  unawaited(
    Future<void>.sync(
      () => books.setAccess(
        workspaceId,
        me,
        member.uid,
        ids,
        previous: member.bookIds,
      ),
    ).then<void>((_) {}, onError: report),
  );
}

class _BookAccessSheet extends StatefulWidget {
  const _BookAccessSheet({
    required this.member,
    required this.others,
    required this.books,
  });

  final Member member;
  final List<Member> others;
  final Stream<Loaded<List<Book>>> books;

  @override
  State<_BookAccessSheet> createState() => _BookAccessSheetState();
}

class _BookAccessSheetState extends State<_BookAccessSheet> {
  /// Livres cochés (identifiants). Les identifiants inconnus y restent.
  late final Set<String> _selected = widget.member.bookIds.toSet();

  /// Livres archivés listés : déjà accordés au départ, ou repris d'un autre.
  late final Set<String> _archivedShown = widget.member.bookIds.toSet();
  bool _saved = false;

  void _copyFrom(Member other, List<Book> books) {
    final known = {for (final b in books) b.id};
    final unknownKept = _selected.where((id) => !known.contains(id));
    final copied = other.bookIds.where(known.contains).toSet();
    setState(() {
      _selected
        ..clear()
        ..addAll(unknownKept)
        ..addAll(copied);
      _archivedShown.addAll(copied);
    });
  }

  void _save(List<Book> books) {
    if (_saved) return;
    _saved = true;
    final known = {for (final b in books) b.id};
    final ids = [
      for (final b in books)
        if (_selected.contains(b.id)) b.id,
      // Livres disparus : l'accès est conservé tel quel.
      ...(_selected.where((id) => !known.contains(id)).toList()..sort()),
    ];
    Navigator.of(context).pop(ids);
  }

  Widget _body(BuildContext context, AsyncSnapshot<Loaded<List<Book>>> snap) {
    if (snap.hasError) return const Text(_msgBooksUnavailable);
    final loaded = snap.data;
    if (loaded == null) {
      return const Center(
        child: CircularProgressIndicator(key: Key('books-loading')),
      );
    }
    final books = loaded.value, fromCache = loaded.fromCache;
    if (books.isEmpty) {
      return Text(fromCache ? msgNotReceived : _msgNoBooks);
    }
    final known = {for (final b in books) b.id};
    final unknown = _selected.where((id) => !known.contains(id)).length;
    final grey = Theme.of(context).disabledColor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (fromCache) const OfflineNotice(),
        for (final b in books)
          if (!b.archived || _archivedShown.contains(b.id))
            CheckboxListTile(
              key: Key('book-check-${b.id}'),
              value: _selected.contains(b.id),
              onChanged: _saved
                  ? null
                  : (v) => setState(
                      () => v == true
                          ? _selected.add(b.id)
                          : _selected.remove(b.id),
                    ),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                b.name,
                style: b.archived ? TextStyle(color: grey) : null,
              ),
              subtitle: b.archived
                  ? Text('Archivé', style: TextStyle(color: grey))
                  : null,
            ),
        // Du cache, un livre manquant peut exister encore.
        if (unknown > 0 && !fromCache)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              unknown == 1
                  ? "1 livre accordé n'existe plus ; son accès est conservé "
                        'tel quel.'
                  : "$unknown livres accordés n'existent plus ; leur accès "
                        'est conservé tel quel.',
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Loaded<List<Book>>>(
      stream: widget.books,
      builder: (context, snap) {
        final books = snap.data?.value;
        final canSave = books != null && books.isNotEmpty && !_saved;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Livres de ${widget.member.displayName}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(child: _body(context, snap)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (canSave && widget.others.isNotEmpty)
                    PopupMenuButton<Member>(
                      key: const Key('books-copy'),
                      tooltip: 'Reprendre les livres de…',
                      onSelected: (m) => _copyFrom(m, books),
                      itemBuilder: (_) => [
                        for (final m in widget.others)
                          PopupMenuItem<Member>(
                            key: Key('books-copy-${m.uid}'),
                            value: m,
                            child: Text(m.displayName),
                          ),
                      ],
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: 48,
                          minWidth: 48,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.content_copy),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                'Reprendre les livres de…',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Annuler'),
                  ),
                  FilledButton(
                    key: const Key('books-save'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: canSave ? () => _save(books) : null,
                    child: const Text('Enregistrer'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Membres dont on peut reprendre la liste : actifs, sans le Directeur
/// (il a tous les livres) ni [member] lui-même.
List<Member> copySources(List<Member> all, Member member) => [
  for (final m in all)
    if (m.uid != member.uid &&
        m.role != Role.directeur &&
        m.status == MemberStatus.active)
      m,
];
