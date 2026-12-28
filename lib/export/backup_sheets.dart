import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart' show Blob, Timestamp;

import '../domain/backup.dart';
import '../domain/money.dart';
import '../domain/truncate.dart';
import 'xlsx.dart';

/// Nom français d'une collection de la sauvegarde.
String backupLabel(String collection) => _labels[collection] ?? collection;

const _labels = {
  'organization': 'Profil de la radio',
  'branding': 'Logo, cachet et signatures',
  'members': 'Membres',
  'clients': 'Clients',
  'articles': 'Articles',
  'docSettings': 'Réglages des documents',
  'numbering': 'Numérotation',
  'rates': 'Taux du jour',
  'documents': 'Factures et devis',
  'payments': 'Paiements',
  'receipts': 'Reçus',
  'transfers': 'Transferts',
  'audit': 'Journal',
  'alertSettings': 'Seuils de solde bas',
  'books': 'Livres',
  'operations': 'Opérations',
  'closures': 'Clôtures',
  'debts': 'Dettes et créances',
  'debtPayments': 'Remboursements',
  'budgets': 'Budgets',
  'goals': 'Objectifs',
  'goalMoves': "Mouvements d'objectifs",
  'recurrences': 'Récurrences',
  backupPhotos: 'Photos des reçus',
};

/// Collections de [b], dans l'ordre où elles s'affichent.
List<String> backupOrder(Backup b) {
  const known = [...backupCollections, ...backupBookCollections, backupPhotos];
  return [
    for (final name in known)
      if (b.collections.containsKey(name)) name,
    for (final name in b.collections.keys)
      if (!known.contains(name)) name,
  ];
}

