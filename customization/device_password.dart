import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../common.dart';
import '../common/formatter/id_formatter.dart';
import 'platform_model.dart';
import 'rdgen_device_password_policy.dart';
import 'rdgen_password_grants.dart';
import 'rdgen_device_refresh.dart';
bool rdgenVerifiedDevicePassword(dynamic additions) {
  if (additions is! String || additions.isEmpty) return false;
  try {
    final data = jsonDecode(additions);
    return data is Map && data['rdgen_password_verified'] == true;
  } on FormatException { return false; }
}

final rdgenDevicePasswords = RdgenDevicePasswords();

class _SessionPasswordFlow {
  final ended = Completer<void>();
  final settled = Completer<void>();
  bool get stopped => ended.isCompleted;
  void stop() { if (!stopped) ended.complete(); }
}

class RdgenDevicePasswords extends ChangeNotifier {
  final http.Client Function() clientFactory;
  final RdgenPasswordPolicies policies;
  final String Function() currentToken;
  final Future<String> Function() currentServer;
  final Future<http.Response> Function(http.Request)? requestOverride;
  final Future<dynamic> Function(Map<String, dynamic>) grantTransport;
  RdgenDevicePasswords(
      {http.Client Function()? clientFactory,
      RdgenPasswordPolicies? policies,
      String Function()? currentToken,
      Future<String> Function()? currentServer,
      Future<dynamic> Function(Map<String, dynamic>)? grantTransport,
      this.requestOverride})
      : clientFactory = clientFactory ?? http.Client.new,
        policies = policies ?? rdgenPasswordPolicies,
        currentToken = currentToken ??
            (() => bind.mainGetLocalOption(key: 'access_token')),
        currentServer = currentServer ?? (() => bind.mainGetApiServer()),
        grantTransport = grantTransport ?? rdgenPasswordGrantBroker.handle;
  final Map<String, Map<String, dynamic>> _devices = {};
  final Map<String, ({String id, String password, String token, String server, String? accountPassword, bool rememberDay})>
      _pendingSaves = {};
  String _token = '', _server = '';
  String? _grant;
  bool _busy = false;
  bool _informationOpen = false;
  int _generation = 0;
  DateTime? _expires, _retryAt;
  bool see = false, reveal = false, open = false;
  bool bulkDeleteSupported = false, canDeleteAll = false;
  bool rememberDaySupported = false;
  bool _rememberedDay = false;
  final Set<String> _serverPasswordAttempts = {};
  final Map<String, _SessionPasswordFlow> _sessionFlows = {};
  final Set<String> _finishedChallenges = {};
  final Set<String> _cancelledIdentity = {};
  bool get hasRememberedConfirmation => authorized && _rememberedDay &&
      _grant != null && _expires != null && DateTime.now().isBefore(_expires!);
  void reset() {
    for (final flow in _sessionFlows.values) { flow.stop(); }
    _finishedChallenges.clear();
    _cancelledIdentity.clear();
    if (_token.isNotEmpty) unawaited(_sharedGrant('clear', token: _token, server: _server,
      grant: _grant));
    _generation++;
    _grant = null;
    _rememberedDay = false;
    rememberDaySupported = false;
    _expires = null;
    _retryAt = null;
    _token = '';
    _server = '';
    _devices.clear();
    _pendingSaves.clear();
    _serverPasswordAttempts.clear();
    see = false;
    reveal = false;
    open = false;
    bulkDeleteSupported = false;
    canDeleteAll = false;
    notifyListeners();
  }

  Future<bool> current(String token, String server) async =>
      token.isNotEmpty &&
      token == currentToken() &&
      server == await currentServer();

