import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/member_session.dart';

void main() {
  const data = <String, Object?>{
    'displayName': 'Awa',
    'email': 'a@b.cd',
    'role': 'caissier',
    'status': 'active',
  };

  test('absence vue seulement dans le cache : rien à émettre', () {
    expect(
      decideMemberEvent(
        uid: 'u1',
        exists: false,
        isFromCache: true,
        data: null,
      ),
      isNull,
    );
  });

  test('absence confirmée par le serveur : émet null', () {
    final e = decideMemberEvent(
      uid: 'u1',
      exists: false,
      isFromCache: false,
      data: null,
    );
    expect(e, isNotNull);
    expect(e!.member, isNull);
  });

  test('fiche existante (cache ou serveur) : émise', () {
    for (final cache in [true, false]) {
      final e = decideMemberEvent(
        uid: 'u1',
        exists: true,
        isFromCache: cache,
        data: data,
      );
      expect(e!.member!.displayName, 'Awa');
    }
  });
}
