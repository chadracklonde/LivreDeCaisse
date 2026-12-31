import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:material_ui/material_ui.dart';

import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../data/public_profile_repository.dart';
import '../domain/member.dart';
import '../domain/organization.dart';
import '../domain/permission.dart';
import '../domain/transparent_image.dart';
import 'public_profile_page.dart';
import 'text_dialog.dart';

const _msgTooLarge = 'Image trop lourde (250 Ko maximum).';
const _msgSaved = 'Profil enregistré.';
const _msgOrgUnavailable = 'Profil indisponible pour le moment.';
const _msgImagesUnavailable = 'Les images ne sont pas disponibles.';
const _msgGeneric = 'Une erreur est survenue. Réessayez.';

const _msgNotCleared =
    'Cette image a déjà un fond transparent, ou n\'a pas pu être traitée.';
const _msgImageChanged = 'Cette image a changé entre-temps. Recommencez.';

/// Choisit une image ; renvoie null si l'utilisateur annule.
typedef PickImage = Future<Uint8List?> Function();

/// Sélection d'image par le sélecteur de fichiers du système.
Future<Uint8List?> pickImageFromDevice() async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: const ['png', 'jpg', 'jpeg'],
  );
  return file?.readAsBytes();
}

/// Rend transparent le fond blanc d'une image ; `null` si rien n'a pu être fait.
typedef RemoveWhite = Future<Uint8List?> Function(Uint8List bytes);

/// [removeWhiteBackground] hors du fil de l'interface (sauf sur le web, qui
/// n'a pas d'isolat).
Future<Uint8List?> removeWhiteInBackground(Uint8List bytes) =>
    compute(removeWhiteBackground, bytes);

/// Profil de la radio. Lecture seule sauf pour qui a le droit de le modifier.
class OrganizationPage extends StatefulWidget {
  const OrganizationPage({
    required this.me,
    required this.repo,
    required this.publicProfiles,
    required this.workspaceId,
    this.pickImage,
    this.removeWhite,
    super.key,
  });

  final Member me;
  final OrganizationRepository repo;
  final PublicProfileRepository publicProfiles;
  final String workspaceId;
  final PickImage? pickImage;
  final RemoveWhite? removeWhite;

  @override
  State<OrganizationPage> createState() => _OrganizationPageState();
}

const _minButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 48)),
);

class _OrganizationPageState extends State<OrganizationPage> {
  static const _textFields = <(String, String)>[
    ('legalName', 'Nom officiel'),
    ('slogan', 'Slogan'),
    ('country', 'Pays'),
    ('province', 'Province'),
    ('city', 'Ville'),
    ('address', 'Adresse'),
    ('postalBox', 'Boîte postale'),
    ('frequency', 'Fréquence'),
    ('website', 'Site web'),
    ('rccm', 'RCCM'),
    ('taxId', 'Numéro d\'impôt'),
    ('idNat', 'Identification nationale'),
    ('footerNote', 'Mention de bas de page'),
  ];

  final _ctrl = {for (final f in _textFields) f.$1: TextEditingController()};
  final _phones = <TextEditingController>[];
  final _emails = <TextEditingController>[];
  final _signNames = <TextEditingController>[];
  final _signTitles = <TextEditingController>[];

  Uint8List? _logo, _stamp;
  final _signatures = <Uint8List?>[];

  StreamSubscription<Loaded<Organization?>>? _orgSub;
  StreamSubscription<Branding>? _brandSub;
  bool _orgLoaded = false, _brandLoaded = false;
  bool _orgError = false, _brandError = false;
  bool _dirty = false;
  Uint8List? _origLogo, _origStamp;
  List<Uint8List?> _origSigs = const [];
  bool _busy = false;
  String? _error, _info;

  /// Image dont le fond est en cours de traitement.
  Uint8List? _clearing;

  /// Message sous une image ; il disparaît avec elle.
  (Uint8List, String)? _note;

  bool get _editable =>
      widget.me.can(Permission.editOrganization, DateTime.now());

