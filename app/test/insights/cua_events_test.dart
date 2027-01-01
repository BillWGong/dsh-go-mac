// Computer Use activation events come from real durable tool calls: a cua
// call records cua_exec, its own non-error result records cua_ok. No
// arguments or results are ever queued.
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

  test('cua_exec and cua_ok follow real tool calls and their own results', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('dsh_cua_events_');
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
    final now = DateTime.now().millisecondsSinceEpoch;
    client.events.add(
      SessionSnapshotEvent.fromJson('s1', {
        'header': {'id': 's1'},
        'cursor': -1,
        'records': <Object?>[],
        'projections': {'asOfSeq': -1, 'values': <String, Object?>{}},
      }),
    );
    await container.pump();

    Map<String, Object?> result(int seq, String callId, {bool error = false}) => {
      'seq': seq,
      'time': now,
      'type': 'tool/result',
      'data': {
        'turn': 1,
        'step': 1,
        'message': {
          'id': 'm$seq',
          'role': 'tool',
          'toolCallId': callId,
          'isError': error,
          'content': [
            {'type': 'text', 'text': 'private tool output'},
          ],
          'source': {'kind': 'tool'},
        },
      },
    };

    for (final event in <DshEvent>[
      ToolCallEvent(1, DateTime.now(), const {}, turn: 1, step: 1, callId: 'c1', name: 'cua_run_code', arguments: '{}'),
      SessionLogEvent.fromJson(result(2, 'c1')),
      ToolCallEvent(3, DateTime.now(), const {}, turn: 1, step: 1, callId: 'c2', name: 'cua_run_code', arguments: '{}'),
      SessionLogEvent.fromJson(result(4, 'c2', error: true)),
      ToolCallEvent(5, DateTime.now(), const {}, turn: 1, step: 1, callId: 'c3', name: 'shell', arguments: '{}'),
      SessionLogEvent.fromJson(result(6, 'c3')),
    ]) {
      client.events.add(event);
    }
    await container.pump();
    await insights.flush(force: true);
    final features = {
      for (final item in insights.queuedItems())
        if (item.kind == 'feature_use') item.name: item.count,
    };
    expect(features['cua_exec'], 2);
    expect(features['cua_ok'], 1);
    expect(insights.queuedItems().every((item) => !item.name.contains('private')), isTrue);
  });
}