  Future<dynamic> _sharedGrant(String operation, {String? token, String? server,
      String? grant}) async {
    final request = {
      'operation': operation,
      'token': token ?? _token,
      'server': server ?? _server,
      if (grant != null) 'grant': grant,
      if (operation == 'write') ...{
        'grant': _grant, 'expires': _expires?.millisecondsSinceEpoch,
        'remember_day': _rememberedDay,
      },
    };
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) rdgenConfirmationEvent('shared_retry');
      try {
        final response = await grantTransport(request).timeout(const Duration(seconds: 2));
        if (response is! Map || response['supported'] != true ||
            !response.containsKey('confirmation')) continue;
        final data = response['confirmation'];
        if (data == null && operation != 'write') return response;
        if (data is! Map || data['grant'] is! String || (data['grant'] as String).isEmpty ||
            data['expires'] is! int || data['expires'] <= DateTime.now().millisecondsSinceEpoch) continue;
        if (operation == 'write') {
          final day = data['remember_day'] == true;
          if (!day && (request['remember_day'] == true || data['grant'] != request['grant'])) continue;
        }
        return response;
      } catch (_) {
        // Never log the exception: the bridge arguments contain a grant.
      }
    }
    rdgenConfirmationEvent('${operation}_failed');
    return null;
  }

  Future<void> refreshConfirmation() async {
    final token = _token, server = _server, generation = _generation;
    if (!await current(token, server)) return;
    final response = await _sharedGrant('read');
    if (!await current(token, server) || generation != _generation ||
        response is! Map || response['supported'] != true) return;
    final data = response['confirmation'];
    _grant = null;
    _expires = null;
    _rememberedDay = false;
    if (data is Map && data['grant'] is String && data['expires'] is int &&
        data['expires'] > DateTime.now().millisecondsSinceEpoch) {
      _grant = data['grant'];
      _expires = DateTime.fromMillisecondsSinceEpoch(data['expires']);
      _rememberedDay = data['remember_day'] == true;
    }
  }

  void accept(String token, String server, List<Map<String, dynamic>> pages) {
    final caps = pages.isEmpty ? null : pages.first['device_passwords'];
    final valid = caps is Map &&
        caps['version'] == 1 &&
        pages.every(
            (p) => jsonEncode(p['device_passwords']) == jsonEncode(caps));
    if (_token != token || _server != server) {
      _generation++;
      _grant = null;
      _expires = null;
      _retryAt = null;
    }
    _token = token;
    _server = server;
    _devices.clear();
    see = valid && caps['can_see_presence'] == true;
    rememberDaySupported = valid && caps['remember_until_end_of_day_supported'] == true;
    reveal = valid && caps['can_reveal'] == true;
    open = valid && caps['can_open_device_page'] == true;
    bulkDeleteSupported = valid && caps['bulk_delete_version'] == 1;
    canDeleteAll = bulkDeleteSupported && caps['can_delete_all'] == true;
    if (valid)
      for (final page in pages) {
        for (final row in page['data'] as List) {
          if (row is Map && row['id'] is String)
            _devices[row['id']] = {
              'has_saved_password': row['has_saved_password'] == true,
              'device_page_path': row['device_page_path'],
              'alias': row['alias'] is String ? row['alias'] : '',
            };
        }
      }
    unawaited(policies.acceptCapabilities(token, server, valid ? caps : null));
    unawaited(policies.cachePresence(token, server,
        _devices.entries.where((e) => e.value['has_saved_password'] == true)
            .map((e) => e.key).toList()));
    notifyListeners();
  }

  bool get authorized => _token.isNotEmpty && _token == currentToken();
  bool has(String id) =>
      authorized && see && _devices[id]?['has_saved_password'] == true;
  bool canConnect(String id) => has(id) && (_devices[id]?['can_reveal'] as bool? ?? reveal);

  Future<void> showPasswordInformation(BuildContext context, String id) async {
    if (_informationOpen || !has(id)) return;
    _informationOpen = true;
    try {
      final generation = _generation;
      final key = await automaticPreferenceKey(id);
      if (!context.mounted || generation != _generation || !has(id)) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Row(children: [
            Container(
              width: 42, height: 42,
              decoration: BoxDecoration(color: const Color(0xff3a301d),
                borderRadius: BorderRadius.circular(11)),
              child: const Center(child: CustomPaint(
                size: Size(16, 16), painter: RdgenPasswordKeyPainter()))),
            const SizedBox(width: 14),
            Expanded(child: Text(translate('Password saved on server'))),
          ]),
          content: SizedBox(width: 500, child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translate('This device has a password saved on the server.')),
              const SizedBox(height: 18),
              Text(translate('When connecting, choose the following option in the device password window:')),
              const SizedBox(height: 6),
              Text(translate('Connect using password from server'),
                style: const TextStyle(color: Color(0xfff0c466), fontWeight: FontWeight.w600)),
              const SizedBox(height: 18),
              Text(translate('You may be asked to confirm your identity with your account password.')),
              if (key != null && canConnect(id)) ...[
                const Divider(height: 24),
                RdgenAutomaticPasswordOption(service: this, id: id, preferenceKey: key),
              ],
            ])),
          actions: [
            ElevatedButton(onPressed: () => Navigator.pop(c),
              child: Text(translate('Got it'))),
          ]));
    } finally {
      _informationOpen = false;
    }
  }

  Future<void> prepareDevice(String id, RdgenPasswordPolicy policy,
      {String? expectedToken, String? expectedServer}) async {
    final token = expectedToken ?? currentToken(), server = expectedServer ?? await currentServer();
    if (!await current(token, server)) return;
    if (_token != token || _server != server) reset();
    _token = token;
    _server = server;
    rememberDaySupported = policy.rememberUntilEndOfDay;
    applyDevicePresence(id, policy);
    await refreshConfirmation();
  }

  void applyDevicePresence(String id, RdgenPasswordPolicy policy) {
    if (policy.hasSavedPassword) see = true;
    final device = _devices.putIfAbsent(id, () => {});
    device['has_saved_password'] = policy.hasSavedPassword;
    device['can_reveal'] = policy.canReveal;
    notifyListeners();
  }

  Future<String?> _automaticKey(String id) async {
    if (currentToken().isEmpty) return null;
    try {
      final info = jsonDecode(policies.getOption('user_info'));
      final name = info is Map ? info['name'] : null;
      final server = await currentServer();
      if (name is! String || name.isEmpty || server.isEmpty) return null;
      final scope = jsonEncode([server.replaceFirst(RegExp(r'/$'), ''), name, id]);
      return 'rdgen-auto-server-password-v1-${sha256.convert(utf8.encode(scope))}';
    } catch (_) {
      return null;
    }
  }

  Future<String?> automaticPreferenceKey(String id) async {
    if (!isDesktop || !canConnect(id)) return null;
    final generation = _generation;
    final key = await _automaticKey(id);
    return generation == _generation && canConnect(id) ? key : null;
  }

  Future<bool> automaticEnabled(String id) async {
    final key = await _automaticKey(id);
    return key != null && policies.getOption(key) == 'Y';
  }

  Future<bool> setAutomatic(String id, bool enabled, {String? expectedKey}) async {
    final token = currentToken(), server = await currentServer();
    final key = await _automaticKey(id);
    if (key == null || (expectedKey != null && key != expectedKey) ||
        !await current(token, server)) return false;
    try {
      await policies.setOption(key, enabled ? 'Y' : 'N');
      if (!await current(token, server)) return false;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  bool serverPasswordAttempted(String session) => _serverPasswordAttempts.contains(session);

  void beginPasswordChallenge(String session) {
    _cancelledIdentity.remove(session);
    _finishedChallenges.remove(session);
  }
  bool identityCancelled(String session) =>
      _cancelledIdentity.contains(session) && !passwordChallengeFinished(session);

  void _cancelIdentity(String? session) {
    if (session == null || passwordChallengeFinished(session)) return;
    _cancelledIdentity.add(session);
    rdgenConfirmationEvent('identity_cancelled');
  }
  bool passwordChallengeFinished(String session) => _finishedChallenges.contains(session);

  Future<void> sessionAuthenticated(String session) async {
    _cancelledIdentity.remove(session);
    _finishedChallenges.add(session);
    final flow = _sessionFlows[session];
    if (flow != null) {
      flow.stop();
      await flow.settled.future;
    }
  }

  void closeSession(String session) {
    _cancelledIdentity.remove(session);
    _finishedChallenges.add(session);
    _sessionFlows[session]?.stop();
    discardSave(session);
    _serverPasswordAttempts.remove(session);
  }

  Future<void> loginSession(BuildContext context, String id,
      Future<void> Function(String) login, {String? session, bool requireExistingGrant = false}) =>
    _use(context, id, (password) async {
      if (session != null) _serverPasswordAttempts.add(session);
      await login(password);
    }, requireExistingGrant: requireExistingGrant, session: session);

  Future<bool> automaticLogin(BuildContext context, String id, String session,
      Future<void> Function(String) login) async {
    if (!canConnect(id) || !await automaticEnabled(id) || !context.mounted ||
        serverPasswordAttempted(session)) return false;
    var submitted = false;
    await loginSession(context, id, (password) async {
      if (!context.mounted || passwordChallengeFinished(session)) return;
      await login(password);
      submitted = true;
    }, session: session, requireExistingGrant: true);
    return submitted || passwordChallengeFinished(session);
  }

  Future<void> deleteAllPasswords(BuildContext context) async {
    if (_busy || !authorized || !canDeleteAll) return;
    final token = _token, server = _server;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(translate('Delete all device passwords?')),
        content: SizedBox(width: 480, child: Text(translate(
          'All device passwords saved on the server will be permanently deleted. You will need to enter device passwords again.'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(translate('Cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error,
              foregroundColor: Theme.of(c).colorScheme.onError),
            onPressed: () => Navigator.pop(c, true),
            child: Text(translate('Delete all passwords'))),
        ]));
    if (confirmed != true || !context.mounted || !await current(token, server)) return;
    // Destruction always requires fresh identity confirmation.
    _grant = null;
    _expires = null;
    _rememberedDay = false;
    await _use(context, '', (_) async {}, deleteAll: true);
  }
  String title(String id, String label, bool hasLocalAlias) => has(id) &&
          !hasLocalAlias &&
          (_devices[id]?['alias'] as String? ?? '').trim().isEmpty
      ? formatID(id)
      : label;
  Uri? page(String id) {
    final path = _devices[id]?['device_page_path'];
    if (!authorized ||
        !open ||
        path is! String ||
        !path.startsWith('/') ||
        path.startsWith('//') ||
        path.contains('\\') ||
        path.contains('?') ||
        path.contains('#')) return null;
    final base = Uri.tryParse(_server);
    if (base == null || base.scheme != 'https' || base.userInfo.isNotEmpty)
      return null;
    final result = base.resolve(path);
    return result.origin == base.origin ? result : null;
  }

  Future<void> openPage(String id) async {
    final target = page(id);
    if (target != null && await current(_token, _server))
      await launchUrl(target, mode: LaunchMode.externalApplication);
  }

  Future<void> queueSave(
      String session, String id, String password, bool save,
      {String? accountPassword, bool rememberDay = false}) async {
    // The operator submitted the device password, even if saving is off.
    _cancelledIdentity.remove(session);
    _pendingSaves.remove(session);
    if (!save) return;
    final token = currentToken(), server = await currentServer();
    if (token.isNotEmpty && !passwordChallengeFinished(session))
      _pendingSaves[session] =
          (id: id, password: password, token: token, server: server,
            accountPassword: accountPassword, rememberDay: rememberDay);
  }

  void discardSave(String session) => _pendingSaves.remove(session);
  Future<void> completeSave(BuildContext context, String session, {required bool passwordVerified}) async {
    final pending = _pendingSaves.remove(session);
    if (pending == null || !await current(pending.token, pending.server)) return;
    if (!passwordVerified) {
      rdgenConfirmationEvent('device_unverified');
      if (context.mounted) showToast(translate('Device did not confirm password authentication. Password was not saved.'));
      return;
    }
    final policy = await policies.load(pending.id, fresh: true);
    if (!policy.canSave || !context.mounted) return;
    if (_token != pending.token || _server != pending.server) {
      _generation++;
      _grant = null;
      _expires = null;
      _devices.clear();
      _token = pending.token;
      _server = pending.server;
    }
    await _use(context, pending.id, (_) async {}, saving: pending.password,
        accountPassword: pending.accountPassword, rememberDay: pending.rememberDay,
        rememberSupported: policy.rememberUntilEndOfDay);
  }

  Future<void> _use(
      BuildContext context, String id, Future<void> Function(String) consume,
      {String? saving, String? accountPassword,
       bool rememberDay = false, bool? rememberSupported, bool deleteAll = false,
       bool requireExistingGrant = false, String? session}) async {
    if (session != null && passwordChallengeFinished(session)) return;
    if (_busy || (deleteAll ? !authorized || !canDeleteAll : saving == null && !has(id))) return;
    if (!deleteAll && saving == null && !canConnect(id)) {
      if (requireExistingGrant) return;
      _busy = true;
      try {
        await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
                    content: Text(translate(
                        'The current user cannot access saved device passwords')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(c),
                          child: Text(translate('Close')))
                    ]));
      } finally {
        _busy = false;
      }
      return;
    }
    _busy = true;
    if (session != null) _cancelledIdentity.remove(session);
    final token = _token, server = _server;
    final generation = _generation;
    final base = Uri.parse(server);
    final client = clientFactory();
    bool cancelled = false;
    final flow = session == null ? null : _SessionPasswordFlow();
    if (session != null) _sessionFlows[session] = flow!;

    Future<T> active<T>(Future<T> future) => flow == null ? future : Future.any<T>([
      future,
      flow.ended.future.then<T>((_) => throw StateError('session_finished')),
    ]);

    Future<T?> prompt<T>(WidgetBuilder builder, {bool barrierDismissible = true}) async {
      if (flow?.stopped == true) throw StateError('session_finished');
      final navigator = Navigator.of(context, rootNavigator: true);
      final route = DialogRoute<T>(
        context: context, builder: builder, barrierDismissible: barrierDismissible);
      try {
        return await active(navigator.push(route));
      } finally {
        if (flow?.stopped == true && navigator.mounted && route.isActive) {
          navigator.removeRoute(route);
        }
      }
    }
    Future<http.Response> post(String route, Map<String, dynamic> body,
        {bool grant = false}) async {
      if (!await current(token, server) ||
          cancelled || flow?.stopped == true ||
          generation != _generation) throw StateError('cancelled');
      if (_retryAt != null && DateTime.now().isBefore(_retryAt!))
        throw StateError('rate_limited');
      if (base.scheme != 'https' || base.userInfo.isNotEmpty)
        throw StateError('unavailable');
      final uri = base.replace(
          path: base.path.replaceFirst(RegExp(r'/$'), '') +
              '/api/statusdesk/$route',
          query: '',
          fragment: '');
      final request = http.Request('POST', uri)..followRedirects = false;
      request.headers.addAll({
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        'Content-Type': 'application/json'
      });
      if (grant) {
        if (_grant != null && _grant!.isNotEmpty &&
            _expires != null && DateTime.now().isBefore(_expires!)) {
          request.headers['X-StatusDesk-Password-Grant'] = _grant!;
        } else if (requireExistingGrant) {
          throw StateError('confirmation_required');
        }
      }
      request.body = jsonEncode(body);
      final response = await active((requestOverride != null
              ? requestOverride!(request)
              : (() async =>
                  http.Response.fromStream(await client.send(request)))())
          .timeout(const Duration(seconds: 15)));
      if (!await current(token, server) ||
          cancelled || flow?.stopped == true ||
          generation != _generation) throw StateError('cancelled');
      if (response.statusCode == 401 || response.statusCode == 428) {
        final rejected = request.headers['X-StatusDesk-Password-Grant'];
        if (rejected != null && !deleteAll) {
          rdgenConfirmationEvent('grant_rejected');
          await _sharedGrant('clear', token: token, server: server, grant: rejected);
        }
        if (generation != _generation) throw StateError('cancelled');
        if (_grant == rejected || response.statusCode == 401) {
          _grant = null;
          _expires = null;
          _rememberedDay = false;
        }
      }
      if (response.statusCode == 429)
        _retryAt = DateTime.now().add(Duration(
            seconds: (int.tryParse(response.headers['retry-after'] ?? '') ?? 60)
                .clamp(1, 3600)));
      return response;
    }

    Map<String, dynamic> decode(http.Response r) {
      try {
        return jsonDecode(r.body) as Map<String, dynamic>;
      } catch (_) {
        return {};
      }
    }

    void require(http.Response r, int expected) {
      if (r.statusCode != expected) {
        final code = decode(r)['error'];
        const byStatus = {
          401: 'unauthenticated',
          403: 'forbidden',
          404: 'device_not_found',
          410: 'challenge_expired',
          422: 'invalid_request',
          428: 'confirmation_required',
          429: 'rate_limited',
          503: 'confirmation_unavailable',
        };
        throw StateError(code is Map && code['code'] is String
            ? code['code'] as String
            : byStatus[r.statusCode] ?? 'unavailable');
      }
    }

    Future<http.Response> operation({bool useGrant = true}) => deleteAll
        ? post('saved-passwords/delete-all', {'confirm': true}, grant: true)
        : saving == null
        ? post('devices/${Uri.encodeComponent(id)}/saved-password/reveal', {},
            grant: true)
        : post('devices/${Uri.encodeComponent(id)}/saved-password',
            {'password': saving},
            grant: useGrant);
    var shareFailed = false;
    var requestingDay = false;
    try {
      if (!deleteAll) await refreshConfirmation();
      // A short grant would make the server accept the save immediately,
      // skipping the operator's explicit request for a day confirmation.
      final upgrade = saving != null && rememberSupported == true && rememberDay &&
          accountPassword != null && _grant != null && !hasRememberedConfirmation;
      if (upgrade) rdgenConfirmationEvent('upgrade_requested');
      if (!deleteAll && hasRememberedConfirmation) rdgenConfirmationEvent('day_reused');
      var response = await operation(useGrant: !upgrade);
      if (response.statusCode == 428) {
        if (requireExistingGrant) return;
        final methods = decode(response)['error']?['methods'];
        if (!context.mounted || methods is! List)
          throw StateError('unavailable');
        String? method;
        if (accountPassword != null && methods.contains('password')) {
          method = 'password';
        } else if (methods.length == 1) {
          method = methods.first as String;
        } else {
          method = await prompt<String>(
              (c) => SimpleDialog(
                      title: Text(translate('Confirm your identity')),
                      children: [
                        if (methods.contains('password'))
                          SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, 'password'),
                              child: Text(translate('Account password'))),
                        if (methods.contains('oidc'))
                          SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, 'oidc'),
                              child: Text(translate('Confirm in browser'))),
                      ]));
        }
        if (method == null) {
          _cancelIdentity(session);
          return;
        }
        http.Response confirmation;
        final canRemember = !deleteAll && (rememberSupported ?? rememberDaySupported);
        if (method == 'password') {
          if (!context.mounted) return;
          String? password = accountPassword;
          if (password == null) {
            final entered = await prompt<({String password, bool rememberDay})>(
                (_) => _PasswordPrompt(canRemember: canRemember));
            if (entered == null) {
              _cancelIdentity(session);
              return;
            }
            password = entered.password;
            rememberDay = entered.rememberDay;
          }
          if (password == null) return;
          requestingDay = canRemember && rememberDay;
          confirmation = await post('password-confirmations',
              {'method': 'password', 'password': password,
                if (canRemember) 'remember_until_end_of_day': rememberDay});
        } else if (method == 'oidc') {
          requestingDay = canRemember && rememberDay;
          final start =
              await post('password-confirmations', {'method': 'oidc',
                if (canRemember) 'remember_until_end_of_day': rememberDay});
          require(start, 202);
          final data = decode(start),
              url = Uri.tryParse(decode(start)['browser_url'] as String? ?? '');
          if (url == null ||
              url.scheme != 'https' ||
              url.origin != base.origin ||
              url.userInfo.isNotEmpty ||
              data['challenge_id'] is! String) throw StateError('unavailable');
          if (!context.mounted) return;
          final deadline = DateTime.now().add(
              Duration(seconds: (data['expires_in'] as int).clamp(1, 180)));
          var delay = (data['poll_after'] as int).clamp(1, 30);
          http.Response? completed;
          final cancellation = Completer<void>();
          BuildContext? confirmationContext;
          final polling = prompt<void>(
              (c) {
                confirmationContext = c;
                return PopScope(
                    canPop: false,
                    child: AlertDialog(
                        title: Text(translate('Confirm in browser')),
                        content: const LinearProgressIndicator(),
                        actions: [
                          TextButton(
                              onPressed: () {
                                if (cancelled) return;
                                cancelled = true;
                                _cancelIdentity(session);
                                if (!cancellation.isCompleted)
                                  cancellation.complete();
                                client.close();
                                Navigator.pop(c);
                              },
                              child: Text(translate('Cancel')))
                        ]));
              }, barrierDismissible: false).catchError((Object error) {
                if (flow?.stopped != true) throw error;
              });
          try {
            if (!await launchUrl(url, mode: LaunchMode.externalApplication))
              throw StateError('unavailable');
            while (!cancelled && DateTime.now().isBefore(deadline)) {
              final remaining = deadline.difference(DateTime.now());
              final interval = Duration(seconds: delay);
              await active(Future.any<void>([
                Future<void>.delayed(
                    interval < remaining ? interval : remaining),
                cancellation.future,
              ]));
              if (cancelled || !DateTime.now().isBefore(deadline)) break;
              final poll = await post('password-confirmations/oidc/result',
                  {'challenge_id': data['challenge_id']});
              if (poll.statusCode == 429) {
                delay = (int.tryParse(poll.headers['retry-after'] ?? '') ?? 60)
                    .clamp(1, 3600);
                continue;
              }
              if (poll.statusCode == 200) {
                completed = poll;
                break;
              }
              require(poll, 202);
              delay = (decode(poll)['poll_after'] as int? ?? 2).clamp(1, 30);
            }
          } finally {
            if (!cancelled && confirmationContext?.mounted == true &&
                ModalRoute.of(confirmationContext!)?.isCurrent == true)
              Navigator.of(confirmationContext!).pop();
            await polling;
          }
          if (cancelled) return;
          if (completed == null) throw StateError('challenge_expired');
          confirmation = completed;
        } else {
          throw StateError('unavailable');
        }
        require(confirmation, 200);
        final data = decode(confirmation);
        final expiration =
            DateTime.tryParse(data['expires_at'] as String? ?? '');
        if (data['grant'] is! String || (data['grant'] as String).isEmpty ||
            expiration == null || !expiration.isAfter(DateTime.now()) ||
            data['expires_in'] is! int || data['expires_in'] <= 0) throw StateError('unavailable');
        if (!await current(token, server) || generation != _generation) return;
        _grant = data['grant'] as String;
        _rememberedDay = canRemember && rememberDay;
        final relative = DateTime.now()
            .add(Duration(seconds: (data['expires_in'] as int).clamp(0, _rememberedDay ? 90000 : 300)));
        _expires = expiration.isBefore(relative) ? expiration : relative;
        requestingDay = false;
        if (!deleteAll) {
          final ack = await _sharedGrant('write');
          shareFailed = ack == null && _rememberedDay;
          if (_rememberedDay && !shareFailed) rdgenConfirmationEvent('day_shared');
        }
        response = await operation();
      }
      require(response, 200);
      if (deleteAll) {
        final deleted = decode(response)['deleted_count'];
        if (deleted is! int || deleted < 0) throw StateError('unavailable');
        for (final device in _devices.values) {
          device['has_saved_password'] = false;
        }
        _pendingSaves.clear();
        await _sharedGrant('clear');
        _grant = null;
        _expires = null;
        _rememberedDay = false;
        await policies.cachePresence(token, server, []);
        notifyListeners();
        showToast(translate('Saved device passwords deleted'));
        unawaited(gFFI.groupModel.pull(force: true));
        return;
      }
      if (saving != null) {
        if (decode(response)['saved'] != true) throw StateError('unavailable');
        rdgenConfirmationEvent('save_confirmed');
        showToast(translate(shareFailed
            ? 'Device password saved. Other windows may ask for your account password again.'
            : 'Device password saved on server'));
        await rdgenNotifyDeviceChanged(base, id);
        return;
      }
      final password = decode(response)['password'];
      if (password is! String ||
          !await current(token, server) ||
          generation != _generation) return;
      await consume(password);
      if (shareFailed) showToast(translate('Other windows may ask for your account password again.'));
    } catch (failure) {
      if (requestingDay) rdgenConfirmationEvent('day_request_failed');
      if (!cancelled && flow?.stopped != true &&
          generation == _generation &&
          await current(token, server)) {
        final code = failure is StateError ? failure.message : 'unavailable';
        if (requireExistingGrant && code == 'confirmation_required') return;
        const messages = {
          'invalid_credentials': 'Incorrect Account password',
          'forbidden': 'The current user cannot access saved device passwords',
          'device_not_found': 'Device is unavailable',
          'password_not_found': 'No saved password for this device',
          'confirmation_required': 'Identity confirmation is required again',
          'confirmation_failed': 'Identity confirmation failed',
          'challenge_expired': 'Identity confirmation expired',
          'unauthenticated': 'Sign in to use the device password',
          'rate_limited': 'Please wait before using the password again',
        };
        showToast(translate(
            messages[code] ?? (deleteAll ? 'Could not delete saved passwords' : 'Could not retrieve the device password')));
        if (code == 'forbidden' ||
            code == 'password_not_found' ||
            code == 'device_not_found') {
          _devices.remove(id);
          notifyListeners();
          unawaited(gFFI.groupModel.pull(force: true));
        }
      }
    } finally {
      client.close();
      _busy = false;
      if (session != null && identical(_sessionFlows[session], flow)) {
        _sessionFlows.remove(session);
      }
      flow?.stop();
      if (flow != null && !flow.settled.isCompleted) flow.settled.complete();
    }
  }
}

