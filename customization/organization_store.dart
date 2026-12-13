import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'rdgen_title_cache.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../common.dart';
import 'platform_model.dart';
import 'rdgen_session_work_groups.dart';
import 'rdgen_organization_api.dart';
import 'rdgen_device_refresh.dart';

/// Each engine shares the native local-option store, never credentials or bindings.
RdgenOrganizationApi rdgenStoredOrganizationApi(Uri base, String peer,
    Future<WorkGroupReply> Function(String, Uri, String?) request) {
  String account() {
    try {
      final data = jsonDecode(bind.mainGetLocalOption(key: 'user_info'));
      return (data['id'] ?? data['name'] ?? '').toString();
    } catch (_) { return ''; }
  }
  final owner = account();
  final key = 'rdgen-org-options-v1-' + base64Url.encode(utf8.encode(jsonEncode([base.toString(), owner, peer])));
  // Immutable shared name dictionary; each device stores only its allowed IDs
  // and names which differ from that dictionary. Concurrent writers can safely
  // publish different dictionary hashes before publishing their device manifests.
  final scope = sha256.convert(utf8.encode(jsonEncode([base.toString(), owner])));
  final dictionaryKey = 'rdgen-org-names-v2-$scope';
  final manifestKey = '$key-v2';
  bool current() => owner.isNotEmpty && account() == owner;
  String readCatalog() {
    if (!current()) return '';
    final raw = bind.mainGetLocalOption(key: manifestKey);
    if (raw.isEmpty) return bind.mainGetLocalOption(key: key);
    try {
      final metadata = jsonDecode(raw) as Map;
      final digest = metadata['dictionary'];
      final names = digest == '' ? const {} :
          jsonDecode(bind.mainGetLocalOption(key: '$dictionaryKey-$digest')) as Map;
      final extra = metadata['extra'] as Map;
      final rows = <Map<String, dynamic>>[];
      for (final id in metadata['ids'] as List) {
        final name = extra['$id'] ?? names['$id'];
        if (id is! int || name is! String) return '';
        rows.add({'id': id, 'name': name});
      }
      return jsonEncode({'saved_at': metadata['saved_at'], 'rows': rows});
    } on FormatException { return ''; } on TypeError { return ''; }
  }

  Future<void> writeCatalog(String raw) async {
    if (!current()) return;
    if (raw.isEmpty) {
      await bind.mainSetLocalOption(key: key, value: '');
      await bind.mainSetLocalOption(key: manifestKey, value: '');
      return;
    }
    final metadata = jsonDecode(raw) as Map;
    final rows = metadata['rows'] as List;
    var digest = bind.mainGetLocalOption(key: dictionaryKey);
    var names = <String, dynamic>{};
    if (digest.isNotEmpty) {
      try { names = jsonDecode(bind.mainGetLocalOption(key: '$dictionaryKey-$digest')) as Map<String, dynamic>; }
      on FormatException { digest = ''; } on TypeError { digest = ''; }
    }
    final changes = {for (final row in rows)
      if (names[row['id'].toString()] != row['name']) row['id'].toString(): row['name']};
    // Promote large changes (including the first broad device after a restricted
    // one) to a shared dictionary. Small differences stay in the device manifest.
    if (changes.isNotEmpty && (digest.isEmpty || changes.length > 32)) {
      names.addAll(changes);
      changes.clear();
      final contents = jsonEncode(names);
      digest = sha256.convert(utf8.encode(contents)).toString();
      await bind.mainSetLocalOption(key: '$dictionaryKey-$digest', value: contents);
      await bind.mainSetLocalOption(key: dictionaryKey, value: digest);
    }
    if (!current()) return;
    await bind.mainSetLocalOption(key: manifestKey, value: jsonEncode({
      'dictionary': digest, 'ids': [for (final row in rows) row['id']],
      'extra': changes, 'saved_at': metadata['saved_at'],
    }));
    if (bind.mainGetLocalOption(key: key).isNotEmpty) await bind.mainSetLocalOption(key: key, value: '');
  }
  late final RdgenOrganizationApi api;
  api = RdgenOrganizationApi(base, peer, request,
    onDeviceChanged: () async {
      if (owner.isNotEmpty && account() == owner) {
        if (api.alias != null) try {
          final token = bind.mainGetLocalOption(key: 'access_token');
          if (token.isNotEmpty) await rdgenUpdateTitleAlias(token, base.toString(), peer, api.alias!);
        } catch (_) { debugPrint('Server alias saved; local name cache refresh unavailable'); }
        await rdgenNotifyDeviceChanged(base, peer);
      }
    },
    readCatalog: readCatalog, writeCatalog: writeCatalog);
  return api;
}
