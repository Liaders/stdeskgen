import 'platform_model.dart';

// Installed by the existing desktop window manager. Grant values stay in memory.
Future<dynamic> Function(Map<String, dynamic>)? rdgenPasswordGrantTransport;

Future<dynamic> rdgenPasswordGrantRequest(Map<String, dynamic> request) async =>
    rdgenPasswordGrantTransport == null ? null : await rdgenPasswordGrantTransport!(request);

class RdgenPasswordGrantBroker {
  final String Function() currentToken;
  final Future<String> Function() currentServer;
  Map<String, dynamic>? _confirmation;

  RdgenPasswordGrantBroker({
    required this.currentToken,
    required this.currentServer,
  });

  Future<Map<String, dynamic>?> handle(dynamic request) async {
    if (request is! Map) return null;
    final token = currentToken();
    final server = await currentServer();
    if (token.isEmpty || token != currentToken() ||
        request['token'] != token || request['server'] != server) return null;
    if (_confirmation?['token'] != token || _confirmation?['server'] != server ||
        (_confirmation?['expires'] as int? ?? 0) <= DateTime.now().millisecondsSinceEpoch) {
      _confirmation = null;
    }
    switch (request['operation']) {
      case 'write':
        final grant = request['grant'];
        final expires = request['expires'];
        final now = DateTime.now().millisecondsSinceEpoch;
        if (grant is! String || grant.isEmpty || expires is! int ||
            expires <= now || expires > now + 90000000) return null;
        if (_confirmation?['remember_day'] == true &&
            (_confirmation!['expires'] as int) > expires) break;
        _confirmation = {
          'token': token, 'server': server, 'grant': grant, 'expires': expires,
          'remember_day': request['remember_day'] == true,
        };
        break;
      case 'clear':
        if (request['grant'] == null || request['grant'] == _confirmation?['grant']) {
          _confirmation = null;
        }
        break;
      case 'read':
        break;
      default:
        return null;
    }
    return {'supported': true, 'confirmation': _confirmation == null ? null : {
      'grant': _confirmation!['grant'],
      'expires': _confirmation!['expires'],
      'remember_day': _confirmation!['remember_day'],
    }};
  }
}

final rdgenPasswordGrantBroker = RdgenPasswordGrantBroker(
  currentToken: () => bind.mainGetLocalOption(key: 'access_token'),
  currentServer: () => bind.mainGetApiServer(),
);
