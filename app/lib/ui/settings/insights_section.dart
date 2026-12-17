// 设置 › 隐私与分享 › DSH Insights 产品分析: the independent, opt-in
// analytics built for DSH Go Mac (lib/insights/). Its consent, install ID,
// queue and server are independent from the upstream usage statistics above.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../insights/insights_config.dart';
import '../../insights/insights_controller.dart';
import '../../insights/insights_models.dart';
import '../../l10n/l10n.dart';
import 'index/spots.dart';
import 'settings_widgets.dart';

class InsightsSection extends ConsumerWidget {
  const InsightsSection({super.key});

  String _kindLabel(L10n l10n, String kind) => switch (kind) {
    'app_open' => l10n.insightsKindActive,
    'model_use' => l10n.insightsKindModel,
    'feature_use' => l10n.insightsKindFeature,
    'update_event' => l10n.insightsKindUpdate,
    'stability' => l10n.insightsKindStability,
    _ => kind,
  };

  String _time(DateTime at) {
    final local = at.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _showData(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    ref.read(insightsProvider.notifier).recordFeature(InsightsFeature.insights);
    final items = ref.read(insightsProvider.notifier).queuedItems();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.insightsDataTitle),
        content: SizedBox(
          width: 420,
          child: items.isEmpty
              ? Text(l10n.insightsDataEmpty)
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final item in items)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text(
                            '${item.day} · ${_kindLabel(l10n, item.kind)} · ${item.name} ×${item.count}',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonClose))],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.insightsDeleteConfirmTitle),
        content: Text(l10n.insightsDeleteConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(l10n.commonDelete)),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(insightsProvider.notifier).deleteData();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(insightsProvider);
    final controller = ref.read(insightsProvider.notifier);
    final statusLabel = switch (state.consent) {
      InsightsConsent.granted => l10n.insightsStatusGranted,
      InsightsConsent.denied => l10n.insightsStatusDenied,
      InsightsConsent.undecided => l10n.insightsStatusUndecided,
    };
    final subtitle = switch (state.consent) {
      InsightsConsent.granted => '${l10n.insightsStatusGranted} · ${l10n.insightsToggleOnSubtitle}',
      InsightsConsent.denied => '${l10n.insightsStatusDenied} · ${l10n.insightsToggleDeniedSubtitle}',
      InsightsConsent.undecided => l10n.insightsToggleSubtitle,
    };
    final deletePending =
        state.deleteStatus == InsightsDeleteStatus.pending || state.deleteStatus == InsightsDeleteStatus.failed;
    final pendingLine = state.pendingEvents > 0
        ? '\n${l10n.insightsPendingCount(state.pendingDays, state.pendingEvents)}'
        : '';
    final sentLine = state.lastSentAt == null
        ? '\n${l10n.insightsNeverSent}'
        : '\n${l10n.insightsLastSent(_time(state.lastSentAt!))}';
    return SettingsSection(
      title: l10n.insightsSection,
      footer: Text(
        '${l10n.insightsFooter}\n\n${l10n.insightsPrivacyVersion(insightsPrivacyVersion)}$sentLine$pendingLine',
      ),
      children: [
        SettingsSwitchTile(
          key: const ValueKey('insights-toggle'),
          spot: Spots.insightsToggle,
          title: l10n.insightsToggleTitle,
          subtitle: subtitle,
          value: state.enrolled,
          onChanged: (on) => unawaited(on ? controller.enable() : controller.disable()),
        ),
        if (state.hasIdentity || state.pendingEvents > 0)
          SettingsTile(
            key: const ValueKey('insights-view-data'),
            title: l10n.insightsViewData,
            subtitle: l10n.insightsViewDataSubtitle,
            chevron: true,
            onTap: () => unawaited(_showData(context, ref)),
          ),
        if (state.hasIdentity || deletePending)
          SettingsTile(
            key: const ValueKey('insights-delete'),
            title: l10n.insightsDelete,
            subtitle: switch (state.deleteStatus) {
              InsightsDeleteStatus.failed => l10n.insightsDeleteFailed,
              InsightsDeleteStatus.pending => l10n.insightsDeletePending,
              InsightsDeleteStatus.none => l10n.insightsDeleteSubtitle,
            },
            danger: true,
            value: state.deleteStatus == InsightsDeleteStatus.none ? null : Text(statusLabel),
            onTap: () => unawaited(
              state.deleteStatus == InsightsDeleteStatus.failed
                  ? controller.deleteData()
                  : _confirmDelete(context, ref),
            ),
          ),
      ],
    );
  }
}
