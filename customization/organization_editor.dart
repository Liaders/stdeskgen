import 'dart:async';
import 'package:flutter/material.dart';
import '../common.dart';
import 'rdgen_organization_api.dart';
import 'rdgen_organization_choices.dart';
import 'rdgen_session_work_groups.dart' show WorkGroupSwitchError;

enum RdgenOrganizationDecision { saved, skip, cancel }

String rdgenOrganizationError(Object error) {
  if (error is WorkGroupSwitchError) return translate('Could not confirm the session organization. Check the current organization before retrying.');
  if (error is RdgenOrganizationApiError) {
    if (error.status == 401 || error.status == 403) return translate('Organization operation is not permitted');
    if (error.status == 429) return translate('Please wait before retrying this organization operation');
    if (error.status == 409 || error.status == 422) return translate('Available organizations changed. Please choose again.');
  }
  return translate('Could not save the organization. Please try again.');
}

Future<Map<String, dynamic>?> rdgenCreateOrganization(
    OverlayDialogManager manager, RdgenOrganizationApi api, {bool Function()? active}) async {
  final options = await api.creationOptions();
  if (active != null && !active()) return null;
  final fields = options['fields'] as Map;
  final groups = (options['user_groups'] as List).cast<Map<String, dynamic>>();
  final pending = api.pendingCreate?.data;
  final name = TextEditingController(text: pending?['name'] as String? ?? '');
  final inn = TextEditingController(text: pending?['inn'] as String? ?? '');
  Timer? debounce;
  var generation = 0;
  var looking = false;
  var denied = false;
  var editedName = pending != null;
  List<Map<String, dynamic>> suggestions = [];
  Map<String, dynamic>? existing;
  String? lookupMessage;
  final note = TextEditingController(text: pending?['note'] as String? ?? '');
  final selected = Set<int>.from((pending?['user_group_ids'] ?? options['default_user_group_ids']) as List);
  var busy = false;
  var closed = false;
  String? error;
  try {
    return await manager.show<Map<String, dynamic>>((setState, close, context) {
      void cancel() { closed = true; close(); }
      void changeInn(String input) {
        debounce?.cancel();
        final ticket = ++generation;
        final value = input.trim();
        setState(() {
          if (!editedName) name.clear();
          existing = null; suggestions = []; lookupMessage = null; error = null;
          looking = rdgenValidInn(value);
        });
        if (!looking) return;
        debounce = Timer(const Duration(milliseconds: 350), () async {
          bool current() => !closed && context.mounted && generation == ticket;
          try {
            final result = await api.lookupInn(value);
            if (!current()) return;
            final rows = (result['suggestions'] as List).cast<Map<String, dynamic>>();
            setState(() {
              existing = result['existing'] as Map<String, dynamic>?;
              suggestions = rows;
              if (existing == null && rows.length == 1 && !editedName) name.text = rows.single['name'] as String;
              if (existing == null && rows.isEmpty) lookupMessage = 'No match. Enter the organization name manually.';
            });
          } catch (failure) {
            if (current()) setState(() {
              denied = failure is RdgenOrganizationApiError && [401,403].contains(failure.status);
              lookupMessage = denied ? 'Organization operation is not permitted' : 'Lookup unavailable. Enter the organization name manually.';
            });
          } finally { if (current()) setState(() { looking = false; }); }
        });
      }
      final valid = rdgenValidInn(inn.text.trim()) && name.text.trim().isNotEmpty &&
          !looking && !denied && existing == null;
      Future<void> submit({bool assign = false}) async {
        if (busy || !valid) return;
        setState(() { busy = true; error = null; });
        try {
          final ids = selected.toList()..sort();
          final created = await api.create({'inn': inn.text.trim(), 'name': name.text.trim(),
            'note': note.text.trim().isEmpty ? null : note.text.trim(), 'user_group_ids': ids});
          if (!closed && context.mounted) { closed = true; close({...created, '_rdgen_assign': assign}); }
        } catch (failure) {
          if (failure is RdgenOrganizationApiError && [401,403,422].contains(failure.status)) api.pendingCreate = null;
          if (!closed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
        } finally {
          if (!closed && context.mounted) setState(() { busy = false; });
        }
      }
      final locked = busy || api.pendingCreate != null;
      return CustomAlertDialog(title: Text(translate('Create organization…')),
        content: _RdgenDialogLifetime(controllers: [inn, name, note], child: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: inn, enabled: !locked, autofocus: true, keyboardType: TextInputType.number,
            maxLength: 12, onChanged: changeInn, decoration: InputDecoration(labelText: translate('INN *'),
              helperMaxLines: 2,
              helperText: looking ? translate('Looking up organization…')
                  : !rdgenValidInn(inn.text.trim()) ? translate('Enter the INN to look up the name automatically') : null,
              errorText: inn.text.length >= 10 && !rdgenValidInn(inn.text.trim()) ? translate('Invalid INN') : null)),
          const SizedBox(height: 16),
          const SizedBox(height: 16),
          if (looking) const LinearProgressIndicator(),
          if (lookupMessage != null) Text(translate(lookupMessage!)),
          if (existing != null) TextButton(onPressed: () { closed = true; close({...existing!, '_rdgen_existing': true}); },
            child: Text("${translate('Select existing organization')}: ${existing!['name']}")),
          if (existing == null && suggestions.length > 1)
            ...suggestions.map((row) => ListTile(title: Text(row['name'] as String),
              subtitle: Text([row['kpp'], row['address']].whereType<String>().join(' · ')),
              onTap: locked ? null : () => setState(() { name.text = row['name'] as String; editedName = false; }))),
          TextField(controller: name, enabled: !locked, maxLength: fields['name']['max_length'] as int,
            decoration: InputDecoration(labelText: translate('Organization *')),
            onChanged: (_) => setState(() { editedName = name.text.isNotEmpty; })),
          TextField(controller: note, enabled: !locked, maxLength: fields['note']['max_length'] as int,
            decoration: InputDecoration(labelText: translate('Note'))),
          Text(translate('Members of the selected user groups get access to the organization’s primary devices')),
          ...groups.map((g) => CheckboxListTile(title: Text(g['name'] as String),
            value: selected.contains(g['id']), onChanged: locked ? null : (value) => setState(() {
              if (value == true) selected.add(g['id'] as int); else selected.remove(g['id']);
            }))),
          if (api.pendingCreate != null && !busy)
            Text(translate('Retry the pending creation to recover its result without duplicates')),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ])))),
        actions: [TextButton(onPressed: busy ? null : cancel, child: Text(translate('Cancel'))),
          OutlinedButton(onPressed: busy || !valid ? null : () => submit(),
            child: Text(translate(api.pendingCreate == null ? 'Create' : 'Retry'))),
          ElevatedButton(onPressed: busy || !valid || api.permissions['can_attach'] != true ? null : () => submit(assign: true),
            child: Text(translate('Create and assign')))],
        onCancel: busy ? null : cancel);
    });
  } finally { closed = true; debounce?.cancel(); }
}

