import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/operation_repository.dart' show isServerUnreachable;
import '../data/book_repository.dart';
import '../data/loaded.dart';
import '../data/team_repository.dart';
import '../data/workspace_repository.dart';
import '../domain/invite.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'discard_dialog.dart';
import 'team_books_sheet.dart';

const _msgGeneric = 'Une erreur est survenue. Réessayez.';
const _msgOffline =
    'Cette action demande une connexion. Vérifiez la fiche avant de réessayer.';
const _msgDirector = 'Le Directeur ne peut pas être modifié.';
const _msgEmail = 'Saisissez une adresse e-mail valide.';
const _msgDatesRequired =
    "Choisissez les dates de début et de fin de l'intérim.";
const _msgDatesOrder = "La fin de l'intérim doit suivre son début.";
const _msgGrace = 'Entrez un nombre de jours de 0 à $maxInterimGraceDays.';
const _helpGrace =
    'Jours laissés après la fin pour envoyer les saisies faites hors ligne, '
    'de 0 à $maxInterimGraceDays.';
const _msgTeamUnavailable = "L'équipe est indisponible pour le moment.";

/// Choisit une date ; renvoie null si l'utilisateur annule.
typedef PickDate = Future<DateTime?> Function(
  BuildContext context, {
  required DateTime initial,
  required String help,
});

/// Bornes du sélecteur : d'un an avant à trois ans après aujourd'hui,
/// élargies pour toujours contenir `initial` (une période ancienne reste
/// modifiable sans erreur du sélecteur).
(DateTime, DateTime) datePickerBounds(DateTime initial, DateTime today) {
  final day = DateTime(initial.year, initial.month, initial.day);
  var first = DateTime(today.year - 1);
  var last = DateTime(today.year + 3);
  if (day.isBefore(first)) first = day;
  if (day.isAfter(last)) last = day;
  return (first, last);
}

/// Sélecteur de date du système (jour seul, minuit heure locale).
Future<DateTime?> pickDateWithDialog(
  BuildContext context, {
  required DateTime initial,
  required String help,
}) {
  final (first, last) = datePickerBounds(initial, DateTime.now());
  return showDatePicker(
    context: context,
    initialDate: DateTime(initial.year, initial.month, initial.day),
    firstDate: first,
    lastDate: last,
    helpText: help,
  );
}

String _date(DateTime d) {
  final l = d.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(l.day)}/${two(l.month)}/${l.year}';
}

/// Période d'un intérim et, si [graceDays] est donné, jusqu'à quand envoyer.
String _period(DateTime? from, DateTime? until, {int? graceDays}) {
  if (from == null || until == null) return 'Période non définie';
  return [
    'Intérim du ${_date(from)} au ${_date(until)} (non inclus)',
    if (graceDays != null) 'Envoi possible ${graceText(graceDays)}',
  ].join(' · ');
}

/// Délai d'envoi saisi, ou `null` s'il n'est pas permis.
int? _parseGrace(String text) {
  final days = int.tryParse(text);
  return days == null || days < 0 || days > maxInterimGraceDays ? null : days;
}

/// Champ du délai d'envoi, en jours : chiffres seulement.
class _GraceField extends StatelessWidget {
  const _GraceField({
    required this.controller,
    required this.fieldKey,
    this.error,
    this.onSubmitted,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String? error;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    keyboardType: TextInputType.number,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    decoration: InputDecoration(
      labelText: "Délai d'envoi (jours)",
      helperText: _helpGrace,
      helperMaxLines: 6,
      errorText: error,
      errorMaxLines: 4,
    ),
    onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
  );
}

/// Demande le délai d'envoi d'un intérim ; rend `null` si annulé.
class _GraceDialog extends StatefulWidget {
  const _GraceDialog({required this.initial});

  final int initial;

