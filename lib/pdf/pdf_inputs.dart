import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../data/directory_repository.dart';
import '../data/document_repository.dart';
import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../data/payment_repository.dart';
import '../data/verification_repository.dart';
import '../domain/doc_settings.dart';
import '../domain/document.dart';
import '../domain/organization.dart';
import '../domain/payment.dart';
import '../domain/verification.dart';
import 'qr_box.dart';
import 'seal_choice.dart';

/// Ce qu'il faut lire pour fabriquer un PDF de document, avec son degré de
/// certitude.
class PdfInputs {
  const PdfInputs({
    required this.org,
    required this.branding,
    required this.settings,
    required this.profileComplete,
    required this.brandingDenied,
    this.logoMissing = false,
    this.payments = const [],
    this.paymentsConfirmed = true,
    this.unreadablePayments = 0,
    this.document,
    this.qr = QrState.unconfirmed,
    this.seals = SealChoice.none,
  });

  final Organization org;
  final Branding branding;
  final DocSettings settings;

  /// Faux si le profil, les images ou les réglages sont illisibles ou pas
  /// encore reçus : [org], [branding] ou [settings] sont alors, en partie, des
  /// valeurs de remplacement.
  final bool profileComplete;

  /// Paiements de la facture, annulés compris, du plus ancien au plus récent ;
  /// vide si la source n'en suit pas.
  final List<Payment> payments;

  /// Faux si [payments] n'est pas confirmé par le serveur, est en erreur ou en
  /// contient un illisible : il peut en manquer. Vrai sans facture à suivre.
  final bool paymentsConfirmed;

  /// Paiements reçus mais illisibles, absents de [payments].
  final int unreadablePayments;

  /// Document de la lecture même qui a donné [qr] : c'est lui qu'il faut
  /// imprimer avec ce code. Nul s'il n'est pas suivi, pas reçu ou illisible.
  final Document? document;

  /// État du code QR de [document]. Il ne compte pas dans [complete] : un
  /// document non confirmé a sa propre question.
  final QrState qr;

  /// Un PDF officiel ne doit pas partir d'une lecture incomplète sans que
  /// l'utilisateur le sache.
  bool get complete => profileComplete && paymentsConfirmed;

  /// Cachet et signatures demandés quand ces lectures ont été composées :
  /// [branding] et [profileComplete] valent pour ce choix, pas pour un autre.
  final SealChoice seals;

  /// Les droits de ce membre ne lui permettent pas de lire les images demandées
  /// (le logo, et le cachet et les signatures avec [seals]) : le PDF sort sans
  /// elles, c'est normal et sans remède.
  final bool brandingDenied;

  /// Le serveur confirme qu'aucun logo n'est enregistré : celui de
  /// l'application sera imprimé. Faux dès qu'on n'en est pas sûr.
  final bool logoMissing;
}

class _Slot<T> {
  Loaded<T>? last;
  Object? error;

  /// Une valeur confirmée par le serveur, ou une erreur : inutile d'attendre.
  bool get settled => error != null || (last != null && !last!.fromCache);
}

/// Source unique des données d'un PDF, pour le formulaire et le détail d'un
/// document : elle suit en direct le profil, les images et les réglages, et ne
/// garde **jamais** de valeur de remplacement : chaque appel à [current]
/// recompose le résultat à partir de la dernière lecture reçue.
class PdfInputsSource extends ChangeNotifier {
  PdfInputsSource({
    required this.organizations,
    required this.directory,
    required this.workspaceId,
    this.payments,
    this.invoiceId,
    this.documents,
    this.verifications,
    this.documentId,
    this.wait = const Duration(seconds: 3),
    this.receipt = false,
    this._seals = SealChoice.none,
  });

  /// Vrai pour un reçu : il ne porte que la signature du dernier signataire.
  final bool receipt;

  final OrganizationRepository organizations;
  final DirectoryRepository directory;
  final String workspaceId;

  /// Donnés ensemble, ils font suivre aussi les paiements de cette facture.
  final PaymentRepository? payments;
  final String? invoiceId;

  /// Donnés ensemble, ils font suivre ce document et sa fiche publique.
  final DocumentRepository? documents;
  final VerificationRepository? verifications;
  final String? documentId;

