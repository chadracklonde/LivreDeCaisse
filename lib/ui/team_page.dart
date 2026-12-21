import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/team_repository.dart';
import '../data/workspace_repository.dart';
import '../domain/member.dart';
import '../domain/role.dart';

const _msgGeneric = 'Une erreur est survenue. Réessayez.';
const _msgDirector = 'Le Directeur ne peut pas être modifié.';
const _msgEmail = 'Saisissez une adresse e-mail valide.';
const _msgDatesRequired =
    "Choisissez les dates de début et de fin de l'intérim.";
const _msgDatesOrder = "La fin de l'intérim doit suivre son début.";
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

String _period(DateTime? from, DateTime? until) {
  if (from == null || until == null) return 'Période non définie';
  return 'Intérim du ${_date(from)} au ${_date(until)} (non inclus)';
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
    this.pickDate,
    super.key,
  });

  final Member me;
  final TeamRepository team;
  final WorkspaceRepository workspaces;
  final String workspaceId;
  final PickDate? pickDate;

  @override
  State<TeamPage> createState() => _TeamPageState();
}

class _TeamPageState extends State<TeamPage> {
  late Stream<List<Member>> _members;

  final _email = TextEditingController();
  Role _inviteRole = Role.caissier;
  DateTime? _inviteFrom, _inviteUntil;
  bool _inviting = false;
  String? _inviteError;
  String? _code;

  @override
  void initState() {
    super.initState();
    _members = widget.team.watchMembers(widget.workspaceId);
  }

  @override
  void didUpdateWidget(TeamPage old) {
    super.didUpdateWidget(old);
    if (old.team != widget.team || old.workspaceId != widget.workspaceId) {
      _members = widget.team.watchMembers(widget.workspaceId);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  PickDate get _pick => widget.pickDate ?? pickDateWithDialog;

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on CannotModifyDirector {
      _snack(_msgDirector);
    } catch (_) {
      _snack(_msgGeneric);
    }
  }

  /// Demande le début puis la fin ; null si annulé ou si l'ordre est faux.
  Future<(DateTime, DateTime)?> _askPeriod(
    DateTime? from,
    DateTime? until,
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
    if (end == null) return null;
    if (!end.isAfter(start)) {
      _snack(_msgDatesOrder);
      return null;
    }
    return (start, end);
  }

  Future<void> _changeRole(Member m, Role role) async {
    if (role == m.role) return;
    if (role == Role.caissierInterim) {
      final period = await _askPeriod(null, null);
      if (period == null) return;
      await _run(
        () => widget.team.setInterim(
          widget.workspaceId,
          m.uid,
          period.$1,
          period.$2,
        ),
      );
    } else {
      await _run(() => widget.team.setRole(widget.workspaceId, m.uid, role));
    }
  }

  Future<void> _editPeriod(Member m) async {
    final period = await _askPeriod(m.interimFrom, m.interimUntil);
    if (period == null) return;
    await _run(
      () => widget.team.setInterimWindow(
        widget.workspaceId,
        m.uid,
        period.$1,
        period.$2,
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
    if (interim) {
      if (from == null || until == null) {
        setState(() => _inviteError = _msgDatesRequired);
        return;
      }
      if (!until.isAfter(from)) {
        setState(() => _inviteError = _msgDatesOrder);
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
      );
      if (!mounted) return;
      setState(() {
        _code = invite.code;
        _email.clear();
        _inviteFrom = null;
        _inviteUntil = null;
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

  Widget _memberTile(Member m) {
    final isDirector = m.role == Role.directeur;
    final revoked = m.status == MemberStatus.revoked;
    final details = [
      m.email,
      if (isDirector || revoked) m.role.labelFr,
      revoked ? 'Révoqué' : 'Actif',
      if (m.role == Role.caissierInterim)
        _period(m.interimFrom, m.interimUntil),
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
            if (!isDirector) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!revoked)
                    DropdownButton<Role>(
                      key: Key('role-${m.uid}'),
                      value: m.role,
                      items: [
                        for (final r in _grantable)
                          DropdownMenuItem(value: r, child: Text(r.labelFr)),
                      ],
                      onChanged: (r) {
                        if (r != null) _changeRole(m, r);
                      },
                    ),
                  if (!revoked && m.role == Role.caissierInterim)
                    OutlinedButton(
                      key: Key('interim-${m.uid}'),
                      onPressed: () => _editPeriod(m),
                      child: const Text('Modifier la période'),
                    ),
                  if (revoked)
                    OutlinedButton(
                      key: Key('restore-${m.uid}'),
                      onPressed: () => _run(
                        () => widget.team.restore(widget.workspaceId, m.uid),
                      ),
                      child: const Text('Rétablir'),
                    )
                  else
                    OutlinedButton(
                      key: Key('revoke-${m.uid}'),
                      onPressed: () => _run(
                        () => widget.team.revoke(widget.workspaceId, m.uid),
                      ),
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
              key: const Key('invite-role'),
              initialValue: _inviteRole,
              decoration: const InputDecoration(labelText: 'Rôle'),
              items: [
                for (final r in _grantable)
                  DropdownMenuItem(value: r, child: Text(r.labelFr)),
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
                "le saisit avec son adresse e-mail.",
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Member>>(
      stream: _members,
      builder: (context, snap) {
        final Widget list;
        if (snap.hasError) {
          list = const Text(_msgTeamUnavailable);
        } else if (!snap.hasData) {
          list = const Center(child: CircularProgressIndicator());
        } else {
          list = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final m in snap.data!) _memberTile(m)],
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
