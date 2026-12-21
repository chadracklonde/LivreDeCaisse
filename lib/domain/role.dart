enum Role {
  directeur('Directeur'),
  chargeFinances('Chargé des finances'),
  caissier('Caissier'),
  caissierInterim('Caissier par intérim');

  const Role(this.labelFr);

  final String labelFr;

  static Role fromName(String name) {
    for (final role in Role.values) {
      if (role.name == name) return role;
    }
    throw ArgumentError.value(name, 'name', 'Rôle inconnu');
  }
}
