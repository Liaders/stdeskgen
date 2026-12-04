// Session-scoped accounting only. No device preferences or credential cache.
import 'dart:convert';
import 'dart:math';

class WorkGroupReply {
  final int code;
  final String body;
  final String? retryAfter;
  WorkGroupReply(this.code, this.body, {this.retryAfter});
}

typedef WorkGroupRequest = Future<WorkGroupReply> Function(
    String method, Uri uri, String token, String? body);

class WorkGroupSwitchError implements Exception {
  final int code;
  final Map<String, dynamic>? snapshot;
  WorkGroupSwitchError(this.code, [this.snapshot]);
}

class WorkGroupSession {
  final Uri audit;
  final String peerId, connectionId, token;
  final int connectionType;
  final WorkGroupRequest request;
  final bool Function() authorized;
  final int? preferredGroupId;
  String? _guid;
  int _readSequence = 0;
  final String _requestScope = List.generate(4, (_) =>
      Random.secure().nextInt(1 << 32).toRadixString(16).padLeft(8, '0')).join();

  WorkGroupSession(this.audit, this.peerId, this.connectionId,
      this.connectionType, this.token, this.request, this.authorized,
      {this.preferredGroupId});

  int? preferredChoice(List<Map<String, dynamic>> groups) =>
      groups.any((g) => g['id'] == preferredGroupId) ? preferredGroupId : null;

  void _check() {
    if (!authorized()) throw StateError('Account changed');
  }

  Future<WorkGroupReply> _request(String method, Uri uri, [String? body]) async {
    _check();
    final reply = await request(method, uri, token, body);
    _check();
    return reply;
  }

  Future<WorkGroupReply> requestAuthorized(String method, Uri uri, [String? body]) =>
      _request(method, uri, body);

  // The u64 remains a decimal STRING, including values above 2^53.
  Future<bool> resolve({Future<void> Function(Duration)? delay}) async {
    if (token.isEmpty || !RegExp(r'^[1-9][0-9]*$').hasMatch(connectionId) ||
        !['https', 'http'].contains(audit.scheme) || audit.userInfo.isNotEmpty ||
        !audit.path.endsWith('/api/audit/conn/active')) return false;
    final uri = audit.replace(queryParameters: {
      'id': peerId, 'session_id': connectionId,
      'conn_type': '$connectionType',
      // The Rust HTTP bridge keys pending responses by URL. Keep this request
      // separate from the independent end-of-session note GUID lookup.
      'statusdesk_work_group': '1',
      'rdgen_request_scope': _requestScope,
    });
    const waits = [1, 1, 2, 2, 3, 3];
    for (final seconds in waits) {
      final reply = await _request('GET', uri);
      if (reply.code != 200) return false;
      final guid = jsonDecode(reply.body);
      if (guid is String && guid.isNotEmpty) {
        if (!RegExp(r'^[a-zA-Z0-9-]+$').hasMatch(guid)) return false;
        _guid = guid;
        return true;
      }
      await (delay ?? Future<void>.delayed)(Duration(seconds: seconds));
    }
    return false;
  }

  Uri get _uri => audit.replace(
      path: audit.path.substring(0, audit.path.length - '/audit/conn/active'.length) +
          '/statusdesk/sessions/$_guid/work-group',
      queryParameters: {'rdgen_request_scope': _requestScope}, fragment: '');

  Future<Map<String, dynamic>?> read() async {
    if (_guid == null) throw StateError('Session not resolved');
    final uri = _uri;
    final reply = await _request('GET', uri.replace(queryParameters: {
      ...uri.queryParameters, 'rdgen_read': '${++_readSequence}',
    }));
    if ([404, 405, 501].contains(reply.code)) return null; // Older servers.
    if (reply.code != 200) throw StateError('Work group read: ${reply.code}');
    final state = jsonDecode(reply.body);
    if (state is! Map<String, dynamic> ||
        ![null, 'required', 'automatic', 'selected', 'ungrouped'].contains(state['status'])) {
      throw FormatException('Invalid work group state');
    }
    return state;
  }

  Future<Map<String, dynamic>?> select(int groupId, {bool attachDevice = false}) async {
    final reply = await _request('PUT', _uri, jsonEncode({'group_id': groupId,
      if (attachDevice) 'attach_device_if_needed': true}));
    if (reply.code == 200 && jsonDecode(reply.body) is Map &&
        jsonDecode(reply.body)['saved'] == true) {
      return {'status': 'selected', 'group': {'id': groupId}};
    }
    // Never overwrite a concurrent choice; re-read the server snapshot.
    if (reply.code == 409 || reply.code == 422) return read();
    throw StateError('Work group not saved: ${reply.code}');
  }

  // (GUID, expected_revision) identifies one transition. A delayed or repeated
  // request cannot open a second interval, even if the group later changes back.
  Future<Map<String, dynamic>> switchTo(Map<String, dynamic> before, int id,
      {bool attachDevice = false}) async {
    final revision = before['work_group_revision'];
    if (_guid == null || before['supports_work_group_switch'] != true ||
        before['permissions']?['can_switch_work_group'] != true ||
        !['selected', 'automatic'].contains(before['status']) ||
        revision is! int || revision < 0 || id <= 0) throw WorkGroupSwitchError(403);
    final uri = _uri.replace(path: '${_uri.path}/switch');
    bool confirmed(Map<String, dynamic>? state) => state != null &&
        state['supports_work_group_switch'] == true &&
        ['selected', 'automatic'].contains(state['status']) &&
        state['group'] is Map && state['group']['id'] == id && state['group']['name'] is String &&
        state['work_group_revision'] is int && state['work_group_revision'] > revision;
    const timeout = Duration(seconds: 15);
    int code = 0;
    try {
      final reply = await _request('POST', uri, jsonEncode({
        'group_id': id, 'expected_revision': revision,
        if (attachDevice) 'attach_device_if_needed': true,
      })).timeout(timeout);
      code = reply.code;
      if (code == 200) {
        final data = jsonDecode(reply.body);
        if (data is Map<String, dynamic> && confirmed(data)) return data;
      }
    } catch (_) { _check(); }
    if ([401, 403, 404, 405, 429, 501].contains(code)) throw WorkGroupSwitchError(code);
    // Transport loss can happen after commit. Reconcile only the exact GUID.
    // A definitive conflict/rejection is surfaced with the new snapshot.
    Map<String, dynamic>? fresh;
    try { fresh = await read().timeout(timeout); } catch (_) { _check(); }
    if (code != 409 && code != 422 && confirmed(fresh)) return fresh!;
    throw WorkGroupSwitchError(code, fresh);
  }

  static List<Map<String, dynamic>> choices(Map<String, dynamic> state) {
    final groups = state['groups'];
    if (groups is! List) return [];
    return groups.whereType<Map<String, dynamic>>().where((g) =>
        g['id'] is int && g['id'] > 0 && g['name'] is String).toList();
  }
}
