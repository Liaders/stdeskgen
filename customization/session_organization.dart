import 'package:flutter/material.dart';
import '../common.dart';
import 'rdgen_session_work_groups.dart';
import 'rdgen_session_work_groups_ui.dart';
import 'rdgen_organization_api.dart';
import 'rdgen_organization_store.dart';
import 'rdgen_organization_editor.dart';

class RdgenSessionOrganization extends ChangeNotifier {
  WorkGroupSession? session;
  Map<String, dynamic>? snapshot;
  bool supported = false;
  bool loading = true;
  void markUnavailable() { loading = false; supported = false; notifyListeners(); }
  bool dialogOpen = false;
  int menuDepth = 0;
  String? error;
  RdgenOrganizationApi? api;
  bool get interacting => dialogOpen || menuDepth > 0;
  bool get assigned => ['selected', 'automatic'].contains(snapshot?['status']);
  bool get supportsSwitch => snapshot?['supports_work_group_switch'] == true;
  bool get canSwitch => supportsSwitch && snapshot?['permissions']?['can_switch_work_group'] == true &&
      snapshot?['work_group_revision'] is int && snapshot!['work_group_revision'] >= 0;
  Future<void> refreshMenu() async {
    if (!supportsSwitch) return;
    try { await refresh(); } catch (_) { /* A write still requires a server revision check. */ }
  }
  String? get name => assigned ? snapshot?['group']?['name'] as String? : null;
  int get additionalCount => api?.bindings.where((g) => g['id'] != snapshot?['group']?['id']).length ?? 0;
  bool get needsReminder => supported && !assigned && snapshot?['api_version'] == 2 &&
      snapshot?['device_has_organization'] == false;

  Future<void> loadAlias() async {
    try { await api?.readAlias(); } catch (_) {}
    notifyListeners();
  }
  bool get canAssignAlias => api?.canSetAlias == true;
  Future<void> assignAlias(OverlayDialogManager manager) async {
    if (dialogOpen || !canAssignAlias) return;
    dialogOpen = true; notifyListeners();
    try { await loadAlias(); await rdgenEditDeviceAlias(manager, api!); }
    finally { dialogOpen = false; notifyListeners(); }
  }

  Future<void> attach(WorkGroupSession captured, OverlayDialogManager manager,
      bool Function() current, {bool preflightDone = false}) async {
    session = captured;
    api = rdgenStoredOrganizationApi(captured.audit.replace(
      path: captured.audit.path.substring(0, captured.audit.path.length - '/api/audit/conn/active'.length),
      query: '', fragment: ''), captured.peerId, captured.requestAuthorized);
    snapshot = null;
    supported = false;
    loading = true;
    error = null;
    notifyListeners();
    try {
      if (!await captured.resolve()) return;
      final fresh = await captured.read();
      if (!identical(session, captured) || !current()) return;
      snapshot = fresh;
      supported = fresh != null && fresh['status'] != null;
      notifyListeners();
      if (!supported) return;
      _syncCapabilities();
      await loadAlias();
      if (!identical(session, captured) || !current()) return;
      if (assigned) {
        if (captured.preferredGroupId != null && fresh?['group']?['id'] != captured.preferredGroupId) {
          error = translate(supportsSwitch ? 'The server recorded a different organization.' :
              'The server recorded a different organization. Confirmed session assignments cannot be changed.');
          showToast(error!);
        }
        return;
      }
      final options = WorkGroupSession.choices(fresh!);
      final selected = captured.preferredChoice(options);
      if (selected != null && fresh['status'] == 'required') {
        await captured.select(selected);
        await refresh();
        if (!assigned && current()) await choose(manager, current);
      } else if (!preflightDone && current() && fresh['status'] == 'required') {
        await choose(manager, current);
      } else if (preflightDone && captured.preferredGroupId != null && current() && !assigned) {
        error = translate('Available organizations changed. Please choose again.');
        notifyListeners();
        await choose(manager, current);
      }
    } catch (_) {
      if (identical(session, captured)) {
        error = translate('Could not load the session organization');
        notifyListeners();
      }
    } finally {
      if (identical(session, captured)) { loading = false; notifyListeners(); }
    }
  }

  Future<void> refresh() async {
    final captured = session;
    if (captured == null) return;
    final fresh = await captured.read();
    if (!identical(captured, session)) return;
    _acceptSnapshot(fresh);
  }

  void _acceptSnapshot(Map<String, dynamic>? fresh) {
    final oldRevision = snapshot?['work_group_revision'];
    final revision = fresh?['work_group_revision'];
    if (revision is int && oldRevision is int && revision < oldRevision) return;
    snapshot = fresh;
    supported = fresh != null && fresh['status'] != null;
    _syncCapabilities();
    error = null;
    notifyListeners();
  }

  Future<void> _switch(WorkGroupSession captured, Map<String, dynamic> before, int id,
      bool attachDevice, bool Function() current) async {
    bool active() => identical(session, captured) && current() && captured.authorized();
    if (!active()) throw StateError('Session ended');
    final Map<String, dynamic> fresh;
    try {
      fresh = await captured.switchTo(before, id, attachDevice: attachDevice);
    } on WorkGroupSwitchError catch (failure) {
      if (active() && failure.snapshot != null) _acceptSnapshot(failure.snapshot);
      if ([401,403,409,422,429].contains(failure.code)) throw RdgenOrganizationApiError(failure.code);
      rethrow;
    }
    if (!active()) return;
    _acceptSnapshot(fresh);
    if (attachDevice) {
      try { await api?.onDeviceChanged?.call(); } catch (_) { /* Already committed. */ }
    }
  }

