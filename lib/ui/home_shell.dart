import 'package:material_ui/material_ui.dart';

import '../data/cash_services.dart';
import '../data/organization_repository.dart';
import '../data/team_repository.dart';
import '../data/workspace_repository.dart';
import '../domain/link_state.dart';
import '../domain/member.dart';
import '../domain/permission.dart';
import '../domain/role.dart';
import 'connection_banner.dart';
import 'organization_page.dart';
import 'team_page.dart';

enum _Dest {
  home('Accueil', Icons.home_outlined, Icons.home),
  team('Équipe', Icons.group_outlined, Icons.group),
  organization('Profil de la radio', Icons.radio_outlined, Icons.radio);

  const _Dest(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon, selectedIcon;
}

/// Largeur à partir de laquelle la navigation passe sur le côté.
const _wideLayout = 720.0;

/// Coquille de l'application pour un membre actif : navigation selon ses
/// droits, bandeau de connexion et déconnexion.
class HomeShell extends StatefulWidget {
  const HomeShell({
    required this.me,
    required this.workspaceId,
    required this.onSignOut,
    required this.organizations,
    required this.team,
    required this.cash,
    required this.workspaces,
    required this.link,
    required this.pendingWrites,
    this.pickImage,
    this.pickDate,
    this.now = DateTime.now,
    super.key,
  });

  final Member me;
  final String workspaceId;

  /// Déconnexion volontaire (efface aussi les données locales).
  final VoidCallback onSignOut;
  final OrganizationRepository organizations;
  final TeamRepository team;
  final CashServices cash;
  final WorkspaceRepository workspaces;
  final Stream<LinkState> Function() link;
  final Stream<int> Function() pendingWrites;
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

  List<_Dest> _destinations() {
    final now = widget.now();
    return [
      _Dest.home,
      if (widget.me.can(Permission.manageTeam, now)) _Dest.team,
      if (widget.me.can(Permission.viewOrganization, now)) _Dest.organization,
    ];
  }

  Widget _page(_Dest dest) {
    switch (dest) {
      case _Dest.home:
        return _HomePlaceholder(me: widget.me, now: widget.now);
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
          workspaceId: widget.workspaceId,
          pickImage: widget.pickImage,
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
        return Scaffold(
          appBar: AppBar(
            title: Text(selected.label),
            actions: [
              TextButton.icon(
                onPressed: widget.onSignOut,
                icon: const Icon(Icons.logout),
                label: const Text('Se déconnecter'),
              ),
            ],
          ),
          body: Column(
            children: [
              ConnectionBanner(link: _link, pendingWrites: _pending),
              Expanded(
                child: wide
                    ? Row(
                        children: [
                          NavigationRail(
                            selectedIndex: index,
                            onDestinationSelected: select,
                            labelType: NavigationRailLabelType.all,
                            destinations: [
                              for (final d in destinations)
                                NavigationRailDestination(
                                  icon: Icon(d.icon),
                                  selectedIcon: Icon(d.selectedIcon),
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
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.selectedIcon),
                        label: d.label,
                      ),
                  ],
                ),
        );
      },
    );
  }
}

/// Accueil provisoire, jusqu'à l'arrivée des livres de caisse (plan 2).
class _HomePlaceholder extends StatelessWidget {
  const _HomePlaceholder({required this.me, required this.now});

  final Member me;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final readOnly =
        me.role == Role.caissierInterim && !me.interimActiveAt(now());
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Bonjour, ${me.displayName}.',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text('Rôle : ${me.role.labelFr}'),
            if (readOnly) ...[
              const SizedBox(height: 8),
              const Text(
                "Votre période d'intérim n'est pas en cours : "
                'vous êtes en lecture seule.',
              ),
            ],
            const SizedBox(height: 16),
            const Text('Les livres de caisse apparaîtront ici.'),
          ],
        ),
      ),
    );
  }
}
