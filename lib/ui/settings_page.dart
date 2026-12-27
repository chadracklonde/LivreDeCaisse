import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_lock.dart';
import '../data/biometrics.dart';
import '../domain/pin_code.dart';
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Réglages de cet appareil, pour la personne connectée.
class SettingsPage extends StatelessWidget {
  const SettingsPage({required this.sections, super.key});

  final List<Widget> sections;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Réglages')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: sections.length,
            separatorBuilder: (_, _) => const Divider(height: 32),
            itemBuilder: (_, i) => sections[i],
          ),
        ),
      ),
    ),
  );
}

/// « Code de l'application » : choisir, changer, retirer, et l'empreinte.
class LockSection extends StatefulWidget {
  const LockSection({
    required this.uid,
    required this.lock,
    required this.biometrics,
    super.key,
  });

  final String uid;
  final AppLock lock;
  final Biometrics biometrics;

  @override
  State<LockSection> createState() => _LockSectionState();
}

class _LockSectionState extends State<LockSection> {
  /// `null` tant que rien n'est lu.
  LockStatus? _state;

  /// Empreinte : possible sur cet appareil, voulue, et réglage en cours.
  bool _canBiometrics = false, _biometrics = false, _switching = false;
  String? _biometricsProblem;

  @override
  void initState() {
    super.initState();
    widget.lock.addListener(_reload);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(LockSection old) {
    super.didUpdateWidget(old);
    if (old.lock == widget.lock && old.uid == widget.uid) return;
    old.lock.removeListener(_reload);
    widget.lock.addListener(_reload);
    _state = null;
    _biometricsProblem = null;
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.lock.removeListener(_reload);
    super.dispose();
  }

  void _reload() => unawaited(_load());

  Future<void> _load() async {
    final lock = widget.lock, uid = widget.uid;
    final next = await lock.status(uid);
    final wanted = await lock.biometricsWanted(uid);
    bool stale() => !mounted || lock != widget.lock || uid != widget.uid;
    if (stale()) return;
    setState(() {
      _state = next;
      _biometrics = wanted;
    });
    // À part : le code ne dépend pas d'un lecteur qui tarde à répondre.
    final can = await widget.biometrics.available();
    if (!stale()) setState(() => _canBiometrics = can);
  }

  /// Un essai réussi d'abord : le réglage ne promet que ce qui marche.
  Future<void> _setBiometrics(bool on) async {
    if (_switching) return;
    setState(() {
      _switching = true;
      _biometricsProblem = null;
    });
    String? problem;
    if (on && !await widget.biometrics.ask()) {
      problem = "L'empreinte n'a pas été reconnue. Rien n'est changé.";
    } else {
      try {
        await widget.lock.setBiometrics(widget.uid, on);
      } on LockException catch (e) {
        problem = e.message;
      }
    }
    if (!mounted) return;
    setState(() {
      _switching = false;
      _biometricsProblem = problem;
    });
  }

  Future<void> _ask({
    required String title,
    required String confirm,
    required String done,
    required bool current,
    required bool next,
    required Future<void> Function(String current, String next) save,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PinDialog(
        title: title,
        confirm: confirm,
        current: current,
        next: next,
        save: save,
      ),
    );
    if (saved ?? false) {
      messenger.showSnackBar(SnackBar(content: Text(done)));
    }
  }

  Future<void> _enable() => _ask(
    title: 'Choisir un code',
    confirm: 'Activer',
    done: 'Code activé.',
    current: false,
    next: true,
    save: (_, next) => widget.lock.enable(widget.uid, next),
  );

  Future<void> _change() => _ask(
    title: 'Changer le code',
    confirm: 'Changer',
    done: 'Code changé.',
    current: true,
    next: true,
    save: (current, next) => widget.lock.change(widget.uid, current, next),
  );

  Future<void> _remove() => _ask(
    title: 'Retirer le code',
    confirm: 'Retirer',
    done: 'Code retiré.',
    current: true,
    next: false,
    save: (current, _) => widget.lock.disable(widget.uid, current),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            "Code de l'application",
            style: theme.textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Ce code arrête un curieux. Il ne protège pas un appareil volé et '
          'déverrouillé par un spécialiste.',
        ),
        const SizedBox(height: 12),
        ...switch (_state) {
          null => const [
            SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
          ],
          LockStatus.off => [
            FilledButton(
              key: const Key('lock-enable'),
              style: _minButton,
              onPressed: _enable,
              child: const Text('Choisir un code'),
            ),
          ],
          LockStatus.on => [
            const Text('Code actif sur cet appareil.'),
            const Text(
              "Demandé à l'ouverture, et après 1 minute hors de l'application.",
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const Key('lock-change'),
                  style: _minButton,
                  onPressed: _change,
                  child: const Text('Changer le code'),
                ),
                OutlinedButton(
                  key: const Key('lock-remove'),
                  style: _minButton,
                  onPressed: _remove,
                  child: const Text('Retirer le code'),
                ),
              ],
            ),
            if (_canBiometrics) ...[
              const SizedBox(height: 12),
              SwitchListTile(
                key: const Key('lock-biometrics-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Ouvrir aussi par empreinte'),
                subtitle: const Text(
                  'Toute empreinte enregistrée sur cet appareil ouvrira '
                  "l'application, même celle d'une autre personne.",
                ),
                value: _biometrics,
                onChanged: _switching
                    ? null
                    : (on) => unawaited(_setBiometrics(on)),
              ),
              if (_biometricsProblem case final problem?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    problem,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ],
          LockStatus.unavailable => [
            Text(
              "Le code n'a pas pu être vérifié sur cet appareil : sa mémoire "
              "est inaccessible. L'application s'ouvre sans le demander, même "
              "s'il y en a un.",
              style: TextStyle(color: theme.colorScheme.error),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('lock-retry'),
              style: _minButton,
              onPressed: _reload,
              child: const Text('Réessayer'),
            ),
          ],
          LockStatus.unreadable => [
            Text(
              'Le code enregistré sur cet appareil est illisible. Il se retire '
              "par « Code oublié », sur l'écran de verrouillage.",
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
        },
      ],
    );
  }
}