/// Titre de la colonne de chaque champ, dans l'ordre des colonnes. Un champ
/// absent d'ici garde son nom, et vient après les autres.
const _titles = {
  'number': 'Numéro',
  'lastNumber': 'Dernier numéro',
  'type': 'Type',
  'side': 'Sens',
  'kind': 'Genre',
  'date': 'Date',
  'dateMs': 'Date',
  'startMs': 'Début',
  'year': 'Année',
  'month': 'Mois',
  'at': 'Fait le',
  'action': 'Action',
  'legalName': 'Nom officiel',
  'displayName': 'Nom affiché',
  'name': 'Nom',
  'title': 'Titre',
  'designation': 'Désignation',
  'party': 'Personne ou société',
  'clientName': 'Client',
  'payer': 'Payeur',
  'purpose': 'Motif',
  'subject': 'Objet',
  'description': 'Description',
  'detail': 'Détail',
  'categoryId': 'Catégorie',
  'fromBookName': 'Du livre',
  'toBookName': 'Vers le livre',
  'docNumber': 'Numéro du document',
  'method': 'Moyen de paiement',
  'currency': 'Devise',
  'amountCents': 'Montant',
  'toCurrency': 'Devise reçue',
  'toAmountCents': 'Montant reçu',
  'creditCurrency': 'Devise de la facture',
  'creditCents': 'Retiré de la facture',
  'totalCents': 'Total',
  'discountCents': 'Remise',
  'qtyHundredths': 'Quantité',
  'unit': 'Unité',
  'unitPriceCents': 'Prix unitaire',
  'targetCents': 'Montant visé',
  'rateX100': 'Taux (FC pour 1 USD)',
  'openingUsdCents': 'Ouverture (USD)',
  'openingCdfCents': 'Ouverture (CDF)',
  'balanceUsdCents': 'Solde (USD)',
  'balanceCdfCents': 'Solde (CDF)',
  'expectedUsdCents': 'Attendu (USD)',
  'expectedCdfCents': 'Attendu (CDF)',
  'countedUsdCents': 'Compté (USD)',
  'countedCdfCents': 'Compté (CDF)',
  'validatedBalanceUsdCents': 'Solde validé (USD)',
  'validatedBalanceCdfCents': 'Solde validé (CDF)',
  'lowUsdCents': 'Seuil (USD)',
  'lowCdfCents': 'Seuil (CDF)',
  'billsUsd': 'Billets (USD)',
  'billsCdf': 'Billets (CDF)',
  'amountWords': 'Montant en lettres',
  'status': 'État',
  'active': 'Active',
  'archived': 'Archivé',
  'role': 'Rôle',
  'asInterim': 'Par intérim',
  'interimFrom': "Début de l'intérim",
  'interimUntil': "Fin de l'intérim",
  'interimGraceDays': "Jours de grâce de l'intérim",
  'bookIds': 'Livres ouverts (identifiants)',
  'dueMs': 'Échéance',
  'validUntilMs': "Valable jusqu'au",
  'sourceDateMs': "Date de l'encaissement",
  'frequency': 'Fréquence',
  'nextIndex': 'Prochaine occurrence',
  'intro': 'Introduction',
  'lines': 'Lignes',
  'sections': 'Sections',
  'deposit': 'Acompte',
  'delay': 'Délai',
  'warranty': 'Garantie',
  'footnote': 'Note de bas de page',
  'showWords': 'Montant en lettres affiché',
  'note': 'Note',
  'hasAttachment': 'Photo jointe',
  'issue': "Rang d'émission",
  'slogan': 'Slogan',
  'address': 'Adresse',
  'postalBox': 'Boîte postale',
  'city': 'Ville',
  'province': 'Province',
  'country': 'Pays',
  'phone': 'Téléphone',
  'phones': 'Téléphones',
  'email': 'Adresse e-mail',
  'emails': 'Adresses e-mail',
  'website': 'Site web',
  'rccm': 'RCCM',
  'taxId': 'Numéro impôt',
  'idNat': 'Id. Nat.',
  'footerNote': 'Note du pied de page',
  'signatories': 'Signataires',
  'showWordsDefault': 'Montant en lettres par défaut',
  'strikeEmptyRows': 'Trait de clôture',
  'signOffLabel': 'Mention de signature',
  'color': 'Couleur',
  'data': 'Image',
  'bytes': 'Photo',
  'contentType': 'Format de la photo',
  'collectedByName': 'Encaissé par',
  'collectedAsInterim': 'Encaissé par intérim',
  'createdByName': 'Créé par',
  'createdAt': 'Créé le',
  'createdAsInterim': 'Créé par intérim',
  'updatedByName': 'Modifié par',
  'updatedAt': 'Modifié le',
  'setByName': 'Fixé par',
  'setAt': 'Fixé le',
  'byName': 'Fait par',
  'sentByName': 'Envoyé par',
  'sentAtMs': 'Envoyé le',
  'receivedByName': 'Reçu par',
  'receivedAtMs': 'Reçu le',
  'submittedByName': 'Soumis par',
  'submittedAtMs': 'Soumis le',
  'submittedAsInterim': 'Soumis par intérim',
  'validatedByName': 'Validé par',
  'validatedAtMs': 'Validé le',
  'cancelledByName': 'Annulé par',
  'cancelledAtMs': 'Annulé le',
  'cancelledAsInterim': 'Annulé par intérim',
  'cancelStampedAt': 'Annulation reçue le',
  'cancelReason': "Motif de l'annulation",
  'excessAcceptedCents': 'Excédent accepté',
  'excessAcceptedByName': 'Excédent accepté par',
  'excessAcceptedAtMs': 'Excédent accepté le',
  'rev': 'Révision',
  'sourceKind': 'Genre de la source',
  'sourceId': 'Identifiant de la source',
  'sourceDocId': "Identifiant du document d'origine",
  'bookId': 'Identifiant du livre',
  'fromBookId': 'Identifiant du livre de départ',
  'toBookId': "Identifiant du livre d'arrivée",
  'clientId': 'Identifiant du client',
  'docId': 'Identifiant du document',
  'debtId': 'Identifiant de la dette',
  'goalId': "Identifiant de l'objectif",
  'targetId': "Identifiant de l'élément visé",
  'opId': "Identifiant de l'opération",
  'sendOpId': "Identifiant de l'opération d'envoi",
  'receiveOpId': "Identifiant de l'opération de réception",
  'cancelOpId': "Identifiant de l'opération d'annulation",
  'lastOpId': 'Identifiant de la dernière opération',
  'transferId': 'Identifiant du transfert',
  'paymentId': 'Identifiant du paiement',
  'receiptId': 'Identifiant du reçu',
  'lastAuditId': 'Identifiant au journal',
  'uid': 'Identifiant de la personne',
  'byUid': "Identifiant de l'auteur",
  'createdByUid': 'Identifiant du créateur',
  'updatedByUid': 'Identifiant de qui a modifié',
  'setByUid': 'Identifiant de qui a fixé',
  'sentByUid': "Identifiant de l'expéditeur",
  'receivedByUid': 'Identifiant du receveur',
  'submittedByUid': 'Identifiant de qui a soumis',
  'validatedByUid': 'Identifiant de qui a validé',
  'cancelledByUid': 'Identifiant de qui a annulé',
  'excessAcceptedByUid': "Identifiant de qui a accepté l'excédent",
};

