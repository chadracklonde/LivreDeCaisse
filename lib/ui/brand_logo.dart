import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// Chemin du logo intégré à l'application.
const brandLogoAsset = 'assets/brand/logo.png';

/// Libellé lu par les lecteurs d'écran.
const brandLogoLabel = 'Logo Radio Maniema Libertés';

/// Logo rond de la radio : celui du profil de la radio quand il existe et se
/// lit, sinon celui intégré à l'application. Prend toujours `size` × `size`
/// (borné par le parent) et ne déborde jamais.
class BrandLogo extends StatelessWidget {
  const BrandLogo({this.size = 48, this.organizationLogoBytes, super.key});

  final double size;

  /// Octets du logo téléversé dans le profil de la radio, s'il y en a un.
  final Uint8List? organizationLogoBytes;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Décodage à la taille d'affichage (au plus 512 px) : peu de mémoire.
    final cache = math.min(512, math.max(1, (size * dpr).ceil()));
    final bundled = Image.asset(
      brandLogoAsset,
      key: const Key('brand-logo-bundled'),
      width: size,
      height: size,
      cacheWidth: cache,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
    );
    final bytes = organizationLogoBytes;
    final Widget image = bytes == null || bytes.isEmpty
        ? bundled
        : Image.memory(
            bytes,
            key: const Key('brand-logo-organization'),
            width: size,
            height: size,
            cacheWidth: cache,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            // Image illisible : on retombe sur le logo intégré.
            errorBuilder: (_, _, _) => bundled,
          );
    return Semantics(
      label: brandLogoLabel,
      image: true,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: size,
        child: ClipOval(child: image),
      ),
    );
  }
}

/// Écran d'attente : logo, indicateur de progression et message facultatif.
class BrandedWait extends StatelessWidget {
  const BrandedWait({this.message, super.key});

  final String? message;

  @override
  Widget build(BuildContext context) {
    final message = this.message;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandLogo(size: 72),
            const SizedBox(height: 16),
            const CircularProgressIndicator(),
            if (message != null) ...[
              const SizedBox(height: 16),
              Text(message, textAlign: TextAlign.center),
            ],
          ],
        ),
      ),
    );
  }
}