  /// Attente maximale d'une valeur confirmée par le serveur.
  final Duration wait;
  SealChoice _seals;
  StreamSubscription<Object?>? _brandingSub;

  final _org = _Slot<Organization?>();
  final _branding = _Slot<Branding>();
  final _settings = _Slot<DocSettings?>();
  final _payments = _Slot<List<Payment>>();
  final _document = _Slot<Document?>();
  final _verification = _Slot<Verification?>();
  final _subs = <StreamSubscription<Object?>>[];
  bool _started = false, _disposed = false;

  /// Vrai après une attente épuisée, jusqu'à la prochaine lecture reçue : les
  /// appels suivants (hors ligne) ne ré-attendent pas à chaque fois.
  bool _gaveUp = false;
  final _waiters = <Completer<void>>[];

  /// Change à chaque lecture reçue.
  int version = 0;

  void start() {
    if (_started) return;
    _started = true;
    _listen<Organization?>(organizations.watchLoaded(workspaceId), _org);
    _listenBranding();
    _listen<DocSettings?>(
      directory.watchSettingsLoaded(workspaceId),
      _settings,
    );
    if ((payments, invoiceId) case (final repository?, final id?)) {
      _listen<List<Payment>>(
        repository.watchForDocs(workspaceId, [id]),
        _payments,
      );
    }
    if ((documents, verifications, documentId) case (
      final documents?,
      final verifications?,
      final id?,
    )) {
      _listen<Document?>(documents.watchOne(workspaceId, id), _document);
      _listen<Verification?>(verifications.watch(id), _verification);
    }
  }

  void _listenBranding() {
    _brandingSub = _listen<Branding>(
      organizations.watchBrandingLoaded(workspaceId, includeSeals: _seals.any),
      _branding,
    );
  }

  /// Cachet et signatures à mettre sur le PDF. Sans aucun, seul le logo est lu.
  /// Passer de l'un à l'autre relance la lecture des images, et elle seule.
  SealChoice get seals => _seals;
  set seals(SealChoice value) {
    if (value == _seals || _disposed) return;
    final reread = value.any != _seals.any;
    _seals = value;
    if (!_started) return;
    if (reread) {
      unawaited(_brandingSub?.cancel());
      _subs.remove(_brandingSub);
      // Le logo est le même des deux côtés : il reste, non confirmé.
      final known = _branding.last;
      _branding
        ..last = known == null
            ? null
            : Loaded(Branding(logo: known.value.logo), fromCache: true)
        ..error = null;
      _listenBranding();
    }
    _changed();
  }

  /// Dernières lectures du document et de sa fiche ; nulles avant la première
  /// ou sans document à suivre.
  Loaded<Document?>? get document => _document.last;
  Loaded<Verification?>? get verification =>
      _verification.error == null ? _verification.last : null;

  bool get _followsDocument =>
      documents != null && verifications != null && documentId != null;

  bool get _followsPayments => payments != null && invoiceId != null;

