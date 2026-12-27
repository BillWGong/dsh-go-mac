// Skydive for Mac — platform abstraction over the native macOS layer
// (`MacSkydive.swift`, channel `dsh/phone/skydive`).
//
// Everything here is explicit user action: nothing captures the screen or the
// microphone until a person presses a button, nothing is recorded to disk except
// a temporary preview frame that is deleted when closed, and nothing is sent to
// DSH Insights. Live sessions are driven from Dart (`skydive_session.dart`):
// screen video, microphone audio and the `skydive_v1` DataChannel go through
// flutter_webrtc, while this channel provides permissions, capture targets,
// the native Live Island and the click-through annotation overlay.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const macSkydiveChannel = 'dsh/phone/skydive';
const macSkydiveEventsChannel = 'dsh/phone/skydive/events';

class MacSkydiveException implements Exception {
  const MacSkydiveException(this.code, this.message);

  final String code;
  final String message;

  bool get serviceUnavailable => code == 'skydive_service_unavailable';

  @override
  String toString() => 'MacSkydiveException($code): $message';
}

enum MacSkydivePermission { notDetermined, granted, denied, restricted }

MacSkydivePermission _permission(Object? raw) => switch (raw) {
  'granted' || 'authorized' => MacSkydivePermission.granted,
  'notDetermined' => MacSkydivePermission.notDetermined,
  'restricted' => MacSkydivePermission.restricted,
  _ => MacSkydivePermission.denied,
};

class MacSkydiveStatus {
  const MacSkydiveStatus({
    required this.screen,
    required this.microphone,
    required this.screenCaptureKit,
    this.cloudAvailable = false,
    this.reason = 'skydive_service_unavailable',
  });

  final MacSkydivePermission screen;
  final MacSkydivePermission microphone;
  final bool screenCaptureKit;

  /// Always false on this build: no authorized realtime service for a macOS client.
  final bool cloudAvailable;
  final String reason;

  static MacSkydiveStatus fromMap(Map<Object?, Object?> map) => MacSkydiveStatus(
    screen: _permission(map['screenPermission']),
    microphone: _permission(map['microphonePermission']),
    screenCaptureKit: map['screenCaptureKit'] == true,
    cloudAvailable: map['cloudAvailable'] == true,
    reason: map['reason'] as String? ?? 'skydive_service_unavailable',
  );
}

class MacCaptureTarget {
  const MacCaptureTarget({
    required this.kind,
    required this.id,
    required this.title,
    this.app = '',
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.scale = 1,
  });

  /// `display` or `window`.
  final String kind;
  final String id;
  final String title;
  final String app;
  final double x, y, width, height, scale;

  String get label => kind == 'display' ? '显示器 · $title (${width.toInt()}×${height.toInt()})' : '$app · ${title.isEmpty ? '窗口' : title}';

  static MacCaptureTarget fromMap(String kind, Map<Object?, Object?> map) => MacCaptureTarget(
    kind: kind,
    id: '${map['id'] ?? ''}',
    title: '${map['title'] ?? map['name'] ?? ''}',
    app: '${map['app'] ?? ''}',
    x: (map['x'] as num?)?.toDouble() ?? 0,
    y: (map['y'] as num?)?.toDouble() ?? 0,
    width: (map['width'] as num?)?.toDouble() ?? 0,
    height: (map['height'] as num?)?.toDouble() ?? 0,
    scale: (map['scale'] as num?)?.toDouble() ?? 1,
  );
}

class MacCaptureSnapshot {
  const MacCaptureSnapshot({required this.path, required this.width, required this.height, required this.bytes});

  final String path;
  final int width;
  final int height;
  final int bytes;

  static MacCaptureSnapshot fromMap(Map<Object?, Object?> map) => MacCaptureSnapshot(
    path: '${map['path'] ?? ''}',
    width: (map['width'] as num?)?.toInt() ?? 0,
    height: (map['height'] as num?)?.toInt() ?? 0,
    bytes: (map['bytes'] as num?)?.toInt() ?? 0,
  );
}

/// One visual guidance item, normalized (0..1) inside the shared target frame.
class MacAnnotationItem {
  const MacAnnotationItem.rect({required this.x, required this.y, required this.w, required this.h})
    : kind = 'rect',
      text = '',
      points = const [];
  const MacAnnotationItem.circle({required this.x, required this.y, required this.w, required this.h})
    : kind = 'circle',
      text = '',
      points = const [];
  const MacAnnotationItem.arrow({required this.x, required this.y, required this.w, required this.h})
    : kind = 'arrow',
      text = '',
      points = const [];
  const MacAnnotationItem.text({required this.x, required this.y, required this.text})
    : kind = 'text',
      w = 0,
      h = 0,
      points = const [];
  const MacAnnotationItem.polyline({required this.points})
    : kind = 'polyline',
      x = 0,
      y = 0,
      w = 0,
      h = 0,
      text = '';

