"""Coordinate desktop re-entry with the old Flutter page and native session."""
from pathlib import Path


def apply(root):
    lib = root / 'flutter/lib'
    page = lib / 'desktop/pages/remote_page.dart'
    tabs = lib / 'desktop/pages/remote_tab_page.dart'
    bar = lib / 'desktop/widgets/tabbar_widget.dart'
    manager = lib / 'utils/multi_window_manager.dart'
    sources = {p: p.read_text(encoding='utf-8') for p in (page, tabs, bar, manager)}

    def replace(file, anchor, updated):
        if sources[file].count(anchor) != 1:
            raise ValueError(f'Incompatible session lifecycle: {file.name} {anchor[:60]}')
        sources[file] = sources[file].replace(anchor, updated, 1)

    for file in (page, tabs, bar):
        sources[file] = "import '../../models/rdgen_remote_session_lifecycle.dart';\n" + sources[file]
    sources[tabs] = ("import '../../models/rdgen_device_password.dart';\n"
                     "import '../../models/rdgen_password_grants.dart';\n" + sources[tabs])
    sources[manager] = "import '../models/rdgen_password_grants.dart';\n" + sources[manager]

    replace(page, '    _ffi = FFI(widget.sessionId);', '''    _ffi = FFI(widget.sessionId);
    rdgenRemoteSessions.opened(widget.id, sessionId.toString());''')
    # State.widget is detached by Flutter before async dispose resumes.
    start = sources[page].index('    final closeSession = closeSessionOnDispose.remove(widget.id)')
    end = sources[page].index('    removeSharedStates(widget.id);', start) + len('    removeSharedStates(widget.id);')
    body = sources[page][start:end]
    replace(page, body, '''    final peer = widget.id;
    final closingSession = sessionId.toString();
    var released = false;
    try {
''' + '\n'.join('  ' + line if line else '' for line in body.replace('widget.id', 'peer').splitlines()) + '''
      released = true;
    } finally {
      rdgenRemoteSessions.released(peer, closingSession, success: released);
    }''')

    replace(tabs, '    if (call.method == kWindowEventNewRemoteDesktop) {', '''    if (call.method == 'rdgen-focus-active') {
      final peer = call.arguments as String;
      final current = rdgenRemoteSessions.sessionFor(peer);
      if (current == null || rdgenDevicePasswords.identityCancelled(current) ||
          !tabController.jumpToByKey(peer)) return false;
      rdgenConfirmationEvent('focus_existing');
      windowOnTop(windowId());
      return true;
    }
    if (call.method == 'rdgen-prepare-remote') {
      final peer = call.arguments as String;
      return rdgenRemoteSessions.prepare(peer,
        hasTab: () => tabController.widget(peer) != null,
        cancelled: rdgenDevicePasswords.identityCancelled,
        remove: () => tabController.closeBy(peer),
        focus: () {
          tabController.jumpToByKey(peer,
              callOnSelected: rdgenRemoteSessions.sessionFor(peer) != null);
          windowOnTop(windowId());
        },
        log: rdgenConfirmationEvent);
    }
    if (call.method == kWindowEventNewRemoteDesktop) {''')
    # Avoid logging window arguments (these can contain credentials).
    replace(tabs, 'call ${call.method} with args ${call.arguments} from window',
            'call ${call.method} from window')
    replace(tabs, '    if (tabController.state.value.tabs.isEmpty) {\n      // Keep calling',
            '''    if (tabController.state.value.tabs.isEmpty && !rdgenRemoteSessions.replacing) {
      rdgenRemoteSessions.startHiding();
      // Keep calling''')
    replace(tabs, '    if (connLength <= 1) {\n      tabController.clear();',
            '''    if (connLength <= 1) {
      rdgenRemoteSessions.startHiding();
      tabController.clear();''')
    replace(tabs, '      if (res) {\n        tabController.clear();',
            '''      if (res) {
        rdgenRemoteSessions.startHiding();
        tabController.clear();''')
    replace(bar, '''      await windowController.hide();
      await rustDeskWinManager
          .call(WindowType.Main, kWindowEventHide, {"id": kWindowId!});''',
            '''      final remote = controller.tabType == DesktopTabType.remoteScreen;
      if (remote) await rdgenRemoteSessions.beforeHide();
      try {
        await windowController.hide();
        await rustDeskWinManager
            .call(WindowType.Main, kWindowEventHide, {"id": kWindowId!});
      } finally {
        if (remote) rdgenRemoteSessions.hidden();
      }''')

    replace(manager, '  Future<MultiWindowCallResult> newSession(',
            '''  final _rdgenOpening = <String>{};

  Future<MultiWindowCallResult> newSession(''')
    # Keep duplicate clicks out of organization preflight too. Only an existing
    # tab may skip preflight; a new connection still takes the normal path.
    start = sources[manager].index('    return await newSession(\n      WindowType.RemoteDesktop,')
    end = sources[manager].index('\n  }', start)
    body = sources[manager][start:end]
    replace(manager, body, '''    if (!_rdgenOpening.add(remoteId)) return MultiWindowCallResult(kInvalidWindowId, null);
    try {
      for (final windowId in List<int>.of(_remoteDesktopWindows)) {
        if (_activeWindows.contains(windowId) && await DesktopMultiWindow.invokeMethod(
            windowId, 'rdgen-focus-active', remoteId) == true) {
          return MultiWindowCallResult(windowId, null);
        }
      }
''' + '\n'.join('  ' + line for line in body.splitlines()) + '''
    } finally {
      _rdgenOpening.remove(remoteId);
    }''')
    replace(manager, '    if (windows.length > 1 || !openInTabs) {',
            '''    if (type == WindowType.RemoteDesktop) {
      // Recheck after preflight: the old session may have been accepted or
      // closed in the meantime. Only send credentials to the chosen window.
      for (final windowId in List<int>.of(windows)) {
        final action = await DesktopMultiWindow.invokeMethod(
            windowId, 'rdgen-prepare-remote', remoteId);
        if (action == 'active') return MultiWindowCallResult(windowId, null);
        if (action == 'retry') {
          await DesktopMultiWindow.invokeMethod(windowId, methodName, msg);
          return MultiWindowCallResult(windowId, null);
        }
        if (action != 'absent') {
          rdgenConfirmationEvent('cleanup_failed');
          showToast(translate('Previous session is still closing. Please retry.'));
          return MultiWindowCallResult(kInvalidWindowId, null);
        }
      }
      rdgenConfirmationEvent('new_attempt');
      return await _newSession(openInTabs, type, methodName, remoteId, windows, msg);
    }
    if (windows.length > 1 || !openInTabs) {''')
    for path, text in sources.items():
        path.write_text(text, encoding='utf-8')
    (lib / 'models/rdgen_remote_session_lifecycle.dart').write_bytes(
        Path(__file__).with_suffix('.dart').read_bytes())
