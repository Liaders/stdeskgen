import 'dart:async';

// Each remote window has its own Flutter engine. Removing a tab is synchronous,
// but its page is disposed on the next frame and native sessionClose is async.
final rdgenRemoteSessions = RdgenRemoteSessions();

class _Page {
  final String session;
  final released = Completer<bool>();
  _Page(this.session);
}

class RdgenRemoteSessions {
  final _pages = <String, _Page>{};
  Completer<void>? _hiding;
  bool replacing = false;
  static const _limit = Duration(seconds: 8);

  void opened(String peer, String session) {
    _pages[peer] = _Page(session);
  }

  String? sessionFor(String peer) => _pages[peer]?.session;

  void released(String peer, String session, {required bool success}) {
    final page = _pages[peer];
    if (page == null || page.session != session || page.released.isCompleted) return;
    if (success) _pages.remove(peer);
    page.released.complete(success);
  }

  void startHiding() {
    _hiding ??= Completer<void>();
  }

  Future<void> beforeHide() async {
    startHiding();
    // Keep frames running until Flutter has removed the last RemotePage.
    final pending = _pages.values.map((p) => p.released.future).toList();
    if (pending.isNotEmpty) {
      await Future.wait(pending).timeout(_limit, onTimeout: () => <bool>[]);
    }
  }

  void hidden() {
    _hiding?.complete();
    _hiding = null;
  }

  Future<String> prepare(String peer, {
    required bool Function() hasTab,
    required bool Function(String) cancelled,
    required void Function() remove,
    required void Function() focus,
    required void Function(String) log,
  }) async {
    final page = _pages[peer];
    var retry = false;
    if (hasTab()) {
      // Check and remove without yielding: remote acceptance always wins if
      // it was processed before this click, including during preflight.
      if (page == null || !cancelled(page.session)) {
        log('focus_existing');
        focus();
        return 'active';
      }
      retry = true;
      log('retry_cancelled');
      replacing = true;
      try {
        remove();
      } finally {
        replacing = false;
      }
    }
    try {
      if (page != null) {
        log('waiting_close');
        if (!await page.released.future.timeout(_limit)) return 'busy';
      }
      // On last-tab close, the main window must also have received the
      // hide event before it can safely choose a window for the next launch.
      if (_hiding != null) await _hiding!.future.timeout(_limit);
    } on TimeoutException {
      return 'busy';
    }
    if (hasTab() || _pages.containsKey(peer)) return 'busy';
    return retry ? 'retry' : 'absent';
  }
}