/// Une feuille par collection, une ligne par document, une colonne par champ.
///
/// Un montant dont la devise change d'une ligne à l'autre a une colonne par
/// devise : en additionner une dans le tableur ne mélange pas USD et CDF.
/// Lève [SheetTooLarge] si Excel ne lirait pas tout.
List<Sheet> backupSheets(Backup b) {
  final data = {
    for (final docs in b.collections.values)
      for (final d in docs) d.path: d.data,
  };
  return [
    for (final name in backupOrder(b))
      Sheet(backupLabel(name), _rows(name, b.collections[name]!, data)),
  ];
}

/// Colonne d'un champ ; [suffix] : la devise, si elle est propre à la ligne.
typedef _Column = ({String field, String suffix});

/// Rang, dans une colonne de montants, d'une devise que rien ne dit.
const _unknownCurrency = ' (devise inconnue)';

List<List<Cell>> _rows(
  String name,
  List<BackupDoc> docs,
  Map<String, Map<String, Object?>> all,
) {
  if (docs.isEmpty) {
    return const [
      [TextCell('Aucun élément')],
    ];
  }
  String suffix(BackupDoc doc, String field) =>
      doc.data[field] is int ? _currencySuffix(field, _withGoal(doc, all)) : '';

  final suffixes = <String, Set<String>>{};
  for (final doc in docs) {
    for (final field in doc.data.keys) {
      final set = suffixes[field] ??= {};
      if (doc.data[field] is int) set.add(suffix(doc, field));
    }
  }
  final ranks = {for (final (i, field) in _titles.keys.indexed) field: i};
  int rank(String field) => ranks[field] ?? ranks.length;
  final fields = suffixes.keys.toList()
    ..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : a.compareTo(b);
    });
  final columns = <_Column>[
    for (final field in fields)
      if (suffixes[field]!.isEmpty)
        (field: field, suffix: '')
      else
        for (final s
            in suffixes[field]!.toList()..sort((a, b) => b.compareTo(a)))
          (field: field, suffix: s),
  ];
  final perBook = docs.first.path.split('/').length == 4;
  // Avant de remplir les cases : elles seraient déjà trop nombreuses.
  checkSheetSize(
    backupLabel(name),
    rows: docs.length + 1,
    columns: columns.length + (perBook ? 2 : 1),
  );
  // Première colonne de chaque champ.
  final first = <String>{};
  final firsts = [for (final c in columns) first.add(c.field)];
  return [
    [
      const TextCell('Emplacement', bold: true),
      if (perBook) const TextCell('Livre', bold: true),
      for (final c in columns)
        TextCell('${_titles[c.field] ?? c.field}${c.suffix}', bold: true),
    ],
    for (final doc in docs)
      [
        TextCell(doc.path),
        if (perBook) _bookName(doc, all),
        for (final (i, c) in columns.indexed)
          // Un texte à la place d'un montant va dans la première colonne.
          if (doc.data[c.field] is int
              ? suffix(doc, c.field) == c.suffix
              : firsts[i])
            _cell(name, c.field, doc.data[c.field])
          else
            const EmptyCell(),
      ],
  ];
}

Cell _bookName(BackupDoc doc, Map<String, Map<String, Object?>> all) =>
    switch (all[doc.path.split('/').take(2).join('/')]?['name']) {
      final String name => TextCell(name),
      _ => const EmptyCell(),
    };

