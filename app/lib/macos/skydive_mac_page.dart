// Skydive for Mac — settings/testing page and native host.
//
// Default off and opt-in per action: opening this page never captures a screen
// or the microphone. Cloud realtime sessions are unavailable on this build
// (no service authorization for a third-party macOS client), and the page says
// so instead of offering a button that pretends to connect. The working macOS
// pieces are real: permission flow, display/window selection, a single-frame
// ScreenCaptureKit preview, a microphone level test, the native Live Island and
// the click-through annotation overlay.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'skydive_mac.dart';

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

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
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.all(28),
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 660),
            child: Material(borderRadius: BorderRadius.all(Radius.circular(18)), clipBehavior: Clip.antiAlias, child: MacSkydivePage()),
          ),
        ),
      );
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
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

class _MacSkydivePageState extends ConsumerState<MacSkydivePage> {
  MacSkydiveStatus? _status;
  List<MacCaptureTarget> _displays = const [];
  List<MacCaptureTarget> _windows = const [];
  MacCaptureTarget? _target;
  MacCaptureSnapshot? _snapshot;
  double? _micLevel;
  bool _micMeasured = false;
  bool _islandVisible = false;
  bool _paused = false;
  bool _showWindows = false;
  bool _busy = false;
  String? _notice;
  String? _error;
  StreamSubscription<Map<Object?, Object?>>? _events;

  late MacSkydivePlatform _platformInstance;

  MacSkydivePlatform get _platform => _platformInstance;

  @override
  void initState() {
    super.initState();
    _platformInstance = ref.read(macSkydivePlatformProvider);
    unawaited(_refreshStatus());
    _events = _platform.events.listen(_onEvent);
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    // Closing the page releases the preview frame and any drawings immediately;
    // a visible Live Island stays as the always-available stop control.
    unawaited(_platform.clearAnnotations().catchError((_) {}));
    final snapshot = _snapshot;
    if (snapshot != null) unawaited(_platform.deleteSnapshot(snapshot.path).catchError((_) {}));
    super.dispose();
  }

