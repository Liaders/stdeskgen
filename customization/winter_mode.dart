import 'package:flutter/material.dart';
import 'dart:async';
import 'package:get/get.dart';
import '../common.dart' show MyTheme, isDesktop, isInHomePage;
import 'platform_model.dart' show bind;
import 'rdgen_winter_scene.dart';

const rdgenWinterModeKey = 'rdgen-winter-mode-v1';
const _seasonKey = 'rdgen-winter-season-v3';
bool _seasonEnabled(DateTime now) => now.month == 12 || now.month == 1 ||
    (now.month == 2 && now.day < DateTime(now.year, 3, 0).day);
String _season(DateTime now) => _seasonEnabled(now)
    ? '${now.month == 12 ? now.year : now.year - 1}-winter'
    : '${now.year}-summer';
bool _initialWinterMode() {
  if (!isDesktop) return false;
  final saved = bind.mainGetLocalOption(key: _seasonKey);
  if (saved.isEmpty) return true;
  final now = DateTime.now();
  if (saved != _season(now)) return _seasonEnabled(now);
  return bind.mainGetLocalOption(key: rdgenWinterModeKey) == 'Y';
}
final rdgenWinterMode = _initialWinterMode().obs;
Future<void> _syncWinterSeason() async {
  final now = DateTime.now();
  final season = _season(now);
  final saved = bind.mainGetLocalOption(key: _seasonKey);
  if (saved == season) return;
  await _saveWinterMode(saved.isEmpty || _seasonEnabled(now), season);
}

Future<void> setRdgenWinterMode(bool enabled) => _saveWinterMode(enabled, _season(DateTime.now()));

Future<void> _saveWinterMode(bool enabled, String season) async {
  await bind.mainSetLocalOption(
      key: rdgenWinterModeKey, value: enabled ? 'Y' : 'N');
  rdgenWinterMode.value = enabled;
  await bind.mainSetLocalOption(key: _seasonKey, value: season);
}

class RdgenWinterPane extends StatefulWidget {
  final WidgetBuilder builder;
  const RdgenWinterPane({super.key, required this.builder});

  @override
  State<RdgenWinterPane> createState() => _RdgenWinterPaneState();
}

class _RdgenWinterPaneState extends State<RdgenWinterPane> with WidgetsBindingObserver {
  Timer? timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncWinterSeason();
    timer = Timer.periodic(const Duration(minutes: 1), (_) => _syncWinterSeason());
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncWinterSeason();
  }
  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        if (!rdgenWinterMode.value) return widget.builder(context);
        return TickerMode(
            enabled: isInHomePage(),
            child: Theme(
                data: MyTheme.darkTheme.copyWith(
                    scaffoldBackgroundColor: rdgenWinterBackground,
                    colorScheme: MyTheme.darkTheme.colorScheme
                        .copyWith(background: rdgenWinterBackground)),
                child: Builder(builder: widget.builder)));
      });
}

Widget rdgenWinterPanel({
  required GlobalKey contentKey,
  required ScrollController scrollController,
  required Widget child,
}) =>
    rdgenWinterMode.value
        ? RdgenWinterScene(
            contentKey: contentKey,
            scrollController: scrollController,
            child: child)
        : child;

Widget rdgenWinterObserve(Widget child) =>
    rdgenWinterMode.value ? SizeChangedLayoutNotifier(child: child) : child;

Widget rdgenWinterScroll(Widget child) =>
    rdgenWinterMode.value ? Expanded(child: child) : child;

class RdgenWinterLogo extends StatelessWidget {
  const RdgenWinterLogo({super.key});

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300, maxHeight: 60),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            // Share the ordinary logo's canvas. The winter artwork adds
            // transparent headroom above it and uses the same bottom edge.
            child: SizedBox(width: 1187, height: 564,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned(left: 0, right: 0, bottom: 0, height: 584,
                  child: Image.asset('assets/rdgen-winter-logo.png',
                      cacheWidth: 600, fit: BoxFit.fill)),
                Positioned(left: 0, right: 0, bottom: 0, height: 684,
                  child: Image.asset('assets/rdgen-winter-hat.png',
                      cacheWidth: 600, fit: BoxFit.fill)),
              ])),
          )));
}
