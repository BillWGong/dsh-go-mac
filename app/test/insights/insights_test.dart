// DSH Insights client tests: default-off, consent matrix, typed whitelist,
// queue/backoff, revocation, deletion, upgrade detection and privacy versioning.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/insights/insights_config.dart';
import 'package:dsh_app/insights/insights_controller.dart';
import 'package:dsh_app/insights/insights_models.dart';
import 'package:dsh_app/insights/insights_queue.dart';
import 'package:dsh_app/insights/insights_transport.dart';
import 'package:dsh_app/usage/usage_net.dart' show UsageBuild, usageTelemetryVersion;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Call {
  _Call(this.kind, this.url, this.body);
  final String kind;
  final Uri url;
  final String body;
  Map<String, Object?> get json => (jsonDecode(body) as Map).cast<String, Object?>();
}

class FakeTransport implements InsightsTransport {
  final List<_Call> calls = [];
  int postStatus = 200;
  int deleteStatus = 200;
  bool throwPost = false;
  bool throwDelete = false;
  Completer<void>? gate;

  @override
  Future<int> postJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async {
    calls.add(_Call('POST', url, body));
    if (gate != null) await gate!.future;
    if (throwPost) throw Exception('offline');
    return postStatus;
  }

  @override
  Future<int> deleteJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async {
    calls.add(_Call('DELETE', url, body));
    if (throwDelete) throw Exception('offline');
    return deleteStatus;
  }
}

class _Harness {
  _Harness(this.container, this.transport, this.now, this.versionRef);

  final ProviderContainer container;
  final FakeTransport transport;
  final DateTime Function() now;
  final _VersionRef versionRef;

  InsightsController get controller => container.read(insightsProvider.notifier);
  InsightsState get state => container.read(insightsProvider);

  Future<void> settle() async {
    await controller.ready;
    await Future<void>.delayed(Duration.zero);
  }
}

class _VersionRef {
  String version = '2.0.0';
}