  void _onEvent(Map<Object?, Object?> event) {
    final type = event['type'];
    if (type == 'pause') {
      setState(() => _paused = !_paused);
      unawaited(_syncIsland());
    } else if (type == 'stop') {
      unawaited(_stopEverything(_t('Stopped from the floating controls', '已从悬浮控制条停止')));
    } else if (type == 'annotationDismissed') {
      if (mounted) setState(() => _notice = _t('Guidance overlay dismissed', '标注层已自动消失'));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on MacSkydiveException catch (e) {
      if (mounted) {
        setState(() => _error = e.serviceUnavailable
            ? _t(
                'Realtime media is not wired into this macOS build yet, so no session was started (ChatGPT sign-in and the service handshake were verified separately).',
                '当前 macOS 构建尚未接入 Skydive 实时媒体管线，未启动会话（ChatGPT 登录与服务握手已单独验证可用）。',
              )
            : _t('${e.message} (${e.code})', '操作失败：${e.message}（${e.code}）'));
      }
    } catch (e) {
      if (mounted) setState(() => _error = '${e.runtimeType}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshStatus() async {
    await _run(() async {
      final status = await _platform.status();
      if (mounted) setState(() => _status = status);
    });
  }

  Future<void> _requestScreen() async {
    await _run(() async {
      final granted = await _platform.requestScreenPermission();
      await _refreshStatus();
      if (mounted) {
        setState(() {
          if (!granted) {
            _error = _t(
              'Screen recording was not granted. Allow DSH Go in System Settings → Privacy & Security → Screen Recording, then try again.',
              '屏幕录制权限未授予。请在 系统设置 → 隐私与安全性 → 屏幕录制 中允许 DSH Go 后重试。',
            );
          }
        });
      }
    });
  }

  Future<void> _openScreenSettings() async {
    try {
      await Process.run('open', ['x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture']);
    } catch (_) {}
  }

  Future<void> _requestMic() async {
    await _run(() async {
      await _platform.requestMicrophonePermission();
      await _refreshStatus();
    });
  }

  Future<void> _loadTargets() async {
    await _run(() async {
      final targets = await _platform.listCaptureTargets();
      if (!mounted) return;
      setState(() {
        _displays = targets.displays;
        _windows = targets.windows;
        _notice = _t(
          '${targets.displays.length} display(s), ${targets.windows.length} window(s). Nothing is shared until you pick one.',
          '找到 ${targets.displays.length} 个显示器、${targets.windows.length} 个窗口。选择前不会共享任何内容。',
        );
      });
    });
  }

  Future<void> _capturePreview() async {
    final target = _target;
    if (target == null) return;
    await _run(() async {
      final old = _snapshot;
      if (old != null) unawaited(_platform.deleteSnapshot(old.path).catchError((_) {}));
      final snapshot = await _platform.captureSnapshot(target);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _notice = _t('Single frame captured locally; nothing was uploaded.', '已在本地截取单帧，未上传任何内容。');
      });
    });
  }

  Future<void> _closePreview() async {
    final snapshot = _snapshot;
    if (mounted) setState(() => _snapshot = null);
    if (snapshot != null) {
      await _platform.deleteSnapshot(snapshot.path).catchError((_) {});
    }
  }

  Future<void> _measureMic() async {
    await _run(() async {
      final level = await _platform.measureMicLevel();
      if (!mounted) return;
      setState(() {
        _micMeasured = level != null;
        _micLevel = level;
        _notice = level == null
            ? _t('The microphone produced no input.', '麦克风没有输入信号。')
            : _t('Measured for a moment and released the microphone immediately.', '已短暂测量并立即释放麦克风。');
      });
    });
  }

  Future<void> _syncIsland() async {
    if (!_islandVisible) return;
    final target = _target;
    await _platform.showIsland(
      status: _paused ? _t('Paused', '已暂停') : _t('Local preview only', '仅本地预览'),
      scope: target == null ? _t('No screen shared', '未选择画面') : target.label,
      microphone: _status?.microphone == MacSkydivePermission.granted ? _t('Mic ready', '麦克风可用') : _t('Mic off', '麦克风关'),
      paused: _paused,
    );
  }

  Future<void> _toggleIsland() async {
    await _run(() async {
      if (_islandVisible) {
        await _platform.hideIsland();
        if (mounted) setState(() => _islandVisible = false);
      } else {
        if (mounted) setState(() => _islandVisible = true);
        await _syncIsland();
      }
    });
  }

  Future<void> _showAnnotation() async {
    final target = _target;
    if (target == null) return;
    await _run(() async {
      await _platform.showAnnotation(
        target: target,
        paused: _paused,
        items: const [
          MacAnnotationItem.rect(x: 0.18, y: 0.24, w: 0.32, h: 0.22),
          MacAnnotationItem.arrow(x: 0.60, y: 0.36, w: 0.68, h: 0.52),
          MacAnnotationItem.text(x: 0.22, y: 0.52, text: 'Skydive guidance'),
        ],
      );
      if (mounted) {
        setState(() => _notice = _t(
          'Guidance layer is click-through and excluded from capture (no visual recursion).',
          '标注层可穿透、不阻塞操作，并且不会被再次采集（无画面递归）。',
        ));
      }
    });
  }

  Future<void> _clearAnnotation() async {
    await _run(() async => _platform.clearAnnotations());
  }

  Future<void> _startCloudSession() async {
    // Reaches the native layer, which refuses: shown here only so the honest
    // failure path is exercised instead of a fake success.
    await _run(() => _platform.startSession());
  }

  Future<void> _stopEverything([String? reason]) async {
    await _closePreview();
    await _platform.clearAnnotations().catchError((_) {});
    if (_islandVisible) {
      await _platform.hideIsland().catchError((_) {});
    }
    await _platform.stopSession().catchError((_) {});
    if (!mounted) return;
    setState(() {
      _islandVisible = false;
      _paused = false;
      _micLevel = null;
      _micMeasured = false;
      _notice = reason ?? _t('Stopped; all local captures and overlays were released.', '已停止，并释放全部本地采集与标注层。');
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _status;
    final screenGranted = status?.screen == MacSkydivePermission.granted;
    final micGranted = status?.microphone == MacSkydivePermission.granted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 10, 8),
          child: Row(
            children: [
              Icon(Icons.auto_awesome_motion_rounded, size: 20, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(_t('Skydive for Mac (Beta)', 'Skydive for Mac（测试版）'), style: theme.textTheme.titleMedium)),
              TextButton.icon(
                key: const ValueKey('skydive-stop-all'),
                onPressed: _busy ? null : () => unawaited(_stopEverything()),
                icon: Icon(Icons.stop_circle_outlined, size: 18, color: scheme.error),
                label: Text(_t('Stop all', '立即停止'), style: TextStyle(color: scheme.error)),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
                child: Text(
                  _t(
                    'Realtime cloud sessions are not wired into this macOS build yet: ChatGPT sign-in and the Skydive service handshake were verified in isolated testing, but the native H.264 screen/microphone media pipeline and session UI are still being built. Nothing here starts a fake session or borrows another client\'s identity. The local macOS pieces below are real and only run when you press a button. Nothing is sent to DSH Insights.',
                    'Skydive 实时云端会话尚未在 macOS 接入：ChatGPT 登录与 Skydive 服务握手已在隔离测试中验证通过，但本机构建的 H.264 屏幕/麦克风实时媒体管线与会话界面尚未完成；这里不会伪造会话，也不会冒用其他客户端身份。下面的本地 macOS 能力是真实的，只在你按下按钮时运行；不会向 DSH Insights 发送任何屏幕、语音或标注内容。',
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 12),
              _section(
                theme,
                _t('1 · Permissions', '1 · 系统权限'),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _row(
                      _t('Screen recording', '屏幕录制'),
                      _permLabel(status?.screen),
                      action: screenGranted
                          ? null
                          : TextButton(onPressed: _busy ? null : () => unawaited(_requestScreen()), child: Text(_t('Allow', '授权'))),
                    ),
                    if (status?.screen == MacSkydivePermission.denied)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => unawaited(_openScreenSettings()),
                          child: Text(_t('Open System Settings → Screen Recording', '打开 系统设置 → 屏幕录制')),
                        ),
                      ),
                    _row(
                      _t('Microphone', '麦克风'),
                      _permLabel(status?.microphone),
                      action: micGranted
                          ? null
                          : TextButton(onPressed: _busy ? null : () => unawaited(_requestMic()), child: Text(_t('Allow', '授权'))),
                    ),
                  ],
                ),
              ),
              _section(
                theme,
                _t('2 · Screen & window selection', '2 · 选择共享画面'),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _busy || !screenGranted ? null : () => unawaited(_loadTargets()),
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: Text(_t('List displays & windows', '刷新显示器与窗口')),
                        ),
                        const SizedBox(width: 8),
                        if (_target != null)
                          TextButton(
                            onPressed: () => setState(() => _target = null),
                            child: Text(_t('Clear selection', '清除选择')),
                          ),
                      ],
                    ),
                    if (_target != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('${_t('Selected', '已选择')}: ${_target!.label}', style: theme.textTheme.bodySmall),
                      ),
                    if (_displays.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(_t('Displays', '显示器'), style: theme.textTheme.labelMedium),
                      for (final d in _displays) _targetTile(d),
                    ],
                    if (_windows.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      TextButton(
                        onPressed: () => setState(() => _showWindows = !_showWindows),
                        child: Text(_showWindows ? _t('Hide windows', '收起窗口列表') : _t('Show ${_windows.length} windows', '展开 ${_windows.length} 个窗口')),
                      ),
                      if (_showWindows)
                        for (final w in _windows.take(20)) _targetTile(w),
                    ],
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _t('Only the display or window you select is used, never expanded automatically.', '只使用你明确选择的显示器或窗口，不会自动扩大范围。'),
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              _section(
                theme,
                _t('3 · Local capabilities', '3 · 本地能力测试'),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('skydive-preview'),
                          onPressed: _busy || _target == null ? null : () => unawaited(_capturePreview()),
                          icon: const Icon(Icons.photo_camera_outlined, size: 16),
                          label: Text(_t('Single-frame preview', '单帧画面预览')),
                        ),
                        FilledButton.tonalIcon(
                          key: const ValueKey('skydive-mic-level'),
                          onPressed: _busy || !micGranted ? null : () => unawaited(_measureMic()),
                          icon: const Icon(Icons.mic_none_rounded, size: 16),
                          label: Text(_t('Test mic level', '测试麦克风电平')),
                        ),
                        FilledButton.tonalIcon(
                          key: const ValueKey('skydive-island'),
                          onPressed: _busy ? null : () => unawaited(_toggleIsland()),
                          icon: const Icon(Icons.picture_in_picture_alt_outlined, size: 16),
                          label: Text(_islandVisible ? _t('Hide Live Island', '隐藏悬浮控制条') : _t('Show Live Island', '显示悬浮控制条')),
                        ),
                        FilledButton.tonalIcon(
                          key: const ValueKey('skydive-annotate'),
                          onPressed: _busy || _target == null ? null : () => unawaited(_showAnnotation()),
                          icon: const Icon(Icons.gesture_rounded, size: 16),
                          label: Text(_t('Show guidance overlay', '显示视觉标注')),
                        ),
                        TextButton(
                          onPressed: _busy ? null : () => unawaited(_clearAnnotation()),
                          child: Text(_t('Clear overlay', '清除标注')),
                        ),
                      ],
                    ),
                    if (_snapshot case final snap?) ...[
                      const SizedBox(height: 10),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(
                              File(snap.path),
                              width: 200,
                              height: 120,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const SizedBox(width: 200, height: 120, child: Icon(Icons.broken_image_outlined)),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${snap.width} × ${snap.height} · ${snap.bytes} B', style: theme.textTheme.bodySmall),
                                Text(_t('Temporary file, deleted when closed.', '临时文件，关闭时删除。'), style: theme.textTheme.bodySmall),
                                TextButton(
                                  onPressed: () => unawaited(_closePreview()),
                                  child: Text(_t('Close preview', '关闭预览')),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_micMeasured) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(
                              value: (_micLevel ?? 0).clamp(0.0, 1.0).toDouble(),
                              minHeight: 6,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text('${((_micLevel ?? 0) * 100).toStringAsFixed(0)}%', style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              _section(
                theme,
                _t('4 · Realtime session', '4 · 实时会话'),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        FilledButton.icon(
                          key: const ValueKey('skydive-start'),
                          onPressed: _busy ? null : () => unawaited(_startCloudSession()),
                          icon: const Icon(Icons.play_arrow_rounded, size: 16),
                          label: Text(_t('Start live session (unavailable)', '开始实时会话（不可用）')),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _t('Disabled: no service authorization', '未开放：缺少服务授权'),
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _t(
                        'The entry stays visibly unavailable rather than simulating success. Voice input, annotations and screen capture never leave this Mac.',
                        '该入口明确保持不可用，不模拟成功；语音、标注与屏幕画面都不会离开本机。',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (_notice case final notice?)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(notice, style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary)),
                ),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                ),
              if (_paused)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_t('Paused: overlays wait for you to resume or stop.', '已暂停：标注等待恢复或停止。'), style: theme.textTheme.bodySmall),
                ),
            ],
          ),
        ),
      ],
    );
  }

  String _permLabel(MacSkydivePermission? p) => switch (p) {
    MacSkydivePermission.granted => _t('Granted', '已授权'),
    MacSkydivePermission.notDetermined => _t('Not asked yet', '尚未询问'),
    MacSkydivePermission.restricted => _t('Restricted by system', '受系统限制'),
    _ => _t('Denied', '已拒绝'),
  };

  Widget _section(ThemeData theme, String title, Widget child) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        child,
      ],
    ),
  );

  Widget _row(String label, String value, {Widget? action}) => Row(
    children: [
      Expanded(child: Text(label)),
      Text(value, style: Theme.of(context).textTheme.bodySmall),
      if (action != null) action,
    ],
  );

  Widget _targetTile(MacCaptureTarget t) {
    final selected = _target == t;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 18),
      title: Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${t.width.toInt()}×${t.height.toInt()} @${t.scale}x', style: Theme.of(context).textTheme.labelSmall),
      onTap: _busy
          ? null
          : () {
              setState(() => _target = t);
              unawaited(_syncIsland());
            },
    );
  }
}
