import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../data/directory_repository.dart';
import '../data/loaded.dart';
import '../domain/article.dart';
import '../domain/client.dart';
import '../domain/document_ops.dart';
import '../domain/member.dart';
import '../domain/money.dart';
import '../domain/permission.dart';
import 'offline_notice.dart';

const _msgNoAccess =
    'Le répertoire est réservé au Directeur et au Chargé des finances.';
const _msgClientsNotLoaded =
    'Clients non chargés : lecture impossible pour le moment. '
    'Réessayez plus tard.';
const _msgArticlesNotLoaded =
    'Articles non chargés : lecture impossible pour le moment. '
    'Réessayez plus tard.';
const _msgNameRequired = 'Saisissez le nom du client.';
const _msgNameTooLong = 'Le nom ne peut pas dépasser 120 caractères.';
const _msgAddressTooLong = "L'adresse ne peut pas dépasser 300 caractères.";
const _msgDesignationRequired = 'Saisissez la désignation.';
const _msgDesignationTooLong =
    'La désignation ne peut pas dépasser 300 caractères.';
const _msgUnitTooLong = "L'unité ne peut pas dépasser 20 caractères.";
const _msgPriceRequired = 'Saisissez le prix unitaire.';
const _msgPriceInvalid =
    'Prix invalide : saisissez un nombre positif ou nul, avec deux décimales '
    'au plus.';

/// Message français pour une erreur d'enregistrement ou de suppression.
String directoryErrorMessage(Object error) {
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
        return "Action refusée : vous n'avez pas le droit de modifier le "
            'répertoire.';
      case 'unavailable':
        return 'Connexion indisponible. Réessayez au retour du réseau.';
    }
  }
  if (error is ArgumentError && error.message is String) {
    return error.message as String;
  }
  return "L'enregistrement a échoué. Réessayez.";
}

/// Lit un prix unitaire saisi (virgule ou point, espaces ignorés, deux
/// décimales au plus). Contrairement à [parseAmount], zéro est accepté.
/// `null` si la saisie est invalide ou dépasse [maxAmountCents].
int? parseUnitPrice(String input, Currency currency) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  if (RegExp(r'^0+(?:[.,]0{1,2})?$').hasMatch(text)) return 0;
  return parseAmount(text, currency);
}

bool _priceTooHigh(String input) {
  final text = input.replaceAll(RegExp(r'\s'), '');
  final m = RegExp(r'^(\d+)(?:[.,](\d{1,2}))?$').firstMatch(text);
  if (m == null) return false;
  final cents =
      BigInt.parse(m.group(1)!) * BigInt.from(100) +
      BigInt.parse((m.group(2) ?? '').padRight(2, '0'));
  return cents > BigInt.from(maxAmountCents);
}

/// Prix sans séparateur de milliers, relisible par [parseUnitPrice].
String _plainPrice(int cents) {
  final frac = cents % 100;
  final whole = '${cents ~/ 100}';
  return frac == 0 ? whole : '$whole,${frac.toString().padLeft(2, '0')}';
}

