import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'platform_model.dart';

// All Flutter engines in the client load the same Rust library. Compare and
// exchange prevents a stale response from erasing a newer grant in another tab.
final rdgenPasswordGrantBroker = RdgenPasswordGrantBroker(
  currentToken: () => bind.mainGetLocalOption(key: 'access_token'),
  currentServer: () => bind.mainGetApiServer(),
  native: (key) => bind.mainGetCommonSync(key: key),
);

void rdgenConfirmationEvent(String event) {
  try {
    bind.mainGetCommonSync(key: 'rdgen-confirmation-event:$event');
  } catch (_) {
    // Diagnostic output must never affect authentication.
  }
}

class RdgenPasswordGrantBroker {
  final String Function() currentToken;
  final Future<String> Function() currentServer;
  final String Function(String)? native;
  String _memory = '';

  RdgenPasswordGrantBroker({
    required this.currentToken,
    required this.currentServer,
    this.native,
  });

  bool _exchange(String old, String next) {
    if (native != null) {
      return native!('rdgen-confirmation-cas:${jsonEncode([old, next])}') == 'ok';
    }
    if (_memory != old) return false;
    _memory = next;
    return true;
  }

  Future<Map<String, dynamic>?> handle(dynamic request) async {
    if (request is! Map) return null;
    final token = currentToken();
    final server = await currentServer();
    if (token.isEmpty || token != currentToken() ||
        request['token'] != token || request['server'] != server) return null;
    final scope = sha256.convert(utf8.encode(jsonEncode([token, server]))).toString();
    for (var attempt = 0; attempt < 3; attempt++) {
      final old = native?.call('rdgen-confirmation-read') ?? _memory;
      if (token != currentToken()) return null;
      final now = DateTime.now().millisecondsSinceEpoch;
      Map<String, dynamic>? entry = old.isEmpty ? null : jsonDecode(old);
      if (entry?['scope'] != scope || (entry?['expires'] as int? ?? 0) <= now) {
        entry = null;
      }
      switch (request['operation']) {
        case 'write':
          final grant = request['grant'];
          final expires = request['expires'];
          final day = request['remember_day'] == true;
          if (grant is! String || grant.isEmpty || expires is! int ||
              expires <= now || expires > now + 90000000) return null;
          // Even just before midnight a short confirmation must not displace
          // an explicit end-of-day choice.
          if (entry?['remember_day'] == true &&
              (!day || (entry!['expires'] as int) > expires)) break;
          entry = {'scope': scope, 'grant': grant, 'expires': expires, 'remember_day': day};
          break;
        case 'clear':
          if (request['grant'] == null || request['grant'] == entry?['grant']) {
            entry = null;
          }
          break;
        case 'read':
          break;
        default:
          return null;
      }
      final next = entry == null ? '' : jsonEncode(entry);
      if (next != old && !_exchange(old, next)) continue;
      return {'supported': true, 'confirmation': entry == null ? null : {
        'grant': entry['grant'],
        'expires': entry['expires'],
        'remember_day': entry['remember_day'],
      }};
    }
    return null;
  }
}
