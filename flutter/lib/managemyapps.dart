/// ManageMyApps for Flutter: active users, screens, custom events and crashes.
///
/// ```dart
/// void main() {
///   WidgetsFlutterBinding.ensureInitialized();
///   ManageMyApps.start('mma_pub_…', appVersion: '1.4.0');
///   runApp(MaterialApp(navigatorObservers: [ManageMyApps.observer], home: const Home()));
/// }
/// ManageMyApps.track('signup', props: {'plan': 'pro'});
/// ```
library managemyapps;

import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'src/client.dart';

export 'src/client.dart' show Client, Transport, clean;

class ManageMyApps {
  ManageMyApps._();

  static const version = '0.1.0';
  static Client? _client;
  static Timer? _timer;

  /// Reports a screen view for each named route. Add it to `navigatorObservers`.
  static final NavigatorObserver observer = _ScreenObserver();

  /// Starts the SDK. Call once, after `WidgetsFlutterBinding.ensureInitialized()`.
  static Future<void> start(
    String key, {
    String endpoint = 'https://managemyapps.app',
    String? appVersion,
    bool captureErrors = true,
  }) async {
    if (_client != null) return;
    File? store;
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/managemyapps');
      dir.createSync(recursive: true);
      store = File('${dir.path}/queue.json');
    } catch (_) {
      // No storage: the queue lives in memory.
    }
    final c = Client(
      key: key,
      platform: Platform.isIOS ? 'ios' : 'android',
      endpoint: endpoint,
      appVersion: appVersion,
      sdk: 'flutter/$version',
      storeFile: store,
    );
    _client = c;
    c.start();
    WidgetsBinding.instance.addObserver(_Lifecycle(c));
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => c.flush());
    if (captureErrors) {
      final previousFlutter = FlutterError.onError;
      FlutterError.onError = (details) {
        c.error(details.exception, stack: details.stack, fatal: !details.silent);
        previousFlutter?.call(details);
      };
      final previousPlatform = PlatformDispatcher.instance.onError;
      PlatformDispatcher.instance.onError = (error, stack) {
        c.error(error, stack: stack, fatal: true);
        return previousPlatform?.call(error, stack) ?? false;
      };
    }
  }

  /// A screen view. With `observer`, named routes are reported for you.
  static void screen(String name, {Map<String, Object?>? props}) => _client?.screen(name, props: props);

  /// A custom event, e.g. `track('purchase', props: {'amount': 99})`. Names become snake_case.
  static void track(String name, {Map<String, Object?>? props}) => _client?.track(name, props: props);

  /// A handled error.
  static void error(Object error, [StackTrace? stack]) => _client?.error(error, stack: stack);

  /// Turns collection on or off, e.g. from a privacy setting in your app.
  static void setEnabled(bool on) => _client?.setEnabled(on);

  static Future<void> flush() => _client?.flush() ?? Future.value();

  @visibleForTesting
  static void reset() {
    _timer?.cancel();
    _client = null;
  }
}

class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.c);
  final Client c;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      c.foreground();
    } else if (state == AppLifecycleState.paused) {
      c.background();
    }
  }
}

class _ScreenObserver extends NavigatorObserver {
  void _report(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name != null && name.isNotEmpty) ManageMyApps.screen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _report(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(previousRoute);
}
