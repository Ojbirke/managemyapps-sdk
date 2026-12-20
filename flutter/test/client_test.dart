import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:managemyapps/src/client.dart';

const key = 'mma_pub_abcdefghijklmnopqrstuvwxyz012345';

class Rig {
  Rig([String start = '2026-05-01T10:00:00Z']) : t = DateTime.parse(start);
  DateTime t;
  bool up = true;
  final batches = <List<Map<String, dynamic>>>[];
  List<Map<String, dynamic>> get all => batches.expand((b) => b).toList();

  Client client({File? store, String k = key}) => Client(
        key: k,
        platform: 'android',
        endpoint: 'https://mma.test/',
        appVersion: '2.1 (40)',
        sdk: 'flutter/test',
        storeFile: store,
        now: () => t,
        transport: (url, k, body) async {
          expect(url.toString(), 'https://mma.test/v1/events');
          if (!up) return false;
          batches.add(((jsonDecode(body) as Map)['events'] as List).cast<Map<String, dynamic>>());
          return true;
        },
      );
}

void main() {
  test('cleaning', () {
    expect(clean('Failed for ola@example.no order 1234567890'), 'Failed for [email] order [number]');
    expect(eventName('Sign Up!'), 'sign_up');
    expect(eventName('42 things'), 'things');
    expect(eventName('!!!'), isNull);
  });

  test('session, screens and events in the wire format', () async {
    final r = Rig();
    final c = r.client()..start();
    c.screen('Home');
    c.screen('Home');
    c.track('Match Started', props: {'league': 'Eliteserien', 'email': 'a@b.no'});
    await c.flush();
    expect(r.batches, hasLength(1));
    final ev = r.batches.first;
    expect(ev.map((e) => e['type']), ['session', 'pageview', 'custom']);
    expect(ev[1]['screen'], 'Home');
    expect(ev[2]['name'], 'match_started');
    expect(ev[2]['screen'], 'Home');
    expect(ev[2]['props'], {'league': 'Eliteserien', 'email': '[email]'});
    expect(ev[0]['ts'], '2026-05-01T10:00:00.000Z');
    expect(ev.every((e) => e['platform'] == 'android' && e['app_version'] == '2.1 (40)'), isTrue);
    expect(ev.map((e) => e['device']).toSet(), hasLength(1));
    expect(ev[0]['device'], matches(RegExp(r'^[A-Za-z0-9]{22}$')));
    expect(c.pending, isEmpty);
  });

  test('new session only after 30 minutes away', () async {
    final r = Rig();
    final c = r.client()..start();
    await c.background();
    r.t = r.t.add(const Duration(minutes: 10));
    c.foreground();
    r.t = r.t.add(const Duration(minutes: 31));
    c.foreground();
    await c.flush();
    expect(r.all.where((e) => e['type'] == 'session'), hasLength(2));
  });

  test('device id rotates when the UTC day changes', () async {
    final r = Rig('2026-05-01T23:50:00Z');
    final c = r.client()..start();
    r.t = r.t.add(const Duration(minutes: 20));
    c.track('tick');
    await c.flush();
    expect(r.all[0]['device'], isNot(r.all[1]['device']));
  });

  test('keeps events on failure, backs off and retries', () async {
    final r = Rig();
    final c = r.client()..start();
    r.up = false;
    await c.flush();
    expect(c.pending, hasLength(1));
    r.up = true;
    await c.flush();
    expect(r.batches, isEmpty);
    r.t = r.t.add(const Duration(seconds: 6));
    await c.flush();
    expect(r.batches, hasLength(1));
  });

  test('batches of 100 and a capped queue', () async {
    final r = Rig();
    final c = r.client()..start();
    for (var i = 0; i < Client.maxQueue + 50; i++) {
      c.track('e');
    }
    expect(c.pending, hasLength(Client.maxQueue));
    await c.flush();
    expect(r.batches.map((b) => b.length), [100, 100, 100, 100, 100]);
  });

  test('persists across restarts and honours opt-out', () {
    final dir = Directory.systemTemp.createTempSync('mma');
    final store = File('${dir.path}/queue.json');
    final first = (Rig()..up = false).client(store: store)..start();
    first.track('offline_event');
    final second = Rig().client(store: store)..start();
    expect(second.pending.any((e) => e['name'] == 'offline_event'), isTrue);
    second.setEnabled(false);
    second.track('ignored');
    expect(second.pending, isEmpty);
    final third = Rig().client(store: store)..start();
    third.track('still_off');
    expect(third.pending, isEmpty);
    dir.deleteSync(recursive: true);
  });

  test('errors are cleaned and secret keys are refused', () async {
    final r = Rig();
    final c = r.client()..start();
    c.error(StateError('Cannot load user 98765432101 for ola@x.no'), stack: StackTrace.current, fatal: true);
    await c.flush();
    final err = r.all.firstWhere((e) => e['type'] == 'error');
    expect(err['name'], 'crash');
    expect(err['props']['message'], 'Bad state: Cannot load user [number] for [email]');
    expect(err['props']['fatal'], true);

    final bad = Rig().client(k: 'mma_sk_secret')..start();
    bad.track('x');
    expect(bad.pending, isEmpty);
  });
}
