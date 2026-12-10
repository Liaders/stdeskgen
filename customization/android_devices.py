"""Integrate the shared device lists and organization editor with Android routes."""
import json
from pathlib import Path


def apply(root, display):
    def read(name):
        return (root/name).read_text(encoding='utf-8')

    def change(name, old, new):
        source = read(name)
        if source.count(old) != 1:
            raise ValueError(f'Incompatible Android integration: {name}: {old[:80]}')
        (root/name).write_text(source.replace(old, new, 1), encoding='utf-8')

    manifest = 'flutter/android/app/src/main/AndroidManifest.xml'
    scheme = '<data android:scheme="rustdesk" />'
    change(manifest, scheme, scheme + '\n                <data android:scheme="statusdesk" />')
    common = 'flutter/lib/common.dart'
    change(common, "import 'models/rdgen_work_group_origin.dart';",
           "import 'models/rdgen_work_group_origin.dart';\nimport 'models/rdgen_organization_preflight.dart';")
    change(common, '  } else {\n    if (isFileTransfer) {\n      if (isWeb)', '''  } else {
    if (isAndroid && (_rdgenOpeningMobileRoute || !stateGlobal.isInMainPage)) return;
    if (isAndroid) _rdgenOpeningMobileRoute = true;
    try {
    final intent = isAndroid ? await rdgenLaunchOrganization(id) : const RdgenOrganizationIntent();
    if (!intent.proceed) return;
    if (isAndroid) {
      final home = globalKey.currentState?.overlay?.context;
      if (home == null || !home.mounted) return;
      context = home;
    }
    if (isFileTransfer) {
      if (isWeb)''')
    change(common, '    stateGlobal.isInMainPage = false;', '''    stateGlobal.isInMainPage = false;
    } finally { if (isAndroid) _rdgenOpeningMobileRoute = false; }''')
    change(common, 'connect(BuildContext context, String id,', 'bool _rdgenOpeningMobileRoute = false;\n\nconnect(BuildContext context, String id,')
    model = 'flutter/lib/models/model.dart'
    change(model, '  final rdgenOrganization = RdgenSessionOrganization();', '''  var rdgenOrganization = RdgenSessionOrganization();
  void rdgenStartMobileOrganization(int? group, bool checked) {
    _rdgenWorkGroupConnectionId = null;
    rdgenOrganization = RdgenSessionOrganization();
    rdgenPreferredWorkGroupId = group;
    rdgenPreflightDone = checked;
  }''')
    for kind, widget in [('remote', 'RemotePage'), ('file_manager', 'FileManagerPage'),
                         ('view_camera', 'ViewCameraPage'), ('terminal', 'TerminalPage')]:
        begin = f'builder: (BuildContext context) => {widget}('
        change(common, begin, begin + '\n                rdgenGroup: intent.groupId, rdgenChecked: intent.supported,')
        page = f'flutter/lib/mobile/pages/{kind}_page.dart'
        change(page, 'this.forceRelay', 'this.rdgenGroup, this.rdgenChecked = false, this.forceRelay')
        change(page, '  final bool? forceRelay;', '  final int? rdgenGroup;\n  final bool rdgenChecked;\n  final bool? forceRelay;')
        if kind == 'terminal':
            change(page, '    _ffi = TerminalConnectionManager.getConnection(',
                   '    _ffi = TerminalConnectionManager.getConnection(\n      rdgenWorkGroupId: widget.rdgenGroup, rdgenPreflightDone: widget.rdgenChecked,')
        else:
            change(page, '    gFFI.start(', '    gFFI.ffiModel.rdgenStartMobileOrganization(widget.rdgenGroup, widget.rdgenChecked);\n    gFFI.start(')

    # Cold links require a mounted navigator; preserve the upstream URI parser,
    # including approval login, relay and protected configuration link handling.
    change(common, '    return handleUriLink(uriString: initialLink);',
           '    if (isAndroid) await WidgetsBinding.instance.endOfFrame;\n      return handleUriLink(uriString: initialLink);')
    page = 'flutter/lib/mobile/pages/remote_page.dart'
    change(page, "import '../../common.dart';", "import '../../common.dart';\nimport '../../models/rdgen_organization_preflight.dart';")
    login_method = 'loginMethod: widget.loginMethod,' if 'final String loginMethod;' in read(page) else ''
    change(page, '  void showActions(String id) async {', '''  Future<void> Function()? _rdgenReconnect;
  void showActions(String id) async {''')
    change(page, '    final List<PopupMenuEntry<int>> more = [', '''    final org = gFFI.ffiModel.rdgenOrganization;
    final captured = org.session;
    bool current() => mounted && captured != null && identical(org.session, captured) &&
        bind.sessionGetConnSessionId(sessionId: sessionId) == captured.connectionId;
    Future<void> restart(int group) async {
      if (!current() || _rdgenReconnect != null) return;
      final peer = widget.id;
      final token = bind.mainGetLocalOption(key: 'access_token');
      final relay = widget.forceRelay ?? false;
      final secret = widget.password;
      final shared = widget.isSharedPassword;
      LOGIN_CAPTURE
      _rdgenReconnect = () async {
        final home = globalKey.currentState?.overlay?.context;
        if (home == null || !home.mounted || token.isEmpty ||
            token != bind.mainGetLocalOption(key: 'access_token')) return;
        final intent = RdgenOrganizationIntent(supported: true, groupId: group);
        await runZoned(() => connect(home, peer, LOGIN_PASS
            password: secret, isSharedPassword: shared, forceRelay: relay), zoneValues: intent.zoneValues);
      };
      closeConnection();
    }
    final deviceAlias = org.api?.alias?.trim() ?? '';
    final List<PopupMenuEntry<int>> more = [
      if (org.supported) PopupMenuItem<int>(value: -1,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(org.name ?? translate('Assign organization')),
          if (deviceAlias.isNotEmpty) Text(deviceAlias, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall),
        ])),
      if (org.canAssignAlias) PopupMenuItem<int>(value: -2,
        child: Text(translate('Edit device alias'))),'''.replace('LOGIN_CAPTURE',
        'final method = widget.loginMethod;' if login_method else '').replace('LOGIN_PASS',
        'loginMethod: method,' if login_method else ''))
    change(page, '        if (index < mobileActionMenus.length) {', '''        if (index == -1 && current()) {
          await org.choose(gFFI.dialogManager, current, restart: restart);
        } else if (index == -2 && current()) {
          await org.assignAlias(gFFI.dialogManager);
        } else if (index >= 0 && index < mobileActionMenus.length) {''')
    change(page, '} else if (index < mobileActionMenus.length + more.length)', '} else if (index >= mobileActionMenus.length && index < mobileActionMenus.length + menus.length)')
    change(page, '    gFFI.chatModel.onVoiceCallClosed("End connection");',
           '    gFFI.chatModel.onVoiceCallClosed("End connection");\n    await _rdgenReconnect?.call();')
    dialog = 'flutter/lib/common/widgets/dialog.dart'
    change(dialog, 'void clientClose(SessionID sessionId, FFI ffi) async {\n  if (allowAskForNoteAtEndOfConnection(ffi, true))',
           '''void clientClose(SessionID sessionId, FFI ffi) async {
  if ((isAndroid && ffi.ffiModel.rdgenOrganization.needsReminder) || allowAskForNoteAtEndOfConnection(ffi, true))''')
    # Keep portrait lists navigable on narrow phones. The list route inherits
    # selection from its own immutable group, even after returning to Home.
    org = 'flutter/lib/common/widgets/rdgen_organizations.dart'
    before = read(org)
    start = before.index('  Widget _buildPortrait() {')
    end = before.index('\n  }', start) + len('\n  }')
    change(org, before[start:end], '''  Widget _buildPortrait() => Column(children: [
    _buildLeftHeader(), Expanded(child: _buildLeftList()),
  ]);''')
    change(org, 'LimitedBox(maxHeight: maxHeight, child: listView(true))', 'listView(false)')
    change(org, '    final selectionKey = deviceGroup.selectionKey;\n    return InkWell(onTap: () {',
           '''    final selectionKey = deviceGroup.selectionKey;
    return InkWell(onTap: () {
      if (stateGlobal.isPortrait.isTrue) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => Scaffold(
          appBar: AppBar(title: Text(name)), body: Obx(() => RdgenOrganizationsPeerView(
            selected: selectionKey, search: '', organizations: _organizationData.groups,
            menuPadding: widget.menuPadding)))));
        return;
      }''')
    colleagues = 'flutter/lib/common/widgets/rdgen_colleagues.dart'
    source = read(colleagues)
    start = source.index('  Widget _buildLandscape() {')
    end = source.index('  Widget _buildLeftHeader()', start)
    change(colleagues, source[start:end], '''  Widget _buildUsers() => Column(children: [
    _buildLeftHeader(), Expanded(child: _buildLeftList()),
  ]);

''')
    change(colleagues, '''Obx(() => stateGlobal.isPortrait.isTrue
                  ? _buildPortrait()
                  : _buildLandscape())''', '_buildUsers()')
    source = read(colleagues)
    start = source.index('      var maxHeight')
    end = source.index('\n    });', start)
    change(colleagues, source[start:end], '      return listView(false);')
    start = source.index('      isSelectedDeviceGroup.value = false;', source.index('  Widget _buildUserItem'))
    end = source.index('\n    }, child: Obx(', start)
    change(colleagues, source[start:end], '''      final padding = widget.menuPadding;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => Scaffold(
        appBar: AppBar(title: Text(displayName)),
        body: RdgenColleaguesPeerView(selected: username, search: '', menuPadding: padding),
      )));''')
    # Group list snapshots include server names even without the desktop profile.
    group = 'flutter/lib/models/group_model.dart'
    change(group, '                final peer = PeerPayload.toPeer(peerPayload);',
           "                final peer = PeerPayload.toPeer(peerPayload);\n                peer.alias = p['alias'] is String ? (p['alias'] as String).trim() : '';")
    settings = 'flutter/lib/mobile/pages/settings_page.dart'
    change(settings, "import 'dart:async';", "import 'dart:async';\nimport '../widgets/rdgen_mobile_updates.dart';")
    change(settings, '          title: Text(translate("About")),\n          tiles: [', '''          title: Text(translate("About")),
          tiles: [
            if (!bind.isDisableAccount()) SettingsTile(
              leading: const Icon(Icons.open_in_browser),
              title: Obx(() => Text(translate(gFFI.userModel.userName.value.isEmpty ? 'Login' : 'Open web panel'))),
              onPressed: (_) async {
                if (!gFFI.userModel.isLogin) { await loginDialog(); return; }
                await rdgenOpenPanel();
              }),
            SettingsTile(leading: const Icon(Icons.system_update),
              title: Text(translate('Check for updates')),
              onPressed: (context) => rdgenCheckAndroidUpdate(context)),''')
    connection = 'flutter/lib/mobile/pages/connection_page.dart'
    change(connection, "import 'home_page.dart';", "import 'home_page.dart';\nimport '../widgets/rdgen_mobile_updates.dart';")
    change(connection, '    _allPeersLoader.init(setState);', '''    rdgenRefreshUpdateBanner();
    _updateLifecycle = AppLifecycleListener(onResume: rdgenRefreshUpdateBanner);
    _allPeersLoader.init(setState);''')
    change(connection, '  void dispose() {', '''  void dispose() {
    _updateLifecycle.dispose();''')
    change(connection, '  final AllPeersLoader', '  late final AppLifecycleListener _updateLifecycle;\n  final AllPeersLoader')
    change(connection, '''if (!bind.isCustomClient() && !isIOS)
            Obx(() => _buildUpdateUI(stateGlobal.updateUrl.value))''', '''ValueListenableBuilder<String>(valueListenable: rdgenAndroidApk,
            builder: (_, url, __) => _buildUpdateUI(url))''')
    source = read(connection)
    start = source.index("              final url = 'https://rustdesk.com/download';")
    end = source.index('await launchUrl(Uri.parse(url));', start) + len('await launchUrl(Uri.parse(url));')
    change(connection, source[start:end], '''              if (!await launchUrl(Uri.parse(updateUrl), mode: LaunchMode.externalApplication)) {
                showToast(translate('Failed'));
              }''')
    asset = Path(__file__).with_name('android_update.dart').read_text(encoding='utf-8')
    (root/'flutter/lib/mobile/widgets/rdgen_mobile_updates.dart').write_text(asset.replace(
        'RDGEN_DISPLAY_VERSION', json.dumps(display)), encoding='utf-8')
    lang = 'src/lang/ru.rs'
    labels = {'Open web panel':'Войти в панель', 'Check for updates':'Проверить обновления',
              'Current version is up to date':'Установлена актуальная версия',
              'No published update for this architecture':'Для этой архитектуры пока нет опубликованной сборки',
              'Update check failed':'Не удалось проверить обновления'}
    anchor = '    ].iter().cloned().collect();'
    additions = [f'        ({json.dumps(key)}, {json.dumps(value, ensure_ascii=False)}),' for key, value in labels.items()
                 if '("'+key+'",' not in read(lang)]
    if additions:
        change(lang, anchor, '\n'.join(additions)+'\n'+anchor)
