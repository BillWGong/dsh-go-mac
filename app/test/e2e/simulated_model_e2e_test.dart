// Simulated-model end-to-end test: real DSH runtime + real bridge + real
// DshClient + real ChatController + real task registry, with a local
// deterministic Anthropic-compatible mock model server (NOT a real model).
//
// Requires a prepared isolated home with the real runtime extracted:
//
//   bash tooling/perf/prepare_home.sh arm64 /tmp/dsh-e2e-sim-home
//   DSH_E2E_RUNTIME_HOME=/tmp/dsh-e2e-sim-home \
//   DSH_E2E_MANIFEST=$PWD/.harness-tmp/manifests/manifest-arm64.json \
//     flutter test test/e2e/simulated_model_e2e_test.dart
//
// The runtime's DeepSeek adapter is pointed at the mock server through
// DEEPSEEK_BASE_URL; the API key is set through the real client call
// `setProviderKey` (never a real key).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/insights/insights_controller.dart';
import 'package:dsh_app/insights/insights_transport.dart';
import 'package:dsh_app/macos/mac_runtime.dart';
import 'package:dsh_app/macos/mac_tasks.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// Deterministic Anthropic-Messages-compatible mock model (streaming SSE).
class MockModelServer {
  MockModelServer(this.projectDir);

  final String projectDir;
  HttpServer? _server;
  int port = 0;
  final requests = <Map<String, Object?>>[];
  final _requestSeen = StreamController<Map<String, Object?>>.broadcast();
  Stream<Map<String, Object?>> get requestSeen => _requestSeen.stream;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = _server!.port;
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
    await _requestSeen.close();
  }

  static void _event(HttpResponse res, String event, Map<String, Object?> data) {
    res.write('event: $event\ndata: ${jsonEncode(data)}\n\n');
  }

  static String _textOf(Object? content) {
    if (content is String) return content;
    if (content is List) {
      final parts = <String>[];
      for (final block in content) {
        if (block is Map) {
          if (block['type'] == 'text' && block['text'] is String) parts.add(block['text'] as String);
          if (block['type'] == 'tool_result') parts.add('[tool_result]');
        }
      }
      return parts.join('\n');
    }
    return '';
  }

  Future<void> _handle(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    Map<String, Object?> body;
    try {
      body = (jsonDecode(raw) as Map).cast<String, Object?>();
    } catch (_) {
      request.response.statusCode = 400;
      await request.response.close();
      return;
    }
    requests.add(body);
    _requestSeen.add(body);
    final messages = (body['messages'] as List? ?? const []).cast<Map>();
    final last = messages.isEmpty ? const <String, Object?>{} : messages.last.cast<String, Object?>();
    final lastText = _textOf(last['content']);
    final res = request.response;
    res.headers.set('content-type', 'text/event-stream; charset=utf-8');
    res.headers.set('cache-control', 'no-cache');

    void startMessage() {
      _event(res, 'message_start', {
        'type': 'message_start',
        'message': {
          'id': 'msg_sim_${requests.length}',
          'type': 'message',
          'role': 'assistant',
          'model': body['model'] ?? 'deepseek-chat',
          'content': <Object?>[],
          'stop_reason': null,
          'stop_sequence': null,
          'usage': {'input_tokens': 12, 'output_tokens': 1},
        },
      });
    }

    Future<void> endMessage(String stopReason) async {
      _event(res, 'message_delta', {
        'type': 'message_delta',
        'delta': {'stop_reason': stopReason, 'stop_sequence': null},
        'usage': {'output_tokens': 8},
      });
      _event(res, 'message_stop', {'type': 'message_stop'});
    }

    Future<void> sendText(String text, {Duration chunkDelay = Duration.zero}) async {
      res.statusCode = 200;
      startMessage();
      _event(res, 'content_block_start', {
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      });
      final chunks = <String>[];
      for (var i = 0; i < text.length; i += 6) {
        chunks.add(text.substring(i, i + 6 > text.length ? text.length : i + 6));
      }
      for (final chunk in chunks) {
        _event(res, 'content_block_delta', {
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': chunk},
        });
        await res.flush();
        if (chunkDelay > Duration.zero) await Future<void>.delayed(chunkDelay);
      }
      _event(res, 'content_block_stop', {'type': 'content_block_stop', 'index': 0});
      await endMessage('end_turn');
      await res.close();
    }

    Future<void> sendToolUse(String name, Map<String, Object?> input) async {
      res.statusCode = 200;
      startMessage();
      _event(res, 'content_block_start', {
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'tool_use', 'id': 'toolu_sim_${requests.length}', 'name': name, 'input': <String, Object?>{}},
      });
      _event(res, 'content_block_delta', {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'input_json_delta', 'partial_json': jsonEncode(input)},
      });
      _event(res, 'content_block_stop', {'type': 'content_block_stop', 'index': 0});
      await endMessage('tool_use');
      await res.close();
    }

    if (lastText.contains('SIMULATE_API_ERROR')) {
      res.statusCode = 500;
      res.headers.set('content-type', 'application/json');
      res.write(
        jsonEncode({
          'type': 'error',
          'error': {'type': 'api_error', 'message': 'simulated upstream error'},
        }),
      );
      await res.close();
      return;
    }
    if (lastText.contains('SIMULATE_STREAM_DROP')) {
      res.statusCode = 200;
      startMessage();
      _event(res, 'content_block_start', {
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      });
      _event(res, 'content_block_delta', {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'partial before drop'},
      });
      await res.flush();
      // Close without message_stop: the adapter must treat this as a broken stream.
      await res.close();
      return;
    }
    if (lastText.contains('SIMULATE_CANCEL')) {
      try {
        await sendText('这是一个会被手动停止的长回复，用来验证取消生成。' * 12, chunkDelay: const Duration(milliseconds: 180));
      } catch (_) {
        // The client aborted the request; expected.
      }
      return;
    }
    if (lastText.contains('[tool_result]')) {
      await sendText('脚本已创建并运行完成（模拟模型）。');
      return;
    }
    if (lastText.contains('CREATE_AND_RUN_FILE')) {
      final file = '$projectDir/hello_sim.py';
      await sendToolUse('write', {
        'file_path': file,
        'content': 'print("hello from simulated model")\n',
      });
      return;
    }
    await sendText('模拟模型回复：${lastText.replaceAll('\n', ' ').trim()}');
  }
}

