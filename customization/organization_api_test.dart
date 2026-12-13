import 'dart:async';
import 'dart:convert';
import 'rdgen_group_refresh.dart';
import 'rdgen_organization_api.dart';
import 'rdgen_session_work_groups.dart';

void check(bool condition) { if (!condition) throw StateError('Organization API contract'); }

Future<void> main() async {
  check(rdgenValidInn('7707083893') && rdgenValidInn('500100732259'));
  check(!rdgenValidInn('7707083894') && !rdgenValidInn('500100732258') && !rdgenValidInn(''));
  var creates = 0;
  var attachments = 0;
  final createBodies = <String>[];
  final attachBodies = <String>[];
  final api = RdgenOrganizationApi(Uri.parse('https://console.test/prefix'), '000123',
    (method, uri, body) async {
      check(uri.path.startsWith('/prefix/api/statusdesk/'));
      check(uri.queryParameters['rdgen_request_scope']!.isNotEmpty);
      if (uri.path.endsWith('/organization-options')) return WorkGroupReply(200,
        '{"api_version":2,"total":1,"data":[{"id":7,"name":"A"}],"bindings":[],"permissions":{"can_attach":true,"can_create":true,"can_create_with_inn":true}}');
      if (uri.path.endsWith('/organization-inn-lookup')) {
        check(method == 'GET' && uri.queryParameters['device_id'] == '000123');
        check(uri.queryParameters['inn'] == '7707083893');
        return WorkGroupReply(200, '{"inn":"7707083893","existing":{"id":7,"name":"A"},"suggestions":[]}');
      }
      check(method == 'POST');
      if (uri.path.endsWith('/organizations')) {
        createBodies.add(body!);
        creates++;
        check(jsonDecode(body)['device_id'] == '000123');
        if (creates == 1) throw StateError('Lost response after durable creation');
        return WorkGroupReply(200, '{"organization":{"id":7,"name":"A"},"user_group_ids":[3]}');
      }
      attachBodies.add(body!);
      attachments++;
      if (attachments == 1) return WorkGroupReply(429, '{}', retryAfter: '120');
      return WorkGroupReply(200, '{"organization":{"id":7,"name":"A"},"bindings":[{"id":7,"name":"A","kind":"primary"}]}');
    });
  try { await api.create({'name':'A'}); throw StateError('Expected denial'); }
  on RdgenOrganizationApiError catch (e) { check(e.status == 403); }
  check(creates == 0);
  check((await api.search()).single['id'] == 7);
  check((await api.lookupInn('7707083893'))['existing']['id'] == 7);
  const fields = {'name':'A','inn':'7707083893','note':null,'user_group_ids':[3]};
  try { await api.create(fields); } on StateError { /* Recover the same operation. */ }
  check(api.pendingCreate != null);
  check((await api.create(fields))['id'] == 7);
  check(createBodies.length == 2 && createBodies[0] == createBodies[1]);
  check(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
      .hasMatch(jsonDecode(createBodies.first)['request_id']));
  try { await api.attach(7); } on RdgenOrganizationApiError catch (e) { check(e.status == 429); }
  try { await api.attach(7); } on RdgenOrganizationApiError catch (e) { check(e.status == 429); }
  check(attachments == 1); // Retry-After is honored without resubmitting.
  api.retryAt = DateTime.now().subtract(const Duration(seconds:1));
  await api.attach(7);
  check(attachBodies.length == 2 && attachBodies.first == attachBodies.last);
  check(api.bindings.single['id'] == 7);
  await aliasContract();
  await catalogCacheContract();
  await groupRefreshContract();
  print('Organization permissions, scoped requests, durable retry IDs and rate limiting: OK');
}

Future<void> aliasContract() async {
  var alias = '';
  var fail = true;
  final api = RdgenOrganizationApi(Uri.parse('https://console.test'), '000123', (method, uri, body) async {
    check(uri.path == '/api/statusdesk/devices/000123/alias');
    if (method == 'PUT') {
      alias = jsonDecode(body!)['alias'];
      if (fail) { fail = false; throw StateError('Lost alias response'); }
    }
    return WorkGroupReply(200, jsonEncode({'api_version':2,'device_id':'000123',
      'alias':alias,'can_set_alias':true,'max_length':255, if (method == 'PUT') 'saved':true}));
  });
  await api.readAlias();
  check(api.canSetAlias && api.alias == '');
  var failed = false;
  try { await api.saveAlias('New name'); } catch (_) { failed = true; }
  check(failed && api.alias == 'New name'); // Recovery reads the authoritative value.
  await api.saveAlias('0');
  check(api.alias == '0');
  final old = RdgenOrganizationApi(api.base, api.peerId, (_, __, ___) async => WorkGroupReply(404, '{}'));
  await old.readAlias();
  check(!old.canSetAlias && old.alias == null);
}

Future<void> catalogCacheContract() async {
  var stored = '';
  var pages = 0;
  var bound = 1;
  var secondName = "Original";
  var forbidden = false;
  RdgenOrganizationApi api() => RdgenOrganizationApi(Uri.parse('https://console.test'), '123', (method, uri, body) async {
    if (forbidden) return WorkGroupReply(403, '{}');
    pages++;
    check(uri.queryParameters['pageSize'] == '500');
    final page = int.parse(uri.queryParameters['current']!);
    return WorkGroupReply(200, jsonEncode({'api_version':2,'total':501,
      'data': List.generate(page == 1 ? 500 : 1, (i) => {'id':(page - 1)*500+i+1,'name':page == 2 ? secondName : 'Group ' + ((page - 1)*500+i+1).toString()}),
      'bindings':[{'id':bound,'name':'Group ' + bound.toString()}], 'permissions':{'can_attach':true}}));
  }, readCatalog: () => stored, writeCatalog: (value) async { stored = value; });
  check((await api().search()).length == 501 && pages == 2);
  check(api().cachedChoices().length == 501);
  bound = 2;
  secondName = "Renamed";
  final fresh = api();
  check((await fresh.search()).last["name"] == secondName && pages == 4);
  check(fresh.bindings.single['id'] == 2);
  final expired = jsonDecode(stored);
  expired['saved_at'] = DateTime.now().subtract(const Duration(hours:13)).toIso8601String();
  stored = jsonEncode(expired);
  await api().search();
  check(pages == 6);
  forbidden = true;
  try { await api().search(); } on RdgenOrganizationApiError catch (e) { check(e.status == 403); }
  check(stored.isEmpty);
}

Future<void> groupRefreshContract() async {
  final gate = RdgenGroupRefresh();
  final response = Completer<void>();
  var requests = 0;
  Future<void> load() async { requests++; await response.future; }
  final first = gate.run('server/account', load);
  final second = gate.run('server/account', load);
  check(requests == 1);
  response.complete();
  await Future.wait([first,second]);
  gate.catalogAt = DateTime.now();
  await gate.run('server/account', () async { check(gate.catalogFresh); });
  await gate.run('server/account', () async { check(!gate.catalogFresh); }, catalog: true);
  gate.catalogAt = DateTime.now();
  await gate.run('other/account', () async { check(!gate.catalogFresh); });
}