Future<RdgenOrganizationDecision> rdgenEditOrganization({
  required OverlayDialogManager manager, required RdgenOrganizationApi api,
  required List<Map<String, dynamic>> boundChoices,
  required Future<void> Function(int groupId, bool needsAttachment) save,
  Future<List<Map<String, dynamic>>> Function()? loadBound,
  bool Function()? assignmentConfirmed,
  Future<void> Function()? loadAlias,
  bool preflight = false,
  int? origin, int? Function()? currentGroup, bool closing = false, bool additional = false,
  bool reconnecting = false, bool switching = false, bool Function()? allowSwitch,
}) async {
  final byId = {for (final group in [...api.cachedChoices(), ...boundChoices]) group['id'] as int: group};
  var bound = List<Map<String, dynamic>>.of(boundChoices);
  int? selected = boundChoices.any((g) => g['id'] == origin) ? origin : null;
  var busy = true;
  var mutating = false;
  var catalogLoading = true;
  var aliasLoading = loadAlias != null;
  var bindingsLoaded = false;
  var confirming = false;
  var authorizationFailed = false;
  var started = false;
  var disposed = false;
  String? error;
  final alias = TextEditingController(text: api.alias ?? '');

  try {
    final result = await manager.show<RdgenOrganizationDecision>((setState, close, context) {
      void finish(RdgenOrganizationDecision decision) { disposed = true; close(decision); }
      void updateChoices(List<Map<String, dynamic>> available) {
        byId.clear();
        for (final group in [...available, ...bound]) { byId[group['id'] as int] = group; }
        if (!byId.containsKey(selected)) selected = null;
        if (selected == null && bound.any((g) => g['id'] == origin)) selected = origin;
      }
      Future<void> refreshAlias() async {
        try { await loadAlias?.call(); } catch (_) { /* Alias failure does not block session selection. */ }
        if (disposed || !context.mounted) return;
        setState(() {
          aliasLoading = false;
          alias.text = api.alias ?? '';
        });
      }
      Future<void> load() async {
        setState(() { busy = true; catalogLoading = true; error = null; bindingsLoaded = false; });
        try {
          if (loadBound != null) bound = await loadBound();
          if (disposed || !context.mounted) return;
          bindingsLoaded = true;
          if (assignmentConfirmed?.call() == true) {
            finish(RdgenOrganizationDecision.saved);
            return;
          }
          if (preflight && bound.length == 1) {
            await save(bound.single['id'] as int, false);
            if (!disposed && context.mounted) finish(RdgenOrganizationDecision.saved);
            return;
          }
          setState(() { updateChoices(byId.values.toList()); busy = false; authorizationFailed = false; });
          final available = await api.search();
          if (disposed || !context.mounted) return;
          if (api.version2) bound = List<Map<String, dynamic>>.of(api.bindings);
          if (preflight && bound.isEmpty && api.permissions['can_attach'] != true) {
            finish(RdgenOrganizationDecision.skip);
            return;
          }
          setState(() { updateChoices(available); error = null; authorizationFailed = false; });
        } catch (failure) {
          if (disposed || !context.mounted) return;
          final denied = failure is RdgenOrganizationApiError && [401,403].contains(failure.status);
          if (preflight && !denied && (!bindingsLoaded ||
              failure is RdgenOrganizationApiError && !api.version2 && [404,405,501].contains(failure.status))) {
            finish(RdgenOrganizationDecision.skip);
            return;
          }
          if (denied) authorizationFailed = true;
          if (!(failure is RdgenOrganizationApiError && !api.version2 && [404,405,501].contains(failure.status))) {
            setState(() { error = rdgenOrganizationError(failure); });
          }
        } finally {
          if (!disposed && context.mounted) setState(() { busy = false; catalogLoading = false; });
        }
      }
      if (!started) {
        started = true;
        Future.microtask(load);
        if (loadAlias != null) Future.microtask(refreshAlias);
      }
      Future<void> submit() async {
        if (busy || !bindingsLoaded || mutating || confirming || selected == null) return;
        final selectedId = selected!;
        final selectedName = byId[selectedId]?['name'] as String? ?? '$selectedId';
        confirming = true;
        final needsAttachment = !bound.any((g) => g['id'] == selectedId);
        final changing = selectedId != currentGroup?.call();
        final willReconnect = reconnecting && changing;
        final willSwitch = switching && changing;
        final confirmed = (!needsAttachment && !willReconnect && !willSwitch) ||
            await rdgenConfirmOrganization(manager, selectedName, reconnecting: willReconnect,
                switching: willSwitch, attaching: needsAttachment);
        confirming = false;
        if (!confirmed || disposed || !context.mounted) return;
        setState(() { busy = true; mutating = true; error = null; });
        try {
          if (!aliasLoading && api.canSetAlias && api.alias != alias.text.trim()) await api.saveAlias(alias.text);
          await save(selectedId, needsAttachment);
          if (!disposed && context.mounted) finish(RdgenOrganizationDecision.saved);
        } catch (failure) {
          if (!disposed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
          if (failure is RdgenOrganizationApiError && [409,422].contains(failure.status)) await load();
        } finally { if (!disposed && context.mounted) setState(() { busy = false; mutating = false; }); }
      }
      Future<void> saveAlias() async {
        if (busy || mutating || aliasLoading || !api.canSetAlias) return;
        setState(() { busy = true; mutating = true; error = null; });
        try {
          await api.saveAlias(alias.text);
          if (!disposed && context.mounted) showToast(translate('Saved'));
        } catch (failure) {
          if (!disposed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
        } finally {
          if (!disposed && context.mounted) setState(() { busy = false; mutating = false; });
        }
      }
      Future<void> saveBinding() async {
        if (busy || catalogLoading || mutating || confirming || selected == null ||
            !api.version2 || api.permissions['can_attach'] != true) return;
        final id = selected!;
        if (bound.any((g) => g['id'] == id)) return;
        confirming = true;
        final confirmed = await rdgenConfirmOrganization(manager,
          byId[id]?['name'] as String? ?? '$id', attaching: true);
        confirming = false;
        if (!confirmed || disposed || !context.mounted) return;
        setState(() { busy = true; mutating = true; error = null; });
        try {
          if (!aliasLoading && api.canSetAlias && api.alias != alias.text.trim()) await api.saveAlias(alias.text);
          await api.attach(id);
          if (!disposed && context.mounted) setState(() {
            bound = List<Map<String, dynamic>>.of(api.bindings);
            updateChoices(byId.values.toList());
          });
        } catch (failure) {
          if (!disposed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
        } finally {
          if (!disposed && context.mounted) setState(() { busy = false; mutating = false; });
        }
      }
      Future<void> createOrganization() async {
        if (busy || mutating || catalogLoading || !api.canCreateWithInn) return;
        setState(() { mutating = true; error = null; });
        var assign = false;
        try {
          final group = await rdgenCreateOrganization(manager, api, active: () => !disposed && context.mounted);
          if (group == null || disposed || !context.mounted) return;
          final id = group['id'] as int;
          assign = group['_rdgen_assign'] == true;
          setState(() {
            byId[id] = group;
            if (assign || group['_rdgen_existing'] == true) selected = id;
          });
        } catch (failure) {
          if (!disposed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
        } finally { if (!disposed && context.mounted) setState(() { mutating = false; }); }
        if (assign && !disposed && context.mounted) await saveBinding();
      }
      final groups = byId.values.toList()..sort((a,b) => (a['name'] as String).compareTo(b['name'] as String));
      return CustomAlertDialog(title: Text(translate('Choose organization')),
        content: _RdgenDialogLifetime(controllers: [alias], child: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (closing) Text(translate('You are ending a session with a device without an organization. Select one to attribute this entire session to it.')),
          if (!aliasLoading && api.canSetAlias) TextField(controller: alias, enabled: !busy && !mutating, maxLength: api.aliasMaxLength,
            decoration: InputDecoration(labelText: translate('Device alias (optional)'),
              suffixIcon: IconButton(onPressed: busy || mutating ? null : saveAlias, tooltip: translate('Save device alias'), icon: const Icon(Icons.check)), helperText: translate('For easier navigation. The computer name stays unchanged.'), helperMaxLines: 2)),
          RdgenOrganizationChoices(key: const ValueKey('rdgen-organization-choices'), groups: groups, boundGroups: bound, selected: selected, origin: origin, busy: mutating,
            showCreate: false, onChanged: (value) => setState(() { selected = value; })),
          if (api.canCreateWithInn && !authorizationFailed) Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4), child: TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: MyTheme.accent),
            onPressed: busy || catalogLoading || mutating ? null : createOrganization,
            icon: const Icon(Icons.add), label: Text(translate('Create organization…')))),
          if (busy || catalogLoading || aliasLoading) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (error != null) TextButton(onPressed: busy ? null : load, child: Text(translate('Retry'))),
        ])))),
        actions: [
          if (!additional) TextButton(onPressed: busy || !bindingsLoaded || mutating ? null : () => finish(RdgenOrganizationDecision.skip),
            child: Text(translate(closing ? 'End without organization' : 'Do not select'))),
          TextButton(onPressed: mutating ? null : () => finish(RdgenOrganizationDecision.cancel),
            child: Text(translate(closing ? 'Return to session' : 'Cancel'))),
          ElevatedButton(onPressed: busy || catalogLoading || !bindingsLoaded || mutating || confirming || selected == null ||
              authorizationFailed || !api.version2 || api.permissions['can_attach'] != true ||
              bound.any((g) => g['id'] == selected) ? null : saveBinding,
            child: Text(translate('Attach to device'))),
          ElevatedButton(onPressed: busy || !bindingsLoaded || mutating || confirming || selected == null || authorizationFailed ||
              (switching && (allowSwitch?.call() != true || selected == currentGroup?.call())) ||
              (!bound.any((g) => g['id'] == selected) && (catalogLoading || error != null || !api.version2 || api.permissions['can_attach'] != true)) ? null : submit,
            child: Text(translate(closing ? 'Save and end session' : switching ? 'Select for session' : reconnecting ? 'Reconnect' : 'Connect'))),
        ], onCancel: mutating ? null : () => finish(RdgenOrganizationDecision.cancel));
    });
    return result ?? RdgenOrganizationDecision.cancel;
  } finally { disposed = true; }
}

