import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_lock.dart';
import '../data/biometrics.dart';
import '../data/device_reminders.dart';
import '../domain/app_version.dart';
import '../domain/pin_code.dart';
import 'privacy_page.dart';
import 'rate_sheet.dart' show formatRateDate;
import 'text_dialog.dart' show answerDialog;

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

/// Réglages de cet appareil, pour la personne connectée.
class SettingsPage extends StatelessWidget {
  const SettingsPage({required this.sections, this.last, super.key});

  /// Suivies de « Confidentialité », pour tous.
  final List<Widget> sections;

  /// Après « Confidentialité », avant le numéro de version.
  final Widget? last;

  @override
  Widget build(BuildContext context) {
    final parts = [
      ...sections,
      const PrivacySection(),
      ?last,
      const Text('Livre de Caisse, version $appVersion ($appBuild)'),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Réglages')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: parts.length,
              separatorBuilder: (_, _) => const Divider(height: 32),
              itemBuilder: (_, i) => parts[i],
            ),
          ),
        ),
      ),
    );
  }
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

/// « Rappels » : les activer, et dire ce qu'ils valent en ce moment.
class ReminderSection extends StatefulWidget {
  const ReminderSection({
    required this.uid,
    required this.reminders,
    required this.compute,
    this.isWeb = kIsWeb,
    super.key,
  });

  final String uid;
  final DeviceReminders reminders;

  /// Recalcule tout de suite, avec les droits du moment.
  final Future<void> Function() compute;
  final bool isWeb;

  @override
  State<ReminderSection> createState() => _ReminderSectionState();
}

class _ReminderSectionState extends State<ReminderSection> {
  /// `null` tant que rien n'est lu.
  ReminderStatus? _status;

  /// La personne ou l'appareil vient de refuser l'autorisation. Avant toute
  /// demande, Android la dit déjà refusée : ce n'est pas à annoncer.
  bool _refused = false;
  bool _busy = false;
  String? _problem;
  int _reads = 0;

  /// La personne revient peut-être des réglages de l'appareil.
  late final _lifecycle = AppLifecycleListener(onResume: _reload);

  @override
  void initState() {
    super.initState();
    _lifecycle;
    widget.reminders.addListener(_reload);
    _reload();
  }

  @override
  void didUpdateWidget(ReminderSection old) {
    super.didUpdateWidget(old);
    if (old.reminders == widget.reminders && old.uid == widget.uid) return;
    old.reminders.removeListener(_reload);
    widget.reminders.addListener(_reload);
    _status = null;
    _refused = false;
    _problem = null;
    _reload();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.reminders.removeListener(_reload);
    super.dispose();
  }

  void _reload() => unawaited(_load());

  Future<void> _load() async {
    final read = ++_reads;
    final next = await widget.reminders.status(widget.uid);
    if (!mounted || read != _reads) return;
    setState(() {
      _status = next;
      if (next.access == ReminderAccess.granted) _refused = false;
    });
  }

  Future<void> _change(Future<void> Function() change) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    String? problem;
    try {
      await change();
    } on RemindersException catch (e) {
      problem = e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = problem;
    });
    _reload();
  }

  Future<void> _turnOn() => _change(() async {
    final access = await widget.reminders.turnOn(widget.uid);
    if (!mounted) return;
    setState(() => _refused = access == ReminderAccess.denied);
    // Sans l'attendre : la lecture peut durer, et se dit d'elle-même.
    if (access == ReminderAccess.granted) unawaited(widget.compute());
  });

  Future<void> _turnOff() =>
      _change(() => widget.reminders.turnOff(widget.uid));

  Widget _error(String text) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  static const _denied =
      'Les notifications sont coupées pour cette application dans les '
      "réglages de l'appareil.";

  Widget _onButton(String label) => FilledButton(
    key: const Key('reminders-on'),
    style: _minButton,
    onPressed: _busy ? null : () => unawaited(_turnOn()),
    child: Text(label),
  );

  /// Ce que valent les rappels activés et permis.
  Widget _account(ReminderStatus s) {
    if (s.computing) {
      return const Row(
        children: [
          SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          SizedBox(width: 12),
          Expanded(child: Text('Calcul des rappels en cours…')),
        ],
      );
    }
    final computed = s.computedAt, failed = s.failedAt;
    if (failed == null) {
      return Text(
        computed == null
            ? "Les rappels n'ont pas encore été calculés. Aucun n'est "
                  'programmé sur cet appareil.'
            : 'Rappels activés. Calculés le ${formatRateDate(computed)}.',
      );
    }
    final when = formatRateDate(failed);
    const why =
        'Il faut une connexion, et que toutes les données soient lisibles.';
    return _error(
      computed == null
          ? "Les rappels n'ont pas pu être calculés le $when. $why Aucun n'est "
                'programmé sur cet appareil.'
          : "Les rappels n'ont pas pu être recalculés le $when. $why Ceux de "
                'cet appareil datent du ${formatRateDate(computed)}.',
    );
  }

  List<Widget> _controls(ReminderStatus s) {
    if (widget.isWeb) {
      return const [
        Text(
          'Les rappels ne sont pas possibles dans un navigateur. Installez '
          "l'application Android.",
        ),
      ];
    }
    if (s.access == ReminderAccess.unsupported) {
      return const [
        Text(
          'Les rappels ne sont pas possibles sur cet appareil. Installez '
          "l'application Android.",
        ),
      ];
    }
    final denied = s.access == ReminderAccess.denied;
    if (!s.on) {
      return [
        if (_refused) ...[_error(_denied), const SizedBox(height: 12)],
        _onButton('Activer les rappels'),
      ];
    }
    return [
      denied ? _error(_denied) : _account(s),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (denied)
            _onButton("Redemander l'autorisation")
          else if (!s.computing && (s.failedAt != null || s.computedAt == null))
            FilledButton(
              key: const Key('reminders-retry'),
              style: _minButton,
              onPressed: _busy ? null : () => unawaited(widget.compute()),
              child: const Text('Réessayer'),
            ),
          OutlinedButton(
            key: const Key('reminders-off'),
            style: _minButton,
            onPressed: _busy ? null : () => unawaited(_turnOff()),
            child: const Text('Désactiver les rappels'),
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Rappels',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          "Une notification vers 8 h, l'heure peut glisser, pour les échéances "
          'des 30 prochains jours et les soldes bas. Elle ne donne ni montant '
          'ni nom.',
        ),
        const SizedBox(height: 12),
        if (status == null)
          const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 3),
          )
        else
          ..._controls(status),
        if (_problem case final problem?) ...[
          const SizedBox(height: 12),
          _error(problem),
        ],
        const SizedBox(height: 12),
        const Text(
          "Les rappels datent de la dernière ouverture de l'application avec "
          'une connexion.',
        ),
        const SizedBox(height: 8),
        const Text(
          "Une facture payée depuis un autre appareil peut donc encore être "
          'rappelée. Seules les factures parmi les 150 documents les plus '
          'récents sont rappelées : une facture impayée plus ancienne ne '
          "l'est pas.",
        ),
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