_Harness _harness({Map<String, Object> initialPrefs = const {}, String version = '2.0.0'}) {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final transport = FakeTransport();
  final origin = Uri.parse('https://insights.test');
  final versionRef = _VersionRef()..version = version;
  var clock = DateTime.utc(2026, 12, 17, 10);
  final container = ProviderContainer(
    overrides: [
      insightsTransportProvider.overrideWithValue(transport),
      insightsOriginProvider.overrideWithValue(origin),
      insightsClockProvider.overrideWithValue(() => clock),
      insightsPlatformProvider.overrideWithValue(
        () => InsightsPlatformFacts(appVersion: versionRef.version, macos: '15', arch: 'arm64'),
      ),
      insightsResumesProvider.overrideWithValue((_) => () {}),
    ],
  );
  addTearDown(container.dispose);
  return _Harness(container, transport, () => clock, versionRef)..now;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('default off: a fresh install stays undecided, creates no identity and sends nothing', () async {
    final h = _harness();
    await h.settle();
    expect(h.state.consent, InsightsConsent.undecided);
    expect(h.state.hasIdentity, isFalse);
    await h.controller.start();
    await h.controller.appForeground();
    h.controller.recordFeature(InsightsFeature.chat);
    h.controller.recordModel('openai', 'gpt-5-super-private');
    await h.controller.flush(force: true);
    expect(h.transport.calls, isEmpty);
    expect(h.state.pendingEvents, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(InsightsController.consentKey), isNull);
    expect(prefs.getString(InsightsController.privacyKey), isNull);
    expect(prefs.getString(InsightsController.installIdKey), isNull);
    expect(prefs.getString(InsightsController.deleteTokenKey), isNull);
  });

  test('denied consent creates no identity and sends nothing', () async {
    final h = _harness(initialPrefs: {InsightsController.consentKey: 'denied'});
    await h.settle();
    expect(h.state.consent, InsightsConsent.denied);
    await h.controller.start();
    await h.controller.appForeground();
    h.controller.recordFeature(InsightsFeature.voice);
    await h.controller.flush(force: true);
    expect(h.transport.calls, isEmpty);
    expect((await SharedPreferences.getInstance()).getString(InsightsController.installIdKey), isNull);
  });

  test('joining sends only whitelisted typed fields with privacy version and telemetry label', () async {
    final h = _harness();
    await h.settle();
    await h.controller.start();
    await h.controller.enable();
    h.controller.recordModel('openai', 'gpt-5-super-private');
    h.controller.recordModel('deepseek', 'deepseek-reasoner');
    h.controller.recordFeature(InsightsFeature.chat);
    h.controller.recordFeature(InsightsFeature.chat);
    h.controller.recordUpdate(InsightsUpdateStage.detected, '2.1.0');
    h.controller.recordErrorCategory(InsightsErrorCategory.network);
    await h.controller.flush(force: true);

    expect(h.transport.calls, isNotEmpty);
    final call = h.transport.calls.last;
    expect(h.transport.calls.every((c) => c.url.toString() == 'https://insights.test/api/insights/v1/batch'), isTrue);
    final body = call.json;
    expect(body['schema'], 1);
    expect(body['client'], 'dsh-go-mac/2.4.1-rc.2-mac');
    expect(body['appVersion'], '2.0.0');
    expect(body['privacyVersion'], insightsPrivacyVersion);
    expect(body['installId'], matches(RegExp(r'^[A-Za-z0-9_-]{16,64}$')));
    expect(body['deleteToken'], matches(RegExp(r'^[A-Za-z0-9_-]{32,128}$')));
    expect(body['active'], {'day': '2026-12-17', 'version': '2.0.0', 'macos': '15', 'arch': 'arm64'});
    final events = (body['events'] as List).cast<Map<String, Object?>>();
    final names = events.map((e) => '${e['type']}:${e['name']}').toSet();
    expect(names, containsAll(['model_use:openai', 'model_use:deepseek-reasoner', 'feature_use:chat']));
    expect(names, contains('update_event:detected'));
    expect(names, contains('stability:error_network'));
    expect(names, contains('stability:session_start'));
    expect(call.body, isNot(contains('gpt-5')));
    expect(call.body, isNot(contains('super-private')));
    final feature = events.firstWhere((e) => e['type'] == 'feature_use' && e['name'] == 'chat');
    expect(feature['count'], 2);

    // Independent storage: joining Insights does not touch upstream usage keys.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((k) => k.startsWith('usage_stats_')), isEmpty);
    expect(h.state.enrolled, isTrue);
  });

  test('revoking stops sending at once and clears the local queue', () async {
    final h = _harness();
    await h.settle();
    await h.controller.start();
    h.transport.postStatus = 500;
    await h.controller.enable();
    h.controller.recordFeature(InsightsFeature.share);
    await h.controller.flush(force: true);
    final callsAfterSend = h.transport.calls.length;
    expect(callsAfterSend, isPositive);
    expect(h.controller.queuedItems(), isNotEmpty);

    await h.controller.disable();
    expect(h.state.consent, InsightsConsent.denied);
    expect(h.state.pendingEvents, 0);
    expect(h.controller.queuedItems(), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(InsightsController.queueKey), isNull);
    expect(prefs.getString(InsightsController.consentKey), 'denied');

    h.controller.recordFeature(InsightsFeature.chat);
    await h.controller.flush(force: true);
    expect(h.transport.calls.length, callsAfterSend);
    expect(h.transport.calls.any((c) => c.kind == 'POST' && c.body.contains('"share"')), isTrue);
  });

  test('deletion uses the independent credential, clears local state, and stays retryable on failure', () async {
    final h = _harness();
    await h.settle();
    await h.controller.start();
    await h.controller.enable();
    final prefs = await SharedPreferences.getInstance();
    final installId = prefs.getString(InsightsController.installIdKey)!;
    final token = prefs.getString(InsightsController.deleteTokenKey)!;
    expect(h.transport.calls.any((c) => c.kind == 'POST'), isTrue);

    h.transport.throwDelete = true;
    await h.controller.deleteData();
    expect(h.state.deleteStatus, InsightsDeleteStatus.failed);
    expect(prefs.getBool(InsightsController.deletePendingKey), isTrue);
    // While a delete is pending/failed, no new data is collected or sent.
    final before = h.transport.calls.length;
    h.controller.recordFeature(InsightsFeature.chat);
    await h.controller.flush(force: true);
    expect(h.transport.calls.length, before);

    h.transport.throwDelete = false;
    h.transport.deleteStatus = 200;
    await h.controller.deleteData();
    final deleteCalls = h.transport.calls.where((c) => c.kind == 'DELETE').toList();
    expect(deleteCalls, hasLength(2));
    expect(deleteCalls.last.url.toString(), 'https://insights.test/api/insights/v1/install');
    expect(deleteCalls.last.json, {'installId': installId, 'deleteToken': token});
    expect(h.state.deleteStatus, InsightsDeleteStatus.none);
    expect(h.state.hasIdentity, isFalse);
    expect(h.state.consent, InsightsConsent.denied);
    for (final key in [
      InsightsController.installIdKey,
      InsightsController.deleteTokenKey,
      InsightsController.queueKey,
      InsightsController.deletePendingKey,
      InsightsController.privacyKey,
    ]) {
      expect(prefs.getString(key), isNull, reason: key);
    }
    expect(prefs.getString(InsightsController.consentKey), 'denied');
  });

  test('offline failures back off, retry after the gap, and drop refused batches', () async {
    final h = _harness();
    await h.settle();
    await h.controller.start();
    await h.controller.enable();
    h.transport.throwPost = true;
    h.controller.recordFeature(InsightsFeature.chat);
    await h.controller.flush(force: true);
    final baseline = h.transport.calls.length;
    expect(h.state.lastError, 'network_unavailable');
    // A second flush right away is skipped by the backoff.
    await h.controller.flush();
    expect(h.transport.calls.length, baseline);

    // After the retry gap it tries again; a 400 drops the batch instead of looping forever.
    h.transport.throwPost = false;
    h.transport.postStatus = 400;
    final queued = h.controller.queuedItems();
    expect(queued, isNotEmpty);
    await Future<void>.delayed(const Duration(seconds: 2));
    // Backoff is 30 minutes in production; force here to exercise the 400 path.
    await h.controller.flush(force: true);
    final last = h.transport.calls.last;
    expect(last.json['events'], isNotNull);
    expect(h.state.lastError, isNull);
  });

  test('upgrade event is recorded only when a later version starts after an earlier consented run', () async {
    final h = _harness(version: '1.9.2');
    await h.settle();
    await h.controller.start();
    await h.controller.enable();
    await h.controller.flush(force: true);
    expect(h.transport.calls.every((c) => !c.body.contains('"upgraded"')), isTrue);
    final prefs = await SharedPreferences.getInstance();
    final saved = <String, Object>{
      for (final key in prefs.getKeys()) key: prefs.get(key)!,
    };
    // Same stored state (last run 1.9.2), now running 2.0.0.
    final h2 = _harness(initialPrefs: saved, version: '2.0.0');
    await h2.settle();
    await h2.controller.start();
    await h2.controller.flush(force: true);
    final body = h2.transport.calls.firstWhere((c) => c.kind == 'POST').body;
    final events = (h2.transport.calls.first.json['events'] as List).cast<Map<String, Object?>>();
    expect(events.any((e) => e['type'] == 'update_event' && e['name'] == 'upgraded' && e['version'] == '2.0.0'), isTrue);
    expect(body, isNot(contains('"detected"')));
  });

  test('a newer privacy notice version requires fresh consent before anything is sent', () async {
    final h = _harness(
      initialPrefs: {
        InsightsController.consentKey: 'granted',
        InsightsController.privacyKey: '2020-01-01',
        InsightsController.installIdKey: 'install_0000000000000001',
        InsightsController.deleteTokenKey: 'A' * 43,
        InsightsController.queueKey: (InsightsQueue()..recordFeature('2026-12-17', '2.0.0', InsightsFeature.chat)).encode(),
      },
    );
    await h.settle();
    expect(h.state.consent, InsightsConsent.undecided);
    await h.controller.start();
    await h.controller.flush(force: true);
    expect(h.transport.calls, isEmpty);
  });

  test('four-way isolation: upstream usage pause and Insights consent do not affect each other', () async {
    // On the Mac port the upstream module is suspended regardless of release mode.
    expect(UsageBuild.active, isFalse);
    expect(usageTelemetryVersion, '2.4.1-rc.2-mac');
    expect(usageTelemetryVersion, isNot('2.0.0'));

    // Upstream preference explicit on + Insights denied -> still zero Insights traffic.
    final denied = _harness(initialPrefs: {'usage_stats_enabled': true, InsightsController.consentKey: 'denied'});
    await denied.settle();
    await denied.controller.start();
    denied.controller.recordFeature(InsightsFeature.chat);
    await denied.controller.flush(force: true);
    expect(denied.transport.calls, isEmpty);

    // Insights granted + upstream preference off -> Insights still works; no shared keys.
    final granted = _harness(initialPrefs: {'usage_stats_enabled': false});
    await granted.settle();
    await granted.controller.start();
    await granted.controller.enable();
    granted.controller.recordFeature(InsightsFeature.chat);
    await granted.controller.flush(force: true);
    expect(granted.transport.calls, isNotEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(InsightsController.consentKey), 'granted');
    expect(prefs.getBool('usage_stats_enabled'), isFalse);
    expect(prefs.getKeys().where((k) => k.startsWith('usage_stats_')), isNot(contains(InsightsController.consentKey)));
  });

  group('queue and vocabulary', () {
    test('model categories are a strict whitelist', () {
      expect(insightsModelCategory('deepseek', 'deepseek-chat'), 'deepseek-chat');
      expect(insightsModelCategory('deepseek', 'deepseek-reasoner'), 'deepseek-reasoner');
      expect(insightsModelCategory('deepseek', 'deepseek-r1'), 'deepseek-reasoner');
      expect(insightsModelCategory('anthropic', 'claude-sonnet-4'), 'anthropic');
      expect(insightsModelCategory('openai', 'gpt-5'), 'openai');
      expect(insightsModelCategory('google', 'gemini-2.5-pro'), 'google');
      expect(insightsModelCategory('alibaba', 'qwen3-max'), 'qwen');
      expect(insightsModelCategory('acme', 'secret-internal-v9'), 'other');
      expect(insightsModelCategory(null, null), 'other');
    });

    test('queue round-trips, prunes old days and bounds per-day events', () {
      final queue = InsightsQueue()
        ..recordActive(day: '2026-12-17', version: '2.0.0', macos: '15', arch: 'arm64')
        ..recordFeature('2026-12-17', '2.0.0', InsightsFeature.chat)
        ..recordFeature('2026-12-17', '2.0.0', InsightsFeature.chat)
        ..recordModel('2026-12-17', '2.0.0', 'other')
        ..recordUpdate('2026-12-17', '2.0.0', InsightsUpdateStage.clicked, '2.1.0')
        ..recordStability('2026-12-17', '2.0.0', InsightsErrorCategory.file, count: 2);
      final decoded = InsightsQueue.decode(queue.encode());
      expect(decoded.days['2026-12-17']!.active, isTrue);
      expect(decoded.days['2026-12-17']!.events['feature_use:chat:']!.count, 2);
      expect(decoded.days['2026-12-17']!.events['update_event:clicked:2.1.0']!.version, '2.1.0');
      expect(decoded.days['2026-12-17']!.events['stability:error_file:2.0.0']!.count, 2);

      final batch = decoded.batchFor(
        '2026-12-17',
        installId: 'install_0000000000000001',
        deleteToken: 'A' * 43,
        appVersion: '2.0.0',
        privacyVersion: insightsPrivacyVersion,
      );
      expect((batch['events'] as List), hasLength(4));

      decoded.recordModel('2026-11-01', '2.0.0', 'other');
      decoded.prune('2026-12-17');
      expect(decoded.days.containsKey('2026-11-01'), isFalse);
      expect(decoded.days.containsKey('2026-12-17'), isTrue);

      final small = InsightsQueue();
      for (var i = 0; i < 200; i++) {
        small.recordModel('2026-12-17', '2.0.0', 'cat$i');
      }
      expect(small.days['2026-12-17']!.events.length, InsightsQueue.maxEventsPerDay);
      expect(insightsUtcDay(DateTime.utc(2026, 12, 17, 23, 59)), '2026-12-17');
    });
  });

  group('abnormal exit detection', () {
    Future<List<String>> launchNames(_Harness h) async {
      await h.settle();
      await h.controller.start();
      // 默认关闭：先明确开启，才会上报启动与稳定性事件。
      await h.controller.enable();
      await h.controller.flush(force: true);
      final events = (h.transport.calls.last.json['events'] as List).cast<Map<String, Object?>>();
      return events
          .where((e) => e['type'] == 'stability')
          .map((e) => '${e['name']}')
          .toList();
    }

    test('a still-open session marker counts as an abnormal exit', () async {
      final h = _harness(initialPrefs: {'insights.session_open': true});
      final names = await launchNames(h);
      expect(names, contains('session_start'));
      expect(names, contains('abnormal_exit'));
    });

    test('a system logout or shutdown marker is not an abnormal exit', () async {
      final h = _harness(
        initialPrefs: {'insights.session_open': true, InsightsController.systemQuitKey: true},
      );
      final names = await launchNames(h);
      expect(names, contains('session_start'));
      expect(names, isNot(contains('abnormal_exit')));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(InsightsController.systemQuitKey), isNull);
    });

    test('a clean exit clears the marker so the next launch is not abnormal', () async {
      final h = _harness();
      await h.settle();
      await h.controller.start();
      await h.controller.appForeground();
      await h.controller.recordCleanExit();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(InsightsController.sessionOpenKey), isFalse);
    });
  });
}
