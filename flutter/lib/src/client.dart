import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Sends one batch. Completes with true when the server accepted it.
typedef Transport = Future<bool> Function(Uri url, String key, String body);

final _email = RegExp(r'[^\s@]+@[^\s@]+');
final _longNumber = RegExp(r'\d{8,}');

/// Removes email addresses and long digit runs, then caps the length.
String clean(String value, {int max = 200}) {
  final s = value.replaceAll(_email, '[email]').replaceAll(_longNumber, '[number]');
  return s.length > max ? s.substring(0, max) : s;
}

/// "Sign Up!" -> "sign_up"; null when nothing usable is left.
String? eventName(String name) {
  var n = name.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
  n = n.replaceFirst(RegExp(r'^[^a-z]+'), '').replaceFirst(RegExp(r'_+$'), '');
  if (n.length > 50) n = n.substring(0, 50);
  return n.isEmpty ? null : n;
}

Map<String, Object>? cleanProps(Map<String, Object?>? props) {
  if (props == null) return null;
  final out = <String, Object>{};
  for (final e in props.entries.take(10)) {
    final key = e.key.length > 40 ? e.key.substring(0, 40) : e.key;
    final v = e.value;
    if (v is String) {
      out[key] = clean(v);
    } else if (v is bool) {
      out[key] = v;
    } else if (v is num && v.isFinite) {
      out[key] = v;
    }
  }
  return out.isEmpty ? null : out;
}

/// Platform-neutral client: queue, sessions, daily device id, cleaning and sending.
/// `ManageMyApps` wires it to Flutter; tests use it directly. See sdks/PROTOCOL.md.
class Client {
  static const sessionTimeout = Duration(minutes: 30);
  static const maxQueue = 500;
  static const maxBatch = 100;
  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  Client({
    required this.key,
    required this.platform,
    String endpoint = 'https://managemyapps.app',
    this.appVersion,
    this.sdk = 'flutter/0.1.0',
    this.storeFile,
    Transport? transport,
    DateTime Function()? now,
    Random? random,
  })  : endpoint = endpoint.replaceFirst(RegExp(r'/+$'), ''),
        _transport = transport ?? httpTransport,
        _now = now ?? DateTime.now,
        _random = random ?? Random.secure();

  final String key;
  final String platform;
  final String endpoint;
  final String? appVersion;
  final String sdk;
  final File? storeFile;
  final Transport _transport;
  final DateTime Function() _now;
  final Random _random;

  final List<Map<String, Object?>> _queue = [];
  String? _deviceDay;
  String? _deviceId;
  bool _enabled = true;
  DateTime? _lastActivity;
  String? _currentScreen;
  bool _sending = false;
  int _failures = 0;
  DateTime? _backoffUntil;
  bool _started = false;

  bool get enabled => _enabled;
  List<Map<String, Object?>> get pending => List.unmodifiable(_queue);

  String _iso(DateTime t) => t.toUtc().toIso8601String().replaceFirstMapped(
        RegExp(r'\.(\d{3})\d*Z$'),
        (m) => '.${m[1]}Z',
      );

  /// Loads the saved queue and starts a session. Refuses keys that are not publishable.
  void start() {
    if (_started) return;
    _started = true;
    if (!key.startsWith('mma_pub_')) {
      _enabled = false;
      stderr.writeln('[ManageMyApps] Use a publishable key (mma_pub_…). Events are not sent.');
      return;
    }
    _load();
    foreground();
  }

  void _load() {
    final f = storeFile;
    if (f == null || !f.existsSync()) return;
    try {
      final p = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final saved = (p['queue'] as List? ?? []).cast<Map<String, dynamic>>().map((e) => Map<String, Object?>.from(e));
      final merged = [...saved, ..._queue];
      _queue
        ..clear()
        ..addAll(merged.length > maxQueue ? merged.sublist(merged.length - maxQueue) : merged);
      _deviceDay = p['deviceDay'] as String?;
      _deviceId = p['deviceId'] as String?;
      _enabled = p['enabled'] as bool? ?? true;
    } catch (_) {
      // A broken file must never break the app.
    }
  }

