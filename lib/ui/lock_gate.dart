import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_lock.dart';
import '../data/app_preview.dart';
import '../data/auth_service.dart';
import '../data/biometrics.dart';
import '../domain/pin_code.dart';
import 'brand_logo.dart';
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Donne au verrou la touche Retour avant les pages.
///
/// Les observateurs sont prévenus dans l'ordre de leur inscription : celui-ci
/// doit être au-dessus de `MaterialApp`, qui fermerait sinon la page cachée.
class BackGuard extends StatefulWidget {
  const BackGuard({required this.child, super.key});

  final Widget child;

  @override
  State<BackGuard> createState() => _BackGuardState();
}

class _BackGuardState extends State<BackGuard> with WidgetsBindingObserver {
  /// Vrai si Retour a été pris : les pages ne le voient pas.
  bool Function()? onBack;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async => onBack?.call() ?? false;

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Relie le verrou à la personne connectée. Placé au-dessus du `Navigator`.
class LockLayer extends StatefulWidget {
  const LockLayer({
    required this.auth,
    required this.lock,
    required this.biometrics,
    required this.child,
    this.now = DateTime.now,
    super.key,
  });

  final AuthService auth;
  final AppLock lock;
  final Biometrics biometrics;
  final Widget child;
  final DateTime Function() now;

  static LockLayerState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<LockLayerState>();

  @override
  State<LockLayer> createState() => LockLayerState();
}

class LockLayerState extends State<LockLayer> {
  /// Déconnecte [uid], après la question d'usage sur les saisies non envoyées,
  /// puis retire son code. Fourni par la page d'accueil, qui sait déconnecter.
  Future<void> Function(BuildContext context, String uid)? onForgotten;

  /// La personne connectée ne l'est plus, quelle qu'en soit la cause : retire
  /// les pages ouvertes, avant que le verrou ou le logo ne se lève.
  VoidCallback? onUserGone;

  /// Un mot de passe est donné à cet instant : la connexion qui suit ne
  /// redemande pas le code. Sinon un code oublié que l'appareil refuse
  /// d'effacer enfermerait la personne pour de bon.
  bool enteringPassword = false;

  StreamSubscription<AuthUser?>? _sub;
  bool _ready = false, _justSignedIn = false;
  String? _uid;

  @override
  void initState() {
    super.initState();
    _sub = widget.auth.authStateChanges().listen(
      _onUser,
      onError: (Object _) => _onUser(null),
    );
  }

  void _onUser(AuthUser? user) {
    if (!mounted) return;
    if (_uid != null && user?.uid != _uid) onUserGone?.call();
    setState(() {
      _ready = true;
      if (user?.uid == _uid) return;
      _uid = user?.uid;
      _justSignedIn = user != null && enteringPassword;
    });
    if (user != null) enteringPassword = false;
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LockGate(
    uid: _uid,
    ready: _ready,
    justSignedIn: _justSignedIn,
    lock: widget.lock,
    biometrics: widget.biometrics,
    now: widget.now,
    onForgotten: (context) async {
      if (_uid case final uid?) await onForgotten!(context, uid);
    },
    child: widget.child,
  );
}

/// Ferme l'application par un code : à l'ouverture, et après [relockAfter] hors
/// de l'application. [child] reste monté dessous, caché et inaccessible : une
/// saisie en cours n'est pas perdue.
class LockGate extends StatefulWidget {
  const LockGate({
    required this.uid,
    required this.lock,
    required this.biometrics,
    required this.onForgotten,
    required this.child,
    required this.now,
    this.relockAfter = const Duration(minutes: 1),
    this.ready = true,
    this.justSignedIn = false,
    this.isWeb = kIsWeb,
    super.key,
  });

  /// `null` : personne de connecté, jamais de verrou.
  final String? uid;
  final AppLock lock;
  final Biometrics biometrics;

  /// La personne a confirmé « Code oublié ». Le contexte est celui du verrou :
  /// une question s'y pose au-dessus de lui. Lève [LockException] en cas
  /// d'échec, à montrer tel quel.
  final Future<void> Function(BuildContext context) onForgotten;
  final Widget child;
  final DateTime Function() now;
  final Duration relockAfter;

  /// Faux tant qu'on ne sait pas si quelqu'un est connecté.
  final bool ready;

  /// [uid] vient de donner son mot de passe : le code attend la prochaine
  /// absence.
  final bool justSignedIn;