/// Demande le code actuel, un nouveau code saisi deux fois, ou les deux, et
/// reste ouverte tant que l'appareil ne l'a pas enregistré. Rend `true` ensuite.
class _PinDialog extends StatefulWidget {
  const _PinDialog({
    required this.title,
    required this.confirm,
    required this.current,
    required this.next,
    required this.save,
  });

  final String title, confirm;

  /// Champs demandés.
  final bool current, next;

  /// Lève [LockException] en cas de refus.
  final Future<void> Function(String current, String next) save;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _repeat = TextEditingController();
  String? _currentError, _nextError, _repeatError, _failure;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _failure = null;
      // Un code incomplet n'est pas un essai.
      _currentError = widget.current ? pinShapeProblem(_current.text) : null;
      _nextError = widget.next ? pinProblem(_next.text) : null;
      _repeatError =
          widget.next && _nextError == null && _repeat.text != _next.text
          ? 'Les deux codes sont différents.'
          : null;
      _busy =
          _currentError == null && _nextError == null && _repeatError == null;
    });
    if (!_busy) return;
    // Dans un navigateur, le calcul arrête l'écran : l'indicateur d'abord.
    await WidgetsBinding.instance.endOfFrame;
    String? failure;
    try {
      await widget.save(_current.text, _next.text);
    } on LockException catch (e) {
      failure = e.message;
    } catch (_) {
      failure = "Le code n'a pas pu être vérifié. Réessayez.";
    }
    if (!mounted) return;
    if (failure == null) {
      answerDialog(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _failure = failure;
      _current.clear();
    });
  }

  Widget _field(
    String key,
    String label,
    TextEditingController controller,
    String? error, {
    required bool first,
    required bool last,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: Key(key),
      controller: controller,
      autofocus: first,
      readOnly: _busy,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(pinLength),
      ],
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      decoration: InputDecoration(
        labelText: label,
        errorText: error,
        errorMaxLines: 5,
        border: const OutlineInputBorder(),
      ),
      onSubmitted: last ? (_) => unawaited(_submit()) : null,
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      key: const Key('pin-dialog'),
      scrollable: true,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.next)
            const Text(
              '$pinLength chiffres, pour cet appareil seulement. Code oublié : '
              'il faudra vous déconnecter, puis vous reconnecter avec votre '
              'mot de passe.',
            ),
          if (widget.current)
            _field(
              'pin-current',
              'Code actuel',
              _current,
              _currentError,
              first: true,
              last: !widget.next,
            ),
          if (widget.next) ...[
            _field(
              'pin-new',
              'Nouveau code',
              _next,
              _nextError,
              first: !widget.current,
              last: false,
            ),
            _field(
              'pin-repeat',
              'Le même code',
              _repeat,
              _repeatError,
              first: false,
              last: true,
            ),
          ],
          if (_failure case final failure?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  failure,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('pin-cancel'),
          style: _minButton,
          onPressed: _busy ? null : () => answerDialog(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('pin-ok'),
          style: _minButton,
          onPressed: _busy ? null : () => unawaited(_submit()),
          child: _busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    semanticsLabel: 'Enregistrement en cours',
                  ),
                )
              : Text(widget.confirm),
        ),
      ],
    ),
  );
}
