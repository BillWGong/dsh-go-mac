// macOS Mission Control and Deliverables Center: one place to see what is
// running, what is waiting for the person, and which deliverables were actually
// verified on disk. Tasks are driven by real state, never by a running flag
// flipping to false.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../state/chat_state.dart';
import '../state/connection_state.dart';
import '../state/hosts_state.dart';
import '../state/session_attention_state.dart';
import '../state/sessions_state.dart';
import '../ui/chat/render/diff_view.dart' show DiffView;
import 'mac_tasks.dart';
import 'quick_task.dart';

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

class MacTaskCenterRequest extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state = state + 1;
}

final macTaskCenterRequestProvider = NotifierProvider<MacTaskCenterRequest, int>(MacTaskCenterRequest.new);

/// Wraps the app root and opens the center whenever the menu bar asks for it.
class MacTaskCenterHost extends ConsumerStatefulWidget {
  const MacTaskCenterHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MacTaskCenterHost> createState() => _MacTaskCenterHostState();
}

class _MacTaskCenterHostState extends ConsumerState<MacTaskCenterHost> {
  bool _open = false;

  Future<void> _show() async {
    if (_open || !mounted) return;
    _open = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => const TaskCenterDialog(),
      );
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(macTaskCenterRequestProvider, (previous, next) {
      if (next > (previous ?? 0)) unawaited(_show());
    });
    return widget.child;
  }
}

Future<void> revealInFinder(String path) async {
  try {
    await Process.run('open', ['-R', path]);
  } catch (_) {}
}

/// Opens the original workspace folder in Finder. Only a directory is opened:
/// deliverables themselves are never launched.
Future<void> openInFolder(String path) async {
  try {
    await Process.run('open', [path]);
  } catch (_) {}
}

String _fmt(DateTime? t) {
  if (t == null) return '—';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.month}/${t.day} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String _duration(Duration d) {
  final s = d.isNegative ? Duration.zero : d;
  if (s.inSeconds < 60) return '${s.inSeconds}s';
  if (s.inMinutes < 60) return '${s.inMinutes}m ${s.inSeconds % 60}s';
  return '${s.inHours}h ${s.inMinutes % 60}m';
}

String _shortSession(String? id) => id == null || id.isEmpty ? '—' : (id.length <= 8 ? id : id.substring(0, 8));

/// Why a task is in its current state, in the person's language, from real
/// record fields only (no invented reasons).
String _statusDetail(MacTaskRecord task) {
  final en = AppLocale.isEnglish;
  switch (task.status) {
    case MacTaskStatus.running:
      return en ? 'Running now.' : '正在执行。';
    case MacTaskStatus.waitingApproval:
      return en ? 'Waiting for you to approve a tool call.' : '等待你批准一次工具调用。';
    case MacTaskStatus.waitingInput:
      return en ? 'Waiting for your answer to continue.' : '等待你的回答后继续。';
    case MacTaskStatus.disconnected:
      return en
          ? 'Connection to the engine dropped; reconnecting and waiting for the result.'
          : '与引擎的连接中断，正在重连并等待结果。';
    case MacTaskStatus.interrupted:
      return en ? 'The app quit before this task ended; its outcome is unknown.' : '应用退出时任务尚未结束，结果未知。';
    case MacTaskStatus.failed:
      final error = task.error?.trim() ?? '';
      if (error.isEmpty) return en ? 'The turn failed.' : '任务执行失败。';
      return en ? 'Error: $error' : '错误：$error';
    case MacTaskStatus.cancelled:
      return en ? 'Cancelled before it finished.' : '任务在完成前被取消。';
    case MacTaskStatus.completed:
      return task.verified ? '' : (en ? 'Finished; deliverables were not verified.' : '已结束；交付物未通过验证。');
    case MacTaskStatus.readyForReview:
      return en ? 'Finished with verified deliverables; waiting for you to accept.' : '已结束并核验交付物，等待你验收。';
  }
}