  /// Dans un navigateur, « inactive » veut seulement dire : sans le focus.
  final bool isWeb;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  final _lockNavigator = GlobalKey<NavigatorState>();
  _BackGuardState? _back;

  /// Un code est en place, à ce qu'on en sait.
  bool _enabled = false;
  bool _checking = false, _locked = false;

  /// Depuis quand l'application n'est plus devant ; `null` si elle l'est.
  DateTime? _awaySince;

  /// Android ne montre pas l'application parmi les applications ouvertes.
  bool _previewHidden = false;

  /// Rend caduques les lectures commencées avant.
  int _run = 0;

  /// Dernier état annoncé par les pages : ont-elles quelque chose à fermer ?
  bool _pagesHandleBack = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && _isAway(state)) {
      _awaySince = widget.now();
    }
    widget.lock.addListener(_refresh);
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _back = context.findAncestorStateOfType<_BackGuardState>()
      ?..onBack = _onBack;
  }

  @override
  void didUpdateWidget(LockGate old) {
    super.didUpdateWidget(old);
    if (old.lock != widget.lock) {
      old.lock.removeListener(_refresh);
      widget.lock.addListener(_refresh);
    }
    if (old.uid != widget.uid || old.lock != widget.lock) _start();
  }

  @override
  void dispose() {
    _run++;
    _back?.onBack = null;
    widget.lock.removeListener(_refresh);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Une autre personne, ou plus personne.
  void _start() {
    _run++;
    _enabled = _checking = false;
    if (_locked) {
      _locked = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _tellSystem());
    }
    if (widget.uid == null) {
      unawaited(_syncPreview());
      return;
    }
    if (widget.justSignedIn) {
      _refresh();
    } else {
      _check();
    }
  }

  /// Verrouille s'il y a un code. Le logo cache tout jusqu'à la réponse.
  void _check() {
    _checking = true;
    unawaited(
      _read((enabled) {
        _checking = false;
        _locked = enabled;
      }),
    );
  }

  /// Le code vient d'être posé ou retiré : ni verrou ni ouverture à l'instant.
  void _refresh() {
    if (_checking || widget.uid == null) return;
    unawaited(_read((_) {}));
  }

  Future<void> _read(void Function(bool enabled) then) async {
    final run = ++_run;
    final enabled = await widget.lock.isEnabled(widget.uid!);
    if (!mounted || run != _run) return;
    setState(() {
      _enabled = enabled;
      then(enabled);
    });
    _tellSystem();
    unawaited(_syncPreview());
  }

  /// Aperçu caché tant qu'un code est en place, et seulement alors. Un refus
  /// d'Android est retenté à la lecture suivante.
  Future<void> _syncPreview() async {
    final hide = _enabled;
    if (hide == _previewHidden) return;
    _previewHidden = hide;
    if (!await hideAppPreview(hide) && _previewHidden == hide) {
      _previewHidden = !hide;
    }
  }

  /// Sur un téléphone, « inactive » précède l'aperçu des applications ouvertes.
  /// Sur un ordinateur ou dans un navigateur, une autre fenêtre a seulement
  /// pris le focus : la page reste sous les yeux de la personne.
  bool _isAway(AppLifecycleState state) => switch (state) {
    AppLifecycleState.resumed => false,
    AppLifecycleState.inactive =>
      !widget.isWeb &&
          switch (defaultTargetPlatform) {
            TargetPlatform.android || TargetPlatform.iOS => true,
            _ => false,
          },
    _ => true,
  };