  @override
  State<_GraceDialog> createState() => _GraceDialogState();
}

class _GraceDialogState extends State<_GraceDialog> {
  late final _days = TextEditingController(text: '${widget.initial}');
  String? _error;

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  void _save() {
    final days = _parseGrace(_days.text);
    if (days == null) {
      setState(() => _error = _msgGrace);
      return;
    }
    Navigator.of(context).pop(days);
  }

  @override
  Widget build(BuildContext context) => DiscardGuard(
    dirty: () => _days.text != '${widget.initial}',
    child: AlertDialog(
      scrollable: true,
      title: const Text("Délai d'envoi"),
      content: _GraceField(
        fieldKey: const Key('interim-grace'),
        controller: _days,
        error: _error,
        onSubmitted: _save,
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('interim-grace-ok'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _save,
          child: const Text('Enregistrer'),
        ),
      ],
    ),
  );
}

const _grantable = [Role.chargeFinances, Role.caissier, Role.caissierInterim];

/// Équipe de la radio (Directeur seulement) : membres, rôles, révocation,
/// période d'intérim, et invitations.
class TeamPage extends StatefulWidget {
  const TeamPage({
    required this.me,
    required this.team,
    required this.workspaces,
    required this.workspaceId,
    required this.books,
    this.pickDate,
    super.key,
  });

  final Member me;
  final TeamRepository team;
  final WorkspaceRepository workspaces;
  final String workspaceId;
  final BookRepository books;
  final PickDate? pickDate;