/// Répertoire des clients et des articles (deux onglets). Réservé à ceux qui
/// gèrent les documents : pour les autres, la page n'affiche qu'un message et
/// ne lit rien.
///
/// Les enregistrements ne bloquent pas : hors ligne, le dépôt ne répond qu'au
/// retour du réseau. Le formulaire se ferme dès la validation (l'écriture en
/// attente apparaît dans l'indicateur de connexion) ; si l'envoi échoue plus
/// tard, un message s'affiche.
class DirectoryPage extends StatelessWidget {
  const DirectoryPage({
    required this.me,
    required this.workspaceId,
    required this.directory,
    this.now = DateTime.now,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final DirectoryRepository directory;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    if (!me.can(Permission.manageDocuments, now())) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(_msgNoAccess, key: Key('directory-no-access')),
        ),
      );
    }
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Clients'),
              Tab(text: 'Articles'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _DirectoryTab<Client>(
                  suffix: 'clients',
                  stream: () => directory.watchClients(workspaceId),
                  addLabel: 'Ajouter un client',
                  searchLabel: 'Rechercher un client',
                  emptyText:
                      'Aucun client enregistré. Ajoutez le premier avec '
                      '« Ajouter un client ».',
                  notLoadedText: _msgClientsNotLoaded,
                  idOf: (c) => c.id,
                  nameOf: (c) => c.name,
                  searchText: (c) => '${c.name} ${c.address}',
                  subtitleOf: (c) => c.address,
                  onAdd: (context) => _editClient(context, null),
                  onEdit: _editClient,
                  onDelete: (context, c) => _delete(
                    context,
                    title: 'Supprimer ce client ?',
                    body:
                        'Les documents déjà émis gardent le nom de '
                        '« ${c.name} ».',
                    run: () => directory.deleteClient(workspaceId, c.id),
                  ),
                ),
                _DirectoryTab<Article>(
                  suffix: 'articles',
                  stream: () => directory.watchArticles(workspaceId),
                  addLabel: 'Ajouter un article',
                  searchLabel: 'Rechercher un article',
                  emptyText:
                      'Aucun article enregistré. Ajoutez le premier avec '
                      '« Ajouter un article ».',
                  notLoadedText: _msgArticlesNotLoaded,
                  idOf: (a) => a.id,
                  nameOf: (a) => a.designation,
                  searchText: (a) => '${a.designation} ${a.unit}',
                  subtitleOf: (a) =>
                      '${a.unit.isEmpty ? '' : '${a.unit} · '}'
                      '${formatMoney(a.unitPriceCents, a.currency)}',
                  onAdd: (context) => _editArticle(context, null),
                  onEdit: _editArticle,
                  onDelete: (context, a) => _delete(
                    context,
                    title: 'Supprimer cet article ?',
                    body:
                        'Les documents déjà émis gardent la désignation '
                        'de « ${a.designation} ».',
                    run: () => directory.deleteArticle(workspaceId, a.id),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _report(ScaffoldMessengerState? messenger, Object error) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text(directoryErrorMessage(error))),
    );
  }

  /// Lance [work] sans l'attendre : hors ligne, il ne se termine qu'au retour
  /// du réseau.
  void _fire(
    ScaffoldMessengerState? messenger,
    Future<Object?> Function() work,
  ) {
    final Future<Object?> f;
    try {
      f = work();
    } on Object catch (e) {
      _report(messenger, e);
      return;
    }
    unawaited(
      f.then<void>((_) {}, onError: (Object e) => _report(messenger, e)),
    );
  }

  Future<void> _editClient(BuildContext context, Client? existing) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final draft = await showDialog<Client>(
      context: context,
      builder: (_) => _ClientDialog(existing: existing),
    );
    if (draft == null) return;
    _fire(messenger, () => directory.saveClient(workspaceId, draft));
  }

  Future<void> _editArticle(BuildContext context, Article? existing) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final draft = await showDialog<Article>(
      context: context,
      builder: (_) => _ArticleDialog(existing: existing),
    );
    if (draft == null) return;
    _fire(messenger, () => directory.saveArticle(workspaceId, draft));
  }

  Future<void> _delete(
    BuildContext context, {
    required String title,
    required String body,
    required Future<void> Function() run,
  }) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            key: const Key('confirm-delete'),
            style: _minButton,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _fire(messenger, run);
  }
}

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

