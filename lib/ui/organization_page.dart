import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../data/organization_repository.dart';
import '../domain/member.dart';
import '../domain/organization.dart';
import '../domain/permission.dart';

const _msgTooLarge = 'Image trop lourde (250 Ko maximum).';
const _msgSaved = 'Profil enregistré.';
const _msgGeneric = 'Une erreur est survenue. Réessayez.';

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

/// Profil de la radio. Lecture seule sauf pour qui a le droit de le modifier.
class OrganizationPage extends StatefulWidget {
  const OrganizationPage({
    required this.me,
    required this.repo,
    required this.workspaceId,
    this.pickImage,
    super.key,
  });

  final Member me;
  final OrganizationRepository repo;
  final String workspaceId;
  final PickImage? pickImage;

  @override
  State<OrganizationPage> createState() => _OrganizationPageState();
}

class _OrganizationPageState extends State<OrganizationPage> {
  static const _textFields = <(String, String)>[
    ('legalName', 'Nom officiel'),
    ('slogan', 'Slogan'),
    ('country', 'Pays'),
    ('province', 'Province'),
    ('city', 'Ville'),
    ('address', 'Adresse'),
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
  final _signatures = <Uint8List>[];

  StreamSubscription<Organization>? _orgSub;
  StreamSubscription<Branding>? _brandSub;
  bool _orgLoaded = false, _brandLoaded = false;
  bool _imagesChanged = false;
  bool _busy = false;
  String? _error, _info;

  bool get _editable =>
      widget.me.can(Permission.editOrganization, DateTime.now());

  PickImage get _pick => widget.pickImage ?? pickImageFromDevice;

  @override
  void initState() {
    super.initState();
    _orgSub = widget.repo.watch(widget.workspaceId).listen(_onOrg);
    _brandSub = widget.repo.watchBranding(widget.workspaceId).listen(_onBrand);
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

  void _onOrg(Organization o) {
    // Un éditeur garde sa saisie : on ne charge que la première version.
    if (_orgLoaded && _editable) return;
    setState(() {
      _orgLoaded = true;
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

  void _onBrand(Branding b) {
    if (_brandLoaded && (_editable || _imagesChanged)) return;
    setState(() {
      _brandLoaded = true;
      _logo = b.logo;
      _stamp = b.stamp;
      _signatures
        ..clear()
        ..addAll(b.signatures);
    });
  }

  Future<void> _choose(void Function(Uint8List) assign) async {
    final bytes = await _pick();
    if (bytes == null || !mounted) return;
    setState(() {
      assign(bytes);
      _imagesChanged = true;
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      if (_imagesChanged) {
        // Refus de taille avant toute écriture : rien n'est enregistré.
        await widget.repo.saveBranding(
          widget.workspaceId,
          Branding(logo: _logo, stamp: _stamp, signatures: _signatures),
        );
      }
      final signatories = <Signatory>[
        for (var i = 0; i < _signNames.length; i++)
          if (_signNames[i].text.trim().isNotEmpty ||
              _signTitles[i].text.trim().isNotEmpty)
            Signatory(
              name: _signNames[i].text.trim(),
              title: _signTitles[i].text.trim(),
            ),
      ];
      String t(String k) => _ctrl[k]!.text.trim();
      List<String> filled(List<TextEditingController> l) => [
        for (final c in l)
          if (c.text.trim().isNotEmpty) c.text.trim(),
      ];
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
          website: t('website'),
          rccm: t('rccm'),
          taxId: t('taxId'),
          idNat: t('idNat'),
          footerNote: t('footerNote'),
          phones: filled(_phones),
          emails: filled(_emails),
          signatories: signatories,
        ),
      );
      if (mounted) {
        setState(() {
          _imagesChanged = false;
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

  Widget _field(String label, TextEditingController c, {Key? key}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: key,
      controller: c,
      enabled: _editable,
      decoration: InputDecoration(labelText: label),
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
                    enabled: _editable,
                    keyboardType: type,
                    decoration: InputDecoration(labelText: label),
                  ),
                ),
                if (_editable)
                  IconButton(
                    key: Key('$keyPrefix-remove-$i'),
                    tooltip: 'Retirer',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => setState(() => list.removeAt(i).dispose()),
                  ),
              ],
            ),
          ),
        if (_editable)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: Key('$keyPrefix-add'),
              icon: const Icon(Icons.add),
              label: Text(addLabel),
              onPressed: () =>
                  setState(() => list.add(TextEditingController())),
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
              if (_editable)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: IconButton(
                    key: Key('signatory-remove-$i'),
                    tooltip: 'Retirer',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => setState(() {
                      _signNames.removeAt(i).dispose();
                      _signTitles.removeAt(i).dispose();
                    }),
                  ),
                ),
            ],
          ),
        if (_editable && _signNames.length < maxSignatories)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('signatory-add'),
              icon: const Icon(Icons.add),
              label: const Text('Ajouter un signataire'),
              onPressed: () => setState(() {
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
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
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
          Expanded(child: Text(label)),
          if (_editable) ...[
            TextButton(
              key: Key('pick-$keyName'),
              onPressed: onPick,
              child: Text(bytes == null ? 'Choisir une image' : 'Remplacer'),
            ),
            if (bytes != null)
              TextButton(
                key: Key('remove-$keyName'),
                onPressed: onRemove,
                child: const Text('Retirer'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _images() {
    void clear(void Function() f) => setState(() {
      f();
      _imagesChanged = true;
    });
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
        ),
        for (var i = 0; i < _signatures.length; i++)
          _imageSlot(
            keyName: 'signature-$i',
            label: 'Signature ${i + 1}',
            bytes: _signatures[i],
            onPick: () => _choose((b) => _signatures[i] = b),
            onRemove: () => clear(() => _signatures.removeAt(i)),
          ),
        if (_editable && _signatures.length < maxSignatories)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('pick-signature-new'),
              icon: const Icon(Icons.add),
              label: const Text('Ajouter une signature'),
              onPressed: () => _choose(_signatures.add),
            ),
          ),
      ],
    );
  }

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
              for (final f in _textFields)
                _field(f.$2, _ctrl[f.$1]!, key: Key(f.$1)),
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
                  onPressed: _busy ? null : _save,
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
