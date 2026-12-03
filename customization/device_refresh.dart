import 'package:flutter/foundation.dart' show debugPrint;
import '../common.dart';
import 'platform_model.dart';
import '../utils/multi_window_manager.dart';

Future<void> Function(String)? rdgenRefreshVisibleDevice;

Future<void> rdgenNotifyDeviceChanged(Uri base, String peer) async {
  try {
    if (isAndroid) {
      if ((await bind.mainGetApiServer()).replaceFirst(RegExp(r'/$'), '') ==
          base.toString().replaceFirst(RegExp(r'/$'), '')) {
        await rdgenRefreshVisibleDevice?.call(peer);
      }
      return;
    }
    if (!isDesktop) return;
    // The main window owns the lists; remote windows have separate Dart engines.
    await rustDeskWinManager.call(WindowType.Main, 'rdgen-device-changed', {
      'id': peer, 'server': base.toString(),
      'account': bind.mainGetLocalOption(key: 'user_info'),
    });
  } catch (_) {
    debugPrint('Device list notification unavailable; use Refresh to reload');
  }
}
