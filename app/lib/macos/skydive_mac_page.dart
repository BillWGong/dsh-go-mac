// Skydive for Mac — desktop settings & live session page.
//
// Default off and opt-in per action: opening this page only reads permission
// state and (when screen recording is already granted) lists share targets.
// Nothing captures the screen or the microphone until the person picks a target
// and presses "Start Skydive".
//
// Layout: a native-style macOS sheet with a header (brand, Beta, account, close)
// and two columns — permissions / share target / advanced diagnostics on the
// left, preview + primary action (or the live session view) on the right.
// Permission state is always re-queried after returning from System Settings
// (app lifecycle + native activation events + bounded retries), never through a
// nested busy lock.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'skydive_feature.dart';
import 'skydive_live_panel.dart';
import 'skydive_mac.dart';
import 'skydive_session.dart';

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

String _planLabel(String plan) => plan.isEmpty ? plan : '${plan[0].toUpperCase()}${plan.substring(1)}';

class MacSkydiveRequest extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state = state + 1;
}

final macSkydiveRequestProvider = NotifierProvider<MacSkydiveRequest, int>(MacSkydiveRequest.new);

class MacSkydiveHost extends ConsumerStatefulWidget {
  const MacSkydiveHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MacSkydiveHost> createState() => _MacSkydiveHostState();
}

class _MacSkydiveHostState extends ConsumerState<MacSkydiveHost> {
  bool _open = false;

  Future<void> _show() async {
    if (_open || !mounted) return;
    _open = true;
    try {
      final size = MediaQuery.sizeOf(context);
      final width = math.max(360.0, math.min(940.0, size.width - 72));
      final height = math.max(420.0, math.min(680.0, size.height - 72));
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.all(24),
          backgroundColor: Colors.transparent,
          elevation: 0,
          // The app's dialogTheme caps dialogs at 560pt; a desktop sheet needs
          // its own constraints (and a tight SizedBox so IntrinsicWidth does
          // not collapse it to content width).
          constraints: BoxConstraints(maxWidth: width, maxHeight: height),
          child: SizedBox(width: width, height: height, child: const MacSkydivePage()),
        ),
      );
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Build-time feature flag: a release build with Skydive off never listens
    // for open requests, so settings, the menu bar, shortcuts and deep links
    // cannot start the page, OAuth, capture or permission prompts.
    if (!skydiveEnabled) return widget.child;
    ref.listen<int>(macSkydiveRequestProvider, (previous, next) {
      if (next > (previous ?? 0)) unawaited(_show());
    });
    return widget.child;
  }
}

class MacSkydivePage extends ConsumerStatefulWidget {
  const MacSkydivePage({super.key});

  @override
  ConsumerState<MacSkydivePage> createState() => _MacSkydivePageState();
}

class _MacSkydivePageState extends ConsumerState<MacSkydivePage> with WidgetsBindingObserver {
  late final MacSkydivePlatform _platform;
  late final SkydiveLiveSession _session;

  MacSkydiveStatus? _status;
  MacScreenProbe? _probe;
  List<MacCaptureTarget> _displays = const [];
  List<MacCaptureTarget> _windows = const [];
  bool _targetsLoaded = false;
  bool _loadingTargets = false;
  String? _targetsError;
  String? _targetsErrorDiag;
  MacCaptureTarget? _target;
  String? _previewKey;
  MacCaptureSnapshot? _snapshot;
  bool _previewLoading = false;
  String? _previewError;

  bool _checkingStatus = false;
  bool _requestingScreen = false;
  bool _requestingMic = false;
  bool _restarting = false;
  bool _requestedScreenOnce = false;
  bool _waitingForSettings = false;
  bool _showWindows = false;
  bool _showAdvanced = false;
  bool _islandShown = false;
  bool _measuringMic = false;
  double? _micLevel;
  bool _micMeasured = false;

  int _statusSeq = 0;
  Future<void>? _statusInFlight;
  int _targetsSeq = 0;
  int _previewSeq = 0;
  int _retryStep = 0;
  Timer? _retryTimer;
  StreamSubscription<Map<Object?, Object?>>? _eventsSub;

  String? _notice;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _platform = ref.read(macSkydivePlatformProvider);
    _session = SkydiveLiveSession(platform: _platform)..addListener(_onSessionChanged);
    unawaited(_session.init());
    _eventsSub = _platform.events.listen(_onPlatformEvent, onError: (Object _) {});
    unawaited(_refreshStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retryTimer?.cancel();
    unawaited(_eventsSub?.cancel());
    _session.removeListener(_onSessionChanged);
    _session.dispose();
    final snap = _snapshot;
    if (snap != null) unawaited(_platform.deleteSnapshot(snap.path).catchError((_) {}));
    unawaited(_platform.clearAnnotations().catchError((_) {}));
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _onReturnedToApp();
  }

