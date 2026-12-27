import Foundation

/// 原生运行环境识别：区分 Apple Silicon 原生、Apple Silicon 上的 Rosetta 转译、
/// Intel Mac 原生，以及无法判断的情况。
///
/// 只看 sysctl 与编译期架构，不看 `uname -m` 或 Dart `Abi.current()`：
/// - `hw.optional.arm64` 在 Apple Silicon 上恒为 1（Rosetta 转译进程里也是），Intel Mac 上不存在；
/// - `sysctl.proc_translated` 在 Rosetta 转译进程中为 1，原生为 0，Intel 上不存在。
struct MacArchitecture {
  enum Hardware: String {
    case arm64
    case x64
    case unknown
  }

  enum Process: String {
    case arm64
    case x64
    case unknown
  }

  enum Translation: String {
    case native
    case rosetta
    case unknown
  }

  enum Runtime: String {
    case appleSiliconNative
    case appleSiliconRosetta
    case intelNative
    case unknown
  }

  let hardware: Hardware
  let process: Process
  let translation: Translation
  let runtime: Runtime

  var map: [String: Any] {
    [
      "hardwareArch": hardware.rawValue,
      "processArch": process.rawValue,
      "translation": translation.rawValue,
      "runtime": runtime.rawValue,
    ]
  }

  static let current = MacArchitecture.detect()

  static func detect() -> MacArchitecture {
    let process = processArchitecture()
    let hardware = hardwareArchitecture()
    let translated = procTranslated()

    let translation: Translation
    let runtime: Runtime
    switch hardware {
    case .arm64:
      if process == .arm64 {
        // Rosetta 只执行 x86_64 代码，arm64 进程一定是原生运行。
        translation = .native
        runtime = .appleSiliconNative
      } else if process == .x64, translated == true {
        translation = .rosetta
        runtime = .appleSiliconRosetta
      } else {
        translation = .unknown
        runtime = .unknown
      }
    case .x64:
      if process == .x64, translated != true {
        translation = .native
        runtime = .intelNative
      } else {
        translation = .unknown
        runtime = .unknown
      }
    case .unknown:
      translation = .unknown
      runtime = .unknown
    }
    return MacArchitecture(hardware: hardware, process: process, translation: translation, runtime: runtime)
  }

  private static func processArchitecture() -> Process {
    #if arch(arm64)
      return .arm64
    #elseif arch(x86_64)
      return .x64
    #else
      return .unknown
    #endif
  }

  /// `hw.optional.arm64`：Apple Silicon 为 1（含 Rosetta），Intel 上不存在（ENOENT）。
  private static func hardwareArchitecture() -> Hardware {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    if sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 {
      return value == 1 ? .arm64 : .x64
    }
    return errno == ENOENT ? .x64 : .unknown
  }

  /// `sysctl.proc_translated`：Rosetta 下为 1，原生为 0，Intel 上不存在。
  private static func procTranslated() -> Bool? {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    if sysctlbyname("sysctl.proc_translated", &value, &size, nil, 0) == 0 {
      return value == 1
    }
    return errno == ENOENT ? false : nil
  }
}
