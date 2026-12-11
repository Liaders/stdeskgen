import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../common.dart';
import '../common/formatter/id_formatter.dart';
import 'platform_model.dart';
import 'rdgen_password_clipboard_stub.dart'
    if (dart.library.io) 'rdgen_password_clipboard.dart';

final rdgenDevicePasswords = RdgenDevicePasswords();

class RdgenDevicePasswords extends ChangeNotifier {
  final http.Client Function() clientFactory;
  final Future<bool> Function(String) writePassword;
  final bool Function() clipboardSupported;
  final String Function() currentToken;
  final Future<String> Function() currentServer;
  final Future<http.Response> Function(http.Request)? requestOverride;
  RdgenDevicePasswords(
      {http.Client Function()? clientFactory,
      Future<bool> Function(String)? writePassword,
      bool Function()? clipboardSupported,
      String Function()? currentToken,
      Future<String> Function()? currentServer,
      this.requestOverride})
      : clientFactory = clientFactory ?? http.Client.new,
        writePassword = writePassword ?? RdgenPasswordClipboard.copy,
        clipboardSupported =
            clipboardSupported ?? (() => RdgenPasswordClipboard.supported),
        currentToken = currentToken ??
            (() => bind.mainGetLocalOption(key: 'access_token')),
        currentServer = currentServer ?? (() => bind.mainGetApiServer());
  final Map<String, Map<String, dynamic>> _devices = {};
  String _token = '', _server = '';
  String? _grant;
  bool _busy = false;
  int _generation = 0;
  DateTime? _expires, _retryAt;
  bool see = false, reveal = false, open = false;
  void reset() {
    _generation++;
    _grant = null;
    _expires = null;
    _retryAt = null;
    _token = '';
    _server = '';
    _devices.clear();
    see = false;
    reveal = false;
    open = false;
    notifyListeners();
  }

