"""Desktop session titles from the authenticated accessible-device list."""
import json
from pathlib import Path


def add_peer_index(replace, model):
    replace(model, '  void _callbackPeerUpdate() {', """  final _rdgenPeerIndex = <String, Peer>{}.obs;
  Peer? rdgenPeerById(String id) => peers.isEmpty ? null : _rdgenPeerIndex[id];
  void _callbackPeerUpdate({String? changedId}) {
    if (changedId == null) {
      _rdgenPeerIndex.value = {for (final peer in peers) peer.id: peer};
    } else {
      _rdgenPeerIndex.refresh();
    }""")


def apply(root):
    edits = {}

    def replace(name, old, new):
        path = root/name
        text = edits.get(path, path.read_text(encoding='utf-8'))
        if text.count(old) != 1:
            raise ValueError('Incompatible session title anchor: '+name)
        edits[path] = text.replace(old, new, 1)

    common = 'flutter/lib/common.dart'
    replace(common, "import 'dart:async';", "import 'dart:async';\nimport 'models/rdgen_session_title.dart';")
    replace(common, 'String getWindowNameWithId(String id, {WindowType? overrideType}) {', '''String getWindowNameWithId(String id, {WindowType? overrideType}) {
  if (isDesktop && (overrideType ?? kWindowType) == WindowType.RemoteDesktop) {
    final title = rdgenSessionTitle(id);
    if (title != null) return title;
  }''')
    replace(common, 'String getDesktopTabLabel(String peerId, String alias) {', '''String getDesktopTabLabel(String peerId, String alias) {
  if (isDesktop && kWindowType == WindowType.RemoteDesktop) {
    final title = rdgenSessionTitle(peerId);
    if (title != null) return title;
  }''')
    # Resolve the current API endpoint synchronously in each desktop engine.
    ffi = 'src/flutter_ffi.rs'
    if (root / ffi).exists():
        replace(ffi, '    SyncReturn(get_local_option(key))', """    if key == "rdgen-current-api-endpoint" { return SyncReturn(get_api_server()); }
    SyncReturn(get_local_option(key))""")
    replace(common, 'String getWindowName({WindowType? overrideType}) {', """String? rdgenSessionTitle(String id) {
  if (bind.mainGetLocalOption(key: 'rdgen-session-titles-v1') == 'N') return null;
  final token = bind.mainGetLocalOption(key: 'access_token');
  if (token.isEmpty) return null;
  final server = bind.mainGetLocalOption(key: 'rdgen-current-api-endpoint');
  final peer = rdgenReadTitlePeer(token, server, id);
  return peer == null ? null : resolveSessionTitle(id, peer['alias'], peer['group']);
}

String getWindowName({WindowType? overrideType}) {""")

    model = 'flutter/lib/models/group_model.dart'
    replace(model, '  Future<bool> _getPeers(List<Peer> tmpPeers) async {\n    try {', '''  Future<bool> _getPeers(List<Peer> tmpPeers) async {
    final titlePeers = <String, dynamic>{};
    final titleToken = bind.mainGetLocalOption(key: 'access_token');
    final titleServer = await bind.mainGetApiServer();
    try {''')
    replace(model, '                final peer = PeerPayload.toPeer(peerPayload);', '''                final peer = PeerPayload.toPeer(peerPayload);
                titlePeers[peer.id] = {'alias': p['alias'], 'group': peer.device_group_name};''')
    replace(model, "      return true;\n    } catch (err) {\n      debugPrint('get accessible peers: $err');", '''      if (titleToken.isNotEmpty &&
          titleToken == bind.mainGetLocalOption(key: 'access_token') && titleServer == await bind.mainGetApiServer()) {
        await rdgenWriteTitlePeers(titleToken, titleServer, titlePeers);
      }
      return true;
    } catch (err) {
      debugPrint('get accessible peers: $err');''')
    replace(model, "import 'dart:convert';", "import 'dart:convert';\nimport 'rdgen_title_cache.dart';")
    replace(common, "import 'models/rdgen_session_title.dart';", "import 'models/rdgen_session_title.dart';\nimport 'models/rdgen_title_cache.dart';")
    add_peer_index(replace, model)
    replace(model, '    final oldOnlineIDs = peers.where((e) => e.online).map((e) => e.id).toList();',
            '    final oldOnlineIDs = peers.where((e) => e.online).map((e) => e.id).toSet();')
    replace(model, '    final titlePeers = <String, dynamic>{};',
            '    final titlePeers = <String, dynamic>{};\n    final positions = <String, int>{};')
    replace(model, """                int index = tmpPeers.indexWhere((e) => e.id == peer.id);
                if (index < 0) {
                  tmpPeers.add(peer);""", """                final index = positions[peer.id];
                if (index == null) {
                  positions[peer.id] = tmpPeers.length;
                  tmpPeers.add(peer);""")
    # Keep the name available when the optional device-names profile is disabled.
    replace(model, "                titlePeers[peer.id] =", """                peer.alias = p['alias'] is String ? (p['alias'] as String).trim() : '';
                titlePeers[peer.id] =""")
    edits[root/'flutter/lib/models/rdgen_title_cache.dart'] = Path(__file__).with_name('title_cache.dart').read_text(encoding='utf-8')
    settings = 'flutter/lib/desktop/pages/desktop_setting_page.dart'
    replace(settings, '      viewStyle(context),', '''      _Card(title: 'Interface', children: [
        _Checkbox(label: 'Use device aliases and groups in session titles',
          getValue: () => bind.mainGetLocalOption(key: 'rdgen-session-titles-v1') != 'N',
          setValue: (value) async {
            await bind.mainSetLocalOption(key: 'rdgen-session-titles-v1', value: value ? 'Y' : 'N');
          }),
      ]),
      viewStyle(context),''')
    translations = {'Interface': 'Интерфейс', 'Use device aliases and groups in session titles':
                    'Псевдонимы и группы устройств в заголовках сеансов'}
    for path in (root/'src/lang').glob('*.rs'):
        if path.name == 'en.rs':
            continue
        source = path.read_text(encoding='utf-8')
        anchor = '    ].iter().cloned().collect();'
        if source.count(anchor) != 1:
            raise ValueError('Incompatible session title translations: '+path.name)
        prefix, suffix = source.split(anchor)
        prefix = prefix.rstrip().removesuffix(',') + ','
        entries = ''.join('\n        ('+json.dumps(k)+', '+json.dumps(v if path.name == 'ru.rs' else '', ensure_ascii=False)+'),' for k, v in translations.items() if '"'+k+'"' not in source)
        edits[path] = prefix+entries+'\n'+anchor+suffix
    edits[root/'flutter/lib/models/rdgen_session_title.dart'] = Path(__file__).with_name('session_title.dart').read_text(encoding='utf-8')
    for path, text in edits.items():
        path.write_text(text, encoding='utf-8')
