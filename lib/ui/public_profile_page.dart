import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:material_ui/material_ui.dart';

import '../data/loaded.dart';
import '../data/operation_repository.dart' show OperationException;
import '../data/organization_repository.dart';
import '../data/public_profile_repository.dart';
import '../domain/member.dart';
import '../domain/organization.dart';
import '../domain/permission.dart';
import '../domain/public_profile.dart';
import 'discard_dialog.dart';
import 'offline_notice.dart';

const _msgNoAccess = 'Les coordonnées publiques sont réservées au Directeur.';
const _msgWarning =
    'Ces informations seront visibles par toute personne qui scanne un code '
    'QR de la radio.';
const _msgNothingYet =
    'Rien n\'est encore publié. Les champs sont proposés d\'après le profil de '
    'la radio : relisez-les, puis appuyez sur « Publier ».';
const _msgPublished =
    'Voici les coordonnées déjà publiées. Un champ vidé puis publié n\'est '
    'plus montré.';
const _msgUnconfirmed =
    'Voici les coordonnées connues de cet appareil. Une modification récente '
    'n\'est peut-être pas encore publiée : le serveur ne l\'a pas confirmé.';
const _msgUnreadable = 'Coordonnées publiées illisibles pour le moment.';
const _msgSending =
    'Envoi en cours : rien n\'est publié tant que le serveur n\'a pas '
    'confirmé.';
const _msgDone = 'Coordonnées publiées.';

String _errorMessage(Object error) => switch (error) {
  OperationException(:final messageFr) => messageFr,
  FirebaseException(code: 'permission-denied') =>
    'Publication refusée : seul le Directeur peut publier les coordonnées de '
        'la radio.',
  FirebaseException(code: 'unavailable') =>
    'Connexion indisponible. Rien n\'est publié : réessayez au retour du '
        'réseau.',
  ArgumentError(:final String message) => message,
  _ => 'La publication a échoué. Réessayez.',
};

/// Coordonnées que la page de vérification montre au public. Directeur seul :
/// pour les autres, l'écran n'affiche qu'un message et ne lit rien.
///
/// Préremplies d'après le profil de la radio tant que rien n'est publié, mais
/// enregistrées seulement par « Publier » : rendre un numéro public est un geste
/// voulu.
class PublicProfilePage extends StatefulWidget {
  const PublicProfilePage({
    required this.me,
    required this.workspaceId,
    required this.repo,
    required this.organizations,
    super.key,
  });

  final Member me;
  final String workspaceId;
  final PublicProfileRepository repo;
  final OrganizationRepository organizations;

  @override
  State<PublicProfilePage> createState() => _PublicProfilePageState();
}

class _PublicProfilePageState extends State<PublicProfilePage> {
  /// Clé, libellé, aide et clavier de chaque champ.
  static const _fields = <(String, String, String?, TextInputType)>[
    ('name', 'Nom de la radio', null, TextInputType.text),
    ('phone', 'Téléphone', 'Exemple : +243812345678', TextInputType.phone),
    ('whatsapp', 'WhatsApp', 'Exemple : 243812345678', TextInputType.phone),
    ('email', 'Adresse e-mail', null, TextInputType.emailAddress),
    ('address', 'Adresse', null, TextInputType.streetAddress),
    ('rccm', 'RCCM', null, TextInputType.text),
    ('idNat', 'Identification nationale', null, TextInputType.text),
  ];

  late final bool _allowed = widget.me.can(
    Permission.editOrganization,
    DateTime.now(),
  );
  final _controllers = {for (final f in _fields) f.$1: TextEditingController()};

  StreamSubscription<Loaded<PublicProfile?>>? _publishedSub;
  StreamSubscription<Loaded<Organization?>>? _orgSub;

  /// `null` tant que rien n'est arrivé.
  Loaded<PublicProfile?>? _published;

  /// Une saisie n'est jamais écrasée par ce qui arrive du serveur.
  bool _dirty = false;
  bool _busy = false;
  String? _error, _info;

  /// Le serveur confirme que rien n'est publié.
  bool get _nothingYet => switch (_published) {
    Loaded(value: null, fromCache: false, incomplete: false) => true,
    _ => false,
  };

  /// Pas de publication à l'aveugle : ce qui est en ligne doit être connu.
  bool get _canPublish => !_busy && (_nothingYet || _published?.value != null);

  @override
  void initState() {
    super.initState();
    if (!_allowed) return;
    _publishedSub = widget.repo.watch(widget.workspaceId).listen(_onPublished);
  }