  @override
  State<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends State<TeamPage> {
  late Stream<Loaded<List<Member>>> _members;

  final _email = TextEditingController();
  final _inviteGrace = TextEditingController(
    text: '${interimSyncGrace.inDays}',
  );
  Role _inviteRole = Role.caissier;
  DateTime? _inviteFrom, _inviteUntil;
  bool _inviting = false;
  String? _inviteError;
  String? _code;

  late Stream<List<Invite>> _invites;

  /// Membres dont une action est en cours (boutons désactivés).
  final Set<String> _busy = {};

  /// Une seule feuille d'accès aux livres à la fois (pas de double appui).
  bool _booksSheetOpen = false;

  void _subscribe() {
    _members = widget.team.watchMembersLoaded(widget.workspaceId);
    _invites = widget.workspaces.watchPendingInvites(widget.workspaceId);
  }

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(TeamPage old) {
    super.didUpdateWidget(old);
    if (old.team != widget.team ||
        old.workspaces != widget.workspaces ||
        old.workspaceId != widget.workspaceId) {
      _subscribe();
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _inviteGrace.dispose();
    super.dispose();
  }

  PickDate get _pick => widget.pickDate ?? pickDateWithDialog;

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// Exécute une action sur un membre ; ses boutons restent désactivés tant
  /// qu'elle dure (pas de double appui).
  Future<void> _run(String uid, Future<void> Function() action) async {
    if (_busy.contains(uid)) return;
    setState(() => _busy.add(uid));
    try {
      await action();
    } on CannotModifyDirector {
      _snack(_msgDirector);
    } catch (e) {
      _snack(isServerUnreachable(e) ? _msgOffline : _msgGeneric);
    } finally {
      if (mounted) setState(() => _busy.remove(uid));
    }
  }

  /// Boîte de confirmation ; vrai si l'utilisateur confirme.
  Future<bool> _confirm({
    required String title,
    required String body,
    required String cancel,
    required String confirm,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _revoke(Member m) async {
    if (_busy.contains(m.uid)) return;
    final ok = await _confirm(
      title: "Retirer l'accès de ${m.displayName} ?",
      body:
          'Son appareil sera déconnecté et ses données locales effacées. Les '
          'invitations encore en attente à son adresse seront annulées.',
      cancel: 'Annuler',
      confirm: 'Retirer',
    );
    if (!ok || !mounted) return;
    await _run(m.uid, () => widget.team.revoke(widget.workspaceId, m.uid));
  }

  Future<void> _cancelInvite(Invite invite) async {
    final ok = await _confirm(
      title: "Annuler l'invitation de ${invite.email} ?",
      body: 'Le code ne pourra plus servir.',
      cancel: 'Non',
      confirm: "Annuler l'invitation",
    );
    if (!ok || !mounted) return;
    try {
      await widget.workspaces.cancelInvite(widget.workspaceId, invite.code);
    } catch (_) {
      _snack(_msgGeneric);
    }
  }

  /// Demande le début, la fin, puis le délai d'envoi ; null si annulé ou si
  /// l'ordre est faux.
  Future<(DateTime, DateTime, int)?> _askPeriod(
    DateTime? from,
    DateTime? until,
    int graceDays,
  ) async {
    final start = await _pick(
      context,
      initial: from?.toLocal() ?? DateTime.now(),
      help: "Début de l'intérim",
    );
    if (start == null || !mounted) return null;
    final end = await _pick(
      context,
      initial: until?.toLocal() ?? start.add(const Duration(days: 7)),
      help: "Fin de l'intérim (jour non inclus)",
    );
    if (end == null || !mounted) return null;
    if (!end.isAfter(start)) {
      _snack(_msgDatesOrder);
      return null;
    }
    final days = await showDialog<int>(
      context: context,
      builder: (_) => _GraceDialog(initial: graceDays),
    );
    if (days == null || !mounted) return null;
    return (start, end, days);
  }

  Future<void> _changeRole(Member m, Role role) async {
    if (role == m.role) return;
    if (role == Role.caissierInterim) {
      final period = await _askPeriod(null, null, interimSyncGrace.inDays);
      if (period == null) return;
      await _run(
        m.uid,
        () => widget.team.setInterim(
          widget.workspaceId,
          m.uid,
          period.$1,
          period.$2,
          graceDays: period.$3,
        ),
      );
    } else {
      await _run(
        m.uid,
        () => widget.team.setRole(widget.workspaceId, m.uid, role),
      );
    }
  }

  Future<void> _editPeriod(Member m) async {
    final period = await _askPeriod(m.interimFrom, m.interimUntil, m.graceDays);
    if (period == null) return;
    await _run(
      m.uid,
      () => widget.team.setInterimWindow(
        widget.workspaceId,
        m.uid,
        period.$1,
        period.$2,
        graceDays: period.$3,
      ),
    );
  }

  Future<void> _pickInvite(bool start) async {
    final current = start ? _inviteFrom : _inviteUntil;
    final picked = await _pick(
      context,
      initial: current ?? _inviteFrom ?? DateTime.now(),
      help: start ? "Début de l'intérim" : "Fin de l'intérim (jour non inclus)",
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        _inviteFrom = picked;
      } else {
        _inviteUntil = picked;
      }
    });
  }

  Future<void> _invite() async {
    if (_inviting) return;
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _inviteError = _msgEmail);
      return;
    }
    final interim = _inviteRole == Role.caissierInterim;
    final from = _inviteFrom, until = _inviteUntil;
    final grace = _parseGrace(_inviteGrace.text);
    if (interim) {
      if (from == null || until == null) {
        setState(() => _inviteError = _msgDatesRequired);
        return;
      }
      if (!until.isAfter(from)) {
        setState(() => _inviteError = _msgDatesOrder);
        return;
      }
      if (grace == null) {
        setState(() => _inviteError = _msgGrace);
        return;
      }
    }
    setState(() {
      _inviting = true;
      _inviteError = null;
      _code = null;
    });
    try {
      final invite = await widget.workspaces.createInvite(
        workspaceId: widget.workspaceId,
        createdByUid: widget.me.uid,
        email: email,
        role: _inviteRole,
        interimFrom: interim ? from : null,
        interimUntil: interim ? until : null,
        graceDays: interim ? grace! : interimSyncGrace.inDays,
      );
      if (!mounted) return;
      setState(() {
        _code = invite.code;
        _email.clear();
        _inviteFrom = null;
        _inviteUntil = null;
        _inviteGrace.text = '${interimSyncGrace.inDays}';
      });
    } catch (_) {
      if (mounted) setState(() => _inviteError = _msgGeneric);
    } finally {
      if (mounted) setState(() => _inviting = false);
    }
  }

