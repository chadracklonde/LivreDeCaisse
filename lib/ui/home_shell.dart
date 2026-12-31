import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_lock.dart';
import '../data/biometrics.dart';
import '../data/cash_services.dart';
import '../data/crash_reporter.dart';
import '../data/device_reminders.dart';
import '../data/document_outbox.dart';
import '../data/due_recurrences.dart';
import '../data/invoices_source.dart';
import '../data/loaded.dart';
import '../data/organization_repository.dart';
import '../data/outbox.dart';
import '../data/rate_repository.dart';
import '../data/seen_cancellations.dart';
import '../data/seen_rate_gaps.dart';
import '../data/team_repository.dart';
import '../data/update_check.dart';
import '../data/workspace_repository.dart';
import '../domain/book.dart';
import '../domain/client.dart';
import '../domain/document.dart';
import '../domain/exchange_rate.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/operation.dart' show dayStart, formatDay;
import '../domain/organization.dart';
import '../domain/payment.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import '../domain/settlement.dart' show rateGapOf;
import 'audit_page.dart';
import 'backup_page.dart';
import 'book_page.dart';
import 'books_page.dart';
import 'brand_logo.dart';
import 'analysis_page.dart';
import 'budgets_page.dart';
import 'cancelled_payments_page.dart';
import 'connection_banner.dart';
import 'crash_reports_page.dart';
import 'dashboard_panel.dart';
import 'debts_page.dart';
import 'document_detail_page.dart';
import 'delete_account_page.dart';
import 'documents_page.dart';
import 'goals_page.dart';
import 'invoices_to_review_page.dart';
import 'no_book_notice.dart';
import 'operation_form.dart' show discardOperationBars;
import 'organization_page.dart';
import 'party_page.dart';
import 'pilotage_panel.dart';
import 'rate_sheet.dart';
import 'receipt_detail_page.dart';
import 'receivables_page.dart';
import 'recurrences_page.dart';
import 'refused_documents_page.dart';
import 'refused_entries_page.dart';
import 'report_page.dart';
import 'settings_page.dart';
import 'shortcuts.dart';
import 'sign_out_question.dart';
import 'team_page.dart';
import 'update_banner.dart';

enum _Dest {
  home('Accueil', Icons.home_outlined, Icons.home),
  documents('Documents', Icons.description_outlined, Icons.description),
  team('Équipe', Icons.group_outlined, Icons.group),
  organization('Profil de la radio', Icons.radio_outlined, Icons.radio),
  audit('Journal', Icons.history_outlined, Icons.history);

  const _Dest(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon, selectedIcon;
}

/// Largeur à partir de laquelle la navigation passe sur le côté.
const _wideLayout = 720.0;

const _msgBookGone = 'Ce livre ne vous est plus accessible.';
const _msgInvoiceNotOpened = "Cette facture n'a pas pu être ouverte.";
const _msgInvoiceNoBook =
    "Aucun livre ne vous est attribué : cette facture n'est pas consultable.";

/// Coquille de l'application pour un membre actif : navigation selon ses
/// droits, bandeau de connexion et déconnexion.
class HomeShell extends StatefulWidget {
  const HomeShell({
    required this.me,
    required this.workspaceId,
    required this.onSignOut,
    this.onDeleteAccount,
    required this.organizations,
    required this.team,
    required this.cash,
    required this.workspaces,
    required this.lock,
    this.biometrics = const LocalAuthBiometrics(),
    this.reminders,
    this.updates,
    this.crashes,
    this.crashReports,
    required this.link,
    required this.pendingWrites,
    required this.waitForPendingWrites,
    this.pickImage,
    this.pickDate,
    this.now = DateTime.now,
    super.key,
  });

  final Member me;
  final String workspaceId;

  /// Déconnexion volontaire (efface aussi les données locales).
  final VoidCallback onSignOut;

  /// Ouvre la suppression du compte. Absent : les réglages n'en parlent pas.
  final VoidCallback? onDeleteAccount;
  final OrganizationRepository organizations;
  final TeamRepository team;
  final CashServices cash;
  final WorkspaceRepository workspaces;
  final AppLock lock;
  final Biometrics biometrics;

  /// Absents : ni recalcul, ni réglage.
  final DeviceReminders? reminders;

  /// Absent : ni avis, ni réglage.
  final UpdateCheck? updates;

  /// Absents : ni envoi, ni réglage, ni page des plantages.
  final CrashReporter? crashes;
  final CrashReportRepository? crashReports;
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;
  final Future<void> Function() waitForPendingWrites;
  final PickImage? pickImage;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late final Stream<LinkState> _link = widget.link();
  late final Stream<int> _pending = widget.pendingWrites();
  _Dest _selected = _Dest.home;
  final _newDocument = NewAction();

  /// Logo du profil de la radio, lu une seule fois pour toute la coquille
  /// (un seul abonnement) ; en attendant, ou sans logo, celui de l'application.
  Uint8List? _orgLogo;
  StreamSubscription<Branding>? _brandingSub;

