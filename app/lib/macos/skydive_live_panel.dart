// Skydive for Mac — realtime session panel (login, start/stop, captions, interrupt).

import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'skydive_mac.dart';
import 'skydive_session.dart';

class SkydiveLivePanel extends StatefulWidget {
  const SkydiveLivePanel({super.key, required this.platform, required this.target});

  final MacSkydivePlatform platform;
  final MacCaptureTarget? target;

  @override
  State<SkydiveLivePanel> createState() => SkydiveLivePanelState();
}

class SkydiveLivePanelState extends State<SkydiveLivePanel> {
  late final SkydiveLiveSession _session;
  final TextEditingController _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    _session = SkydiveLiveSession(platform: widget.platform)..addListener(_changed);
    unawaited(_session.init());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    _session.dispose();
    _text.dispose();
    super.dispose();
  }

  String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

  bool get _busy => _session.phase == SkydiveLivePhase.signingIn || _session.phase == SkydiveLivePhase.connecting;
  bool get _live => _session.phase == SkydiveLivePhase.connected;

  /// Stops the live session from the page-level "stop all" control.
  Future<void> stop() => _session.stop(notice: _t('Stopped; screen, microphone and overlays were released.', '已停止，屏幕、麦克风与标注层均已释放。'));

  Future<void> _start() async {
    await _session.start(target: widget.target);
  }

  Future<void> _sendText() async {
    final value = _text.text;
    if (value.trim().isEmpty) return;
    _text.clear();
    await _session.sendText(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final s = _session;
    final target = widget.target;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              s.signedIn ? Icons.verified_user_outlined : Icons.account_circle_outlined,
              size: 18,
              color: s.signedIn ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                s.signedIn
                    ? _t('ChatGPT signed in (${s.creds!.planLabel})', 'ChatGPT 已登录（${s.creds!.planLabel}）')
                    : _t('Not signed in', '未登录 ChatGPT'),
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (!s.signedIn && s.phase == SkydiveLivePhase.signingIn)
              Wrap(
                spacing: 6,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('skydive-reopen-browser'),
                    onPressed: () => unawaited(s.reopenBrowser()),
                    icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                    label: Text(_t('Reopen browser', '重新打开浏览器')),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: null,
                    icon: const Icon(Icons.hourglass_top_rounded, size: 16),
                    label: Text(_t('Waiting for browser…', '等待浏览器授权…')),
                  ),
                ],
              )
            else if (!s.signedIn)
              FilledButton.tonalIcon(
                key: const ValueKey('skydive-sign-in'),
                onPressed: _busy ? null : () => unawaited(s.signIn()),
                icon: const Icon(Icons.login_rounded, size: 16),
                label: Text(_t('Sign in with ChatGPT', '使用 ChatGPT 登录')),
              )
            else
              TextButton(
                key: const ValueKey('skydive-sign-out'),
                onPressed: _busy ? null : () => unawaited(s.signOut()),
                child: Text(_t('Sign out', '退出登录')),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              key: const ValueKey('skydive-start'),
              onPressed: _busy || _live ? null : () => unawaited(_start()),
              icon: const Icon(Icons.play_arrow_rounded, size: 16),
              label: Text(_t('Start live session', '开始实时会话')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-stop'),
              onPressed: _busy || _live ? () => unawaited(s.stop(notice: _t('Stopped; screen, microphone and overlays were released.', '已停止，屏幕、麦克风与标注层均已释放。'))) : null,
              icon: Icon(Icons.stop_circle_outlined, size: 16, color: scheme.error),
              label: Text(_t('Stop', '停止'), style: TextStyle(color: scheme.error)),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-mute'),
              onPressed: _live ? () => unawaited(s.setMuted(!s.muted)) : null,
              icon: Icon(s.muted ? Icons.mic_off_rounded : Icons.mic_rounded, size: 16),
              label: Text(s.muted ? _t('Unmute', '取消静音') : _t('Mute', '静音')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-pause-video'),
              onPressed: _live ? () => unawaited(s.setVideoPaused(!s.videoPaused)) : null,
              icon: Icon(s.videoPaused ? Icons.play_circle_outline_rounded : Icons.pause_circle_outline_rounded, size: 16),
              label: Text(s.videoPaused ? _t('Resume sharing', '恢复共享') : _t('Pause sharing', '暂停共享')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-interrupt'),
              onPressed: _live ? () => unawaited(s.interrupt()) : null,
              icon: const Icon(Icons.front_hand_rounded, size: 16),
              label: Text(_t('Interrupt AI', '打断 AI')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          target == null
              ? _t('Pick a display in step 2 first; the live session shares that whole display.', '请先在第 2 步选择一个「显示器」；实时会话共享该显示器。')
              : target.kind == 'display'
              ? _t('Shares: ${target.label} · mic on · screen never leaves this Mac except to the Skydive service.', '共享：${target.label} · 麦克风开启 · 画面只发送给 Skydive 服务。')
              : _t('Live sessions currently share a whole display (window capture is not supported yet).', '实时会话目前需要共享整个显示器（暂不支持窗口级共享）。'),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        if (s.status case final status?) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(_live ? Icons.circle : Icons.radio_button_unchecked, size: 10, color: _live ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(child: Text(status, style: theme.textTheme.bodySmall)),
            ],
          ),
        ],
        if (s.error case final error?) ...[
          const SizedBox(height: 4),
          Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
        ],
        if (s.liveCaption case final live? when live.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
            child: Text(live, style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
          ),
        ],
        if (s.captions.isNotEmpty) ...[
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final c in s.captions.reversed.take(12).toList().reversed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '${c.role == 'you' ? _t('You', '你') : (c.role == 'system' ? _t('System', '系统') : 'AI')}: ${c.text}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('skydive-live-input'),
                controller: _text,
                enabled: _live,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _live ? _t('Type to the AI (optional)…', '给 AI 输入文字（可选）…') : _t('Start a session to type to the AI', '开始会话后可输入文字'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => unawaited(_sendText()),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: const ValueKey('skydive-live-send'),
              onPressed: _live ? () => unawaited(_sendText()) : null,
              icon: const Icon(Icons.send_rounded, size: 18),
              tooltip: _t('Send', '发送'),
            ),
          ],
        ),
        if (s.annotationsVisible)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(_t('AI guidance overlay shown (${s.annotationCount})', '已显示 AI 视觉标注（${s.annotationCount}）'), style: theme.textTheme.bodySmall),
                ),
                TextButton(
                  key: const ValueKey('skydive-live-clear-annotations'),
                  onPressed: () => unawaited(s.clearAnnotations()),
                  child: Text(_t('Clear guidance', '清除标注')),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
