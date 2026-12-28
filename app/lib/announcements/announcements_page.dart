// 公告中心 — the announcement center page: current announcements, history,
// read / close / don't-show-again actions and a manual refresh.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../ui/common/list_page_row.dart';
import '../ui/settings/settings_widgets.dart';
import '../ui/shell/page_frame.dart';
import '../ui/update/update_tiles.dart' show UpdateBadge;
import 'announcement_host.dart';
import 'announcement_state.dart';
import 'announcements.dart';

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

/// Settings row for 公告中心: opens the page, loads the feed lazily and shows a
/// restrained unread badge.
class AnnouncementsSettingsTile extends ConsumerStatefulWidget {
  const AnnouncementsSettingsTile({super.key, required this.icon, required this.tint});

  final IconData icon;
  final int tint;

  @override
  ConsumerState<AnnouncementsSettingsTile> createState() => _AnnouncementsSettingsTileState();
}

class _AnnouncementsSettingsTileState extends ConsumerState<AnnouncementsSettingsTile> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(ref.read(announcementsProvider.notifier).ensureLoaded());
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(announcementsProvider);
    final now = ref.read(announcementClockProvider)();
    final version = ref.watch(announcementVersionProvider);
    final unread = state.unreadCount(now: now, version: version);
    return SettingsTile(
      key: const ValueKey('settings-announcements'),
      icon: widget.icon,
      tint: widget.tint,
      title: _t('Announcements', '公告中心'),
      value: unread > 0
          ? UpdateBadge(_t(unread == 1 ? '1 new' : '$unread new', '$unread 条未读'))
          : null,
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AnnouncementsPage())),
    );
  }
}

class AnnouncementsPage extends ConsumerStatefulWidget {
  const AnnouncementsPage({super.key});

  @override
  ConsumerState<AnnouncementsPage> createState() => _AnnouncementsPageState();
}

class _AnnouncementsPageState extends ConsumerState<AnnouncementsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(ref.read(announcementsProvider.notifier).ensureLoaded());
    });
  }

  Future<void> _open(Announcement a) async {
    final url = a.action?.url;
    if (url == null) return;
    await ref.read(announcementsProvider.notifier).markRead(a);
    try {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(_t('Could not open the link.', '无法打开链接。'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(announcementsProvider);
    final now = ref.read(announcementClockProvider)();
    final version = ref.watch(announcementVersionProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = state.active(now: now, version: version);
    final history = state.history(now: now, version: version);
    final controller = ref.read(announcementsProvider.notifier);
    return AppPage.list(
      title: _t('Announcements', '公告中心'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  [
                    if (state.fetchedAt case final at?) _t('Updated ${announcementDate(at)}', '更新于 ${announcementDate(at)}'),
                    if (state.error != null) _t('Offline · showing the last saved copy', '网络不可用，显示上次缓存的内容'),
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('announcements-refresh'),
                onPressed: state.refreshing ? null : () => unawaited(controller.refresh(force: true)),
                icon: state.refreshing
                    ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: Text(_t('Refresh', '刷新')),
              ),
            ],
          ),
        ),
        if (!state.loaded)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))),
          )
        else ...[
          if (active.isNotEmpty)
            ListPageCard(
              title: _t('Current', '当前公告'),
              children: [for (final a in active) _AnnouncementTile(announcement: a, active: true, onOpen: _open)],
            ),
          if (history.isNotEmpty)
            ListPageCard(
              title: _t('History', '历史公告'),
              children: [for (final a in history) _AnnouncementTile(announcement: a, active: false, onOpen: _open)],
            ),
          if (active.isEmpty && history.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 40, 24, 40),
              child: Center(
                child: Text(
                  _t('No announcements yet.', '暂无公告。'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Text(
            _t(
              'Official announcements from DSH Go Mac. They are read-only, never carry scripts, and collect no device information.',
              '来自 DSH Go Mac 官方的只读公告，不包含脚本，也不会收集任何设备信息。',
            ),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _AnnouncementTile extends ConsumerWidget {
  const _AnnouncementTile({required this.announcement, required this.active, required this.onOpen});

  final Announcement announcement;
  final bool active;
  final Future<void> Function(Announcement) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final english = AppLocale.isEnglish;
    final state = ref.watch(announcementsProvider);
    final controller = ref.read(announcementsProvider.notifier);
    final a = announcement;
    final unread = active && state.isUnread(a, now: ref.read(announcementClockProvider)(), version: ref.read(announcementVersionProvider));
    final muted = state.isMuted(a);
    final closed = state.isClosed(a);
    final tone = announcementTone(context, a);
    final small = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (unread) ...[
                Container(
                  key: ValueKey('announcement-unread-${a.id}'),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
              ],
              AnnouncementChip(label: announcementTypeLabel(a.type), icon: announcementTypeIcon(a.type), color: tone),
              if (a.level == AnnouncementLevel.high) ...[
                const SizedBox(width: 6),
                AnnouncementChip(label: announcementLevelLabel(a.level), icon: Icons.flag_outlined, color: scheme.error),
              ],
              if (closed) ...[
                const SizedBox(width: 6),
                AnnouncementChip(label: _t('Closed', '已关闭'), icon: Icons.archive_outlined, color: scheme.onSurfaceVariant),
              ] else if (muted) ...[
                const SizedBox(width: 6),
                AnnouncementChip(label: _t('Muted', '不再提醒'), icon: Icons.notifications_off_outlined, color: scheme.onSurfaceVariant),
              ],
              const Spacer(),
              Text(announcementDate(a.publishedAt), style: small),
            ],
          ),
          const SizedBox(height: 8),
          Text(a.titleFor(english: english), style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          SelectableText(a.bodyFor(english: english), style: theme.textTheme.bodyMedium?.copyWith(height: 1.55)),
          if (a.action != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: ValueKey('announcement-open-${a.id}'),
                onPressed: () => unawaited(onOpen(a)),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text(a.action!.labelFor(english: english)),
              ),
            ),
          ],
          if (active) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!state.isRead(a))
                  TextButton(
                    key: ValueKey('announcement-read-${a.id}'),
                    onPressed: () => unawaited(controller.markRead(a)),
                    child: Text(_t('Mark as read', '标为已读')),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.done_rounded, size: 14, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(_t('Read', '已读'), style: small),
                      ],
                    ),
                  ),
                if (a.dismissible && !muted)
                  TextButton(
                    key: ValueKey('announcement-mute-${a.id}'),
                    onPressed: () => unawaited(controller.mute(a)),
                    child: Text(_t("Don't show again", '不再提醒')),
                  ),
                TextButton(
                  key: ValueKey('announcement-close-${a.id}'),
                  onPressed: () => unawaited(controller.close(a)),
                  child: Text(_t('Close', '关闭')),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