  void _onPlatformEvent(Map<Object?, Object?> event) {
    final type = event['type'];
    if (type == 'appActive') {
      _onReturnedToApp();
    } else if (type == 'screensChanged') {
      if ((_status?.screen == MacSkydivePermission.granted || _targetsLoaded) && !_loadingTargets) {
        unawaited(_refreshTargets(silent: true));
      }
    } else if (type == 'annotationDismissed') {
      if (mounted) setState(() {});
    }
  }

  /// Called whenever the app becomes active again (returning from System
  /// Settings): re-check permissions and, while a grant is pending, retry a
  /// few times with a bounded backoff — never an endless poll.
  void _onReturnedToApp() {
    if (!mounted) return;
    unawaited(_refreshStatus());
    if (_waitingForSettings) _scheduleRetries();
  }

  void _scheduleRetries() {
    _retryTimer?.cancel();
    _retryStep = 0;
    const delays = <int>[400, 1200, 2600];
    void next() {
      if (!mounted || !_waitingForSettings) return;
      if (_retryStep >= delays.length) {
        _waitingForSettings = false;
        return;
      }
      final delay = delays[_retryStep++];
      _retryTimer = Timer(Duration(milliseconds: delay), () {
        if (!mounted) return;
        unawaited(_refreshStatus());
        next();
      });
    }

    next();
  }

  /// Coalesced, race-safe status refresh. Never blocked by other UI actions.
  Future<void> _refreshStatus() {
    final inFlight = _statusInFlight;
    if (inFlight != null) return inFlight;
    final task = _doRefreshStatus();
    _statusInFlight = task;
    return task.whenComplete(() {
      if (identical(_statusInFlight, task)) _statusInFlight = null;
    });
  }

