// Typed, whitelisted vocabulary for DSH Insights. No free-form strings (chat,
// prompts, file paths, model ids, error text) can reach the wire through here.

import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import '../state/app_info.dart';

/// Feature names the server accepts (see services/insights/src/types.ts).
enum InsightsFeature {
  chat,
  voice,
  image,
  share,
  plugins,
  workshop,
  market,
  community,
  pet,
  remote,
  cua,
  terminal,
  tavern,
  search,
  insights,
}

enum InsightsUpdateStage {
  detected('detected'),
  noticeShown('notice_shown'),
  clicked('clicked'),
  upgraded('upgraded');

  const InsightsUpdateStage(this.wire);

  final String wire;
}

enum InsightsErrorCategory {
  network('error_network'),
  auth('error_auth'),
  storage('error_storage'),
  runtime('error_runtime'),
  plugin('error_plugin'),
  file('error_file'),
  voice('error_voice'),
  update('error_update'),
  unknown('error_unknown');

  const InsightsErrorCategory(this.wire);

  final String wire;
}

/// Maps a provider/model id to a whitelisted family; the model name itself is
/// never sent.
String insightsModelCategory(String? provider, String? model) {
  final text = '${provider ?? ''} ${model ?? ''}'.toLowerCase();
  if (text.trim().isEmpty) return 'other';
  if (text.contains('deepseek')) {
    return text.contains('reasoner') || text.contains('r1') ? 'deepseek-reasoner' : 'deepseek-chat';
  }
  if (text.contains('claude') || text.contains('anthropic')) return 'anthropic';
  if (text.contains('gpt') || text.contains('openai') || RegExp(r'\bo[134]\b').hasMatch(text)) return 'openai';
  if (text.contains('gemini') || text.contains('google')) return 'google';
  if (text.contains('qwen') || text.contains('qwq') || text.contains('tongyi')) return 'qwen';
  return 'other';
}

/// What goes with an active-install report: OS major version, CPU architecture
/// family and the app version. Never a serial number, host name or model id.
class InsightsPlatformFacts {
  const InsightsPlatformFacts({required this.appVersion, required this.macos, required this.arch});

  final String appVersion;
  final String macos;
  final String arch;

  factory InsightsPlatformFacts.current() {
    final match = RegExp(r'^Version\s+(\d+)').firstMatch(Platform.operatingSystemVersion);
    final major = match?.group(1) ?? '0';
    final arch = switch (Abi.current()) {
      Abi.macosArm64 => 'arm64',
      Abi.macosX64 => 'x64',
      _ => 'unknown',
    };
    return InsightsPlatformFacts(appVersion: AppInfo.version.split('+').first, macos: major, arch: arch);
  }
}

/// Coarse error-category signal from non-Insights code. Only the enum crosses
/// this bus; raw error text never does.
abstract final class InsightsErrorBus {
  static final StreamController<InsightsErrorCategory> _controller =
      StreamController<InsightsErrorCategory>.broadcast(sync: false);

  static Stream<InsightsErrorCategory> get stream => _controller.stream;

  static void report(InsightsErrorCategory category) {
    if (!_controller.isClosed) _controller.add(category);
  }
}
