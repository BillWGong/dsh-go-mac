// Skydive for Mac — live session view: status, captions, controls and typed input.
//
// Rendered inside the Skydive desktop page while a session is connecting or
// connected. The session itself is owned by the page (`SkydiveLiveSession`),
// so closing the page or pressing "End session" releases every capture.

import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'skydive_session.dart';

class SkydiveLivePanel extends StatefulWidget {
  const SkydiveLivePanel({super.key, required this.session});

  final SkydiveLiveSession session;

  @override
  State<SkydiveLivePanel> createState() => _SkydiveLivePanelState();
}

class _SkydiveLivePanelState extends State<SkydiveLivePanel> {
  final TextEditingController _text = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  @override
  void dispose() {
    _text.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

  Future<void> _send() async {
    final value = _text.text;
    if (value.trim().isEmpty) return;
    _text.clear();
    await widget.session.sendText(value);
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final s = widget.session;
    final connecting = s.phase == SkydiveLivePhase.connecting;
    final live = s.phase == SkydiveLivePhase.connected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Status
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              if (connecting)
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              else
                Icon(Icons.circle, size: 10, color: live ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.status ?? (connecting ? _t('Connecting…', '正在连接…') : _t('Live', '实时会话')),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              if (live)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(999)),
                  child: Text(
                    _t('LIVE', '实时'),
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
        ),
        if (s.error case final error?) ...[
          const SizedBox(height: 8),
          Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
        ],
        if (s.liveCaption case final liveText? when liveText.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(liveText, style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
          ),
        ],
        // Controls
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('skydive-mute'),
              onPressed: live ? () => unawaited(s.setMuted(!s.muted)) : null,
              icon: Icon(s.muted ? Icons.mic_off_rounded : Icons.mic_rounded, size: 16),
              label: Text(s.muted ? _t('Unmute', '取消静音') : _t('Mute', '静音')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-pause-video'),
              onPressed: live ? () => unawaited(s.setVideoPaused(!s.videoPaused)) : null,
              icon: Icon(s.videoPaused ? Icons.play_circle_outline_rounded : Icons.pause_circle_outline_rounded, size: 16),
              label: Text(s.videoPaused ? _t('Resume sharing', '恢复共享') : _t('Pause sharing', '暂停共享')),
            ),
            OutlinedButton.icon(
              key: const ValueKey('skydive-interrupt'),
              onPressed: live ? () => unawaited(s.interrupt()) : null,
              icon: const Icon(Icons.front_hand_rounded, size: 16),
              label: Text(_t('Interrupt AI', '打断 AI')),
            ),
            FilledButton.tonalIcon(
              key: const ValueKey('skydive-stop'),
              onPressed: () => unawaited(
                s.stop(
                  notice: _t('Stopped; screen, microphone and overlays were released.', '已停止，屏幕、麦克风与标注层均已释放。'),
                ),
              ),
              icon: Icon(Icons.stop_circle_outlined, size: 16, color: scheme.error),
              label: Text(_t('End session', '结束会话'), style: TextStyle(color: scheme.error)),
            ),
          ],
        ),
        // Captions
        if (s.captions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(_t('Captions', '字幕'), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 4),
          Container(
            constraints: const BoxConstraints(minHeight: 72, maxHeight: 200),
            decoration: BoxDecoration(
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(10),
            ),
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              itemCount: s.captions.length,
              itemBuilder: (context, index) {
                final c = s.captions[index];
                final label = c.role == 'you' ? _t('You', '你') : (c.role == 'system' ? _t('System', '系统') : 'AI');
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '$label  ',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: c.role == 'system' ? scheme.tertiary : scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        TextSpan(text: c.text, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        if (s.annotationsVisible) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.gesture_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _t('AI guidance overlay shown (${s.annotationCount})', '已显示 AI 视觉标注（${s.annotationCount}）'),
                  style: theme.textTheme.bodySmall,
                ),
              ),
              TextButton(
                key: const ValueKey('skydive-live-clear-annotations'),
                onPressed: () => unawaited(s.clearAnnotations()),
                child: Text(_t('Clear guidance', '清除标注')),
              ),
            ],
          ),
        ],
        // Typed input
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('skydive-live-input'),
                controller: _text,
                focusNode: _inputFocus,
                enabled: live,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => unawaited(_send()),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: live ? _t('Type to the AI (optional)…', '给 AI 输入文字（可选）…') : _t('Available once the session is live', '会话连接后可输入文字'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              key: const ValueKey('skydive-live-send'),
              onPressed: live ? () => unawaited(_send()) : null,
              icon: const Icon(Icons.send_rounded, size: 18),
              tooltip: _t('Send', '发送'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _t(
            'Screen video and microphone audio go only to the Skydive service over WebRTC. Captions and guidance overlays stay on this Mac.',
            '屏幕画面与麦克风音频只通过 WebRTC 发送给 Skydive 服务；字幕与视觉标注只在本机显示。',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
