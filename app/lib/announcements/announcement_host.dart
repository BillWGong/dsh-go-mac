// AnnouncementHost — mounted once around the app home. After a short delay
// (never on the cold-start path) it loads the cached feed, refreshes when due
// and, for an important announcement not yet seen at this revision, opens one
// closable dialog. Ordinary announcements stay non-blocking: the unread mark
// lives on 设置 › 公告中心.
//
// It stays out of the way of the other launch moments: first-run onboarding,
// the update sheet (launchNoticeShownProvider) and an open sheet/page all
// postpone the dialog to the next launch; the unread badge still appears.

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../macos/window_chrome.dart';
import '../state/notify_state.dart' show launchNoticeShownProvider;
import '../state/onboarding_state.dart';
import 'announcement_state.dart';
import 'announcements.dart';

/// Test-only switch (the desktop UI flag is off under `flutter test`).
@visibleForTesting
bool debugAnnouncementsEnabled = false;

/// Announcements are a macOS desktop feature; hidden in tests unless enabled.
bool get announcementsUiEnabled => macDesktopUi || debugAnnouncementsEnabled;

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

enum AnnouncementChoice { read, mute, open, dismiss }

String announcementDate(DateTime utc) {
  final local = utc.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}

/// Type / level labels used by the dialog and 公告中心.
String announcementTypeLabel(AnnouncementType type) => switch (type) {
  AnnouncementType.general => _t('Announcement', '公告'),
  AnnouncementType.important => _t('Important', '重要通知'),
  AnnouncementType.update => _t('Release', '版本更新'),
  AnnouncementType.maintenance => _t('Maintenance', '服务维护'),
  AnnouncementType.festival => _t('Event', '节日活动'),
};

String announcementLevelLabel(AnnouncementLevel level) => switch (level) {
  AnnouncementLevel.low => _t('Low', '一般'),
  AnnouncementLevel.normal => _t('Normal', '普通'),
  AnnouncementLevel.high => _t('Important', '重要'),
};

IconData announcementTypeIcon(AnnouncementType type) => switch (type) {
  AnnouncementType.general => Icons.campaign_outlined,
  AnnouncementType.important => Icons.priority_high_rounded,
  AnnouncementType.update => Icons.system_update_alt_rounded,
  AnnouncementType.maintenance => Icons.build_outlined,
  AnnouncementType.festival => Icons.celebration_outlined,
};

Color announcementTone(BuildContext context, Announcement a) {
  final scheme = Theme.of(context).colorScheme;
  return switch (a.type) {
    AnnouncementType.important => scheme.error,
    AnnouncementType.maintenance => scheme.tertiary,
    AnnouncementType.update => scheme.primary,
    AnnouncementType.festival => scheme.secondary,
    AnnouncementType.general => scheme.onSurfaceVariant,
  };
}

/// Small pill (icon + label) used in the list and the dialog.
class AnnouncementChip extends StatelessWidget {
  const AnnouncementChip({super.key, required this.label, required this.icon, required this.color});

  final String label;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(color: color.withValues(alpha: 0.12), shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
            Text(label, style: theme.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

/// Opens the dialog for one important announcement. Returns the choice the
/// person made (null when dismissed by tapping outside).
Future<AnnouncementChoice?> showAnnouncementDialog(BuildContext context, Announcement a) {
  final english = AppLocale.isEnglish;
  return showDialog<AnnouncementChoice>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final scheme = theme.colorScheme;
      final tone = announcementTone(dialogContext, a);
      return Dialog(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 18,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 14, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AnnouncementChip(label: announcementTypeLabel(a.type), icon: announcementTypeIcon(a.type), color: tone),
                  if (a.level == AnnouncementLevel.high) ...[
                    const SizedBox(width: 6),
                    AnnouncementChip(label: announcementLevelLabel(a.level), icon: Icons.flag_outlined, color: scheme.error),
                  ],
                  const Spacer(),
                  IconButton(
                    key: const ValueKey('announcement-dialog-close'),
                    tooltip: _t('Close', '关闭'),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(dialogContext).pop(AnnouncementChoice.dismiss),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(a.titleFor(english: english), style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                      announcementDate(a.publishedAt),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: SingleChildScrollView(
                        child: SelectableText(
                          a.bodyFor(english: english),
                          style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  children: [
                    if (a.dismissible)
                      TextButton(
                        key: const ValueKey('announcement-dialog-mute'),
                        onPressed: () => Navigator.of(dialogContext).pop(AnnouncementChoice.mute),
                        child: Text(_t("Don't show again", '不再提醒')),
                      ),
                    const Spacer(),
                    if (a.action != null) ...[
                      OutlinedButton.icon(
                        key: const ValueKey('announcement-dialog-open'),
                        onPressed: () => Navigator.of(dialogContext).pop(AnnouncementChoice.open),
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: Text(a.action!.labelFor(english: english)),
                      ),
                      const SizedBox(width: 8),
                    ],
                    FilledButton(
                      key: const ValueKey('announcement-dialog-ok'),
                      onPressed: () => Navigator.of(dialogContext).pop(AnnouncementChoice.read),
                      child: Text(_t('Got it', '知道了')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class AnnouncementHost extends ConsumerStatefulWidget {
  const AnnouncementHost({super.key, required this.child, this.firstDelay = const Duration(seconds: 10)});

  final Widget child;

  /// Wait after the first frame before touching the feed: cold start and the
  /// engine stay untouched.
  final Duration firstDelay;

  @override
  ConsumerState<AnnouncementHost> createState() => _AnnouncementHostState();
}

class _AnnouncementHostState extends ConsumerState<AnnouncementHost> {
  Timer? _timer;
  bool _offering = false;

  @override
  void initState() {
    super.initState();
    if (announcementsUiEnabled) {
      _timer = Timer(widget.firstDelay, () => unawaited(_check()));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    if (!mounted || _offering || !announcementsUiEnabled) return;
    // First-run onboarding: no popup on top of it.
    final onboarding = ref.read(onboardingPrefsProvider);
    if (!onboarding.loaded || !onboarding.welcomeSeen) return;
    if ((WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) != AppLifecycleState.resumed) return;
    final controller = ref.read(announcementsProvider.notifier);
    try {
      await controller.ensureLoaded();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    // The update sheet (or another launch notice) already took this launch.
    if (ref.read(launchNoticeShownProvider)) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final s = ref.read(announcementsProvider);
    final now = ref.read(announcementClockProvider)();
    final version = ref.read(announcementVersionProvider);
    Announcement? offer;
    for (final a in s.active(now: now, version: version)) {
      if (!a.wantsPopup) continue;
      if (s.hasPopped(a) || s.isMuted(a) || s.isClosed(a) || s.isRead(a)) continue;
      offer = a;
      break;
    }
    if (offer == null) return;
    _offering = true;
    final target = offer;
    try {
      ref.read(launchNoticeShownProvider.notifier).set(true);
      final choice = await showAnnouncementDialog(context, target);
      await controller.markPopped(target);
      switch (choice) {
        case AnnouncementChoice.read:
          await controller.markRead(target);
        case AnnouncementChoice.mute:
          await controller.mute(target);
        case AnnouncementChoice.open:
          await controller.markRead(target);
          final url = target.action?.url;
          if (url != null) {
            try {
              await launchUrl(url, mode: LaunchMode.externalApplication);
            } catch (_) {}
          }
        case AnnouncementChoice.dismiss:
        case null:
          break;
      }
    } finally {
      _offering = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
