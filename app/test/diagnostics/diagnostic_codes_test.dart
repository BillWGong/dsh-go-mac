// Error taxonomy, privacy-preserving diagnostic codes, deduplication and rate
// limiting (rc.3): repeated failures must not inflate Insights or grow the
// queue, and only fixed enum strings leave the device.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/diagnostics/app_error_log.dart';
import 'package:dsh_app/diagnostics/diagnostic_codes.dart';
import 'package:dsh_app/insights/insights_config.dart';
import 'package:dsh_app/insights/insights_controller.dart';
import 'package:dsh_app/insights/insights_models.dart';
import 'package:dsh_app/insights/insights_queue.dart';
import 'package:dsh_app/insights/insights_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Sink implements InsightsTransport {
  final List<Map<String, Object?>> sent = [];
  bool fail = false;

  @override
  Future<int> postJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async {
    if (fail) throw Exception('offline');
    sent.add((jsonDecode(body) as Map).cast<String, Object?>());
    return 200;
  }

  @override
  Future<int> deleteJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async => 200;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('taxonomy', () {
    test('every code is a fixed, unique, content-free wire name', () {
      final wires = DiagnosticCode.values.map((c) => c.wire).toList();
      expect(wires.toSet().length, wires.length);
      for (final code in DiagnosticCode.values) {
        expect(code.wire, matches(RegExp(r'^diag_[a-z0-9_]+$')));
        expect(DiagnosticCode.fromWire(code.wire), code);
      }
      expect(DiagnosticCode.fromWire('diag_not_real'), isNull);
    });

    test('errors are classified into distinct codes instead of one bucket', () {
      DiagnosticCode code(Object error, {bool flutter = false, bool platform = false}) =>
          diagnosticCodeFor(error, flutter: flutter, platform: platform);
      expect(code(PlatformException(code: 'arch_mismatch')), DiagnosticCode.runtimeArchMismatch);
      expect(code(PlatformException(code: 'install_failed')), DiagnosticCode.runtimeInstallFailed);
      expect(code(PlatformException(code: 'not_installed')), DiagnosticCode.runtimeInstallFailed);
      expect(code(PlatformException(code: 'replace_failed')), DiagnosticCode.updateInstallFailed);
      expect(code(PlatformException(code: 'native_audio')), DiagnosticCode.nativeException);
      expect(code(PlatformException(code: 'boom', message: 'socket closed')), DiagnosticCode.networkUnavailable);
      expect(code(PlatformException(code: 'boom')), DiagnosticCode.platformChannelUnavailable);
      expect(code(MissingPluginException()), DiagnosticCode.platformChannelUnavailable);
      expect(code(const SocketException('refused')), DiagnosticCode.networkUnavailable);
      expect(code(TimeoutException('slow')), DiagnosticCode.networkUnavailable);
      expect(code(const FileSystemException('disk full')), DiagnosticCode.storageWriteFailed);
      expect(code(StateError('layout'), flutter: true), DiagnosticCode.flutterFrameworkException);
      expect(code(StateError('async'), platform: true), DiagnosticCode.dartUnhandledException);
      expect(code('plain failure'), DiagnosticCode.unknown);
    });

    test('categories follow the same taxonomy and keep the legacy names', () {
      InsightsErrorCategory cat(Object error, {bool flutter = false, bool platform = false}) =>
          insightsClassifyError(error, flutter: flutter, platform: platform);
      expect(cat(PlatformException(code: 'arch_mismatch')), InsightsErrorCategory.runtimeInstall);
      expect(cat(PlatformException(code: 'replace_failed')), InsightsErrorCategory.update);
      expect(cat(PlatformException(code: 'native_x')), InsightsErrorCategory.native);
      expect(cat(StateError('async'), platform: true), InsightsErrorCategory.dart);
      expect(cat(StateError('layout'), flutter: true), InsightsErrorCategory.flutter);
      expect(cat(const SocketException('refused')), InsightsErrorCategory.network);
      expect(cat(PlatformException(code: 'voice_failed'), platform: true), InsightsErrorCategory.voice);
      expect(InsightsErrorCategory.runtimeInstall.wire, 'error_runtime_install');
      expect(InsightsErrorCategory.dart.wire, 'error_dart');
      expect(InsightsErrorCategory.engineProcess.wire, 'error_engine_process');
    });
  });

  group('deduplication and rate limiting', () {
    test('10,000 repeats of one error are one code report per window with the full count', () async {
      var now = DateTime.utc(2027, 1, 1, 12);
      final log = AppErrorLog(clock: () => now);
      final signals = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(signals.add);
      addTearDown(sub.cancel);
      for (var i = 0; i < 10000; i++) {
        log.record(AppErrorSource.platform, PlatformException(code: 'boom'), StackTrace.empty);
      }
      await Future<void>.delayed(Duration.zero);
      // First occurrence reported at once; the other 9,999 are folded.
      expect(signals.map((s) => (s.code, s.count)), [(DiagnosticCode.platformChannelUnavailable, 1)]);
      final stats = log.diagnosticThrottle.statsFor(DiagnosticCode.platformChannelUnavailable)!;
      expect(stats.total, 10000);
      expect(stats.pending, 9999);
      expect(log.diagnosticThrottle.reported, 1);
      expect(log.diagnosticThrottle.suppressed, 9999);
      // The local evidence ring stays bounded as well.
      expect(log.snapshot(), hasLength(AppErrorLog.maxRecords));

      // After the window, the held repeats are reported once as their count.
      now = now.add(const Duration(seconds: 61));
      log.flushDiagnostics();
      await Future<void>.delayed(Duration.zero);
      expect(signals.map((s) => (s.code, s.count)), [
        (DiagnosticCode.platformChannelUnavailable, 1),
        (DiagnosticCode.platformChannelUnavailable, 9999),
      ]);
      expect(signals.fold<int>(0, (sum, s) => sum + s.count), 10000);
      log.flushDiagnostics();
      await Future<void>.delayed(Duration.zero);
      expect(signals, hasLength(2), reason: 'drained counts are never reported twice');
    });

    test('several error types at once each keep their own code and count', () async {
      final now = DateTime.utc(2027, 1, 1, 12);
      final log = AppErrorLog(clock: () => now);
      final signals = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(signals.add);
      addTearDown(sub.cancel);
      log.record(AppErrorSource.platform, const SocketException('down'), StackTrace.empty);
      log.record(AppErrorSource.platform, const SocketException('down'), StackTrace.empty);
      log.record(AppErrorSource.platform, const FileSystemException('full'), StackTrace.empty);
      log.record(AppErrorSource.flutter, StateError('layout'), StackTrace.empty);
      log.record(AppErrorSource.platform, PlatformException(code: 'arch_mismatch'), StackTrace.empty);
      await Future<void>.delayed(Duration.zero);
      final counts = <DiagnosticCode, int>{};
      for (final signal in signals) {
        counts.update(signal.code, (n) => n + signal.count, ifAbsent: () => signal.count);
      }
      expect(counts, {
        DiagnosticCode.networkUnavailable: 1,
        DiagnosticCode.storageWriteFailed: 1,
        DiagnosticCode.flutterFrameworkException: 1,
        DiagnosticCode.runtimeArchMismatch: 1,
      });
      // The second network failure inside the window is held, then reported.
      final throttle = log.diagnosticThrottle;
      expect(throttle.statsFor(DiagnosticCode.networkUnavailable)!.pending, 1);
      expect(throttle.statsFor(DiagnosticCode.networkUnavailable)!.total, 2);
      final later = throttle.drain(now.add(const Duration(seconds: 61)));
      expect(later.map((s) => (s.code, s.count)), [(DiagnosticCode.networkUnavailable, 1)]);
      expect(throttle.statsFor(DiagnosticCode.networkUnavailable)!.pending, 0);
    });

    test('a burst across the window boundary reports the accumulated count and resets', () {
      final throttle = DiagnosticThrottle(window: const Duration(seconds: 60));
      var now = DateTime.utc(2027, 1, 1, 12);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 1);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 0);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 0);
      now = now.add(const Duration(seconds: 61));
      // The two held repeats plus this occurrence: one count of 3.
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 3);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 0);
      expect(throttle.statsFor(DiagnosticCode.networkUnavailable)!.total, 5);
      expect(throttle.drain(now), isEmpty);
    });

    test('a clock that moves backwards stays inside the window; state stays bounded and clears', () {
      final throttle = DiagnosticThrottle(window: const Duration(seconds: 60), maxCodes: 4);
      final now = DateTime.utc(2027, 1, 1, 12);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now), 1);
      expect(throttle.record(DiagnosticCode.networkUnavailable, now.subtract(const Duration(hours: 1))), 0);
      for (final code in DiagnosticCode.values) {
        throttle.record(code, now);
      }
      var tracked = 0;
      for (final code in DiagnosticCode.values) {
        if (throttle.statsFor(code) != null) tracked++;
      }
      expect(tracked, lessThanOrEqualTo(4));
      throttle.clear();
      for (final code in DiagnosticCode.values) {
        expect(throttle.statsFor(code), isNull);
      }
    });

    test('the queue keeps diagnostic rows bounded, merges same-day repeats and survives a restart', () {
      final queue = InsightsQueue();
      for (final code in DiagnosticCode.values) {
        queue.recordDiagnostic('2027-01-01', '2.4.1-rc.3', code, count: 3);
        queue.recordDiagnostic('2027-01-01', '2.4.1-rc.3', code, count: 2);
      }
      for (var i = 0; i < 120; i++) {
        queue.recordFeature('2027-01-01', '2.4.1-rc.3', InsightsFeature.values[i % InsightsFeature.values.length]);
      }
      final day = queue.days['2027-01-01']!;
      expect(day.events.length, lessThanOrEqualTo(InsightsQueue.maxEventsPerDay));
      final restored = InsightsQueue.decode(queue.encode());
      final row = restored.days['2027-01-01']!.events['stability:diag_network_unavailable:2.4.1-rc.3']!;
      expect(row.count, 5);
      final batch = restored.batchFor(
        '2027-01-01',
        installId: 'install_0000000000000001',
        deleteToken: 'A' * 43,
        appVersion: '2.4.1-rc.3',
        privacyVersion: insightsPrivacyVersion,
      );
      final wire = (batch['events'] as List).cast<Map<String, Object?>>();
      final diag = wire.firstWhere((e) => e['name'] == 'diag_network_unavailable');
      expect(diag['key'], 'stability:diag_network_unavailable:2.4.1-rc.320270101');
      expect(diag['type'], 'stability');
      expect(diag['count'], 5);
      expect(jsonEncode(batch), isNot(contains('SocketException')));
    });
  });

  group('controller integration', () {
    ProviderContainer harness(_Sink transport, {Map<String, Object> prefs = const {}}) {
      SharedPreferences.setMockInitialValues(prefs);
      final container = ProviderContainer(
        overrides: [
          insightsTransportProvider.overrideWithValue(transport),
          insightsOriginProvider.overrideWithValue(Uri.parse('https://insights.test')),
          insightsClockProvider.overrideWithValue(() => DateTime.utc(2027, 1, 1, 12)),
          insightsPlatformProvider.overrideWithValue(
            () => const InsightsPlatformFacts(appVersion: '2.4.1-rc.3', macos: '27', arch: 'arm64'),
          ),
          insightsResumesProvider.overrideWithValue((_) => () {}),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Map<String, Object> enrolled() => {
      InsightsController.consentKey: 'granted',
      InsightsController.privacyKey: insightsPrivacyVersion,
      InsightsController.installIdKey: 'install_0000000000000001',
      InsightsController.deleteTokenKey: 'A' * 43,
    };

    test('a diagnostic code reaches the wire once with its count, even after an offline period', () async {
      final transport = _Sink()..fail = true;
      final container = harness(transport, prefs: enrolled());
      final controller = container.read(insightsProvider.notifier);
      await controller.ready;
      await controller.start();
      controller.recordDiagnostic(const DiagnosticSignal(DiagnosticCode.engineStartTimeout, 7));
      await controller.flush(force: true);
      expect(transport.sent, isEmpty);
      expect(container.read(insightsProvider).pendingEvents, greaterThan(0));
      // Network comes back: the queued code is delivered.
      transport.fail = false;
      await controller.flush(force: true);
      final events = transport.sent.expand((b) => (b['events'] as List? ?? const [])).cast<Map<String, Object?>>();
      final row = events.firstWhere((e) => e['name'] == 'diag_engine_start_timeout');
      expect(row['count'], 7);
      expect(row['type'], 'stability');
    });

    test('revoking consent drops the queue and the held repeats', () async {
      final transport = _Sink();
      final container = harness(transport, prefs: enrolled());
      final controller = container.read(insightsProvider.notifier);
      await controller.ready;
      await controller.start();
      // start() reports the foreground batch; everything after revoking must not send.
      transport.sent.clear();
      controller.recordDiagnostic(const DiagnosticSignal(DiagnosticCode.networkUnavailable, 2));
      await controller.disable();
      expect(container.read(insightsProvider).consent, InsightsConsent.denied);
      expect(container.read(insightsProvider).pendingEvents, 0);
      appErrorLog.clearDiagnostics();
      controller.recordDiagnostic(const DiagnosticSignal(DiagnosticCode.networkUnavailable, 3));
      await controller.flush(force: true);
      expect(transport.sent, isEmpty);
    });

    test('a system-initiated quit is recorded apart from an abnormal exit', () async {
      final transport = _Sink();
      final container = harness(
        transport,
        prefs: {
          ...enrolled(),
          InsightsController.sessionOpenKey: true,
          InsightsController.systemQuitKey: true,
        },
      );
      final controller = container.read(insightsProvider.notifier);
      await controller.ready;
      await controller.appForeground();
      final items = controller.queuedItems().map((i) => i.name).toList();
      expect(items, contains('session_start'));
      expect(items, contains('system_quit'));
      expect(items, isNot(contains('abnormal_exit')));
    });

    test('an unexpected termination stays an abnormal exit, not a crash label', () async {
      final transport = _Sink();
      final container = harness(transport, prefs: {...enrolled(), InsightsController.sessionOpenKey: true});
      final controller = container.read(insightsProvider.notifier);
      await controller.ready;
      await controller.appForeground();
      final items = controller.queuedItems().map((i) => i.name).toList();
      expect(items, contains('abnormal_exit'));
      expect(items, isNot(contains('system_quit')));
    });
  });
}
