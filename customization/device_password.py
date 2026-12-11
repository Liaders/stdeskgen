"""Integrate Console password capabilities without persisting secrets or grants."""
from pathlib import Path

def apply(root):
    for name in ['device_password','password_clipboard','password_clipboard_stub']:
        (root/f'flutter/lib/models/rdgen_{name}.dart').write_text(
            Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8'),encoding='utf-8')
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
