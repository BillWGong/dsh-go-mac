import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 硬件架构：Apple Silicon（arm64）、Intel（x64），或无法判断。
enum MacHardwareArch { arm64, x64, unknown }

/// 当前进程的架构。
enum MacProcessArch { arm64, x64, unknown }

/// 当前进程是否经过 Rosetta 转译。
enum MacTranslation { native, rosetta, unknown }

/// 原生层给出的运行环境分类（[MacArchitecture.detect] 的结果）。
enum MacRuntimeEnvironment { appleSiliconNative, appleSiliconRosetta, intelNative, unknown }

/// 原生运行环境快照：由 `dsh/app` 通道的 `architecture` 返回（sysctl 检测），
/// 不依赖 `uname -m` 或 Dart `Abi.current()` 判断真实硬件。
@immutable
class MacArchitectureInfo {
  const MacArchitectureInfo({
    required this.hardware,
    required this.process,
    required this.translation,
    required this.runtime,
  });

  final MacHardwareArch hardware;
  final MacProcessArch process;
  final MacTranslation translation;
  final MacRuntimeEnvironment runtime;

  /// 只有 Apple Silicon 是正式支持的硬件；Rosetta 转译仍属于 Apple Silicon。
  bool get isAppleSilicon => hardware == MacHardwareArch.arm64;

  /// 真正的 Intel Mac（不是 Rosetta 转译）。
  bool get isIntelMac => hardware == MacHardwareArch.x64 && runtime == MacRuntimeEnvironment.intelNative;

  bool get isRosetta => runtime == MacRuntimeEnvironment.appleSiliconRosetta;

  static const unknown = MacArchitectureInfo(
    hardware: MacHardwareArch.unknown,
    process: MacProcessArch.unknown,
    translation: MacTranslation.unknown,
    runtime: MacRuntimeEnvironment.unknown,
  );

  static T _pick<T extends Enum>(List<T> values, Object? raw) {
    final name = raw is String ? raw : '';
    for (final value in values) {
      if (value.name == name) return value;
    }
    return values.firstWhere((value) => value.name == 'unknown');
  }

  /// 原生层返回值解析；缺字段或非法值都落到 `unknown`，不猜测。
  factory MacArchitectureInfo.fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return unknown;
    final hardware = _pick(MacHardwareArch.values, raw['hardwareArch']);
    final process = _pick(MacProcessArch.values, raw['processArch']);
    var translation = _pick(MacTranslation.values, raw['translation']);
    var runtime = _pick(MacRuntimeEnvironment.values, raw['runtime']);
    // 自洽性：硬件与运行环境分类矛盾时，丢弃推不出的结论。
    if (hardware == MacHardwareArch.x64 && runtime != MacRuntimeEnvironment.intelNative) {
      translation = MacTranslation.unknown;
      runtime = MacRuntimeEnvironment.unknown;
    } else if (hardware == MacHardwareArch.arm64 && runtime == MacRuntimeEnvironment.intelNative) {
      runtime = MacRuntimeEnvironment.unknown;
    } else if (hardware == MacHardwareArch.unknown && runtime != MacRuntimeEnvironment.unknown) {
      translation = MacTranslation.unknown;
      runtime = MacRuntimeEnvironment.unknown;
    }
    return MacArchitectureInfo(hardware: hardware, process: process, translation: translation, runtime: runtime);
  }

  Map<String, String> toMap() => {
    'hardwareArch': hardware.name,
    'processArch': process.name,
    'translation': translation.name,
    'runtime': runtime.name,
  };

  @override
  bool operator ==(Object other) =>
      other is MacArchitectureInfo &&
      hardware == other.hardware &&
      process == other.process &&
      translation == other.translation &&
      runtime == other.runtime;

  @override
  int get hashCode => Object.hash(hardware, process, translation, runtime);
}

/// 当前进程的架构，命名与运行时 manifest 的 `abi` 一致（`arm64` / `x64`）；
/// 无法判断时为 null。运行时的 Node 与原生模块都是单架构的，靠它阻止跨架构启动。
String? macProcessAbi() => switch (Abi.current()) {
  Abi.macosArm64 => 'arm64',
  Abi.macosX64 => 'x64',
  _ => null,
};

/// 通过 `dsh/app` 的 `architecture` 方法读取原生检测结果，并缓存给
/// [InsightsPlatformFacts.current] 这类同步调用使用。
abstract final class MacArchitecture {
  static const _channel = MethodChannel('dsh/app');
  static MacArchitectureInfo? _cached;

  /// 最近一次 [detect] 的结果；还没检测过时为 null（不猜硬件）。
  static MacArchitectureInfo? get cached => _cached;

  static bool get _onMacOS => !kIsWeb && Platform.isMacOS;

  /// 检测当前运行环境。非 macOS 或原生通道不可用时只按 Dart 进程架构回落，
  /// 硬件与转译状态保持 `unknown`。
  static Future<MacArchitectureInfo> detect() async {
    if (_onMacOS) {
      try {
        final raw = await _channel.invokeMethod<Map<Object?, Object?>>('architecture');
        final info = MacArchitectureInfo.fromMap(raw);
        _cached = info;
        return info;
      } on MissingPluginException {
        // 测试或原生层未注册：落到下面的进程架构回落。
      } on PlatformException {
        // 原生检测失败：不猜硬件。
      }
    }
    final info = _fallbackFromAbi();
    _cached = info;
    return info;
  }

  static MacArchitectureInfo _fallbackFromAbi() {
    final process = switch (Abi.current()) {
      Abi.macosArm64 => MacProcessArch.arm64,
      Abi.macosX64 => MacProcessArch.x64,
      _ => MacProcessArch.unknown,
    };
    return MacArchitectureInfo(
      hardware: MacHardwareArch.unknown,
      process: process,
      translation: MacTranslation.unknown,
      runtime: MacRuntimeEnvironment.unknown,
    );
  }

  @visibleForTesting
  static void debugSetCached(MacArchitectureInfo? info) {
    _cached = info;
  }
}
