// Exercise the real chat subscription, task registry and gated Insights queue.
// Only the DSH event source and HTTP transport are test doubles.
import 'dart:async';
import 'dart:io';

import 'package:dsh_app/insights/insights_controller.dart';
import 'package:dsh_app/insights/insights_transport.dart';
import 'package:dsh_app/macos/mac_tasks.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Client extends DshClient {
  _Client() : super(DshConnection(Uri.parse('http://127.0.0.1:9')));

  final events = StreamController<DshEvent>.broadcast();

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) => events.stream;
}

class _Sink implements InsightsTransport {
  final sent = <String>[];

  @override
  Future<int> postJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async {
    sent.add(body);
    return 200;
  }

  @override
  Future<int> deleteJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) async => 200;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final enabled in [false, true]) {
    for (final (reason, expected, metric) in [
      ('completed', MacTaskStatus.completed, 'task_done'),
      ('aborted', MacTaskStatus.cancelled, 'task_cancelled'),
      ('error', MacTaskStatus.failed, 'task_failed'),
    ]) {
      test('Mac settles $reason without Android timers, Insights enabled=$enabled', () async {
        SharedPreferences.setMockInitialValues({});
        final dir = await Directory.systemTemp.createTemp('dsh_mac_turn_');
        final client = _Client();
        final sink = _Sink();
        final container = ProviderContainer(
          overrides: [
            operatingSystemProvider.overrideWithValue('macos'),
            insightsTransportProvider.overrideWithValue(sink),
            macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => dir)),
            activeConnectionProvider.overrideWithValue(
              AsyncData<HostConnection?>(HostConnection(client: client, label: 'Mac', isLocal: true)),
            ),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await client.events.close();
          // A task's serialized snapshot write can land just after dispose;
          // retry the delete instead of racing it (macOS reports ENOTEMPTY).
          for (var i = 0; i < 40; i++) {
            try {
              await dir.delete(recursive: true);
              break;
            } on FileSystemException {
              await Future<void>.delayed(const Duration(milliseconds: 25));
            }
          }
        });
        final insights = container.read(insightsProvider.notifier);
        await insights.ready;
        if (enabled) await insights.enable();
        container.listen(chatProvider('s1'), (_, _) {});
        client.events.add(
          SessionSnapshotEvent.fromJson('s1', {
            'header': {'id': 's1'},
            'cursor': -1,
            'records': <Object?>[],
            'projections': {'asOfSeq': -1, 'values': <String, Object?>{}},
          }),
        );
        await container.pump();
        final tasks = container.read(macTaskRegistryProvider.notifier);
        await tasks.begin(title: 'test', prompt: 'private-input', kind: MacTaskKind.quickTask, sessionId: 's1');
        final settled = Completer<MacTaskStatus>();
        container.listen(macTaskRegistryProvider, (_, records) {
          if (!records.single.isActive && !settled.isCompleted) settled.complete(records.single.status);
        });
        final now = DateTime.now();
        final end = TurnEndedEvent(2, now, const {}, turn: 1, reason: TurnEndReason(reason));
        client.events
          ..add(TurnStartedEvent(1, now, const {}, turn: 1))
          ..add(const AssistantStreamStarted('a1', 0, turn: 1, step: 1, startedAfterSeq: 1))
          ..add(AssistantChunkEvent('a1', 1, index: 0, time: now, chunk: const TextDeltaChunk(0, 'private-output')))
          ..add(AssistantChunkEvent('a1', 2, index: 1, time: now, chunk: const TextDeltaChunk(0, 'more')))
          ..add(end)
          ..add(end);
        expect(await settled.future.timeout(const Duration(seconds: 4)), expected);
        await container.pump();
        await insights.flush(force: true);
        final features = {
          for (final item in insights.queuedItems())
            if (item.kind == 'feature_use') item.name: item.count,
        };
        if (enabled) {
          expect(features[metric], 1);
          expect(features['first_reply'], 1);
          expect(features['first_task_done'], reason == 'completed' ? 1 : null);
          expect(sink.sent.join(), isNot(contains('private-')));
        } else {
          expect(features, isEmpty);
          expect(sink.sent, isEmpty);
          expect(container.read(insightsProvider).hasIdentity, isFalse);
        }
      });
    }
  }
}
