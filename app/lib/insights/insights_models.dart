// Typed, whitelisted vocabulary for DSH Insights. No free-form strings (chat,
// prompts, file paths, model ids, error text) can reach the wire through here.

import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import '../macos/mac_architecture.dart';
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

  // Activation funnel and task outcomes: only that the step happened is sent.
  firstSend('first_send'),
  firstReply('first_reply'),
  engineInstallOk('engine_install_ok'),
  engineStartOk('engine_start_ok'),
  modelConfigured('model_configured'),
  taskDone('task_done'),
  taskFailed('task_failed'),
  taskCancelled('task_cancelled'),
  firstTaskDone('first_task_done'),
  remoteTry('remote_try'),
  remoteOk('remote_ok'),
  remoteTaskOk('remote_task_ok'),
  cuaAuth('cua_auth'),
  cuaExec('cua_exec'),
  cuaOk('cua_ok'),
  quickTask('quick_task'),
  menuBar('menu_bar'),
  deliverableVerified('deliverable_verified'),
  skydiveStart('skydive_start');

  const InsightsFeature([String? wire]) : _wire = wire;

  final String? _wire;

  /// Wire name; the plain enum name is the wire name unless overridden.
  String get wire => _wire ?? name;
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
  flutter('error_flutter'),
  platform('error_platform'),
  engineStart('error_engine_start'),
  engineRun('error_engine_run'),
  runtimeInstall('error_runtime_install'),
  engineProcess('error_engine_process'),
  bridge('error_bridge'),
  modelRequest('error_model_request'),
  dart('error_dart'),
  native('error_native'),
  unknown('error_unknown');

  const InsightsErrorCategory(this.wire);

  final String wire;
}

/// Coarse, content-free error classification. It looks only at runtime type
/// names and a small set of well-known substrings; no message text leaves the
/// device.
InsightsErrorCategory insightsClassifyError(Object error, {required bool flutter, required bool platform}) {
  final text = '${error.runtimeType} ${error.toString()}'.toLowerCase();
  bool has(RegExp pattern) => pattern.hasMatch(text);
  if (has(RegExp(r'socketexception|httpexception|timeoutexception|handshakeexception|connection (refused|closed|reset)|network')) &&
      !has(RegExp(r'platformexception'))) {
    return InsightsErrorCategory.network;
  }
  if (has(RegExp(r'filesystemexception|filenotfound|nosuchfile|pathnotfound|pathaccessexception'))) {
    return InsightsErrorCategory.file;
  }
  if (has(RegExp(r'unauthorized|forbidden|401|403|invalid api key|authentication'))) {
    return InsightsErrorCategory.auth;
  }
  if (has(RegExp(r'platformexception'))) {
    // PlatformException.toString() starts with the channel code:
    // `PlatformException(arch_mismatch, message, …)`. The app's own codes name
    // the failure class exactly.
    if (has(RegExp(r'platformexception\((arch_mismatch|install_failed|install_busy|reset_busy|keep_failed|not_installed)\b'))) {
      return InsightsErrorCategory.runtimeInstall;
    }
    if (has(RegExp(r'platformexception\(replace_failed\b'))) return InsightsErrorCategory.update;
    if (has(RegExp(r'platformexception\((native_|mac_)'))) return InsightsErrorCategory.native;
    if (has(RegExp(r'network|socket|connection|timeout'))) return InsightsErrorCategory.network;
    if (has(RegExp(r'auth|permission|denied|unauthorized'))) return InsightsErrorCategory.auth;
    if (has(RegExp(r'storage|keychain|preferences|database'))) return InsightsErrorCategory.storage;
    if (has(RegExp(r'file|path|directory'))) return InsightsErrorCategory.file;
    if (has(RegExp(r'voice|audio|mic|speech'))) return InsightsErrorCategory.voice;
    return InsightsErrorCategory.platform;
  }
  if (flutter) return InsightsErrorCategory.flutter;
  // `PlatformDispatcher.onError` reports unhandled asynchronous Dart errors.
  if (platform) return InsightsErrorCategory.dart;
  return InsightsErrorCategory.unknown;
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
///
/// [arch] is the architecture this process runs as (what older clients reported).
/// [hardwareArch], [processArch] and [translation] come from the native
/// `sysctl.proc_translated` / `hw.optional.arm64` detection: an x64 process on
/// Apple Silicon under Rosetta is not an Intel Mac, and legacy x64 reports
/// cannot be classified as Intel either.
class InsightsPlatformFacts {
  const InsightsPlatformFacts({
    required this.appVersion,
    required this.macos,
    required this.arch,
    this.hardwareArch = '',
    this.processArch = '',
    this.translation = '',
  });

  final String appVersion;
  final String macos;
  final String arch;
  final String hardwareArch;
  final String processArch;
  final String translation;

  factory InsightsPlatformFacts.current() {
    final match = RegExp(r'^Version\s+(\d+)').firstMatch(Platform.operatingSystemVersion);
    final major = match?.group(1) ?? '0';
    final arch = switch (Abi.current()) {
      Abi.macosArm64 => 'arm64',
      Abi.macosX64 => 'x64',
      _ => 'unknown',
    };
    final native = MacArchitecture.cached;
    return InsightsPlatformFacts(
      appVersion: AppInfo.version.split('+').first,
      macos: major,
      arch: arch,
      hardwareArch: native?.hardware.name ?? 'unknown',
      processArch: native?.process.name ?? '',
      translation: native?.translation.name ?? '',
    );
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

/// Coarse feature/activation signal from layers without a ProviderContainer
/// (native bridge, menu bar, quick task). Only whitelisted names cross it.
abstract final class InsightsFeatureBus {
  static final StreamController<InsightsFeature> _controller =
      StreamController<InsightsFeature>.broadcast(sync: false);

  static Stream<InsightsFeature> get stream => _controller.stream;

  static void report(InsightsFeature feature) {
    if (!_controller.isClosed) _controller.add(feature);
  }
}
