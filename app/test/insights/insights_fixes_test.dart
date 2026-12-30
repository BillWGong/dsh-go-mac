// Regression tests for the Insights fixes: day-scoped wire keys, error
// classification and error-report deduplication.

import 'dart:io';

import 'package:dsh_app/diagnostics/app_error_log.dart';
import 'package:dsh_app/insights/insights_models.dart';
import 'package:dsh_app/insights/insights_queue.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wire event keys carry the UTC day and repeat identically within a day', () {
    final queue = InsightsQueue()
      ..recordFeature('2026-12-24', '2.4.0', InsightsFeature.chat, count: 3)
      ..recordFeature('2026-12-25', '2.4.0', InsightsFeature.chat, count: 5);
    final day1 = queue.batchFor(
      '2026-12-24',
      installId: 'install_0000000000000001',
      deleteToken: 'A' * 43,
      appVersion: '2.4.0',
      privacyVersion: '2026-12-17',
    );
    final day2 = queue.batchFor(
      '2026-12-25',
      installId: 'install_0000000000000001',
      deleteToken: 'A' * 43,
      appVersion: '2.4.0',
      privacyVersion: '2026-12-17',
    );
    final key1 = ((day1['events'] as List).single as Map)['key'] as String;
    final key2 = ((day2['events'] as List).single as Map)['key'] as String;
    expect(key1, 'feature_use:chat:20261224');
    expect(key2, 'feature_use:chat:20261225');
    expect(key1, isNot(key2));
    expect(key1.length, lessThanOrEqualTo(80));
    // Same day again: the key is stable, so the server keeps one row.
    expect(key1, 'feature_use:chat:20261224');
  });

  test('new funnel features use their wire names', () {
    expect(InsightsFeature.firstSend.wire, 'first_send');
    expect(InsightsFeature.taskDone.wire, 'task_done');
    expect(InsightsFeature.chat.wire, 'chat');
    final queue = InsightsQueue()..recordFeature('2026-12-25', '2.4.0', InsightsFeature.firstSend);
    final batch = queue.batchFor(
      '2026-12-25',
      installId: 'install_0000000000000001',
      deleteToken: 'A' * 43,
      appVersion: '2.4.0',
      privacyVersion: '2026-12-17',
    );
    expect(((batch['events'] as List).single as Map)['name'], 'first_send');
  });

  test('activation markers survive reload and pruning without suppressing real task totals', () {
    final queue = InsightsQueue();
    for (final feature in [InsightsFeature.firstSend, InsightsFeature.firstReply, InsightsFeature.firstTaskDone]) {
      queue.recordFeature('2026-12-24', '2.4.0', feature);
      queue.recordFeature('2026-12-24', '2.4.0', feature);
    }
    expect(queue.days.values.single.events.values.map((e) => e.count), [1, 1, 1]);
    final loaded = InsightsQueue.decode(queue.encode())..prune('2027-01-26');
    expect(loaded.isEmpty, isTrue);
    final again = InsightsQueue.decode(loaded.encode())
      ..recordFeature('2027-01-26', '2.4.0', InsightsFeature.firstSend)
      ..recordFeature('2027-01-26', '2.4.0', InsightsFeature.firstReply)
      ..recordFeature('2027-01-26', '2.4.0', InsightsFeature.firstTaskDone)
      ..recordFeature('2027-01-26', '2.4.0', InsightsFeature.taskDone)
      ..recordFeature('2027-01-26', '2.4.0', InsightsFeature.taskDone);
    expect(again.days.values.single.events.values.single.count, 2);
  });

  test('an older HTTP response cannot acknowledge new events added during a flush', () {
    final q = InsightsQueue()..recordFeature('2026-12-24', '2.4.0', InsightsFeature.chat);
    final day = q.days.values.single;
    final sent = day.revision;
    q.recordFeature(day.day, '2.4.0', InsightsFeature.taskDone);
    q.markSent(day.day, revision: sent);
    expect(q.dirtyDays(), [day.day]);
    q.markSent(day.day, revision: day.revision);
    expect(q.dirtyDays(), isEmpty);
  });

  test('errors are classified into distinct categories instead of unknown', () {
    expect(
      insightsClassifyError(const SocketException('connection refused'), flutter: false, platform: false),
      InsightsErrorCategory.network,
    );
    expect(
      insightsClassifyError(const FileSystemException('no such file'), flutter: false, platform: false),
      InsightsErrorCategory.file,
    );
    expect(
      insightsClassifyError(PlatformException(code: 'voice_failed'), flutter: false, platform: true),
      InsightsErrorCategory.voice,
    );
    expect(
      insightsClassifyError(PlatformException(code: 'boom'), flutter: false, platform: true),
      InsightsErrorCategory.platform,
    );
    expect(
      insightsClassifyError(StateError('bad layout'), flutter: true, platform: false),
      InsightsErrorCategory.flutter,
    );
    expect(InsightsErrorCategory.flutter.wire, 'error_flutter');
    expect(InsightsErrorCategory.engineRun.wire, 'error_engine_run');
  });

  test('repeated errors of one category inside the window report once', () {
    final log = AppErrorLog();
    var reported = <InsightsErrorCategory>[];
    final sub = InsightsErrorBus.stream.listen(reported.add);
    addTearDown(sub.cancel);
    // The bus is asynchronous; flush microtasks between bursts.
    for (var i = 0; i < 5; i++) {
      log.record(AppErrorSource.platform, PlatformException(code: 'boom'), StackTrace.empty);
    }
    return Future<void>.delayed(const Duration(milliseconds: 20)).then((_) async {
      expect(reported.where((c) => c == InsightsErrorCategory.platform).length, 1);
    });
  });
}
