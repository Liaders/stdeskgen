import 'dart:convert';
import 'dart:ffi' show Abi;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../common.dart';
import '../../utils/http_service.dart' as http;

const _version = RDGEN_DISPLAY_VERSION;
final _site = Uri.https('desk.status16.ru');

Future<void> rdgenOpenPanel() async {
  if (_site.scheme == 'https' && _site.userInfo.isEmpty &&
      await launchUrl(_site.resolve('/login'), mode: LaunchMode.externalApplication)) return;
  showToast(translate('Failed'));
}

bool _newer(String available) {
  List<int> parts(String version) {
    if (!RegExp(r'^\d+\.\d+\.\d+(\.\d+)?$').hasMatch(version)) {
      throw const FormatException('Invalid version');
    }
    return [...version.split('.').map(int.parse), 0].take(4).toList();
  }
  final next = parts(available), installed = parts(_version);
  for (var i = 0; i < installed.length; i++) {
    if (next[i] != installed[i]) return next[i] > installed[i];
  }
  return false;
}

final rdgenAndroidApk = ValueNotifier<String>('');
typedef _Release = ({String message, String version, Uri? apk});
Future<_Release>? _pending;
DateTime? _lastAttempt;

Future<_Release> _lookup() async {
    if (_site.scheme != 'https' || _site.userInfo.isNotEmpty) throw const FormatException();
    final catalog = _site.resolve('/client/downloads.json');
    final response = await http.get(catalog).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) throw const FormatException();
    final data = jsonDecode(response.body);
    if (data['schema'] != 1 || data['items'] is! Map) throw const FormatException();
    final key = {Abi.androidArm64:'android-arm64', Abi.androidArm:'android-armv7',
      Abi.androidX64:'android-x64'}[Abi.current()];
    final item = data['items'][key];
    if (item == null) return (message: 'No published update for this architecture', version: '', apk: null);
    final version = item['version'] as String;
    if (!_newer(version)) return (message: 'Current version is up to date', version: version, apk: null);
    final apk = catalog.resolve(item['url'] as String);
    if (apk.origin != catalog.origin || apk.userInfo.isNotEmpty || !apk.path.startsWith('/client/') ||
        !apk.path.toLowerCase().endsWith('.apk') || apk.hasFragment) throw const FormatException();
    return (message: '', version: version, apk: apk);
}

Future<_Release> _check() => _pending ??= _lookup().then((release) {
  rdgenAndroidApk.value = release.apk?.toString() ?? '';
  return release;
}).whenComplete(() { _pending = null; });

Future<void> rdgenRefreshUpdateBanner() async {
  final now = DateTime.now();
  if (_lastAttempt != null && now.difference(_lastAttempt!) < const Duration(minutes: 30)) return;
  _lastAttempt = now;
  try { await _check(); } catch (_) { /* A background check is silent. */ }
}

Future<void> rdgenCheckAndroidUpdate(BuildContext context) async {
  try {
    final release = await _check();
    if (!context.mounted) return;
    final apk = release.apk;
    if (apk == null) { showToast(translate(release.message)); return; }
    final version = release.version;
    final download = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(translate('Download new version')), content: Text('StatusDesk $version'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(translate('Cancel'))),
        TextButton(onPressed: () => Navigator.pop(context, true), child: Text(translate('Download'))),
      ]));
    if (download == true && !await launchUrl(apk, mode: LaunchMode.externalApplication)) {
      showToast(translate('Failed'));
    }
  } catch (_) { showToast(translate('Update check failed')); }
}
