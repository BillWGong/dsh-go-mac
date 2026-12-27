// Skydive for Mac: platform wrapper and page tests. No real screen or mic is
// touched: the native channel is mocked. They lock in default-off behaviour,
// permission denial, honest service-unavailable failure and the payload sent
// to the native annotation overlay.

import 'dart:async';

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
          };
        case 'requestScreenPermission':
          return {'granted': screenGranted, 'status': screenGranted ? 'granted' : 'denied'};
        case 'requestMicrophonePermission':
          return {'granted': true, 'status': 'authorized'};
        case 'listCaptureTargets':
          return {
            'displays': [
              {'id': '1', 'name': 'Built-in', 'x': 0, 'y': 0, 'width': 1512, 'height': 982, 'scale': 2},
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

  test('status is parsed and stays unavailable for cloud sessions', () async {
    final platform = MacSkydivePlatform();
    final status = await platform.status();
    expect(status.screen, MacSkydivePermission.denied);
    expect(status.microphone, MacSkydivePermission.notDetermined);
    expect(status.screenCaptureKit, isTrue);
    expect(status.cloudAvailable, isFalse);
    expect(calls.map((c) => c.method), ['status']);
  });

  test('denied screen permission is reported without capturing anything', () async {
    final platform = MacSkydivePlatform();
    expect(await platform.requestScreenPermission(), isFalse);
    expect(calls.map((c) => c.method), ['requestScreenPermission']);
    expect(calls.any((c) => c.method == 'captureSnapshot'), isFalse);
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
    await tester.pumpWidget(
      ProviderScope(
        overrides: [macSkydivePlatformProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: MacSkydivePage())),
      ),
    );
    await tester.pumpAndSettle();
    expect(fake.log, ['status']);
    expect(find.byKey(const ValueKey('skydive-start')), findsOneWidget);
    expect(find.textContaining('未按下按钮不会开始任何采集'), findsWidgets);
  });

  testWidgets('page buttons drive the platform and never show fake success', (tester) async {
    final fake = _FakePlatform(screenGranted: true, micGranted: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [macSkydivePlatformProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: MacSkydivePage())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新显示器与窗口'));
    await tester.pumpAndSettle();
    expect(fake.log, contains('listCaptureTargets'));

    await tester.tap(find.textContaining('Built-in'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skydive-preview')));
    await tester.pumpAndSettle();
    expect(fake.log, contains('captureSnapshot'));

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('skydive-start')),
      240,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('skydive-start')));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    expect(find.textContaining('请先使用 ChatGPT 登录'), findsOneWidget);
    expect(fake.log, isNot(contains('startSession')));
  });
}

class _FakePlatform extends MacSkydivePlatform {
  _FakePlatform({this.screenGranted = false, this.micGranted = false});

  final bool screenGranted;
  final bool micGranted;
  final List<String> log = [];

  @override
  Stream<Map<Object?, Object?>> get events => const Stream.empty();

  @override
  Future<MacSkydiveStatus> status() async {
    log.add('status');
    return MacSkydiveStatus(
      screen: screenGranted ? MacSkydivePermission.granted : MacSkydivePermission.denied,
      microphone: micGranted ? MacSkydivePermission.granted : MacSkydivePermission.notDetermined,
      screenCaptureKit: true,
    );
  }

  @override
  Future<bool> requestScreenPermission() async {
    log.add('requestScreenPermission');
    return screenGranted;
  }

  @override
  Future<bool> requestMicrophonePermission() async {
    log.add('requestMicrophonePermission');
    return micGranted;
  }

  @override
  Future<MacCaptureTargets> listCaptureTargets() async {
    log.add('listCaptureTargets');
    return const MacCaptureTargets(
      displays: [MacCaptureTarget(kind: 'display', id: '1', title: 'Built-in', x: 0, y: 0, width: 1512, height: 982, scale: 2)],
      windows: [],
    );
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

  @override
  Future<void> stopSession() async {
    log.add('stopSession');
  }
}
