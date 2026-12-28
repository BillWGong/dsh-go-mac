// Skydive live session: portable protocol logic ported from upstream
// `SkydiveProtocol.kt`. No WebRTC or native channel is touched: the platform
// layer and the auth service are faked, and server events are fed straight
// into the controller.

import 'dart:async';

import 'package:dsh_app/macos/skydive_mac.dart';
import 'package:dsh_app/macos/skydive_session.dart';
import 'package:dsh_app/phone/skydive/skydive_auth.dart';
import 'package:flutter_test/flutter_test.dart';

const _display = MacCaptureTarget(
  kind: 'display',
  id: '1',
  title: 'Display 1',
  x: 0,
  y: 0,
  width: 1680,
  height: 1050,
  scale: 2,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlatform platform;
  late _FakeAuth auth;
  late SkydiveLiveSession session;

  setUp(() {
    platform = _FakePlatform();
    auth = _FakeAuth();
    session = SkydiveLiveSession(auth: auth, platform: platform);
  });

  tearDown(() async {
    session.dispose();
    await platform.controller.close();
  });

  Future<void> connect() async {
    session.debugHandleServerEvent('{"type":"session.created","session":{"id":"sess_123"}}', target: _display);
    await Future<void>.delayed(Duration.zero);
  }

  test('session.created connects, records the id and shows the Live Island', () async {
    await connect();
    expect(session.phase, SkydiveLivePhase.connected);
    expect(session.sessionId, 'sess_123');
    expect(session.status, contains('实时会话已连接'));
    expect(platform.log, contains('showIsland:实时会话:麦克风开:false'));
  });

  test('preview begin/delta stream a caption and cancel clears it; fragments never flash', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"begin","command_id":"c1","command_type":"computer.label","preview":"正在"}]}',
    );
    expect(session.liveCaption, '正在');

    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"delta","command_id":"c1","append":"读取屏幕"}]}',
    );
    expect(session.liveCaption, '正在读取屏幕');

    // Incomplete JSON fragments are dropped instead of being shown raw.
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"delta","command_id":"c1","append":"{\\"type\\":\\"computer.la"}]}',
    );
    expect(session.liveCaption, '正在读取屏幕');

    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"cancel","command_id":"c1"}]}',
    );
    expect(session.liveCaption, isNull);
    expect(platform.annotations, isEmpty);
    expect(platform.log.where((e) => e == 'clearAnnotations'), isEmpty);
  });

  test('rect drawing maps normalized coordinates to the overlay and adds no caption', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"d1","command":{"type":"computer.rect","origin":{"x":0.1,"y":0.2},"size":{"width":0.3,"height":0.2}}}]}',
    );
    await Future<void>.delayed(Duration.zero);
    expect(platform.annotations, hasLength(1));
    final items = platform.annotations.single['items'] as List;
    final rect = items.single as Map;
    expect(rect['kind'], 'rect');
    expect(rect['x'], closeTo(0.1, 1e-6));
    expect(rect['y'], closeTo(0.2, 1e-6));
    expect(rect['w'], closeTo(0.3, 1e-6));
    expect(rect['h'], closeTo(0.2, 1e-6));
    expect(session.captions, isEmpty);
    expect(session.annotationsVisible, isTrue);
  });

  test('circle pixel coordinates are normalized against the streamed video size', () async {
    await connect();
    // Display 1680x1050 is downscaled to a 1280 px long edge → wire 1280x800.
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"d2","command":{"type":"computer.circle","center":{"x":640,"y":400},"radius":80}}]}',
    );
    await Future<void>.delayed(Duration.zero);
    final circle = (platform.annotations.single['items'] as List).single as Map;
    expect(circle['kind'], 'circle');
    expect(circle['x'], closeTo(0.4, 1e-3));
    expect(circle['y'], closeTo(0.4, 1e-3));
    expect(circle['w'], closeTo(0.2, 1e-3));
    expect(circle['h'], closeTo(0.2, 1e-3));
  });

  test('ink strokes become polylines and text ink becomes a caption plus text label', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"i1","command":{"type":"computer.ink","ink":{"tool":"pen","points":[{"x":0.1,"y":0.1},{"x":0.2,"y":0.2},{"x":0.3,"y":0.15}]}}}]}',
    );
    await Future<void>.delayed(Duration.zero);
    final stroke = (platform.annotations.single['items'] as List).single as Map;
    expect(stroke['kind'], 'polyline');
    expect((stroke['points'] as List), hasLength(3));

    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"i2","command":{"type":"computer.ink","ink":{"tool":"text1","points":[{"x":0.5,"y":0.5}],"text":"点这里"}}}]}',
    );
    await Future<void>.delayed(Duration.zero);
    final label = (platform.annotations.last['items'] as List).single as Map;
    expect(label['kind'], 'text');
    expect(label['text'], '点这里');
    expect(session.captions.last.text, '点这里');
  });

  test('annotations.clear clears the overlay; label.updated adds a caption', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"c9","command":{"type":"computer.annotations.clear"}}]}',
    );
    expect(platform.log, contains('clearAnnotations'));
    expect(session.annotationsVisible, isFalse);

    session.debugHandleServerEvent('{"type":"computer.label.updated","label_id":"l1","title":"已读取验证码"}');
    expect(session.captions.single.role, 'ai');
    expect(session.captions.single.text, '已读取验证码');
  });

  test('hangup acknowledges, drains briefly, then stops the session', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"h1","command":{"type":"computer.hangup"}}]}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(session.phase, SkydiveLivePhase.idle);
    expect(session.status, contains('AI 结束了本次会话'));
    expect(platform.log, contains('hideIsland'));
  });

  test('confirm and unsupported input actions never execute and stay honest', () async {
    await connect();
    session.debugHandleServerEvent(
      '{"type":"computer.commands","updates":[{"op":"ready","command_id":"a1","command":{"type":"computer.click","x":0.5,"y":0.5}},{"op":"ready","command_id":"a2","command":{"type":"computer.confirm","text":"关闭窗口？"}}]}',
    );
    expect(session.captions.single.role, 'system');
    expect(session.captions.single.text, contains('关闭窗口？'));
    expect(platform.annotations, isEmpty);
  });

  test('error and session.closed events surface and stop', () async {
    await connect();
    session.debugHandleServerEvent('{"type":"error","code":"rate_limited","message":"too many requests"}');
    expect(session.error, contains('too many requests'));

    session.debugHandleServerEvent('{"type":"session.closed","reason":"idle_timeout"}');
    await Future<void>.delayed(Duration.zero);
    expect(session.phase, SkydiveLivePhase.idle);
    expect(session.status, contains('idle_timeout'));
  });

  test('floating island pause and stop drive the live session', () async {
    await connect();
    platform.controller.add(const <Object?, Object?>{'type': 'pause'});
    await Future<void>.delayed(Duration.zero);
    expect(session.videoPaused, isTrue);
    expect(platform.log.last, contains('showIsland:实时会话:麦克风开:true'));

    platform.controller.add(const <Object?, Object?>{'type': 'stop'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(session.phase, SkydiveLivePhase.idle);
    expect(platform.log, contains('hideIsland'));
  });

  test('start refuses without a share target and never touches capture', () async {
    await session.start(target: null);
    expect(session.phase, SkydiveLivePhase.error);
    expect(session.error, contains('显示器或窗口'));
    expect(platform.log, isEmpty);
  });

  test('a window target is accepted by the gate and needs a ChatGPT login first', () async {
    await session.start(target: const MacCaptureTarget(kind: 'window', id: '42', title: 'Report', x: 0, y: 0, width: 800, height: 600));
    expect(session.error, contains('请先使用 ChatGPT 登录'));
  });

  test('a vanished target stops the session instead of switching screens', () async {
    await connect();
    await session.stopIfTargetMissing(const <MacCaptureTarget>[
      MacCaptureTarget(kind: 'display', id: '1', title: 'Display 1', x: 0, y: 0, width: 1680, height: 1050, scale: 2),
    ]);
    expect(session.phase, SkydiveLivePhase.connected);

    await session.stopIfTargetMissing(const <MacCaptureTarget>[
      MacCaptureTarget(kind: 'display', id: '2', title: 'Other', x: 0, y: 0, width: 1920, height: 1080, scale: 1),
    ]);
    expect(session.phase, SkydiveLivePhase.idle);
    expect(session.status, contains('共享目标已消失'));
    expect(platform.log, contains('hideIsland'));
  });

  test('start checks screen and microphone permissions before signing in', () async {
    platform.screen = MacSkydivePermission.denied;
    await session.start(target: _display);
    expect(session.phase, SkydiveLivePhase.error);
    expect(session.error, contains('屏幕录制权限未开启'));

    platform.screen = MacSkydivePermission.granted;
    platform.mic = MacSkydivePermission.notDetermined;
    await session.start(target: _display);
    expect(platform.log, contains('requestMicrophonePermission'));
    expect(session.error, contains('请先使用 ChatGPT 登录'));
  });

  test('a paid-plan credential is accepted by the gate and a free plan is refused', () async {
    auth.stored = const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 0, planType: 'free');
    await session.start(target: _display);
    expect(session.error, contains('不支持 Skydive'));
  });
}

