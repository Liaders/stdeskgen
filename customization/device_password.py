"""Integrate Console password capabilities without persisting secrets or grants."""
from pathlib import Path

def apply(root):
    _apply_password_policy(root)
    settings = root/'flutter/lib/desktop/pages/desktop_setting_page.dart'
    source = settings.read_text(encoding='utf-8')
    source = "import '../../models/rdgen_device_password.dart';\n" + source
    for old, new in [
        ('  printer,\n  about,', '  printer,\n  shredder,\n  about,'),
        ('    SettingsTabKey.about,', '    SettingsTabKey.shredder,\n    SettingsTabKey.about,'),
        ("        case SettingsTabKey.about:\n          settingTabs", """        case SettingsTabKey.shredder:
          settingTabs.add(_TabInfo(tab, 'Shredder', Icons.delete_forever_outlined, Icons.delete_forever));
          break;
        case SettingsTabKey.about:
          settingTabs"""),
        ('        case SettingsTabKey.about:\n          children', """        case SettingsTabKey.shredder:
          children.add(const RdgenPasswordShredder());
          break;
        case SettingsTabKey.about:
          children"""),
    ]:
        if source.count(old) != 1: raise ValueError('Incompatible shredder settings tab')
        source = source.replace(old, new, 1)
    settings.write_text(source, encoding='utf-8')
    for name in ['device_password','device_password_policy','password_grants','password_clipboard','password_clipboard_stub']:
        (root/f'flutter/lib/models/rdgen_{name}.dart').write_text(
            Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8'),encoding='utf-8')
    manager = root/'flutter/lib/utils/multi_window_manager.dart'
    source = manager.read_text(encoding='utf-8')
    anchor = '    DesktopMultiWindow.setMethodHandler(handler);'
    if source.count(anchor) != 1: raise ValueError('Incompatible shared password confirmation handler')
    source = "import '../models/rdgen_password_grants.dart';\n" + source
    source = source.replace(anchor, """    rdgenPasswordGrantTransport = (request) =>
        DesktopMultiWindow.invokeMethod(0, 'rdgen-password-grant', request);
    DesktopMultiWindow.setMethodHandler((call, fromWindowId) async {
      if (call.method == 'rdgen-password-grant') {
        return rdgenPasswordGrantBroker.handle(call.arguments);
      }
      return handler == null ? null : await handler(call, fromWindowId);
    });""", 1)
    manager.write_text(source, encoding='utf-8')
    user=root/'flutter/lib/models/user_model.dart'
    text=user.read_text(encoding='utf-8')
    anchor='  Future<void> reset({bool resetOther = false}) async {'
    if text.count(anchor)!=1:raise ValueError('Incompatible account reset')
    text=text.replace(anchor,anchor+'\n    rdgenDevicePasswords.reset();')
    user.write_text("import 'rdgen_device_password.dart';\n"+text,encoding='utf-8')
    linux = root/'flutter/linux/my_application.cc'
    if linux.exists():
        text=linux.read_text(encoding='utf-8')
        anchor='static void my_application_activate(GApplication* application) {'
        if text.count(anchor)!=1:raise ValueError('Incompatible Linux application')
        snippet=Path(__file__).with_name('password_clipboard_linux.inc').read_text(encoding='utf-8')
        text=text.replace(anchor,snippet+'\n'+anchor)
        anchor='FlView* view = fl_view_new(project);'
        if text.count(anchor)!=1:raise ValueError('Incompatible Linux view')
        linux.write_text(text.replace(anchor,anchor+'\n  rdgen_secret_init(view);'),encoding='utf-8')
    mac=root/'flutter/macos/Runner/MainFlutterWindow.swift'
    if mac.exists():
        text=mac.read_text(encoding='utf-8')
        anchor='public func setMethodHandler(registrar: FlutterPluginRegistrar) {'
        if text.count(anchor)!=1:raise ValueError('Incompatible macOS application')
        snippet=Path(__file__).with_name('password_clipboard_macos.inc').read_text(encoding='utf-8')
        mac.write_text(text.replace(anchor,anchor+'\n'+snippet),encoding='utf-8')
    model='flutter/lib/models/group_model.dart'
    path=root/model
    text=path.read_text(encoding='utf-8')
    start=text.index('  Future<bool> _getPeers(')
    end=text.index('  Map<String, dynamic> _jsonDecodeResp',start)
    body=text[start:end]
    body=body.replace('    try {',"""    final passwordToken = bind.mainGetLocalOption(key: 'access_token');
    final passwordServer = await bind.mainGetApiServer();
    final passwordPages = <Map<String,dynamic>>[];
    try {""",1)
    anchor="_jsonDecodeResp(decode_http_response(resp), resp.statusCode);"
    if body.count(anchor)!=1: raise ValueError('Incompatible peers response')
    body=body.replace(anchor,anchor+'\n        passwordPages.add(json);')
    body=body.replace('      return true;',"""      if (await rdgenDevicePasswords.current(passwordToken,passwordServer)) {
        rdgenDevicePasswords.accept(passwordToken,passwordServer,passwordPages);
      }
      return true;""")
    text=text[:start]+body+text[end:]
    path.write_text("import 'rdgen_device_password.dart';\n"+text,encoding='utf-8')
    card='flutter/lib/common/widgets/peer_card.dart'
    path=root/card;text=path.read_text(encoding='utf-8')
    text="import '../../models/rdgen_device_password.dart';\n"+text
    # Fit the name and key together, preserving the existing flexible title.
    start=0
    for _ in range(2):
        a=text.index('child: Text(\n',text.index('getOnline(',start))
        b=text.index(')),',a)+3
        original=text[a:b]
        title_end=original.index('\n',len('child: Text(\n'))
        title=original[len('child: Text(\n'):title_end].strip().removesuffix(',')
        original=original[:len('child: Text(\n')]+(
            'rdgenDevicePasswords.title(peer.id, '+title+
            ', widget.tab == PeerTabIndex.ab && peer.alias.trim().isNotEmpty),')+original[title_end:]
        # Wrap just the existing Text widget; the parent Expanded stays intact.
        replacement=original.replace('child: Text(', 'child: Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: Text(',1)
        replacement=replacement[:-3]+')), RdgenPasswordKey(peer.id)])),'
        text=text[:a]+replacement+text[b:]
        start=a+len(replacement)
    anchor="""      MenuEntryButton<String>(childBuilder: (style) => Text(translate('Copy ID'), style: style),
        proc: () => Clipboard.setData(ClipboardData(text: peer.id)), padding: menuPadding, dismissOnClicked: true),"""
    n=text.count(anchor)
    if n not in [1,5]:raise ValueError('Incompatible Copy ID action')
    text=text.replace(anchor,anchor+"""
      if (isDesktop && rdgenDevicePasswords.page(peer.id) != null)
        MenuEntryButton<String>(childBuilder: (style) => Text(translate('Open device in web panel'),style:style),
          proc: () => rdgenDevicePasswords.openPage(peer.id),padding:menuPadding,dismissOnClicked:true),""")
    path.write_text(text,encoding='utf-8')
    # Exclude marked content from both forced and regular RustDesk clipboard reads.
    clipboard=root/'src/clipboard.rs'
    if clipboard.exists():
        text=clipboard.read_text(encoding='utf-8')
        anchor='    ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT),'
        if anchor not in text:raise ValueError('Incompatible clipboard formats')
        text=text.replace(anchor,anchor+'\n    ClipboardFormat::Special("StatusDesk.SecretClipboard.v1"),',1)
        anchor='        let data = self.get_formats_filter(SUPPORTED_FORMATS, side, force)?;'
        if text.count(anchor)!=1:raise ValueError('Incompatible clipboard read')
        text=text.replace(anchor,anchor+"""
        if data.iter().any(|entry| matches!(entry,
            ClipboardData::Special((name, _)) if name == "StatusDesk.SecretClipboard.v1")) {
            return Ok(vec![]);
        }""")
        clipboard.write_text(text,encoding='utf-8')


def _apply_password_policy(root):
    def patch(path, old, new):
        text = path.read_text(encoding='utf-8')
        if text.count(old) != 1:
            raise ValueError('Incompatible password policy: ' + old[:80])
        path.write_text(text.replace(old, new), encoding='utf-8')
    pub = root/'flutter/pubspec.yaml'
    if pub.exists():
        text = pub.read_text(encoding='utf-8')
        if '\n  crypto:' not in text:
            patch(pub, '\ndependencies:', '\ndependencies:\n  crypto: ^3.0.3')
    common = root/'flutter/lib/common.dart'
    text = common.read_text(encoding='utf-8')
    common.write_text("import 'models/rdgen_device_password_policy.dart';\n" + text, encoding='utf-8')
    patch(common, "  if (id == '') return;", "  if (id.isNotEmpty) await rdgenPasswordPolicies.load(id.replaceAll(' ', '').replaceFirst(RegExp(r'/r$'), ''));\n  if (id == '') return;")
    dialog = root/'flutter/lib/common/widgets/dialog.dart'
    text = dialog.read_text(encoding='utf-8')
    dialog.write_text("import '../../models/rdgen_device_password.dart';\nimport '../../models/rdgen_device_password_policy.dart';\n" + text, encoding='utf-8')
    patch(dialog, "  var rememberPassword = false;", """  rdgenDevicePasswords.beginPasswordChallenge(sessionId.toString());
  final passwordPeerId = await bind.sessionGetOption(sessionId: sessionId, arg: 'rdgen-peer-id') ?? '';
  final policy = passwordController == null || passwordPeerId.isEmpty
      ? const RdgenPasswordPolicy() : await rdgenPasswordPolicies.load(passwordPeerId);
  if (passwordController != null) await rdgenDevicePasswords.prepareDevice(passwordPeerId, policy);
  if (rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
  final hasServerPassword = rdgenDevicePasswords.has(passwordPeerId);
  var automaticServerPassword = await rdgenDevicePasswords.automaticEnabled(passwordPeerId);
  var saveOnServer = false;
  var accountPassword = '';
  var accountPasswordMissing = false;
  var rememberDay = false;
  var rememberPassword = false;""")
    patch(dialog, "  if (passwordController != null) {\n    rememberPassword =", "  if (passwordController != null && policy.owned) {\n    rememberPassword =")
    patch(dialog, '    submit() {\n      if (osUsernameController != null)', '    submit() async {\n      if (osUsernameController != null)')
    patch(dialog, "      final password = passwordController?.text.trim() ?? '';", "      final password = passwordController?.text ?? '';")
    patch(dialog, '      gFFI.login(\n', """      if (saveOnServer) await rdgenDevicePasswords.refreshConfirmation();
      if (!context.mounted) return;
      if (saveOnServer && accountPassword.isEmpty && !rdgenDevicePasswords.hasRememberedConfirmation) {
        setState(() => accountPasswordMissing = true);
        return;
      }
      await rdgenDevicePasswords.queueSave(sessionId.toString(), passwordPeerId, password, saveOnServer,
        accountPassword: saveOnServer && accountPassword.isNotEmpty ? accountPassword : null,
        rememberDay: rememberDay);
      accountPassword = '';
      gFFI.login(
""")
    patch(dialog, '        rememberPassword,\n      );', '        policy.owned && rememberPassword,\n      );')
    patch(dialog, "          rememberWidget(\n            translate('Remember password'),", "          if (policy.owned) rememberWidget(\n            translate('Save password locally'),")
    anchor = """          PasswordWidget(
            controller: passwordController,
            autoFocus: osUsernameController == null,
          ),"""
    patch(dialog, anchor, anchor + """
          if (rdgenDevicePasswords.serverPasswordAttempted(sessionId.toString()))
            Text(translate('The server password did not work. Enter the device password.'),
              style: Theme.of(context).textTheme.bodySmall),
          if (rdgenDevicePasswords.canConnect(passwordPeerId)) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: RdgenServerPasswordButton(
                onPressed: () => rdgenDevicePasswords.loginSession(context, passwordPeerId, (secret) async {
                  if (!context.mounted) return;
                  if (await bind.sessionGetOption(sessionId: sessionId, arg: 'rdgen-peer-id') != passwordPeerId) return;
                  gFFI.login(osUsernameController?.text.trim() ?? '',
                    osPasswordController?.text ?? '', sessionId, secret, false);
                  close();
                  dialogManager.showLoading(translate('Logging in...'), onCancel: closeConnection);
                }, session: sessionId.toString()),
              )),
            rememberWidget(translate('Automatically use password from server'), automaticServerPassword,
              (value) async {
                if (value == null) return;
                final saved = await rdgenDevicePasswords.setAutomatic(passwordPeerId, value);
                if (!context.mounted) return;
                if (saved) {
                  setState(() => automaticServerPassword = value);
                } else {
                  showToast(translate('Could not save automatic connection preference'));
                }
              }),
            Text(translate('For this device under your account on this computer.'),
              style: Theme.of(context).textTheme.bodySmall),
            Text(translate('After confirmation expires, your account password will be required.'),
              style: Theme.of(context).textTheme.bodySmall),
            const Divider(height: 24),
          ],
          if (policy.canSave) ...[
            rememberWidget(translate(hasServerPassword
                ? 'Replace saved password on server' : 'Save password on server'), saveOnServer,
              (v) { if (v != null) setState(() {
                saveOnServer = v;
                accountPasswordMissing = false;
                if (!v) accountPassword = '';
              }); }),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(translate(hasServerPassword
                ? 'The entered password will replace the saved password after a successful connection.'
                : 'Next time, your account password will be enough to access this device.'),
                style: Theme.of(context).textTheme.bodySmall)),
            if (saveOnServer && !rdgenDevicePasswords.hasRememberedConfirmation) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: translate('Enter your account password'),
                    errorText: accountPasswordMissing ? translate('Enter your account password') : null),
                  onChanged: (value) {
                    accountPassword = value;
                    if (accountPasswordMissing) setState(() => accountPasswordMissing = false);
                  },
                  onSubmitted: (_) => submit(),
                )),
              if (policy.rememberUntilEndOfDay) ...[
                rememberWidget(translate('Remember until end of day'), rememberDay,
                  (value) => setState(() => rememberDay = value == true)),
                Text(translate('You will not need to enter your account password again until the end of the day.'),
                  style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ],""")
    patch(dialog, "          descWidget(translate('verify_rustdesk_password_tip')),",
          "          descWidget(translate('Enter device password')),")
    text = dialog.read_text(encoding='utf-8')
    start = text.index('_connectDialog(\n  SessionID sessionId,')
    end = text.index('\nvoid showWaitUacDialog(', start)
    tail = text[start:end]
    hook = '  dialogManager.dismissAll();\n  dialogManager.show((setState, close, context) {'
    if tail.count(hook) != 1: raise ValueError('Incompatible automatic password dialog')
    tail = tail.replace(hook, """  dialogManager.dismissAll();
  final automaticContext = Get.context;
  if (isDesktop && passwordController != null && osUsernameController == null &&
      automaticContext != null && automaticContext.mounted) {
    final handled = await rdgenDevicePasswords.automaticLogin(
      automaticContext, passwordPeerId, sessionId.toString(), (secret) async {
        if (await bind.sessionGetOption(sessionId: sessionId, arg: 'rdgen-peer-id') != passwordPeerId) return;
        gFFI.login('', '', sessionId, secret, false);
        dialogManager.showLoading(translate('Logging in...'), onCancel: closeConnection);
      }, onCancelled: closeConnection);
    if (handled) return;
  }
  if (rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
  dialogManager.show((setState, close, context) {""", 1)
    dialog.write_text(text[:start] + tail + text[end:], encoding='utf-8')
    patch(dialog, 'void clientClose(SessionID sessionId, FFI ffi) async {',
          'void clientClose(SessionID sessionId, FFI ffi) async {\n  rdgenDevicePasswords.closeSession(sessionId.toString());')
    model = root/'flutter/lib/models/model.dart'
    text = model.read_text(encoding='utf-8')
    model.write_text("import 'rdgen_device_password.dart';\n" + text, encoding='utf-8')
    patch(model, "    if (type == 're-input-password') {", "    if (type == 're-input-password') {\n      rdgenDevicePasswords.discardSave(sessionId.toString());")
    patch(model, '      await bind.sessionClose(sessionId: sessionId);', '      rdgenDevicePasswords.closeSession(sessionId.toString());\n      await bind.sessionClose(sessionId: sessionId);')
    patch(model, '  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {',
        """  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {
    if (!isCache) {
      await rdgenDevicePasswords.sessionAuthenticated(sessionId.toString());
      if (Get.context != null) {
        unawaited(rdgenDevicePasswords.completeSave(Get.context!, sessionId.toString()));
      }
    }""")
    client = root/'src/client.rs'
    if not client.exists(): return
    text = client.read_text(encoding='utf-8')
    helper = """
// The legacy paths remain available for restoring the previous policy explicitly.
fn rdgen_local_password_allowed(id: &str) -> bool {
    if LocalConfig::get_option("rdgen-device-password-legacy") == "Y" { return true; }
    let token = LocalConfig::get_option("access_token");
    if token.is_empty() { return false; }
    let scope = format!("{:x}", Sha256::digest(format!("{}\\n{}", token, crate::ui_interface::get_api_server()).as_bytes()));
    let value = LocalConfig::get_option(&format!("rdgen-password-owner-{}", id));
    let Some((owner, until)) = value.split_once(':') else { return false; };
    owner == scope && until.parse::<u64>().map(|until|
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
            .map(|now| now.as_secs() < until).unwrap_or(false)).unwrap_or(false)
}
"""
    text = helper + text
    client.write_text(text, encoding='utf-8')
    patch(client, '        let config = self.load_config();\n        self.remember = !config.password.is_empty();',
          """        let mut config = self.load_config();
        if !rdgen_local_password_allowed(&self.id) { config.password.clear(); }
        self.remember = !config.password.is_empty();""")
    patch(client, '        let remember = self.remember;', '        let remember = self.remember && rdgen_local_password_allowed(&self.id);')
    patch(client, '            if self.password_source.is_personal_ab(&password) {',
          '            if LocalConfig::get_option("rdgen-device-password-legacy") == "Y" && self.password_source.is_personal_ab(&password) {')
    patch(client, '            if !self.skips_saved_password()\n                && !config.password.is_empty()\n',
          '            if LocalConfig::get_option("rdgen-device-password-legacy") == "Y" && !self.skips_saved_password()\n                && !config.password.is_empty()\n')
    patch(client, '    if password.is_empty() {\n        try_get_password_from_personal_ab(lc.clone(), &mut password);',
          '    if password.is_empty() && LocalConfig::get_option("rdgen-device-password-legacy") == "Y" {\n        try_get_password_from_personal_ab(lc.clone(), &mut password);')
    session = root/'src/ui_session_interface.rs'
    patch(session, '    pub fn get_option(&self, k: String) -> String {',
          '    pub fn get_option(&self, k: String) -> String {\n        if k == "rdgen-peer-id" { return self.get_id(); }')
