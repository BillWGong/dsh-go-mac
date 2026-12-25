// macOS 快速任务：菜单栏「快速任务」按钮或全局快捷键 ⌥Space 唤起，
// 把一句话交给当前会话/某个 Agent，或新建对话发送后直接看到进度。
// 只使用应用自身的会话与连接状态，不读取剪贴板、屏幕或其他应用内容。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../insights/insights_controller.dart';
import '../insights/insights_models.dart';
import '../l10n/l10n.dart';
import '../runtime/local_paths.dart';
import '../state/chat_state.dart';
import '../state/hosts_state.dart';
import '../state/sessions_state.dart';
import '../state/workspaces_state.dart';
import 'mac_tasks.dart';

/// 递增的唤起请求：菜单栏 / 全局快捷键让它 +1，[MacQuickTaskHost] 据此弹窗。
class QuickTaskRequest extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state = state + 1;
}

final quickTaskRequestProvider = NotifierProvider<QuickTaskRequest, int>(QuickTaskRequest.new);

/// Text to pre-fill the next quick task with ("继续任务" from the task center).
class QuickTaskPrefill extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? value) => state = value;
}

final quickTaskPrefillProvider = NotifierProvider<QuickTaskPrefill, String?>(QuickTaskPrefill.new);

/// 包在应用根页外层，负责在收到请求时打开 [QuickTaskDialog]。
class MacQuickTaskHost extends ConsumerStatefulWidget {
  const MacQuickTaskHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MacQuickTaskHost> createState() => _MacQuickTaskHostState();
}

class _MacQuickTaskHostState extends ConsumerState<MacQuickTaskHost> {
  bool _open = false;

  Future<void> _show() async {
    if (_open || !mounted) return;
    _open = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => const QuickTaskDialog(),
      );
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(quickTaskRequestProvider, (previous, next) {
      if (next > (previous ?? 0)) unawaited(_show());
    });
    return widget.child;
  }
}


class QuickTaskDialog extends ConsumerStatefulWidget {
  const QuickTaskDialog({super.key});

  @override
  ConsumerState<QuickTaskDialog> createState() => _QuickTaskDialogState();
}

class _QuickTaskDialogState extends ConsumerState<QuickTaskDialog> {
  final _text = TextEditingController();
  final _files = TextEditingController();
  final _command = TextEditingController();
  final _focus = FocusNode();
  bool _sending = false;
  bool _showConditions = false;
  bool? _useCurrent;
  String? _error;