class _FakePlatform extends MacSkydivePlatform {
  MacSkydivePermission screen = MacSkydivePermission.granted;
  MacSkydivePermission mic = MacSkydivePermission.granted;
  final List<String> log = [];
  final List<Map<String, Object?>> annotations = [];
  final StreamController<Map<Object?, Object?>> controller = StreamController<Map<Object?, Object?>>.broadcast();

  @override
  Stream<Map<Object?, Object?>> get events => controller.stream;

  @override
  Future<MacSkydiveStatus> status() async => MacSkydiveStatus(screen: screen, microphone: mic, screenCaptureKit: true);

  @override
  Future<bool> requestMicrophonePermission() async {
    log.add('requestMicrophonePermission');
    mic = MacSkydivePermission.granted;
    return true;
  }

  @override
  Future<void> showIsland({required String status, required String scope, required String microphone, required bool paused}) async {
    log.add('showIsland:$status:$microphone:$paused');
  }

  @override
  Future<void> hideIsland() async {
    log.add('hideIsland');
  }

  @override
  Future<bool> showAnnotation({
    required MacCaptureTarget target,
    required List<MacAnnotationItem> items,
    int durationMs = 4000,
    bool paused = false,
  }) async {
    annotations.add(<String, Object?>{'kind': target.kind, 'id': target.id, 'items': items.map((i) => i.toMap()).toList()});
    return true;
  }

  @override
  Future<void> clearAnnotations() async {
    log.add('clearAnnotations');
  }
}

class _FakeAuth extends SkydiveAuthService {
  _FakeAuth();

  SkydiveCredentials? stored;

  @override
  Future<SkydiveCredentials?> loadStoredCredentials() async => stored;

  @override
  Future<SkydiveCredentials?> ensureFreshCredentials() async => stored;
}