  void _open() {
    if (!_locked) return;
    setState(() {
      _locked = false;
      // La fenêtre d'empreinte a pu rester longtemps devant l'application.
      if (_awaySince != null) _awaySince = widget.now();
    });
    _tellSystem();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isAway(state)) {
      if (_awaySince == null) {
        setState(() => _awaySince = widget.now());
        // Une application cachée ne dessine plus d'elle-même : sans cela, la
        // dernière image, au retour, serait encore celle de la page.
        WidgetsBinding.instance.scheduleForcedFrame();
      }
      return;
    }
    final since = _awaySince;
    if (since == null) return;
    final away = widget.now().difference(since);
    setState(() {
      _awaySince = null;
      if (_enabled &&
          !_locked &&
          !_checking &&
          // Horloge reculée : la durée est inconnue.
          (away.isNegative || away >= widget.relockAfter)) {
        _check();
      }
    });
  }

  bool get _covered =>
      !widget.ready || _checking || (_enabled && _awaySince != null);

  bool _onBack() {
    if (_locked) {
      // Ferme une question du verrou ; lui reste.
      unawaited(_lockNavigator.currentState?.maybePop());
      return true;
    }
    return _covered;
  }

  /// Android ne donne Retour à l'application que si elle le demande : sinon il
  /// la ferme, et la saisie cachée serait perdue.
  void _tellSystem() {
    if (!mounted) return;
    NavigationNotification(canHandlePop: _locked || _pagesHandleBack)
        .dispatch(context);
  }

  @override
  Widget build(BuildContext context) {
    final hidden = _locked || _covered;
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<NavigationNotification>(
          onNotification: (n) {
            _pagesHandleBack = n.canHandlePop;
            return _locked;
          },
          child: ExcludeFocus(
            excluding: hidden,
            child: ExcludeSemantics(
              excluding: hidden,
              child: Offstage(offstage: hidden, child: widget.child),
            ),
          ),
        ),
        if (_locked)
          // Son propre Navigator : ses questions se posent au-dessus de lui, et
          // une page qui se ferme dessous ne peut pas le fermer.
          NotificationListener<NavigationNotification>(
            onNotification: (_) => true,
            child: HeroControllerScope.none(
              child: Navigator(
                key: _lockNavigator,
                onGenerateRoute: (_) => PageRouteBuilder<void>(
                  pageBuilder: (_, _, _) => LockScreen(
                    uid: widget.uid!,
                    lock: widget.lock,
                    biometrics: widget.biometrics,
                    onOpened: _open,
                    onForgotten: (context) => widget.onForgotten(context),
                  ),
                ),
              ),
            ),
          )
        else if (_covered)
          const Material(
            key: Key('lock-cover'),
            child: Center(child: BrandLogo(size: 96)),
          ),
      ],
    );
  }
}

/// Demande le code, ou l'empreinte. Sans `Scaffold` : il montrerait les
/// messages des pages cachées, montants compris.
class LockScreen extends StatefulWidget {
  const LockScreen({
    required this.uid,
    required this.lock,
    required this.biometrics,
    required this.onOpened,
    required this.onForgotten,
    super.key,
  });

