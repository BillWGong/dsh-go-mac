// Skydive for Mac — real-time cloud session (Dart side).
//
// Auth reuses the upstream ChatGPT OAuth 2.0 PKCE flow (`skydive_auth.dart`,
// official authorize page + loopback callback on 127.0.0.1:1455) and stores
// tokens through the app's secure storage. Media uses the bundled
// flutter_webrtc macOS stack (ScreenCaptureKit capture + VideoToolbox H.264 +
// AVAudioEngine) with the upstream session handshake:
//
//   POST https://chatgpt.com/realtime/sd   (Bearer access token)
//   {session: {type: skydive, model, computer: {platform: macos, ...}},
//    transport: {type: webrtc, sdp: <offer>}}
//
// Everything is explicit user action: nothing captures the screen or the
// microphone until the person presses "start", and stopping releases every
// track, peer connection and overlay. Nothing is recorded to disk or sent to
// DSH Insights.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:url_launcher/url_launcher.dart';

import '../phone/skydive/skydive_auth.dart';
import 'skydive_mac.dart';

const String skydiveHandshakeUrl = 'https://chatgpt.com/realtime/sd';

enum SkydiveLivePhase { idle, signingIn, connecting, connected, error }

class SkydiveLiveCaption {
  const SkydiveLiveCaption(this.role, this.text);

  /// `you` | `ai` | `system`
  final String role;
  final String text;
}

class SkydiveLiveSession extends ChangeNotifier {
  SkydiveLiveSession({SkydiveAuthService? auth, MacSkydivePlatform? platform})
    : _auth = auth ?? SkydiveAuthService(clientFactory: _proxiedClient),
      _platform = platform ?? MacSkydivePlatform();

  final SkydiveAuthService _auth;
  final MacSkydivePlatform _platform;

  SkydiveLivePhase _phase = SkydiveLivePhase.idle;
  String? _status;
  String? _error;
  SkydiveCredentials? _creds;
  bool _muted = false;
  bool _videoPaused = false;
  String? _sessionId;
  String? _liveCaption;
  final List<SkydiveLiveCaption> _captions = <SkydiveLiveCaption>[];
  bool _annotationsVisible = false;
  int _annotationCount = 0;

  SkydiveLivePhase get phase => _phase;
  String? get status => _status;
  String? get error => _error;
  SkydiveCredentials? get creds => _creds;
  bool get signedIn => _creds != null;
  bool get muted => _muted;
  bool get videoPaused => _videoPaused;
  String? get sessionId => _sessionId;
  String? get liveCaption => _liveCaption;
  List<SkydiveLiveCaption> get captions => List.unmodifiable(_captions);
  bool get annotationsVisible => _annotationsVisible;
  int get annotationCount => _annotationCount;

  RTCPeerConnection? _pc;
  RTCDataChannel? _dc;
  MediaStream? _display;
  MediaStream? _mic;
  MediaStreamTrack? _videoTrack;
  MediaStreamTrack? _micTrack;
  RTCRtpSender? _videoSender;
  MediaStreamTrack? _remoteAudio;
  MacCaptureTarget? _target;
  Timer? _restoreVolumeTimer;
  bool _disposed = false;
  String? _authorizeUrl;

  /// Loads stored credentials (if any) without any network call.
  Future<void> init() async {
    try {
      _creds = await _auth.loadStoredCredentials();
    } on Object {
      _creds = null;
    }
    _safeNotify();
  }

  Future<void> signIn() async {
    if (_phase == SkydiveLivePhase.signingIn || _phase == SkydiveLivePhase.connecting) return;
    _error = null;
    _status = null;
    _phase = SkydiveLivePhase.signingIn;
    _safeNotify();
    SkydiveLoginHandle? handle;
    try {
      handle = await _auth.startBrowserLogin();
      final server = handle.server;
      if (server == null) {
        throw SkydiveAuthException('callback_unavailable', handle.serverError ?? '本地回调端口 1455 不可用');
      }
      if (!handle.browserLaunched) {
        throw const SkydiveAuthException('browser_unavailable', '无法打开系统浏览器');
      }
      _authorizeUrl = handle.session.authorizeUrl;
      _status = '请在浏览器中选择账号并授权（等待回调）…';
      _safeNotify();
      final callback = await server.future.timeout(const Duration(minutes: 6));
      _creds = await _auth.exchangeCode(code: callback.code, codeVerifier: handle.session.codeVerifier);
      _phase = SkydiveLivePhase.idle;
      _status = 'ChatGPT 已登录（${_creds!.planLabel}）';
    } on SkydiveAuthException catch (e) {
      _phase = SkydiveLivePhase.error;
      _error = e.message;
    } on Object catch (e) {
      _phase = SkydiveLivePhase.error;
      _error = '登录失败：${e.runtimeType}';
    } finally {
      await handle?.server?.close().catchError((_) {});
      _safeNotify();
    }
  }