/// Champs de [doc] ; un mouvement d'objectif y prend la devise de l'objectif.
Map<String, Object?> _withGoal(
  BackupDoc doc,
  Map<String, Map<String, Object?>> all,
) {
  final goal = doc.data['goalId'];
  if (goal == null || doc.data.containsKey('currency')) return doc.data;
  final book = doc.path.split('/').take(2).join('/');
  return {...doc.data, 'currency': all['$book/goals/$goal']?['currency']};
}

/// Devise à écrire dans le titre du champ [field], ou rien si ce n'est pas un
/// montant ou si son nom la dit déjà.
String _currencySuffix(String field, Map<String, Object?> data) {
  if (!field.endsWith('Cents') ||
      field.endsWith('UsdCents') ||
      field.endsWith('CdfCents')) {
    return '';
  }
  final code =
      data[switch (field) {
        'toAmountCents' => 'toCurrency',
        'creditCents' || 'excessAcceptedCents' => 'creditCurrency',
        _ => 'currency',
      }];
  return Currency.values.any((c) => c.code == code)
      ? ' ($code)'
      : _unknownCurrency;
}

Cell _cell(String collection, String field, Object? value) => switch (value) {
  null => const EmptyCell(),
  int() when _isHundredths(field) => MoneyCell(value),
  int() when _isMoment(field) => _momentCell(value),
  int() when _isDay(field) => _dayCell(value),
  // Une image de la radio est gardée en texte.
  String() when collection == 'branding' && field == 'data' => TextCell(
    _imageText(value.length * 3 ~/ 4),
  ),
  List() || Map() => _textCell(jsonEncode(_plain(value))),
  _ => _textCell('${_plain(value)}'),
};

bool _isHundredths(String field) =>
    field.endsWith('Cents') ||
    field.endsWith('Hundredths') ||
    field == 'rateX100';

bool _isMoment(String field) =>
    field == 'at' || field.endsWith('At') || field.endsWith('AtMs');

bool _isDay(String field) =>
    field == 'date' ||
    field == 'interimFrom' ||
    field == 'interimUntil' ||
    field.endsWith('Ms');

const _dayMs = 86400000;

/// Du 1er janvier 1970 à la fin de l'an 9999, dernier jour connu d'Excel.
bool _isPlausible(int ms) => ms >= 0 && ms < 253402300800000;

Cell _dayCell(int ms) => _isPlausible(ms) && ms % _dayMs == 0
    ? DateCell(ms)
    // Un intérim peut commencer à une heure précise.
    : _momentCell(ms);

Cell _momentCell(int ms) => TextCell(
  _isPlausible(ms)
      ? _moment(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true))
      : '$ms',
);

/// Un instant, à l'heure de l'appareil comme partout dans l'application.
String _moment(DateTime at) {
  final d = at.toLocal();
  String two(int n) => '$n'.padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year} à '
      '${two(d.hour)}:${two(d.minute)}';
}

String _imageText(int bytes) =>
    'Image de ${(bytes / 1024).ceil()} Ko, gardée dans la sauvegarde';

/// [value] lisible, et accepté par `jsonEncode`.
Object? _plain(Object? value) => switch (value) {
  bool() => value ? 'Oui' : 'Non',
  // Avant `double` : dans un navigateur, tout entier en est un aussi.
  int() => value,
  double() when !value.isFinite => '$value',
  Timestamp() => _moment(value.toDate()),
  Blob() => _imageText(value.bytes.length),
  List() => [for (final v in value) _plain(v)],
  Map() => {
    for (final MapEntry(:key, :value) in value.entries)
      // Une ligne de facture : sa quantité et son prix sont en centièmes.
      if (value is int && _isHundredths('$key'))
        _titles[key] ?? '$key': decimalAmount(value, ',')
      else
        '$key': _plain(value),
  },
  _ => value,
};

const _cut = ' … (texte coupé : trop long pour Excel)';

Cell _textCell(String text) => TextCell(
  text.length <= maxCellText
      ? text
      : '${truncate(text, maxCellText - _cut.length)}$_cut',
);
