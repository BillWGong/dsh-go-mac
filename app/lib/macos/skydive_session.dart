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
// Portable protocol logic mirrors upstream `SkydiveProtocol.kt`: preview
// captions (begin/delta/cancelled/cancel never ACKed), drawing commands mapped
// to the native annotation overlay, `computer.command.results` ACKs,
// `audio_clear`, `hangup`, `annotations.clear` and `session.closed`.
// System input actions are never executed automatically on macOS; they are
// acknowledged as failed (`unsupported_on_macos`) instead of pretending.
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

import '../l10n/l10n.dart';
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

  /// Screen sharing defaults tuned for fanless Apple silicon: 15 fps, 1280 px
  /// long edge (upstream Android uses 1056 px / 20 fps / 2.5 Mbps) and a 2.5 Mbps
  /// cap, so VideoToolbox encodes 1280×800 instead of the full 1680×1050 stream.
  static const int liveFps = 15;
  static const int liveMaxLongEdge = 1280;
  static const int liveMaxBitrateBps = 2500000;
  static const int _maxTextChars = 512;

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
  String? _liveCaptionCommand;
  final List<SkydiveLiveCaption> _captions = <SkydiveLiveCaption>[];
  final Map<String, String> _streamingPreviews = <String, String>{};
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
  MacCaptureTarget? get target => _target;

  /// Stops the session when the shared target disappeared from a fresh listing
  /// (window closed, display unplugged) — never switches to another screen.
  Future<void> stopIfTargetMissing(Iterable<MacCaptureTarget> targets) async {
    final current = _target;
    if (current == null) return;
    if (_phase != SkydiveLivePhase.connected && _phase != SkydiveLivePhase.connecting) return;
    final stillThere = targets.any((t) => t.kind == current.kind && t.id == current.id);
    if (!stillThere) {
      await stop(notice: _t('The shared target is gone; sharing stopped.', '共享目标已消失，已停止共享。'));
    }
  }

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
  Timer? _connectedFallback;
  StreamSubscription<Map<Object?, Object?>>? _eventsSub;
  bool _disposed = false;
  String? _authorizeUrl;

  static String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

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
  Future<void> start({required MacCaptureTarget? target, int fps = liveFps}) async {
    if (_phase == SkydiveLivePhase.connecting || _phase == SkydiveLivePhase.connected) return;
    _error = null;
    if (target == null) {
      _phase = SkydiveLivePhase.error;
      _error = '请先选择一个共享目标（显示器或窗口），再开始实时会话。';
      _safeNotify();
      return;
    }
    _phase = SkydiveLivePhase.connecting;
    _status = '正在检查登录状态与系统权限…';
    _safeNotify();
    try {
      // Permissions are checked before any capture starts, so a denied build
      // never opens ScreenCaptureKit or the microphone by accident.
      final status = await _platform.status();
      if (status.screen != MacSkydivePermission.granted) {
        throw const SkydiveAuthException(
          'screen_permission_required',
          '屏幕录制权限未开启：请在 Skydive 页面点「授权」，并在 系统设置 → 隐私与安全性 → 录屏与系统录音 中允许 DSH Go Mac（更改后需重启应用）。',
        );
      }
      if (status.microphone == MacSkydivePermission.denied || status.microphone == MacSkydivePermission.restricted) {
        throw const SkydiveAuthException('microphone_permission_denied', '麦克风权限被拒绝：请在 系统设置 → 隐私与安全性 → 麦克风 中允许 DSH Go Mac。');
      }
      if (status.microphone == MacSkydivePermission.notDetermined) {
        _status = '正在请求麦克风权限…';
        _safeNotify();
        final granted = await _platform.requestMicrophonePermission();
        if (!granted) {
          throw const SkydiveAuthException('microphone_permission_denied', '未授予麦克风权限，无法开始语音会话。');
        }
      }

      final creds = await _auth.ensureFreshCredentials();
      if (creds == null) {
        throw const SkydiveAuthException('not_signed_in', '请先使用 ChatGPT 登录');
      }
      _creds = creds;
      if (!creds.isPaidPlan) {
        throw SkydiveAuthException('plan_unsupported', '当前 ChatGPT 套餐（${creds.planLabel}）不支持 Skydive');
      }
      _target = target;
      _captions.clear();
      _annotationCount = 0;
      _status = '正在请求屏幕与麦克风…';
      _safeNotify();

      // flutter_webrtc resolves `deviceId.exact` against its own desktop source
      // list, which is only populated by getDesktopSources — refresh it first
      // and make sure the chosen target is one it can actually capture.
      final List<DesktopCapturerSource> sources;
      try {
        sources = await desktopCapturer
            .getSources(types: const <SourceType>[SourceType.Screen, SourceType.Window])
            .timeout(const Duration(seconds: 15));
      } on TimeoutException {
        throw const SkydiveAuthException('capture_sources_timeout', '枚举可采集画面超时，请刷新后重试。');
      } on Object catch (e) {
        throw SkydiveAuthException('capture_sources_failed', '枚举可采集画面失败：${_short(e)}');
      }
      if (!sources.any((s) => s.id == target.id)) {
        throw SkydiveAuthException(
          'target_unavailable',
          '所选目标当前不可共享（${target.label}）：请刷新列表后重新选择。',
        );
      }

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
        if (_phase == SkydiveLivePhase.connected &&
            (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
                s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
                s == RTCPeerConnectionState.RTCPeerConnectionStateClosed)) {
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
      final videoSender = await pc.addTrack(videoTrack, display);
      _videoSender = videoSender;
      await _tuneVideoSender(videoSender, fps);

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
      final answer = await _handshake(creds, sdp);
      if (_sessionId == null && answer.sessionId != null) _sessionId = answer.sessionId;
      await pc.setRemoteDescription(RTCSessionDescription(answer.sdp, 'answer'));
      _status = '已连接，等待 AI 就绪…';
      _safeNotify();
      // session.created over the DataChannel flips the phase; fall back after 8s if it arrives late.
      _connectedFallback?.cancel();
      _connectedFallback = Timer(const Duration(seconds: 8), () {
        if (!_disposed && _phase == SkydiveLivePhase.connecting && _dc != null) {
          _markConnected();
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

  /// Caps bitrate/framerate and downscales large displays before encoding.
  Future<void> _tuneVideoSender(RTCRtpSender sender, int fps) async {
    try {
      final params = sender.parameters;
      final encodings = params.encodings;
      if (encodings == null || encodings.isEmpty) return;
      final downscale = _downscale;
      for (final encoding in encodings) {
        encoding.maxBitrate = liveMaxBitrateBps;
        encoding.maxFramerate = fps;
        if (downscale > 1.0) encoding.scaleResolutionDownBy = downscale;
      }
      await sender.setParameters(params);
    } on Object {
      // Rate shaping is best-effort; the session still works at WebRTC defaults.
    }
  }

  /// ScreenCaptureKit captures at display points; scale down when the display
  /// is larger than [liveMaxLongEdge] so VideoToolbox encodes fewer pixels.
  double get _downscale {
    final t = _target;
    if (t == null) return 1.0;
    final longEdge = max(t.width, t.height);
    if (longEdge <= liveMaxLongEdge || longEdge <= 0) return 1.0;
    return longEdge / liveMaxLongEdge;
  }

  /// Dimensions of the streamed video in pixels, used to convert absolute
  /// drawing coordinates from the service into the normalized overlay space.
  (double, double) get _wireSize {
    final t = _target;
    if (t == null) return (0, 0);
    final d = _downscale;
    return (max(1.0, t.width / d), max(1.0, t.height / d));
  }

  Future<({String sdp, String? sessionId})> _handshake(SkydiveCredentials creds, String offerSdp) async {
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
              'Authorization': 'Bearer ${creds.accessToken}',
              if (creds.accountId.isNotEmpty) 'ChatGPT-Account-ID': creds.accountId,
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
      final session = decoded is Map ? decoded['session'] : null;
      final sessionId = session is Map && session['id'] is String ? session['id'] as String : null;
      final transport = decoded is Map ? decoded['transport'] : null;
      final sdp = transport is Map ? transport['sdp'] : null;
      if (sdp is! String || sdp.isEmpty) {
        throw const SkydiveAuthException('handshake_bad_response', '服务返回的 SDP 无效');
      }
      if (!_answerAcceptsH264(sdp)) {
        throw const SkydiveAuthException('handshake_no_h264', '服务未接受 H.264 视频（VideoToolbox 编码未被协商）');
      }
      return (sdp: sdp, sessionId: sessionId);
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

  /// Mirrors upstream `hasValidH264VideoAnswer`: the answer must accept an
  /// active H.264/90000 video m-line (the only hardware codec we rely on).
  static bool _answerAcceptsH264(String answerSdp) {
    var inActiveVideo = false;
    for (final rawLine in const LineSplitter().convert(answerSdp)) {
      final line = rawLine.trim();
      final lower = line.toLowerCase();
      if (lower.startsWith('m=')) {
        inActiveVideo = false;
        if (lower.startsWith('m=video ')) {
          final parts = line.split(' ').where((p) => p.isNotEmpty).toList();
          final port = parts.length > 1 ? int.tryParse(parts[1]) : null;
          if (port != null && port > 0) inActiveVideo = true;
        }
      } else if (inActiveVideo && lower.startsWith('a=rtpmap:') && lower.contains('h264/90000')) {
        return true;
      }
    }
    return false;
  }

  // ── Session lifecycle helpers ─────────────────────────────────────────────

  void _markConnected() {
    _connectedFallback?.cancel();
    _connectedFallback = null;
    _phase = SkydiveLivePhase.connected;
    _status = '实时会话已连接 · AI 正在看屏幕并聆听';
    _listenPlatformEvents();
    unawaited(_syncIsland());
    _safeNotify();
  }

  void _listenPlatformEvents() {
    _eventsSub ??= _platform.events.listen((event) {
      if (_phase != SkydiveLivePhase.connected) return;
      final type = event['type'];
      if (type == 'pause') {
        unawaited(setVideoPaused(!_videoPaused));
      } else if (type == 'stop') {
        unawaited(
          stop(
            notice: _t(
              'Stopped from the floating controls; screen, microphone and overlays were released.',
              '已从悬浮控制条停止，屏幕、麦克风与标注层均已释放。',
            ),
          ),
        );
      } else if (type == 'annotationDismissed') {
        if (_annotationsVisible) {
          _annotationsVisible = false;
          _safeNotify();
        }
      }
    }, onError: (Object _) {});
  }

  Future<void> _syncIsland() async {
    if (_phase != SkydiveLivePhase.connected) return;
    try {
      await _platform.showIsland(
        status: _t('Live', '实时会话'),
        scope: _target?.label ?? _t('Display shared', '共享显示器'),
        microphone: _muted ? _t('Mic muted', '已静音') : _t('Mic on', '麦克风开'),
        paused: _videoPaused,
      );
    } on Object {
      // The island is a convenience; the session keeps running without it.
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
        _markConnected();
      case 'input.accepted':
        _status = 'AI 已收到你的文字';
        _safeNotify();
      case 'computer.commands':
        _onComputerCommands(decoded);
      case 'computer.label.updated':
        final title = _decodeText(decoded['title']);
        if (title.isNotEmpty) {
          _addCaption('ai', title);
          _safeNotify();
        }
      case 'audio_clear':
        unawaited(_interruptPlayback());
      case 'computer.safety.started':
        _status = 'AI 正在思考…';
        _safeNotify();
      case 'computer.safety.finished':
        final outcome = decoded['outcome'] is String ? (decoded['outcome'] as String).toLowerCase() : '';
        final explanation = decoded['explanation'] is String ? (decoded['explanation'] as String).trim() : '';
        if (outcome == 'blocked' && explanation.isNotEmpty) _addCaption('system', explanation);
        _status = 'AI 正在回应…';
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
    'box',
    'rect',
    'fill',
    'circle',
    'arc',
    'angle',
    'line',
    'polyline',
    'platter',
    'label',
    'ink',
  };

  void _onComputerCommands(Map<dynamic, dynamic> root) {
    final updates = root['updates'];
    if (updates is! List) return;
    final results = <Map<String, Object?>>[];
    var changed = false;
    for (final entry in updates) {
      if (entry is! Map) continue;
      final op = (entry['op'] is String ? entry['op'] as String : '').trim().toLowerCase();
      final rawId = entry['command_id'] is String && (entry['command_id'] as String).isNotEmpty
          ? entry['command_id'] as String
          : (entry['id'] is String ? entry['id'] as String : '');
      if (rawId.isEmpty) continue;

      // Iron rule from upstream: preview ops never ACK and never run input actions.
      if (_previewOps.contains(op)) {
        if (_onPreviewUpdate(op, rawId, entry)) changed = true;
        continue;
      }
      if (op.isNotEmpty && op != 'ready') continue;

      final command = entry['command'];
      if (command is! Map) continue;
      final rawType = command['type'] is String ? (command['type'] as String).trim() : '';
      final kind = rawType.startsWith('computer.') ? rawType.substring('computer.'.length).toLowerCase() : rawType.toLowerCase();
      final text = _commandCaption(kind, command);

      // A finished command supersedes its streaming preview.
      _streamingPreviews.remove(rawId);
      if (_liveCaptionCommand == rawId) {
        _liveCaption = null;
        _liveCaptionCommand = null;
        changed = true;
      }

      if (kind == 'annotations.clear' || kind == 'clear') {
        unawaited(_platform.clearAnnotations().catchError((_) {}));
        _annotationsVisible = false;
        changed = true;
        results.add(_ack(rawId, ok: true));
      } else if (_drawingKinds.contains(kind)) {
        final visible = text.isEmpty ? null : _visibleText(text);
        final items = _annotationItems(kind, command, visible ?? '');
        if (visible != null) {
          _addCaption('ai', visible);
          changed = true;
        }
        if (items.isNotEmpty) {
          changed = true;
          unawaited(_showAnnotations(items));
          results.add(_ack(rawId, ok: true));
        } else if (visible != null) {
          // Caption-only text (e.g. unanchored text ink) is still a success.
          results.add(_ack(rawId, ok: true));
        } else {
          results.add(_ack(rawId, ok: false, code: 'malformed_drawing'));
        }
      } else if (kind == 'hangup') {
        results.add(_ack(rawId, ok: true));
        _safeNotify();
        unawaited(_finishAfterAck(results));
        return;
      } else if (kind == 'confirm') {
        final prompt = text;
        _addCaption(
          'system',
          prompt.isEmpty
              ? _t('AI requested confirmation (this macOS build never runs system actions).', 'AI 请求确认（macOS 版不会自动执行系统操作）')
              : _t('AI requested confirmation: $prompt (not executed on macOS)', 'AI 请求确认：$prompt（macOS 版不会自动执行）'),
        );
        changed = true;
        results.add(_ack(rawId, ok: false, code: 'unsupported_on_macos'));
      } else if (kind == 'confirm.cancel') {
        results.add(_ack(rawId, ok: true));
      } else if (kind == 'task.activate' || kind == 'task.finish' || kind == 'task.dismiss') {
        if (text.isNotEmpty) {
          _addCaption('system', text);
          changed = true;
        }
        results.add(_ack(rawId, ok: true));
      } else {
        // Input actions (move/click/drag/scroll/press/text/...) are never
        // executed automatically on macOS; report them honestly as failed.
        results.add(_ack(rawId, ok: false, code: 'unsupported_on_macos'));
      }
    }
    if (results.isNotEmpty) unawaited(_sendCommandResults(results));
    if (changed) _safeNotify();
  }

  /// Handles one preview update (streaming caption). Returns whether the UI changed.
  bool _onPreviewUpdate(String op, String commandId, Map<dynamic, dynamic> entry) {
    if (op == 'cancelled' || op == 'cancel') {
      _streamingPreviews.remove(commandId);
      if (_liveCaptionCommand == commandId) {
        _liveCaption = null;
        _liveCaptionCommand = null;
        return true;
      }
      return false;
    }
    final commandType = entry['command_type'] is String ? entry['command_type'] as String : null;
    final field = entry['field'] is String ? entry['field'] as String : null;
    final decodedPreview = _decodePreview(entry['preview']);
    final payload = decodedPreview is Map ? decodedPreview : (entry['command'] is Map ? entry['command'] : null);
    final type = payload is Map && payload['type'] is String ? payload['type'] as String : commandType;
    final previewText = _previewCaption(decodedPreview, type, field);
    final appendText = _previewCaption(entry['append'], type, field);
    final String rawNext;
    if (op == 'begin') {
      rawNext = previewText ?? appendText ?? '';
    } else if (op == 'delta') {
      final prev = _streamingPreviews[commandId] ?? '';
      rawNext = appendText != null ? '$prev$appendText' : (previewText ?? prev);
    } else {
      return false;
    }
    final next = rawNext.length > _maxTextChars ? rawNext.substring(0, _maxTextChars) : rawNext;
    _streamingPreviews[commandId] = next;
    final line = _visibleText(next);
    if (line == null) return false;
    _liveCaption = line;
    _liveCaptionCommand = commandId;
    return true;
  }

  Future<void> _finishAfterAck(List<Map<String, Object?>> results) async {
    await _sendCommandResults(results);
    // Give the DataChannel a moment to flush the acknowledgement before closing.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await stop(notice: _t('The AI ended this session.', 'AI 结束了本次会话。'));
  }

  String _commandCaption(String kind, Map<dynamic, dynamic> command) {
    if (kind == 'ink') {
      final ink = command['ink'] is Map ? command['ink'] as Map : command;
      final tool = ink['tool'] is String ? (ink['tool'] as String).toLowerCase() : '';
      if (tool == 'text1' || tool == 'text' || tool == 'label') {
        final raw = ink['text'] is String ? ink['text'] as String : (command['text'] is String ? command['text'] as String : null);
        return raw?.trim() ?? '';
      }
      return '';
    }
    if (kind == 'label' || kind == 'platter' || kind == 'confirm' || kind == 'task.activate' || kind == 'task.finish' || kind == 'task.dismiss') {
      for (final key in const <String>['text', 'title', 'prompt']) {
        final v = command[key];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
    return '';
  }

  List<MacAnnotationItem> _annotationItems(String kind, Map<dynamic, dynamic> command, String text) {
    final wire = _wireSize;
    final wireW = wire.$1;
    final wireH = wire.$2;

    bool isNormalized((double, double) p) => p.$1 >= 0 && p.$1 <= 1 && p.$2 >= 0 && p.$2 <= 1;
    (double, double) toNorm((double, double) p) {
      if (isNormalized(p) || wireW <= 0 || wireH <= 0) return p;
      return ((p.$1 / wireW).clamp(0.0, 1.0).toDouble(), (p.$2 / wireH).clamp(0.0, 1.0).toDouble());
    }

    double clampX(double v) => v.isFinite ? v.clamp(0.0, 0.96).toDouble() : 0.0;
    double clampY(double v) => v.isFinite ? v.clamp(0.0, 0.96).toDouble() : 0.0;

    switch (kind) {
      case 'circle':
      case 'arc':
        final centerRaw = _point(command['center']) ?? _point(command['at']) ?? _xy(command) ?? (0.5, 0.5);
        final center = toNorm(centerRaw);
        final radiusRaw = _num(command['radius']) ?? 32.0;
        final normalizedRadius = isNormalized(centerRaw) && radiusRaw <= 1.0;
        final scale = wireW > 0 && wireH > 0 ? min(wireW, wireH) : 1.0;
        final r = (normalizedRadius ? radiusRaw : radiusRaw / scale).clamp(0.015, 0.6).toDouble();
        final x = clampX(center.$1 - r);
        final y = clampY(center.$2 - r);
        final w = (2 * r).clamp(0.02, 1.0 - x).toDouble();
        final h = (2 * r).clamp(0.02, 1.0 - y).toDouble();
        final items = <MacAnnotationItem>[MacAnnotationItem.circle(x: x, y: y, w: w, h: h)];
        if (text.isNotEmpty) {
          items.add(
            MacAnnotationItem.text(
              x: clampX(center.$1 + r),
              y: clampY(center.$2 - r - 0.04),
              text: text,
            ),
          );
        }
        return items;
      case 'line':
      case 'polyline':
      case 'angle':
        final pts = <(double, double)>[];
        if (kind == 'polyline') {
          pts.addAll(_points(command['points']));
        } else if (kind == 'angle') {
          final vertex = _point(command['vertex']) ?? _point(command['center']) ?? _point(command['at']);
          final from = _point(command['from']) ?? _point(command['ray1']);
          final to = _point(command['to']) ?? _point(command['ray2']);
          if (vertex != null) pts.add(vertex);
          if (from != null) pts.add(from);
          if (to != null) pts.add(to);
          if (pts.isEmpty) pts.addAll(_points(command['points']));
        } else {
          final from = _point(command['from']) ?? _point(command['origin']);
          final to = _point(command['to']) ?? _point(command['at']);
          if (from != null) pts.add(from);
          if (to != null) pts.add(to);
        }
        if (pts.length < 2) return const <MacAnnotationItem>[];
        final norm = pts.map(toNorm).toList();
        final items = <MacAnnotationItem>[
          MacAnnotationItem.polyline(
            points: <List<double>>[
              for (final p in norm) <double>[p.$1.clamp(0.0, 1.0).toDouble(), p.$2.clamp(0.0, 1.0).toDouble()],
            ],
          ),
        ];
        if (text.isNotEmpty) {
          final last = norm.last;
          items.add(MacAnnotationItem.text(x: clampX(last.$1 + 0.01), y: clampY(last.$2 - 0.04), text: text));
        }
        return items;
      case 'ink':
        final ink = command['ink'] is Map ? command['ink'] as Map : command;
        final tool = ink['tool'] is String ? (ink['tool'] as String).toLowerCase() : 'pen';
        final pts = _points(ink['points'] ?? command['points']).map(toNorm).toList();
        if (tool == 'text1' || tool == 'text' || tool == 'label') {
          if (text.isEmpty) return const <MacAnnotationItem>[];
          final anchor = pts.isNotEmpty ? pts.first : (0.5, 0.5);
          return <MacAnnotationItem>[MacAnnotationItem.text(x: clampX(anchor.$1), y: clampY(anchor.$2), text: text)];
        }
        if (pts.length < 2) return const <MacAnnotationItem>[];
        return <MacAnnotationItem>[
          MacAnnotationItem.polyline(
            points: <List<double>>[
              for (final p in pts) <double>[p.$1.clamp(0.0, 1.0).toDouble(), p.$2.clamp(0.0, 1.0).toDouble()],
            ],
          ),
        ];
      case 'platter':
        final atRaw = _point(command['at']) ?? _point(command['position']) ?? _point(command['origin']) ?? _xy(command);
        final at = atRaw == null ? (0.5, 0.5) : toNorm(atRaw);
        final x = clampX(at.$1);
        final y = clampY(at.$2);
        if (text.isNotEmpty) return <MacAnnotationItem>[MacAnnotationItem.text(x: x, y: y, text: text)];
        final size = _size(command['size']) ?? (0.28, 0.06);
        final normalizedSize = atRaw != null && isNormalized(atRaw) && size.$1 <= 1.0 && size.$2 <= 1.0;
        final w = (normalizedSize ? size.$1 : (wireW > 0 ? size.$1 / wireW : size.$1)).clamp(0.04, 1.0 - x).toDouble();
        final h = (normalizedSize ? size.$2 : (wireH > 0 ? size.$2 / wireH : size.$2)).clamp(0.03, 1.0 - y).toDouble();
        return <MacAnnotationItem>[MacAnnotationItem.rect(x: x, y: y, w: w, h: h)];
      case 'label':
        if (text.isEmpty) return const <MacAnnotationItem>[];
        final atRaw = _point(command['at']) ?? _point(command['position']) ?? _point(command['origin']) ?? _xy(command);
        final at = atRaw == null ? (0.08, 0.08) : toNorm(atRaw);
        return <MacAnnotationItem>[MacAnnotationItem.text(x: clampX(at.$1), y: clampY(at.$2), text: text)];
      case 'box':
      case 'rect':
      case 'fill':
      default:
        final originRaw = _point(command['origin']) ?? _point(command['from']) ?? _point(command['at']) ?? _xy(command) ?? (0.5, 0.5);
        final toRaw = _point(command['to']);
        final sizeRaw = _size(command['size']);
        final origin = toNorm(originRaw);
        double w;
        double h;
        if (toRaw != null) {
          final to = toNorm(toRaw);
          w = (to.$1 - origin.$1).abs();
          h = (to.$2 - origin.$2).abs();
        } else if (sizeRaw != null) {
          final normalizedSize = isNormalized(originRaw) && sizeRaw.$1 <= 1.0 && sizeRaw.$2 <= 1.0;
          w = normalizedSize ? sizeRaw.$1 : (wireW > 0 ? sizeRaw.$1 / wireW : sizeRaw.$1);
          h = normalizedSize ? sizeRaw.$2 : (wireH > 0 ? sizeRaw.$2 / wireH : sizeRaw.$2);
        } else {
          w = 0.12;
          h = 0.08;
        }
        final x = clampX(origin.$1);
        final y = clampY(origin.$2);
        final wc = w.clamp(0.02, 1.0 - x).toDouble();
        final hc = h.clamp(0.02, 1.0 - y).toDouble();
        final items = <MacAnnotationItem>[MacAnnotationItem.rect(x: x, y: y, w: wc, h: hc)];
        if (text.isNotEmpty) {
          items.add(MacAnnotationItem.text(x: clampX(x + wc + 0.01), y: clampY(y - 0.05), text: text));
        }
        return items;
    }
  }

  Future<void> _showAnnotations(List<MacAnnotationItem> items) async {
    final target = _target;
    if (target == null) return;
    try {
      final shown = await _platform.showAnnotation(target: target, items: items, durationMs: 9000);
      _annotationsVisible = shown;
      if (shown) _annotationCount += 1;
      _safeNotify();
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
      'submission_id': _uuid(),
      'text': trimmed,
      'source': 'typed',
    });
  }

  /// Clears the guidance overlay locally and tells the service (`annotations.clear`).
  Future<void> clearAnnotations() async {
    await _sendJson(<String, Object?>{'type': 'annotations.clear'});
    try {
      await _platform.clearAnnotations();
    } on Object {
      // Nothing visible to clear.
    }
    _annotationsVisible = false;
    _annotationCount = 0;
    _safeNotify();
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
    unawaited(_syncIsland());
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
    unawaited(_syncIsland());
  }

  /// Stops everything: DataChannel, peer connection, capture tracks, overlays.
  Future<void> stop({String? notice}) async {
    _connectedFallback?.cancel();
    _connectedFallback = null;
    _restoreVolumeTimer?.cancel();
    _restoreVolumeTimer = null;
    final events = _eventsSub;
    _eventsSub = null;
    unawaited(events?.cancel());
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
    _liveCaptionCommand = null;
    _streamingPreviews.clear();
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
    _connectedFallback?.cancel();
    _restoreVolumeTimer?.cancel();
    unawaited(_eventsSub?.cancel());
    _eventsSub = null;
    unawaited(stop());
    super.dispose();
  }

  // ── Test seams ────────────────────────────────────────────────────────────

  /// Feeds one server DataChannel event without a real WebRTC stack.
  @visibleForTesting
  void debugHandleServerEvent(String raw, {MacCaptureTarget? target}) {
    if (target != null) _target = target;
    _onServerEvent(raw);
  }

  // ── helpers ───────────────────────────────────────────────────────────────

  static http.Client _proxiedClient() {
    final hc = HttpClient();
    final proxy = _systemProxy();
    hc.findProxy = (Uri uri) => proxy.isEmpty ? 'DIRECT' : 'PROXY $proxy';
    hc.connectionTimeout = const Duration(seconds: 20);
    return IOClient(hc);
  }

  /// Proxy for Skydive HTTP: shell environment first, then the macOS system
  /// proxy settings — apps opened from Finder do not inherit shell variables.
  static String _systemProxy() {
    final env = Platform.environment;
    final raw = env['https_proxy'] ?? env['HTTPS_PROXY'] ?? env['http_proxy'] ?? env['HTTP_PROXY'] ?? '';
    if (raw.isNotEmpty) return raw.replaceFirst(RegExp(r'^[a-zA-Z]+://'), '');
    if (!Platform.isMacOS) return '';
    try {
      final result = Process.runSync('scutil', const <String>['--proxy']);
      final out = result.stdout is String ? result.stdout as String : '';
      String? field(String key) => RegExp('^\\s*$key\\s*:\\s*(\\S+)\\s*\$', multiLine: true).firstMatch(out)?.group(1);
      if (field('HTTPSEnable') == '1') {
        final host = field('HTTPSProxy');
        final port = field('HTTPSPort');
        if (host != null && host.isNotEmpty && port != null) return '$host:$port';
      }
      if (field('HTTPEnable') == '1') {
        final host = field('HTTPProxy');
        final port = field('HTTPPort');
        if (host != null && host.isNotEmpty && port != null) return '$host:$port';
      }
    } on Object {
      // Unreadable system proxy falls through to a direct connection.
    }
    return '';
  }

  static String _hexId([int bytes = 16]) {
    final rng = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String _uuid() {
    final h = _hexId(16);
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  static Map<String, Object?> _ack(String commandId, {required bool ok, String? code}) => <String, Object?>{
    'command_id': commandId,
    'status': ok ? 'succeeded' : 'failed',
    'timestamp': DateTime.now().millisecondsSinceEpoch / 1000.0,
    if (!ok && code != null) 'code': code,
  };

  static String _short(Object e) {
    final s = e.toString();
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  static final RegExp _decorations = RegExp(r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]', unicode: true);

  /// Port of upstream `SkydiveDisplayText.decode`: JSON-looking strings are
  /// parsed, and incomplete fragments return null so they never flash on screen.
  static Object? _decodePreview(Object? raw) {
    if (raw is! String) return raw;
    final text = raw.trimLeft();
    if (!text.startsWith('{') && !text.startsWith('[')) return raw;
    try {
      return jsonDecode(text);
    } on Object {
      return null;
    }
  }

  /// Port of upstream `SkydiveDisplayText.caption`.
  static String? _previewCaption(Object? value, String? commandType, String? field) {
    final decoded = _decodePreview(value);
    final obj = decoded is Map ? decoded : null;
    var kind = obj != null && obj['type'] is String ? obj['type'] as String : commandType;
    if (kind != null && kind.startsWith('computer.')) kind = kind.substring('computer.'.length);
    if (field != null && field != 'text' && field != 'title') return null;
    final ink = obj != null && obj['ink'] is Map ? obj['ink'] as Map : null;
    final source = ink ?? obj;
    if (kind == 'ink') {
      if (source == null || (source['tool'] != 'text1' && field != 'text')) return null;
    } else if (!(kind == null ||
        kind == 'label' ||
        kind == 'label.updated' ||
        kind == 'platter' ||
        kind == 'task.activate' ||
        kind == 'task.finish')) {
      return null;
    }
    final String? raw;
    if (decoded is String) {
      raw = decoded;
    } else if (source != null && source['text'] is String) {
      raw = source['text'] as String;
    } else if (source != null && source['title'] is String) {
      raw = source['title'] as String;
    } else {
      raw = null;
    }
    if (raw == null) return null;
    return raw.length > _maxTextChars ? raw.substring(0, _maxTextChars) : raw;
  }

  /// Port of upstream `SkydiveDisplayText.visible`: caption text without emoji decorations.
  static String? _visibleText(String raw) {
    final caption = _previewCaption(raw, null, null);
    if (caption == null) return null;
    final stripped = caption.replaceAll(_decorations, '').trim();
    return stripped.isEmpty ? null : stripped;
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

  /// Port of upstream `extractScalarDouble`: numbers or `{absolute|relative: n}`.
  static double? _num(Object? raw) {
    if (raw is num && raw.isFinite) return raw.toDouble();
    if (raw is Map) {
      final a = raw['absolute'];
      if (a is num && a.isFinite) return a.toDouble();
      final r = raw['relative'];
      if (r is num && r.isFinite) return r.toDouble();
    }
    return null;
  }

  /// Port of upstream `parsePoint`: `[x, y]`, `{x, y}`, nested `{at|position|point|origin|center}`, or `"x,y"`.
  static (double, double)? _point(Object? raw) {
    if (raw == null) return null;
    if (raw is List) {
      if (raw.length >= 2) {
        final x = _num(raw[0]);
        final y = _num(raw[1]);
        if (x != null && y != null) return (x, y);
      }
      return null;
    }
    if (raw is Map) {
      final x = _num(raw['x']);
      final y = _num(raw['y']);
      if (x != null && y != null) return (x, y);
      return _point(raw['at']) ?? _point(raw['position']) ?? _point(raw['point']) ?? _point(raw['origin']) ?? _point(raw['center']);
    }
    if (raw is String) {
      final idx = raw.indexOf(',');
      if (idx <= 0 || idx >= raw.length - 1) return null;
      final x = double.tryParse(raw.substring(0, idx).trim());
      final y = double.tryParse(raw.substring(idx + 1).trim());
      if (x != null && y != null && x.isFinite && y.isFinite) return (x, y);
    }
    return null;
  }

  static (double, double)? _xy(Object? raw) {
    if (raw is! Map) return null;
    final x = _num(raw['x']);
    final y = _num(raw['y']);
    if (x == null || y == null) return null;
    return (x, y);
  }

  /// Port of upstream `parseSize`: number, `[w, h]` or `{width|w|x, height|h|y}`.
  static (double, double)? _size(Object? raw) {
    if (raw == null) return null;
    if (raw is num && raw.isFinite && raw > 0) return (raw.toDouble(), raw.toDouble());
    if (raw is List && raw.length >= 2) {
      final w = _num(raw[0]);
      final h = _num(raw[1]);
      if (w != null && h != null) return (w, h);
      return null;
    }
    if (raw is Map) {
      final w = _num(raw['width']) ?? _num(raw['w']) ?? _num(raw['x']);
      final h = _num(raw['height']) ?? _num(raw['h']) ?? _num(raw['y']);
      if (w != null && h != null) return (w, h);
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