  @override
  void initState() {
    super.initState();
    _brandingSub = widget.organizations
        .watchBranding(widget.workspaceId, includeSeals: false)
        .listen(
          (b) {
            if (mounted && !listEquals(b.logo, _orgLogo)) {
              setState(() => _orgLogo = b.logo);
            }
          },
          // Lecture impossible : le logo intégré reste affiché.
          onError: (Object _) {},
        );
    _outboxLinkSub = widget.link().listen((state) {
      _online = state == LinkState.online;
      if (!_online) return;
      _sendCrashes();
      unawaited(_reconcileOutbox());
      // Un abonnement en erreur ne reprend pas de lui-même.
      if (_cancelledFailed) _watchCancelled();
    }, onError: (Object _) {});
    // Un envoi à l'issue inconnue peut être jugé dès qu'il est fini, même si le
    // réseau ne change plus.
    var before = 0;
    _outboxPendingSub = widget.pendingWrites().listen((count) {
      if (before > 0 && count == 0) unawaited(_reconcileOutbox());
      before = count;
      _refreshInterim();
    }, onError: (Object _) {});
    _followCancellations();
    _seenRateGaps = _newSeenRateGaps();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _refreshReminders();
        _sendCrashes();
      },
    );
    // L'accueil d'abord : le calcul peut durer.
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshReminders());
  }

  late final AppLifecycleListener _lifecycle;
  bool _online = false;

  /// À l'ouverture, au retour du réseau et au premier plan. [CrashReporter]
  /// limite les envois.
  void _sendCrashes() {
    if (!mounted || !_online) return;
    unawaited(widget.crashes?.send(widget.workspaceId, widget.me.uid));
  }

  /// À l'ouverture, au retour au premier plan et quand les droits ou les livres
  /// changent. [DeviceReminders] décide s'il y a lieu de recalculer.
  void _refreshReminders() {
    if (mounted) unawaited(_computeReminders());
  }

  Future<void> _computeReminders({bool force = false}) async => widget.reminders
      ?.refresh(widget.workspaceId, widget.me, widget.now(), force: force);

  /// Écarts de taux que ce membre a marqués vus sur cet appareil. Créée pour
  /// tous les rôles : les boutons vérifient le droit.
  late SeenRateGaps _seenRateGaps;

  SeenRateGaps _newSeenRateGaps() {
    final seen = SeenRateGaps(
      uid: widget.me.uid,
      workspaceId: widget.workspaceId,
    );
    unawaited(seen.load());
    return seen;
  }

  // ------------------------------------------------- Annulations de paiements

  /// Annulations récentes, tous livres confondus ; `null` avant la première
  /// réponse. Suivies ici pour que la pastille vive sur tous les onglets.
  final _cancelled = ValueNotifier<Loaded<List<Payment>>?>(null);
  StreamSubscription<Loaded<List<Payment>>>? _cancelledSub;
  bool _cancelledFailed = false;

  /// Ce que ce membre a déjà vu ; `null` s'il n'a pas à être averti.
  SeenCancellations? _seen;
  Route<void>? _cancelledRoute;

  /// Directeur et Chargé des finances ayant un livre seulement : pour les
  /// autres, rien n'est demandé.
  void _followCancellations() {
    if (!widget.me.hasAnyBook) return;
    if (!widget.me.can(Permission.editOrDeleteCash, widget.now())) return;
    final seen = _seen = SeenCancellations(
      uid: widget.me.uid,
      workspaceId: widget.workspaceId,
    )..addListener(_redraw);
    unawaited(seen.load());
    _watchCancelled();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _watchCancelled() {
    unawaited(_cancelledSub?.cancel());
    _cancelledSub = widget.cash.payments
        .watchCancelled(
          widget.workspaceId,
          sinceMs: widget
              .now()
              .subtract(const Duration(days: cancelledWindowDays))
              .millisecondsSinceEpoch,
          limit: cancelledLimit,
        )
        .listen(
          (l) {
            _cancelledFailed = false;
            _cancelled.value = l;
            _redraw();
          },
          onError: (Object _) {
            _cancelledFailed = true;
            // Ce qui est déjà reçu reste, sans être donné pour complet.
            if (_cancelled.value case final last?) {
              _cancelled.value = Loaded(
                last.value,
                fromCache: true,
                skipped: last.skipped,
              );
            }
            _redraw();
          },
        );
  }

  void _stopCancellations() {
    unawaited(_cancelledSub?.cancel());
    _cancelledSub = null;
    _cancelledFailed = false;
    _seen?.dispose();
    _seen = null;
  }

  int get _unseenCancellations =>
      _seen?.unseenCount(_cancelled.value?.value ?? const [], widget.now()) ??
      0;

  void _openCancellations() {
    final seen = _seen;
    if (seen == null || !(_route?.isCurrent ?? true)) return;
    final route = _cancelledRoute = MaterialPageRoute<void>(
      builder: (_) => CancelledPaymentsPage(
        cancelled: _cancelled,
        seen: seen,
        books: () =>
            widget.cash.books.watchBooksLoaded(widget.workspaceId, _me.value),
        onOpenInvoice: (id) => unawaited(_openInvoice(id)),
      ),
    );
    unawaited(_navigator.push(route));
  }

  /// Ferme la page des annulations et ce qu'elle a ouvert.
  void _closeCancellations() {
    final route = _cancelledRoute;
    _cancelledRoute = null;
    if (route == null || !route.isActive) return;
    _navigator
      ..popUntil((r) => r == route)
      ..pop();
  }

  StreamSubscription<LinkState>? _outboxLinkSub;
  StreamSubscription<int>? _outboxPendingSub;
  bool _reconciling = false;

  /// Vérification demandée pendant une autre, à refaire une fois après elle.
  bool _reconcileAgain = false;

  DocumentOutbox get _docOutbox => widget.cash.documents.outbox;

  /// Documents refusés ou illisibles, pour le badge de l'onglet.
  late final Stream<int> _refusedDocuments = _docOutbox.watchRefusedCount(
    widget.me.uid,
    workspaceId: widget.workspaceId,
  );

  /// Vérifie les écritures (saisies et documents) sans réponse : celles d'avant
  /// un redémarrage et celles dont l'envoi a échoué sans réponse claire. Une
  /// fois jugées, il n'en reste plus, et un nouvel appel ne lit rien.
  Future<void> _reconcileOutbox() async {
    if (_reconciling) {
      _reconcileAgain = true;
      return;
    }
    _reconciling = true;
    try {
      await Future.wait([_reconcileOperations(), _reconcileDocuments()]);
    } finally {
      _reconciling = false;
    }
    if (_reconcileAgain && mounted) {
      _reconcileAgain = false;
      await _reconcileOutbox();
    }
  }

  /// L'accueil d'un intérimaire dit ce qui reste à envoyer quand sa période est
  /// finie, ou avant si son délai est de 0 jour : il est redessiné quand la
  /// file a pu changer.
  void _refreshInterim() {
    if (mounted && widget.me.role == Role.caissierInterim) setState(() {});
  }

  /// Un livre vient de revenir : les documents « à vérifier » se relisent. Lu au
  /// début d'un passage, pour qu'un passage en cours, refusé sans livre, ne les
  /// remette pas de côté.
  bool _recheckDocuments = false;

  Future<void> _reconcileDocuments() async {
    if (_recheckDocuments) {
      _recheckDocuments = false;
      _docOutbox.recheck();
    }
    final uid = widget.me.uid;
    await _docOutbox.reconcile(
      uid: uid,
      stillSignedIn: () => mounted && widget.me.uid == uid,
      workspaceId: widget.workspaceId,
      waitForPendingWrites: widget.waitForPendingWrites,
      readServer: (e) =>
          widget.cash.documents.serverState(widget.workspaceId, e),
    );
  }

  Future<void> _reconcileOperations() async {
    final uid = widget.me.uid;
    await widget.cash.outbox?.reconcile(
      waitForPendingWrites: widget.waitForPendingWrites,
      existsOnServer: (bookId, opId) => widget.cash.operations.existsOnServer(
        widget.workspaceId,
        bookId,
        opId,
      ),
      byUid: uid,
      stillSignedIn: () => mounted && widget.me.uid == uid,
      moveNotice: (e) =>
          widget.cash.operations.moveNotice(widget.workspaceId, e),
      closureExistsOnServer: (bookId, id) =>
          widget.cash.closures.existsOnServer(widget.workspaceId, bookId, id),
      receiptExistsOnServer: (e) =>
          widget.cash.receipts.existsOnServer(widget.workspaceId, e),
      occurrenceOnServer: (e) =>
          widget.cash.recurrences.findOccurrence(widget.workspaceId, e),
      changeOnServer: widget.cash.operations.changeOnServer,
    );
    _refreshInterim();
  }

  /// Fiche à jour du membre, pour la page d'un livre : elle est posée sur le
  /// `Navigator`, hors de cette coquille, et ne se reconstruit pas avec elle.
  late final ValueNotifier<Member> _me = ValueNotifier(widget.me);
  late NavigatorState _navigator;
  ModalRoute<Object?>? _route;
  ScaffoldMessengerState? _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.of(context);
    _route = ModalRoute.of(context);
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  /// Retire toute barre de message, affichée ou en file : elles parlent de la
  /// session qui se termine, et le messager survit à la coquille.
  static void _clearMessages(ScaffoldMessengerState? messenger) {
    if (messenger == null) return;
    // D'abord : sinon un échec non lu ressortirait à la fin d'une confirmation.
    discardOperationBars(messenger);
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
  }

  @override
  void didUpdateWidget(HomeShell old) {
    super.didUpdateWidget(old);
    if (old.me.hasAnyBook && !widget.me.hasAnyBook) {
      _selected = _Dest.home;
      WidgetsBinding.instance.addPostFrameCallback((_) => _closeAbove());
    }
    if (!old.me.hasAnyBook && widget.me.hasAnyBook) {
      _recheckDocuments = true;
      // Après l'image en cours : la file prévient ce qui l'affiche.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_reconcileOutbox());
      });
    }
    if (old.me.uid != widget.me.uid ||
        old.me.role != widget.me.role ||
        old.me.hasAnyBook != widget.me.hasAnyBook ||
        old.workspaceId != widget.workspaceId ||
        old.cash != widget.cash) {
      _stopCancellations();
      _followCancellations();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _closeCancellations();
        _cancelled.value = null;
      });
    }
    if (old.me.uid != widget.me.uid || old.workspaceId != widget.workspaceId) {
      // L'ancienne n'est pas fermée : une fiche ouverte l'écoute peut-être encore.
      _seenRateGaps = _newSeenRateGaps();
    }
    if (old.me == widget.me) return;
    _refreshReminders();
    // Après l'image en cours : prévenir la page du livre pendant une
    // construction est interdit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _me.value = widget.me;
    });
  }

  /// Plus aucun livre : ferme tout ce qui est ouvert par-dessus la coquille,
  /// montants compris.
  void _closeAbove() {
    final route = _route;
    if (!mounted || route == null || !route.isActive) return;
    _navigator.popUntil((r) => r == route);
  }

  @override
  void dispose() {
    // Session finie (révocation, déconnexion) : rien de ce que la coquille a
    // ouvert par-dessus (livre, saisie, dialogue) ne doit rester affiché.
    final navigator = _navigator, route = _route, messenger = _messenger;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _clearMessages(messenger);
      if (navigator.mounted && route != null && route.isActive) {
        navigator.popUntil((r) => r == route);
      }
    });
    _lifecycle.dispose();
    unawaited(_brandingSub?.cancel());
    unawaited(_outboxLinkSub?.cancel());
    unawaited(_outboxPendingSub?.cancel());
    _stopCancellations();
    _cancelled.dispose();
    _me.dispose();
    super.dispose();
  }

  /// Depuis l'accueil : un double appui n'ouvre pas deux fois le livre.
  void _openBook(Book book) {
    if (_route?.isCurrent ?? true) _pushBook(book);
  }

  /// Ouvre la fiche du reçu [id] par-dessus la page affichée.
  void _pushReceipt(String id) => unawaited(
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiptDetailPage(
          receiptId: id,
          member: _me,
          workspaceId: widget.workspaceId,
          receipts: widget.cash.receipts,
          verifications: widget.cash.verifications,
          organizations: widget.organizations,
          directory: widget.cash.directory,
          books: widget.cash.books,
          operations: widget.cash.operations,
          onOpenInvoice: (id) => unawaited(_openInvoice(id)),
          onOpenBook: _pushBook,
          link: widget.link,
          pendingWrites: widget.pendingWrites,
          now: widget.now,
        ),
      ),
    ),
  );

  void _pushBook(Book book) {
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => _BookScreen(
            initial: book,
            member: _me,
            workspaceId: widget.workspaceId,
            cash: widget.cash,
            onOpenReceipt: _pushReceipt,
            link: widget.link,
            pendingWrites: widget.pendingWrites,
            pickImage: widget.pickImage,
            pickDate: widget.pickDate,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  void _openSettings() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsPage(
            sections: [
              LockSection(
                uid: widget.me.uid,
                lock: widget.lock,
                biometrics: widget.biometrics,
              ),
              if (widget.reminders case final reminders?)
                ReminderSection(
                  uid: widget.me.uid,
                  reminders: reminders,
                  compute: () async {
                    if (mounted) await _computeReminders(force: true);
                  },
                ),
              if (widget.me.can(Permission.backup, widget.now()))
                BackupSection(onOpen: _pushBackup),
              if (widget.updates case final updates?)
                UpdateSection(
                  updates: updates,
                  link: widget.link,
                  pendingWrites: widget.pendingWrites,
                ),
              if (widget.crashes != null || _seesCrashes)
                CrashSection(
                  crashes: widget.crashes,
                  onOpen: _seesCrashes ? _pushCrashes : null,
                ),
            ],
            last: switch (widget.onDeleteAccount) {
              final onDelete? => DeleteAccountSection(
                onDelete: widget.me.role == Role.directeur ? null : onDelete,
              ),
              null => null,
            },
          ),
        ),
      ),
    );
  }

  bool get _seesCrashes =>
      widget.crashReports != null && widget.me.role == Role.directeur;

  void _pushCrashes() => unawaited(
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => CrashReportsPage(
          workspaceId: widget.workspaceId,
          reports: widget.crashReports!,
          members: () => widget.team.watchMembers(widget.workspaceId),
          now: widget.now,
        ),
      ),
    ),
  );

  void _pushBackup() => unawaited(
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => ValueListenableBuilder<Member>(
          valueListenable: _me,
          builder: (_, me, _) => BackupPage(
            me: me,
            workspaceId: widget.workspaceId,
            backups: widget.cash.backups,
            now: widget.now,
          ),
        ),
      ),
    ),
  );

  void _openReports() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => ReportPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              organizations: widget.organizations,
              pickDate: widget.pickDate,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openDebts() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => DebtsPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              organizations: widget.organizations,
              pickDate: widget.pickDate,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openAnalysis() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => AnalysisPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openBudgets() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => BudgetsPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openGoals() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => GoalsPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              pickDate: widget.pickDate,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openRecurrences([String? bookId]) {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => RecurrencesPage(
              me: me,
              workspaceId: widget.workspaceId,
              cash: widget.cash,
              pickDate: widget.pickDate,
              initialBookId: bookId,
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  void _openRefused(Outbox outbox) {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ValueListenableBuilder<Member>(
            valueListenable: _me,
            builder: (_, me, _) => RefusedEntriesPage(
              outbox: outbox,
              uid: me.uid,
              me: me,
              onOpenInvoice: (id) => unawaited(_openInvoice(id)),
              now: widget.now,
            ),
          ),
        ),
      ),
    );
  }

  /// Vrai pendant la recherche d'une facture à ouvrir.
  bool _findingInvoice = false;

  /// Ouvre la facture [docId] par-dessus la page affichée. Introuvable en
  /// 3 secondes, une barre le dit ; si la page a été quittée entre-temps, rien
  /// ne s'ouvre.
  Future<void> _openInvoice(String docId) async {
    if (_findingInvoice) return;
    if (!widget.me.hasAnyBook) {
      _messenger?.showSnackBar(
        const SnackBar(content: Text(_msgInvoiceNoBook)),
      );
      return;
    }
    final from = _topRoute();
    _findingInvoice = true;
    final Document? invoice;
    try {
      invoice = await _findDocument(docId);
    } finally {
      _findingInvoice = false;
    }
    if (!mounted || !(from?.isCurrent ?? true)) return;
    if (!widget.me.hasAnyBook) return;
    if (invoice == null) {
      _messenger?.showSnackBar(
        const SnackBar(content: Text(_msgInvoiceNotOpened)),
      );
      return;
    }
    unawaited(_pushDocument(invoice));
  }

  /// Depuis l'accueil : un double appui n'ouvre pas deux fois la facture.
  void _openDocument(Document document) {
    if (_route?.isCurrent ?? true) unawaited(_pushDocument(document));
  }

  Future<void> _pushDocument(Document document) => _navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => DocumentDetailPage(
        document: document,
        member: _me,
        workspaceId: widget.workspaceId,
        documents: widget.cash.documents,
        directory: widget.cash.directory,
        organizations: widget.organizations,
        payments: widget.cash.payments,
        books: widget.cash.books,
        rates: widget.cash.rates,
        receipts: widget.cash.receipts,
        verifications: widget.cash.verifications,
        onOpenBook: _pushBook,
        seenRateGaps: _seenRateGaps,
        pickDate: widget.pickDate,
        link: widget.link,
        pendingWrites: widget.pendingWrites,
        now: widget.now,
      ),
    ),
  );

  /// Ouvre la fiche du tiers [client] par-dessus le répertoire.
  void _pushParty(Client client) => unawaited(
    _navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => PartyPage(
          client: client,
          member: _me,
          workspaceId: widget.workspaceId,
          cash: widget.cash,
          onOpenDocument: _pushDocument,
          pickDate: widget.pickDate,
          now: widget.now,
        ),
      ),
    ),
  );

  /// Page affichée, que cette coquille ou une page posée dessus l'ait ouverte.
  Route<Object?>? _topRoute() {
    Route<Object?>? top;
    _navigator.popUntil((r) {
      top = r;
      return true;
    });
    return top;
  }

  /// Le document [id], du cache ou du serveur ; `null` si le serveur confirme
  /// son absence ou si rien n'arrive en 3 secondes.
  Future<Document?> _findDocument(String id) async {
    final found = Completer<Document?>();
    final sub = widget.cash.documents.watchOne(widget.workspaceId, id).listen((
      l,
    ) {
      final absent = l.value == null && !l.fromCache && !l.incomplete;
      if (!found.isCompleted && (l.value != null || absent)) {
        found.complete(l.value);
      }
    }, onError: (Object _) {});
    try {
      return await found.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => null,
      );
    } finally {
      unawaited(sub.cancel());
    }
  }

  void _openRefusedDocuments() {
    if (!(_route?.isCurrent ?? true)) return;
    unawaited(
      _navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => RefusedDocumentsPage(
            outbox: _docOutbox,
            member: _me,
            workspaceId: widget.workspaceId,
            documents: widget.cash.documents,
            directory: widget.cash.directory,
            organizations: widget.organizations,
            pickDate: widget.pickDate,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  /// Icône d'une entrée ; celle des documents porte le nombre de refus, celle de
  /// l'accueil les paiements annulés à voir. Les retards n'y sont pas : souvent
  /// durables, ils la laisseraient toujours allumée.
  Widget _icon(_Dest d, IconData icon) => switch (d) {
    _Dest.home => _homeIcon(icon),
    _Dest.documents => _documentsIcon(icon),
    _ => Icon(icon),
  };

  Widget _homeIcon(IconData icon) {
    final n = _unseenCancellations;
    if (n == 0) return Icon(icon);
    final capped = cancellationsCapped(_cancelled.value);
    return Badge(
      key: const Key('nav-home-badge'),
      label: Text(
        capped ? '$n+' : '$n',
        semanticsLabel: cancelledToSeeText(n, capped: capped),
      ),
      child: Icon(icon),
    );
  }

  Widget _documentsIcon(IconData icon) => StreamBuilder<int>(
    stream: _refusedDocuments,
    builder: (context, snap) {
      final n = snap.data ?? 0;
      return Badge(
        key: const Key('refused-documents-badge'),
        isLabelVisible: n > 0,
        label: Text(
          '$n',
          semanticsLabel: n == 1
              ? '1 document refusé ou illisible'
              : '$n documents refusés ou illisibles',
        ),
        child: Icon(icon),
      );
    },
  );

  /// Vrai du premier appui sur « Se déconnecter » jusqu'à la décision.
  bool _signingOut = false;

  /// La déconnexion efface les données de l'appareil : s'il y reste peut-être
  /// des écritures non envoyées, on demande d'abord.
  Future<void> _signOut() async {
    if (_signingOut) return;
    _signingOut = true;
    try {
      final leave = await confirmSignOut(
        context,
        cash: widget.cash,
        waitForPendingWrites: widget.waitForPendingWrites,
        uid: widget.me.uid,
        workspaceId: widget.workspaceId,
      );
      if (!leave || !mounted) return;
      _clearMessages(_messenger);
      widget.onSignOut();
    } finally {
      _signingOut = false;
    }
  }

  List<_Dest> _destinations() {
    final now = widget.now();
    return [
      _Dest.home,
      if (widget.me.can(Permission.viewBooks, now) && widget.me.hasAnyBook)
        _Dest.documents,
      if (widget.me.can(Permission.manageTeam, now)) _Dest.team,
      if (widget.me.can(Permission.viewOrganization, now)) _Dest.organization,
      if (widget.me.can(Permission.viewAudit, now)) _Dest.audit,
    ];
  }

  Widget _page(_Dest dest) {
    switch (dest) {
      case _Dest.home:
        return _Home(
          me: widget.me,
          member: _me,
          workspaceId: widget.workspaceId,
          cash: widget.cash,
          onOpenBook: _openBook,
          unseenCancellations: _unseenCancellations,
          cancellationsUnavailable:
              _seen != null &&
              (_cancelledFailed || (_cancelled.value?.skipped ?? 0) > 0),
          cancellationsCapped: cancellationsCapped(_cancelled.value),
          seenRateGaps: _seenRateGaps,
          onOpenCancellations: _openCancellations,
          onOpenReports: _openReports,
          onOpenDebts: _openDebts,
          onOpenAnalysis: _openAnalysis,
          onOpenBudgets: _openBudgets,
          onOpenGoals: _openGoals,
          onOpenRecurrences: _openRecurrences,
          onOpenDocuments: () => setState(() => _selected = _Dest.documents),
          onOpenInvoice: _openDocument,
          onPushInvoice: _pushDocument,
          now: widget.now,
        );
      case _Dest.documents:
        return DocumentsPage(
          me: widget.me,
          workspaceId: widget.workspaceId,
          documents: widget.cash.documents,
          directory: widget.cash.directory,
          organizations: widget.organizations,
          payments: widget.cash.payments,
          books: widget.cash.books,
          rates: widget.cash.rates,
          receipts: widget.cash.receipts,
          verifications: widget.cash.verifications,
          operations: widget.cash.operations,
          onOpenInvoice: (id) => unawaited(_openInvoice(id)),
          onOpenBook: _pushBook,
          onOpenClient: _pushParty,
          seenRateGaps: _seenRateGaps,
          pickDate: widget.pickDate,
          newAction: _newDocument,
          link: widget.link,
          pendingWrites: widget.pendingWrites,
          now: widget.now,
        );
      case _Dest.team:
        return TeamPage(
          me: widget.me,
          team: widget.team,
          workspaces: widget.workspaces,
          workspaceId: widget.workspaceId,
          books: widget.cash.books,
          pickDate: widget.pickDate,
        );
      case _Dest.organization:
        return OrganizationPage(
          me: widget.me,
          repo: widget.organizations,
          publicProfiles: widget.cash.publicProfiles,
          workspaceId: widget.workspaceId,
          pickImage: widget.pickImage,
        );
      case _Dest.audit:
        return AuditPage(
          workspaceId: widget.workspaceId,
          audit: widget.cash.audit,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final destinations = _destinations();
    // Un droit retiré pendant l'affichage ramène à l'accueil.
    final selected = destinations.contains(_selected) ? _selected : _Dest.home;
    final index = destinations.indexOf(selected);
    void select(int i) => setState(() => _selected = destinations[i]);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Une seule entrée : pas de barre de navigation.
        final hasNav = destinations.length > 1;
        final wide = hasNav && constraints.maxWidth >= _wideLayout;
        final page = KeyedSubtree(
          key: ValueKey(selected),
          child: _page(selected),
        );
        return AppShortcuts(
          onNew: () => _newDocument.run?.call(),
          child: Scaffold(
            appBar: AppBar(
              title: Row(
                children: [
                  // Large : le logo est dans la barre latérale.
                  if (!wide) ...[
                    BrandLogo(size: 32, organizationLogoBytes: _orgLogo),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Text(
                      selected.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined),
                  tooltip: 'Réglages',
                ),
                // Fenêtre étroite : le libellé couperait le titre de l'onglet.
                if (constraints.maxWidth < _wideLayout)
                  IconButton(
                    onPressed: _signOut,
                    icon: const Icon(Icons.logout),
                    tooltip: 'Se déconnecter',
                  )
                else
                  TextButton.icon(
                    onPressed: _signOut,
                    icon: const Icon(Icons.logout),
                    label: const Text('Se déconnecter'),
                  ),
              ],
            ),
            body: Column(
              children: [
                ConnectionBanner(link: _link, pendingWrites: _pending),
                if (widget.cash.outbox case final outbox?)
                  RefusedEntriesBanner(
                    outbox: outbox,
                    uid: widget.me.uid,
                    onOpen: () => _openRefused(outbox),
                  ),
                VolatileDocumentsBanner(
                  outbox: _docOutbox,
                  uid: widget.me.uid,
                  workspaceId: widget.workspaceId,
                  onOpen: _openRefusedDocuments,
                ),
                RefusedDocumentsBanner(
                  outbox: _docOutbox,
                  uid: widget.me.uid,
                  workspaceId: widget.workspaceId,
                  onOpen: _openRefusedDocuments,
                ),
                if (selected == _Dest.home)
                  if (widget.updates case final updates?)
                    UpdateBanner(
                      updates: updates,
                      link: widget.link,
                      pendingWrites: widget.pendingWrites,
                    ),
                Expanded(
                  child: wide
                      ? Row(
                          children: [
                            NavigationRail(
                              selectedIndex: index,
                              onDestinationSelected: select,
                              labelType: NavigationRailLabelType.all,
                              leading: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: BrandLogo(
                                  size: 48,
                                  organizationLogoBytes: _orgLogo,
                                ),
                              ),
                              // Téléphone couché : les entrées défilent.
                              scrollable: true,
                              destinations: [
                                for (final d in destinations)
                                  NavigationRailDestination(
                                    icon: _icon(d, d.icon),
                                    selectedIcon: _icon(d, d.selectedIcon),
                                    label: Text(d.label),
                                  ),
                              ],
                            ),
                            const VerticalDivider(width: 1),
                            Expanded(child: page),
                          ],
                        )
                      : page,
                ),
              ],
            ),
            bottomNavigationBar: wide || !hasNav
                ? null
                : NavigationBar(
                    selectedIndex: index,
                    onDestinationSelected: select,
                    destinations: [
                      for (final d in destinations)
                        NavigationDestination(
                          icon: _icon(d, d.icon),
                          selectedIcon: _icon(d, d.selectedIcon),
                          label: d.label,
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

/// Accueil : taux du jour et avis d'intérim, puis ce que les livres du membre
/// lui ouvrent, ou la raison pour laquelle il ne voit rien.
class _Home extends StatelessWidget {
  const _Home({
    required this.me,
    required this.member,
    required this.workspaceId,
    required this.cash,
    required this.onOpenBook,
    required this.unseenCancellations,
    required this.cancellationsUnavailable,
    required this.cancellationsCapped,
    required this.seenRateGaps,
    required this.onOpenCancellations,
    required this.onOpenReports,
    required this.onOpenDebts,
    required this.onOpenAnalysis,
    required this.onOpenBudgets,
    required this.onOpenGoals,
    required this.onOpenRecurrences,
    required this.onOpenDocuments,
    required this.onOpenInvoice,
    required this.onPushInvoice,
    required this.now,
  });

  final Member me;

  /// La même fiche, à jour, pour une page posée sur l'accueil.
  final ValueListenable<Member> member;
  final String workspaceId;
  final CashServices cash;
  final void Function(Book) onOpenBook;
  final int unseenCancellations;
  final bool cancellationsUnavailable, cancellationsCapped;
  final SeenRateGaps seenRateGaps;
  final VoidCallback onOpenCancellations, onOpenReports, onOpenDocuments;
  final VoidCallback onOpenDebts;
  final VoidCallback onOpenAnalysis;
  final VoidCallback onOpenBudgets;
  final VoidCallback onOpenGoals;

  /// Ouvre les récurrences, sur le livre donné s'il y en a un.
  final void Function([String? bookId]) onOpenRecurrences;

  /// Ouvre une facture depuis l'accueil, ou depuis une page posée dessus.
  final void Function(Document) onOpenInvoice, onPushInvoice;
  final DateTime Function() now;

  /// Saisies de l'intérim que le serveur peut encore accepter, et jusqu'à
  /// quand ; `null` s'il n'y en a pas ou si le délai est passé. Dit après la
  /// fin de la période, ou dès son début si le délai est de 0 jour : ce qui
  /// attend encore à la fin serait perdu.
  String? _unsentNotice() {
    if (me.role != Role.caissierInterim) return null;
    final since = me.graceDays == 0 ? me.interimFrom : me.interimUntil;
    final deadline = me.interimSyncDeadline;
    if (since == null || deadline == null) return null;
    final today = now();
    if (today.isBefore(since) || !today.isBefore(deadline)) return null;
    final n = [
      for (final e in cash.outbox?.pending ?? const <OutboxEntry>[])
        if (e.byUid == me.uid &&
            me.interimActiveAt(
              DateTime.fromMillisecondsSinceEpoch(e.firedAtMs, isUtc: true),
            ))
          e,
    ].length;
    if (n == 0) return null;
    // Un instant, pas un jour stocké : il se lit à l'heure de l'appareil, comme
    // la période dans « Équipe ».
    final day = formatDay(deadline.toLocal());
    final what = n == 1
        ? "1 saisie de votre intérim attend l'envoi."
        : "$n saisies de votre intérim attendent l'envoi.";
    return '$what Connectez-vous avant le $day.';
  }

  @override
  Widget build(BuildContext context) {
    final readOnly =
        me.role == Role.caissierInterim && !me.interimActiveAt(now());
    final unsent = _unsentNotice();
    return Column(
      children: [
        _RateHeader(
          me: me,
          workspaceId: workspaceId,
          rates: cash.rates,
          now: now,
        ),
        if (readOnly || unsent != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              unsent ??
                  "Votre période d'intérim n'est pas en cours : "
                      'vous êtes en lecture seule.',
              textAlign: TextAlign.center,
            ),
          ),
        Expanded(
          child: me.hasAnyBook
              ? _HomeBooks(
                  me: me,
                  member: member,
                  workspaceId: workspaceId,
                  cash: cash,
                  onOpenBook: onOpenBook,
                  unseenCancellations: unseenCancellations,
                  cancellationsUnavailable: cancellationsUnavailable,
                  cancellationsCapped: cancellationsCapped,
                  seenRateGaps: seenRateGaps,
                  onOpenCancellations: onOpenCancellations,
                  onOpenReports: onOpenReports,
                  onOpenDebts: onOpenDebts,
                  onOpenAnalysis: onOpenAnalysis,
                  onOpenBudgets: onOpenBudgets,
                  onOpenGoals: onOpenGoals,
                  onOpenRecurrences: onOpenRecurrences,
                  onOpenDocuments: onOpenDocuments,
                  onOpenInvoice: onOpenInvoice,
                  onPushInvoice: onPushInvoice,
                  now: now,
                )
              : const NoBookNotice(),
        ),
      ],
    );
  }
}

/// Soldes, factures et alertes, puis les livres du membre. Monté seulement s'il
/// a un livre : sans lui, rien de tout cela n'est demandé au serveur. Il possède
/// les factures et leurs paiements, que « À encaisser » partage : la page se
/// pose dessus, et il reste monté.
class _HomeBooks extends StatefulWidget {
  const _HomeBooks({
    required this.me,
    required this.member,
    required this.workspaceId,
    required this.cash,
    required this.onOpenBook,
    required this.unseenCancellations,
    required this.cancellationsUnavailable,
    required this.cancellationsCapped,
    required this.seenRateGaps,
    required this.onOpenCancellations,
    required this.onOpenReports,
    required this.onOpenDebts,
    required this.onOpenAnalysis,
    required this.onOpenBudgets,
    required this.onOpenGoals,
    required this.onOpenRecurrences,
    required this.onOpenDocuments,
    required this.onOpenInvoice,
    required this.onPushInvoice,
    required this.now,
  });

  final Member me;

  /// La même fiche, à jour, pour une page posée sur l'accueil.
  final ValueListenable<Member> member;
  final String workspaceId;
  final CashServices cash;
  final void Function(Book) onOpenBook;
  final int unseenCancellations;
  final bool cancellationsUnavailable, cancellationsCapped;
  final SeenRateGaps seenRateGaps;
  final VoidCallback onOpenCancellations, onOpenReports, onOpenDocuments;
  final VoidCallback onOpenDebts;
  final VoidCallback onOpenAnalysis;
  final VoidCallback onOpenBudgets;
  final VoidCallback onOpenGoals;

  /// Ouvre les récurrences, sur le livre donné s'il y en a un.
  final void Function([String? bookId]) onOpenRecurrences;

  /// Ouvre une facture depuis l'accueil, ou depuis une page posée dessus.
  final void Function(Document) onOpenInvoice, onPushInvoice;
  final DateTime Function() now;

  @override
  State<_HomeBooks> createState() => _HomeBooksState();
}

class _HomeBooksState extends State<_HomeBooks> {
  late InvoicesSource _invoices;

  /// Échéances à traiter, pour la pastille et les alertes ; `null` pour qui ne
  /// tient pas les récurrences : rien n'est alors demandé.
  DueRecurrences? _due;

  @override
  void initState() {
    super.initState();
    _invoices = _newInvoices();
    _due = _newDue();
  }

  DueRecurrences? _newDue() {
    if (!maySeeRecurrences(widget.me, widget.now())) return null;
    return DueRecurrences(
        books: widget.cash.books,
        recurrences: widget.cash.recurrences,
        workspaceId: widget.workspaceId,
        me: widget.me,
      )
      ..addListener(_redraw)
      ..start();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// Ouvrir la page refait aussi les lectures en erreur de la pastille.
  void _openRecurrences([String? bookId]) {
    _due?.retry();
    widget.onOpenRecurrences(bookId);
  }

  PilotageEntry _recurrencesEntry() {
    final due = _due?.at(
      dayStart(widget.now().toLocal()).millisecondsSinceEpoch,
    );
    return PilotageEntry(
      keyName: 'pilotage-recurrences',
      icon: Icons.event_repeat_outlined,
      label: 'Récurrences',
      badge: due?.count ?? 0,
      badgeAtLeast: due?.more ?? false,
      note: due == null || !due.answered || due.sure
          ? null
          : 'Échéances à confirmer',
      onOpen: _openRecurrences,
    );
  }

  @override
  void didUpdateWidget(_HomeBooks old) {
    super.didUpdateWidget(old);
    if (old.cash != widget.cash ||
        old.workspaceId != widget.workspaceId ||
        old.me.uid != widget.me.uid ||
        old.me.role != widget.me.role ||
        !listEquals(old.me.bookIds, widget.me.bookIds)) {
      _due?.dispose();
      _due = _newDue();
    }
    if (old.cash.documents != widget.cash.documents ||
        old.cash.payments != widget.cash.payments ||
        old.workspaceId != widget.workspaceId) {
      _invoices.dispose();
      _invoices = _newInvoices();
    } else if (old.seenRateGaps != widget.seenRateGaps) {
      _keepRateGaps();
    }
  }

  @override
  void dispose() {
    _due?.dispose();
    _invoices.dispose();
    super.dispose();
  }

  InvoicesSource _newInvoices() =>
      InvoicesSource(
          documents: widget.cash.documents,
          payments: widget.cash.payments,
          workspaceId: widget.workspaceId,
        )
        ..addListener(_keepRateGaps)
        ..start();

  /// Garde les écarts vus dont le paiement est encore là. Sur une liste venue du
  /// cache ou non confirmée, rien n'est fait. La limite de 150 documents, elle,
  /// n'arrête rien : la marque d'un paiement au-delà des documents chargés
  /// s'efface après 30 jours, et son écart est de nouveau à examiner si « Voir
  /// plus » le recharge. C'est accepté : l'alerte revient, elle ne se perd pas.
  void _keepRateGaps() {
    final snapshot = _invoices.snapshot;
    if (snapshot.documentsUncertain || !snapshot.paymentsConfirmed) return;
    unawaited(
      widget.seenRateGaps.keepAlive([
        for (final paid in snapshot.byDoc.values)
          for (final p in paid)
            if (rateGapOf(p) != null) p.id,
      ], widget.now()),
    );
  }

  void _openReceivables() {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ReceivablesPage(
            invoices: _invoices,
            onOpen: widget.onPushInvoice,
            now: widget.now,
          ),
        ),
      ),
    );
  }

  void _openReview({bool showSeen = false}) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => InvoicesToReviewPage(
            invoices: _invoices,
            member: widget.member,
            seenRateGaps: widget.seenRateGaps,
            onOpen: widget.onPushInvoice,
            now: widget.now,
            showSeen: showSeen,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _HomeBooks(:me, :workspaceId, :cash, :now) = widget;
    return BooksPage(
      me: me,
      workspaceId: workspaceId,
      books: cash.books,
      transfers: cash.transfers,
      rates: cash.rates,
      alertSettings: cash.alertSettings,
      onOpenBook: widget.onOpenBook,
      now: now,
      summary: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DashboardPanel(
            invoices: _invoices,
            me: me,
            workspaceId: workspaceId,
            cash: cash,
            unseenCancellations: widget.unseenCancellations,
            cancellationsUnavailable: widget.cancellationsUnavailable,
            cancellationsCapped: widget.cancellationsCapped,
            seenRateGaps: widget.seenRateGaps,
            due: _due,
            onOpenCancellations: widget.onOpenCancellations,
            onOpenReceivables: _openReceivables,
            onOpenDocuments: widget.onOpenDocuments,
            onOpenReview: _openReview,
            onOpenInvoice: widget.onOpenInvoice,
            onOpenBook: widget.onOpenBook,
            onOpenRecurrences: (b) => _openRecurrences(b.id),
            now: now,
          ),
          PilotagePanel(
            entries: [
              if (me.can(Permission.exportReports, now()))
                PilotageEntry(
                  keyName: 'pilotage-reports',
                  icon: Icons.summarize_outlined,
                  label: 'Rapports',
                  onOpen: widget.onOpenReports,
                ),
              if (maySeeAnalysis(me, now()))
                PilotageEntry(
                  keyName: 'pilotage-analysis',
                  icon: Icons.bar_chart,
                  label: 'Analyse',
                  onOpen: widget.onOpenAnalysis,
                ),
              if (maySeeDebts(me, now()))
                PilotageEntry(
                  keyName: 'pilotage-debts',
                  icon: Icons.handshake_outlined,
                  label: 'Dettes et créances',
                  onOpen: widget.onOpenDebts,
                ),
              if (maySeeBudgets(me, now()))
                PilotageEntry(
                  keyName: 'pilotage-budgets',
                  icon: Icons.savings_outlined,
                  label: 'Budgets',
                  onOpen: widget.onOpenBudgets,
                ),
              if (maySeeGoals(me, now()))
                PilotageEntry(
                  keyName: 'pilotage-goals',
                  icon: Icons.flag_outlined,
                  label: 'Objectifs',
                  onOpen: widget.onOpenGoals,
                ),
              if (maySeeRecurrences(me, now())) _recurrencesEntry(),
            ],
          ),
        ],
      ),
    );
  }
}

/// Taux du jour en tête de page. Garde un seul abonnement au taux d'une
/// reconstruction à l'autre.
class _RateHeader extends StatefulWidget {
  const _RateHeader({
    required this.me,
    required this.workspaceId,
    required this.rates,
    required this.now,
  });

  final Member me;
  final String workspaceId;
  final RateRepository rates;
  final DateTime Function() now;

  @override
  State<_RateHeader> createState() => _RateHeaderState();
}

class _RateHeaderState extends State<_RateHeader> {
  late Stream<Loaded<ExchangeRate?>> _current;

  void _subscribe() =>
      _current = widget.rates.watchCurrentLoaded(widget.workspaceId);

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(_RateHeader old) {
    super.didUpdateWidget(old);
    if (old.rates != widget.rates || old.workspaceId != widget.workspaceId) {
      _subscribe();
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Center(
        heightFactor: 1,
        child: RateBadge(
          current: _current,
          canEdit: widget.me.can(Permission.setExchangeRate, widget.now()),
          onEdit: () => showRateSheet(
            context,
            rates: widget.rates,
            workspaceId: widget.workspaceId,
            me: widget.me,
            now: widget.now,
          ),
        ),
      ),
    ),
  );
}

/// Page d'un livre ouverte depuis l'accueil. Suit le livre et la fiche du
/// membre ; se ferme si le livre ne lui est plus accessible.
class _BookScreen extends StatefulWidget {
  const _BookScreen({
    required this.initial,
    required this.member,
    required this.workspaceId,
    required this.cash,
    required this.onOpenReceipt,
    required this.link,
    required this.pendingWrites,
    required this.pickImage,
    required this.pickDate,
    required this.now,
  });

  final Book initial;
  final ValueListenable<Member> member;
  final String workspaceId;
  final CashServices cash;
  final void Function(String receiptId) onOpenReceipt;
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;
  final PickImage? pickImage;
  final PickDate? pickDate;
  final DateTime Function() now;

  @override
  State<_BookScreen> createState() => _BookScreenState();
}

class _BookScreenState extends State<_BookScreen> {
  late final Stream<LinkState> _link = widget.link();
  late final Stream<int> _pending = widget.pendingWrites();
  late Book _book = widget.initial;
  final _newEntry = NewAction();
  late Member _me = widget.member.value;
  StreamSubscription<Loaded<List<Book>>>? _sub;

  @override
  void initState() {
    super.initState();
    widget.member.addListener(_onMember);
    _subscribe();
  }

  @override
  void dispose() {
    widget.member.removeListener(_onMember);
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _subscribe() {
    unawaited(_sub?.cancel());
    _sub = widget.cash.books
        .watchBooksLoaded(widget.workspaceId, _me)
        .listen(_onBooks, onError: (Object _) => _close());
  }

  void _onMember() {
    final old = _me;
    setState(() => _me = widget.member.value);
    // `watchBooks` prend un instantané du membre.
    if (old.uid != _me.uid ||
        old.role != _me.role ||
        !listEquals(old.bookIds, _me.bookIds)) {
      _subscribe();
    }
  }

  void _onBooks(Loaded<List<Book>> books) {
    if (!mounted) return;
    for (final b in books.value) {
      if (b.id == _book.id) {
        setState(() => _book = b);
        return;
      }
    }
    // Absent du cache n'est pas « retiré » : on attend la réponse du serveur.
    final granted =
        _me.role == Role.directeur || _me.bookIds.contains(_book.id);
    if (books.fromCache && granted) return;
    _close();
  }

  /// Ferme la page et tout ce qu'elle a ouvert, une seule fois.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(const SnackBar(content: Text(_msgBookGone)));
  }

  @override
  Widget build(BuildContext context) {
    return AppShortcuts(
      onNew: () => _newEntry.run?.call(),
      child: Scaffold(
        appBar: AppBar(title: Text(_book.name)),
        body: Column(
          children: [
            ConnectionBanner(link: _link, pendingWrites: _pending),
            _RateHeader(
              me: _me,
              workspaceId: widget.workspaceId,
              rates: widget.cash.rates,
              now: widget.now,
            ),
            Expanded(
              child: BookPage(
                book: _book,
                me: _me,
                workspaceId: widget.workspaceId,
                books: widget.cash.books,
                operations: widget.cash.operations,
                transfers: widget.cash.transfers,
                closures: widget.cash.closures,
                rates: widget.cash.rates,
                receipts: widget.cash.receipts,
                debts: widget.cash.debts,
                onOpenReceipt: widget.onOpenReceipt,
                newAction: _newEntry,
                pickImage: widget.pickImage,
                pickDate: widget.pickDate,
                now: widget.now,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