  @override
  void initState() {
    super.initState();
    final prefill = ref.read(quickTaskPrefillProvider);
    if (prefill != null && prefill.isNotEmpty) {
      _text.text = prefill;
      ref.read(quickTaskPrefillProvider.notifier).set(null);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _files.dispose();
    _command.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<DeliveryCondition> _conditions() {
    if (!_showConditions) return const [];
    return [
      for (final line in _files.text.split('\n'))
        if (line.trim().isNotEmpty) DeliveryCondition.file(line.trim()),
      if (_command.text.trim().isNotEmpty) DeliveryCondition.command(_command.text.trim()),
    ];
  }

  String? _projectDir(String? sessionId, bool local) {
    if (!local || sessionId == null) return null;
    String? dir;
    final rows = ref.read(sessionsProvider).value;
    if (rows != null) {
      for (final row in rows) {
        if (row.sessionId == sessionId) {
          dir = row.cwd;
          break;
        }
      }
    }
    if (dir == null || dir.isEmpty) {
      for (final workspace in ref.read(workspacesProvider).workspaces) {
        if (workspace.sessionIds.contains(sessionId) && workspace.path.isNotEmpty) {
          dir = workspace.path;
          break;
        }
      }
    }
    if (dir == null || dir.isEmpty || dir == LocalPaths.home) return null;
    return Directory(dir).existsSync() ? dir : null;
  }

  Future<void> _recordTask({
    required String text,
    required String target,
    required bool local,
    required String hostName,
    required List<DeliveryCondition> conditions,
  }) async {
    final dir = _projectDir(target, local);
    final host = ref.read(activeHostProvider);
    await ref.read(macTaskRegistryProvider.notifier).begin(
      title: text.split('\n').first.trim(),
      prompt: text,
      kind: MacTaskKind.quickTask,
      sessionId: target,
      projectDir: dir,
      hostId: switch (host) { HostRef(:final kind, :final id) => '$kind:$id' },
      hostLabel: hostName,
      remote: !local,
      conditions: conditions,
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final session = ref.read(currentSessionProvider);
    final useCurrent = _useCurrent ?? session != null;
    final host = ref.read(activeHostProvider);
    final hostName = host.isLocal
        ? context.l10n.shellQuickTaskLocalHost
        : (host.name?.isNotEmpty == true ? host.name! : context.l10n.commonRemoteHost);
    final conditions = _conditions();
    setState(() {
      _sending = true;
      _error = null;
    });
    String? taskSession;
    try {
      var ok = false;
      if (useCurrent && session != null) {
        taskSession = session;
        // Baseline snapshot and delivery conditions are recorded before the
        // request leaves, so verification only accepts files changed by this task.
        await _recordTask(text: text, target: session, local: host.isLocal, hostName: hostName, conditions: conditions);
        ok = await ref.read(chatProvider(session).notifier).send(text);
      } else {
        final id = await ref.read(sessionsProvider.notifier).create();
        taskSession = id;
        ref.read(currentSessionProvider.notifier).select(id);
        await _recordTask(text: text, target: id, local: host.isLocal, hostName: hostName, conditions: conditions);
        // 新会话由 ChatScreen 挂起后才会连上 ChatController；短暂等待它可发送。
        for (var i = 0; i < 50 && !ok; i++) {
          if (!mounted) return;
          ok = await ref.read(chatProvider(id).notifier).send(text);
          if (!ok) await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
      if (!mounted) return;
      if (ok) {
        ref.read(insightsProvider.notifier).recordFeature(InsightsFeature.quickTask);
        Navigator.of(context).pop();
      } else {
        ref.read(macTaskRegistryProvider.notifier).noteTurnEnded(taskSession, MacTaskOutcome.failed, error: 'send failed');
        setState(() {
          _sending = false;
          _error = context.l10n.shellQuickTaskError;
        });
      }
    } catch (_) {
      ref.read(macTaskRegistryProvider.notifier).noteTurnEnded(taskSession, MacTaskOutcome.failed, error: 'send failed');
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = context.l10n.shellQuickTaskError;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = ref.watch(currentSessionProvider);
    final host = ref.watch(activeHostProvider);
    final hostName = host.isLocal
        ? l10n.shellQuickTaskLocalHost
        : (host.name?.isNotEmpty == true ? host.name! : l10n.commonRemoteHost);
    final useCurrent = _useCurrent ?? session != null;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Material(
          color: scheme.surfaceContainerHigh,
          elevation: 18,
          shadowColor: Colors.black54,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.bolt_rounded, size: 20, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(l10n.shellQuickTaskTitle, style: theme.textTheme.titleMedium)),
                    Text(
                      hostName,
                      style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: _sending ? null : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      visualDensity: VisualDensity.compact,
                      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): () {
                      if (!_sending) Navigator.of(context).pop();
                    },
                  },
                  child: TextField(
                    key: const ValueKey('quick-task-input'),
                    controller: _text,
                    focusNode: _focus,
                    autofocus: true,
                    enabled: !_sending,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => unawaited(_send()),
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      hintText: l10n.shellQuickTaskHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                if (session != null) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        key: const ValueKey('quick-task-current'),
                        label: Text(l10n.shellQuickTaskTargetCurrent),
                        selected: useCurrent,
                        onSelected: _sending ? null : (_) => setState(() => _useCurrent = true),
                      ),
                      ChoiceChip(
                        key: const ValueKey('quick-task-new'),
                        label: Text(l10n.shellQuickTaskTargetNew),
                        selected: !useCurrent,
                        onSelected: _sending ? null : (_) => setState(() => _useCurrent = false),
                      ),
                    ],
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n.shellQuickTaskTargetNew,
                    style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 8),
                InkWell(
                  onTap: _sending ? null : () => setState(() => _showConditions = !_showConditions),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(_showConditions ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(
                          _showConditions ? '交付条件（可选）' : '添加交付条件（可选）',
                          style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showConditions) ...[
                  TextField(
                    key: const ValueKey('quick-task-files'),
                    controller: _files,
                    enabled: !_sending,
                    minLines: 1,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: '需要生成或更新的文件（每行一个，相对项目目录）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('quick-task-command'),
                    controller: _command,
                    enabled: !_sending,
                    decoration: const InputDecoration(
                      labelText: '验收命令（退出码 0 才算通过，可选）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                if (_error case final error?) ...[
                  const SizedBox(height: 10),
                  Text(error, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.shellQuickTaskShortcutHint,
                        style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      key: const ValueKey('quick-task-send'),
                      onPressed: _sending ? null : () => unawaited(_send()),
                      icon: _sending
                          ? const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 16),
                      label: Text(_sending ? l10n.shellQuickTaskSending : l10n.shellQuickTaskSend),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

