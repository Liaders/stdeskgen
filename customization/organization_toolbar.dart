import 'package:flutter/material.dart';
import '../common.dart' show OverlayDialogManager, translate;
import 'rdgen_compact_session_toolbar.dart';
import 'rdgen_session_organization.dart';

class RdgenOrganizationSessionMenu extends StatelessWidget {
  final RdgenSessionOrganization organization;
  final OverlayDialogManager manager;
  final bool Function() current;
  final Future<void> Function(int)? restart;
  final bool authenticated;
  const RdgenOrganizationSessionMenu({super.key, required this.organization,
    required this.manager, required this.current, this.restart, this.authenticated = true});
  @override
  Widget build(BuildContext context) {
    if (!authenticated || !organization.supported) {
      return RdgenOrganizationToolbarButton(onPressed: null, name: translate(!authenticated
        ? 'Sign in to select an organization' : organization.loading ? 'Loading organizations…' : 'Organizations unavailable'));
    }
    final bindings = organization.api?.bindings ?? [];
    if (bindings.isEmpty) return RdgenOrganizationToolbarButton(name: organization.name,
      onPressed: () => organization.choose(manager, current, restart: restart));
    return MenuAnchor(style: rdgenToolbarMenuStyle(context),
      onOpen: () { organization.menuDepth++; organization.refreshMenu(); },
      onClose: () { if (organization.menuDepth > 0) organization.menuDepth--; },
      menuChildren: [
        if (!organization.assigned) MenuItemButton(style: rdgenCompactMenuButtonStyle,
          child: Text(translate('Organization not selected'))),
        for (final group in bindings) MenuItemButton(style: rdgenCompactMenuButtonStyle,
          leadingIcon: SizedBox(width: 18, child: organization.snapshot?['group']?['id'] == group['id']
            ? const Icon(Icons.check, size: 17) : null),
          onPressed: organization.assigned && (organization.supportsSwitch ? !organization.canSwitch : restart == null) ? null
            : () => organization.switchOrganization(manager, current, group['id'] as int, restart),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 380),
            child: Text(group['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis))),
        const Divider(height: 9, thickness: 1),
        MenuItemButton(style: rdgenCompactMenuButtonStyle,
          onPressed: () => organization.choose(manager, current, restart: restart),
          child: Text(translate(organization.assigned ? (organization.supportsSwitch ? 'Switch organization' : 'Reconnect for another organization') : 'Assign organization'))),
        if (organization.canAssignAlias) MenuItemButton(style: rdgenCompactMenuButtonStyle,
          onPressed: () => organization.assignAlias(manager), child: Text(translate(organization.api?.alias == '' ? 'Assign device alias' : 'Edit device alias'))),
        if (organization.assigned && !organization.supportsSwitch && restart == null) MenuItemButton(style: rdgenCompactMenuButtonStyle,
          child: Text(translate('Close other display windows before changing the session organization'))),
      ], builder: (_, controller, __) => RdgenOrganizationToolbarButton(name: organization.name,
        onPressed: () { if (controller.isOpen) { controller.close(); } else { controller.open(); } }));
  }
}