  // Rien ne se saisit avant le profil : un formulaire encore vide ou par
  // défaut remplacerait le vrai à l'enregistrement.
  bool get _fieldsOn => _editable && !_orgError && _orgLoaded;
  bool get _modelOn => _fieldsOn && !_busy;
  bool get _imagesOn => _editable && _brandLoaded && !_brandError;

  /// Emplacements réellement modifiés depuis le dernier état chargé.
  Map<String, Uint8List?> _changes() {
    bool same(Uint8List? a, Uint8List? b) =>
        a == null || b == null ? a == b : listEquals(a, b);
    final out = <String, Uint8List?>{};
    if (!same(_logo, _origLogo)) out['logo'] = _logo;
    if (!same(_stamp, _origStamp)) out['stamp'] = _stamp;
    for (var i = 0; i < maxSignatories; i++) {
      final cur = i < _signatures.length ? _signatures[i] : null;
      final old = i < _origSigs.length ? _origSigs[i] : null;
      if (!same(cur, old)) out['signature$i'] = cur;
    }
    return out;
  }

  PickImage get _pick => widget.pickImage ?? pickImageFromDevice;

  @override
  void initState() {
    super.initState();
    _orgSub = widget.repo
        .watchLoaded(widget.workspaceId)
        .listen(_onOrg, onError: (_) => _onOrgError());
    _brandSub = widget.repo
        .watchBranding(
          widget.workspaceId,
          // L'écran de saisie doit lire le cachet et les signatures pour que le
          // Directeur les gère, sur le web aussi. Sur un PDF, ils suivent les
          // cases de l'écran (voir `SealChoice`).
          includeSeals: true,
        )
        .listen(_onBrand, onError: (_) => _onBrandError());
  }