  Future<void> _doRefreshStatus() async {
    final seq = ++_statusSeq;
    if (mounted) setState(() => _checkingStatus = true);
    try {
      final status = await _platform.status();
      if (!mounted || seq != _statusSeq) return;
      final wasGranted = _status?.screen == MacSkydivePermission.granted;
      final nowGranted = status.screen == MacSkydivePermission.granted;
      setState(() => _status = status);
      if (nowGranted) {
        _waitingForSettings = false;
        if (!wasGranted || !_targetsLoaded) unawaited(_refreshTargets(silent: true));
      }
    } on MacSkydiveException catch (e) {
      if (!mounted) return;
      setState(() => _error = '${e.message} (${e.diagnostic})');
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = '${e.runtimeType}');
    } finally {
      if (mounted && seq == _statusSeq) setState(() => _checkingStatus = false);
    }
  }

  Future<void> _requestScreen() async {
    if (_requestingScreen) return;
    setState(() {
      _requestingScreen = true;
      _error = null;
      _notice = null;
      _requestedScreenOnce = true;
    });
    try {
      final req = await _platform.requestScreenCapture();
      if (!mounted) return;
      if (req.granted) {
        _waitingForSettings = false;
        await _refreshStatus();
        if (_status?.screen == MacSkydivePermission.granted) {
          unawaited(_refreshTargets(silent: true));
        }
      } else {
        _waitingForSettings = true;
        setState(() {
          _notice = req.promptLikelyShown
              ? _t(
                  'Follow the system prompt: open System Settings, switch DSH Go Mac on under Screen Recording, then come back — this page refreshes by itself.',
                  '请按系统提示操作：在「录屏与系统录音」中打开 DSH Go Mac，然后回到本窗口，状态会自动刷新。',
                )
              : _t(
                  'macOS did not show a new prompt. If DSH Go Mac is already on in System Settings but this page still says denied, the old grant belongs to a different build: remove the old entry there (select it, press −), then press Allow again.',
                  '系统没有弹出新的授权提示。如果系统设置里已打开 DSH Go Mac 但仍显示未授权，说明那条记录属于旧构建：请在列表中选中它按「−」移除，再点「授权」。',
                );
        });
        unawaited(_refreshStatus());
        _scheduleRetries();
      }
    } on MacSkydiveException catch (e) {
      if (mounted) setState(() => _error = '${e.message} (${e.diagnostic})');
    } on Object catch (e) {
      if (mounted) setState(() => _error = '${e.runtimeType}');
    } finally {
      if (mounted) setState(() => _requestingScreen = false);
    }
  }

  /// Resets only this app's own stale screen-recording record (tccutil for
  /// io.github.billwgong.dshgomac) and asks macOS again. Explicit user action.
  Future<void> _resetScreenRecordAndRequest() async {
    if (_requestingScreen) return;
    setState(() => _requestingScreen = true);
    try {
      await Process.run('tccutil', const <String>['reset', 'ScreenCapture', 'io.github.billwgong.dshgomac']);
    } on Object {
      // tccutil is best-effort; the normal request below still runs.
    }
    if (mounted) setState(() => _requestingScreen = false);
    await _requestScreen();
  }

  Future<void> _requestMic() async {
    if (_requestingMic) return;
    setState(() {
      _requestingMic = true;
      _error = null;
    });
    try {
      final granted = await _platform.requestMicrophonePermission();
      await _refreshStatus();
      if (!granted && mounted) {
        setState(
          () => _notice = _t(
            'Microphone access was not granted. Enable DSH Go Mac in System Settings → Privacy & Security → Microphone.',
            '未获得麦克风权限。请在 系统设置 → 隐私与安全性 → 麦克风 中允许 DSH Go Mac。',
          ),
        );
      }
    } on MacSkydiveException catch (e) {
      if (mounted) setState(() => _error = '${e.message} (${e.diagnostic})');
    } on Object catch (e) {
      if (mounted) setState(() => _error = '${e.runtimeType}');
    } finally {
      if (mounted) setState(() => _requestingMic = false);
    }
  }

  Future<void> _openScreenSettings() async {
    try {
      await Process.run('open', const <String>['x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture']);
    } catch (_) {}
  }

  Future<void> _restartApp() async {
    if (_restarting) return;
    setState(() => _restarting = true);
    try {
      await _platform.relaunchApp();
    } on MacSkydiveException catch (e) {
      if (mounted) {
        setState(() {
          _restarting = false;
          _error = '${e.message} (${e.diagnostic})';
        });
      }
    } on Object {
      if (mounted) setState(() => _restarting = false);
    }
  }

  Future<void> _refreshTargets({bool silent = false}) async {
    if (_loadingTargets) return;
    final seq = ++_targetsSeq;
    if (mounted) {
      setState(() {
        _loadingTargets = true;
        if (!silent) {
          _targetsError = null;
          _targetsErrorDiag = null;
        }
      });
    }
    try {
      // Always re-check the real permission first so the button never stays dead.
      await _refreshStatus();
      var status = _status;
      if (status == null || status.screen != MacSkydivePermission.granted) {
        final probe = await _platform.probeScreenCapture();
        if (!mounted || seq != _targetsSeq) return;
        _probe = probe;
        if (!probe.ok) {
          final denied = (probe.errorDomain == 'SCStreamErrorDomain' && probe.errorCode == -3801);
          setState(() {
            _targetsError = denied
                ? _t('Screen recording permission is required to list displays and windows.', '需要屏幕录制权限才能列出显示器与窗口。')
                : _t('ScreenCaptureKit could not list content: ${probe.errorMessage}', 'ScreenCaptureKit 无法枚举画面：${probe.errorMessage}');
            _targetsErrorDiag = '${probe.errorDomain} ${probe.errorCode} · preflight=${probe.preflight}';
          });
          return;
        }
      }
      final targets = await _platform.listCaptureTargets();
      if (!mounted || seq != _targetsSeq) return;
      _applyTargets(targets);
      if (!silent && mounted) {
        setState(
          () => _notice = _t(
            'Found ${targets.displays.length} display(s) and ${targets.windows.length} window(s).',
            '找到 ${targets.displays.length} 个显示器、${targets.windows.length} 个窗口。',
          ),
        );
      }
    } on MacSkydiveException catch (e) {
      if (!mounted || seq != _targetsSeq) return;
      setState(() {
        _targetsError = e.code == 'screen_permission_required'
            ? _t('Screen recording permission is required to list displays and windows.', '需要屏幕录制权限才能列出显示器与窗口。')
            : _t('Could not list displays and windows: ${e.message}', '刷新显示器与窗口失败：${e.message}');
        _targetsErrorDiag = e.diagnostic;
      });
    } on Object catch (e) {
      if (!mounted || seq != _targetsSeq) return;
      setState(() {
        _targetsError = _t('Could not list displays and windows: ${e.runtimeType}', '刷新显示器与窗口失败：${e.runtimeType}');
        _targetsErrorDiag = '${e.runtimeType}';
      });
    } finally {
      if (mounted && seq == _targetsSeq) setState(() => _loadingTargets = false);
    }
  }

  void _applyTargets(MacCaptureTargets targets) {
    final all = <MacCaptureTarget>[...targets.displays, ...targets.windows];
    final current = _target;
    MacCaptureTarget? next = current;
    var lost = false;
    if (current != null && !all.any((t) => t.kind == current.kind && t.id == current.id)) {
      next = null;
      lost = true;
    }
    final oldSnapshot = lost ? _snapshot : null;
    setState(() {
      _displays = targets.displays;
      _windows = targets.windows;
      _targetsLoaded = true;
      _targetsError = null;
      _targetsErrorDiag = null;
      _target = next;
      if (lost) {
        _snapshot = null;
        _previewKey = null;
        _previewError = null;
        _notice = _t('The previously selected target is gone; selection cleared.', '之前选择的目标已不存在，已清除选择。');
      }
    });
    if (oldSnapshot != null) unawaited(_platform.deleteSnapshot(oldSnapshot.path).catchError((_) {}));
    if (lost) unawaited(_session.stopIfTargetMissing(all));
    if (next != null) {
      final key = '${next.kind}:${next.id}';
      if (_previewKey != key || _snapshot == null) unawaited(_capturePreview(next));
    }
  }

  Future<void> _selectTarget(MacCaptureTarget target) async {
    if (_target?.kind == target.kind && _target?.id == target.id) return;
    final old = _snapshot;
    setState(() {
      _target = target;
      _snapshot = null;
      _previewKey = null;
      _previewError = null;
      _notice = null;
    });
    if (old != null) unawaited(_platform.deleteSnapshot(old.path).catchError((_) {}));
    await _capturePreview(target);
  }

  Future<void> _capturePreview(MacCaptureTarget target) async {
    final seq = ++_previewSeq;
    if (mounted) {
      setState(() {
        _previewLoading = true;
        _previewError = null;
      });
    }
    try {
      final snap = await _platform.captureSnapshot(target);
      if (!mounted || seq != _previewSeq) {
        unawaited(_platform.deleteSnapshot(snap.path).catchError((_) {}));
        return;
      }
      final old = _snapshot;
      setState(() {
        _snapshot = snap;
        _previewKey = '${target.kind}:${target.id}';
        _previewLoading = false;
      });
      if (old != null) unawaited(_platform.deleteSnapshot(old.path).catchError((_) {}));
    } on MacSkydiveException catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _previewLoading = false;
        _previewError = e.code == 'screen_permission_required'
            ? _t('Screen recording permission is required for the preview.', '预览需要屏幕录制权限。')
            : '${e.message} (${e.diagnostic})';
      });
    } on Object catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _previewLoading = false;
        _previewError = '${e.runtimeType}';
      });
    }
  }

  Future<void> _startSession() async {
    final s = _session;
    if (s.phase == SkydiveLivePhase.connecting || s.phase == SkydiveLivePhase.connected) return;
    if (!s.signedIn) {
      await s.signIn();
      return;
    }
    if (_status?.screen != MacSkydivePermission.granted) {
      await _requestScreen();
      return;
    }
    if (_status?.microphone == MacSkydivePermission.denied) {
      await _requestMic();
    }
    final target = _target;
    if (target == null) {
      setState(() => _notice = _t('Pick a display or window to share first.', '请先选择一个要共享的显示器或窗口。'));
      return;
    }
    setState(() {
      _notice = null;
      _error = null;
    });
    await s.start(target: target);
  }

  Future<void> _measureMic() async {
    if (_measuringMic) return;
    setState(() {
      _measuringMic = true;
      _error = null;
    });
    try {
      final level = await _platform.measureMicLevel();
      if (!mounted) return;
      setState(() {
        _micMeasured = level != null;
        _micLevel = level;
      });
    } on MacSkydiveException catch (e) {
      if (!mounted) return;
      setState(() {
        _micMeasured = false;
        _micLevel = null;
        _error = e.code == 'microphone_permission_required'
            ? _t('Microphone permission is required to test the level.', '测试麦克风电平需要麦克风权限。')
            : '${e.message} (${e.diagnostic})';
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = '${e.runtimeType}');
    } finally {
      if (mounted) setState(() => _measuringMic = false);
    }
  }

  Future<void> _toggleIsland() async {
    try {
      if (_islandShown) {
        await _platform.hideIsland();
        if (mounted) setState(() => _islandShown = false);
      } else {
        await _platform.showIsland(
          status: _t('Standby', '待命'),
          scope: _target?.label ?? _t('No screen shared', '未共享画面'),
          microphone: _status?.microphone == MacSkydivePermission.granted ? _t('Mic ready', '麦克风可用') : _t('Mic off', '麦克风关'),
          paused: false,
        );
        if (mounted) setState(() => _islandShown = true);
      }
    } on MacSkydiveException catch (e) {
      if (mounted) setState(() => _error = '${e.message} (${e.diagnostic})');
    }
  }

  Future<void> _showTestAnnotation() async {
    final target = _target;
    if (target == null) return;
    try {
      await _platform.showAnnotation(
        target: target,
        items: const [
          MacAnnotationItem.rect(x: 0.18, y: 0.24, w: 0.32, h: 0.22),
          MacAnnotationItem.arrow(x: 0.60, y: 0.36, w: 0.68, h: 0.52),
          MacAnnotationItem.text(x: 0.22, y: 0.52, text: 'Skydive'),
        ],
      );
    } on MacSkydiveException catch (e) {
      if (mounted) setState(() => _error = '${e.message} (${e.diagnostic})');
    }
  }

  Future<void> _clearAnnotation() async {
    await _platform.clearAnnotations().catchError((_) {});
  }

  Future<void> _stopAll() async {
    await _session.stop(notice: _t('Stopped; screen, microphone and overlays were released.', '已停止，屏幕、麦克风与标注层均已释放。'));
    await _clearAnnotation();
    if (_islandShown) {
      await _platform.hideIsland().catchError((_) {});
      if (mounted) setState(() => _islandShown = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final live = _session.phase == SkydiveLivePhase.connected || _session.phase == SkydiveLivePhase.connecting;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _header(theme, scheme, live),
          Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6)),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 700;
                if (!wide) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _leftColumn(theme, scheme, live),
                        const SizedBox(height: 16),
                        live ? SkydiveLivePanel(session: _session) : _rightSetup(theme, scheme),
                      ],
                    ),
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 316,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 14, 12, 16),
                        child: _leftColumn(theme, scheme, live),
                      ),
                    ),
                    VerticalDivider(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.6)),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                        child: live ? SkydiveLivePanel(session: _session) : _rightSetup(theme, scheme),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────

  Widget _header(ThemeData theme, ColorScheme scheme, bool live) {
    final s = _session;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [scheme.primary, scheme.tertiary]),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.auto_awesome_motion_rounded, size: 17, color: scheme.onPrimary),
          ),
          const SizedBox(width: 10),
          Text('Skydive', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text('Beta', style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSecondaryContainer)),
          ),
          const Spacer(),
          if (s.signedIn) ...[
            Icon(Icons.verified_user_outlined, size: 16, color: scheme.primary),
            const SizedBox(width: 4),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (s.creds!.email?.isNotEmpty == true)
                      Flexible(
                        child: Text(
                          s.creds!.email!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (s.creds!.email?.isNotEmpty == true) Text(' · ', style: theme.textTheme.bodySmall),
                    Text(
                      _planLabel(s.creds!.planLabel),
                      maxLines: 1,
                      style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
            if (!live)
              TextButton(
                key: const ValueKey('skydive-sign-out'),
                onPressed: () => unawaited(s.signOut()),
                child: Text(_t('Sign out', '退出登录')),
              ),
          ] else if (s.phase == SkydiveLivePhase.signingIn)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text(_t('Waiting for browser…', '等待浏览器授权…'), style: theme.textTheme.bodySmall),
                TextButton(
                  key: const ValueKey('skydive-reopen-browser'),
                  onPressed: () => unawaited(s.reopenBrowser()),
                  child: Text(_t('Reopen browser', '重新打开浏览器')),
                ),
              ],
            )
          else
            TextButton.icon(
              key: const ValueKey('skydive-sign-in'),
              onPressed: () => unawaited(s.signIn()),
              icon: const Icon(Icons.login_rounded, size: 16),
              label: Text(_t('Sign in with ChatGPT', '登录 ChatGPT')),
            ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('skydive-close'),
            tooltip: _t('Close', '关闭'),
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  // ── Left column: permissions, share target, advanced ─────────────────────

  Widget _leftColumn(ThemeData theme, ColorScheme scheme, bool live) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel(theme, scheme, _t('Permissions', '权限')),
        _permissionRow(
          theme,
          scheme,
          icon: Icons.desktop_windows_outlined,
          title: _t('Screen recording', '屏幕录制'),
          status: _status?.screen,
          statusKey: const ValueKey('skydive-screen-status'),
          busy: _requestingScreen || _checkingStatus,
          onAllow: live ? null : _requestScreen,
        ),
        if (_status?.screen != MacSkydivePermission.granted) ...[
          if (_requestedScreenOnce || _waitingForSettings || _status != null)
            Padding(
              padding: const EdgeInsets.only(left: 30, top: 2, bottom: 4),
              child: Wrap(
                spacing: 4,
                runSpacing: 2,
                children: [
                  TextButton(
                    key: const ValueKey('skydive-open-settings'),
                    onPressed: _openScreenSettings,
                    child: Text(_t('Open System Settings', '打开系统设置')),
                  ),
                  TextButton(
                    key: const ValueKey('skydive-recheck'),
                    onPressed: _checkingStatus ? null : () => unawaited(_refreshStatus()),
                    child: Text(_t('Recheck', '重新检测')),
                  ),
                  if (_requestedScreenOnce)
                    TextButton(
                      key: const ValueKey('skydive-reset-record'),
                      onPressed: _requestingScreen ? null : _resetScreenRecordAndRequest,
                      child: Text(_t('Reset grant & retry', '重置授权记录并重试')),
                    ),
                ],
              ),
            ),
          if (_probe != null && _probe!.preflight && _probe!.ok)
            Padding(
              padding: const EdgeInsets.only(left: 30, bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _t('macOS granted access; restart to apply it.', '系统已授权，需要重启应用生效。'),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('skydive-relaunch'),
                    onPressed: _restarting ? null : _restartApp,
                    child: Text(_t('Restart', '重启应用')),
                  ),
                ],
              ),
            ),
        ],
        _permissionRow(
          theme,
          scheme,
          icon: Icons.mic_none_rounded,
          title: _t('Microphone', '麦克风'),
          status: _status?.microphone,
          statusKey: const ValueKey('skydive-mic-status'),
          busy: _requestingMic,
          onAllow: live ? null : _requestMic,
        ),
        const SizedBox(height: 10),
        _sectionLabel(theme, scheme, _t('Share target', '共享目标')),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const ValueKey('skydive-refresh-targets'),
                onPressed: _loadingTargets || live ? null : () => unawaited(_refreshTargets()),
                icon: _loadingTargets
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: Text(_t('Refresh displays & windows', '刷新显示器与窗口')),
              ),
            ),
          ],
        ),
        if (_targetsError case final err?) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(10)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(err, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer)),
                if (_targetsErrorDiag case final diag?)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(diag, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onErrorContainer.withValues(alpha: 0.8))),
                  ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    TextButton(
                      key: const ValueKey('skydive-targets-retry'),
                      onPressed: _loadingTargets || live ? null : () => unawaited(_refreshTargets()),
                      child: Text(_t('Retry', '重试')),
                    ),
                    if (_status?.screen != MacSkydivePermission.granted)
                      TextButton(
                        onPressed: live ? null : _requestScreen,
                        child: Text(_t('Allow screen recording', '授权屏幕录制')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (_displays.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(_t('Displays', '显示器'), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
          for (final d in _displays) _targetTile(theme, scheme, d, live: live),
        ],
        if (_windows.isNotEmpty) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('skydive-windows-toggle'),
              onPressed: () => setState(() => _showWindows = !_showWindows),
              icon: Icon(_showWindows ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
              label: Text(_showWindows ? _t('Hide windows', '收起窗口') : _t('Windows (${_windows.length})', '窗口（${_windows.length}）')),
            ),
          ),
          if (_showWindows)
            for (final w in _windows.take(24)) _targetTile(theme, scheme, w, live: live),
        ],
        if (_targetsLoaded && _displays.isEmpty && _windows.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _t('No displays or windows were returned.', '没有找到可共享的显示器或窗口。'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (!_targetsLoaded && !_loadingTargets && _targetsError == null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _status?.screen == MacSkydivePermission.granted
                  ? _t('Displays and windows appear here once listed.', '授权后会在这里列出显示器与窗口。')
                  : _t('Allow screen recording to list displays and windows.', '授权屏幕录制后可列出显示器与窗口。'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        _advanced(theme, scheme, live),
      ],
    );
  }

  Widget _sectionLabel(ThemeData theme, ColorScheme scheme, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600)),
  );

  Widget _permissionRow(
    ThemeData theme,
    ColorScheme scheme, {
    required IconData icon,
    required String title,
    required MacSkydivePermission? status,
    required Key statusKey,
    required bool busy,
    VoidCallback? onAllow,
  }) {
    final granted = status == MacSkydivePermission.granted;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 18, color: granted ? scheme.primary : scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: theme.textTheme.bodyMedium)),
          Container(
            key: statusKey,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: granted ? scheme.primaryContainer : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              _permissionLabel(status),
              style: theme.textTheme.labelSmall?.copyWith(color: granted ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
            ),
          ),
          if (!granted)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: TextButton(
                key: ValueKey('${statusKey is ValueKey ? statusKey.value : 'perm'}-allow'),
                onPressed: busy ? null : onAllow,
                child: busy
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_t('Allow', '授权')),
              ),
            ),
        ],
      ),
    );
  }

  String _permissionLabel(MacSkydivePermission? p) => switch (p) {
    MacSkydivePermission.granted => _t('Granted', '已授权'),
    MacSkydivePermission.notDetermined => _t('Not asked', '未申请'),
    MacSkydivePermission.restricted => _t('Restricted', '系统限制'),
    MacSkydivePermission.denied => _t('Not granted', '未授权'),
    null => _t('Checking…', '检测中…'),
  };

  Widget _targetTile(ThemeData theme, ColorScheme scheme, MacCaptureTarget target, {required bool live}) {
    final selected = _target?.kind == target.kind && _target?.id == target.id;
    final isWindow = target.kind == 'window';
    final subtitle = isWindow
        ? '${target.app.isEmpty ? _t('Window', '窗口') : target.app} · ${target.width.toInt()}×${target.height.toInt()}'
        : '${target.width.toInt()}×${target.height.toInt()}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.55) : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey('skydive-target-${target.kind}-${target.id}'),
          borderRadius: BorderRadius.circular(10),
          onTap: live ? null : () => unawaited(_selectTarget(target)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Icon(isWindow ? Icons.web_asset_outlined : Icons.desktop_windows_outlined, size: 18, color: selected ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isWindow ? (target.title.isEmpty ? _t('Untitled window', '未命名窗口') : target.title) : _t('Display ${target.id}', '显示器 ${target.id}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
                      ),
                      Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                if (selected) Icon(Icons.check_circle_rounded, size: 18, color: scheme.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Right column (setup): preview + primary action ────────────────────────

  Widget _rightSetup(ThemeData theme, ColorScheme scheme) {
    final s = _session;
    final target = _target;
    final connecting = s.phase == SkydiveLivePhase.connecting;
    final signedIn = s.signedIn;
    final screenGranted = _status?.screen == MacSkydivePermission.granted;
    final isWindow = target?.kind == 'window';

    final String primaryLabel;
    VoidCallback? primaryAction;
    String? hint;
    if (!signedIn) {
      primaryLabel = _t('Sign in with ChatGPT', '使用 ChatGPT 登录');
      primaryAction = s.phase == SkydiveLivePhase.signingIn ? null : () => unawaited(_startSession());
      hint = _t('Skydive uses your own ChatGPT account and plan.', 'Skydive 使用你自己的 ChatGPT 账号与套餐。');
    } else if (!screenGranted) {
      primaryLabel = _t('Allow screen recording', '授权屏幕录制');
      primaryAction = _requestingScreen ? null : () => unawaited(_requestScreen());
      hint = _t('macOS requires screen recording permission before sharing a display.', '共享显示器前需要 macOS 的屏幕录制权限。');
    } else if (target == null) {
      primaryLabel = _t('Start Skydive', '开始 Skydive');
      primaryAction = null;
      hint = _t('Pick a display or window on the left.', '请在左侧选择一个显示器或窗口。');
    } else {
      primaryLabel = _t('Start Skydive', '开始 Skydive');
      primaryAction = connecting ? null : () => unawaited(_startSession());
      hint = isWindow
          ? _t('Shares only this window.', '只共享这个窗口。')
          : _t('Shares only this display.', '只共享这个显示器。');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Preview
        AspectRatio(
          aspectRatio: 16 / 10,
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
            ),
            clipBehavior: Clip.antiAlias,
            child: _previewContent(theme, scheme),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(
              target == null ? Icons.crop_free_rounded : (isWindow ? Icons.web_asset_outlined : Icons.desktop_windows_outlined),
              size: 16,
              color: target == null ? scheme.onSurfaceVariant : scheme.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                target == null ? _t('No target selected', '尚未选择共享目标') : _t('Sharing: ${target.label}', '将共享：${target.label}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          key: const ValueKey('skydive-start'),
          onPressed: primaryAction,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
          icon: connecting
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(
                  !signedIn
                      ? Icons.login_rounded
                      : (!screenGranted ? Icons.lock_open_rounded : Icons.play_arrow_rounded),
                  size: 18,
                ),
          label: Text(primaryLabel),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(hint, textAlign: TextAlign.center, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ),
        if (s.status case final status? when s.phase == SkydiveLivePhase.connecting) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ],
          ),
        ],
        if (s.error case final err?) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(10)),
            child: Text(err, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer)),
          ),
        ],
        if (_error case final err?) ...[
          const SizedBox(height: 10),
          Text(err, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
        ],
        if (_notice case final notice? when notice.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(notice, style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary)),
        ],
        if (s.phase == SkydiveLivePhase.signingIn) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: scheme.secondaryContainer.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(10)),
            child: Text(
              _t(
                'Finish signing in in your browser (choose your account within 6 minutes); this window updates when the callback arrives.',
                '请在浏览器中完成登录（6 分钟内选择账号），回调到达后本窗口会自动更新。',
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
            ),
          ),
        ],
      ],
    );
  }

  Widget _previewContent(ThemeData theme, ColorScheme scheme) {
    if (_snapshot case final snap?) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.file(
            File(snap.path),
            key: const ValueKey('skydive-preview-image'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (context, error, stack) => Center(
              child: Text(_t('Preview unavailable', '预览不可用'), style: theme.textTheme.bodySmall),
            ),
          ),
          Positioned(
            left: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(6)),
              child: Text(
                _t('Local preview · not uploaded', '本地预览 · 未上传'),
                style: theme.textTheme.labelSmall?.copyWith(color: Colors.white),
              ),
            ),
          ),
        ],
      );
    }
    if (_previewLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(height: 8),
            Text(_t('Capturing a preview…', '正在截取预览…'), style: theme.textTheme.bodySmall),
          ],
        ),
      );
    }
    if (_previewError case final err?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.broken_image_outlined, size: 28, color: scheme.onSurfaceVariant),
              const SizedBox(height: 6),
              Text(err, textAlign: TextAlign.center, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              if (_target != null)
                TextButton(
                  onPressed: () => unawaited(_capturePreview(_target!)),
                  child: Text(_t('Retry preview', '重试预览')),
                ),
            ],
          ),
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.desktop_windows_outlined, size: 34, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
          const SizedBox(height: 8),
          Text(
            _status?.screen == MacSkydivePermission.granted
                ? _t('Select a display or window to see its preview', '选择显示器或窗口后在这里预览')
                : _t('Allow screen recording to preview and share', '授权屏幕录制后可预览并共享'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  // ── Advanced / diagnostics ────────────────────────────────────────────────

  Widget _advanced(ThemeData theme, ColorScheme scheme, bool live) {
    final status = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('skydive-advanced-toggle'),
            onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
            icon: Icon(_showAdvanced ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
            label: Text(_t('Advanced & diagnostics', '高级与诊断')),
          ),
        ),
        if (_showAdvanced) ...[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              TextButton(
                key: const ValueKey('skydive-mic-level'),
                onPressed: _measuringMic || live ? null : () => unawaited(_measureMic()),
                child: Text(_measuringMic ? _t('Measuring…', '测量中…') : _t('Test mic level', '测试麦克风电平')),
              ),
              TextButton(
                key: const ValueKey('skydive-island'),
                onPressed: live ? null : () => unawaited(_toggleIsland()),
                child: Text(_islandShown ? _t('Hide floating bar', '隐藏悬浮控制条') : _t('Show floating bar', '显示悬浮控制条')),
              ),
              TextButton(
                key: const ValueKey('skydive-annotate'),
                onPressed: live || _target == null ? null : () => unawaited(_showTestAnnotation()),
                child: Text(_t('Test guidance overlay', '显示测试标注')),
              ),
              TextButton(
                onPressed: live ? null : () => unawaited(_clearAnnotation()),
                child: Text(_t('Clear overlay', '清除标注')),
              ),
              TextButton(
                key: const ValueKey('skydive-relaunch-adv'),
                onPressed: _restarting ? null : _restartApp,
                child: Text(_t('Restart app', '重启应用')),
              ),
            ],
          ),
          if (_micMeasured)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(value: ((_micLevel ?? 0).clamp(0.0, 1.0)).toDouble(), minHeight: 6),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('${((_micLevel ?? 0) * 100).toStringAsFixed(0)}%', style: theme.textTheme.labelSmall),
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
            child: SelectableText(
              <String>[
                '${_t('App', '应用')}: ${status?.appPath ?? '—'}',
                '${_t('Version', '版本')}: ${status?.version ?? '—'}',
                'cdhash: ${status?.cdhash ?? '—'}',
                'bundle: ${status?.bundleId ?? '—'}',
                'macOS: ${status?.osVersion ?? '—'}',
                'TCC preflight: ${status?.screen.name ?? '—'} · ${_t('mic', '麦克风')}: ${status?.microphone.name ?? '—'}',
                'SCK: ${status?.screenCaptureKit == true ? 'available' : 'unavailable'}${_probe == null ? '' : ' · probe: ${_probe!.diagnostic}'}',
                '${_t('Targets', '目标')}: ${_displays.length} ${_t('displays', '显示器')} / ${_windows.length} ${_t('windows', '窗口')}',
              ].join('\n'),
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
            ),
          ),
        ],
        if (_session.phase == SkydiveLivePhase.connected || live)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => unawaited(_stopAll()),
                icon: Icon(Icons.stop_circle_outlined, size: 16, color: scheme.error),
                label: Text(_t('Stop everything', '全部停止'), style: TextStyle(color: scheme.error)),
              ),
            ),
          ),
      ],
    );
  }
}
