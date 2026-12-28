import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/update_check.dart';
import '../domain/link_state.dart';
import '../domain/release_info.dart';

/// Ouvre une adresse : [launchUrl], sauf dans les tests.
typedef OpenUrl = Future<bool> Function(
  Uri url, {
  LaunchMode mode,
  String? webOnlyWindowName,
});

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Ce qu'il y a à dire d'une version à prendre.
String _news(ReleaseInfo release, AppPlatform platform) {
  final said = 'La version ${release.version} est disponible.';
  return platform == AppPlatform.web
      ? "$said Enregistrez d'abord votre saisie en cours."
      : said;
}

/// « Voir » ouvre la page de téléchargement ; sur le web, « Recharger la page »
/// suffit à prendre la nouvelle version.
///
/// Recharger est retenu hors ligne, où l'application ne se rouvrirait pas, et
/// tant que des saisies attendent l'envoi.
class _GetButton extends StatefulWidget {
  const _GetButton({
    required this.platform,
    required this.link,
    required this.pendingWrites,
    required this.open,
  });

  final AppPlatform platform;
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;
  final OpenUrl open;

  @override
  State<_GetButton> createState() => _GetButtonState();
}

class _GetButtonState extends State<_GetButton> {
  StreamSubscription<LinkState>? _linkSub;
  StreamSubscription<int>? _pendingSub;

  /// `null` tant que rien n'est dit : retenu aussi, sans raison à donner.
  LinkState? _link;
  int? _pending;

  bool get _web => widget.platform == AppPlatform.web;

  @override
  void initState() {
    super.initState();
    if (!_web) return;
    _linkSub = widget.link().listen(
      (state) => setState(() => _link = state),
      onError: (Object _) {},
    );
    _pendingSub = widget.pendingWrites().listen(
      (count) => setState(() => _pending = count),
      onError: (Object _) {},
    );
  }

  @override
  void dispose() {
    unawaited(_linkSub?.cancel());
    unawaited(_pendingSub?.cancel());
    super.dispose();
  }

  Future<void> _go() async {
    final messenger = ScaffoldMessenger.of(context);
    final web = _web, open = widget.open;
    var ok = false;
    try {
      ok = web
          ? await open(Uri.parse('/'), webOnlyWindowName: '_self')
          : await open(downloadPage, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Aucun navigateur : dit ci-dessous.
    }
    if (ok || !messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          web
              ? "La page ne s'est pas rechargée. Rechargez-la depuis le "
                    'navigateur.'
              : "La page ne s'est pas ouverte. Dans un navigateur, allez à "
                    '${downloadPage.host}${downloadPage.path}.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final ready = !_web || (_link == LinkState.online && pending == 0);
    final why = switch (_link) {
      _ when !_web => null,
      LinkState.offline => 'Attendez le retour du réseau pour recharger.',
      _ when pending != null && pending > 0 =>
        "Des saisies attendent l'envoi : attendez avant de recharger.",
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (why != null) Semantics(liveRegion: true, child: Text(why)),
        TextButton(
          key: const Key('update-get'),
          style: _minButton,
          onPressed: ready ? () => unawaited(_go()) : null,
          child: Text(_web ? 'Recharger la page' : 'Voir'),
        ),
      ],
    );
  }
}

/// Annonce une nouvelle version, sans rien bloquer. Invisible s'il n'y en a
/// pas, si on ne sait pas, ou après « Plus tard ».
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({
    required this.updates,
    required this.link,
    required this.pendingWrites,
    this.open = launchUrl,
    super.key,
  });

  final UpdateCheck updates;

  /// Rien n'est demandé hors ligne : la demande du jour serait perdue.
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;
  final OpenUrl open;

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  late final StreamSubscription<LinkState> _link;
  late final AppLifecycleListener _lifecycle;

  /// Un onglet peut rester devant des jours sans jamais « revenir ».
  /// [UpdateCheck] décide s'il y a lieu de demander.
  late final Timer _hourly;
  bool _online = false;
  ReleaseInfo? _release;

  @override
  void initState() {
    super.initState();
    _link = widget.link().listen((state) {
      _online = state == LinkState.online;
      _check();
    }, onError: (Object _) {});
    _lifecycle = AppLifecycleListener(onResume: _check);
    _hourly = Timer.periodic(const Duration(hours: 1), (_) => _check());
  }

  @override
  void dispose() {
    unawaited(_link.cancel());
    _lifecycle.dispose();
    _hourly.cancel();
    super.dispose();
  }

  void _check() {
    if (_online) unawaited(_load());
  }

  Future<void> _load() async {
    final state = await widget.updates.check();
    if (!mounted) return;
    setState(() {
      _release = switch (state) {
        UpdateReady(:final release, postponed: false) => release,
        _ => null,
      };
    });
  }

  Future<void> _later(ReleaseInfo release) async {
    setState(() => _release = null);
    await widget.updates.later(release);
  }

  @override
  Widget build(BuildContext context) {
    final release = _release;
    if (release == null) return const SizedBox.shrink();
    return Material(
      key: const Key('update-banner'),
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(_news(release, widget.updates.platform)),
              ),
              Wrap(
                children: [
                  _GetButton(
                    platform: widget.updates.platform,
                    link: widget.link,
                    pendingWrites: widget.pendingWrites,
                    open: widget.open,
                  ),
                  TextButton(
                    key: const Key('update-later'),
                    style: _minButton,
                    onPressed: () => unawaited(_later(release)),
                    child: const Text('Plus tard'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// « Mises à jour », dans les réglages : vérifie tout de suite et dit tout,
/// même « on ne sait pas ».
class UpdateSection extends StatefulWidget {
  const UpdateSection({
    required this.updates,
    required this.link,
    required this.pendingWrites,
    super.key,
  });

  final UpdateCheck updates;
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;

  @override
  State<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends State<UpdateSection> {
  UpdateState? _state;
  bool _busy = false;

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _state = null;
    });
    final state = await widget.updates.check(force: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _state = state;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final platform = widget.updates.platform;
    final state = _state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text('Mises à jour', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('update-check'),
          style: _minButton,
          onPressed: _busy ? null : () => unawaited(_check()),
          child: const Text('Vérifier les mises à jour'),
        ),
        if (_busy || state != null) const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: switch (state) {
            null when _busy => const Text('Vérification en cours…'),
            null => const SizedBox.shrink(),
            UpToDate() => const Text('Vous avez la dernière version.'),
            UpdateReady(:final release) => Text(_news(release, platform)),
            UpdateWithoutFile(:final release) => Text(
              'La version ${release.version} est sortie, mais son fichier '
              "n'est pas en ligne pour cet appareil. Demandez-le au Directeur.",
            ),
            UpdateUnknown() => Text(
              'Impossible de vérifier. Réessayez avec une connexion.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          },
        ),
        if (state is UpdateReady)
          _GetButton(
            platform: platform,
            link: widget.link,
            pendingWrites: widget.pendingWrites,
            open: launchUrl,
          ),
      ],
    );
  }
}