Future<void> waitFor(bool Function() condition, Duration timeout, String what) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw TimeoutException('timed out waiting for $what');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final runtimeHome = Platform.environment['DSH_E2E_RUNTIME_HOME'];
  final manifestPath = Platform.environment['DSH_E2E_MANIFEST'];
  final skipReason = runtimeHome == null || manifestPath == null
      ? 'set DSH_E2E_RUNTIME_HOME and DSH_E2E_MANIFEST (see file header)'
      : null;

  test('simulated model end-to-end through the real runtime, bridge, client and task registry', () async {
    SharedPreferences.setMockInitialValues({});
    // flutter_test replaces HttpClient with a 400 stub; this test talks to the
    // real local runtime and the local mock model server over loopback HTTP.
    HttpOverrides.global = null;
    final work = await Directory.systemTemp.createTemp('dsh-sim-e2e-');
    final projectDir = Directory('${work.path}/project')..createSync();
    final storeDir = Directory('${work.path}/store')..createSync();
    final userHome = Directory('${work.path}/userhome')..createSync();
    final mock = MockModelServer(projectDir.path);
    await mock.start();
    final bridge = MacRuntimeBridge(
      appSupportPath: runtimeHome!,
      manifestOverride: (jsonDecode(File(manifestPath!).readAsStringSync()) as Map).cast<String, Object?>(),
      userHomeOverride: userHome.path,
    );
    DshClient? client;
    ProviderContainer? container;
    addTearDown(() async {
      try {
        if (container != null) container.dispose();
        await client?.close();
      } catch (_) {}
      await bridge.stop();
      await mock.close();
      try {
        await work.delete(recursive: true);
      } catch (_) {}
    });

    // 1. Start the real runtime, pointed at the local simulated model.
    await bridge.start(
      env: {
        'DEEPSEEK_API_KEY': 'sk-simulated-test-key',
        'DEEPSEEK_BASE_URL': 'http://127.0.0.1:${mock.port}/anthropic',
      },
    );
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    RuntimeStatus status = await bridge.status();
    bool ready(RuntimeStatus s) => s.phase == RuntimePhase.running && s.baseUrl != null && s.token != null;
    while (DateTime.now().isBefore(deadline) && !ready(status)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      status = await bridge.status();
    }
    expect(status.phase, RuntimePhase.running, reason: 'real runtime did not become ready: ${status.error}');
    expect(status.baseUrl, isNotNull);
    expect(status.token, isNotNull);

    client = await DshClient.connect(
      baseUri: Uri.parse(status.baseUrl!),
      token: status.token!,
      backgroundLists: true,
      startMux: false,
    );
    // The real client call the app uses to hand the DeepSeek key to the engine.
    await client.setProviderKey('sk-simulated-test-key');

    final created = await client.createSession(cwd: projectDir.path);
    final sessionId = created.sessionId;
    expect(sessionId, isNotEmpty);

    container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('macos'),
        insightsTransportProvider.overrideWithValue(_Sink()),
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => storeDir)),
        activeConnectionProvider.overrideWithValue(
          AsyncData<HostConnection?>(HostConnection(client: client, label: 'Mac', isLocal: true)),
        ),
      ],
    );
    // Keep the conversation controller alive for the session.
    container.listen(chatProvider(sessionId), (_, _) {});
    await waitFor(() => container!.read(chatProvider(sessionId)).controlReady, const Duration(seconds: 20), 'chat sync');

    final tasks = container.read(macTaskRegistryProvider.notifier);
    MacTaskRecord task(String id) => container!.read(macTaskRegistryProvider).firstWhere((r) => r.id == id);
    Future<MacTaskRecord> settle(String id, Duration timeout) async {
      await waitFor(() => task(id).isActive == false, timeout, 'task $id to settle');
      return task(id);
    }

    // 2. Simple message -> streaming text reply -> completed.
    final t1 = await tasks.begin(
      title: '简单消息',
      prompt: '你好，模拟模型',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    var chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('你好，模拟模型'), isTrue);
    final done1 = await settle(t1, const Duration(seconds: 30));
    expect(done1.status, MacTaskStatus.completed);
    final reply1 = container
        .read(chatProvider(sessionId))
        .items
        .whereType<AssistantChatItem>()
        .map((i) => i.text)
        .join('\n');
    expect(reply1, contains('模拟模型回复：你好，模拟模型'));
    expect(mock.requests, isNotEmpty);

    // 3. Multi-turn: a second message in the same session gets its own reply.
    final t2 = await tasks.begin(
      title: '多轮对话',
      prompt: '第二轮',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('第二轮'), isTrue);
    final done2 = await settle(t2, const Duration(seconds: 30));
    expect(done2.status, MacTaskStatus.completed);
    final reply2 = container
        .read(chatProvider(sessionId))
        .items
        .whereType<AssistantChatItem>()
        .map((i) => i.text)
        .join('\n');
    expect(reply2, contains('模拟模型回复：第二轮'));
    expect(container.read(chatProvider(sessionId)).items.whereType<UserChatItem>().length, greaterThanOrEqualTo(2));

    // 4. Tool call: simulated model calls the fs `write` tool, the runtime
    //    executes it in the workspace, then the model returns a final answer.
    final t3 = await tasks.begin(
      title: '创建文件',
      prompt: 'CREATE_AND_RUN_FILE',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('CREATE_AND_RUN_FILE'), isTrue);
    final done3 = await settle(t3, const Duration(seconds: 40));
    final createdFile = File('${projectDir.path}/hello_sim.py');
    expect(createdFile.existsSync(), isTrue, reason: 'tool call did not create the file');
    expect(createdFile.readAsStringSync(), contains('hello from simulated model'));
    expect(done3.deliverables.map((d) => d.name), contains('hello_sim.py'));
    expect(done3.status, MacTaskStatus.readyForReview);
    final chatItems = container.read(chatProvider(sessionId)).items;
    expect(chatItems.whereType<ToolChatItem>(), isNotEmpty);
    final reply3 = chatItems.whereType<AssistantChatItem>().map((i) => i.text).join('\n');
    expect(reply3, contains('脚本已创建并运行完成（模拟模型）'));

    // 5. Manual stop (cancellation) while streaming.
    final t4 = await tasks.begin(
      title: '停止生成',
      prompt: 'SIMULATE_CANCEL',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('SIMULATE_CANCEL'), isTrue);
    await waitFor(() => container!.read(chatProvider(sessionId)).running, const Duration(seconds: 20), 'turn to run');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await chat.cancel();
    final done4 = await settle(t4, const Duration(seconds: 20));
    expect(done4.status, MacTaskStatus.cancelled);
    await waitFor(() => !container!.read(chatProvider(sessionId)).running, const Duration(seconds: 5), 'chat to stop');

    // 6. API error from the model endpoint -> failed task, no app crash.
    final t5 = await tasks.begin(
      title: '模型报错',
      prompt: 'SIMULATE_API_ERROR',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('SIMULATE_API_ERROR'), isTrue);
    final done5 = await settle(t5, const Duration(seconds: 40));
    expect(done5.status, MacTaskStatus.failed);

    // 7. Stream interrupted mid-response -> the turn does not hang or count as done.
    final t6 = await tasks.begin(
      title: '网络中断',
      prompt: 'SIMULATE_STREAM_DROP',
      kind: MacTaskKind.quickTask,
      sessionId: sessionId,
      projectDir: projectDir.path,
    );
    chat = container.read(chatProvider(sessionId).notifier);
    expect(await chat.send('SIMULATE_STREAM_DROP'), isTrue);
    final done6 = await settle(t6, const Duration(seconds: 40));
    expect(done6.status, MacTaskStatus.failed);

    // eslint-disable-next-line avoid_print
    print('SIMULATED_MODEL_E2E_OK requests=${mock.requests.length} session=$sessionId');
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 5)));
}