  Future<void> _copy(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    _snack('Code copié.');
  }

  /// L'accès par livre se règle par le Directeur seulement : les règles de
  /// sécurité refusent `setAccess` à tout autre rôle.
  bool get _canEditBooks =>
      widget.me.role == Role.directeur &&
      widget.me.can(Permission.manageTeam, DateTime.now());

  Future<void> _editBooks(Member m, List<Member> all) async {
    if (_booksSheetOpen) return;
    _booksSheetOpen = true;
    try {
      await showBookAccessSheet(
        context,
        books: widget.books,
        workspaceId: widget.workspaceId,
        me: widget.me,
        member: m,
        others: copySources(all, m),
      );
    } finally {
      _booksSheetOpen = false;
    }
  }

  Widget _memberTile(Member m, List<Member> all) {
    final isDirector = m.role == Role.directeur;
    final revoked = m.status == MemberStatus.revoked;
    final busy = _busy.contains(m.uid);
    final details = [
      m.email,
      if (isDirector || revoked) m.role.labelFr,
      revoked ? 'Révoqué' : 'Actif',
      if (m.role == Role.caissierInterim)
        _period(
          m.interimFrom,
          m.interimUntil,
          // Révoqué, il n'envoie plus rien.
          graceDays: revoked ? null : m.graceDays,
        ),
    ].join(' · ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(m.displayName, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(details),
            if (!isDirector && !revoked) ...[
              const SizedBox(height: 4),
              Text(
                bookCountLabel(m.bookIds.toSet().length),
                key: Key('books-count-${m.uid}'),
              ),
            ],
            if (!isDirector) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!revoked)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 280),
                      child: DropdownButton<Role>(
                        isExpanded: true,
                        key: Key('role-${m.uid}'),
                        value: m.role,
                        items: [
                          for (final r in _grantable)
                            DropdownMenuItem(
                              value: r,
                              child: Text(
                                r.labelFr,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (r) {
                                if (r != null) _changeRole(m, r);
                              },
                      ),
                    ),
                  if (!revoked && _canEditBooks)
                    OutlinedButton(
                      key: Key('books-${m.uid}'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: busy ? null : () => _editBooks(m, all),
                      child: const Text('Livres'),
                    ),
                  if (!revoked && m.role == Role.caissierInterim)
                    OutlinedButton(
                      key: Key('interim-${m.uid}'),
                      onPressed: busy ? null : () => _editPeriod(m),
                      child: const Text('Modifier la période'),
                    ),
                  if (revoked)
                    OutlinedButton(
                      key: Key('restore-${m.uid}'),
                      onPressed: busy
                          ? null
                          : () => _run(
                              m.uid,
                              () => widget.team.restore(
                                widget.workspaceId,
                                m.uid,
                              ),
                            ),
                      child: const Text('Rétablir'),
                    )
                  else
                    OutlinedButton(
                      key: Key('revoke-${m.uid}'),
                      onPressed: busy ? null : () => _revoke(m),
                      child: const Text('Révoquer'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Invitation à l'adresse d'une personne qui a déjà une fiche : dite, car elle
  /// lui rendrait un accès après une révocation ou la fin d'un intérim.
  Widget _memberInviteWarning(Invite invite, List<Member> members) {
    final email = invite.email.toLowerCase();
    for (final m in members) {
      if (m.email.trim().toLowerCase() != email) continue;
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          "Attention : ${m.displayName} est déjà dans l'équipe. Ce code "
          'pourrait lui rendre un accès, même révoqué ou après la fin de son '
          "intérim. Annulez l'invitation si ce n'est pas voulu.",
          key: Key('invite-member-${invite.code}'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _pendingInvites(List<Member> members) {
    return StreamBuilder<List<Invite>>(
      stream: _invites,
      builder: (context, snap) {
        final Widget body;
        if (snap.hasError) {
          body = const Text('Invitations indisponibles pour le moment.');
        } else if (!snap.hasData) {
          body = const Center(child: CircularProgressIndicator());
        } else if (snap.data!.isEmpty) {
          body = const Text('Aucune invitation en attente.');
        } else {
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final i in snap.data!)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i.email,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [
                            i.role.labelFr,
                            if (i.role == Role.caissierInterim)
                              _period(
                                i.interimFrom,
                                i.interimUntil,
                                graceDays: i.graceDays,
                              ),
                            'Code : ${i.code}',
                          ].join(' · '),
                        ),
                        _memberInviteWarning(i, members),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 12,
                          children: [
                            TextButton.icon(
                              key: Key('copy-invite-${i.code}'),
                              onPressed: () => _copy(i.code),
                              icon: const Icon(Icons.copy),
                              label: const Text('Copier'),
                            ),
                            OutlinedButton(
                              key: Key('cancel-invite-${i.code}'),
                              onPressed: () => _cancelInvite(i),
                              child: const Text('Annuler'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Invitations en attente',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            body,
          ],
        );
      },
    );
  }

  Widget _inviteForm() {
    final interim = _inviteRole == Role.caissierInterim;
    final code = _code;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Inviter une personne',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('invite-email'),
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Adresse e-mail'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<Role>(
              isExpanded: true,
              key: const Key('invite-role'),
              initialValue: _inviteRole,
              decoration: const InputDecoration(labelText: 'Rôle'),
              items: [
                for (final r in _grantable)
                  DropdownMenuItem(
                    value: r,
                    child: Text(r.labelFr, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (r) {
                if (r != null) setState(() => _inviteRole = r);
              },
            ),
            if (interim) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    key: const Key('invite-from'),
                    onPressed: () => _pickInvite(true),
                    child: Text(
                      _inviteFrom == null
                          ? 'Début : à choisir'
                          : 'Début : ${_date(_inviteFrom!)}',
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('invite-until'),
                    onPressed: () => _pickInvite(false),
                    child: Text(
                      _inviteUntil == null
                          ? 'Fin (jour non inclus) : à choisir'
                          : 'Fin (jour non inclus) : ${_date(_inviteUntil!)}',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _GraceField(
                fieldKey: const Key('invite-grace'),
                controller: _inviteGrace,
              ),
            ],
            if (_inviteError != null) ...[
              const SizedBox(height: 12),
              Text(
                _inviteError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('invite-submit'),
              onPressed: _inviting ? null : _invite,
              child: const Text("Créer l'invitation"),
            ),
            if (code != null) ...[
              const SizedBox(height: 16),
              Text("Code d'invitation :"),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      code,
                      key: const Key('invite-code'),
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('copy-code'),
                    onPressed: () => _copy(code),
                    icon: const Icon(Icons.copy),
                    label: const Text('Copier'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                "Transmettez ce code à la personne invitée. Elle choisit "
                "« J'ai un code d'invitation » sur l'écran de connexion, puis "
                "le saisit avec son adresse e-mail. Une invitation plus "
                "ancienne à la même adresse ne marche plus.",
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Loaded<List<Member>>>(
      stream: _members,
      builder: (context, snap) {
        final Widget list;
        if (snap.hasError) {
          list = const Text(_msgTeamUnavailable);
        } else if (!snap.hasData) {
          list = const Center(child: CircularProgressIndicator());
        } else {
          final members = snap.data!.value;
          final skipped = snap.data!.skipped;
          list = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (skipped > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    skipped == 1
                        ? '1 fiche de membre illisible — liste incomplète'
                        : '$skipped fiches de membres illisibles — liste '
                              'incomplète',
                    key: const Key('skipped-members-notice'),
                  ),
                ),
              for (final m in members) _memberTile(m, members),
            ],
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Membres',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  list,
                  const SizedBox(height: 24),
                  _pendingInvites(snap.data?.value ?? const []),
                  const SizedBox(height: 24),
                  _inviteForm(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