Future<bool> rdgenConfirmOrganization(OverlayDialogManager manager, String name, {bool reconnecting = false, bool switching = false, bool attaching = false}) async =>
  await manager.show<bool>((setState, close, context) => CustomAlertDialog(
    title: Text(translate(switching ? 'Switch organization' : reconnecting ? 'Reconnect to this device for another organization?' : 'Assign this organization to the device?')),
    content: Text('${translate('Selected organization')}: $name\n\n${translate(switching
      ? (attaching ? 'The organization will be assigned to the device. Further session time will count towards it.' : 'Further session time will count towards this organization. The connection stays open.')
      : reconnecting && attaching ? 'The organization will be assigned to the device. The current session will end and a new session will begin.' : reconnecting ? 'The current session will end. A new session will be attributed to this organization.' : 'The current session will be attributed to this organization.')}'),
    actions: [TextButton(onPressed: () => close(false), child: Text(translate('Cancel'))),
      ElevatedButton(onPressed: () => close(true), child: Text(translate(switching ? 'Switch organization' : reconnecting ? 'Reconnect' : 'Assign organization')))],
    onCancel: () => close(false))) ?? false;

Future<void> rdgenEditDeviceAlias(OverlayDialogManager manager, RdgenOrganizationApi api) async {
  if (!api.canSetAlias) return;
  final alias = TextEditingController(text: api.alias ?? '');
  var busy = false;
  var closed = false;
  String? error;
  try {
    await manager.show<void>((setState, close, context) {
      void cancel() { closed = true; close(); }
      Future<void> submit() async {
        if (busy) return;
        setState(() { busy = true; error = null; });
        try {
          await api.saveAlias(alias.text);
          if (!closed && context.mounted) { closed = true; close(); }
        } catch (failure) {
          if (!closed && context.mounted) setState(() { error = rdgenOrganizationError(failure); });
        } finally { if (!closed && context.mounted) setState(() { busy = false; }); }
      }
      return CustomAlertDialog(title: Text(translate('Edit device alias')),
        content: _RdgenDialogLifetime(controllers: [alias], child: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: alias, enabled: !busy, autofocus: true, maxLength: api.aliasMaxLength,
            onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: translate('Alias'),
              helperText: translate('For easier navigation. The computer name stays unchanged.'), helperMaxLines: 2)),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]))), actions: [TextButton(onPressed: busy ? null : cancel, child: Text(translate('Cancel'))),
          ElevatedButton(onPressed: busy ? null : submit, child: Text(translate('Save')))],
        onCancel: busy ? null : cancel);
    });
  } finally { closed = true; }
}

// Overlay completion precedes the closing animation; inputs own their controllers until unmount.
class _RdgenDialogLifetime extends StatefulWidget {
  final List<TextEditingController> controllers;
  final Widget child;
  const _RdgenDialogLifetime({required this.controllers, required this.child});
  @override
  State<_RdgenDialogLifetime> createState() => _RdgenDialogLifetimeState();
}
class _RdgenDialogLifetimeState extends State<_RdgenDialogLifetime> {
  @override
  Widget build(BuildContext context) => widget.child;
  @override
  void dispose() { for (final controller in widget.controllers) { controller.dispose(); } super.dispose(); }
}
