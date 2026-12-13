"""Desktop device menus use authorized server mutations, never local aliases."""
from pathlib import Path


def apply(root):
    path = root/'flutter/lib/common/widgets/peer_card.dart'
    source = path.read_text(encoding='utf-8')
    def change(old, new, count=1):
        nonlocal source
        if source.count(old) != count:
            raise ValueError('Incompatible device menu: '+old[:100])
        source = source.replace(old, new)
    source = "import '../../models/rdgen_device_menu.dart';\n" + source
    change('        onLongPress: () => peerTabModel.select(peer),', '''        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (details) =>
            _showPeerMenu(peer.id, at: details.globalPosition),
        onLongPress: () => peerTabModel.select(peer),''')
    # The native overflow button uses raw pointer events to open immediately.
    # Let the card alone handle secondary clicks, even over that button.
    change('  var _menuPos = RelativeRect.fill;', '''  var _menuPos = RelativeRect.fill;
  int? _morePointer;
  bool _menuOpen = false;''')
    change('''      onPointerDown: (e) {
        final x = e.position.dx;''', '''      onPointerDown: (e) {
        if (e.buttons != kPrimaryButton) return;
        _morePointer = e.pointer;
        final x = e.position.dx;''')
    change('      onPointerUp: (_) => _showPeerMenu(peer.id),', '''      onPointerUp: (e) {
        if (_morePointer != e.pointer) return;
        _morePointer = null;
        _showPeerMenu(peer.id);
      },
      onPointerCancel: (e) {
        if (_morePointer == e.pointer) _morePointer = null;
      },''')
    change('''  void _showPeerMenu(String id) async {
    await mod_menu.showMenu(
      context: context,
      position: _menuPos,
      items: await super.widget.popupMenuEntryBuilder(context),
      elevation: 8,
    );
  }''', '''  Future<void> _showPeerMenu(String id, {Offset? at}) async {
    if (_menuOpen) return;
    _menuOpen = true;
    try {
      var position = _menuPos;
      if (at != null) {
        final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
        position = RelativeRect.fromRect(overlay.globalToLocal(at) & Size.zero, Offset.zero & overlay.size);
      }
      final tab = widget.tab;
      final items = await widget.popupMenuEntryBuilder(context);
      if (!mounted || widget.peer.id != id || widget.tab != tab || items.isEmpty) return;
      await mod_menu.showMenu(context: context, position: position, items: items, elevation: 8);
    } finally {
      _menuOpen = false;
    }
  }''')
    shared_connections = 'Future<List<MenuEntryBase<String>>> _buildConnectionMenuItems(' in source
    title = "peer.alias.isEmpty\n          ? translate('Connect')\n          : '${translate('Connect')} ${peer.id}'"
    change(title if shared_connections else '('+title+')', "translate('Connect')")
    change('      _connectAction(context),', '''      _connectAction(context),
      if ((isDesktop || isAndroid) && RdgenDeviceOrganizationOrigin.of(context))
        MenuEntryButton<String>(childBuilder: (style) => Text(translate('Add organization'), style: style),
          proc: () => rdgenManageDevice(context, peer.id), padding: menuPadding, dismissOnClicked: true),
      MenuEntryButton<String>(childBuilder: (style) => Text(translate('Copy ID'), style: style),
        proc: () => Clipboard.setData(ClipboardData(text: peer.id)), padding: menuPadding, dismissOnClicked: true),''', 1 if shared_connections else 5)
    change("        translate('Rename'),", """        translate(tab == PeerTabIndex.ab ? 'Rename in my address book' : 'Change device name'),""")
    # Address-book entries retain the upstream writable-book check and changeAlias.
    change('''        String oldName = await _getAlias(id);''', '''        if ((isDesktop || isAndroid) && tab != PeerTabIndex.ab) { await rdgenManageDevice(context, id, aliasOnly: true); return; }
        String oldName = await _getAlias(id);''')
    change('''                  await gFFI.abModel.changeAlias(id: id, alias: newName);
                  await bind.mainSetPeerAlias(id: id, alias: newName);''',
           '''                  await gFFI.abModel.changeAlias(id: id, alias: newName);''')
    change('    // menuItems.add(_renameAction(peer.id));', '''    if (isDesktop || isAndroid) menuItems.add(_renameAction(peer.id));
    // menuItems.add(_renameAction(peer.id));''')
    source = source.replace('_renameAction(String id)', '_renameAction(BuildContext context, String id)')
    source = source.replace('_renameAction(peer.id)', '_renameAction(context, peer.id)')
    start = source.index('class DiscoveredPeerCard extends BasePeerCard {')
    end = source.index('\nclass AddressBookPeerCard', start)
    body = source[start:end]
    if body.count('    return menuItems;') != 1: raise ValueError('Incompatible discovered alias menu')
    source = source[:start] + body.replace('    return menuItems;', '    if (isDesktop || isAndroid) menuItems.add(_renameAction(context, peer.id));\n    return menuItems;') + source[end:]
    old = "peer.alias.isEmpty ? formatID(peer.id) : peer.alias,"
    change(old, "(isDesktop || isAndroid) ? rdgenCardName(peer.id, peer.hostname, peer.alias, addressBook: widget.tab == PeerTabIndex.ab) : (peer.alias.isEmpty ? formatID(peer.id) : peer.alias),", 2)
    # Keep existing layout/selection behavior; only replace the subtitle content.
    change('final name = hideUsernameOnCard == true', 'final name = (isDesktop || isAndroid) && [PeerTabIndex.group, PeerTabIndex.ab].contains(widget.tab) ? formatID(peer.id) : hideUsernameOnCard == true', 2)
    source = "import '../../models/rdgen_device_organization_origin.dart';\n" + source
    path.write_text(source, encoding='utf-8')
    for name in ['device_menu', 'device_organization_origin']:
        (root/f'flutter/lib/models/rdgen_{name}.dart').write_text(Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8'), encoding='utf-8')
    connection = root/'flutter/lib/desktop/pages/connection_page.dart'
    text = connection.read_text(encoding='utf-8')
    if text.count("translate('Ready')") != 1: raise ValueError('Incompatible ready status')
    connection.write_text(text.replace("translate('Ready')", "translate('Connected')"), encoding='utf-8')
    common = root/'flutter/lib/common.dart'
    text = common.read_text(encoding='utf-8')
    old = '  if (peer.alias.toLowerCase().contains(searchText)) {'
    if text.count(old) != 1: raise ValueError('Incompatible device name search')
    text = text.replace(old, '  if (((isDesktop || isAndroid) ? rdgenCardName(peer.id, peer.hostname, peer.alias, addressBook: peerTabIndex == PeerTabIndex.ab) : peer.alias).toLowerCase().contains(searchText)) {')
    common.write_text("import 'models/rdgen_device_menu.dart';\n" + text, encoding='utf-8')