  void _persist() {
    final f = storeFile;
    if (f == null) return;
    try {
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode({
        'queue': _queue,
        'deviceDay': _deviceDay,
        'deviceId': _deviceId,
        'enabled': _enabled,
      }));
      tmp.renameSync(f.path);
    } catch (_) {}
  }

  void setEnabled(bool on) {
    _enabled = on;
    if (!on) _queue.clear();
    _persist();
  }

  /// Daily device id: random, replaced every UTC day, never derived from the device.
  String _device(DateTime t) {
    final day = _iso(t).substring(0, 10);
    if (_deviceDay != day || _deviceId == null) {
      _deviceId = List.generate(22, (_) => _alphabet[_random.nextInt(62)]).join();
      _deviceDay = day;
    }
    return _deviceId!;
  }

  void _push(String type, {String? name, String? screen, Map<String, Object>? props}) {
    if (!_enabled) return;
    final t = _now();
    _queue.add({
      'type': type,
      if (name != null) 'name': name,
      'ts': _iso(t),
      'platform': platform,
      if (screen != null) 'screen': screen,
      'device': _device(t),
      if (appVersion != null) 'app_version': appVersion!.length > 40 ? appVersion!.substring(0, 40) : appVersion,
      if (props != null) 'props': props,
    });
    if (_queue.length > maxQueue) _queue.removeRange(0, _queue.length - maxQueue);
    _lastActivity = t;
    _persist();
  }

  /// The app came to the foreground: a new session after 30 minutes away.
  void foreground() {
    final t = _now();
    final last = _lastActivity;
    if (last == null || t.difference(last) > sessionTimeout) {
      _push('session', name: 'start', props: {'sdk': sdk});
    }
    _lastActivity = t;
  }

  /// The app went to the background: send what is queued.
  Future<void> background() {
    _lastActivity = _now();
    return flush();
  }

  void screen(String name, {Map<String, Object?>? props}) {
    final s = clean(name.trim(), max: 100);
    if (s.isEmpty || s == _currentScreen) return;
    _currentScreen = s;
    _push('pageview', screen: s, props: cleanProps(props));
  }

  void track(String name, {Map<String, Object?>? props}) {
    final n = eventName(name);
    if (n == null) return;
    _push('custom', name: n, screen: _currentScreen, props: cleanProps(props));
  }

  void error(Object error, {StackTrace? stack, bool fatal = false}) {
    final frame = stack?.toString().split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    _push('error',
        name: fatal ? 'crash' : 'exception',
        screen: _currentScreen,
        props: cleanProps({
          'message': error.toString(),
          'kind': error.runtimeType.toString(),
          'fatal': fatal,
          if (frame != null && frame.isNotEmpty) 'frame': frame,
        }));
    if (fatal) flush();
  }

  /// Sends queued events in batches of up to 100, with backoff after a failure.
  Future<void> flush() async {
    if (_sending || _queue.isEmpty || !_enabled) return;
    final until = _backoffUntil;
    if (until != null && _now().isBefore(until)) return;
    _sending = true;
    try {
      while (_queue.isNotEmpty) {
        final batch = _queue.take(maxBatch).toList();
        bool ok;
        try {
          ok = await _transport(Uri.parse('$endpoint/v1/events'), key, jsonEncode({'events': batch}));
        } catch (_) {
          ok = false;
        }
        if (!ok) {
          _failures++;
          final delay = min(300, 5 * pow(2, _failures - 1).toInt());
          _backoffUntil = _now().add(Duration(seconds: delay));
          break;
        }
        _failures = 0;
        _backoffUntil = null;
        _queue.removeRange(0, min(batch.length, _queue.length));
      }
    } finally {
      _sending = false;
      _persist();
    }
  }
}

/// Default transport: dart:io HttpClient.
Future<bool> httpTransport(Uri url, String key, String body) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.postUrl(url);
    req.headers.set('authorization', 'Bearer $key');
    req.headers.contentType = ContentType.json;
    req.headers.set('user-agent', 'managemyapps-flutter/0.1.0');
    req.write(body);
    final res = await req.close().timeout(const Duration(seconds: 20));
    await res.drain<void>();
    return res.statusCode < 500 && res.statusCode != 429;
  } finally {
    client.close();
  }
}
