// Stand-ins for the Android intent source, Flutter's first frame and the native
// connection boundary. The constructor test inserts the actual link handlers.
import 'dart:async';

const isAndroid = true, isIOS = false, isWeb = false, isLinux = false, isMobile = true;
const kOptionAllowDeepLinkServerSettings = 'allow-settings';
const kOptionAllowDeepLinkPassword = 'allow-password';
dynamic get bind => throw StateError('Unexpected native call');
dynamic get rustDeskWinManager => throw StateError('Unexpected desktop window');
String webInitialLink = '';
void debugPrint(Object? message) {}
void debugPrintStack({String? label}) {}
String translate(String value) => value;
void showToast(String value) {}
void importConfig(Object? context, Object? source, String value) {}
void windowOnTop(Object? window) {}
class Get { static final Object? context = Object(); }
class WidgetsBinding {
  static final instance = WidgetsBinding();
  final frame = Completer<void>();
  Future<void> get endOfFrame => frame.future;
}
final intents = StreamController<Uri?>();
Stream<Uri?> get uriLinkStream => intents.stream;
Future<String?> getInitialLink() async =>
    'statusdesk://123456789?password=ignored&request-approval=true';
final calls = <(String, String, String?, bool)>[];
void connect(Object context, String peer, {String loginMethod = '', String? password,
    bool forceRelay = false, bool isTerminal = false, bool isFileTransfer = false,
    bool isViewCamera = false}) {
  calls.add((peer, loginMethod, password, forceRelay));
}

// GENERATED_LINK_HANDLERS

Future<void> main() async {
  final cold = initUniLinks();
  await Future<void>.delayed(Duration.zero);
  if (calls.isNotEmpty) throw StateError('Cold link ran before the first frame');
  WidgetsBinding.instance.frame.complete();
  await cold;
  final warm = listenUniLinks()!;
  intents.add(Uri.parse('statusdesk://connect/987654321?request-approval=true&relay=true'));
  await intents.close();
  await warm.cancel();
  if (calls.length != 2 || calls[0] != ('123456789', 'request-approval', null, false) ||
      calls[1] != ('987654321', 'request-approval', null, true)) {
    throw StateError('Unexpected Android launches: $calls');
  }
}
