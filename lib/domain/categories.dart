/// Catégorie d'opération.
class Category {
  const Category(this.id, this.labelFr);

  final String id, labelFr;
}

/// Les 12 catégories du cahier des charges (§4.5), dans l'ordre.
const List<Category> categories = [
  Category('loyerLocaux', 'Loyer & Locaux'),
  Category('stockAchats', 'Stock & Achats'),
  Category('transportLogistique', 'Transport & Logistique'),
  Category('restaurationMission', 'Restauration & Mission'),
  Category('santeSocial', 'Santé & Social'),
  Category('equipementDivers', 'Équipement & Divers'),
  Category('fournitures', 'Fournitures'),
  Category('facturesTaxes', 'Factures & Taxes'),
  Category('ventesRecettes', 'Ventes & Recettes'),
  Category('prestations', 'Prestations'),
  Category('apportFinancement', 'Apport/Financement'),
  Category('autre', 'Autre'),
];

Category categoryById(String id) {
  for (final c in categories) {
    if (c.id == id) return c;
  }
  throw ArgumentError.value(id, 'id', 'Catégorie inconnue');
}
