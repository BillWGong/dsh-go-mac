// Skydive for Mac: platform wrapper and desktop page tests. No real screen or
// microphone is touched: the native channel is mocked. They lock in default-off
// behaviour, permission recovery (the nested-busy regression), target refresh,
// diagnostics, and the payload sent to the native annotation overlay.

import 'dart:async';

import 'package:dsh_app/macos/skydive_feature.dart';
import 'package:dsh_app/macos/skydive_mac.dart';
import 'package:dsh_app/macos/skydive_mac_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(macSkydiveChannel);
  final calls = <MethodCall>[];
  var screenGranted = false;

  setUp(() {
    calls.clear();
    screenGranted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'status':
          return {
            'platform': 'macos',
            'ready': false,
            'active': false,
            'cloudAvailable': false,
            'reason': 'skydive_service_unavailable',
            'screenPermission': screenGranted ? 'granted' : 'denied',
            'microphonePermission': 'notDetermined',
            'screenCaptureKit': true,
            'bundleId': 'io.github.billwgong.dshgomac',
            'appPath': '/Applications/DSH Go Mac.app',
            'cdhash': 'abc123',
            'version': '2.4.0 (5)',
            'osVersion': 'macOS 27.3',
          };
        case 'requestScreenPermission':
          return {'granted': screenGranted, 'status': screenGranted ? 'granted' : 'denied'};
        case 'probeScreenCapture':
          return {
            'ok': screenGranted,
            'supported': true,
            'preflight': screenGranted,
            if (!screenGranted) 'errorDomain': 'SCStreamErrorDomain',
            if (!screenGranted) 'errorCode': -3801,
            if (!screenGranted) 'errorMessage': 'The user declined TCCs',
          };
        case 'requestMicrophonePermission':
          return {'granted': true, 'status': 'authorized'};
        case 'listCaptureTargets':
          return {
            'displays': [
              {'id': '1', 'name': 'Display 1', 'x': 0, 'y': 0, 'width': 1512, 'height': 982, 'scale': 2},
            ],
            'windows': [
              {'id': '42', 'title': 'Report', 'app': 'Pages', 'x': 10, 'y': 20, 'width': 800, 'height': 600, 'scale': 1},
            ],
          };
        case 'captureSnapshot':
          return {'path': '/tmp/skydive-snapshot-test.png', 'width': 1280, 'height': 800, 'bytes': 4321};
        case 'deleteSnapshot':
          return true;
        case 'measureMicLevel':
          return {'level': 0.25, 'measured': true};
        case 'showAnnotation':
          return true;
        case 'clearAnnotations':
        case 'showIsland':
        case 'hideIsland':
        case 'stopSession':
          return true;
        case 'startSession':
          throw PlatformException(code: 'skydive_service_unavailable', message: 'unavailable');
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('status is parsed with bundle identity diagnostics', () async {
    final platform = MacSkydivePlatform();
    final status = await platform.status();
    expect(status.screen, MacSkydivePermission.denied);
    expect(status.microphone, MacSkydivePermission.notDetermined);
    expect(status.screenCaptureKit, isTrue);
    expect(status.cloudAvailable, isFalse);
    expect(status.bundleId, 'io.github.billwgong.dshgomac');
    expect(status.cdhash, 'abc123');
    expect(calls.map((c) => c.method), ['status']);
  });

  test('unknown permission strings map to notDetermined, never to denied', () {
    final status = MacSkydiveStatus.fromMap(const <Object?, Object?>{'screenPermission': 'unknown'});
    expect(status.screen, MacSkydivePermission.notDetermined);
  });

  test('denied screen permission is reported without capturing anything', () async {
    final platform = MacSkydivePlatform();
    expect(await platform.requestScreenPermission(), isFalse);
    expect(calls.map((c) => c.method), ['requestScreenPermission']);
    expect(calls.any((c) => c.method == 'captureSnapshot'), isFalse);
  });

  test('screen request reports whether a prompt was likely shown', () async {
    final platform = MacSkydivePlatform();
    final req = await platform.requestScreenCapture();
    expect(req.granted, isFalse);
  });

  test('capture targets map displays and windows with coordinates and scale', () async {
    final platform = MacSkydivePlatform();
    final targets = await platform.listCaptureTargets();
    expect(targets.displays.single.label, contains('1512'));
    expect(targets.displays.single.scale, 2);
    expect(targets.windows.single.app, 'Pages');
    expect(targets.windows.single.width, 800);
  });

  test('a preview snapshot is returned with dimensions and its temp file can be deleted', () async {
    final platform = MacSkydivePlatform();
    final target = const MacCaptureTarget(kind: 'window', id: '42', title: 'Report', x: 0, y: 0, width: 800, height: 600);
    final snap = await platform.captureSnapshot(target);
    expect(snap.path, '/tmp/skydive-snapshot-test.png');
    expect(snap.width, 1280);
    await platform.deleteSnapshot(snap.path);
    expect(calls.last.method, 'deleteSnapshot');
    expect((calls.last.arguments as Map)['path'], snap.path);
  });

  test('mic level measurement returns the measured value', () async {
    final platform = MacSkydivePlatform();
    expect(await platform.measureMicLevel(), 0.25);
    expect(calls.single.method, 'measureMicLevel');
  });

  test('native errors keep their structured diagnostics', () async {
    final platform = MacSkydivePlatform();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'capture_list_failed',
        message: 'ScreenCaptureKit could not list content.',
        details: {'domain': 'SCStreamErrorDomain', 'code': -3801, 'preflight': false},
      );
    });
    try {
      await platform.listCaptureTargets();
      fail('expected MacSkydiveException');
    } on MacSkydiveException catch (e) {
      expect(e.diagnostic, 'capture_list_failed (SCStreamErrorDomain -3801)');
      expect(e.details['preflight'], isFalse);
    }
  });

  test('startSession surfaces the honest service-unavailable failure', () async {
    final platform = MacSkydivePlatform();
    await expectLater(
      platform.startSession(),
      throwsA(isA<MacSkydiveException>().having((e) => e.serviceUnavailable, 'serviceUnavailable', isTrue)),
    );
  });

  test('annotation request carries the target and normalized items', () async {
    final platform = MacSkydivePlatform();
    final target = const MacCaptureTarget(kind: 'display', id: '1', title: 'Built-in', x: 0, y: 0, width: 1512, height: 982);
    await platform.showAnnotation(
      target: target,
      paused: true,
      items: const [MacAnnotationItem.rect(x: 0.1, y: 0.2, w: 0.3, h: 0.2), MacAnnotationItem.text(x: 0.4, y: 0.5, text: 'hi')],
    );
    final args = (calls.single.arguments as Map).cast<String, Object?>();
    expect(calls.single.method, 'showAnnotation');
    expect(args['kind'], 'display');
    expect(args['id'], '1');
    expect(args['paused'], true);
    final items = args['items'] as List;
    expect((items.first as Map)['kind'], 'rect');
    expect((items.last as Map)['text'], 'hi');
  });

  testWidgets('page is default-off: opening it only reads status', (tester) async {
    final fake = _FakePlatform();
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    expect(fake.log, ['status']);
    expect(find.byKey(const ValueKey('skydive-start')), findsOneWidget);
    expect(find.textContaining('使用 ChatGPT 登录'), findsWidgets);
    expect(find.byKey(const ValueKey('skydive-screen-status')), findsOneWidget);
  });

  testWidgets('allowing screen recording updates the page in place and lists targets (nested-busy regression)', (tester) async {
    final fake = _FakePlatform();
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    expect(fake.screen, MacSkydivePermission.denied);

    await tester.tap(find.byKey(const ValueKey('skydive-screen-status-allow')));
    await tester.pumpAndSettle();

    // Status refreshed inside the same action (previously skipped by the busy lock).
    expect(fake.screen, MacSkydivePermission.granted);
    expect(find.text('已授权'), findsWidgets);
    // Targets were enumerated automatically once permission arrived.
    expect(fake.log, contains('listCaptureTargets'));
    expect(find.byKey(const ValueKey('skydive-target-display-1')), findsOneWidget);
  });

  testWidgets('allowing the microphone updates its status in place', (tester) async {
    final fake = _FakePlatform();
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skydive-mic-status-allow')));
    await tester.pumpAndSettle();
    expect(fake.log, contains('requestMicrophonePermission'));
    expect(find.text('已授权'), findsWidgets);
  });

  testWidgets('refresh stays tappable without permission and explains how to recover', (tester) async {
    final fake = _FakePlatform();
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();

    final refresh = find.byKey(const ValueKey('skydive-refresh-targets'));
    expect(tester.widget<OutlinedButton>(refresh).onPressed, isNotNull);
    await tester.tap(refresh);
    await tester.pumpAndSettle();

    expect(fake.log, contains('probeScreenCapture'));
    expect(find.textContaining('需要屏幕录制权限'), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-targets-retry')), findsOneWidget);
    // Loading never sticks.
    expect(tester.widget<OutlinedButton>(refresh).onPressed, isNotNull);
  });

  testWidgets('refresh failure keeps diagnostics and a retry succeeds', (tester) async {
    final fake = _FakePlatform(granted: true)..failListOnce = true;
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    expect(find.textContaining('刷新显示器与窗口失败'), findsOneWidget);
    expect(find.textContaining('capture_list_failed'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('skydive-targets-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('skydive-target-display-1')), findsOneWidget);
  });

  testWidgets('selecting a target captures a preview; a vanished target clears the selection', (tester) async {
    final fake = _FakePlatform(granted: true);
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skydive-target-display-1')));
    await tester.pumpAndSettle();
    expect(fake.log, contains('captureSnapshot'));
    expect(find.byKey(const ValueKey('skydive-preview-image')), findsOneWidget);
    expect(find.textContaining('将共享'), findsOneWidget);

    // Display unplugged: next listing no longer contains display 1.
    fake.displays.clear();
    await tester.tap(find.byKey(const ValueKey('skydive-refresh-targets')));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未选择共享目标'), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-preview-image')), findsNothing);
  });

  testWidgets('advanced diagnostics are collapsed by default and show identity when opened', (tester) async {
    final fake = _FakePlatform(granted: true);
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    expect(find.textContaining('cdhash'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('skydive-advanced-toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('cdhash: abc123'), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-mic-level')), findsOneWidget);
  });

  testWidgets('host opens a desktop-sized dialog (no IntrinsicWidth collapse)', (tester) async {
    debugSkydiveEnabled = true;
    addTearDown(() => debugSkydiveEnabled = false);
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _FakePlatform(granted: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [macSkydivePlatformProvider.overrideWithValue(fake)],
        // Mirror the app theme's 560pt dialog cap: the desktop sheet must
        // override it rather than collapse to a single column.
        child: MaterialApp(
          theme: ThemeData(
            dialogTheme: const DialogThemeData(constraints: BoxConstraints(minWidth: 280, maxWidth: 560)),
          ),
          home: MacSkydiveHost(child: const _Opener()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final size = tester.getSize(find.byType(MacSkydivePage));
    expect(size.width, 940);
    expect(size.height, 680);
    expect(tester.takeException(), isNull);
    // Wide layout: the preview pane and the primary action sit beside the left column.
    expect(find.byKey(const ValueKey('skydive-start')), findsOneWidget);
  });

  testWidgets('narrow layout still shows permissions, target and primary action', (tester) async {
    final fake = _FakePlatform(granted: true);
    tester.view.physicalSize = const Size(520, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(fake));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('skydive-refresh-targets')), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-target-display-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-start')), findsOneWidget);
  });
}

Widget _app(MacSkydivePlatform fake) => ProviderScope(
  overrides: [macSkydivePlatformProvider.overrideWithValue(fake)],
  child: const MaterialApp(home: Scaffold(body: MacSkydivePage())),
);

class _Opener extends ConsumerWidget {
  const _Opener();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => ref.read(macSkydiveRequestProvider.notifier).open(),
        child: const Text('open'),
      ),
    ),
  );
}