String _size(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

Widget _tag(ColorScheme scheme, String text, {Color? color}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
  decoration: BoxDecoration(color: (color ?? scheme.primary).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(6)),
  child: Text(text, style: TextStyle(fontSize: 11, color: color ?? scheme.primary)),
);

class TaskCenterDialog extends ConsumerStatefulWidget {
  const TaskCenterDialog({super.key});

  @override
  ConsumerState<TaskCenterDialog> createState() => _TaskCenterDialogState();
}

class _TaskCenterDialogState extends ConsumerState<TaskCenterDialog> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tasks = ref.watch(macTaskRegistryProvider);
    final pending = ref.watch(pendingInteractionsProvider);
    final session = ref.watch(currentSessionProvider);
    final host = ref.watch(activeHostProvider);
    final running = session == null ? false : ref.watch(chatProvider(session).select((s) => s.running));
    final connection = session == null ? null : ref.watch(activeConnectionProvider).value;
    final attention = <String, PendingKind>{...pending};
    if (session != null && running) attention.putIfAbsent(session, () => PendingKind.question);
    final hostLabel = host.isLocal ? _t('This Mac', '本机') : (host.name?.isNotEmpty == true ? host.name! : _t('Remote host', '远程主机'));

    return Dialog(
      insetPadding: const EdgeInsets.all(28),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop(),
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 640),
          child: Material(
            color: scheme.surfaceContainerHigh,
            elevation: 18,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                  child: Row(
                    children: [
                      Icon(Icons.task_alt_rounded, size: 20, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _t('Mission Control & Deliverables', '任务中心 · 交付中心'),
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: _t('Clear local records', '清除本地记录'),
                        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                        onPressed: tasks.isEmpty
                            ? null
                            : () async {
                                await ref.read(macTaskRegistryProvider.notifier).clearAll();
                                if (context.mounted) setState(() {});
                              },
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: SegmentedButton<int>(
                    segments: [
                      ButtonSegment(value: 0, icon: const Icon(Icons.sensors_rounded, size: 16), label: Text(_t('Active & history', '任务与状态'))),
                      ButtonSegment(value: 1, icon: const Icon(Icons.folder_copy_outlined, size: 16), label: Text(_t('Deliverables', '交付物'))),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => setState(() => _tab = s.first),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    children: [
                      if (_tab == 0) ...[
                        // Needs-attention first: waiting approvals/questions and the running turn.
                        if (connection == null && session != null && !running)
                          _banner(
                            scheme,
                            Icons.link_off_rounded,
                            _t('Connection is not ready', '连接尚未就绪'),
                            _t('Reconnect the host to continue; drafts stay saved locally.', '重新连接主机后可继续，未发送草稿保存在本机。'),
                            action: TextButton(
                              onPressed: () {
                                ref.read(currentSessionProvider.notifier).select(session);
                                Navigator.of(context).maybePop();
                              },
                              child: Text(_t('Open session', '打开会话')),
                            ),
                          ),
                        if (session != null && running)
                          _card(
                            scheme,
                            Icons.play_circle_outline_rounded,
                            _t('Running: current session', '运行中：当前会话'),
                            '$hostLabel · ${host.isLocal ? (ref.watch(activeConnectionProvider).value?.isLocal == true ? _t('Local engine', '本机引擎') : _t('Connecting', '连接中')) : 'SSH/Relay'}',
                            chips: [MacTaskStatus.running.label],
                            actions: [
                              TextButton(
                                onPressed: () => unawaited(ref.read(chatProvider(session).notifier).cancel()),
                                child: Text(_t('Stop', '停止')),
                              ),
                            ],
                          ),
                        for (final entry in attention.entries)
                          if (!(entry.key == session && running))
                            _card(
                              scheme,
                              entry.value == PendingKind.approval ? Icons.verified_user_outlined : Icons.help_outline_rounded,
                              entry.value == PendingKind.approval
                                  ? _t('Waiting for approval', '等待你的批准')
                                  : entry.value == PendingKind.plan
                                  ? _t('Waiting for plan review', '等待确认计划')
                                  : _t('Waiting for input', '等待你的输入'),
                              _t('Another session needs you', '有会话需要你处理'),
                              chips: [entry.value.label],
                              actions: [
                                TextButton(
                                  onPressed: () {
                                    ref.read(currentSessionProvider.notifier).select(entry.key);
                                    Navigator.of(context).maybePop();
                                  },
                                  child: Text(_t('Handle', '去处理')),
                                ),
                              ],
                            ),
                        if (!running && attention.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              _t('Nothing is waiting for you right now.', '当前没有需要你处理的任务。'),
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        const SizedBox(height: 8),
                        Text(_t('Recent tasks', '最近任务'), style: theme.textTheme.titleSmall),
                        const SizedBox(height: 6),
                        if (tasks.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                              _t('Quick tasks appear here with their real outcome.', '用 ⌥Space 发起的快速任务会出现在这里，并记录真实结果。'),
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          )
                        else
                          for (final task in tasks.reversed) _taskCard(context, task),
                      ] else ...[
                        if (tasks.every((t) => t.deliverables.isEmpty && t.checks.isEmpty))
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              _t(
                                'Verified files show up after a quick task finishes. Unverified runs stay marked as such.',
                                '快速任务结束后会列出经核验的文件；无法核验的会明确标注为未验证。',
                              ),
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        for (final task in tasks.reversed)
                          if (task.deliverables.isNotEmpty || task.checks.isNotEmpty) _deliveryCard(context, scheme, task),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _banner(ColorScheme scheme, IconData icon, String title, String subtitle, {Widget? action}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onErrorContainer)),
                Text(subtitle, style: TextStyle(fontSize: 12, color: scheme.onErrorContainer)),
              ],
            ),
          ),
          if (action != null) action,
        ],
      ),
    );
  }

  Widget _card(ColorScheme scheme, IconData icon, String title, String subtitle, {List<String> chips = const [], List<Widget> actions = const []}) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
        child: Row(
          children: [
            Icon(icon, size: 20, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                    for (final chip in chips) _chip(scheme, chip),
                  ]),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }

  Widget _chip(ColorScheme scheme, String text, {Color? color}) => _tag(scheme, text, color: color);

  Widget _taskCard(BuildContext context, MacTaskRecord task) {
    final scheme = Theme.of(context).colorScheme;
    final status = task.status;
    final active = task.isActive;
    final color = switch (status) {
      MacTaskStatus.readyForReview => Colors.green,
      MacTaskStatus.failed => scheme.error,
      MacTaskStatus.cancelled => scheme.onSurfaceVariant,
      MacTaskStatus.disconnected || MacTaskStatus.interrupted => Colors.orange,
      _ => scheme.primary,
    };
    final next = _nextSessionId(task.sessionId);
    final canOpen = !task.remote && next != null;
    final detail = _statusDetail(task);
    final firstDeliverable = task.deliverables.isEmpty ? null : task.deliverables.first.path;
    final firstOnDisk = firstDeliverable != null && deliverableState(firstDeliverable) == DeliverableState.onDisk;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: canOpen
            ? () {
                ref.read(currentSessionProvider.notifier).select(next);
                Navigator.of(context).maybePop();
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(active ? Icons.autorenew_rounded : Icons.check_circle_outline_rounded, size: 18, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      task.title.isEmpty ? _t('Quick task', '快速任务') : task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  _chip(scheme, status == MacTaskStatus.completed && task.acceptedAt != null ? _t('Accepted', '已验收') : status.label, color: color),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${task.hostLabel}${task.projectDir == null ? '' : ' · ${task.projectDir}'} · ${_t('Session', '会话')} ${_shortSession(task.sessionId)}\n'
                '${_t('Started', '开始')} ${_fmt(task.startedAt)} · ${_t('Last activity', '最近活动')} ${_fmt(task.lastActivity)} · ${_t('Elapsed', '耗时')} ${_duration(task.duration)}'
                '${task.endedAt == null ? '' : ' · ${_t('Ended', '结束')} ${_fmt(task.endedAt)}'}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(detail, style: TextStyle(fontSize: 12, color: status == MacTaskStatus.failed ? scheme.error : scheme.onSurfaceVariant)),
              ],
              if (task.prompt.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(task.prompt.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
              ],
              if (task.checks.isNotEmpty) ...[
                const SizedBox(height: 6),
                for (final check in task.checks)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(check.passed ? Icons.check_rounded : Icons.close_rounded, size: 14, color: check.passed ? Colors.green : scheme.error),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '${check.label}${check.detail == null ? '' : ' · ${check.detail}'}',
                          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      task.deliverables.isNotEmpty
                          ? _t('${task.deliverables.length} verified file(s)', '${task.deliverables.length} 个已核验文件')
                          : task.verified
                          ? _t('Verified', '交付物已验证')
                          : _t('Not verified', '交付物未验证'),
                      style: TextStyle(fontSize: 12, color: task.verified ? Colors.green : scheme.onSurfaceVariant),
                    ),
                  ),
                  if (firstDeliverable != null)
                    TextButton(
                      onPressed: firstOnDisk ? () => unawaited(revealInFinder(firstDeliverable)) : null,
                      child: Text(_t('Finder', '在 Finder 中显示')),
                    ),
                  if (canOpen)
                    TextButton(
                      onPressed: () {
                        ref.read(currentSessionProvider.notifier).select(next);
                        Navigator.of(context).maybePop();
                      },
                      child: Text(_t('Open session', '查看原会话')),
                    ),
                  if (task.prompt.trim().isNotEmpty)
                    TextButton(
                      onPressed: () {
                        ref.read(quickTaskPrefillProvider.notifier).set(task.prompt);
                        Navigator.of(context).maybePop();
                        ref.read(quickTaskRequestProvider.notifier).open();
                      },
                      child: Text(_t('Continue', '继续任务')),
                    ),
                  if (task.status == MacTaskStatus.readyForReview)
                    FilledButton.tonal(
                      onPressed: () => unawaited(ref.read(macTaskRegistryProvider.notifier).accept(task.id)),
                      child: Text(_t('Accept', '验收')),
                    ),
                  IconButton(
                    tooltip: _t('Remove record', '删除记录'),
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () => unawaited(ref.read(macTaskRegistryProvider.notifier).remove(task.id)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _deliveryCard(BuildContext context, ColorScheme scheme, MacTaskRecord task) {
    final next = _nextSessionId(task.sessionId);
    final canOpen = !task.remote && next != null;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(task.title.isEmpty ? _t('Quick task', '快速任务') : task.title, style: const TextStyle(fontWeight: FontWeight.w600))),
                _chip(scheme, task.verified ? _t('Verified', '已验证') : _t('Not verified', '未验证'), color: task.verified ? Colors.green : scheme.onSurfaceVariant),
              ],
            ),
            Text(
              '${task.hostLabel} · ${task.projectDir ?? '—'} · ${_t('Session', '会话')} ${_shortSession(task.sessionId)} · ${_t('Ended', '结束')} ${_fmt(task.endedAt)}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            if (task.deliverables.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final d in task.deliverables) _DeliverableRow(deliverable: d, projectDir: task.projectDir),
            ],
            if (task.checks.isNotEmpty) ...[
              const SizedBox(height: 4),
              for (final c in task.checks)
                Text(
                  '${c.passed ? '✓' : '✗'} ${c.label}${c.detail == null ? '' : ' · ${c.detail}'}',
                  style: TextStyle(fontSize: 12, color: c.passed ? Colors.green : scheme.error),
                ),
            ],
            if (task.remote || !task.verified) ...[
              const SizedBox(height: 4),
              Text(_t('No reliable evidence on this Mac: left unverified.', '本机没有可靠证据，保留为未验证。'), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            ],
            if ((task.projectDir?.isNotEmpty ?? false) || canOpen) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  if (task.projectDir case final dir? when dir.isNotEmpty)
                    TextButton(
                      onPressed: () => unawaited(openInFolder(dir)),
                      child: Text(_t('Open workspace', '打开原工作区')),
                    ),
                  if (canOpen)
                    TextButton(
                      onPressed: () {
                        ref.read(currentSessionProvider.notifier).select(next);
                        Navigator.of(context).maybePop();
                      },
                      child: Text(_t('Open conversation', '返回原会话')),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  String? _nextSessionId(String? id) {
    if (id == null) return null;
    final list = ref.read(sessionsProvider).value;
    if (list == null) return null;
    for (final s in list) {
      if (s.sessionId == id) return id;
    }
    final current = ref.read(currentSessionProvider);
    return current == id ? id : null;
  }
}

/// One recorded deliverable: its real state on disk right now (on disk,
/// moved/deleted, or not accessible), Finder reveal, and — when it lives in a
/// git work tree with local changes — a read-only diff view.
class _DeliverableRow extends StatefulWidget {
  const _DeliverableRow({required this.deliverable, required this.projectDir});

  final MacDeliverable deliverable;
  final String? projectDir;

  @override
  State<_DeliverableRow> createState() => _DeliverableRowState();
}

class _DeliverableRowState extends State<_DeliverableRow> {
  late DeliverableState _state;
  late Future<String?> _diff;

  @override
  void initState() {
    super.initState();
    _state = deliverableState(widget.deliverable.path);
    _diff = gitDiffForDeliverable(widget.deliverable.path, widget.projectDir);
  }

  Future<void> _showDiff() async {
    final diff = await _diff;
    if (!mounted || diff == null) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 560),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.deliverable.name,
                        style: Theme.of(dialogContext).textTheme.titleSmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.of(dialogContext).maybePop(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: DiffView(diffText: diff),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final d = widget.deliverable;
    final en = AppLocale.isEnglish;
    final stateTag = switch (_state) {
      DeliverableState.onDisk => _tag(scheme, en ? 'On disk' : '核验', color: Colors.green),
      DeliverableState.missing => _tag(scheme, en ? 'Moved or deleted' : '已删除或移动', color: Colors.orange),
      DeliverableState.inaccessible => _tag(scheme, en ? 'Not accessible' : '无法访问', color: scheme.error),
    };
    return Row(
      children: [
        Icon(
          _state == DeliverableState.onDisk ? Icons.insert_drive_file_outlined : Icons.file_present_outlined,
          size: 14,
          color: _state == DeliverableState.onDisk ? null : scheme.onSurfaceVariant,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            '${d.name} · ${d.kind} · ${_size(d.sizeBytes)}${_state == DeliverableState.onDisk ? '' : ' · ${d.path}'}',
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
        ),
        stateTag,
        FutureBuilder<String?>(
          future: _diff,
          builder: (context, snapshot) {
            final diff = snapshot.data;
            if (diff == null || diff.isEmpty) return const SizedBox.shrink();
            return TextButton(onPressed: _showDiff, child: Text(en ? 'Diff' : '差异'));
          },
        ),
        TextButton(
          onPressed: _state == DeliverableState.onDisk ? () => unawaited(revealInFinder(d.path)) : null,
          child: Text(en ? 'Show' : '显示'),
        ),
      ],
    );
  }
}
