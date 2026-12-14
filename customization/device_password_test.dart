import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matcher/expect.dart' as matcher;
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../lib/models/rdgen_device_password_policy.dart';
import '../lib/models/rdgen_device_password.dart';
import '../lib/models/rdgen_password_grants.dart';
import '../lib/models/rdgen_remote_session_lifecycle.dart';

void main() {
  test('Windows reuse one in-flight policy and reject a different account', () async {
    const url = 'https://console.test';
    final options = {'access_token': 'a'};
    final pending = Completer<http.Response>();
    var requests = 0;
    RdgenPasswordPolicies window() => RdgenPasswordPolicies(
      getOption: (key) => options[key] ?? '',
      setOption: (key, value) async { options[key] = value; },
      currentServer: () async => url,
      clientFactory: () => MockClient((_) { requests++; return pending.future; }));
    final main = window();
    await main.acceptCapabilities('a', url, {'version': 1, 'policy_version': 1});
    final remote = window()..fromMainWindow = main.handleWindowRequest;
    final launch = main.load('123'), prompt = remote.load('123');
    pending.complete(http.Response('{"version":1,"has_saved_password":false,"can_reveal":true}', 200));
    await Future.wait([launch, prompt]);
    await remote.load('123');
    matcher.expect(requests, 1);
    options['access_token'] = 'b';
    matcher.expect((await remote.load('123')).canReveal, isFalse);
  });

  test('Fresh policy clears the stale key and preserves other devices', () async {
    final model = RdgenDevicePasswords(currentToken: () => 'token',
      currentServer: () async => 'https://console.test');
    model.accept('token', 'https://console.test', [{
      'device_passwords': {'version': 1, 'can_see_presence': true, 'can_reveal': true},
      'data': [{'id': '123', 'has_saved_password': true}, {'id': '456', 'has_saved_password': true}]
    }]);
    model.applyDevicePresence('123', const RdgenPasswordPolicy(hasSavedPassword: false));
    matcher.expect(model.has('123'), isFalse);
    matcher.expect(model.canConnect('123'), isFalse);
    matcher.expect(model.canConnect('456'), isTrue);
  });

  testWidgets('Remote acceptance dismisses identity prompts and stops late server-password login',
      (tester) async {
    for (final showPrompt in [true, false]) {
      late BuildContext context;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        context = c;
        return const Scaffold();
      })));
      final options = <String, String>{
        'access_token': 'token', 'user_info': '{"name":"operator"}',
      };
      final policies = RdgenPasswordPolicies(
        getOption: (key) => options[key] ?? '',
        setOption: (key, value) async { options[key] = value; },
        currentServer: () async => 'https://console.test');
      final pending = Completer<http.Response>();
      var requests = 0, logins = 0;
      final model = RdgenDevicePasswords(
        policies: policies, currentToken: () => 'token',
        currentServer: () async => 'https://console.test',
        grantTransport: (_) async => {'supported': true, 'confirmation': showPrompt ? null : {
          'grant': 'active', 'expires': DateTime.now().millisecondsSinceEpoch + 60000,
        }},
        requestOverride: (_) async {
          requests++;
          return showPrompt
              ? http.Response('{"error":{"code":"confirmation_required","methods":["password"]}}', 428)
              : pending.future;
        });
      model.accept('token', 'https://console.test', [{
        'device_passwords': {'version': 1, 'can_see_presence': true, 'can_reveal': true},
        'data': [{'id': '123', 'has_saved_password': true}],
      }]);
      await model.setAutomatic('123', true);
      model.beginPasswordChallenge('session');
      Future<void> login(String _) async { logins++; }
      final attempt = showPrompt
          ? model.loginSession(context, '123', login, session: 'session')
          : model.automaticLogin(context, '123', 'session', login)
              .then((handled) => matcher.expect(handled, isTrue));
      await tester.pumpAndSettle();
      if (showPrompt) matcher.expect(find.text('Confirm your identity'), findsOneWidget);
      await model.sessionAuthenticated('other-session');
      if (showPrompt) matcher.expect(find.text('Confirm your identity'), findsOneWidget);
      final accepted = model.sessionAuthenticated('session');
      await tester.pumpAndSettle();
      await accepted;
      await attempt;
      matcher.expect(find.byType(AlertDialog), findsNothing);
      if (!showPrompt) {
        pending.complete(http.Response('{"password":"late secret"}', 200));
        await tester.pumpAndSettle();
      }
      matcher.expect(requests, 1);
      matcher.expect(logins, 0);
      matcher.expect(model.passwordChallengeFinished('session'), isTrue);
      model.beginPasswordChallenge('session');
      matcher.expect(model.passwordChallengeFinished('session'), isFalse);
    }
  });

  testWidgets('End-of-day confirmation is shared by independent client windows',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    var token = 'token';
    const server = 'https://console.test';
    final broker = RdgenPasswordGrantBroker(
      currentToken: () => token, currentServer: () async => server);
    var confirmations = 0, reads = 0;
    final pages = [{
      'device_passwords': {
        'version': 1, 'can_see_presence': true, 'can_reveal': true,
        'remember_until_end_of_day_supported': true,
      },
      'data': [{'id': '123', 'has_saved_password': true}],
    }];
    RdgenDevicePasswords window() {
      final model = RdgenDevicePasswords(
        currentToken: () => token, currentServer: () async => server,
        grantTransport: broker.handle,
        requestOverride: (request) async {
          if (request.url.path.endsWith('/password-confirmations')) {
            confirmations++;
            matcher.expect(jsonDecode(request.body), {
              'method': 'password', 'password': 'account secret',
              'remember_until_end_of_day': true,
            });
            return http.Response(jsonEncode({
              'grant': 'shared-grant', 'expires_in': 14400,
              'expires_at': DateTime.now().toUtc().add(const Duration(hours: 4)).toIso8601String(),
            }), 200);
          }
          reads++;
          if (request.headers['X-StatusDesk-Password-Grant'] != 'shared-grant') {
            return http.Response('{"error":{"code":"confirmation_required","methods":["password"]}}', 428);
          }
          return http.Response('{"password":"device secret"}', 200);
        });
      model.accept(token, server, pages);
      return model;
    }
    final first = window();
    final firstRead = first.loginSession(context, '123', (_) async {});
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'account secret');
    await tester.tap(find.text('Remember until end of day'));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    await firstRead;
    matcher.expect(confirmations, 1);
    final second = window();
    await second.prepareDevice('123', const RdgenPasswordPolicy(
      hasSavedPassword: true, canReveal: true, rememberUntilEndOfDay: true));
    matcher.expect(second.hasRememberedConfirmation, isTrue);
    await second.loginSession(context, '123', (_) async {});
    matcher.expect(confirmations, 1);
    matcher.expect(reads, 3);
    matcher.expect(find.byType(AlertDialog), findsNothing);
    first.reset();
    await second.refreshConfirmation();
    matcher.expect(second.hasRememberedConfirmation, isFalse);
    token = 'other-token';
    final result = await broker.handle({
      'operation': 'read', 'token': 'token', 'server': server,
    });
    matcher.expect(result, isNull);
  });

  test('Shared grants reject expired, foreign and stale invalidation requests', () async {
    var token = 'token', server = 'https://console.test';
    final broker = RdgenPasswordGrantBroker(
      currentToken: () => token, currentServer: () async => server);
    final scope = {'token': token, 'server': server};
    await broker.handle({...scope, 'operation': 'write', 'grant': 'new',
      'expires': DateTime.now().millisecondsSinceEpoch + 60000, 'remember_day': true});
    await broker.handle({...scope, 'operation': 'write', 'grant': 'short',
      'expires': DateTime.now().millisecondsSinceEpoch + 30000, 'remember_day': false});
    await broker.handle({...scope, 'operation': 'clear', 'grant': 'old'});
    var response = await broker.handle({...scope, 'operation': 'read'});
    matcher.expect(response?['confirmation']?['grant'], 'new');
    server = 'https://other.test';
    matcher.expect(await broker.handle({...scope, 'operation': 'read'}), isNull);
    token = 'other';
    response = await broker.handle({'token': token, 'server': server, 'operation': 'read'});
    matcher.expect(response?['confirmation'], isNull);
    await broker.handle({'token': token, 'server': server, 'operation': 'write',
      'grant': 'expired', 'expires': DateTime.now().millisecondsSinceEpoch - 1});
    response = await broker.handle({'token': token, 'server': server, 'operation': 'read'});
    matcher.expect(response?['confirmation'], isNull);
  });

  test('A concurrent day confirmation wins over a later-expiring short one', () async {
    const scope = {'token': 'token', 'server': 'https://console.test'};
    final now = DateTime.now().millisecondsSinceEpoch;
    var slot = '';
    var collisions = 0;
    String exchange(String key) {
      if (key == 'rdgen-confirmation-read') return slot;
      final pair = jsonDecode(key.substring('rdgen-confirmation-cas:'.length));
      if (slot.isEmpty) {
        // Another engine committed its grant between the read and the write.
        slot = jsonEncode({...jsonDecode(pair[1]) as Map,
          'grant': 'day', 'expires': now + 60000, 'remember_day': true});
        collisions++;
      }
      if (pair[0] != slot) return 'retry';
      slot = pair[1];
      return 'ok';
    }
    final broker = RdgenPasswordGrantBroker(
        currentToken: () => 'token', currentServer: () async => 'https://console.test',
        native: exchange);
    final response = await broker.handle({...scope, 'operation': 'write',
      'grant': 'short', 'expires': now + 300000, 'remember_day': false});
    matcher.expect(collisions, 1);
    matcher.expect(response?['confirmation']?['grant'], 'day');
    matcher.expect(response?['confirmation']?['expires'], now + 60000);
    matcher.expect(response?['confirmation']?['remember_day'], isTrue);
  });

  testWidgets('Only manual server login opens identity confirmation; Cancel and Escape leave the session open',
      (tester) async {
    for (final escape in [false, true]) {
      late BuildContext context;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        context = c;
        return const Scaffold();
      })));
      final options = <String, String>{
        'access_token': 'token',
        'user_info': '{"name":"operator"}',
      };
      final policies = RdgenPasswordPolicies(
        getOption: (key) => options[key] ?? '',
        setOption: (key, value) async { options[key] = value; },
        currentServer: () async => 'https://console.test');
      var requests = 0, logins = 0;
      final model = RdgenDevicePasswords(
        policies: policies,
        currentToken: () => 'token',
        currentServer: () async => 'https://console.test',
        requestOverride: (_) async {
          requests++;
          return http.Response('{"error":{"code":"confirmation_required","methods":["password"]}}', 428);
        });
      model.accept('token', 'https://console.test', [{
        'device_passwords': {'version': 1, 'can_see_presence': true, 'can_reveal': true},
        'data': [{'id': '123', 'has_saved_password': true}],
      }]);
      await model.setAutomatic('123', true);
      Future<void> login(String _) async { logins++; }
      matcher.expect(await model.automaticLogin(context, '123', 'session', login), isFalse);
      matcher.expect(find.byType(AlertDialog), findsNothing);
      matcher.expect(requests, 0);
      final attempt = model.loginSession(context, '123', login, session: 'session');
      await tester.pumpAndSettle();
      matcher.expect(find.text('Confirm your identity'), findsOneWidget);
      if (escape) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tap(find.text('Cancel'));
      }
      await tester.pumpAndSettle();
      await attempt;
      matcher.expect(model.passwordChallengeFinished('session'), isFalse);
      matcher.expect(model.identityCancelled('session'), isTrue);
      matcher.expect(model.identityCancelled('other'), isFalse);
      matcher.expect(logins, 0);
      matcher.expect(requests, 1);
      matcher.expect(find.byType(AlertDialog), findsNothing);
      if (escape) {
        await model.sessionAuthenticated('session');
      } else {
        await model.queueSave('session', '123', 'mock', false);
      }
      matcher.expect(model.identityCancelled('session'), isFalse);
    }
  });

  test('Retry waits for exact old page; active sessions only receive focus', () async {
    final windows = RdgenRemoteSessions()..opened('123', 'first');
    matcher.expect(windows.sessionFor('123'), 'first');
    bool tab = true, cancelled = false, focused = false;
    final events = <String>[];
    Future<String> probe() => windows.prepare('123', hasTab: () => tab,
      cancelled: (session) => session == 'first' && cancelled,
      focus: () => focused = true, log: events.add,
      remove: () {
        matcher.expect(windows.replacing, isTrue);
        tab = false;
      });
    matcher.expect(await probe(), 'active');
    matcher.expect(focused, isTrue);
    cancelled = true;
    var done = false;
    final retry = probe().whenComplete(() => done = true);
    windows.released('123', 'other', success: true);
    await Future<void>.delayed(Duration.zero);
    matcher.expect(done, isFalse);
    matcher.expect(tab, isFalse);
    matcher.expect(windows.replacing, isFalse);
    windows.released('123', 'first', success: true);
    matcher.expect(await retry, 'retry');
    matcher.expect(windows.sessionFor('123'), isNull);
    matcher.expect(events, ['focus_existing', 'retry_cancelled', 'waiting_close']);
  });

  test('A click in the close frame waits for disposal and window hide', () async {
    final windows = RdgenRemoteSessions()..opened('123', 'old')..startHiding();
    final hiding = windows.beforeHide();
    var done = false;
    final retry = windows.prepare('123', hasTab: () => false,
        cancelled: (_) => false, remove: () => fail('no tab'),
        focus: () => fail('no tab'), log: (_) {}).whenComplete(() => done = true);
    windows.released('123', 'old', success: true);
    await hiding;
    matcher.expect(done, isFalse);
    windows.hidden();
    matcher.expect(await retry, 'absent');
  });

  test('Failed disposal cannot silently reuse the previous session', () async {
    final windows = RdgenRemoteSessions()..opened('123', 'old');
    windows.released('123', 'old', success: false);
    matcher.expect(await windows.prepare('123', hasTab: () => false,
        cancelled: (_) => false, remove: () => fail('no tab'),
        focus: () => fail('no tab'), log: (_) {}), 'busy');
  });

  testWidgets('Slow disposal times out safely and a later click can proceed', (tester) async {
    final windows = RdgenRemoteSessions()..opened('123', 'first');
    Future<String> probe() => windows.prepare('123', hasTab: () => false,
        cancelled: (_) => false, remove: () => fail('no tab'),
        focus: () => fail('no tab'), log: (_) {});
    final waiting = probe();
    await tester.pump(const Duration(seconds: 9));
    matcher.expect(await waiting, 'busy');
    windows.released('123', 'first', success: true);
    matcher.expect(await probe(), 'absent');
  });

  test('Session preparation carries remember-day support into identity prompts', () async {
    final model = RdgenDevicePasswords(
      currentToken: () => 'token',
      currentServer: () async => 'https://console.test');
    await model.prepareDevice('123', const RdgenPasswordPolicy(
      hasSavedPassword: true, canReveal: true, rememberUntilEndOfDay: true));
    matcher.expect(model.rememberDaySupported, true);
    await model.prepareDevice('123', const RdgenPasswordPolicy(
      hasSavedPassword: true, canReveal: true));
    matcher.expect(model.rememberDaySupported, false);
  });
  testWidgets('Server password button centers the key and label as one group',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 520, child: RdgenServerPasswordButton(onPressed: () {}))))));
    final button = tester.getRect(find.byType(OutlinedButton));
    final key = tester.getRect(find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter is RdgenPasswordKeyPainter));
    final label = tester.getRect(find.text('Connect using password from server'));
    matcher.expect((key.left + label.right) / 2, closeTo(button.center.dx, 1));
    matcher.expect(key.center.dy, closeTo(label.center.dy, 1));
    matcher.expect(button.height, 44);
    matcher.expect(tester.takeException(), isNull);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AlertDialog(
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const TextField(),
          RdgenServerPasswordButton(onPressed: () {}),
        ]))))));
    await tester.pumpAndSettle();
    matcher.expect(tester.takeException(), isNull);
  });

  testWidgets('Automatic server login is opt-in, scoped and bounded per session',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    final options = <String, String>{
      'access_token': 'token',
      'user_info': '{"name":"operator"}',
    };
    var server = 'https://console.test';
    final policies = RdgenPasswordPolicies(
      getOption: (key) => options[key] ?? '',
      setOption: (key, value) async { options[key] = value; },
      currentServer: () async => server);
    var requests = 0, logins = 0;
    var confirmationRequired = false;
    final broker = RdgenPasswordGrantBroker(
      currentToken: () => options['access_token']!, currentServer: () async => server);
    final model = RdgenDevicePasswords(
      policies: policies,
      currentToken: () => options['access_token'] ?? '',
      currentServer: () async => server,
      grantTransport: broker.handle,
      requestOverride: (request) async {
        requests++;
        if (request.url.path.endsWith('/password-confirmations')) {
          matcher.expect(jsonDecode(request.body), {'method': 'password', 'password': 'account secret'});
          confirmationRequired = false;
          return http.Response(jsonEncode({
            'grant': 'renewed',
            'expires_in': 300,
            'expires_at': DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String(),
          }), 200);
        }
        if (confirmationRequired) {
          return http.Response('{"error":{"code":"confirmation_required","methods":["password"]}}', 428);
        }
        matcher.expect(request.headers['X-StatusDesk-Password-Grant'], isIn(['active', 'renewed']));
        return http.Response('{"password":"server secret"}', 200);
      });
    model.accept('token', server, [{
      'device_passwords': {'version': 1, 'can_see_presence': true, 'can_reveal': true},
      'data': [{'id': '123', 'has_saved_password': true}],
    }]);
    Future<void> login(String password) async {
      matcher.expect(password, 'server secret');
      logins++;
    }
    final scope = {'token': 'token', 'server': server};
    await broker.handle({...scope, 'operation': 'write', 'grant': 'active',
      'expires': DateTime.now().millisecondsSinceEpoch + 60000});
    matcher.expect(await model.automaticLogin(context, '123', 'session', login), isFalse);
    matcher.expect(requests, 0);
    matcher.expect(await model.setAutomatic('123', true), isTrue);
    matcher.expect(await model.automaticEnabled('123'), isTrue);
    matcher.expect(await model.automaticEnabled('456'), isFalse);
    options['user_info'] = '{"name":"other"}';
    matcher.expect(await model.automaticEnabled('123'), isFalse);
    options['user_info'] = '{"name":"operator"}';
    server = 'https://other.test';
    matcher.expect(await model.automaticEnabled('123'), isFalse);
    server = 'https://console.test';
    await broker.handle({...scope, 'operation': 'clear'});
    await broker.handle({...scope, 'operation': 'write', 'grant': 'expired',
      'expires': DateTime.now().millisecondsSinceEpoch - 1});
    matcher.expect(await model.automaticLogin(context, '123', 'expired', login), isFalse);
    matcher.expect(requests, 0);
    matcher.expect(find.byType(AlertDialog), findsNothing);
    await broker.handle({...scope, 'operation': 'write', 'grant': 'active',
      'expires': DateTime.now().millisecondsSinceEpoch + 60000});
    matcher.expect(await model.automaticLogin(context, '123', 'session', login), isTrue);
    matcher.expect(await model.automaticLogin(context, '123', 'session', login), isFalse);
    matcher.expect(requests, 1);
    matcher.expect(logins, 1);
    matcher.expect(model.serverPasswordAttempted('session'), isTrue);
    confirmationRequired = true;
    matcher.expect(await model.automaticLogin(context, '123', 'next-session', login), isFalse);
    matcher.expect(requests, 2);
    matcher.expect(find.byType(AlertDialog), findsNothing);
    matcher.expect(model.serverPasswordAttempted('next-session'), isFalse);
    matcher.expect((await broker.handle({...scope, 'operation': 'read'}))?['confirmation'], isNull);
    final next = model.loginSession(context, '123', login, session: 'next-session');
    await tester.pumpAndSettle();
    matcher.expect(find.text('Account password'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'account secret');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    await next;
    matcher.expect(requests, 5);
    matcher.expect(logins, 2);
    matcher.expect(await model.automaticLogin(context, '123', 'expired', login), isTrue);
    matcher.expect(requests, 6);
    matcher.expect(logins, 3);
    model.closeSession('session');
    matcher.expect(model.serverPasswordAttempted('session'), isFalse);
    model.reset();
    matcher.expect(await model.automaticEnabled('123'), isTrue);
    await model.setAutomatic('123', false);
    matcher.expect(await model.automaticEnabled('123'), isFalse);
    matcher.expect(options.values, isNot(contains('server secret')));
  });

  testWidgets('Shredder is disabled without support and cancellation never calls the API',
      (tester) async {
    var requests = 0;
    final model = RdgenDevicePasswords(
      currentToken: () => 'token',
      currentServer: () async => 'https://console.test',
      requestOverride: (_) async {
        requests++;
        return http.Response('{"deleted_count":1}', 200);
      });
    await tester.pumpWidget(MaterialApp(home: RdgenPasswordShredder(service: model)));
    await tester.tap(find.text('Delete all passwords from server'));
    await tester.pumpAndSettle();
    matcher.expect(requests, 0);
    matcher.expect(find.byType(AlertDialog), findsNothing);
    model.accept('token', 'https://console.test', [{
      'device_passwords': {'version': 1, 'bulk_delete_version': 1, 'can_delete_all': true},
      'data': [],
    }]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete all passwords from server'));
    await tester.pumpAndSettle();
    matcher.expect(find.text('Delete all device passwords?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    matcher.expect(requests, 0);
  });

  testWidgets('Shredder confirms identity and clears keys only after server success',
      (tester) async {
    final calls = <String>[];
    final model = RdgenDevicePasswords(
      currentToken: () => 'token',
      currentServer: () async => 'https://console.test',
      requestOverride: (request) async {
        calls.add(request.url.path);
        if (request.url.path.endsWith('/password-confirmations')) {
          matcher.expect(jsonDecode(request.body), {'method': 'password', 'password': 'account secret'});
          return http.Response(jsonEncode({
            'grant': 'fresh',
            'expires_in': 300,
            'expires_at': DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String(),
          }), 200);
        }
        matcher.expect(request.url.path, '/api/statusdesk/saved-passwords/delete-all');
        matcher.expect(jsonDecode(request.body), {'confirm': true});
        if (request.headers['X-StatusDesk-Password-Grant'] != 'fresh') {
          return http.Response('{"error":{"code":"confirmation_required","methods":["password"]}}', 428);
        }
        return http.Response('{"deleted_count":1}', 200);
      });
    model.accept('token', 'https://console.test', [{
      'device_passwords': {'version': 1, 'bulk_delete_version': 1, 'can_delete_all': true,
        'can_see_presence': true, 'can_reveal': true},
      'data': [{'id': '123', 'has_saved_password': true}],
    }]);
    await tester.pumpWidget(MaterialApp(home: RdgenPasswordShredder(service: model)));
    matcher.expect(model.canConnect('123'), isTrue);
    await tester.tap(find.text('Delete all passwords from server'));
    await tester.pumpAndSettle();
    matcher.expect(calls, isEmpty);
    await tester.tap(find.text('Delete all passwords'));
    await tester.pumpAndSettle();
    matcher.expect(model.has('123'), isTrue);
    await tester.enterText(find.byType(TextField), 'account secret');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    matcher.expect(calls.length, 3);
    matcher.expect(model.has('123'), isFalse);
    matcher.expect(model.hasRememberedConfirmation, isFalse);
  });

  test(
      'Old servers never request password policy; explicit ownership is scoped to the current account',
      () async {
    final options = <String, String>{'access_token': 'token'};
    var requests = 0;
    final policies = RdgenPasswordPolicies(
        getOption: (key) => options[key] ?? '',
        setOption: (key, value) async {
          options[key] = value;
        },
        currentServer: () async => 'https://console.test',
        clientFactory: () => MockClient((request) async {
              requests++;
              matcher.expect(request.url.path,
                  '/api/statusdesk/devices/123/password-policy');
              matcher.expect(request.headers['Authorization'], 'Bearer token');
              return http.Response(
                  '{"version":1,"is_owned":true,"can_save":true,"can_reveal":true}',
                  200);
            }));
    matcher.expect((await policies.load('123')).owned, false);
    matcher.expect(requests, 0);
    await policies.acceptCapabilities(
        'token', 'https://console.test', {'version': 1, 'policy_version': 1});
    final policy = await policies.load('123');
    matcher.expect(policy.owned, true);
    matcher.expect(policy.canSave, true);
    matcher.expect(options['rdgen-password-owner-123'], isNotEmpty);
    options['access_token'] = 'another';
    matcher.expect((await policies.load('123')).owned, false);
    matcher.expect(options['rdgen-password-owner-123'], '');
    matcher.expect(requests, 1);
  });
  testWidgets(
      'Server save is sent only after successful login, cancellation discards it',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    final options = <String, String>{'access_token': 'token'};
    final policies = RdgenPasswordPolicies(
        getOption: (key) => options[key] ?? '',
        setOption: (key, value) async {
          options[key] = value;
        },
        currentServer: () async => 'https://console.test',
        clientFactory: () => MockClient((_) async => http.Response(
            '{"version":1,"is_owned":false,"can_save":true,"can_reveal":true}',
            200)));
    await policies.acceptCapabilities(
        'token', 'https://console.test', {'version': 1, 'policy_version': 1});
    var writes = 0;
    final model = RdgenDevicePasswords(
        policies: policies,
        currentToken: () => 'token',
        currentServer: () async => 'https://console.test',
        requestOverride: (request) async {
          writes++;
          matcher.expect(
              request.url.path, '/api/statusdesk/devices/123/saved-password');
          matcher
              .expect(jsonDecode(request.body), {'password': ' exact secret '});
          return http.Response('{"saved":true}', 200);
        });
    await model.queueSave('cancelled', '123', 'wrong', true);
    matcher.expect(writes, 0);
    model.discardSave('cancelled');
    await model.completeSave(context, 'cancelled', passwordVerified: true);
    matcher.expect(writes, 0);
    for (final evidence in [null, '{}', '{"rdgen_password_verified":false}', 'broken']) {
      await model.queueSave('click', '123', 'unverified', true);
      await model.completeSave(context, 'click', passwordVerified: rdgenVerifiedDevicePassword(evidence));
      matcher.expect(writes, 0);
    }
    await model.queueSave('success', '123', ' exact secret ', true);
    matcher.expect(writes, 0);
    await model.completeSave(context, 'success', passwordVerified: true);
    matcher.expect(writes, 1);
    await model.completeSave(context, 'success', passwordVerified: true);
    matcher.expect(writes, 1);
  });
  for (final scenario in ['fresh', 'short', 'retry', 'unavailable']) {
    testWidgets(
        'Inline account confirmation is reused when saving another device in another window: $scenario',
        (tester) async {
      late BuildContext context;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        context = c;
        return const Scaffold();
      })));
      final options = <String, String>{'access_token': 'token'};
      final policies = RdgenPasswordPolicies(
          getOption: (key) => options[key] ?? '',
          setOption: (key, value) async { options[key] = value; },
          currentServer: () async => 'https://console.test',
          clientFactory: () => MockClient((_) async => http.Response(
              '{"version":1,"is_owned":false,"can_save":true,"can_reveal":true}', 200)));
      await policies.acceptCapabilities(
          'token', 'https://console.test', {'version': 1, 'policy_version': 1, 'remember_until_end_of_day_supported': true});
      final requests = <http.Request>[];
      var slot = '';
      var writes = 0;
      String native(String key) {
        if (key == 'rdgen-confirmation-read') return slot;
        const prefix = 'rdgen-confirmation-cas:';
        final pair = jsonDecode(key.substring(prefix.length));
        if (pair[0] != slot) return 'retry';
        slot = pair[1];
        return 'ok';
      }
      RdgenPasswordGrantBroker broker() => RdgenPasswordGrantBroker(
          currentToken: () => 'token', native: native,
          currentServer: () async => 'https://console.test');
      if (scenario == 'short') {
        await broker().handle({
          'operation': 'write', 'token': 'token', 'server': 'https://console.test',
          'grant': 'five-minutes', 'expires': DateTime.now().millisecondsSinceEpoch + 300000,
          'remember_day': false,
        });
      }
      RdgenDevicePasswords window() {
        final owner = broker();
        return RdgenDevicePasswords(
          policies: policies,
          grantTransport: (message) async {
            if (message['operation'] == 'write') {
              writes++;
              if (scenario == 'unavailable' || (scenario == 'retry' && writes == 1)) {
                return {'supported': true, 'confirmation': null};
              }
            }
            return owner.handle(message);
          },
          currentToken: () => 'token',
          currentServer: () async => 'https://console.test',
          requestOverride: (request) async {
            requests.add(request);
            if (request.url.path.endsWith('/password-confirmations')) {
              matcher.expect(jsonDecode(request.body),
                  {'method': 'password', 'password': ' account secret ', 'remember_until_end_of_day': true});
              return http.Response(jsonEncode({
                'grant': 'confirmed',
                'expires_in': 14400,
                'expires_at': DateTime.now().toUtc().add(const Duration(hours: 4)).toIso8601String(),
              }), 200);
            }
            matcher.expect(jsonDecode(request.body), {'password': 'device secret'});
            if (!['five-minutes', 'confirmed'].contains(request.headers['X-StatusDesk-Password-Grant'])) {
              return http.Response(
                  '{"error":{"code":"confirmation_required","methods":["password","oidc"]}}', 428);
            }
            return http.Response('{"saved":true}', 200);
          });
      }
      final model = window();
      final nextWindow = window();
      await nextWindow.prepareDevice('456', await policies.load('456'));
      matcher.expect(nextWindow.hasRememberedConfirmation, isFalse);
      await model.queueSave('session', '123', 'device secret', true,
          accountPassword: ' account secret ', rememberDay: true);
      matcher.expect(requests, isEmpty);
      await model.completeSave(context, 'session', passwordVerified: true);
      matcher.expect(requests.length, 3);
      matcher.expect(requests.first.headers['X-StatusDesk-Password-Grant'], isNull);
      matcher.expect(requests.last.headers['X-StatusDesk-Password-Grant'], 'confirmed');
      matcher.expect(writes, ['retry', 'unavailable'].contains(scenario) ? 2 : 1);
      matcher.expect(slot, isNot(contains('account secret')));
      matcher.expect(slot, isNot(contains('device secret')));
      matcher.expect(slot, isNot(contains('"token"')));
      matcher.expect(find.byType(AlertDialog), findsNothing);
      matcher.expect(find.byType(SimpleDialog), findsNothing);
      await model.completeSave(context, 'session', passwordVerified: true);
      matcher.expect(requests.length, 3);
      matcher.expect(model.hasRememberedConfirmation, isTrue);
      // A dialog opened before the grant was published must refresh on Save selection.
      matcher.expect(nextWindow.hasRememberedConfirmation, isFalse);
      await nextWindow.refreshConfirmation();
      if (scenario == 'unavailable') {
        matcher.expect(nextWindow.hasRememberedConfirmation, isFalse);
        return;
      }
      final laterWindow = window();
      await laterWindow.prepareDevice('789', await policies.load('789'));
      matcher.expect(laterWindow.hasRememberedConfirmation, isTrue);
      matcher.expect(nextWindow.hasRememberedConfirmation, isTrue);
      await nextWindow.queueSave('next', '456', 'device secret', true);
      await nextWindow.completeSave(context, 'next', passwordVerified: true);
      matcher.expect(requests.length, 4);
      matcher.expect(requests.last.url.path, endsWith('/devices/456/saved-password'));
      model.reset();
      matcher.expect(model.hasRememberedConfirmation, isFalse);
    });
  }
  testWidgets(
      'A single key click shows information without revealing a password or connecting',
      (tester) async {
    var requests = 0;
    final options = {'user_info': '{"name":"operator"}', 'access_token': 'token'};
    final model = RdgenDevicePasswords(
        policies: RdgenPasswordPolicies(
          getOption: (key) => options[key] ?? '',
          setOption: (key, value) async { options[key] = value; },
          currentServer: () async => 'https://console.test'),
        currentToken: () => 'token',
        currentServer: () async => 'https://console.test',
        requestOverride: (_) async {
          requests++;
          return http.Response('{"password":" exact secret "}', 200);
        });
    model.accept('token', 'https://console.test', [
      {
        'device_passwords': {
          'version': 1,
          'can_see_presence': true,
          'can_reveal': true
        },
        'data': [
          {'id': '123', 'has_saved_password': true}
        ]
      }
    ]);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: Row(mainAxisSize: MainAxisSize.min, children: [
      const Text('Alias'),
      RdgenPasswordKey('123', service: model)
    ])))));
    matcher.expect(
        tester.getSize(find.byType(IconButton)).height, lessThanOrEqualTo(16));
    await tester.tap(find.byType(IconButton));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    matcher.expect(requests, 0);
    matcher.expect(find.text('Password saved on server'), findsOneWidget);
    matcher.expect(find.text('Connect using password from server'), findsOneWidget);
    matcher.expect(find.byType(AlertDialog), findsOneWidget);
    final toggle = find.widgetWithText(CheckboxListTile, 'Automatically use password from server');
    matcher.expect(tester.widget<CheckboxListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    matcher.expect(await model.automaticEnabled('123'), isTrue);
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    matcher.expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.byType(IconButton));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    matcher.expect(find.byType(AlertDialog), findsOneWidget);
    matcher.expect(tester.widget<CheckboxListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    matcher.expect(await model.automaticEnabled('123'), isFalse);
    matcher.expect(requests, 0);
  });
  testWidgets('Connection checkbox and device key share a preference without logging in',
      (tester) async {
    final options = {'access_token': 'token', 'user_info': '{"name":"operator"}'};
    var requests = 0;
    final model = RdgenDevicePasswords(
      currentToken: () => options['access_token']!,
      currentServer: () async => 'https://console.test',
      policies: RdgenPasswordPolicies(
        getOption: (key) => options[key] ?? '',
        setOption: (key, value) async { options[key] = value; },
        currentServer: () async => 'https://console.test'),
      requestOverride: (_) async {
        requests++;
        return http.Response('{}', 428);
      });
    await model.prepareDevice('123', const RdgenPasswordPolicy(
        hasSavedPassword: true, canReveal: true));
    final key = await model.automaticPreferenceKey('123');
    matcher.expect(key, isNotNull);
    matcher.expect(await model.automaticPreferenceKey('456'), isNull);
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
      context = c;
      return SizedBox(width: 380, child: Column(children: [
        RdgenServerPasswordButton(onPressed: () { requests++; }),
        RdgenAutomaticPasswordOption(service: model, id: '123',
            preferenceKey: key!, compact: true),
      ]));
    }))));
    final toggle = find.widgetWithText(CheckboxListTile, 'Automatically use password from server');
    matcher.expect(tester.widget<CheckboxListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    matcher.expect(await model.automaticEnabled('123'), isTrue);
    matcher.expect(await model.automaticEnabled('456'), isFalse);
    matcher.expect(find.byType(AlertDialog), findsNothing);
    final info = model.showPasswordInformation(context, '123');
    await tester.pumpAndSettle();
    final inInfo = find.descendant(of: find.byType(AlertDialog), matching: toggle);
    matcher.expect(tester.widget<CheckboxListTile>(inInfo).value, isTrue);
    await tester.tap(inInfo);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    await info;
    matcher.expect(tester.widget<CheckboxListTile>(toggle).value, isFalse);
    matcher.expect(await model.automaticEnabled('123'), isFalse);
    matcher.expect(requests, 0);
    model.applyDevicePresence('123', const RdgenPasswordPolicy(
        hasSavedPassword: true, canReveal: false));
    await tester.pumpAndSettle();
    matcher.expect(toggle, findsNothing);
    matcher.expect(await model.automaticPreferenceKey('123'), isNull);
    matcher.expect(tester.takeException(), isNull);
  });

  testWidgets('Double clicking a password key never activates the device card',
      (tester) async {
    final model = RdgenDevicePasswords(currentToken: () => 'token');
    model.accept('token', 'https://console.test', [
      {
        'device_passwords': {
          'version': 1,
          'can_see_presence': true,
          'can_reveal': false
        },
        'data': [
          {'id': '123', 'has_saved_password': true}
        ],
      }
    ]);
    var connections = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: GestureDetector(
      onDoubleTap: () => connections++,
      child: RdgenPasswordKey('123', service: model),
    ))));
    await tester.tap(find.byType(IconButton));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    matcher.expect(connections, 0);
    matcher.expect(find.byType(CheckboxListTile), findsNothing);
    matcher.expect(
        find.text('Password saved on server'),
        findsOneWidget);
    matcher.expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Got it'));
    await tester.pumpAndSettle();
  });
  testWidgets(
      'Account confirmation resumes the original login and reuses only the in-memory grant',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    var confirmations = 0;
    var reads = 0;
    var writes = 0;
    final model = RdgenDevicePasswords(
        currentToken: () => 'token',
        currentServer: () async => 'https://console.test',
        requestOverride: (request) async {
          if (request.url.path.endsWith('/password-confirmations')) {
            confirmations++;
            matcher.expect(jsonDecode(request.body),
                {'method': 'password', 'password': 'personal-password'});
            matcher.expect(
                request.headers.containsKey('X-StatusDesk-Password-Grant'),
                false);
            return http.Response(
                jsonEncode({
                  'grant': 'test-grant',
                  'expires_in': 300,
                  'expires_at': DateTime.now()
                      .toUtc()
                      .add(const Duration(minutes: 5))
                      .toIso8601String()
                }),
                200);
          }
          reads++;
          if (request.headers['X-StatusDesk-Password-Grant'] != 'test-grant') {
            return http.Response(
                '{"error":{"code":"confirmation_required","methods":["password"]}}',
                428);
          }
          return http.Response('{"password":" exact secret "}', 200);
        });
    model.accept('token', 'https://console.test', [
      {
        'device_passwords': {
          'version': 1,
          'can_see_presence': true,
          'can_reveal': true
        },
        'data': [
          {'id': '123', 'has_saved_password': true}
        ],
      }
    ]);
    final copying = model.loginSession(context, '123', (_) async { writes++; });
    await tester.pumpAndSettle();
    matcher.expect(find.text('Account password'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'personal-password');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Confirm'));
    await tester.pumpAndSettle();
    await copying;
    final again = model.loginSession(context, '123', (_) async { writes++; });
    await tester.pumpAndSettle();
    await again;
    matcher.expect(writes, 2);
    matcher.expect(confirmations, 1);
    matcher.expect(reads, 3);
    model.reset();
    matcher.expect(model.has('123'), false);
  });
  testWidgets(
      'A pending reveal is single flight and a previous account cannot consume the device password',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      context = c;
      return const Scaffold();
    })));
    var token = 'first';
    var requests = 0;
    var writes = 0;
    final response = Completer<http.Response>();
    final model = RdgenDevicePasswords(
        currentToken: () => token,
        currentServer: () async => 'https://console.test/prefix',
        requestOverride: (request) async {
          requests++;
          matcher.expect(request.url.path,
              '/prefix/api/statusdesk/devices/000123/saved-password/reveal');
          matcher.expect(request.followRedirects, false);
          matcher.expect(request.headers['Authorization'], 'Bearer first');
          matcher.expect(jsonDecode(request.body), {});
          return response.future;
        });
    model.accept(token, 'https://console.test/prefix', [
      {
        'device_passwords': {
          'version': 1,
          'can_see_presence': true,
          'can_reveal': true,
          'can_open_device_page': true
        },
        'data': [
          {
            'id': '000123',
            'has_saved_password': true,
            'device_page_path': '/prefix/devices/42'
          }
        ],
      }
    ]);
    matcher.expect(model.page('000123')!.path, '/prefix/devices/42');
    final copying = model.loginSession(context, '000123', (_) async { writes++; });
    await tester.pump();
    await model.loginSession(context, '000123', (_) async { writes++; });
    matcher.expect(requests, 1);
    token = 'second';
    response.complete(http.Response('{"password":"never-copy"}', 200));
    await tester.pumpAndSettle();
    await copying;
    matcher.expect(writes, 0);
    matcher.expect(model.has('000123'), false);
  });
  test('Old Console and unknown capabilities hide every new action', () {
    final model = RdgenDevicePasswords();
    model.accept('token', 'https://console.test', [
      {
        'data': [
          {
            'id': '001',
            'has_saved_password': true,
            'device_page_path': '/devices/42'
          }
        ]
      }
    ]);
    matcher.expect(model.see, false);
    matcher.expect(model.open, false);
    model.accept('token', 'https://console.test', [
      {
        'device_passwords': {'version': 2, 'can_see_presence': true},
        'data': []
      }
    ]);
    matcher.expect(model.see, false);
  });
  test('Every page must agree on capabilities; presence must be a boolean', () {
    final model = RdgenDevicePasswords();
    final caps = {
      'version': 1,
      'can_see_presence': true,
      'can_reveal': false,
      'can_open_device_page': true
    };
    model.accept('token', 'https://console.test', [
      {
        'device_passwords': caps,
        'data': [
          {
            'id': '001',
            'has_saved_password': true,
            'device_page_path': '/devices/42'
          }
        ]
      },
      {
        'device_passwords': caps,
        'data': [
          {
            'id': '002',
            'has_saved_password': 'true',
            'device_page_path': '//evil.test'
          }
        ]
      },
    ]);
    matcher.expect(model.see, true);
    matcher.expect(model.reveal, false);
    model.accept('token', 'https://console.test', [
      {'device_passwords': caps, 'data': []},
      {'data': []}
    ]);
    matcher.expect(model.see, false);
    matcher.expect(model.open, false);
  });
}
