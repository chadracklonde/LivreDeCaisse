import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/organization.dart';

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

  Future<void> save(String ws, Organization o) => _org(ws).set(o.toMap());

  Stream<Branding> watchBranding(String ws) =>
      _branding(ws).snapshots().map((snap) {
        final images = <String, Uint8List>{};
        for (final d in snap.docs) {
          final data = d.data()['data'];
          if (data is String && data.isNotEmpty) {
            try {
              images[d.id] = base64Decode(data);
            } on FormatException {
              // Document corrompu : on l'ignore, les autres images restent.
            }
          }
        }
        return Branding(
          logo: images['logo'],
          stamp: images['stamp'],
          signatures: [
            for (var i = 0; i < maxSignatories; i++)
              if (images['signature$i'] != null) images['signature$i']!,
          ],
        );
      });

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