class _FakePlatform extends MacSkydivePlatform {
  _FakePlatform({bool granted = false})
    : screen = granted ? MacSkydivePermission.granted : MacSkydivePermission.denied,
      mic = granted ? MacSkydivePermission.granted : MacSkydivePermission.notDetermined;

  MacSkydivePermission screen;
  MacSkydivePermission mic;
  bool failListOnce = false;
  final List<String> log = [];
  final List<Map<String, Object?>> annotations = [];
  final List<MacCaptureTarget> displays = [
    const MacCaptureTarget(kind: 'display', id: '1', title: 'Display 1', x: 0, y: 0, width: 1512, height: 982, scale: 2),
  ];
  final List<MacCaptureTarget> windows = [
    const MacCaptureTarget(kind: 'window', id: '42', title: 'Report', app: 'Pages', x: 10, y: 20, width: 800, height: 600),
  ];
  final StreamController<Map<Object?, Object?>> controller = StreamController<Map<Object?, Object?>>.broadcast();

  @override
  Stream<Map<Object?, Object?>> get events => controller.stream;

  @override
  Future<MacSkydiveStatus> status() async {
    log.add('status');
    return MacSkydiveStatus(
      screen: screen,
      microphone: mic,
      screenCaptureKit: true,
      bundleId: 'io.github.billwgong.dshgomac',
      appPath: '/Applications/DSH Go Mac.app',
      cdhash: 'abc123',
      version: '2.4.0 (5)',
      osVersion: 'macOS 27.3',
    );
  }