  final String uid;
  final AppLock lock;
  final Biometrics biometrics;
  final VoidCallback onOpened;
  final Future<void> Function(BuildContext context) onForgotten;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with WidgetsBindingObserver {
  final _pin = TextEditingController();
  final _focus = FocusNode();
  Timer? _tick;
  Duration _wait = Duration.zero;
  String? _error;
  bool _unreadable = false, _busy = false, _leaving = false;

  /// Empreinte voulue et possible.
  bool _biometrics = false;

  /// Elle s'ouvre d'elle-même une fois, dès que l'application est devant.
  bool _offer = false, _asking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final unreadable = await widget.lock.isUnreadable(widget.uid);
    if (!mounted) return;
    setState(() => _unreadable = unreadable);
    if (unreadable) return;
    await _refreshWait();
    final wanted =
        await widget.lock.biometricsWanted(widget.uid) &&
        await widget.biometrics.available();
    if (!mounted || !wanted) return;
    setState(() => _biometrics = true);
    _offer = _wait == Duration.zero;
    _offerBiometrics();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _offerBiometrics();

  void _offerBiometrics() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!_offer || (state != null && state != AppLifecycleState.resumed)) {
      return;
    }
    _offer = false;
    unawaited(_askBiometrics());
  }

  Future<void> _askBiometrics() async {
    if (_asking) return;
    setState(() => _asking = true);
    final known = await widget.biometrics.ask();
    if (!mounted) return;
    setState(() => _asking = false);
    if (!known) return;
    // L'empreinte ne lève pas une attente, même née entre-temps.
    await _refreshWait();
    if (mounted && _wait == Duration.zero) widget.onOpened();
  }

  /// Relit l'attente due, chaque seconde tant qu'il en reste.
  Future<void> _refreshWait() async {
    _tick?.cancel();
    final before = _wait;
    final left = await widget.lock.waitLeft(widget.uid);
    if (!mounted) return;
    setState(() {
      _wait = left;
      if (left > Duration.zero) {
        _error = "Trop d'erreurs.";
      } else if (before > Duration.zero) {
        _error = null;
      }
    });
    _tick?.cancel();
    if (left > Duration.zero) {
      _tick = Timer(
        const Duration(seconds: 1),
        () => unawaited(_refreshWait()),
      );
    } else if (before > Duration.zero) {
      _focusField();
    }
  }

  /// Le champ vient peut-être d'être réactivé : après l'image suivante.
  void _focusField() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _focus.requestFocus();
  });

  Future<void> _submit() async {
    if (_busy || _leaving || _wait > Duration.zero) return;
    final pin = _pin.text;
    // Un code incomplet n'est pas un essai.
    final shape = pinShapeProblem(pin);
    setState(() {
      _error = shape;
      _busy = shape == null;
    });
    if (shape != null) {
      _focusField();
      return;
    }
    // Dans un navigateur, le calcul arrête l'écran : l'indicateur d'abord.
    await WidgetsBinding.instance.endOfFrame;
    UnlockResult? result;
    try {
      result = await widget.lock.tryPin(widget.uid, pin);
    } catch (_) {
      // Dit plus bas.
    }
    if (!mounted) return;
    if (result is Unlocked) {
      widget.onOpened();
      return;
    }
    setState(() {
      _busy = false;
      _pin.clear();
      _unreadable = result is WrongPin && result.left == 0;
      _error = result == null
          ? "Le code n'a pas pu être vérifié. Réessayez."
          : unlockProblem(result);
    });
    if (result is MustWait) {
      await _refreshWait();
    } else {
      _focusField();
    }
  }

  Future<void> _forgotten() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (_) => const _ForgottenDialog(),
    );
    if (sure != true || !mounted) return;
    setState(() => _leaving = true);
    String? failure;
    try {
      await widget.onForgotten(context);
    } on LockException catch (e) {
      failure = e.message;
    } catch (_) {
      failure = "La déconnexion n'a pas abouti. Réessayez.";
    }
    if (!mounted) return;
    setState(() {
      _leaving = false;
      _error = failure ?? _error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waiting = _wait > Duration.zero;
    final error = _unreadable
        ? 'Le code enregistré sur cet appareil est illisible. Choisissez '
              '« Code oublié ».'
        : _error;
    return Material(
      key: const Key('lock-screen'),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              24 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: BrandLogo(size: 72)),
                  const SizedBox(height: 16),
                  Semantics(
                    header: true,
                    child: Text(
                      'Livre de Caisse est verrouillé',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (!_unreadable) ...[
                    TextField(
                      key: const Key('lock-pin'),
                      controller: _pin,
                      focusNode: _focus,
                      autofocus: true,
                      enabled: !waiting,
                      readOnly: _busy || _leaving,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(pinLength),
                      ],
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'Code à $pinLength chiffres',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => unawaited(_submit()),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(
                          error,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ),
                  // Hors de l'annonce : un lecteur d'écran la relirait chaque
                  // seconde.
                  if (waiting)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text('Réessayez dans ${waitText(_wait)}'),
                    ),
                  if (!_unreadable)
                    FilledButton(
                      key: const Key('lock-open'),
                      style: _minButton,
                      onPressed: _busy || _leaving || waiting
                          ? null
                          : () => unawaited(_submit()),
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 3,
                                semanticsLabel: 'Vérification en cours',
                              ),
                            )
                          : const Text('Ouvrir'),
                    ),
                  if (_biometrics && !waiting && !_unreadable) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const Key('lock-biometrics'),
                      style: _minButton,
                      onPressed: _busy || _leaving || _asking
                          ? null
                          : () => unawaited(_askBiometrics()),
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Ouvrir par empreinte'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextButton(
                    key: const Key('lock-forgotten'),
                    style: _minButton,
                    onPressed: _busy || _leaving
                        ? null
                        : () => unawaited(_forgotten()),
                    child: Text(
                      _leaving ? 'Déconnexion en cours…' : 'Code oublié',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ForgottenDialog extends StatelessWidget {
  const _ForgottenDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Code oublié ?'),
    content: const Text(
      'Vous serez déconnecté et le code sera retiré de cet appareil. Un '
      'formulaire en cours de saisie sera perdu. Pour '
      'revenir, il faudra votre adresse e-mail, votre mot de passe et une '
      'connexion internet.',
    ),
    actions: [
      TextButton(
        key: const Key('forgotten-no'),
        style: _minButton,
        onPressed: () => answerDialog(context),
        child: const Text('Annuler'),
      ),
      FilledButton(
        key: const Key('forgotten-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: const Text('Me déconnecter'),
      ),
    ],
  );
}
