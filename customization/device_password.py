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
    for name in ['device_password','device_password_policy','password_grants']:
        (root/f'flutter/lib/models/rdgen_{name}.dart').write_text(
            Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8'),encoding='utf-8')
    manager = root/'flutter/lib/utils/multi_window_manager.dart'
    source = manager.read_text(encoding='utf-8')
    anchor = '    DesktopMultiWindow.setMethodHandler(handler);'
    if source.count(anchor) != 1: raise ValueError('Incompatible shared device policy handler')
    source = "import '../models/rdgen_device_password_policy.dart';\nimport '../models/rdgen_device_password.dart';\n" + source
    source = source.replace(anchor, """    Future<dynamic> askMain(String method, Map<String, dynamic> request) =>
        DesktopMultiWindow.invokeMethod(kMainWindowId, method, request);
    if (kWindowType != WindowType.Main) {
      rdgenPasswordPolicies.fromMainWindow = (args) =>
          askMain('rdgen-device-policy', args);
    }
    DesktopMultiWindow.setMethodHandler((call, fromWindowId) async {
      if (call.method == 'rdgen-device-policy' && kWindowType == WindowType.Main) {
        final policy = await rdgenPasswordPolicies.handleWindowRequest(call.arguments);
        if (policy is Map && rdgenDevicePasswords.authorized) {
          rdgenDevicePasswords.applyDevicePresence(call.arguments['id'] as String,
              RdgenPasswordPolicy.fromMap(policy));
        }
        return policy;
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

def _apply_password_policy(root):
    def patch(path, old, new):
        text = path.read_text(encoding='utf-8')
        if text.count(old) != 1:
            raise ValueError('Incompatible password policy: ' + old[:80])
        path.write_text(text.replace(old, new), encoding='utf-8')
    ffi = root/'src/flutter_ffi.rs'
    if ffi.exists():
        (root/'src/rdgen_confirmation_store.rs').write_text(
            Path(__file__).with_name('password_confirmation_store.rs').read_text(encoding='utf-8'), encoding='utf-8')
        # Share in memory; persist day grants only in Windows Credential Manager.
        entry = 'pub fn main_get_common_sync(key: String) -> SyncReturn<String> {'
        patch(ffi, entry, """#[path = "rdgen_confirmation_store.rs"]
mod rdgen_confirmation_store;
static RDGEN_CONFIRMATION: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());

""" + entry + """
    if key == "rdgen-confirmation-read" {
        let mut slot = RDGEN_CONFIRMATION.lock().unwrap();
        if slot.is_empty() { *slot = rdgen_confirmation_store::read(); }
        return SyncReturn(slot.clone());
    }
    if let Some(payload) = key.strip_prefix("rdgen-confirmation-cas:") {
        if let Ok((old, new)) = serde_json::from_str::<(String, String)>(payload) {
            let mut slot = RDGEN_CONFIRMATION.lock().unwrap();
            if *slot == old {
                rdgen_confirmation_store::write(&new);
                *slot = new;
                return SyncReturn("ok".to_owned());
            }
        }
        return SyncReturn("retry".to_owned());
    }
    if let Some(event) = key.strip_prefix("rdgen-confirmation-event:") {
        match event {
            "upgrade_requested" | "day_shared" | "day_reused" | "shared_retry" |
            "read_failed" | "write_failed" | "clear_failed" | "grant_rejected" |
            "device_unverified" | "save_confirmed" | "day_request_failed" |
            "identity_cancelled" | "focus_existing" | "retry_cancelled" |
            "waiting_close" | "cleanup_failed" | "new_attempt" =>
                log::info!("StatusDesk password confirmation: {}", event),
            _ => {}
        }
        return SyncReturn(String::new());
    }""")
        setter = 'pub fn main_set_local_option(key: String, value: String) {'
        patch(ffi, setter, setter + """
    if key == "access_token" && (value.is_empty() || value != get_local_option(key.clone())) {
        RDGEN_CONFIRMATION.lock().unwrap().clear();
        rdgen_confirmation_store::clear();
    }""")
    pub = root/'flutter/pubspec.yaml'
    if pub.exists():
        text = pub.read_text(encoding='utf-8')
        if '\n  crypto:' not in text:
            patch(pub, '\ndependencies:', '\ndependencies:\n  crypto: ^3.0.3')
    common = root/'flutter/lib/common.dart'
    text = common.read_text(encoding='utf-8')
    common.write_text("import 'models/rdgen_device_password_policy.dart';\n" + text, encoding='utf-8')
    patch(common, "  if (id == '') return;", """  if (id == '') return;
  final policyId = id.replaceAll(' ', '').replaceFirst(RegExp(r'/r$'), '');
  final policy = rdgenPasswordPolicies.load(policyId);
  // Only a saved local credential requires proof of ownership before native login.
  if (await bind.mainPeerHasPassword(id: policyId)) {
    await policy;
  } else {
    unawaited(policy.then<void>((_) {}));
  }""")
    dialog = root/'flutter/lib/common/widgets/dialog.dart'
    text = dialog.read_text(encoding='utf-8')
    dialog.write_text("import '../../models/rdgen_device_password.dart';\nimport '../../models/rdgen_device_password_policy.dart';\n" + text, encoding='utf-8')
    patch(dialog, "  var rememberPassword = false;", """  rdgenDevicePasswords.beginPasswordChallenge(sessionId.toString());
  final passwordPeerId = await bind.sessionGetOption(sessionId: sessionId, arg: 'rdgen-peer-id') ?? '';
  var policy = const RdgenPasswordPolicy();
  var hasServerPassword = false;
  var loadingPolicy = false;
  String? automaticKey;
  var submitted = false;
  var saveOnServer = false;
  var checkingConfirmation = false;
  var accountPassword = '';
  var accountPasswordMissing = false;
  var rememberDay = false;
  var rememberPassword = false;""")
    patch(dialog, """  if (passwordController != null) {
    rememberPassword =
        await bind.sessionGetRemember(sessionId: sessionId) ?? false;
  }
""", "")
    patch(dialog, '    submit() {\n      if (osUsernameController != null)', '    submit() async {\n      if (osUsernameController != null)')
    patch(dialog, "      final password = passwordController?.text.trim() ?? '';", "      final password = passwordController?.text ?? '';")
    patch(dialog, '      gFFI.login(\n', """      if (submitted || checkingConfirmation) return;
      submitted = true;
      if (saveOnServer) await rdgenDevicePasswords.refreshConfirmation();
      if (!context.mounted) return;
      if (saveOnServer && accountPassword.isEmpty && !rdgenDevicePasswords.hasRememberedConfirmation) {
        submitted = false;\n        setState(() => accountPasswordMissing = true);
        return;
      }
      await rdgenDevicePasswords.queueSave(sessionId.toString(), passwordPeerId, password, saveOnServer,
        accountPassword: saveOnServer && accountPassword.isNotEmpty ? accountPassword : null,
        rememberDay: rememberDay);
      accountPassword = '';
      if (!context.mounted || rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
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
                  if (await bind.sessionGetOption(sessionId: sessionId, arg: 'rdgen-peer-id') != passwordPeerId) return;
                  if (!context.mounted || rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
                  gFFI.login(osUsernameController?.text.trim() ?? '',
                    osPasswordController?.text ?? '', sessionId, secret, false);
                  close();
                  dialogManager.showLoading(translate('Logging in...'), onCancel: closeConnection);
                }, session: sessionId.toString()),
              )),
            if (automaticKey != null)
              RdgenAutomaticPasswordOption(service: rdgenDevicePasswords,
                id: passwordPeerId, preferenceKey: automaticKey!, compact: true),
            const Divider(height: 24),
          ],
          if (policy.canSave) ...[
            rememberWidget(translate(hasServerPassword
                ? 'Replace saved password on server' : 'Save password on server'), saveOnServer,
              (v) async {
                if (v == null || checkingConfirmation || submitted) return;
                setState(() {
                  saveOnServer = v;
                  checkingConfirmation = v;
                  accountPasswordMissing = false;
                  if (!v) accountPassword = '';
                });
                if (!v) return;
                await rdgenDevicePasswords.refreshConfirmation();
                if (!context.mounted || rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
                setState(() => checkingConfirmation = false);
              }),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(translate(hasServerPassword
                ? 'The entered password will replace the saved password after a successful connection.'
                : 'Next time, your account password will be enough to access this device.'),
                style: Theme.of(context).textTheme.bodySmall)),
            if (checkingConfirmation) const LinearProgressIndicator(),
            if (saveOnServer && !checkingConfirmation && !rdgenDevicePasswords.hasRememberedConfirmation) ...[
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
  if (rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString())) return;
  dialogManager.show((setState, close, context) {
    if (!loadingPolicy && passwordController != null && passwordPeerId.isNotEmpty) {
      loadingPolicy = true;
      Future.microtask(() async {
        bool active() => context.mounted && !submitted &&
            !rdgenDevicePasswords.passwordChallengeFinished(sessionId.toString());
        final token = bind.mainGetLocalOption(key: 'access_token');
        final server = await bind.mainGetApiServer();
        final loaded = await rdgenPasswordPolicies.load(passwordPeerId);
        if (!active() || server != await bind.mainGetApiServer() ||
            token != bind.mainGetLocalOption(key: 'access_token')) return;
        await rdgenDevicePasswords.prepareDevice(passwordPeerId, loaded, expectedToken: token, expectedServer: server);
        if (!active()) return;
        final remember = loaded.owned && (await bind.sessionGetRemember(sessionId: sessionId) ?? false);
        final preferenceKey = osUsernameController == null
            ? await rdgenDevicePasswords.automaticPreferenceKey(passwordPeerId) : null;
        if (!active() || token != bind.mainGetLocalOption(key: 'access_token')) return;
        setState(() {
          automaticKey = preferenceKey;
          policy = loaded;
          hasServerPassword = rdgenDevicePasswords.has(passwordPeerId);
          rememberPassword = remember;
        });
        if (isDesktop && osUsernameController == null && passwordController.text.isEmpty) {
          await rdgenDevicePasswords.automaticLogin(context, passwordPeerId, sessionId.toString(), (secret) async {
            if (!active() || passwordController.text.isNotEmpty || saveOnServer) return;
            submitted = true;
            gFFI.login('', '', sessionId, secret, false);
            close();
            dialogManager.showLoading(translate('Logging in...'), onCancel: closeConnection);
          });
        }
      });
    }""", 1)
    dialog.write_text(text[:start] + tail + text[end:], encoding='utf-8')
    model = root/'flutter/lib/models/model.dart'
    text = model.read_text(encoding='utf-8')
    model.write_text("import 'rdgen_device_password.dart';\n" + text, encoding='utf-8')
    patch(model, "    if (type == 're-input-password') {", "    if (type == 're-input-password') {\n      rdgenDevicePasswords.discardSave(sessionId.toString());")
    patch(model, '      await bind.sessionClose(sessionId: sessionId);', '      rdgenDevicePasswords.closeSession(sessionId.toString());\n      await bind.sessionClose(sessionId: sessionId);')
    patch(model, '  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {',
        """  handlePeerInfo(Map<String, dynamic> evt, String peerId, bool isCache) async {
    if (!isCache) {
      final session = sessionId.toString();
      final verified = rdgenVerifiedDevicePassword(evt['platform_additions']);
      final context = Get.context;
      unawaited(rdgenDevicePasswords.sessionAuthenticated(session).then((_) async {
        if (context == null || !context.mounted) {
          rdgenDevicePasswords.discardSave(session);
        } else {
          await rdgenDevicePasswords.completeSave(context, session, passwordVerified: verified);
        }
      }));
    }""")
    connection = root/'src/server/connection.rs'
    if connection.exists():
        patch(connection, '    conn_audit_primary_auth: ConnAuditPrimaryAuth,',
              '    rdgen_password_verified: bool,\n    conn_audit_primary_auth: ConnAuditPrimaryAuth,')
        patch(connection, '            conn_audit_primary_auth: ConnAuditPrimaryAuth::None,',
              '            rdgen_password_verified: false,\n            conn_audit_primary_auth: ConnAuditPrimaryAuth::None,')
        patch(connection, '        self.lr = lr.clone();',
              '        self.rdgen_password_verified = false;\n        self.lr = lr.clone();')
        success = '                    self.update_failure_with_scope(failure, true, 0, FailureScope::Default);\n                    if !self.begin_trusted_device()'
        patch(connection, success, '                    self.rdgen_password_verified = true;\n' + success)
        anchor = '        if self.is_port_forward() {'
        source = connection.read_text(encoding='utf-8')
        pos = source.index(anchor, source.index('pi.platform_additions = serde_json::to_string'))
        source = source[:pos] + """        if self.rdgen_password_verified && matches!(self.conn_audit_primary_auth,
            ConnAuditPrimaryAuth::TemporaryPassword | ConnAuditPrimaryAuth::PermanentPassword) {
            let mut additions: serde_json::Map<String, serde_json::Value> =
                serde_json::from_str(&pi.platform_additions).unwrap_or_default();
            additions.insert("rdgen_password_verified".into(), json!(true));
            pi.platform_additions = serde_json::Value::Object(additions).to_string();
        }
""" + source[pos:]
        connection.write_text(source, encoding='utf-8')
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
    patch(client, '            } else if !password0.is_empty() {',
          '            } else if !password0.is_empty() && rdgen_local_password_allowed(&self.id) {')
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