  /// Relit tout : un flux en erreur ne reprend pas de lui-même.
  void _restart() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _org
      ..last = null
      ..error = null;
    _branding
      ..last = null
      ..error = null;
    _settings
      ..last = null
      ..error = null;
    // La fiche montre aussi ces paiements : ils restent, non confirmés, plutôt
    // que de faire passer un instant la facture pour impayée.
    final known = _payments.last;
    _payments
      ..last = known == null
          ? null
          : Loaded(known.value, fromCache: true, skipped: known.skipped)
      ..error = null;
    // De même pour le document : connu, mais plus confirmé.
    final document = _document.last;
    _document
      ..last = document == null
          ? null
          : Loaded(
              document.value,
              fromCache: true,
              incomplete: document.incomplete,
            )
      ..error = null;
    _verification
      ..last = null
      ..error = null;
    _gaveUp = false;
    _started = false;
  }

  StreamSubscription<Object?> _listen<T>(
    Stream<Loaded<T>> stream,
    _Slot<T> slot,
  ) {
    final sub = stream.listen(
      (v) {
        slot
          ..last = v
          ..error = null;
        _changed();
      },
      onError: (Object e) {
        slot.error = e;
        _changed();
      },
    );
    _subs.add(sub);
    return sub;
  }

  void _changed() {
    if (_disposed) return;
    version++;
    _gaveUp = false;
    for (final w in _waiters.toList()) {
      if (!w.isCompleted && _allSettled) w.complete();
    }
    notifyListeners();
  }

  bool get _allSettled =>
      _org.settled &&
      _branding.settled &&
      _settings.settled &&
      (!_followsPayments || _payments.settled) &&
      (!_followsDocument || _document.settled && _verification.settled);

  /// Résultat d'après ce qui est reçu ; n'attend rien.
  PdfInputs get snapshot => _compose();

  /// Attend brièvement que le serveur confirme les lectures (la première
  /// réponse peut n'être qu'un cache partiel), puis compose le résultat.
  Future<PdfInputs> current({bool retry = false}) async {
    if (retry && _started) _restart();
    start();
    if (!_allSettled && !_gaveUp && !_disposed) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      final timer = Timer(wait, () {
        if (!waiter.isCompleted) {
          _gaveUp = true;
          waiter.complete();
        }
      });
      await waiter.future;
      timer.cancel();
      _waiters.remove(waiter);
    }
    return _compose();
  }

  static bool _denied(Object? e) =>
      e is FirebaseException && e.code == 'permission-denied';

  /// Vrai si chaque signature que ce PDF porterait est là. Un document sans
  /// signataire imprime les images qu'il trouve : il en faut au moins une.
  bool _hasSignatures(Organization org, Branding b) {
    bool has(int i) => i < b.signatures.length && b.signatures[i] != null;
    final signers = org.signatories.length;
    if (receipt) return signers == 0 || has(signers - 1);
    if (signers == 0) return b.signatures.any((e) => e != null);
    return [for (var i = 0; i < signers; i++) has(i)].every((e) => e);
  }

  PdfInputs _compose() {
    var complete = true;

    final orgValue = _org.last?.value;
    Organization org;
    if (orgValue != null) {
      org = orgValue;
    } else {
      org = Organization.initial();
      // Absent confirmé par le serveur : profil vide, rien à signaler.
      final confirmed =
          _org.error == null && _org.last != null && !_org.last!.fromCache;
      if (!confirmed) complete = false;
    }

    var brandingDenied = false;
    var branding = const Branding();
    if (_denied(_branding.error)) {
      brandingDenied = true;
    } else if (_branding.error != null || _branding.last == null) {
      complete = false;
    } else {
      final b = _branding.last!;
      branding = b.value;
      if (b.fromCache) {
        // Non confirmé par le serveur : une image demandée et absente manque
        // peut-être seulement au cache (le logo seul suffit à l'accueil pour
        // le mettre en cache). Sans cachet ni signatures demandés, un logo
        // suffit.
        final value = b.value;
        final partial = _seals.any
            ? _seals.stamp && value.stamp == null ||
                  _seals.signatures && !_hasSignatures(org, value)
            : value.logo == null;
        if (partial) complete = false;
      }
    }

    final settingsValue = _settings.last?.value;
    DocSettings settings;
    if (settingsValue != null) {
      settings = settingsValue;
    } else {
      settings = DocSettings.defaults;
      final confirmed =
          _settings.error == null &&
          _settings.last != null &&
          !_settings.last!.fromCache &&
          !_settings.last!.incomplete;
      if (!confirmed) complete = false;
    }

    final paid = _payments.last;
    final read = _document.last;
    return PdfInputs(
      org: org,
      branding: branding,
      settings: settings,
      profileComplete: complete,
      brandingDenied: brandingDenied,
      logoMissing:
          complete &&
          !brandingDenied &&
          !_branding.last!.fromCache &&
          branding.logo == null,
      seals: _seals,
      payments: paid?.value ?? const [],
      unreadablePayments: paid?.skipped ?? 0,
      paymentsConfirmed:
          !_followsPayments ||
          (_payments.error == null &&
              paid != null &&
              !paid.fromCache &&
              !paid.incomplete &&
              paid.skipped == 0),
      document: read?.value,
      qr: qrStateOf(
        sourceConfirmed:
            _document.error == null &&
            read != null &&
            !read.fromCache &&
            !read.incomplete &&
            read.value != null,
        verification: verification,
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    for (final w in _waiters) {
      if (!w.isCompleted) w.complete();
    }
    super.dispose();
  }
}
