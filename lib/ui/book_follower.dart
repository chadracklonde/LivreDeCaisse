import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/loaded.dart';
import '../domain/book.dart';
import '../domain/member.dart';
import '../domain/role.dart';
import 'discard_dialog.dart';
import 'offline_notice.dart';
import 'receipt_form.dart' show ReceiptSheet;
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Ce qu'une page par livre reçoit de l'accueil.
typedef BookScope = ({
  Member me,
  String workspaceId,
  CashServices cash,
  DateTime Function() now,
});

/// Page qui montre un livre à la fois (budgets, objectifs, récurrences) : suit
/// les livres du membre, garde celui qui est choisi, et ferme la page ou son
/// formulaire quand le livre ou le droit d'y écrire est retiré.
mixin BookFollower<W extends StatefulWidget> on State<W> {
  StreamSubscription<Object?>? _booksSub;
  Loaded<List<Book>>? books;

  /// Livre affiché, gardé tant qu'il est ouvert au membre.
  String? bookId;
  bool booksFailed = false;

  /// Faux après une erreur, jusqu'à la prochaine réponse : le nom des livres
  /// reste, leur solde n'est plus sûr.
  bool booksRead = false;

  /// Livre du formulaire ou de la question ouverte, et de quoi redessiner le
  /// formulaire quand les données changent.
  String? _formBookId;
  final _changes = ValueNotifier<int>(0);

  BookScope scopeOf(W widget);

  /// Vrai si la page s'ouvre à [me].
  bool mayOpen(Member me, DateTime now);

  /// Début des clés de la page : `goals`.
  String get keyPrefix;

  /// Pourquoi la page, ou son formulaire, s'est fermée seule.
  String get closedText;
  String get formClosedText;
  String get booksFailedText;

  /// Vrai si la page ouvre d'elle-même le premier livre ; sinon, seulement s'il
  /// est le seul.
  bool get opensFirstBook => true;

  /// Le livre affiché a changé ([bookId], peut-être nul) : oublier ce qui était
  /// lu, et suivre le nouveau.
  void followContent();

  BookScope get _scope => scopeOf(widget);

  bool get _allowed => mayOpen(_scope.me, _scope.now());

  Book? get book {
    for (final b in books?.value ?? const <Book>[]) {
      if (b.id == bookId) return b;
    }
    return null;
  }

  bool get mayEdit => !(book?.archived ?? true) && _allowed;

  @override
  void initState() {
    super.initState();
    if (_allowed) {
      followBooks();
    } else {
      _closeSoon();
    }
  }

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = scopeOf(oldWidget).me, me = _scope.me;
    if (old == me) return;
    if (!_allowed) {
      unawaited(_booksSub?.cancel());
      books = null;
      showBook(null);
      _closeSoon();
      return;
    }
    // Retiré de sa fiche : sûr, sans attendre la liste des livres.
    if (me.role != Role.directeur && !me.bookIds.contains(bookId)) {
      books = null;
      showBook(null);
    }
    updateFormSoon();
    if (old.uid != me.uid ||
        old.role != me.role ||
        !listEquals(old.bookIds, me.bookIds)) {
      followBooks();
    }
  }

  @override
  void dispose() {
    unawaited(_booksSub?.cancel());
    _changes.dispose();
    super.dispose();
  }

  /// Ferme la page et ce qu'elle a ouvert, après l'image en cours.
  void _closeSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(SnackBar(content: Text(closedText)));
  });

  /// Redessine le formulaire ouvert, ou le ferme si son livre, ou le droit d'y
  /// écrire, est retiré.
  void updateFormSoon() {
    if (_formBookId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final id = _formBookId;
      if (!mounted || id == null) return;
      // Absent du cache n'est pas « retiré » : [bookId] ne change pas alors.
      if (bookId == id && !(book?.archived ?? false) && _allowed) {
        _changes.value++;
        return;
      }
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).popUntil((r) => r == route);
      messenger?.showSnackBar(SnackBar(content: Text(formClosedText)));
    });
  }

  void followBooks() {
    unawaited(_booksSub?.cancel());
    booksFailed = false;
    _booksSub = _scope.cash.books
        .watchBooksLoaded(_scope.workspaceId, _scope.me)
        .listen(
          (l) => setState(() {
            books = l;
            booksFailed = false;
            booksRead = true;
            final ids = [for (final b in l.value) b.id];
            // Absent du cache n'est pas « retiré ».
            if (bookId != null && !ids.contains(bookId) && !l.fromCache) {
              showBook(null);
            }
            if (bookId == null &&
                (l.value.length == 1 || opensFirstBook && l.value.isNotEmpty)) {
              showBook(
                l.value
                    .firstWhere((b) => !b.archived, orElse: () => l.value.first)
                    .id,
              );
            }
            updateFormSoon();
          }),
          onError: (Object _) => setState(() {
            booksFailed = true;
            booksRead = false;
            updateFormSoon();
          }),
        );
  }

  void showBook(String? id) {
    bookId = id;
    followContent();
  }

  /// Lance [ask], une question ou une feuille, fermée avec le livre affiché.
  Future<T> withBook<T>(Future<T> Function() ask) async {
    _formBookId = bookId;
    try {
      return await ask();
    } finally {
      _formBookId = null;
    }
  }

  /// Vrai si un geste peut commencer : aucune feuille déjà ouverte (un double
  /// appui n'en ouvre pas deux), et le droit d'écrire dans le livre.
  bool mayStart() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (mayEdit) return true;
    setState(() {});
    return false;
  }

  Future<void> openForm(
    Widget Function(Book book, ScaffoldMessengerState? messenger) form,
  ) async {
    if (!mayStart()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final current = book!;
    await withBook(
      () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        // Une saisie ne se perd pas sur un toucher à côté.
        isDismissible: false,
        enableDrag: false,
        builder: (_) => ListenableBuilder(
          listenable: _changes,
          builder: (_, _) => form(current, messenger),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- Affichage

  /// La page : [intro], le choix du livre, puis [rows] si un livre est ouvert.
  Widget bookPage(
    String title,
    List<Widget> Function() rows, {
    String? intro,
  }) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (intro != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(intro),
                ),
              ..._bookChoice(),
              if (booksFailed) _booksFailure(),
              if (bookId != null) ...rows() else ?_noBook(),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> _bookChoice() {
    final list = books?.value ?? const <Book>[];
    if (list.isEmpty) return const [];
    String name(Book b) => b.archived ? '${b.name} (archivé)' : b.name;
    if (list.length == 1) return [Text('Livre : ${name(list.single)}')];
    return [
      SizedBox(
        key: Key('$keyPrefix-book'),
        child: DropdownButtonFormField<String>(
          key: ValueKey((bookId, list.map((b) => b.id).join('/'))),
          initialValue: book?.id,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Livre'),
          items: [
            for (final b in list)
              DropdownMenuItem(
                value: b.id,
                child: Text(name(b), overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) {
            if (id != null && id != bookId) setState(() => showBook(id));
          },
        ),
      ),
    ];
  }

  Widget? _noBook() {
    final l = books;
    if (booksFailed) return null;
    if (l == null) return const Center(child: CircularProgressIndicator());
    if (l.value.isNotEmpty) return message('Choisissez un livre.');
    if (l.failed.isNotEmpty) return _booksFailure();
    return message(
      l.fromCache || l.incomplete || l.skipped > 0
          ? msgNotReceived
          : 'Aucun livre ne vous est ouvert.',
    );
  }

  Widget _booksFailure() => failure(
    booksFailedText,
    '$keyPrefix-books-retry',
    () => setState(followBooks),
  );

  Widget message(String text, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.all(16),
    child: Text(text, textAlign: TextAlign.center),
  );

  Widget failure(String text, String keyName, VoidCallback retry) => Column(
    children: [
      message(text),
      OutlinedButton(
        key: Key(keyName),
        style: _minButton,
        onPressed: retry,
        child: const Text('Réessayer'),
      ),
    ],
  );
}

/// Ce que partagent les formulaires de ces pages : un seul envoi à la fois, et
/// la fermeture quand l'écriture est remise à Firestore.
mixin SheetForm<T extends StatefulWidget> on State<T> {
  final formKey = GlobalKey<FormState>();
  bool busy = false;
  String? error;

  /// Vrai si une saisie serait perdue.
  bool get dirty;

  /// Vrai si aucune question n'est posée dessus et que rien ne part.
  bool get ready => !busy && (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> leave() async {
    if (!ready) return;
    if (dirty && !await confirmDiscard(context)) return;
    if (mounted) answerDialog(context);
  }

  /// [write] rend le motif du refus, ou `null` une fois l'écriture remise.
  Future<void> hand(Future<String?> write) async {
    setState(() {
      busy = true;
      error = null;
    });
    final refusal = await write;
    if (!mounted) return;
    if (refusal == null) {
      // Sans effet si la page vient de fermer le formulaire.
      answerDialog(context);
      return;
    }
    setState(() {
      busy = false;
      error = refusal;
    });
  }

  Widget sheet({
    required List<Widget> children,
    required String cancelKey,
    required String saveKey,
    required String saveLabel,
    required VoidCallback? onSave,
  }) => PopScope(
    // `leave` décide : fermer, demander, ou rien pendant l'envoi.
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(leave());
    },
    child: ReceiptSheet(
      body: Form(
        key: formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...children,
            if (error case final text?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    text,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            if (busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: Key(cancelKey),
          style: _minButton,
          onPressed: busy ? null : leave,
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: Key(saveKey),
          style: _minButton,
          onPressed: busy ? null : onSave,
          child: Text(saveLabel),
        ),
      ],
    ),
  );
}
