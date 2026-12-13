import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart';
import 'platform_model.dart';

class RdgenPasswordPolicy {
  final bool owned, canSave, rememberUntilEndOfDay, hasSavedPassword, canReveal;
  const RdgenPasswordPolicy({this.owned = false, this.canSave = false,
    this.rememberUntilEndOfDay = false, this.hasSavedPassword = false,
    this.canReveal = false});
}

// Capability metadata only. Passwords never enter this cache or local options.
class RdgenPasswordPolicies {
  final http.Client Function() clientFactory;
  final String Function(String) getOption;
  final Future<void> Function(String, String) setOption;
  final Future<String> Function() currentServer;
  RdgenPasswordPolicies(
      {http.Client Function()? clientFactory,
      String Function(String)? getOption,
      Future<void> Function(String, String)? setOption,
      Future<String> Function()? currentServer})
      : clientFactory = clientFactory ?? http.Client.new,
        getOption = getOption ?? ((key) => bind.mainGetLocalOption(key: key)),
        setOption = setOption ??
            ((key, value) => bind.mainSetLocalOption(key: key, value: value)),
        currentServer = currentServer ?? (() => bind.mainGetApiServer());
  final Map<String, Future<RdgenPasswordPolicy>> _pending = {};
  Future<void> cachePresence(String token, String server, List<String> ids) async {
    if (token != getOption('access_token') || server != await currentServer()) return;
    await setOption('rdgen-password-presence', jsonEncode({
      'scope': sha256.convert(utf8.encode('$token\n$server')).toString(),
      'expires': DateTime.now().millisecondsSinceEpoch + 300000,
      'ids': ids,
    }));
  }

  bool _hasCachedPassword(String scope, String id) {
    try {
      final data = jsonDecode(getOption('rdgen-password-presence'));
      return data is Map && data['scope'] == scope &&
        data['expires'] is int && data['expires'] > DateTime.now().millisecondsSinceEpoch &&
        data['ids'] is List && data['ids'].contains(id);
    } catch (_) {
      return false;
    }
  }
  Future<void> acceptCapabilities(
      String token, String server, dynamic caps) async {
    if (token != getOption('access_token') || server != await currentServer())
      return;
    final scope = sha256.convert(utf8.encode('$token\n$server')).toString();
    await setOption(
        'rdgen-password-policy-support',
        caps is Map && caps['version'] == 1 && caps['policy_version'] == 1
            ? scope
            : '');
    await setOption('rdgen-password-day-support',
        caps is Map && caps['version'] == 1 &&
        caps['remember_until_end_of_day_supported'] == true ? scope : '');
  }

  Future<RdgenPasswordPolicy> load(String id) async {
    final token = getOption('access_token');
    final server = await currentServer();
    final scope = sha256.convert(utf8.encode('$token\n$server')).toString();
    if (getOption('rdgen-password-policy-support') != scope) {
      await setOption('rdgen-password-owner-$id', '');
      return const RdgenPasswordPolicy();
    }
    final key = '$scope:$id';
    if (_pending.containsKey(key)) return _pending[key]!;
    final future = _load(id, token, server, scope);
    _pending[key] = future;
    try {
      return await future;
    } finally {
      _pending.remove(key);
    }
  }

  Future<RdgenPasswordPolicy> _load(
      String id, String token, String server, String scope) async {
    var result = const RdgenPasswordPolicy();
    final client = clientFactory();
    try {
      final base = Uri.parse(server);
      if (token.isNotEmpty && base.scheme == 'https' && base.userInfo.isEmpty) {
        final request = http.Request(
            'GET',
            base.replace(
                path: base.path.replaceFirst(RegExp(r'/$'), '') +
                    '/api/statusdesk/devices/${Uri.encodeComponent(id)}/password-policy',
                query: '',
                fragment: ''))
          ..followRedirects = false;
        request.headers['Authorization'] = 'Bearer $token';
        request.headers['Accept'] = 'application/json';
        final response = await (() async =>
                http.Response.fromStream(await client.send(request)))()
            .timeout(const Duration(seconds: 8));
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          if (data is Map && data['version'] == 1) {
            result = RdgenPasswordPolicy(
                owned: data['is_owned'] == true,
                canReveal: data['can_reveal'] == true,
                hasSavedPassword: data['has_saved_password'] is bool
                    ? data['has_saved_password'] == true : _hasCachedPassword(scope, id),
                rememberUntilEndOfDay: getOption('rdgen-password-day-support') == scope,
                canSave:
                    data['can_save'] == true && data['can_reveal'] == true);
          }
        }
      }
    } catch (_) {
      // Old servers and unavailable policies deny both forms of remembering.
    } finally {
      client.close();
    }
    if (token != getOption('access_token') || server != await currentServer())
      return const RdgenPasswordPolicy();
    await setOption(
        'rdgen-password-owner-$id',
        result.owned
            ? '$scope:${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 300}'
            : '');
    return result;
  }
}

final rdgenPasswordPolicies = RdgenPasswordPolicies();
