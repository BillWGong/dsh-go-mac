// First-launch & post-upgrade download-source notice.
//
// On the Mac port it states plainly that DSH Go Mac is an independently
// maintained third-party macOS port (not the upstream Android app and not an
// official DeepSeek product), names the only trusted release channel (this
// project's GitHub repository Releases) and keeps the upstream attribution.
// The upstream Android wording is kept below for non-Mac builds.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/app_info.dart';
import '../../links/link_opener.dart';
import '../common/fade_in.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'onboarding_scaffold.dart';

/// Full-screen download-source notice shown once on fresh installs (right
/// after the welcome screen) and once to existing users on their first launch
/// after upgrading.
class OfficialChannelsPage extends ConsumerWidget {
  const OfficialChannelsPage({super.key, required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (AppInfo.isMacPort) return _MacSourceNotice(onContinue: onContinue);
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    return OnboardingScaffold(
      showRuntime: false,
      children: [
        const Spacer(),
        FadeSlideIn(
          index: 0,
          child: OnboardingHeader(
            icon: AppIcons.securityWarning,
            iconBackground: colors.warningContainer,
            iconColor: colors.onWarningContainer,
            title: l10n.shellOfficialChannelsTitle,
            message: l10n.shellOfficialChannelsMessage,
          ),
        ),
        const SizedBox(height: 20),
        FadeSlideIn(
          index: 1,
          child: SettingsSection(
            margin: EdgeInsets.zero,
            title: l10n.shellOfficialDownloadSection,
            children: [
              _channelTile(
                context,
                ref,
                key: 'official-channel-github',
                title: l10n.shellOfficialGithubRepo,
                subtitle: AppInfo.officialRepoHost,
                url: AppInfo.officialRepoUrl,
              ),
              _channelTile(
                context,
                ref,
                key: 'official-channel-website',
                title: l10n.shellOfficialWebsite,
                subtitle: AppInfo.officialWebsiteHost,
                url: AppInfo.officialWebsiteUrl,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        FadeSlideIn(
          index: 2,
          child: SettingsSection(
            margin: EdgeInsets.zero,
            title: l10n.shellOfficialAuthorSection(AppInfo.author),
            children: [
              _channelTile(
                context,
                ref,
                key: 'official-channel-bilibili',
                title: l10n.hubAboutBilibili,
                subtitle: AppInfo.authorBilibiliName,
                url: AppInfo.authorBilibiliUrl,
              ),
              _channelTile(
                context,
                ref,
                key: 'official-channel-x',
                title: l10n.hubAboutX,
                subtitle: AppInfo.authorXHandle,
                url: AppInfo.authorXUrl,
              ),
              _channelTile(
                context,
                ref,
                key: 'official-channel-author-github',
                title: l10n.hubAboutGithub,
                subtitle: '@${AppInfo.author}',
                url: AppInfo.authorGithubUrl,
              ),
            ],
          ),
        ),
        const Spacer(flex: 2),
        const SizedBox(height: 20),
        FadeSlideIn(
          index: 3,
          child: FilledButton(
            key: const ValueKey('official-channels-continue'),
            onPressed: onContinue,
            child: Text(l10n.shellOfficialChannelsContinue),
          ),
        ),
      ],
    );
  }
}

/// macOS 桌面版：第三方移植归属、可信发布渠道与上游署名。
class _MacSourceNotice extends ConsumerWidget {
  const _MacSourceNotice({required this.onContinue});

  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return OnboardingScaffold(
      maxWidth: 760,
      showRuntime: false,
      children: [
        const Spacer(),
        FadeSlideIn(
          index: 0,
          child: OnboardingHeader(
            icon: AppIcons.securityWarning,
            iconBackground: scheme.primaryContainer,
            iconColor: scheme.onPrimaryContainer,
            title: l10n.shellMacSourceTitle,
            message: l10n.shellMacSourceMessage,
          ),
        ),
        const SizedBox(height: 18),
        ..._sections(context, ref, l10n),
        const SizedBox(height: 20),
        FadeSlideIn(
          index: 3,
          child: FilledButton(
            key: const ValueKey('official-channels-continue'),
            onPressed: onContinue,
            child: Text(l10n.shellOfficialChannelsContinue),
          ),
        ),
        const Spacer(flex: 2),
      ],
    );
  }

  /// 宽窗口（macOS 桌面）把下载渠道与项目归属并排，避免最矮窗口下按钮被挤出首屏；
  /// 窄窗口（手机竖屏版式）上下排列。不用 LayoutBuilder：外层 IntrinsicHeight 不支持它。
  List<Widget> _sections(BuildContext context, WidgetRef ref, L10n l10n) {
    final download = FadeSlideIn(
      index: 1,
      child: SettingsSection(
        key: const ValueKey('official-channel-section-download'),
        margin: EdgeInsets.zero,
        title: l10n.shellMacSourceDownloadSection,
        footer: Text(l10n.shellMacSourceDownloadNote),
        children: [
          _channelTile(
            context,
            ref,
            key: 'official-channel-releases',
            title: l10n.shellMacSourceReleases,
            subtitle: AppInfo.releasesHost,
            url: AppInfo.releasesUrl,
          ),
        ],
      ),
    );
    final project = FadeSlideIn(
      index: 2,
      child: SettingsSection(
        key: const ValueKey('official-channel-section-project'),
        margin: EdgeInsets.zero,
        title: l10n.shellMacSourceProjectSection,
        children: [
          _channelTile(
            context,
            ref,
            key: 'official-channel-mac-project',
            title: l10n.shellMacSourceMacProject,
            subtitle: l10n.shellMacSourceMacProjectRole,
            url: AppInfo.repoUrl,
          ),
          _channelTile(
            context,
            ref,
            key: 'official-channel-upstream',
            title: l10n.shellMacSourceUpstream,
            subtitle: l10n.shellMacSourceUpstreamRole,
            url: AppInfo.upstreamUrl,
          ),
        ],
      ),
    );
    if (MediaQuery.sizeOf(context).width >= 700) {
      return [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: download), const SizedBox(width: 16), Expanded(child: project)],
        ),
      ];
    }
    return [download, const SizedBox(height: 16), project];
  }
}

Widget _channelTile(
  BuildContext context,
  WidgetRef ref, {
  required String key,
  required String title,
  required String subtitle,
  required String url,
}) => Semantics(
  link: true,
  child: SettingsTile(
    key: ValueKey(key),
    title: title,
    subtitle: subtitle,
    trailing: Icon(AppIcons.openExternal, size: 18, color: DshColors.of(context).textTertiary),
    onTap: () => unawaited(_openChannel(context, ref, Uri.parse(url))),
  ),
);

Future<void> _openChannel(BuildContext context, WidgetRef ref, Uri url) async {
  final l10n = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    if (await ref.read(externalLinkOpenerProvider)(url)) return;
  } catch (_) {
    // Fall back to copying the URL when no browser can open it.
  }
  var copied = true;
  try {
    await Clipboard.setData(ClipboardData(text: url.toString()));
  } catch (_) {
    copied = false;
  }
  if (messenger?.mounted ?? false) {
    messenger!.showSnackBar(
      SnackBar(content: Text(copied ? l10n.shellBrowserUrlCopied : l10n.stateBrowserOpenFailed)),
    );
  }
}