  void _syncCapabilities() {
    if (api == null || snapshot?['api_version'] != 2) return;
    api!.version2 = true;
    api!.permissions = Map<String, dynamic>.from(snapshot?['permissions'] ?? {});
    api!.bindings = WorkGroupSession.choices({'groups': snapshot?['bindings'] ?? []});
  }

  Future<void> _save(int id, bool needsAttachment, {bool additional = false}) async {
    final captured = session;
    if (captured == null || api == null) throw StateError('Session unavailable');
    if (additional) {
      await api!.attach(id);
    } else {
      if (assigned && snapshot?['group']?['id'] != id) throw RdgenOrganizationApiError(409);
      final attach = needsAttachment;
      if (attach && (snapshot?['api_version'] != 2 ||
          snapshot?['permissions']?['can_attach_and_assign'] != true)) {
        throw RdgenOrganizationApiError(403);
      }
      final result = await captured.select(id, attachDevice: attach);
      if (result == null || !['selected', 'automatic'].contains(result['status'])) {
        await refresh();
        throw RdgenOrganizationApiError(422);
      }
    }
    await refresh();
    if (!additional && !assigned) throw StateError('Assignment not confirmed');
    if (!additional && snapshot?['group']?['id'] != id) throw RdgenOrganizationApiError(409);
    if (!additional && needsAttachment) await api!.onDeviceChanged?.call();
  }

  Future<bool> beforeClose(OverlayDialogManager manager) async {
    if (!needsReminder || api == null || session == null) return false;
    if (dialogOpen) return true;
    dialogOpen = true;
    notifyListeners();
    try {
      final decision = await rdgenEditOrganization(manager: manager, api: api!, loadAlias: api!.readAlias,
        boundChoices: api!.bindings, closing: true,
        loadBound: () async { await refresh(); return api!.bindings; },
        assignmentConfirmed: () => assigned,
        save: (id, attach) => _save(id, attach));
      return decision == RdgenOrganizationDecision.cancel;
    } finally { dialogOpen = false; notifyListeners(); }
  }

  Future<void> switchOrganization(OverlayDialogManager manager, bool Function() current,
      int id, Future<void> Function(int)? restart) async {
    if (!supported || dialogOpen || api == null || !current() || snapshot?['group']?['id'] == id) return;
    final captured = session;
    final before = snapshot;
    if (captured == null || before == null) return;
    final live = assigned && supportsSwitch;
    final reconnect = assigned && !live;
    if (live && !canSwitch || reconnect && restart == null) return;
    dialogOpen = true; notifyListeners();
    try {
      final group = api!.bindings.where((g) => g['id'] == id).toList();
      if (group.isEmpty || !await rdgenConfirmOrganization(manager, group.single['name'] as String,
          reconnecting: reconnect, switching: live)) return;
      if (!current() || !identical(session, captured) || !captured.authorized()) return;
      if (live) { await _switch(captured, before, id, false, current); }
      else if (reconnect) { await restart!(id); } else { await _save(id, false); }
    } catch (failure) { if (current()) { error = rdgenOrganizationError(failure); showToast(error!); } }
    finally { dialogOpen = false; notifyListeners(); }
  }

  Future<void> choose(OverlayDialogManager manager, bool Function() current,
      {Future<void> Function(int)? restart}) async {
    final captured = session;
    if (captured == null || !supported || dialogOpen || !current()) return;
    dialogOpen = true;
    notifyListeners();
    try {
      if (api?.version2 == true) {
        final wasAssigned = assigned;
        final live = wasAssigned && supportsSwitch;
        var before = snapshot!;
        int? reopen;
        final decision = await rdgenEditOrganization(manager: manager, api: api!, loadAlias: api!.readAlias,
          boundChoices: api!.bindings.isEmpty ? WorkGroupSession.choices(snapshot!) : api!.bindings,
          loadBound: () async {
            await refresh();
            if (!identical(session, captured) || !current() || snapshot == null ||
                (wasAssigned && (assigned != wasAssigned || supportsSwitch != live))) {
              throw StateError('Session changed');
            }
            before = snapshot!;
            return api!.bindings.isEmpty ? WorkGroupSession.choices(before) : api!.bindings;
          },
          assignmentConfirmed: wasAssigned ? null : () => assigned,
          additional: wasAssigned, reconnecting: wasAssigned && !live, switching: live,
          allowSwitch: () => canSwitch, currentGroup: () => before['group']?['id'] as int?,
          origin: captured.preferredGroupId, save: (id, attach) async {
            if (!current() || !identical(session, captured) || !captured.authorized()) throw StateError('Session ended');
            if (wasAssigned) {
              if (before['group']?['id'] == id) return;
              if (live) return _switch(captured, before, id, attach, current);
              if (restart == null) throw StateError('Close other display windows before reconnecting');
              if (attach) await api!.attach(id);
              reopen = id;
            } else { await _save(id, attach); }
          });
        if (live) return; // switchTo already supplied the authoritative snapshot.
        if (decision == RdgenOrganizationDecision.saved && reopen != null && current() &&
            identical(session, captured) && captured.authorized()) await restart!(reopen!);
      } else {
        await rdgenChooseWorkGroup(captured, manager, current,
            allowSkip: true, showUnassigned: true, onSaved: refresh, onDisconnect: () {});
      }
      if (current()) await refresh();
    } catch (failure) {
      error = rdgenOrganizationError(failure);
      if (current()) showToast(error!);
    } finally {
      dialogOpen = false;
      notifyListeners();
    }
  }
}
