import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

// Clipboard operations are synchronous while OpenClipboard holds the OS lock.
// A user copy increments the sequence even when they copy the same text.
class RdgenPasswordClipboard {
  static bool get supported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  static Timer? _timer;
  static Future<bool> copy(String password) async {
    if (!supported) return false;
    if (password.contains('\u0000') || utf8.decode(utf8.encode(password)) != password) {
      return false;
    }
    if (!Platform.isWindows) {
      try {
        return await const MethodChannel('statusdesk/secret-clipboard')
                .invokeMethod<bool>('copy', password) ==
            true;
      } catch (_) {
        return false;
      }
    }
    final api = _WindowsClipboard();
    final sequence = api.write(password);
    if (sequence == null) return false;
    if (sizeOf<IntPtr>() != 8) return true;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 30), () {
      void clear() {
        final result = api.clearIfOwned(sequence);
        if (!result) {
          _timer = Timer(const Duration(milliseconds: 250), clear);
        }
      }

      clear();
    });
    return true;
  }
}

class _WindowsClipboard {
  final user = DynamicLibrary.open('user32.dll');
  final kernel = DynamicLibrary.open('kernel32.dll');
  late final open =
      user.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'OpenClipboard');
  late final close =
      user.lookupFunction<Int32 Function(), int Function()>('CloseClipboard');
  late final empty =
      user.lookupFunction<Int32 Function(), int Function()>('EmptyClipboard');
  late final sequence = user.lookupFunction<Uint32 Function(), int Function()>(
      'GetClipboardSequenceNumber');
  late final foreground = user
      .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');
  late final register = user.lookupFunction<Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)>('RegisterClipboardFormatW');
  late final set = user.lookupFunction<IntPtr Function(Uint32, IntPtr),
      int Function(int, int)>('SetClipboardData');
  late final get =
      user.lookupFunction<IntPtr Function(Uint32), int Function(int)>(
          'GetClipboardData');
  late final nextFormat =
      user.lookupFunction<Uint32 Function(Uint32), int Function(int)>(
          'EnumClipboardFormats');
  late final size = kernel
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GlobalSize');
  late final alloc = kernel.lookupFunction<IntPtr Function(Uint32, IntPtr),
      int Function(int, int)>('GlobalAlloc');
  late final lock = kernel.lookupFunction<Pointer<Void> Function(IntPtr),
      Pointer<Void> Function(int)>('GlobalLock');
  late final unlock =
      kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'GlobalUnlock');
  late final free = kernel
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GlobalFree');
  int format(String name) {
    final ptr = name.toNativeUtf16();
    try {
      return register(ptr);
    } finally {
      calloc.free(ptr);
    }
  }

  int memory(List<int> bytes) {
    final handle = alloc(0x0042, bytes.length); // MOVEABLE | ZEROINIT
    if (handle == 0) throw StateError('clipboard');
    final ptr = lock(handle);
    if (ptr == nullptr) {
      free(handle);
      throw StateError('clipboard');
    }
    ptr.cast<Uint8>().asTypedList(bytes.length).setAll(0, bytes);
    unlock(handle);
    return handle;
  }

  int? write(String password) {
    final handles = <int, int>{};
    final previous = <int, int>{};
    try {
      final units = [...password.codeUnits, 0];
      final text = <int>[];
      for (final unit in units) {
        text.add(unit & 255);
        text.add(unit >> 8);
      }
      handles[13] = memory(text); // CF_UNICODETEXT
      for (final entry in {
        'CanIncludeInClipboardHistory': [0, 0, 0, 0],
        'CanUploadToCloudClipboard': [0, 0, 0, 0],
        'ExcludeClipboardContentFromMonitorProcessing': [1, 0, 0, 0],
        'StatusDesk.SecretClipboard.v1': [1],
      }.entries) {
        final id = format(entry.key);
        if (id == 0) throw StateError('clipboard');
        handles[id] = memory(entry.value);
      }
      final owner = foreground();
      if (owner == 0 || open(owner) == 0) return null;
      try {
        // Back up transferable formats before modifying the user's clipboard.
        // Non-memory formats cannot be restored by this writer, so fail here.
        for (var id = nextFormat(0); id != 0; id = nextFormat(id)) {
          final source = get(id);
          final length = size(source);
          if (length <= 0 || length > 64 * 1024 * 1024) return null;
          final ptr = lock(source);
          if (ptr == nullptr) return null;
          try {
            previous[id] = memory(ptr.cast<Uint8>().asTypedList(length));
          } finally {
            unlock(source);
          }
        }
        if (empty() == 0) return null;
        // Set exclusion flags first, then expose text.
        for (final id in [...handles.keys.where((id) => id != 13), 13]) {
          if (set(id, handles[id]!) == 0) {
            empty();
            for (final old in previous.keys.toList()) {
              if (set(old, previous[old]!) != 0) previous.remove(old);
            }
            return null;
          }
          handles.remove(id);
        }
        return sequence();
      } finally {
        close();
      }
    } catch (_) {
      return null;
    } finally {
      for (final handle in [...handles.values, ...previous.values]) {
        free(handle);
      }
    }
  }

  bool clearIfOwned(int owned) {
    if (open(0) == 0) return false;
    try {
      if (sequence() != owned) return true;
      return empty() != 0;
    } finally {
      close();
    }
  }
}
