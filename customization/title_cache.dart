import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'platform_model.dart';

const _titleKey = 'rdgen-session-title-peers-v2';
String _previous = '';
Map _snapshot = const {};

String _scope(String token, String server) =>
    sha256.convert(utf8.encode(jsonEncode([server, token]))).toString();

Map? rdgenReadTitlePeer(String token, String server, String id) {
  if (token.isEmpty || server.isEmpty) return null;
  final raw = bind.mainGetLocalOption(key: _titleKey);
  if (raw != _previous) {
    _previous = raw;
    _snapshot = const {};
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Map && parsed['peers'] is Map) _snapshot = parsed;
    } on FormatException { return null; }
  }
  if (_snapshot['scope'] != _scope(token, server)) return null;
  return _snapshot['peers'][id] as Map?;
}

Future<void> rdgenWriteTitlePeers(String token, String server, Map peers) async {
  if (server != await bind.mainGetApiServer() || token != bind.mainGetLocalOption(key: 'access_token')) return;
  await bind.mainSetLocalOption(key: _titleKey, value: jsonEncode({'scope': _scope(token, server), 'peers': peers}));
  // The old title snapshot contains no server identity and cannot be migrated safely.
  if (bind.mainGetLocalOption(key: 'rdgen-session-title-peers-v1').isNotEmpty) {
    await bind.mainSetLocalOption(key: 'rdgen-session-title-peers-v1', value: '');
  }
}

Future<void> rdgenUpdateTitleAlias(String token, String server, String id, String alias) async {
  final previous = rdgenReadTitlePeer(token, server, id);
  if (previous == null) return;
  final peers = Map.of(_snapshot['peers'] as Map);
  peers[id] = {...previous, 'alias': alias};
  await rdgenWriteTitlePeers(token, server, peers);
}