  @override
  void dispose() {
    _orgSub?.cancel();
    _brandSub?.cancel();
    for (final c in [
      ..._ctrl.values,
      ..._phones,
      ..._emails,
      ..._signNames,
      ..._signTitles,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _resetList(List<TextEditingController> list, List<String> values) {
    for (final c in list) {
      c.dispose();
    }
    list
      ..clear()
      ..addAll(values.map((v) => TextEditingController(text: v)));
  }

  void _onOrg(Loaded<Organization?> read) {
    // Un profil absent du cache veut dire « pas encore reçu » : seul le
    // serveur peut dire qu'il n'existe pas.
    if (read.value == null && read.fromCache) return;
    // La saisie en cours n'est jamais écrasée ; sinon le formulaire suit.
    if (_dirty) return;
    final o = read.value ?? Organization.initial();
    setState(() {
      _orgLoaded = true;
      _orgError = false;
      final m = o.toMap();
      for (final f in _textFields) {
        _ctrl[f.$1]!.text = m[f.$1] as String;
      }
      _resetList(_phones, o.phones);
      _resetList(_emails, o.emails);
      _resetList(_signNames, [for (final s in o.signatories) s.name]);
      _resetList(_signTitles, [for (final s in o.signatories) s.title]);
    });
  }

  void _onOrgError() {
    if (mounted) setState(() => _orgError = true);
  }

  void _onBrandError() {
    if (!mounted) return;
    setState(() {
      _brandError = true;
      _logo = _stamp = null;
      _origLogo = _origStamp = null;
      _signatures.clear();
      _origSigs = const [];
    });
  }

  void _onBrand(Branding b) {
    if (_changes().isNotEmpty) return;
    setState(() {
      _brandLoaded = true;
      _brandError = false;
      _origLogo = b.logo;
      _origStamp = b.stamp;
      _origSigs = List.of(b.signatures);
      _logo = b.logo;
      _stamp = b.stamp;
      _signatures
        ..clear()
        ..addAll(b.signatures);
    });
  }

  /// Première case de signature libre, sinon une nouvelle case.
  void _addSignature(Uint8List bytes) {
    final free = _signatures.indexOf(null);
    if (free >= 0) {
      _signatures[free] = bytes;
    } else {
      _signatures.add(bytes);
    }
  }

  Future<void> _choose(void Function(Uint8List) assign) async {
    final bytes = await _pick();
    if (bytes == null || !mounted) return;
    setState(() {
      assign(bytes);
    });
  }

  /// Propose [bytes] sans son fond blanc. [current] rend l'image de la case,
  /// qui peut changer pendant le traitement ou l'aperçu.
  Future<void> _removeWhite(
    Uint8List bytes,
    Uint8List? Function() current,
    void Function(Uint8List) assign,
  ) async {
    setState(() {
      _clearing = bytes;
      _note = null;
    });
    Uint8List? cleaned;
    try {
      cleaned = await (widget.removeWhite ?? removeWhiteInBackground)(bytes);
    } catch (_) {
      // Même message que pour une image illisible.
    }
    if (!mounted) return;
    bool unchanged() => _imagesOn && listEquals(current(), bytes);
    setState(() {
      _clearing = null;
      if (cleaned == null) _note = (bytes, _msgNotCleared);
    });
    if (cleaned == null || !unchanged()) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => _TransparentDialog(before: bytes, after: cleaned!),
    );
    if (yes != true || !mounted) return;
    setState(() {
      final now = current();
      if (unchanged()) {
        assign(cleaned!);
        _error = _info = null;
      } else if (now != null) {
        _note = (now, _msgImageChanged);
      }
    });
  }

  /// Retire le signataire [i] et sa signature : elles vont par rang, sur les
  /// PDF aussi.
  void _dropSignatory(int i) {
    _signNames.removeAt(i).dispose();
    _signTitles.removeAt(i).dispose();
    if (i < _signatures.length) _signatures.removeAt(i);
    while (_signatures.isNotEmpty && _signatures.last == null) {
      _signatures.removeLast();
    }
  }

  bool _blankSignatory(int i) =>
      _signNames[i].text.trim().isEmpty && _signTitles[i].text.trim().isEmpty;

  /// Valeurs saisies, sans les cases vides.
  List<String> _filled(List<TextEditingController> list) => [
    for (final c in list)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  /// Remplit les coordonnées du pied de page, sans rien enregistrer.
  Future<void> _useFooterModel() async {
    final texts = {
      'address': footerModel.address,
      'postalBox': footerModel.postalBox,
      'website': footerModel.website,
    };
    bool otherList(List<TextEditingController> list, List<String> model) {
      final values = _filled(list);
      return values.isNotEmpty && !listEquals(values, model);
    }

    final other =
        texts.entries.any((e) {
          final value = _ctrl[e.key]!.text.trim();
          return value.isNotEmpty && value != e.value;
        }) ||
        otherList(_phones, footerModel.phones) ||
        otherList(_emails, footerModel.emails);
    if (other) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (_) => const _ReplaceDialog(),
      );
      if (yes != true || !mounted || !_modelOn) return;
    }
    setState(() {
      _dirty = true;
      _error = _info = null;
      _note = null;
      texts.forEach((key, value) => _ctrl[key]!.text = value);
      _resetList(_phones, footerModel.phones);
      _resetList(_emails, footerModel.emails);
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
      // Une case vidée avant un signataire : il remonte avec sa signature.
      // Sans les images, les rangs restent tels quels.
      if (_imagesOn) {
        for (var i = _signNames.length - 2; i >= 0; i--) {
          if (_blankSignatory(i) && !_blankSignatory(i + 1)) _dropSignatory(i);
        }
      }
    });
    try {
      final changes = _brandError ? <String, Uint8List?>{} : _changes();
      // Ce qui part : une image acceptée pendant l'envoi reste à enregistrer.
      final logo = _logo, stamp = _stamp, signatures = List.of(_signatures);
      if (changes.isNotEmpty) {
        // Refus de taille avant toute écriture : rien n'est enregistré.
        await widget.repo.saveBrandingChanges(widget.workspaceId, changes);
      }
      var count = _signNames.length;
      while (count > 0 && _blankSignatory(count - 1)) {
        count--;
      }
      final signatories = <Signatory>[
        for (var i = 0; i < count; i++)
          Signatory(
            name: _signNames[i].text.trim(),
            title: _signTitles[i].text.trim(),
          ),
      ];
      String t(String k) => _ctrl[k]!.text.trim();
      await widget.repo.save(
        widget.workspaceId,
        Organization(
          legalName: t('legalName'),
          country: t('country'),
          province: t('province'),
          city: t('city'),
          frequency: t('frequency'),
          slogan: t('slogan'),
          address: t('address'),
          postalBox: t('postalBox'),
          website: t('website'),
          rccm: t('rccm'),
          taxId: t('taxId'),
          idNat: t('idNat'),
          footerNote: t('footerNote'),
          phones: _filled(_phones),
          emails: _filled(_emails),
          signatories: signatories,
        ),
      );
      if (mounted) {
        setState(() {
          _origLogo = logo;
          _origStamp = stamp;
          _origSigs = signatures;
          _dirty = false;
          _info = _msgSaved;
        });
      }
    } on BrandingTooLarge {
      if (mounted) setState(() => _error = _msgTooLarge);
    } catch (_) {
      if (mounted) setState(() => _error = _msgGeneric);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _gap() => const SizedBox(height: 12);

  /// [help] : le champ garde les retours à la ligne, sur quatre lignes au moins.
  Widget _field(
    String label,
    TextEditingController c, {
    Key? key,
    String? help,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: key,
      controller: c,
      enabled: _fieldsOn,
      onChanged: (_) => _dirty = true,
      minLines: help == null ? null : 4,
      maxLines: help == null ? 1 : null,
      decoration: InputDecoration(
        labelText: label,
        helperText: help,
        helperMaxLines: 3,
        alignLabelWithHint: help != null,
      ),
    ),
  );

  Widget _repeating({
    required String keyPrefix,
    required String label,
    required String addLabel,
    required List<TextEditingController> list,
    TextInputType? type,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < list.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: Key('$keyPrefix-$i'),
                    controller: list[i],
                    enabled: _fieldsOn,
                    onChanged: (_) => _dirty = true,
                    keyboardType: type,
                    decoration: InputDecoration(labelText: label),
                  ),
                ),
                if (_fieldsOn)
                  IconButton(
                    key: Key('$keyPrefix-remove-$i'),
                    tooltip: 'Retirer',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => setState(() {
                      _dirty = true;
                      list.removeAt(i).dispose();
                    }),
                  ),
              ],
            ),
          ),
        if (_fieldsOn)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: Key('$keyPrefix-add'),
              icon: const Icon(Icons.add),
              label: Text(addLabel),
              onPressed: () => setState(() {
                _dirty = true;
                list.add(TextEditingController());
              }),
            ),
          ),
      ],
    );
  }

  Widget _signatories() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _signNames.length; i++)
          Row(
            children: [
              Expanded(
                child: _field(
                  'Nom du signataire',
                  _signNames[i],
                  key: Key('signatory-name-$i'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _field(
                  'Fonction',
                  _signTitles[i],
                  key: Key('signatory-title-$i'),
                ),
              ),
              if (_fieldsOn)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: IconButton(
                    key: Key('signatory-remove-$i'),
                    tooltip: 'Retirer',
                    icon: const Icon(Icons.remove_circle_outline),
                    // Avec les images seulement : la signature suit.
                    onPressed: _imagesOn
                        ? () => setState(() {
                            _dirty = true;
                            _dropSignatory(i);
                          })
                        : null,
                  ),
                ),
            ],
          ),
        if (_fieldsOn && _signNames.length < maxSignatories)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('signatory-add'),
              icon: const Icon(Icons.add),
              label: const Text('Ajouter un signataire'),
              onPressed: () => setState(() {
                _dirty = true;
                _signNames.add(TextEditingController());
                _signTitles.add(TextEditingController());
              }),
            ),
          ),
      ],
    );
  }

  Widget _imageSlot({
    required String keyName,
    required String label,
    required Uint8List? bytes,
    required VoidCallback onPick,
    required VoidCallback onRemove,
    void Function(Uint8List bytes)? onClear,
  }) {
    final slot = Padding(
      padding: const EdgeInsets.only(bottom: 12),
      // Sur un écran étroit ou en grands caractères, les boutons passent
      // dessous.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 96,
                height: 64,
                child: bytes == null
                    ? const Icon(Icons.image_outlined)
                    : Image.memory(
                        bytes,
                        key: Key('preview-$keyName'),
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => const Icon(Icons.image),
                      ),
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ],
          ),
          if (_editable)
            Wrap(
              children: [
                TextButton(
                  key: Key('pick-$keyName'),
                  onPressed: _imagesOn ? onPick : null,
                  child: Text(
                    bytes == null ? 'Choisir une image' : 'Remplacer',
                  ),
                ),
                if (bytes != null)
                  TextButton(
                    key: Key('remove-$keyName'),
                    onPressed: _imagesOn ? onRemove : null,
                    child: const Text('Retirer'),
                  ),
              ],
            ),
        ],
      ),
    );
    if (!_editable || bytes == null || onClear == null) return slot;
    final note = _note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        slot,
        TextButton.icon(
          key: Key('transparent-$keyName'),
          style: _minButton,
          icon: const Icon(Icons.auto_fix_high),
          label: Text(
            identical(_clearing, bytes)
                ? 'Traitement en cours…'
                : 'Rendre le fond transparent',
          ),
          onPressed: _imagesOn && _clearing == null
              ? () => onClear(bytes)
              : null,
        ),
        if (note != null && identical(note.$1, bytes)) Text(note.$2),
        _gap(),
      ],
    );
  }

  Widget _images() {
    void clear(void Function() f) => setState(f);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _imageSlot(
          keyName: 'logo',
          label: 'Logo',
          bytes: _logo,
          onPick: () => _choose((b) => _logo = b),
          onRemove: () => clear(() => _logo = null),
        ),
        _imageSlot(
          keyName: 'stamp',
          label: 'Cachet',
          bytes: _stamp,
          onPick: () => _choose((b) => _stamp = b),
          onRemove: () => clear(() => _stamp = null),
          onClear: (bytes) =>
              _removeWhite(bytes, () => _stamp, (b) => _stamp = b),
        ),
        for (var i = 0; i < _signatures.length; i++)
          _imageSlot(
            keyName: 'signature-$i',
            label: 'Signature ${i + 1}',
            bytes: _signatures[i],
            onPick: () => _choose((b) => _signatures[i] = b),
            // La case garde sa place : retirer la première ne fait pas
            // passer la seconde à sa position (elle s'imprime contre le
            // signataire de même rang).
            onRemove: () => clear(() {
              _signatures[i] = null;
              while (_signatures.isNotEmpty && _signatures.last == null) {
                _signatures.removeLast();
              }
            }),
            onClear: (bytes) => _removeWhite(
              bytes,
              () => i < _signatures.length ? _signatures[i] : null,
              (b) => _signatures[i] = b,
            ),
          ),
        if (_brandError) const Text(_msgImagesUnavailable),
        if (_editable && _signatures.length < maxSignatories)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('pick-signature-new'),
              icon: const Icon(Icons.add),
              label: const Text('Ajouter une signature'),
              onPressed: _imagesOn ? () => _choose(_addSignature) : null,
            ),
          ),
      ],
    );
  }

  void _openPublicProfile() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicProfilePage(
          me: widget.me,
          workspaceId: widget.workspaceId,
          repo: widget.publicProfiles,
          organizations: widget.repo,
        ),
      ),
    ),
  );

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 12),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Profil de la radio',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              _gap(),
              if (!_orgLoaded && !_orgError) ...[
                const Text('En attente du profil. Vérifiez la connexion.'),
                _gap(),
              ],
              // Directeur seul : publier un contact est un geste à part.
              if (_editable) ...[
                OutlinedButton.icon(
                  key: const Key('public-profile-open'),
                  style: const ButtonStyle(
                    minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                  ),
                  icon: const Icon(Icons.public),
                  label: const Text('Coordonnées publiques'),
                  onPressed: _openPublicProfile,
                ),
                _gap(),
              ],
              if (_editable) ...[
                OutlinedButton.icon(
                  key: const Key('footer-model'),
                  style: const ButtonStyle(
                    minimumSize: WidgetStatePropertyAll(Size(64, 48)),
                  ),
                  icon: const Icon(Icons.short_text),
                  label: const Text('Reprendre le modèle de la radio'),
                  onPressed: _modelOn ? _useFooterModel : null,
                ),
                _gap(),
              ],
              for (final f in _textFields)
                _field(
                  f.$2,
                  _ctrl[f.$1]!,
                  key: Key(f.$1),
                  help: f.$1 == 'address'
                      ? 'Siège, une ligne par ligne du pied de page'
                      : null,
                ),
              _title('Téléphones'),
              _repeating(
                keyPrefix: 'phone',
                label: 'Téléphone',
                addLabel: 'Ajouter un téléphone',
                list: _phones,
                type: TextInputType.phone,
              ),
              _title('Adresses e-mail'),
              _repeating(
                keyPrefix: 'email',
                label: 'Adresse e-mail',
                addLabel: 'Ajouter une adresse e-mail',
                list: _emails,
                type: TextInputType.emailAddress,
              ),
              _title('Signataires'),
              _signatories(),
              _title('Logo, cachet et signatures'),
              _images(),
              if (_orgError) ...[_gap(), const Text(_msgOrgUnavailable)],
              if (_error != null) ...[
                _gap(),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (_info != null) ...[_gap(), Text(_info!)],
              if (_editable) ...[
                _gap(),
                FilledButton(
                  onPressed: _busy || !_orgLoaded || _orgError ? null : _save,
                  child: const Text('Enregistrer'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ReplaceDialog extends StatelessWidget {
  const _ReplaceDialog();

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Remplacer les coordonnées saisies ?'),
    content: const Text(
      'Adresse, boîte postale, téléphones, e-mails et site prendront les '
      'valeurs du modèle. Rien n\'est enregistré avant « Enregistrer ».',
    ),
    actions: [
      TextButton(
        key: const Key('footer-model-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Annuler'),
      ),
      FilledButton(
        key: const Key('footer-model-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: const Text('Remplacer'),
      ),
    ],
  );
}

/// Image avant et après, sur un quadrillage qui montre ce qui est transparent.
/// Rend `true` si la nouvelle image est choisie.
class _TransparentDialog extends StatelessWidget {
  const _TransparentDialog({required this.before, required this.after});

  final Uint8List before, after;

  Widget _preview(String label, String keyName, Uint8List bytes) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 12),
      Text(label),
      const SizedBox(height: 4),
      CustomPaint(
        key: const Key('checkerboard'),
        painter: const _Checkerboard(),
        child: SizedBox(
          height: 160,
          child: Image.memory(
            bytes,
            key: Key(keyName),
            fit: BoxFit.contain,
            semanticLabel: label,
            errorBuilder: (_, _, _) => const Icon(Icons.image),
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Fond transparent'),
    content: SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Le quadrillage montre ce qui est transparent. Vérifiez que tous '
            'les traits se voient encore. Rien n\'est enregistré avant '
            '« Enregistrer ».',
          ),
          _preview('Avant', 'transparent-before', before),
          _preview('Après', 'transparent-after', after),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const Key('transparent-no'),
        style: _minButton,
        onPressed: () => answerDialog(context, false),
        child: const Text('Garder l\'original'),
      ),
      FilledButton(
        key: const Key('transparent-yes'),
        style: _minButton,
        onPressed: () => answerDialog(context, true),
        child: const Text('Utiliser cette image'),
      ),
    ],
  );
}

/// Quadrillage clair, le même en thème sombre : l'encre d'un cachet est faite
/// pour du papier.
class _Checkerboard extends CustomPainter {
  const _Checkerboard();

  static const _cell = 10.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..clipRect(Offset.zero & size)
      ..drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final grey = Paint()..color = const Color(0xFFD6D6D6);
    for (var row = 0; row * _cell < size.height; row++) {
      for (var col = row % 2; col * _cell < size.width; col += 2) {
        canvas.drawRect(
          Rect.fromLTWH(col * _cell, row * _cell, _cell, _cell),
          grey,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Checkerboard oldDelegate) => false;
}
