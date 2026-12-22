import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/organization.dart';
import 'loaded.dart';

/// Profil de la radio : texte dans `organization/main`, et chaque image dans
/// son propre document de `branding` (logo, stamp, signature0, signature1)
/// pour rester sous la limite d'un document.
class OrganizationRepository {
  OrganizationRepository(this._db);

  final FirebaseFirestore _db;

  DocumentReference<Map<String, dynamic>> _org(String ws) => _db
      .collection('workspaces')
      .doc(ws)
      .collection('organization')
      .doc('main');

  CollectionReference<Map<String, dynamic>> _branding(String ws) =>
      _db.collection('workspaces').doc(ws).collection('branding');

  Stream<Organization> watch(String ws) => _org(ws).snapshots().map(
    (s) => s.exists
        ? Organization.fromMap(Map<String, Object?>.from(s.data()!))
        : Organization.initial(),
  );

  /// Profil avec sa provenance : `null` avec `fromCache` = pas encore reçu ;
  /// `null` sans `fromCache` = le serveur confirme qu'il n'existe pas. Une
  /// lecture refusée ou un profil illisible arrivent en erreur du flux.
  Stream<Loaded<Organization?>> watchLoaded(String ws) =>
      _org(ws).snapshots(includeMetadataChanges: true).map((s) {
        final fromCache = s.metadata.isFromCache;
        final data = s.data();
        if (!s.exists || data == null) {
          return Loaded<Organization?>(null, fromCache: fromCache);
        }
        return Loaded<Organization?>(
          Organization.fromMap(Map<String, Object?>.from(data)),
          fromCache: fromCache,
        );
      });

  Future<void> save(String ws, Organization o) => _org(ws).set(o.toMap());

  /// Images décodées ; un document illisible est ignoré, les autres restent.
  Uint8List? _decode(Object? data) {
    if (data is! String || data.isEmpty) return null;
    try {
      return base64Decode(data);
    } on FormatException {
      return null;
    }
  }

  /// Logo, cachet et signatures du profil. Avec [includeSeals] à faux (version
  /// web), seul le logo est lu : les documents du cachet et des signatures ne
  /// sont même pas demandés. Les signatures gardent leur case : si seule la
  /// seconde existe, elle est à l'indice 1 et l'indice 0 est `null`.
  Stream<Branding> watchBranding(String ws, {required bool includeSeals}) {
    if (!includeSeals) {
      return _branding(ws)
          .doc('logo')
          .snapshots(includeMetadataChanges: true)
          .map(
            (s) => Branding(logo: s.exists ? _decode(s.data()?['data']) : null),
          );
    }
    return _branding(ws).snapshots().map((snap) {
      final images = <String, Uint8List>{};
      for (final d in snap.docs) {
        final image = _decode(d.data()['data']);
        if (image != null) images[d.id] = image;
      }
      final signatures = <Uint8List?>[
        for (var i = 0; i < maxSignatories; i++) images['signature$i'],
      ];
      while (signatures.isNotEmpty && signatures.last == null) {
        signatures.removeLast();
      }
      return Branding(
        logo: images['logo'],
        stamp: images['stamp'],
        signatures: signatures,
      );
    });
  }

  /// Comme [watchBranding], avec la provenance (`fromCache`) : un résultat
  /// vide du cache veut dire « inconnu », pas « aucune image ». Une lecture
  /// refusée arrive en erreur du flux.
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) {
    if (!includeSeals) {
      return _branding(ws)
          .doc('logo')
          .snapshots(includeMetadataChanges: true)
          .map(
            (s) => Loaded(
              Branding(logo: s.exists ? _decode(s.data()?['data']) : null),
              fromCache: s.metadata.isFromCache,
            ),
          );
    }
    return _branding(ws).snapshots(includeMetadataChanges: true).map((snap) {
      final images = <String, Uint8List>{};
      for (final d in snap.docs) {
        final image = _decode(d.data()['data']);
        if (image != null) images[d.id] = image;
      }
      final signatures = <Uint8List?>[
        for (var i = 0; i < maxSignatories; i++) images['signature$i'],
      ];
      while (signatures.isNotEmpty && signatures.last == null) {
        signatures.removeLast();
      }
      return Loaded(
        Branding(
          logo: images['logo'],
          stamp: images['stamp'],
          signatures: signatures,
        ),
        fromCache: snap.metadata.isFromCache,
      );
    });
  }

  Future<void> saveBranding(String ws, Branding b) async {
    if (b.signatures.length > maxSignatories) {
      throw ArgumentError.value(
        b.signatures.length,
        'signatures',
        'Au plus $maxSignatories signatures',
      );
    }
    final images = <String, Uint8List?>{
      'logo': b.logo,
      'stamp': b.stamp,
      for (var i = 0; i < maxSignatories; i++)
        'signature$i': i < b.signatures.length ? b.signatures[i] : null,
    };
    for (final img in images.values) {
      if (img != null && img.length > maxImageBytes) {
        throw const BrandingTooLarge();
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = _db.batch();
    images.forEach((id, img) {
      final ref = _branding(ws).doc(id);
      if (img == null) {
        batch.delete(ref);
      } else {
        batch.set(ref, {'data': base64Encode(img), 'updatedAt': now});
      }
    });
    await batch.commit();
  }

  /// Mise à jour partielle : `changes` associe un emplacement (`logo`,
  /// `stamp`, `signature0`, `signature1`) à sa nouvelle image, ou à null pour
  /// la retirer. Les emplacements absents ne sont pas touchés. Taille
  /// contrôlée avant toute écriture.
  Future<void> saveBrandingChanges(
    String ws,
    Map<String, Uint8List?> changes,
  ) async {
    const slots = {'logo', 'stamp', 'signature0', 'signature1'};
    for (final k in changes.keys) {
      if (!slots.contains(k)) throw ArgumentError.value(k, 'changes');
    }
    for (final img in changes.values) {
      if (img != null && img.length > maxImageBytes) {
        throw const BrandingTooLarge();
      }
    }
    if (changes.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = _db.batch();
    changes.forEach((id, img) {
      final ref = _branding(ws).doc(id);
      if (img == null) {
        batch.delete(ref);
      } else {
        batch.set(ref, {'data': base64Encode(img), 'updatedAt': now});
      }
    });
    await batch.commit();
  }
}
