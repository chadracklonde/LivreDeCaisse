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
            images[d.id] = base64Decode(data);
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
}
