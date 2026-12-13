"""Desktop-only refresh over unchanged client APIs."""
from pathlib import Path


def add_group_refresh(root, edits, replace, android=False):
    model = 'flutter/lib/models/group_model.dart'
    replace(model, "import 'dart:convert';", """import 'dart:convert';
import 'dart:async';
import 'rdgen_group_refresh.dart';
import 'rdgen_organization_data.dart';
import 'rdgen_device_refresh.dart';""")
    replace(model, '  Future<void> pull({force = true, quiet = false}) async {', """  final _rdgenRefresh = RdgenGroupRefresh();
  late final rdgenOrganizations = RdgenOrganizationData();
  String? _rdgenToken;
  String? _rdgenServer;

  Future<void> pull({force = true, quiet = false, bool rdgenCatalog = false}) async {
    if (!isDesktop) return _rdgenOriginalPull(force: force, quiet: quiet);
    if (bind.isDisableGroupPanel() || !gFFI.userModel.isLogin) return;
    final token = bind.mainGetLocalOption(key: 'access_token');
    final server = await bind.mainGetApiServer();
    return _rdgenRefresh.run('$server\\n$token', () async {
      final changed = _rdgenToken != token || _rdgenServer != server;
      if (_rdgenToken != null && changed) await reset();
      _rdgenToken = token;
      _rdgenServer = server;
      await loadCache();
      await Future.wait<void>([
        _rdgenOriginalPull(force: force || changed, quiet: quiet),
        rdgenOrganizations.reload(force: rdgenCatalog),
      ]);
      if (initialized && token == bind.mainGetLocalOption(key: 'access_token') &&
          server == await bind.mainGetApiServer() && _statusCode != 401) _saveCache();
    }, catalog: rdgenCatalog);
  }

  Future<void> _rdgenOriginalPull({force = true, quiet = false}) async {""")
    replace(model, '  Future<void> loadCache() async {', """  Future<void>? _rdgenCacheLoading;
  Future<void> loadCache() {
    if (!isDesktop) return _rdgenOriginalLoadCache();
    // main.dart calls this before restoring the account; do not consume its one-shot read.
    if (!gFFI.userModel.isLogin) return Future<void>.value();
    return _rdgenCacheLoading ??= _rdgenOriginalLoadCache().whenComplete(() {
      _rdgenCacheLoading = null;
    });
  }
  Future<void> _rdgenOriginalLoadCache() async {""")
    replace(model, '    initialized = true;', """    if (isDesktop && (_rdgenToken != bind.mainGetLocalOption(key: 'access_token') ||
        _rdgenServer != await bind.mainGetApiServer())) return;
    initialized = true;""")
    replace(model, '    deviceGroups.value = tmpDeviceGroups;', """    if (isDesktop && (_rdgenToken != bind.mainGetLocalOption(key: 'access_token') ||
        _rdgenServer != await bind.mainGetApiServer())) return;
    deviceGroups.value = tmpDeviceGroups;""")
    replace(model, '    final api = "${await bind.mainGetApiServer()}/api/device-group/accessible";', """    if (isDesktop && _rdgenRefresh.catalogFresh) {
      tmpDeviceGroups.addAll(deviceGroups);
      return true;
    }
    final api = "${await bind.mainGetApiServer()}/api/device-group/accessible";""")
    path = root/model
    source = edits[path]
    if source.count('      final pageSize = 100;') != 3:
        raise ValueError('Incompatible group pagination')
    source = source.replace('      final pageSize = 100;', '      final pageSize = isDesktop ? 500 : 100;')
    source = source.replace('        final resp = await http.get(uri, headers: getHttpHeaders());',
        """        final requestToken = bind.mainGetLocalOption(key: 'access_token');
        final resp = await http.get(uri, headers: getHttpHeaders());
        if (isDesktop && requestToken != bind.mainGetLocalOption(key: 'access_token')) return false;""")
    anchor = '      } while (current * pageSize < total);\n      return true;'
    if source.count(anchor) not in (2, 3): raise ValueError('Incompatible group completion anchor')
    source = source.replace(anchor, """      } while (current * pageSize < total);
      if (isDesktop && _rdgenServer == await bind.mainGetApiServer() &&
          _rdgenToken == bind.mainGetLocalOption(key: 'access_token')) {
        deviceGroups.value = List<DeviceGroupPayload>.of(tmpDeviceGroups);
        _rdgenRefresh.catalogAt = DateTime.now();
      }
      return true;""", 1)
    if source.count('    initialized = false;\n    groupLoadError') != 1: raise ValueError('Incompatible group reset anchor')
    source = source.replace('    initialized = false;\n    groupLoadError', """    initialized = false;
    _cacheLoadOnceFlag = false;
    _rdgenRefresh.catalogAt = null;
    if (isDesktop) rdgenOrganizations.reset();
    groupLoadError""", 1)
    edits[path] = source
    if 'Peer? rdgenPeerById(' not in edits[path]:
        from session_titles import add_peer_index
        add_peer_index(replace, model)
        source = edits[path]
    # Keep the mobile sequence unchanged; desktop requests have independent URLs.
    start = source.index('    List<DeviceGroupPayload> tmpDeviceGroups =')
    end = source.index('    if (isDesktop && (_rdgenToken', start)
    original_fetch = source[start:end]
    declarations = '''    List<DeviceGroupPayload> tmpDeviceGroups = List.empty(growable: true);
    List<UserPayload> tmpUsers = List.empty(growable: true);
    List<Peer> tmpPeers = List.empty(growable: true);
'''
    mobile_fetch = original_fetch
    for declaration in declarations.splitlines(keepends=True):
        if mobile_fetch.count(declaration) != 1:
            raise ValueError('Incompatible accessible-list declarations')
        mobile_fetch = mobile_fetch.replace(declaration, '', 1)
    edits[path] = source[:start] + declarations + '''    if (isDesktop) {
      _statusCode = 200;
      final results = await Future.wait<bool>([
        _getDeviceGroups(tmpDeviceGroups),
        _getUsers(tmpUsers),
        _getPeers(tmpPeers),
      ]);
      if (_statusCode == 401 || !results[1] || !results[2]) return;
      if (!results[0]) tmpDeviceGroups..clear()..addAll(deviceGroups);
      tmpDeviceGroups.sort((a, b) => a.name.compareTo(b.name));
    } else {
''' + mobile_fetch + '''    }
''' + source[end:]
    source = edits[path]
    if source.count('        _statusCode = resp.statusCode;') != 3:
        raise ValueError('Incompatible accessible-list HTTP status anchors')
    edits[path] = source.replace('        _statusCode = resp.statusCode;', '''        // An overlapping successful request must not erase an auth failure.
        if (!isDesktop || _statusCode != 401) _statusCode = resp.statusCode;''')
    replace(model, '      _saveCache();', '      if (!isDesktop) _saveCache();')
    replace(model, '      bind.mainSaveGroup(json: jsonEncode(map));', '''      if (isDesktop) {
        unawaited(bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1',
            value: jsonEncode(map)).catchError((Object _) {
          debugPrint('Failed to save accessible-device cache');
        }));
      } else {
        bind.mainSaveGroup(json: jsonEncode(map));
      }''')
    replace(model, '      final cache = await bind.mainLoadGroup();', '''      final cache = isDesktop
          ? bind.mainGetLocalOption(key: 'rdgen-accessible-cache-v1')
          : await bind.mainLoadGroup();''')
    replace(model, '        _callbackPeerUpdate();', '''        _callbackPeerUpdate();
        if (isDesktop) platformFFI.tryHandle({'name': LoadEvent.group});''')
    replace(model, '    await bind.mainClearGroup();', '''    if (isDesktop) await bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1', value: '');
    await bind.mainClearGroup();''')
    peer_cache = "e.toGroupCacheJson()..['alias'] = e.alias" if "e.toGroupCacheJson()..['alias']" in edits[path] else 'e.toGroupCacheJson()'
    replace(model, "'peers': peers.map((e) => " + peer_cache + ").toList()", """'peers': peers.map((e) => isDesktop
            ? {...e.toGroupCacheJson(), 'loginName': e.loginName, 'alias': e.alias}
            : (""" + peer_cache + ")).toList()")
    replace(model, '    peersModel = Peers(', """    if (isDesktop) rdgenRefreshVisibleDevice = (id) async {
      await rdgenOrganizations.refreshDevice(id);
      // Assignment can make a previously inaccessible device visible. Reload
      // the authorized peers only in that case; keep the organization catalog.
      if (rdgenPeerById(id) == null) await pull(force: true);
      final peer = rdgenPeerById(id);
      try {
        if (peer != null) {
          final alias = await rdgenOrganizations.readAlias(id);
          if (alias != null) peer.alias = alias;
        }
      } finally {
        peers.refresh();
        _callbackPeerUpdate(changedId: id);
        _saveCache();
        platformFFI.tryHandle({'name': LoadEvent.group});
      }
    };
    peersModel = Peers(""")
    replace(model, '        "access_token": bind.mainGetLocalOption(key: \'access_token\'),', '''        "access_token": bind.mainGetLocalOption(key: 'access_token'),
        'rdgen_server': _rdgenServer,
        'rdgen_organizations': isDesktop ? rdgenOrganizations.cachedGroups : null,''')
    replace(model, "      if (data == null || data['access_token'] != access_token) return;", """      if (data == null || data['access_token'] != access_token) return;
      if (isDesktop && (data['rdgen_server'] != await bind.mainGetApiServer() ||
          access_token != bind.mainGetLocalOption(key: 'access_token'))) return;
      if (isDesktop) rdgenOrganizations.restoreCachedGroups(data['rdgen_organizations'], access_token);""")
    replace('flutter/lib/models/user_model.dart', '    _updateLocalUserInfo();', '''    _updateLocalUserInfo();
    if (isDesktop) unawaited(gFFI.groupModel.loadCache());''')
    page = root/'flutter/lib/common/widgets/peer_tab_page.dart'
    text = edits.get(page, page.read_text(encoding='utf-8'))
    text = text.replace('groupModel.pull(force: hint == null)',
        'groupModel.pull(force: hint == null, rdgenCatalog: hint == null)')
    edits[page] = text
    # _rdgenServer and _rdgenToken describe the snapshot, including while
    # an await is yielding to a server switch or a logout.
    replace(model, "import 'rdgen_group_refresh.dart';",
            "import 'rdgen_group_refresh.dart';\nimport 'package:crypto/crypto.dart' show sha256;")
    replace(model, '  String? _rdgenServer;', '''  String? _rdgenServer;
  String _rdgenOwner = '';

  String _rdgenCacheKey(String server, String owner) {
    final identity = utf8.encode(jsonEncode([server, owner]));
    return 'rdgen-accessible-cache-v2-${sha256.convert(identity)}';
  }
  String _rdgenSessionStamp(String token) => sha256.convert(utf8.encode(token)).toString();''')
    pub = root/'flutter/pubspec.yaml'
    if pub.exists() and '\n  crypto:' not in edits.get(pub, pub.read_text(encoding='utf-8')):
        replace('flutter/pubspec.yaml', '\ndependencies:\n', '\ndependencies:\n  crypto: ^3.0.3\n')
    replace(model, "    return _rdgenRefresh.run('$server\\n$token',", '''    final owner = gFFI.userModel.userName.value;
    if (owner.isEmpty || token.isEmpty) return;
    return _rdgenRefresh.run(jsonEncode([server, owner, token]),''')
    replace(model, '      _rdgenToken = token;', '''      if (token != bind.mainGetLocalOption(key: 'access_token') ||
          owner != gFFI.userModel.userName.value || server != await bind.mainGetApiServer()) return;
      _rdgenOwner = owner;
      _rdgenToken = token;''')
    replace(model, '      final changed = _rdgenToken != token || _rdgenServer != server;',
            '      final changed = _rdgenToken != token || _rdgenServer != server || _rdgenOwner != owner;')
    replace(model, '    if (_statusCode == 401) {\n      gFFI.userModel.reset', '''    if (_statusCode == 401) {
      final server = _rdgenServer;
      final rejected = _rdgenToken;
      if (server != null && _rdgenOwner.isNotEmpty) {
        await bind.mainSetLocalOption(key: _rdgenCacheKey(server, _rdgenOwner), value: '');
      }
      if (rejected != bind.mainGetLocalOption(key: 'access_token') ||
          server != await bind.mainGetApiServer()) return;
      gFFI.userModel.reset''')
    replace(model, "      if (isDesktop) {\n        unawaited(bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1',", '''      if (isDesktop) {
        final server = _rdgenServer;
        final token = _rdgenToken;
        if (server == null || token == null || token.isEmpty || _rdgenOwner.isEmpty ||
            _rdgenOwner != gFFI.userModel.userName.value ||
            token != bind.mainGetLocalOption(key: 'access_token')) return;
        map.remove('access_token');
        map['rdgen_session'] = _rdgenSessionStamp(token);
        unawaited(bind.mainSetLocalOption(key: _rdgenCacheKey(server, _rdgenOwner),''')
    replace(model, """      final cache = isDesktop
          ? bind.mainGetLocalOption(key: 'rdgen-accessible-cache-v1')
          : await bind.mainLoadGroup();""", """      final server = await bind.mainGetApiServer();
      final owner = gFFI.userModel.userName.value;
      if (owner.isEmpty) { _cacheLoadOnceFlag = false; return; }
      final key = _rdgenCacheKey(server, owner);
      var cache = bind.mainGetLocalOption(key: key);
      final legacy = cache.isEmpty;
      if (legacy) cache = bind.mainGetLocalOption(key: 'rdgen-accessible-cache-v1');
      if (cache.isEmpty) return;""")
    replace(model, """      if (data == null || data['access_token'] != access_token) return;
      if (isDesktop && (data['rdgen_server'] != await bind.mainGetApiServer() ||
          access_token != bind.mainGetLocalOption(key: 'access_token'))) return;""", """      if (server != await bind.mainGetApiServer() || owner != gFFI.userModel.userName.value ||
          access_token != bind.mainGetLocalOption(key: 'access_token')) return;
      final stamp = _rdgenSessionStamp(access_token);
      if (data is! Map || data['rdgen_server'] != server ||
          (legacy ? data['access_token'] != access_token : data['rdgen_session'] != stamp)) {
        if (legacy) await bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1', value: '');
        return;
      }
      _rdgenToken = access_token;
      _rdgenServer = server;
      _rdgenOwner = owner;
      if (legacy) {
        data.remove('access_token');
        data['rdgen_session'] = stamp;
        await bind.mainSetLocalOption(key: key, value: jsonEncode(data));
        await bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1', value: '');
        if (access_token != bind.mainGetLocalOption(key: 'access_token') ||
            owner != gFFI.userModel.userName.value || server != await bind.mainGetApiServer()) return;
      }""")
    replace(model, "    if (isDesktop) await bind.mainSetLocalOption(key: 'rdgen-accessible-cache-v1', value: '');", """    _rdgenOwner = '';
    _rdgenServer = null;
    _rdgenToken = null;
    groupLoading.value = false;""")
    if android:
        edits[path] = edits[path].replace('isDesktop', '(isDesktop || isAndroid)')
        user = root/'flutter/lib/models/user_model.dart'
        edits[user] = edits[user].replace('if (isDesktop) unawaited(gFFI.groupModel.loadCache())',
            'if (isDesktop || isAndroid) unawaited(gFFI.groupModel.loadCache())')
    for name in ['group_refresh', 'device_refresh', 'organization_data',
                 'organization_catalog', 'session_work_groups']:
        edits[root/f'flutter/lib/models/rdgen_{name}.dart'] = Path(__file__).with_name(name+'.dart').read_text(encoding='utf-8')