  @override
  Future<bool> requestScreenPermission() async {
    log.add('requestScreenPermission');
    screen = MacSkydivePermission.granted;
    return true;
  }

  @override
  Future<MacScreenPermissionRequest> requestScreenCapture() async {
    log.add('requestScreenCapture');
    screen = MacSkydivePermission.granted;
    return const MacScreenPermissionRequest(granted: true);
  }

  @override
  Future<MacScreenProbe> probeScreenCapture() async {
    log.add('probeScreenCapture');
    final ok = screen == MacSkydivePermission.granted;
    return MacScreenProbe(
      ok: ok,
      supported: true,
      preflight: ok,
      displayCount: ok ? displays.length : 0,
      windowCount: ok ? windows.length : 0,
      errorDomain: ok ? '' : 'SCStreamErrorDomain',
      errorCode: ok ? 0 : -3801,
      errorMessage: ok ? '' : 'The user declined TCCs',
    );
  }

  @override
  Future<bool> requestMicrophonePermission() async {
    log.add('requestMicrophonePermission');
    mic = MacSkydivePermission.granted;
    return true;
  }

  @override
  Future<MacCaptureTargets> listCaptureTargets() async {
    log.add('listCaptureTargets');
    if (failListOnce) {
      failListOnce = false;
      throw const MacSkydiveException(
        'capture_list_failed',
        'ScreenCaptureKit could not list content.',
        details: {'domain': 'SCStreamErrorDomain', 'code': -3801, 'preflight': true},
      );
    }
    if (screen != MacSkydivePermission.granted) {
      throw const MacSkydiveException('screen_permission_required', 'permission required');
    }
    return MacCaptureTargets(displays: List.of(displays), windows: List.of(windows));
  }

  @override
  Future<MacCaptureSnapshot> captureSnapshot(MacCaptureTarget target) async {
    log.add('captureSnapshot');
    return const MacCaptureSnapshot(path: '/tmp/skydive-snapshot-test.png', width: 1280, height: 800, bytes: 4321);
  }

  @override
  Future<void> deleteSnapshot(String path) async {
    log.add('deleteSnapshot');
  }

  @override
  Future<double?> measureMicLevel() async {
    log.add('measureMicLevel');
    return 0.2;
  }

  @override
  Future<void> showIsland({required String status, required String scope, required String microphone, required bool paused}) async {
    log.add('showIsland');
  }

  @override
  Future<void> hideIsland() async {
    log.add('hideIsland');
  }

  @override
  Future<bool> showAnnotation({required MacCaptureTarget target, required List<MacAnnotationItem> items, int durationMs = 4000, bool paused = false}) async {
    log.add('showAnnotation');
    return true;
  }

  @override
  Future<void> clearAnnotations() async {
    log.add('clearAnnotations');
  }

  @override
  Future<void> startSession() async {
    log.add('startSession');
    throw const MacSkydiveException('skydive_service_unavailable', 'unavailable');
  }
}