// This preference applies to future attempts only. Neither dialog should
// start a login or request identity confirmation when the checkbox changes.
class RdgenAutomaticPasswordOption extends StatefulWidget {
  final RdgenDevicePasswords service;
  final String id, preferenceKey;
  final bool compact;
  const RdgenAutomaticPasswordOption({super.key, required this.service,
      required this.id, required this.preferenceKey, this.compact = false});

  @override
  State<RdgenAutomaticPasswordOption> createState() => _AutomaticPasswordOptionState();
}

class _AutomaticPasswordOptionState extends State<RdgenAutomaticPasswordOption>
    with WidgetsBindingObserver {
  bool updating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The other dialog can belong to a different Flutter window.
    if (state == AppLifecycleState.resumed && mounted) setState(() {});
  }

  Future<void> _change(bool? value) async {
    if (value == null || updating || !widget.service.canConnect(widget.id)) return;
    setState(() => updating = true);
    final saved = await widget.service.setAutomatic(widget.id, value,
        expectedKey: widget.preferenceKey);
    if (!mounted) return;
    setState(() => updating = false);
    if (!saved) showToast(translate('Could not save automatic connection preference'));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) {
      if (!isDesktop || !widget.service.canConnect(widget.id)) return const SizedBox.shrink();
      return CheckboxListTile(
        dense: widget.compact,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(translate('Automatically use password from server')),
        subtitle: Text(translate(widget.compact
            ? 'For this device while your account confirmation is valid.'
            : 'Use for this device on this computer while your account confirmation is valid.')),
        value: widget.service.policies.getOption(widget.preferenceKey) == 'Y',
        onChanged: updating ? null : _change,
      );
    });
}