  Future<bool> current(String token, String server) async =>
      token.isNotEmpty &&
      token == currentToken() &&
      server == await currentServer();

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
    reveal = valid && caps['can_reveal'] == true;
    open = valid && caps['can_open_device_page'] == true;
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
    notifyListeners();
  }

  bool get authorized => _token.isNotEmpty && _token == currentToken();
  bool has(String id) =>
      authorized && see && _devices[id]?['has_saved_password'] == true;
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

  Future<void> copy(BuildContext context, String id) async {
    if (_busy || !has(id)) return;
    if (!reveal) {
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
    final token = _token, server = _server;
    final generation = _generation;
    final base = Uri.parse(server);
    final client = clientFactory();
    bool cancelled = false;
    Future<http.Response> post(String route, Map<String, dynamic> body,
        {bool grant = false}) async {
      if (!await current(token, server) ||
          cancelled ||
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
      if (grant &&
          _grant != null &&
          _expires != null &&
          DateTime.now().isBefore(_expires!)) {
        request.headers['X-StatusDesk-Password-Grant'] = _grant!;
      }
      request.body = jsonEncode(body);
      final response = await (requestOverride != null
              ? requestOverride!(request)
              : (() async =>
                  http.Response.fromStream(await client.send(request)))())
          .timeout(const Duration(seconds: 15));
      if (!await current(token, server) ||
          cancelled ||
          generation != _generation) throw StateError('cancelled');
      if (response.statusCode == 401) {
        _grant = null;
        _expires = null;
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

    try {
      // Fail before requesting a secret on platforms without ownership-safe clipboard support.
      if (!clipboardSupported()) throw StateError('clipboard_unsupported');
      var response = await post(
          'devices/${Uri.encodeComponent(id)}/saved-password/reveal', {},
          grant: true);
      if (response.statusCode == 428) {
        _grant = null;
        _expires = null;
        final methods = decode(response)['error']?['methods'];
        if (!context.mounted || methods is! List)
          throw StateError('unavailable');
        String? method;
        if (methods.length == 1) {
          method = methods.first as String;
        } else {
          method = await showDialog<String>(
              context: context,
              builder: (c) => SimpleDialog(
                      title: Text(translate('Confirm your identity')),
                      children: [
                        if (methods.contains('password'))
                          SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, 'password'),
                              child:
                                  Text(translate('Console account password'))),
                        if (methods.contains('oidc'))
                          SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, 'oidc'),
                              child: Text(translate('Confirm in browser'))),
                      ]));
        }
        if (method == null) return;
        http.Response confirmation;
        if (method == 'password') {
          if (!context.mounted) return;
          final password = await _askPassword(context);
          if (password == null) return;
          confirmation = await post('password-confirmations',
              {'method': 'password', 'password': password});
        } else if (method == 'oidc') {
          final start =
              await post('password-confirmations', {'method': 'oidc'});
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
          final polling = showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (c) {
                confirmationContext = c;
                return PopScope(
                    canPop: false,
                    child: AlertDialog(
                        title: Text(translate('Confirm in browser')),
                        content: const LinearProgressIndicator(),
                        actions: [
                          TextButton(
                              onPressed: () {
                                cancelled = true;
                                if (!cancellation.isCompleted)
                                  cancellation.complete();
                                client.close();
                                Navigator.pop(c);
                              },
                              child: Text(translate('Cancel')))
                        ]));
              });
          try {
            if (!await launchUrl(url, mode: LaunchMode.externalApplication))
              throw StateError('unavailable');
            while (!cancelled && DateTime.now().isBefore(deadline)) {
              final remaining = deadline.difference(DateTime.now());
              final interval = Duration(seconds: delay);
              await Future.any<void>([
                Future<void>.delayed(
                    interval < remaining ? interval : remaining),
                cancellation.future,
              ]);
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
            if (!cancelled && confirmationContext?.mounted == true)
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
        if (data['grant'] is! String ||
            expiration == null ||
            data['expires_in'] is! int) throw StateError('unavailable');
        if (!await current(token, server)) return;
        _grant = data['grant'] as String;
        final relative = DateTime.now()
            .add(Duration(seconds: (data['expires_in'] as int).clamp(0, 300)));
        _expires = expiration.isBefore(relative) ? expiration : relative;
        response = await post(
            'devices/${Uri.encodeComponent(id)}/saved-password/reveal', {},
            grant: true);
      }
      require(response, 200);
      final password = decode(response)['password'];
      if (password is! String ||
          !await current(token, server) ||
          generation != _generation) return;
      if (!await writePassword(password)) throw StateError('clipboard_failed');
      showToast(translate('Device password copied'));
    } catch (failure) {
      if (!cancelled &&
          generation == _generation &&
          await current(token, server)) {
        final code = failure is StateError ? failure.message : 'unavailable';
        const messages = {
          'invalid_credentials': 'Incorrect Console account password',
          'forbidden': 'The current user cannot access saved device passwords',
          'device_not_found': 'Device is unavailable',
          'password_not_found': 'No saved password for this device',
          'confirmation_required': 'Identity confirmation is required again',
          'confirmation_failed': 'Identity confirmation failed',
          'challenge_expired': 'Identity confirmation expired',
          'unauthenticated': 'Sign in to copy the device password',
          'rate_limited': 'Please wait before copying the password again',
          'clipboard_failed': 'Could not copy the device password',
          'clipboard_unsupported':
              'Secure password clipboard is unavailable on this platform',
        };
        showToast(translate(
            messages[code] ?? 'Could not retrieve the device password'));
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
    }
  }
}

Future<String?> _askPassword(BuildContext context) => showDialog<String>(
    context: context, builder: (_) => const _PasswordPrompt());

class _PasswordPrompt extends StatefulWidget {
  const _PasswordPrompt();
  @override
  State<_PasswordPrompt> createState() => _PasswordPromptState();
}

class _PasswordPromptState extends State<_PasswordPrompt> {
  final controller = TextEditingController();
  @override
  void dispose() {
    controller.clear();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(translate('Confirm your identity')),
          content: TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                  labelText: translate('Console account password'))),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(translate('Cancel'))),
            ElevatedButton(
                onPressed: () => Navigator.pop(context, controller.text),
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
            onDoubleTap: () => model.copy(context, id),
            child: IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 24, height: 24),
                tooltip: translate(model.reveal
                    ? 'Copy device password'
                    : 'Password saved · Permission required'),
                onPressed: () => model.copy(context, id),
                icon:
                    const Icon(Icons.key, size: 16, color: Color(0xFFD29922))));
      });
}