class _DirectoryTab<T> extends StatefulWidget {
  const _DirectoryTab({
    required this.suffix,
    required this.stream,
    required this.addLabel,
    required this.searchLabel,
    required this.emptyText,
    required this.notLoadedText,
    required this.idOf,
    required this.nameOf,
    required this.searchText,
    required this.subtitleOf,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final String suffix;
  final Stream<Loaded<List<T>>> Function() stream;
  final String addLabel, searchLabel, emptyText, notLoadedText;
  final String Function(T) idOf, nameOf, searchText, subtitleOf;
  final void Function(BuildContext) onAdd;
  final void Function(BuildContext, T) onEdit;
  final void Function(BuildContext, T) onDelete;

  @override
  State<_DirectoryTab<T>> createState() => _DirectoryTabState<T>();
}

class _DirectoryTabState<T> extends State<_DirectoryTab<T>> {
  late final Stream<Loaded<List<T>>> _stream = widget.stream();
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Widget _message(String text, {Key? key}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, key: key, textAlign: TextAlign.center),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TextField(
            key: Key('search-${widget.suffix}'),
            controller: _query,
            decoration: InputDecoration(
              labelText: widget.searchLabel,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: FilledButton.icon(
              key: Key('add-${widget.suffix}'),
              style: _minButton,
              icon: const Icon(Icons.add),
              label: Text(widget.addLabel),
              onPressed: () => widget.onAdd(context),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<Loaded<List<T>>>(
            stream: _stream,
            builder: (context, snap) {
              if (snap.hasError) {
                return _message(
                  widget.notLoadedText,
                  key: Key('not-loaded-${widget.suffix}'),
                );
              }
              final loaded = snap.data;
              if (loaded == null) {
                return const Center(child: CircularProgressIndicator());
              }
              // Une liste vide venue d'une lecture refusée ou du cache ne
              // dit pas « aucun » : on ne sait pas.
              if (loaded.incomplete) {
                return _message(
                  widget.notLoadedText,
                  key: Key('not-loaded-${widget.suffix}'),
                );
              }
              if (loaded.fromCache && loaded.value.isEmpty) {
                return _message(msgNotReceived);
              }
              final q = foldText(_query.text.trim());
              final items = [
                for (final v in loaded.value)
                  if (q.isEmpty || foldText(widget.searchText(v)).contains(q))
                    v,
              ];
              return ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  if (loaded.fromCache)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: OfflineNotice(),
                    ),
                  if (loaded.skipped > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        '${loaded.skipped} élément(s) illisible(s) '
                        'ignoré(s) : la liste est incomplète.',
                        key: Key('skipped-${widget.suffix}'),
                      ),
                    ),
                  if (loaded.value.isEmpty)
                    _message(
                      widget.emptyText,
                      key: Key('empty-${widget.suffix}'),
                    )
                  else if (items.isEmpty)
                    _message('Aucun résultat pour cette recherche.')
                  else
                    for (final v in items) _tile(context, v),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tile(BuildContext context, T v) {
    final name = widget.nameOf(v);
    final sub = widget.subtitleOf(v);
    final id = widget.idOf(v);
    return ListTile(
      key: Key('${widget.suffix}-$id'),
      title: Text(name, maxLines: 3, overflow: TextOverflow.ellipsis),
      subtitle: sub.isEmpty
          ? null
          : Text(sub, maxLines: 3, overflow: TextOverflow.ellipsis),
      onTap: () => widget.onEdit(context, v),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: Key('edit-${widget.suffix}-$id'),
            tooltip: 'Modifier $name',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.edit),
            onPressed: () => widget.onEdit(context, v),
          ),
          IconButton(
            key: Key('delete-${widget.suffix}-$id'),
            tooltip: 'Supprimer $name',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.delete),
            onPressed: () => widget.onDelete(context, v),
          ),
        ],
      ),
    );
  }
}

class _ClientDialog extends StatefulWidget {
  const _ClientDialog({required this.existing});

  final Client? existing;

  @override
  State<_ClientDialog> createState() => _ClientDialogState();
}