class RdgenServerPasswordButton extends StatelessWidget {
  final VoidCallback? onPressed;
  const RdgenServerPasswordButton({super.key, required this.onPressed});
  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: 44,
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: const Color(0xff302919),
        foregroundColor: const Color(0xfff0c466),
        side: const BorderSide(color: Color(0xff695024)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      onPressed: onPressed,
      child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CustomPaint(size: Size(16, 16), painter: RdgenPasswordKeyPainter()),
          const SizedBox(width: 10),
          Flexible(child: Text(translate('Connect using password from server'),
            textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
        ])));
}

class RdgenPasswordShredder extends StatefulWidget {
  final RdgenDevicePasswords? service;
  const RdgenPasswordShredder({super.key, this.service});
  @override
  State<RdgenPasswordShredder> createState() => _RdgenPasswordShredderState();
}

class _RdgenPasswordShredderState extends State<RdgenPasswordShredder> {
  bool busy = false;
  @override
  Widget build(BuildContext context) {
    final model = widget.service ?? rdgenDevicePasswords;
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(translate('Shredder'), style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 20),
          Card(child: Padding(padding: const EdgeInsets.all(24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(translate('Delete saved device passwords'),
                style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              Text(translate('All device passwords saved on the server will be permanently deleted. You will need to enter device passwords again.')),
              const SizedBox(height: 12),
              Text(translate('Deletion requires confirmation and fresh identity verification.')),
              const SizedBox(height: 12),
              if (!model.authorized)
                Text(translate('Sign in to manage saved passwords'))
              else if (!model.bulkDeleteSupported)
                Text(translate('Deleting all passwords requires a server API update'))
              else if (!model.canDeleteAll)
                Text(translate('You do not have permission to delete all saved passwords')),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError),
                icon: const Icon(Icons.delete_forever_outlined),
                label: Text(translate('Delete all passwords from server')),
                onPressed: busy || !model.authorized || !model.canDeleteAll ? null : () async {
                  setState(() => busy = true);
                  try {
                    await model.deleteAllPasswords(context);
                  } finally {
                    if (mounted) setState(() => busy = false);
                  }
                }),
            ]))),
        ])));
  }
}