  final String kind;
  final double x, y, w, h;
  final String text;

  /// Normalized `[x, y]` pairs for freehand strokes (`polyline`).
  final List<List<double>> points;

  Map<String, Object?> toMap() => {
    'kind': kind,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'text': text,
    if (points.isNotEmpty) 'points': points,
  };
}

class MacCaptureTargets {
  const MacCaptureTargets({required this.displays, required this.windows});

  final List<MacCaptureTarget> displays;
  final List<MacCaptureTarget> windows;
}

class MacSkydivePlatform {
  MacSkydivePlatform({MethodChannel? methods, Stream<Map<Object?, Object?>>? events})
    : _methods = methods ?? const MethodChannel(macSkydiveChannel),
      _events = events;

  final MethodChannel _methods;
  final Stream<Map<Object?, Object?>>? _events;

  Stream<Map<Object?, Object?>> get events {
    final provided = _events;
    if (provided != null) return provided;
    return const EventChannel(macSkydiveEventsChannel).receiveBroadcastStream().map((e) => e is Map ? e.cast<Object?, Object?>() : const <Object?, Object?>{});
  }

  Future<Map<Object?, Object?>> _call(String method, [Map<String, Object?>? args]) async {
    try {
      final raw = await _methods.invokeMethod<Object?>(method, args);
      return raw is Map ? raw.cast<Object?, Object?>() : const {};
    } on PlatformException catch (e) {
      throw MacSkydiveException(e.code, e.message ?? '');
    } on MissingPluginException {
      throw const MacSkydiveException('unavailable', 'macOS Skydive layer is not attached');
    }
  }

  Future<MacSkydiveStatus> status() async => MacSkydiveStatus.fromMap(await _call('status'));

  Future<bool> requestScreenPermission() async => (await _call('requestScreenPermission'))['granted'] == true;

  Future<bool> requestMicrophonePermission() async => (await _call('requestMicrophonePermission'))['granted'] == true;

  Future<MacCaptureTargets> listCaptureTargets() async {
    final map = await _call('listCaptureTargets');
    return MacCaptureTargets(
      displays: [
        for (final item in (map['displays'] as List? ?? const []))
          if (item is Map) MacCaptureTarget.fromMap('display', item.cast<Object?, Object?>()),
      ],
      windows: [
        for (final item in (map['windows'] as List? ?? const []))
          if (item is Map) MacCaptureTarget.fromMap('window', item.cast<Object?, Object?>()),
      ],
    );
  }

  Future<MacCaptureSnapshot> captureSnapshot(MacCaptureTarget target) async {
    final map = await _call('captureSnapshot', {'kind': target.kind, 'id': target.id});
    final snapshot = MacCaptureSnapshot.fromMap(map);
    if (snapshot.path.isEmpty) {
      throw const MacSkydiveException('capture_failed', 'No preview frame was returned');
    }
    return snapshot;
  }

  Future<void> deleteSnapshot(String path) async {
    await _call('deleteSnapshot', {'path': path});
  }

  /// One short microphone measurement; the native engine is stopped in the same call.
  Future<double?> measureMicLevel() async {
    final map = await _call('measureMicLevel');
    if (map['measured'] != true) return null;
    return (map['level'] as num?)?.toDouble() ?? 0;
  }

  Future<void> showIsland({required String status, required String scope, required String microphone, required bool paused}) async {
    await _call('showIsland', {'status': status, 'scope': scope, 'microphone': microphone, 'paused': paused});
  }

  Future<void> hideIsland() async {
    await _call('hideIsland');
  }

  Future<bool> showAnnotation({
    required MacCaptureTarget target,
    required List<MacAnnotationItem> items,
    int durationMs = 4000,
    bool paused = false,
  }) async {
    final map = await _call('showAnnotation', {
      'kind': target.kind,
      'id': target.id,
      'items': items.map((i) => i.toMap()).toList(),
      'durationMs': durationMs,
      'paused': paused,
    });
    return map.isNotEmpty;
  }

  Future<void> clearAnnotations() async {
    await _call('clearAnnotations');
  }

  /// Legacy native entry point. Live media is owned by the Dart
  /// `SkydiveLiveSession` (flutter_webrtc); the native layer keeps refusing
  /// this call so nothing can fake a session in Swift.
  Future<void> startSession() async {
    await _call('startSession');
  }

  Future<void> stopSession() async {
    await _call('stopSession');
  }
}

final macSkydivePlatformProvider = Provider<MacSkydivePlatform>((ref) => MacSkydivePlatform());