class _ClientDialogState extends State<_ClientDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _address = TextEditingController(
    text: widget.existing?.address ?? '',
  );

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  String? _validateName(String? v) {
    final n = (v ?? '').trim();
    if (n.isEmpty) return _msgNameRequired;
    return n.length > 120 ? _msgNameTooLong : null;
  }

  String? _validateAddress(String? v) =>
      (v ?? '').trim().length > 300 ? _msgAddressTooLong : null;

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    // Les bornes se contrôlent sur le texte rogné : on enregistre ce texte.
    Navigator.of(context).pop(
      Client(
        id: widget.existing?.id ?? '',
        name: _name.text.trim(),
        address: _address.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Nouveau client' : 'Modifier le client',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  key: const Key('client-name'),
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Nom du client'),
                  textInputAction: TextInputAction.next,
                  validator: _validateName,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('client-address'),
                  controller: _address,
                  decoration: const InputDecoration(
                    labelText: 'Adresse (facultative)',
                  ),
                  minLines: 1,
                  maxLines: 3,
                  validator: _validateAddress,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          style: _minButton,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('client-save'),
          style: _minButton,
          onPressed: _submit,
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}

class _ArticleDialog extends StatefulWidget {
  const _ArticleDialog({required this.existing});

  final Article? existing;

  @override
  State<_ArticleDialog> createState() => _ArticleDialogState();
}

class _ArticleDialogState extends State<_ArticleDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _designation = TextEditingController(
    text: widget.existing?.designation ?? '',
  );
  late final _unit = TextEditingController(text: widget.existing?.unit ?? '');
  late final _price = TextEditingController(
    text: widget.existing == null
        ? ''
        : _plainPrice(widget.existing!.unitPriceCents),
  );
  late Currency _currency = widget.existing?.currency ?? Currency.usd;

  @override
  void dispose() {
    _designation.dispose();
    _unit.dispose();
    _price.dispose();
    super.dispose();
  }

  String? _validateDesignation(String? v) {
    final d = (v ?? '').trim();
    if (d.isEmpty) return _msgDesignationRequired;
    return d.length > 300 ? _msgDesignationTooLong : null;
  }

  String? _validateUnit(String? v) =>
      (v ?? '').trim().length > 20 ? _msgUnitTooLong : null;

  String? _validatePrice(String? v) {
    final text = (v ?? '').trim();
    if (text.isEmpty) return _msgPriceRequired;
    if (parseUnitPrice(text, _currency) != null) return null;
    return _priceTooHigh(text)
        ? 'Le prix ne peut pas dépasser '
              '${formatMoney(maxAmountCents, _currency)}.'
        : _msgPriceInvalid;
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.of(context).pop(
      Article(
        id: widget.existing?.id ?? '',
        designation: _designation.text.trim(),
        unit: _unit.text.trim(),
        unitPriceCents: parseUnitPrice(_price.text, _currency)!,
        currency: _currency,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Nouvel article' : "Modifier l'article",
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  key: const Key('article-designation'),
                  controller: _designation,
                  decoration: const InputDecoration(labelText: 'Désignation'),
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.next,
                  validator: _validateDesignation,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('article-unit'),
                  controller: _unit,
                  decoration: const InputDecoration(
                    labelText: 'Unité (facultative)',
                    hintText: 'm, jour, forfait…',
                  ),
                  textInputAction: TextInputAction.next,
                  validator: _validateUnit,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('article-price'),
                  controller: _price,
                  decoration: const InputDecoration(
                    labelText: 'Prix unitaire',
                    hintText: '12,50',
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  validator: _validatePrice,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<Currency>(
                  key: const Key('article-currency'),
                  initialValue: _currency,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Devise'),
                  items: [
                    for (final c in Currency.values)
                      DropdownMenuItem(
                        value: c,
                        child: Text('${c.code} (${c.symbol})'),
                      ),
                  ],
                  onChanged: (c) => setState(() => _currency = c ?? _currency),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          style: _minButton,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('article-save'),
          style: _minButton,
          onPressed: _submit,
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}
