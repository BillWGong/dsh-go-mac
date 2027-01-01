import '../l10n/l10n.dart';
import '../update/update_config.dart' show updateMirrorOrigin, updateRepo;

/// Build-time app metadata.
///
/// There is no package_info plugin in the dependency set, so the version is a
/// constant kept in sync with `pubspec.yaml` (checked by tooling tests). Release builds can
/// override it with `--dart-define=DSH_APP_VERSION=1.2.0+7`.
abstract final class AppInfo {
  static const version = String.fromEnvironment('DSH_APP_VERSION', defaultValue: '2.4.1-rc.2+7');

  /// Telemetry identity for this Mac port (two fields, so DSH Insights can
  /// tell releases apart): `2.4.1-rc.2-mac` while the app version is `2.4.1-rc.2`.
  static const telemetryVersion = '2.4.1-rc.2-mac';

  /// "1.0.0 (1)" for display.
  static String get displayVersion {
    final parts = version.split('+');
    return parts.length == 2 ? '${parts[0]} (${parts[1]})' : version;
  }

  /// The app's name as the system shows it: window, notifications, system
  /// settings, the licence page.
  static const name = 'DSH Go Mac';

  /// The in-app wordmark: the drawer's lockup, the welcome page and the brand mark's
  /// spoken label.
  static const wordmark = 'DSH';

  /// Upstream release this port is synced with.
  static const upstreamVersion = '2.3.3';

  /// DSH version bundled by assets/runtime-macos (keep in sync with its manifest).
  static const bundledEngineVersion = '0.3.0-rc.2';

  /// 这是 macOS 移植版：手机专属入口（手机操控、实时活动等）不显示。
  static const isMacPort = true;

  /// DSH Go Mac 的作者与仓库。
  static const author = 'BillWGong';
  static const repoUrl = 'https://github.com/BillWGong/dsh-go-mac';
  static const releasesUrl = '$repoUrl/releases';
  static const releasesHost = 'github.com/BillWGong/dsh-go-mac/releases';

  /// 上游 DSH Go（Android）的作者、仓库与个人主页：支持原作者用。
  static const upstreamAuthor = 'ccch1mneyyy';
  static const upstreamUrl = 'https://github.com/ccch1mneyyy/dsh-go';
  static const upstreamAuthorGithubUrl = 'https://github.com/ccch1mneyyy';

  /// Required wording: the app is built on DSH but is not an official DeepSeek product.
  /// Shown on the About and licence pages.
  static String get disclaimer => appL10n.stateAppDisclaimer;

  /// The line under the brand mark (welcome page, 关于 dsh-go).
  static String get slogan => appL10n.appSlogan;

  /// The only official download channels for DSH Go.
  static const officialRepo = updateRepo;
  static const officialRepoHost = 'github.com/$officialRepo';
  static const officialRepoUrl = 'https://github.com/$officialRepo';
  static const officialWebsiteHost = 'go.chimneys.ai';
  static const officialWebsiteUrl = updateMirrorOrigin;

  /// The original DSH Go author and their personal profiles, not project pages.
  static const authorWebsiteHost = 'github.com/$author';
  static const authorWebsiteUrl = 'https://github.com/$author';
  static const authorBilibiliName = 'ccchimneyyy';
  static const authorBilibiliUrl = 'https://b23.tv/9WBns6Y';
  static const authorXHandle = '@cccch1mneyyyy';
  static const authorXUrl = 'https://x.com/cccch1mneyyyy';
  static const authorGithubUrl = 'https://github.com/$author';

  static const deepseekPlatform = 'https://platform.deepseek.com/api_keys';
  static const remoteConsole = 'https://dsh.r2049.cn/app';

  /// DSH Remote's upstream, credited under the DSH Remote card as its GitHub
  /// handle and name.
  static const remoteProject = 'liguobao/ds-harness-remote';
  static const remoteProjectUrl = 'https://github.com/$remoteProject';
}
