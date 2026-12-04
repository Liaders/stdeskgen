import 'dart:convert';
import 'rdgen_session_work_groups.dart';
import 'rdgen_organization_catalog.dart';

void check(bool condition) {
  if (!condition) throw StateError('Session accounting contract violated');
}

Future<void> main() async {
  final calls = <String>[];
  var account = 'operator';
  var conflict = false;
  var pendingAudit = true;
  Future<WorkGroupReply> request(String method, Uri uri, String token, String? body) async {
    check(token == 'operator');
    calls.add('$method $uri ${body ?? ''}');
    if (uri.path.endsWith('/active')) {
      check(uri.queryParameters['conn_type'] == '0');
      if (pendingAudit) { pendingAudit = false; return WorkGroupReply(200, '""'); }
      return WorkGroupReply(200, jsonEncode('guid-${uri.queryParameters['session_id']}'));
    }
    if (method == 'PUT') {
      check(jsonDecode(body!)['group_id'] == 7);
      return WorkGroupReply(conflict ? 409 : 200, conflict ? '{}' : '{"saved":true}');
    }
    return WorkGroupReply(200, conflict
      ? '{"status":"selected","group":{"id":8,"name":"Other session choice"}}'
      : '{"status":"required","group":null,"groups":[{"id":7,"name":"A"},{"id":8,"name":"B"}]}');
  }
  WorkGroupSession make(String id, {WorkGroupRequest? transport}) => WorkGroupSession(
      Uri.parse('https://console.test/prefix/api/audit/conn/active'), '123', id,
      0, 'operator', transport ?? request, () => account == 'operator');

  // Delayed audit; simultaneous connections to the same device, exact u64 strings.
  final first = make('18446744073709551615');
  final second = make('18446744073709551614');
  check(await first.resolve(delay: (_) async {}));
  check(await second.resolve(delay: (_) async {}));
  check((await first.read())!['status'] == 'required');
  check((await second.read())!['status'] == 'required');
  check(!calls.any((c) => c.startsWith('PUT'))); // Cancel means no assignment.
  check((await first.select(7))!['status'] == 'selected');
  check(calls.last.contains('/prefix/api/statusdesk/sessions/guid-18446744073709551615/work-group'));
  check(!calls.last.contains('18446744073709551614'));
  conflict = true;
  final state = await second.select(7);
  check(state!['group']['id'] == 8); // Respect the immutable server snapshot.
  check(calls.last.startsWith('GET '));

  // Account changes cannot submit using captured credentials.
  final count = calls.length;
  account = 'other';
  try { await first.select(7); throw Exception('Expected authorization failure'); }
  on StateError { check(calls.length == count); }
  account = 'operator';
  for (final status in ['automatic', 'selected', 'ungrouped', null]) {
    final s = make('42', transport: (method, uri, token, body) async {
      check(method == 'GET');
      return WorkGroupReply(200, uri.path.endsWith('/active')
          ? '"guid"' : jsonEncode({'status': status, 'group': null}));
    });
    check(await s.resolve());
    check((await s.read())!['status'] == status); // No picker or PUT needed.
  }
  final old = make('43', transport: (_, uri, token, body) async =>
      WorkGroupReply(uri.path.endsWith('/active') ? 200 : 404, '"guid"'));
  check(await old.resolve());
  check(await old.read() == null);
  await testLiveSwitch();
  final catalog = await loadWorkOrganizations(Uri.parse('https://console.test/prefix'), 'operator',
      (_, uri, token, body) async {
    check(uri.path == '/prefix/api/statusdesk/organizations');
    check(token == 'operator');
    final first = uri.queryParameters['current'] == '1';
    return WorkGroupReply(200, first
        ? '{"total":2,"data":[{"id":7,"name":"A","peer_ids":["123","123"]}]}'
        : '{"total":2,"data":[{"id":8,"name":"B","peer_ids":["123"]}]}');
  }, () => true);
  check(catalog!.length == 2 && catalog.every((g) => g.peerIds.contains('123')));
  check(catalog.first.peerIds.length == 1);
  final snapshot = jsonDecode(jsonEncode(catalog.map((row) => {
    'id': row.id, 'name': row.name, 'peer_ids': row.peerIds.toList(),
  }).toList()));
  final restored = readWorkOrganizationCache(snapshot)!;
  check(restored.length == 2 && restored.every((row) => row.peerIds.contains('123')));
  check(readWorkOrganizationCache(null) == null);
  check(readWorkOrganizationCache([{'id':7,'name':'A','peer_ids':[123]}]) == null);
  check(readWorkOrganizationCache([snapshot.first, snapshot.first]) == null);
  check(await loadWorkOrganizations(Uri.parse('https://console.test'), 'operator',
      (_, uri, token, body) async => WorkGroupReply(404, '{}'), () => true) == null);
  for (final code in [401, 403, 500, 200]) {
    final failed = make('44', transport: (method, uri, token, body) async =>
        WorkGroupReply(method == 'PUT' ? code : 200,
            method == 'PUT' ? '{"saved":false}' : '"guid"'));
    check(await failed.resolve());
    try { await failed.select(7); throw Exception('Expected save failure'); }
    on StateError { /* No fake saved state. */ }
  }
  print('Exact session IDs, delayed audits, cancellation, conflicts, authorization and unsupported servers: OK');
}

Future<void> testLiveSwitch() async {
  int revision = 0, group = 7, posts = 0, gets = 0;
  var loseReply = false, denied = false;
  Map<String, dynamic> state() => {
    'api_version': 2, 'status': 'selected', 'group': {'id': group, 'name': 'Group $group'},
    'supports_work_group_switch': true, 'work_group_revision': revision,
    'permissions': {'can_switch_work_group': true}
  };
  final s = WorkGroupSession(Uri.parse('https://console.test/api/audit/conn/active'),
      '35', '12345678901234567890', 0, 'token', (method, uri, token, body) async {
    if (uri.path.endsWith('/active')) return WorkGroupReply(200, '"exact-guid"');
    if (method == 'GET') {
      check(uri.path.endsWith('/sessions/exact-guid/work-group'));
      gets++;
      return WorkGroupReply(200, jsonEncode(state()));
    }
    check(method == 'POST' && uri.path.endsWith('/sessions/exact-guid/work-group/switch'));
    posts++;
    if (denied) return WorkGroupReply(403, '{}');
    final payload = jsonDecode(body!);
    if (payload['expected_revision'] != revision) return WorkGroupReply(409, '{}');
    if (posts == 1) check(payload['attach_device_if_needed'] == true);
    group = payload['group_id'] as int;
    revision++;
    if (loseReply) throw StateError('response lost after commit');
    return WorkGroupReply(200, jsonEncode(state()));
  }, () => true);
  check(await s.resolve());
  final initial = (await s.read())!;
  try { await s.switchTo({...initial}..remove('supports_work_group_switch'), 8); throw Exception('Old server'); }
  on WorkGroupSwitchError { check(posts == 0); }
  final b = await s.switchTo(initial, 8, attachDevice: true);
  check(b['group']['id'] == 8 && revision == 1);
  loseReply = true;
  final a = await s.switchTo(b, 7);
  check(a['group']['id'] == 7 && revision == 2 && gets == 2);
  try { await s.switchTo(initial, 8); throw Exception('Stale revision after A-B-A'); }
  on WorkGroupSwitchError catch (e) { check(e.code == 409 && e.snapshot?['work_group_revision'] == 2); }
  denied = true;
  try { await s.switchTo(a, 8); throw Exception('Forbidden'); }
  on WorkGroupSwitchError catch (e) { check(e.code == 403 && gets == 3 && revision == 2); }
}