class _PasswordPrompt extends StatefulWidget {
  final bool canRemember;
  const _PasswordPrompt({this.canRemember = false});
  @override
  State<_PasswordPrompt> createState() => _PasswordPromptState();
}

class _PasswordPromptState extends State<_PasswordPrompt> {
  final controller = TextEditingController();
  bool rememberDay = false;
  @override
  void dispose() {
    controller.clear();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(translate('Confirm your identity')),
          content: SizedBox(
              width: 420,
              child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(
                  controller: controller,
                  obscureText: true,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                      labelText: translate('Account password'))),
                if (widget.canRemember) CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(translate('Remember until end of day')),
                  value: rememberDay,
                  onChanged: (value) => setState(() => rememberDay = value == true)),
                if (widget.canRemember) Text(
                  translate('You will not need to enter your account password again until the end of the day.'),
                  style: Theme.of(context).textTheme.bodySmall),
              ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(translate('Cancel'))),
            ElevatedButton(
                onPressed: () => Navigator.pop(context,
                    (password: controller.text, rememberDay: rememberDay)),
                child: Text(translate('Confirm')))
          ]);
}

class RdgenPasswordKey extends StatelessWidget {
  final String id;
  final RdgenDevicePasswords? service;
  const RdgenPasswordKey(this.id, {super.key, this.service});
  RdgenDevicePasswords get model => service ?? rdgenDevicePasswords;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        if (!isDesktop || !model.has(id)) return const SizedBox.shrink();
        return GestureDetector(
            onDoubleTap: () => model.showPasswordInformation(context, id),
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: SizedBox(
                width: 22,
                height: 16,
                child: IconButton(
                    style: IconButton.styleFrom(
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 22, height: 16),
                    tooltip: translate('Password saved on server'),
                    onPressed: () => model.showPasswordInformation(context, id),
                    icon: const CustomPaint(
                        size: Size(16, 16), painter: RdgenPasswordKeyPainter())))));
      });
}

class RdgenPasswordKeyPainter extends CustomPainter {
  const RdgenPasswordKeyPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFD29922);
    canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..moveTo(10.85, 1.1)
          ..arcToPoint(const Offset(6.99, 6.78), radius: const Radius.circular(4.15), clockwise: false)
          ..lineTo(1.2, 12.57)
          ..lineTo(1.2, 14.8)
          ..lineTo(3.8, 14.8)
          ..lineTo(4.35, 14.25)
          ..lineTo(4.35, 12.7)
          ..lineTo(6.05, 12.7)
          ..lineTo(6.05, 11)
          ..lineTo(7.75, 11)
          ..lineTo(9.74, 9.01)
          ..arcToPoint(const Offset(10.85, 1.1), radius: const Radius.circular(4.15), largeArc: true, clockwise: false)
          ..close()
          ..addOval(const Rect.fromLTWH(10.3, 3.25, 2.7, 2.7)),
        paint);
  }

  @override
  bool shouldRepaint(covariant RdgenPasswordKeyPainter oldDelegate) => false;
}
