// Task lifecycle across a dropped stream: a reconnect snapshot settles a turn
// that ended while disconnected, keeps a running turn running, and never marks
// an interrupted turn completed. Only the DSH event source is a test double.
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

SessionSnapshotEvent _snapshot(
  int cursor,
  List<SessionLogEvent> events, {
  ActiveAttempt? active,
}) => SessionSnapshotEvent(
  sessionId: 's1',
  header: SessionHeader.fromJson({'id': 's1'}),
  cursor: cursor,
  events: events,
  hasMore: false,
  projections: SessionProjections.fromJson({'asOfSeq': cursor, 'values': <String, Object?>{}}),
  assistantRevision: 0,
  activeAttempt: active,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a turn that ended while disconnected settles from the reconnect snapshot', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('dsh_mac_recover_');
    final client = _Client();
    final container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('macos'),
        insightsTransportProvider.overrideWithValue(_Sink()),
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => dir)),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, label: 'Mac', isLocal: true)),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await client.events.close();
      // A task's serialized snapshot write can land just after dispose; retry
      // the delete instead of racing it (macOS reports ENOTEMPTY).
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
    await insights.enable();
    container.listen(chatProvider('s1'), (_, _) {});
    client.events.add(_snapshot(-1, const []));
    await container.pump();

    final tasks = container.read(macTaskRegistryProvider.notifier);
    await tasks.begin(title: 't', prompt: 'p', kind: MacTaskKind.quickTask, sessionId: 's1');
    final now = DateTime.now();
    client.events.add(TurnStartedEvent(1, now, const {}, turn: 1));
    await container.pump();
    expect(container.read(macTaskRegistryProvider).single.status, MacTaskStatus.running);

    // The stream drops, then the Host answers the new follow with a snapshot
    // that already carries the end of the tracked turn.
    tasks.markDisconnected('s1');
    expect(container.read(macTaskRegistryProvider).single.status, MacTaskStatus.disconnected);
    final settled = Completer<MacTaskStatus>();
    container.listen(macTaskRegistryProvider, (_, records) {
      if (!records.single.isActive && !settled.isCompleted) settled.complete(records.single.status);
    });
    client.events.add(
      _snapshot(2, [
        TurnStartedEvent(1, now, const {}, turn: 1),
        TurnEndedEvent(2, now, const {}, turn: 1, reason: const TurnEndReason('completed')),
      ]),
    );
    expect(await settled.future.timeout(const Duration(seconds: 4)), MacTaskStatus.completed);
    await container.pump();
    await insights.flush(force: true);
    final features = {
      for (final item in insights.queuedItems())
        if (item.kind == 'feature_use') item.name: item.count,
    };
    expect(features['task_done'], 1);
  });

  test('a snapshot whose turn is still running resumes a disconnected task', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('dsh_mac_recover_');
    final client = _Client();
    final container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('macos'),
        insightsTransportProvider.overrideWithValue(_Sink()),
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => dir)),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, label: 'Mac', isLocal: true)),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await client.events.close();
      // A task's serialized snapshot write can land just after dispose; retry
      // the delete instead of racing it (macOS reports ENOTEMPTY).
      for (var i = 0; i < 40; i++) {
        try {
          await dir.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
    });
    container.listen(chatProvider('s1'), (_, _) {});
    client.events.add(_snapshot(-1, const []));
    await container.pump();
    final tasks = container.read(macTaskRegistryProvider.notifier);
    await tasks.begin(title: 't', prompt: 'p', kind: MacTaskKind.quickTask, sessionId: 's1');
    final now = DateTime.now();
    client.events.add(TurnStartedEvent(1, now, const {}, turn: 1));
    await container.pump();
    tasks.markDisconnected('s1');
    expect(container.read(macTaskRegistryProvider).single.status, MacTaskStatus.disconnected);

    client.events.add(
      _snapshot(
        1,
        [TurnStartedEvent(1, now, const {}, turn: 1)],
        active: const ActiveAttempt(attemptId: 'a1', startedAfterSeq: 1, turn: 1, step: 1, nextIndex: 0, chunks: []),
      ),
    );
    await container.pump();
    expect(container.read(macTaskRegistryProvider).single.status, MacTaskStatus.running);
  });

  test('a snapshot past the turn start without an end never counts as completed', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('dsh_mac_recover_');
    final client = _Client();
    final container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('macos'),
        insightsTransportProvider.overrideWithValue(_Sink()),
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => dir)),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, label: 'Mac', isLocal: true)),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await client.events.close();
      // A task's serialized snapshot write can land just after dispose; retry
      // the delete instead of racing it (macOS reports ENOTEMPTY).
      for (var i = 0; i < 40; i++) {
        try {
          await dir.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
    });
    container.listen(chatProvider('s1'), (_, _) {});
    client.events.add(_snapshot(-1, const []));
    await container.pump();
    final tasks = container.read(macTaskRegistryProvider.notifier);
    await tasks.begin(title: 't', prompt: 'p', kind: MacTaskKind.quickTask, sessionId: 's1');
    final now = DateTime.now();
    client.events.add(TurnStartedEvent(1, now, const {}, turn: 1));
    await container.pump();
    final settled = Completer<MacTaskStatus>();
    container.listen(macTaskRegistryProvider, (_, records) {
      if (!records.single.isActive && !settled.isCompleted) settled.complete(records.single.status);
    });
    // The snapshot window no longer carries the tracked turn at all and the
    // session is not running: the turn is gone without a result.
    client.events.add(_snapshot(3, [TitleChangedEvent(3, now, const {}, title: 'x', sourceKind: 'auto')]));
    expect(await settled.future.timeout(const Duration(seconds: 4)), MacTaskStatus.failed);
  });
}