  /// Re-opens the official authorize page while a sign-in is waiting for the browser.
  Future<void> reopenBrowser() async {
    final url = _authorizeUrl;
    if (url == null) return;
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } on Object {
      // The person can still finish in the tab that is already open.
    }
  }

  Future<void> signOut() async {
    await stop(notice: null);
    await _auth.logout().catchError((_) {});
    _creds = null;
    _status = '已退出 ChatGPT';
    _error = null;
    _phase = SkydiveLivePhase.idle;
    _safeNotify();
  }

  /// Starts a real live session: display video + microphone audio + `skydive_v1` DataChannel.
  Future<void> start({required MacCaptureTarget? target, int fps = 15}) async {
    if (_phase == SkydiveLivePhase.connecting || _phase == SkydiveLivePhase.connected) return;
    _error = null;
    if (target == null) {
      _phase = SkydiveLivePhase.error;
      _error = '请先在第 2 步选择一个「显示器」，再开始实时会话。';
      _safeNotify();
      return;
    }
    if (target.kind != 'display') {
      _phase = SkydiveLivePhase.error;
      _error = '实时会话目前需要共享整个显示器：请在第 2 步选择「显示器」（窗口级共享暂未支持）。';
      _safeNotify();
      return;
    }
    _phase = SkydiveLivePhase.connecting;
    _status = '正在登录状态检查…';
    _safeNotify();
    try {
      final creds = await _auth.ensureFreshCredentials();
      if (creds == null) {
        throw const SkydiveAuthException('not_signed_in', '请先使用 ChatGPT 登录');
      }
      _creds = creds;
      if (!creds.isPaidPlan) {
        throw SkydiveAuthException('plan_unsupported', '当前 ChatGPT 套餐（${creds.planLabel}）不支持 Skydive');
      }
      _target = target;
      _status = '正在请求屏幕与麦克风…';
      _safeNotify();

      final pc = await createPeerConnection(<String, dynamic>{
        'iceServers': <Map<String, dynamic>>[],
        'sdpSemantics': 'unified-plan',
      });
      _pc = pc;
      pc.onTrack = (RTCTrackEvent e) {
        if (e.track.kind == 'audio') {
          _remoteAudio = e.track;
        }
      };
      pc.onConnectionState = (RTCPeerConnectionState s) {
        if (_phase == SkydiveLivePhase.connected && (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected || s == RTCPeerConnectionState.RTCPeerConnectionStateFailed || s == RTCPeerConnectionState.RTCPeerConnectionStateClosed)) {
          unawaited(stop(notice: '连接已断开（${s.name}），所有采集已停止。'));
        }
      };

      final display = await navigator.mediaDevices.getDisplayMedia(<String, dynamic>{
        'video': <String, dynamic>{
          'deviceId': <String, dynamic>{'exact': target.id},
          'mandatory': <String, dynamic>{'frameRate': fps},
        },
        'audio': false,
      });
      _display = display;
      final videoTrack = display.getVideoTracks().first;
      _videoTrack = videoTrack;
      _videoSender = await pc.addTrack(videoTrack, display);

      final mic = await navigator.mediaDevices.getUserMedia(<String, dynamic>{'audio': true, 'video': false});
      _mic = mic;
      final micTrack = mic.getAudioTracks().first;
      _micTrack = micTrack;
      await pc.addTrack(micTrack, mic);

      final dc = await pc.createDataChannel('skydive_v1', RTCDataChannelInit()..ordered = true);
      _dc = dc;
      dc.onMessage = (RTCDataChannelMessage message) {
        if (!message.isBinary) _onServerEvent(message.text);
      };

      final offer = await pc.createOffer(<String, dynamic>{'offerToReceiveAudio': true, 'offerToReceiveVideo': true});
      await pc.setLocalDescription(offer);
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (DateTime.now().isBefore(deadline)) {
        final state = await pc.getIceGatheringState();
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete) break;
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      final local = await pc.getLocalDescription();
      final sdp = local?.sdp ?? '';
      if (sdp.isEmpty) throw StateError('offer SDP empty');

      _status = '正在建立实时会话…';
      _safeNotify();
      final answerSdp = await _handshake(creds.accessToken, sdp);
      await pc.setRemoteDescription(RTCSessionDescription(answerSdp, 'answer'));
      _status = '已连接，等待 AI 就绪…';
      _safeNotify();
      // session.created over the DataChannel flips the phase; fall back after 6s if it arrives late.
      Timer(const Duration(seconds: 6), () {
        if (!_disposed && _phase == SkydiveLivePhase.connecting && _dc != null) {
          _phase = SkydiveLivePhase.connected;
          _status = '实时会话已连接';
          _safeNotify();
        }
      });
    } on SkydiveAuthException catch (e) {
      await stop(notice: null);
      _phase = SkydiveLivePhase.error;
      _error = e.message;
    } on Object catch (e) {
      await stop(notice: null);
      _phase = SkydiveLivePhase.error;
      _error = '启动会话失败：${_short(e)}';
    }
    _safeNotify();
  }

  Future<String> _handshake(String accessToken, String offerSdp) async {
    final body = <String, Object?>{
      'session': <String, Object?>{
        'type': 'skydive',
        'model': 'sd-fast',
        'computer': <String, Object?>{
          'platform': 'macos',
          'reasoning_effort': 'low',
          'drawing': <String, Object?>{
            'supported': <String>['ink', 'annotations.clear'],
          },
          'previews': <String>['label_text'],
          'timing': <String, Object?>{
            'sleep_mode': 'relative',
            'client_monotonic': true,
            'client_action_freshness': true,
          },
          'command_extensions': <String>['confirm', 'hangup'],
        },
      },
      'transport': <String, Object?>{'type': 'webrtc', 'sdp': offerSdp},
    };
    final client = _proxiedClient();
    try {
      final response = await client
          .post(
            Uri.parse(skydiveHandshakeUrl),
            headers: <String, String>{
              'Authorization': 'Bearer $accessToken',
              'Content-Type': 'application/json',
              'User-Agent': 'DSH-Go/2.4.0 (macOS) SkydiveEvents/1',
              'X-Skydive-Preview': '1',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 401) {
        throw const SkydiveAuthException('unauthorized', 'ChatGPT 登录已过期，请重新登录');
      }
      if (response.statusCode == 403) {
        throw SkydiveAuthException('forbidden', '当前账号无权使用 Skydive（HTTP 403）');
      }
      if (response.statusCode != 201) {
        throw SkydiveAuthException('handshake_http_${response.statusCode}', '服务握手失败（HTTP ${response.statusCode}）');
      }
      final decoded = jsonDecode(response.body);
      final transport = decoded is Map ? decoded['transport'] : null;
      final sdp = transport is Map ? transport['sdp'] : null;
      if (sdp is! String || sdp.isEmpty) {
        throw const SkydiveAuthException('handshake_bad_response', '服务返回的 SDP 无效');
      }
      return sdp;
    } on SkydiveAuthException {
      rethrow;
    } on TimeoutException {
      throw const SkydiveAuthException('handshake_timeout', '服务握手超时，请检查网络');
    } on Object catch (e) {
      throw SkydiveAuthException('handshake_network', '服务握手失败：${_short(e)}');
    } finally {
      client.close();
    }
  }

  // ── DataChannel events ────────────────────────────────────────────────────

  void _onServerEvent(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on Object {
      return;
    }
    if (decoded is! Map) return;
    final type = decoded['type'] is String ? decoded['type'] as String : '';
    switch (type) {
      case 'session.created':
        final session = decoded['session'];
        if (session is Map && session['id'] is String) _sessionId = session['id'] as String;
        _phase = SkydiveLivePhase.connected;
        _status = '实时会话已连接 · AI 正在看屏幕并聆听';
        _safeNotify();
      case 'input.accepted':
        _status = 'AI 已收到你的文字';
        _safeNotify();
      case 'computer.commands':
        _onComputerCommands(decoded);
      case 'computer.label.updated':
        final title = _decodeText(decoded['title']);
        if (title.isNotEmpty) _addCaption('ai', title);
        _safeNotify();
      case 'audio_clear':
        unawaited(_interruptPlayback());
      case 'computer.safety.started':
        _status = 'AI 正在思考…';
        _safeNotify();
      case 'computer.safety.finished':
        final explanation = decoded['explanation'];
        _status = explanation is String && explanation.isNotEmpty ? explanation : 'AI 正在思考…';
        _safeNotify();
      case 'error':
        final nested = decoded['error'];
        final code = decoded['code'] ?? (nested is Map ? nested['code'] : null);
        final message = decoded['message'] ?? (nested is Map ? nested['message'] : null);
        _error = '服务错误：${message is String && message.isNotEmpty ? message : (code ?? 'unknown')}';
        _safeNotify();
      case 'session.closed':
      case 'closed':
        final reason = decoded['reason'] ?? decoded['message'] ?? '会话已结束';
        unawaited(stop(notice: '会话已结束：$reason'));
      case 'telemetry.report':
      case 'telemetry.frame':
        break;
      default:
        break;
    }
  }

  static const Set<String> _previewOps = <String>{'begin', 'delta', 'cancelled', 'cancel'};
  static const Set<String> _drawingKinds = <String>{
    'box', 'rect', 'fill', 'circle', 'arc', 'angle', 'line', 'polyline', 'platter', 'label', 'ink', 'text', 'type',
  };

  void _onComputerCommands(Map<dynamic, dynamic> root) {
    final updates = root['updates'];
    if (updates is! List) return;
    final results = <Map<String, Object?>>[];
    var annotationsChanged = false;
    for (final entry in updates) {
      if (entry is! Map) continue;
      final op = (entry['op'] is String ? entry['op'] as String : '').trim().toLowerCase();
      final commandId = (entry['command_id'] ?? entry['id']) is String ? '${entry['command_id'] ?? entry['id']}' : '';
      if (_previewOps.contains(op)) {
        final preview = _decodeText(entry['preview']);
        final append = _decodeText(entry['append']);
        if (op == 'cancelled' || op == 'cancel') {
          _liveCaption = null;
        } else if (preview.isNotEmpty) {
          _liveCaption = preview;
        } else if (append.isNotEmpty) {
          _liveCaption = ((_liveCaption ?? '') + append).trim();
        }
        continue;
      }
      if (commandId.isEmpty) continue;
      final command = entry['command'] is Map ? entry['command'] as Map : (entry['payload'] is Map ? entry['payload'] as Map : entry);
      final rawType = (command['type'] ?? entry['command_type']) is String ? '${command['type'] ?? entry['command_type']}' : '';
      final kind = rawType.startsWith('computer.') ? rawType.substring('computer.'.length).toLowerCase() : rawType.toLowerCase();
      final text = _commandText(kind, command);
      if (text.isNotEmpty) {
        _liveCaption = null;
        _addCaption('ai', text);
      }
      if (kind == 'annotations.clear' || kind == 'clear') {
        annotationsChanged = true;
        unawaited(_platform.clearAnnotations().catchError((_) {}));
        _annotationsVisible = false;
      } else if (_drawingKinds.contains(kind)) {
        final items = _annotationItems(kind, command, text);
        if (items.isNotEmpty) {
          annotationsChanged = true;
          unawaited(_showAnnotations(items));
        }
      } else if (kind == 'hangup') {
        results.add(<String, Object?>{
          'command_id': commandId,
          'status': 'succeeded',
          'timestamp': DateTime.now().millisecondsSinceEpoch / 1000.0,
        });
        unawaited(_sendCommandResults(results));
        unawaited(stop(notice: 'AI 结束了本次会话。'));
        _safeNotify();
        return;
      } else if (kind == 'confirm') {
        _addCaption('system', 'AI 请求确认（macOS 版不会自动执行系统操作）');
      }
      results.add(<String, Object?>{
        'command_id': commandId,
        'status': 'succeeded',
        'timestamp': DateTime.now().millisecondsSinceEpoch / 1000.0,
      });
    }
    if (results.isNotEmpty) unawaited(_sendCommandResults(results));
    if (annotationsChanged) _safeNotify();
  }

  String _commandText(String kind, Map<dynamic, dynamic> command) {
    for (final key in const <String>['text', 'title', 'label', 'caption']) {
      final v = command[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    final ink = command['ink'];
    if (ink is Map) {
      final t = ink['text'] ?? ink['title'];
      if (t is String && t.trim().isNotEmpty) return t.trim();
    }
    if (kind == 'text' || kind == 'type') return '';
    return '';
  }

  List<MacAnnotationItem> _annotationItems(String kind, Map<dynamic, dynamic> command, String text) {
    double? x;
    double? y;
    double w = 0.06;
    double h = 0.04;
    final at = _point(command['at']) ?? _point(command['position']) ?? _point(command['origin']) ?? _point(command['center']) ?? _point(command['vertex']) ?? _point(command['from']);
    final pointsRaw = command['points'];
    final ink = command['ink'];
    final inkPoints = ink is Map ? ink['points'] : null;
    final pts = _points(pointsRaw ?? inkPoints);
    if (pts.isNotEmpty) {
      var minX = pts.first.$1, maxX = pts.first.$1, minY = pts.first.$2, maxY = pts.first.$2;
      for (final p in pts) {
        if (p.$1 < minX) minX = p.$1;
        if (p.$1 > maxX) maxX = p.$1;
        if (p.$2 < minY) minY = p.$2;
        if (p.$2 > maxY) maxY = p.$2;
      }
      x = minX;
      y = minY;
      w = (maxX - minX).clamp(0.03, 1.0).toDouble();
      h = (maxY - minY).clamp(0.03, 1.0).toDouble();
    } else if (at != null) {
      x = at.$1 - w / 2;
      y = at.$2 - h / 2;
    }
    if (x == null || y == null) {
      if (text.isEmpty) return const <MacAnnotationItem>[];
      x = 0.5 - w / 2;
      y = 0.5 - h / 2;
    }
    x = x.clamp(0.0, 0.96).toDouble();
    y = y.clamp(0.0, 0.96).toDouble();
    final items = <MacAnnotationItem>[];
    if (kind == 'text' || kind == 'type') {
      items.add(MacAnnotationItem.text(x: x, y: y, text: text.isEmpty ? 'AI' : text));
    } else {
      final builder = switch (kind) {
        'circle' || 'arc' => MacAnnotationItem.circle(x: x, y: y, w: w, h: h),
        'line' || 'polyline' || 'angle' => MacAnnotationItem.arrow(x: x, y: y, w: w, h: h),
        _ => MacAnnotationItem.rect(x: x, y: y, w: w, h: h),
      };
      items.add(builder);
      if (text.isNotEmpty) items.add(MacAnnotationItem.text(x: (x + w).clamp(0.0, 0.9).toDouble(), y: (y - 0.05).clamp(0.0, 0.95).toDouble(), text: text));
    }
    return items;
  }

  Future<void> _showAnnotations(List<MacAnnotationItem> items) async {
    final target = _target;
    if (target == null) return;
    try {
      final shown = await _platform.showAnnotation(target: target, items: items, durationMs: 9000);
      _annotationsVisible = shown;
      _annotationCount += 1;
    } on Object {
      // Overlay is best-effort; the session keeps running.
    }
  }

  Future<void> _sendCommandResults(List<Map<String, Object?>> results) async {
    await _sendJson(<String, Object?>{
      'type': 'computer.command.results',
      'event_id': 'event_${_hexId()}',
      'results': results,
    });
  }

  Future<void> _sendJson(Map<String, Object?> payload) async {
    final dc = _dc;
    if (dc == null) return;
    try {
      await dc.send(RTCDataChannelMessage(jsonEncode(payload)));
    } on Object {
      // DataChannel closed mid-flight.
    }
  }

  /// Sends typed text to the AI (`input.text.append`).
  Future<void> sendText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _addCaption('you', trimmed);
    _safeNotify();
    await _sendJson(<String, Object?>{
      'type': 'input.text.append',
      'event_id': 'event_${_hexId()}',
      'submission_id': _hexId(32),
      'text': trimmed,
      'source': 'typed',
    });
  }

  /// Interrupts the AI's current reply: clears local playout and tells the server.
  Future<void> interrupt() async {
    await _sendJson(<String, Object?>{'type': 'audio_clear'});
    await _interruptPlayback();
    _status = '已打断 AI 回复';
    _safeNotify();
  }

  Future<void> _interruptPlayback() async {
    final track = _remoteAudio;
    if (track == null) return;
    _restoreVolumeTimer?.cancel();
    try {
      await Helper.setVolume(0.0, track);
    } on Object {
      // Older engines may not expose volume; the server still stops the audio.
    }
    _restoreVolumeTimer = Timer(const Duration(milliseconds: 700), () {
      if (!_disposed) unawaited(Helper.setVolume(1.0, track).catchError((_) {}));
    });
  }

  Future<void> setMuted(bool muted) async {
    _muted = muted;
    _micTrack?.enabled = !muted;
    _safeNotify();
  }

  Future<void> setVideoPaused(bool paused) async {
    if (paused == _videoPaused) return;
    _videoPaused = paused;
    try {
      await _videoSender?.replaceTrack(paused ? null : _videoTrack);
    } on Object {
      // Fall back to muting the track if replaceTrack is unsupported.
      _videoTrack?.enabled = !paused;
    }
    _safeNotify();
  }

  /// Stops everything: DataChannel, peer connection, capture tracks, overlays.
  Future<void> stop({String? notice}) async {
    _restoreVolumeTimer?.cancel();
    _restoreVolumeTimer = null;
    final dc = _dc;
    _dc = null;
    if (dc != null) {
      await dc.close().catchError((_) {});
    }
    final pc = _pc;
    _pc = null;
    if (pc != null) {
      await pc.close().catchError((_) {});
    }
    for (final stream in <MediaStream?>[_display, _mic]) {
      if (stream == null) continue;
      for (final track in stream.getTracks()) {
        await track.stop().catchError((_) {});
      }
      await stream.dispose().catchError((_) {});
    }
    _display = null;
    _mic = null;
    _videoTrack = null;
    _micTrack = null;
    _videoSender = null;
    _remoteAudio = null;
    _liveCaption = null;
    _sessionId = null;
    _muted = false;
    _videoPaused = false;
    _annotationsVisible = false;
    await _platform.clearAnnotations().catchError((_) {});
    await _platform.hideIsland().catchError((_) {});
    if (_phase == SkydiveLivePhase.connected || _phase == SkydiveLivePhase.connecting) {
      _phase = SkydiveLivePhase.idle;
    }
    if (notice != null) {
      _status = notice;
    }
    _safeNotify();
  }

  void _addCaption(String role, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (_captions.isNotEmpty && _captions.last.role == role && _captions.last.text == clean) return;
    _captions.add(SkydiveLiveCaption(role, clean));
    if (_captions.length > 60) _captions.removeRange(0, _captions.length - 60);
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }

  // ── helpers ───────────────────────────────────────────────────────────────

  static http.Client _proxiedClient() {
    final hc = HttpClient();
    hc.findProxy = (Uri uri) {
      final env = Platform.environment;
      final raw = env['https_proxy'] ?? env['HTTPS_PROXY'] ?? env['http_proxy'] ?? env['HTTP_PROXY'] ?? '';
      if (raw.isEmpty) return 'DIRECT';
      final hostPort = raw.replaceFirst(RegExp(r'^[a-zA-Z]+://'), '');
      return 'PROXY $hostPort';
    };
    hc.connectionTimeout = const Duration(seconds: 20);
    return IOClient(hc);
  }

  static String _hexId([int bytes = 16]) {
    final rng = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String _short(Object e) {
    final s = e.toString();
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  static String _decodeText(Object? raw) {
    if (raw == null) return '';
    if (raw is String) {
      final s = raw.trim();
      if (s.isEmpty) return '';
      if (s.startsWith('{') || s.startsWith('"') || s.startsWith('[')) {
        try {
          return _decodeText(jsonDecode(s));
        } on Object {
          return s;
        }
      }
      return s;
    }
    if (raw is Map) {
      for (final key in const <String>['text', 'content', 'title', 'label', 'value']) {
        final v = raw[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }
    if (raw is List) {
      return raw.map(_decodeText).where((e) => e.isNotEmpty).join(' ').trim();
    }
    return '';
  }

  static (double, double)? _point(Object? raw) {
    if (raw is Map) {
      final x = raw['x'];
      final y = raw['y'];
      if (x is num && y is num) return (x.toDouble(), y.toDouble());
    }
    if (raw is List && raw.length >= 2 && raw[0] is num && raw[1] is num) {
      return ((raw[0] as num).toDouble(), (raw[1] as num).toDouble());
    }
    return null;
  }

  static List<(double, double)> _points(Object? raw) {
    if (raw is! List) return const <(double, double)>[];
    final out = <(double, double)>[];
    for (final p in raw) {
      final pt = _point(p);
      if (pt != null) out.add(pt);
    }
    return out;
  }
}