  @override
  void dispose() {
    unawaited(_publishedSub?.cancel());
    unawaited(_orgSub?.cancel());
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill(PublicProfile p) {
    final map = p.toMap();
    for (final e in _controllers.entries) {
      final text = map[e.key]! as String;
      if (e.value.text != text) e.value.text = text;
    }
  }

  void _onPublished(Loaded<PublicProfile?> l) {
    if (!mounted) return;
    setState(() => _published = l);
    final value = l.value;
    if (value != null) {
      if (!_dirty) _fill(value);
    } else if (_nothingYet) {
      _orgSub ??= widget.organizations
          .watchLoaded(widget.workspaceId)
          // Profil illisible : les champs restent vides, à remplir à la main.
          .listen(_onOrganization, onError: (Object _) {});
    }
  }

  void _onOrganization(Loaded<Organization?> l) {
    if (!mounted || _dirty || !_nothingYet) return;
    if (l.value == null && l.fromCache) return;
    _fill(PublicProfile.suggestedFrom(l.value ?? Organization.initial()));
  }

  void _onChanged(String _) {
    if (_dirty && _error == null && _info == null) return;
    setState(() {
      _dirty = true;
      _error = _info = null;
    });
  }

  Future<void> _leave() async {
    final leave = await confirmDiscard(
      context,
      text: 'Vos modifications ne sont pas publiées.',
    );
    if (leave && mounted) Navigator.of(context).pop();
  }

  PublicProfile _typed() {
    String t(String key) => _controllers[key]!.text.trim();
    return PublicProfile(
      name: t('name'),
      phone: publicPhone(t('phone')),
      whatsapp: publicWhatsapp(t('whatsapp')),
      email: t('email'),
      address: t('address'),
      rccm: t('rccm'),
      idNat: t('idNat'),
    );
  }

  Future<void> _publish() async {
    if (!_canPublish) return;
    final profile = _typed();
    final problem = publicProfileProblem(profile);
    if (problem != null) {
      setState(() {
        _error = problem;
        _info = null;
      });
      return;
    }
    // Les champs montrent ce qui part, et le gardent en cas de refus.
    _fill(profile);
    _dirty = true;
    setState(() {
      _busy = true;
      _error = _info = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await widget.repo.save(widget.workspaceId, widget.me, profile);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _dirty = false;
        _info = _msgDone;
      });
    } on Object catch (error) {
      final message = _errorMessage(error);
      if (mounted) {
        setState(() {
          _busy = false;
          _error = message;
        });
      } else if (messenger != null && messenger.mounted) {
        // Écran fermé pendant l'attente : le refus se dit quand même.
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  String _status() {
    if (_busy) return _msgSending;
    final published = _published;
    if (published == null) return 'Lecture en cours…';
    if (published.incomplete) return _msgUnreadable;
    if (published.value != null) {
      return published.fromCache ? _msgUnconfirmed : _msgPublished;
    }
    return published.fromCache ? msgNotReceived : _msgNothingYet;
  }

  Widget _form(BuildContext context) {
    final theme = Theme.of(context);
    final published = _published;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.public, color: theme.colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(_msgWarning, style: theme.textTheme.titleMedium),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(_status(), key: const Key('public-status')),
        if (!_busy && published?.value != null && published!.fromCache)
          const OfflineNotice(),
        const SizedBox(height: 16),
        for (final (key, label, help, keyboard) in _fields)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: TextField(
              key: Key('public-$key'),
              controller: _controllers[key],
              enabled: !_busy,
              keyboardType: keyboard,
              minLines: 1,
              // Le nom et l'adresse se relisent en entier.
              maxLines: key == 'name' || key == 'address' ? null : 1,
              textInputAction: TextInputAction.next,
              onChanged: _onChanged,
              decoration: InputDecoration(
                labelText: label,
                helperText: help,
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              _error!,
              key: const Key('public-error'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (_info != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(_info!),
          ),
        FilledButton(
          key: const Key('public-save'),
          style: const ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size(64, 48)),
          ),
          onPressed: _canPublish ? _publish : null,
          child: const Text('Publier'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Un envoi en cours se suit sans rester sur l'écran : seule une saisie
      // qui n'est pas partie serait perdue.
      canPop: !_dirty || _busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Coordonnées publiques')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: _allowed
                    ? _form(context)
                    : const Text(_msgNoAccess, key: Key('public-no-access')),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
