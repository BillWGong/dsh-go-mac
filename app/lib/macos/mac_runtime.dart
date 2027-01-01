// macOS 本机引擎：把 DSH 的原生 Node 运行时跑在这台 Mac 上。
//
// Android 版的 `dsh/runtime` 由 Kotlin 实现，里面是 PRoot + Ubuntu rootfs；macOS 不需要
// 任何 Linux 兼容层——Node 24 有官方 darwin-arm64 构建，DSH 就是普通 npm 包，直接起进程
// 即可。这里实现 `RuntimeBridge` 的同一套契约（同样的状态字段、事件、安全模式语义），
// 所以 `lib/runtime/runtime_state.dart` 及其上的所有界面一行都不用改。
//
// 运行时布局（`~/Library/Application Support/<app>/runtime/`）：
//   node/                 官方 Node 发行版（bin/node）
//   dsh/node_modules/...  npm ci 出来的 DSH 依赖树
//   etc/dsh-app/          启动用的 patch overlay、安全模式 overlay
//   home/                 引擎的 HOME（.dsh、工作区、插件都在里面）
//
// 运行时包由 `runtime/build-runtime-macos.sh` 产出，作为 Flutter asset 打进 App；也可以
// 由 manifest 的 `url` 在首次安装时下载。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../insights/insights_models.dart';
import '../diagnostics/diagnostic_codes.dart';
import '../launch/startup_marks.dart';
import '../runtime/background_protection.dart';
import '../state/app_info.dart';
import '../runtime/runtime_bridge.dart';
import '../update/update_config.dart';
import 'mac_architecture.dart' show macProcessAbi;
import 'official_dsh.dart';
import 'official_proxy.dart';

/// Redacts credentials from a log line before it can reach the log buffer,
/// the event stream, failure reports or diagnostics. Handshake tokens and
/// key/secret/password/bearer values never leave this function intact.
String redactRuntimeLine(String line) {
  var out = line.replaceAll(RegExp(r'token\s*=\s*[A-Za-z0-9._~+/=-]+', caseSensitive: false), 'token=<redacted>');
  // Bearer first: the generic key=value rule below would consume the word
  // "Bearer" as the value and leave the token behind.
  out = out.replaceAll(RegExp(r'\bBearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false), 'Bearer <redacted>');
  out = out.replaceAllMapped(
    RegExp(r'''\b(key|secret|password|passwd|authorization|api[_-]?key)\s*([:=])\s*[^\s"',;]+''', caseSensitive: false),
    (match) => '${match[1]}=<redacted>',
  );
  return out;
}

/// Bounded single line entry for logs: redact first, then cap length so a
/// pasted token can't be split into a recognizable prefix by truncation.
String _safeLogLine(String line, {int maxChars = 2000}) {
  final redacted = redactRuntimeLine(line);
  if (redacted.length <= maxChars) return redacted;
  return '${redacted.substring(0, maxChars)}…<truncated>';
}

/// macOS 上的一条本机引擎。
class MacRuntimeBridge implements RuntimeBridge {
  MacRuntimeBridge({
    String? appSupportPath,
    bool official = false,
    @visibleForTesting Map<String, Object?>? manifestOverride,
    @visibleForTesting File? archiveFileOverride,
    @visibleForTesting
    Future<Process> Function(List<String> argv, Map<String, String> env, String cwd)? processStarterOverride,
    @visibleForTesting String? userHomeOverride,
    @visibleForTesting Duration? downloadIdleTimeoutOverride,
    @visibleForTesting int? freeDiskBytesOverride,
  }) : _appSupportOverride = appSupportPath,
       _official = official, // ignore: prefer_initializing_formals
       _manifestOverride = manifestOverride,
       _archiveFileOverride = archiveFileOverride,
       _processStarterOverride = processStarterOverride,
       _userHomeOverride = userHomeOverride,
       _downloadIdleTimeoutOverride = downloadIdleTimeoutOverride,
       _freeDiskBytesOverride = freeDiskBytesOverride;

  final String? _appSupportOverride;
  final Map<String, Object?>? _manifestOverride;
  final File? _archiveFileOverride;
  final Future<Process> Function(List<String> argv, Map<String, String> env, String cwd)? _processStarterOverride;
  final String? _userHomeOverride;
  final Duration? _downloadIdleTimeoutOverride;
  final int? _freeDiskBytesOverride;

  String? get _userHome => _userHomeOverride ?? Platform.environment['HOME'];

  /// 用「正在运行的官方 DSH」而不是内置运行时。
  bool _official;
  bool get official => _official;
  OfficialDsh? _officialNow;
  DateTime? _officialAt;

  static const String _officialNotRunning = '官方 DSH 没有在运行：先打开 DeepSeek Harness，再回到这里。';

  static const String _assetDir = 'assets/runtime-macos';
  static const String _manifestAsset = '$_assetDir/manifest.json';

  /// 运行时归档在 App 里的 asset 路径；以 manifest 的 `archive` 为准（.tar.xz 或 .tar.gz）。
  String _archiveAsset = '$_assetDir/runtime-arm64.tar.gz';

  static final RegExp _tokenLine = RegExp(r'^dsh web: (http://127\.0\.0\.1:[0-9]+/)\?token=([A-Za-z0-9_-]+)');
  static const int _healthyMs = 120000;

  final StreamController<RuntimeEvent> _events = StreamController<RuntimeEvent>.broadcast();
  final List<String> _logs = <String>[];
  final List<RuntimeLogEntry> _logEntries = <RuntimeLogEntry>[];
  int _logSeq = 0;

  Directory? _support;
  Map<String, Object?>? _manifest;

  RuntimePhase _phase = RuntimePhase.notInstalled;
  String? _installedVersion;
  String? _bundledVersion;
  String? _dshVersion;
  String? _nodeVersion;
  String? _baseUrl;
  String? _token;
  String? _error;
  EngineMode _mode = EngineMode.normal;
  SafeModeState _safeState = SafeModeState.off;
  String? _safeReason;
  int _strikes = 0;
  bool _autoSafe = true;
  RuntimeFailure? _failure;
  DateTime? _healthyAt;
  int _generation = 0;

  static const int _maxLogLines = 500;
  static const String _keepStagingPrefix = 'kept';

  Process? _process;
  int? _port;
  bool _stopping = false;
  bool _starting = false;
  bool _installing = false;
  bool _resetting = false;
  Timer? _healthTimer;

  /// Lifecycle generation: bumped by stop/reset/install so an in-flight start
  /// (or its readiness probe) notices it is stale and cleans itself up.
  int _epoch = 0;
  Completer<void>? _startAttempt;
  Completer<void>? _installDone;
  Completer<void>? _exitHandled;
  Future<void>? _stoppingFuture;

  /// Managed skill installs: cancelled requests never commit.
  final Set<String> _cancelledSkillRequests = <String>{};
  final Map<String, Future<ManagedSkillInstallResponse>> _skillInstalls =
      <String, Future<ManagedSkillInstallResponse>>{};

  /// 官方模式的手机连接代理（手机连它，它注入官方 cookie）。
  OfficialProxy? _phoneProxy;
  int? _phoneProxyTarget;

  @override
  Stream<RuntimeEvent> get events => _events.stream;

  // ---------------------------------------------------------------------------
  // 位置

  Future<Directory> _supportDir() async {
    final cached = _support;
    if (cached != null) return cached;
    // getApplicationSupportDirectory() 在 macOS 上已经是
    // ~/Library/Application Support/<bundle id>/，不用再套一层。
    final base = _appSupportOverride != null ? Directory(_appSupportOverride) : await getApplicationSupportDirectory();
    await base.create(recursive: true);
    _support = base;
    return base;
  }

  Future<Directory> _runtimeDir() async => Directory('${(await _supportDir()).path}/runtime');
  Future<Directory> _homeDir() async => Directory('${(await _runtimeDir()).path}/home');
  Future<Directory> _dshHome() async => Directory('${(await _homeDir()).path}/.dsh');

  Future<File> _stateFile() async => File('${(await _supportDir()).path}/runtime-state.json');

  // ---------------------------------------------------------------------------
  // 状态

  @override
  Future<RuntimeStatus> status() async {
    if (_official) {
      final found = await _probeOfficial();
      return RuntimeStatus.fromMap(_officialStatusMap(found));
    }
    await _loadInstalledState();
    return RuntimeStatus.fromMap(_statusMap());
  }

  /// 切换「内置运行时 / 官方 DSH」。
  Future<void> setOfficial(bool value) async {
    // 切回官方时即使已经是 official 也重新探测：官方 App 的端口和会话密钥
    // 每次启动都变，用户点了「官方」就是在请求刷新。
    if (_official == value && !value) return;
    _official = value;
    _officialAt = null;
    _officialNow = null;
    if (value) {
      // 官方 DSH 与内置引擎是两套数据：切过去时清掉手机握手，避免指错实例。
      await _clearPhoneAttach();
      final found = await _probeOfficial(force: true);
      _emitMap(_officialStatusMap(found));
    } else {
      await _stopPhoneProxy();
      await _clearPhoneAttach();
      await _loadInstalledState();
      _emitMap(_statusMap());
    }
  }

  /// 官方 DSH 的本地端口 / 密钥可能每次启动都变，缓存几秒即可。
  Future<OfficialDsh?> _probeOfficial({bool force = false}) async {
    final at = _officialAt;
    // 只缓存探测成功的结果：没找到通常只是官方 App 还没开始监听端口，
    // 把它缓存 3 秒会让用户刚启动官方 App 后的切换像是没反应。
    if (!force && _officialNow != null && at != null && DateTime.now().difference(at) < const Duration(seconds: 3)) {
      return _officialNow;
    }
    final found = await findOfficialDsh();
    _officialAt = DateTime.now();
    _officialNow = found;
    if (found != null) {
      _log('[dsh-go] official DSH at ${found.authority}${found.version == null ? '' : ' (v${found.version})'}');
      await _ensurePhoneProxy(found);
    } else {
      await _stopPhoneProxy();
    }
    return found;
  }

  Map<String, Object?> _officialStatusMap(OfficialDsh? found) => <String, Object?>{
    'phase': found == null ? RuntimePhase.error.name : RuntimePhase.running.name,
    'abi': 'arm64',
    'bundledVersion': found?.version,
    'installedVersion': found?.version,
    'dshVersion': found?.version,
    'nodeVersion': null,
    'baseUrl': found?.baseUri.toString(),
    'token': null,
    'cookie': found == null
        ? null
        : <String, Object?>{
            'name': found.cookie.name,
            'value': found.cookie.value,
            'authority': found.cookie.authority,
            'expiresAt': found.cookie.expiresAt?.millisecondsSinceEpoch,
          },
    'official': true,
    'error': found == null ? _officialNotRunning : null,
    'mode': 'normal',
    'safeState': 'off',
    'safeReason': null,
    'strikes': 0,
    'autoSafe': true,
    'failure': null,
    'mainFailure': null,
    'healthyAt': null,
    'networkBlocked': false,
    'networkBlockedAt': null,
    'directEngineEnabled': false,
    'directEngineAvailable': false,
    'directEngineActive': false,
    'directEngineFallbackReason': null,
    'currentExecutionMode': 'official',
    'launchSelectedMode': 'official',
    'launchSpawned': found != null,
    'launchFailureReason': found == null ? _officialNotRunning : null,
    'tidyingFiles': false,
  };

  void _emitMap(Map<String, Object?> map) {
    if (!_events.isClosed) _events.add(RuntimeStatusEvent(RuntimeStatus.fromMap(map)));
  }

  Map<String, Object?> _statusMap() => <String, Object?>{
    'phase': _phase.name,
    'abi': 'arm64',
    'bundledVersion': _bundledVersion,
    'installedVersion': _installedVersion,
    'dshVersion': _dshVersion,
    'nodeVersion': _nodeVersion,
    'baseUrl': _baseUrl,
    'token': _token,
    'managedSkillGeneration': _generation > 0 ? _generation : null,
    'error': _error,
    'mode': _mode.name,
    'safeState': _safeState.name,
    'safeReason': _safeReason,
    'strikes': _strikes,
    'autoSafe': _autoSafe,
    'failure': _failure == null ? null : _failureToMap(_failure!),
    'mainFailure': null,
    'healthyAt': _healthyAt?.millisecondsSinceEpoch,
    'networkBlocked': false,
    'networkBlockedAt': null,
    'directEngineEnabled': false,
    'directEngineAvailable': false,
    'directEngineActive': false,
    'directEngineFallbackReason': null,
    'currentExecutionMode': 'native',
    'launchSelectedMode': 'native',
    'launchSpawned': _process != null,
    'launchFailureReason': null,
    'tidyingFiles': false,
  };

  static Map<String, Object?> _failureToMap(RuntimeFailure f) => <String, Object?>{
    'kind': f.kind.name,
    'at': f.at.millisecondsSinceEpoch,
    'exitCode': f.exitCode,
    'safeMode': f.safeMode,
    'summary': f.summary,
    'requiredRows': f.requiredRows,
    'suspects': f.suspects,
    'recent': f.recent,
    'diagnostics': f.diagnostics,
    'upSeconds': f.upSeconds,
  };

  void _emit([RuntimeEvent? event]) {
    if (!_events.isClosed) {
      _events.add(event ?? RuntimeStatusEvent(RuntimeStatus.fromMap(_statusMap())));
    }
  }

  void _log(String line, [String stream = 'stdout']) {
    if (line.isEmpty) return;
    // Single choke point: everything stored, emitted or reported as a log is
    // redacted and length-bounded here, before any consumer can see it.
    final safe = _safeLogLine(line);
    _logs.add(safe);
    if (_logs.length > _maxLogLines) _logs.removeRange(0, _logs.length - _maxLogLines);
    // 与原生通道同一套增量日志协议：每条日志带递增 seq，快照与实时批次不丢不重。
    final entry = RuntimeLogEntry(++_logSeq, safe, stream);
    _logEntries.add(entry);
    if (_logEntries.length > _maxLogLines) _logEntries.removeRange(0, _logEntries.length - _maxLogLines);
    _emit(RuntimeLogsEvent(<RuntimeLogEntry>[entry]));
  }

  void _progress(String step, int done, int total) => _emit(RuntimeProgressEvent(step: step, done: done, total: total));

  void _notice(String text) => _emit(RuntimeNoticeEvent(text));

  // ---------------------------------------------------------------------------
  // manifest / 已安装状态

  Future<Map<String, Object?>?> _loadManifest() async {
    if (_manifest != null) return _manifest;
    if (_manifestOverride case final override?) {
      _manifest = override;
      _bundledVersion = (override['runtimeVersion'] as String?) ?? 'macos';
      _dshVersion = override['dshVersion'] as String?;
      _nodeVersion = override['nodeVersion'] as String?;
      _applyArchiveFromManifest(override);
      return _manifest;
    }
    try {
      final raw = await rootBundle.loadString(_manifestAsset);
      final decoded = jsonDecode(raw);
      if (decoded is Map) _manifest = decoded.cast<String, Object?>();
      _bundledVersion = (_manifest?['runtimeVersion'] as String?) ?? 'macos';
      _dshVersion = _manifest?['dshVersion'] as String?;
      _nodeVersion = _manifest?['nodeVersion'] as String?;
      if (_manifest case final manifest?) _applyArchiveFromManifest(manifest);
    } catch (_) {
      _manifest = null;
    }
    return _manifest;
  }

  void _applyArchiveFromManifest(Map<String, Object?> manifest) {
    final archive = manifest['archive'];
    if (archive is String && archive.startsWith('$_assetDir/') && !archive.contains('..')) {
      _archiveAsset = archive;
    }
  }

  Future<void> _loadInstalledState() async {
    await _loadManifest();
    final file = await _stateFile();
    final dir = await _runtimeDir();
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          _installedVersion = decoded['installedVersion'] as String?;
          _dshVersion = (decoded['dshVersion'] as String?) ?? _dshVersion;
          _nodeVersion = (decoded['nodeVersion'] as String?) ?? _nodeVersion;
          _safeState = SafeStateStateNames.parse(decoded['safeState'] as String?);
          _safeReason = decoded['safeReason'] as String?;
          _strikes = (decoded['strikes'] as num?)?.toInt() ?? 0;
          _autoSafe = decoded['autoSafe'] != false;
          _mode = EngineMode.parse(decoded['mode']);
          _generation = (decoded['managedSkillGeneration'] as num?)?.toInt() ?? 0;
        }
      }
    } catch (_) {
      // 坏掉的 state 文件按未安装处理。
    }
    final nodeBin = File('${dir.path}/node/bin/node');
    if (_installedVersion == null && await nodeBin.exists()) {
      // 没有 state 文件但运行时在：当作已装，版本取 manifest。
      _installedVersion = _bundledVersion;
    }
    if (_installedVersion != null && !await nodeBin.exists()) {
      _installedVersion = null;
    }
    if (_process != null) {
      _phase = RuntimePhase.running;
    } else if (_installedVersion != null) {
      _phase = RuntimePhase.installed;
    } else {
      _phase = RuntimePhase.notInstalled;
    }
  }

  Future<void> _saveState() async {
    try {
      final file = await _stateFile();
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'installedVersion': _installedVersion,
          'dshVersion': _dshVersion,
          'nodeVersion': _nodeVersion,
          'safeState': _safeState.name,
          'safeReason': _safeReason,
          'strikes': _strikes,
          'autoSafe': _autoSafe,
          'mode': _mode.name,
          'managedSkillGeneration': _generation,
        }),
      );
    } catch (_) {
      // 状态存不下来不影响运行。
    }
  }

  // ---------------------------------------------------------------------------
  // 安装

  @override
  Future<void> install({bool dropKept = false}) async {
    if (_official) {
      throw PlatformException(code: 'official', message: '官方 DSH 由它自己管理，不需要安装运行环境。');
    }
    if (_installing || _resetting || _phase == RuntimePhase.installing) {
      throw PlatformException(code: 'install_busy');
    }
    _installing = true;
    final installDone = _installDone = Completer<void>();
    _epoch += 1;
    try {
      // Never swap the runtime directory under a live or starting engine.
      if (_starting || _process != null) await stop();
      final manifest = await _loadManifest();
      if (manifest == null) {
        _phase = RuntimePhase.error;
        _error = 'install failed: runtime manifest missing ($_manifestAsset)';
        _emit();
        throw PlatformException(code: 'install_failed', message: _error);
      }
      final mismatch = manifestArchMismatch(manifest);
      if (mismatch != null) {
        _phase = RuntimePhase.error;
        _error = mismatch;
        _emit();
        InsightsDiagnosticBus.report(DiagnosticCode.runtimeArchMismatch);
        throw PlatformException(code: 'arch_mismatch', message: mismatch);
      }
      _phase = RuntimePhase.installing;
      _error = null;
      _emit();
      final support = await _supportDir();
      final runtimeDir = await _runtimeDir();
      final staging = Directory('${runtimeDir.path}.staging');
      final backup = Directory('${runtimeDir.path}.old');
      var committed = false;
      var hadRuntime = false;
      var oldMoved = false;
      try {
        // A crash between moving the old runtime aside and installing the new
        // one leaves only the backup. Put it back before doing anything else.
        if (await backup.exists() && !await runtimeDir.exists()) {
          await _moveDirectory(backup, runtimeDir);
        }
        hadRuntime = await runtimeDir.exists();
        // Fail fast when the volume cannot hold the archive plus the unpacked
        // runtime: an existing installation must survive a failed install, and
        // a half-extracted tree only hides the real reason (ENOSPC).
        final need =
            ((manifest['archiveBytes'] as num?)?.toInt() ?? 0) + ((manifest['uncompressedBytes'] as num?)?.toInt() ?? 0);
        if (need > 0) {
          final free = await _freeDiskBytes(support.path);
          if (free != null && free < need) {
            int mb(int bytes) => (bytes / 1048576).ceil();
            throw _RuntimeInstallError('存储空间不足：需要约 ${mb(need)} MB，当前可用 ${mb(free)} MB');
          }
        }
        if (await staging.exists()) await staging.delete(recursive: true);
        await staging.create(recursive: true);

        final archive = File('${staging.path}/runtime.tar.gz');
        await _materializeArchive(manifest, archive);
        final expected = (manifest['archiveSha256'] as String?) ?? '';
        if (expected.isNotEmpty) {
          _log('[dsh-go] verifying runtime archive');
          final digest = await sha256.bind(archive.openRead()).first;
          if (digest.toString() != expected) {
            throw StateError('archive checksum mismatch');
          }
        }

        final unpack = Directory('${staging.path}/unpack');
        await unpack.create(recursive: true);
        final total = (manifest['uncompressedBytes'] as num?)?.toInt() ?? 0;
        _progress('extract', 0, total);
        final tar = await Process.start('/usr/bin/tar', <String>['-xf', archive.path, '-C', unpack.path]);
        tar.stdout.transform(utf8.decoder).listen((s) => _log(s, 'stdout'));
        tar.stderr.transform(utf8.decoder).listen((s) => _log(s, 'stderr'));
        Timer? poll;
        if (total > 0) {
          var scanning = false;
          poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
            // Single-flight: a slow `du` on a cold disk must not overlap itself.
            if (scanning) return;
            scanning = true;
            try {
              final du = await Process.run('/usr/bin/du', <String>['-sk', unpack.path]);
              final kb = int.tryParse((du.stdout as String).trim().split(RegExp(r'\s+')).first) ?? 0;
              _progress('extract', (kb * 1024).clamp(0, total), total);
            } catch (_) {
            } finally {
              scanning = false;
            }
          });
        }
        final code = await tar.exitCode;
        poll?.cancel();
        if (code != 0) throw StateError('tar exited with $code');

        // tar 里有一个顶层目录 runtime/；把它挪成正式的 runtime/。
        final root = Directory('${unpack.path}/runtime');
        final source = await root.exists() ? root : unpack;

        // A crash between moving the old runtime aside and installing the new
        // one leaves only the backup; it was restored at the start of install.
        Directory? homeKeep;
        if (hadRuntime) {
          // Move the old runtime aside and delete it only after the new one is in place.
          if (await backup.exists()) await backup.delete(recursive: true);
          await _moveDirectory(runtimeDir, backup);
          oldMoved = true;
          final oldHome = Directory('${backup.path}/home');
          if (await oldHome.exists()) {
            // Keep only home; the old node/dsh binaries are disposable.
            // APFS clone keeps this nearly free.
            homeKeep = Directory('${staging.path}/old-home');
            await _cloneDirectory(oldHome, homeKeep);
          }
        }
        await _moveDirectory(source, runtimeDir);
        await _prepareCuaHelper(runtimeDir);

        if (homeKeep != null) {
          final newHome = Directory('${runtimeDir.path}/home');
          if (await newHome.exists()) await newHome.delete(recursive: true);
          await _moveDirectory(homeKeep, newHome);
          _log('[dsh-go] kept the previous engine home');
        }

        _progress('extract', total, total);
        await _ensureRuntimeLayout(runtimeDir, manifest);
        // Everything the new runtime needs is in place: from here on a
        // failure must not roll back the new tree or the kept data.
        committed = true;
        _installedVersion = _bundledVersion ?? (manifest['runtimeVersion'] as String?) ?? 'macos';
        _dshVersion = manifest['dshVersion'] as String?;
        _nodeVersion = manifest['nodeVersion'] as String?;
        _phase = RuntimePhase.installed;
        InsightsFeatureBus.report(InsightsFeature.engineInstallOk);
        _safeState = SafeModeState.off;
        _strikes = 0;
        await _saveState();
        _emit();
        _log('[dsh-go] runtime $_installedVersion installed');

        // Restore reset-kept data only after the new runtime is committed and
        // saved. A restore failure keeps the journal + stash for retry and
        // never rolls the new runtime back.
        final keepError = await _restorePendingKeeps(support, runtimeDir, dropKept: dropKept);
        try {
          if (await backup.exists()) await backup.delete(recursive: true);
        } catch (_) {}
        // The archive copy and the emptied unpack tree are no longer needed once
        // the new runtime is committed; keep the support dir clean.
        try {
          if (await staging.exists()) await staging.delete(recursive: true);
        } catch (_) {}
        if (keepError != null) {
          InsightsErrorBus.report(InsightsErrorCategory.storage);
          _notice('部分保留数据未能恢复，原数据已保留，稍后会重试。');
          throw PlatformException(code: 'keep_failed', message: keepError);
        }
      } catch (error) {
        if (committed) rethrow;
        // The new runtime did not commit. Only a tree this install created
        // (fresh install, or after moving the old one aside) may be removed:
        // a failed download, checksum or extraction must leave an existing
        // working installation exactly where it was.
        try {
          if (!hadRuntime || oldMoved) {
            if (await runtimeDir.exists()) await runtimeDir.delete(recursive: true);
          }
          if (oldMoved && await backup.exists() && !await runtimeDir.exists()) {
            await _moveDirectory(backup, runtimeDir);
          }
        } catch (_) {}
        await _syncInstalledFromDisk();
        _phase = RuntimePhase.error;
        _error = 'install failed: $error';
        final code = switch (error) {
          StateError e when e.message == 'archive checksum mismatch' => DiagnosticCode.runtimeChecksumMismatch,
          StateError e when '${e.message}'.startsWith('tar exited') => DiagnosticCode.runtimeExtractionFailed,
          StateError e when '${e.message}'.startsWith('runtime download failed') => DiagnosticCode.runtimeDownloadFailed,
          _RuntimeInstallError e when e.message.startsWith('存储空间不足') => DiagnosticCode.runtimeDiskSpace,
          _ => DiagnosticCode.runtimeInstallFailed,
        };
        InsightsDiagnosticBus.report(code);
        InsightsErrorBus.report(InsightsErrorCategory.runtimeInstall);
        _emit();
        try {
          if (await staging.exists()) await staging.delete(recursive: true);
        } catch (_) {}
        throw PlatformException(code: 'install_failed', message: '$error');
      }
    } finally {
      _installing = false;
      if (identical(_installDone, installDone)) _installDone = null;
      if (!installDone.isCompleted) installDone.complete();
    }
  }

  /// Flutter 把 asset 放在 .app 里的固定位置；直接拷文件，避免把 200 MB 读进内存。
  Future<File?> _bundledArchiveOnDisk() async {
    if (!Platform.isMacOS) return null;
    final exe = File(Platform.resolvedExecutable).parent.parent; // Contents/MacOS/.. -> Contents
    final candidates = <String>[
      '${exe.path}/Frameworks/App.framework/Resources/flutter_assets/$_archiveAsset',
      '${exe.path}/Resources/flutter_assets/$_archiveAsset',
    ];
    for (final path in candidates) {
      final file = File(path);
      if (await file.exists()) return file;
    }
    return null;
  }

  Future<void> _materializeArchive(Map<String, Object?> manifest, File target) async {
    if (_archiveFileOverride case final override?) {
      await override.copy(target.path);
      _log('[dsh-go] using test runtime archive');
      return;
    }
    // 优先用 App 里带的包；没有就看 manifest 有没有下载地址。
    final onDisk = await _bundledArchiveOnDisk();
    if (onDisk != null) {
      await onDisk.copy(target.path);
      _log('[dsh-go] using bundled runtime archive (${((await target.length()) / 1048576).toStringAsFixed(1)} MiB)');
      return;
    }
    try {
      final data = await rootBundle.load(_archiveAsset);
      await target.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      _log('[dsh-go] using bundled runtime archive (${(data.lengthInBytes / 1048576).toStringAsFixed(1)} MiB)');
      return;
    } catch (_) {
      // 没有内置包：按 manifest 的地址下载（精简版 DMG / 按需安装）。
    }
    final candidates = _archiveDownloadUrls(manifest);
    if (candidates.isEmpty) {
      throw StateError('no runtime archive bundled and no download url in manifest');
    }
    Object? lastError;
    for (final candidate in candidates) {
      try {
        await _downloadArchive(candidate, target);
        return;
      } catch (error) {
        lastError = error;
        _log('[dsh-go] runtime download failed from ${candidate.url}: $error');
      }
    }
    throw StateError('runtime download failed: $lastError');
  }

  /// 下载候选：manifest 里显式写的 `url`/`urls` 优先；没写时按当前版本从
  /// GitHub Release 取归档，并复用更新源的镜像与加速器回退。
  List<DownloadUrl> _archiveDownloadUrls(Map<String, Object?> manifest) {
    final out = <DownloadUrl>[];
    final seen = <Uri>{};
    void add(DownloadUrl candidate) {
      if (seen.add(candidate.url)) out.add(candidate);
    }

    final explicit = <String>[
      if (manifest['url'] case final String url when url.isNotEmpty) url,
      if (manifest['urls'] case final List<Object?> urls) ...urls.whereType<String>().where((url) => url.isNotEmpty),
    ];
    for (final raw in explicit) {
      final uri = Uri.tryParse(raw);
      if (uri != null) add(DownloadUrl(uri, mirrorId: null, label: uri.host));
    }
    if (explicit.isEmpty) {
      final name = _archiveAsset.split('/').last;
      final tag = 'v${AppInfo.version.split('+').first}';
      for (final url in defaultUpdateSources().downloadUrls([githubReleaseAsset(tag, name)])) {
        add(url);
      }
    }
    return out;
  }

  static const Duration _downloadConnectTimeout = Duration(seconds: 15);
  static const Duration _downloadIdleTimeout = Duration(seconds: 30);
  static const int _downloadAttempts = 2;

  /// Available bytes on the volume holding [path], or null when unknown.
  Future<int?> _freeDiskBytes(String path) async {
    if (_freeDiskBytesOverride case final bytes?) return bytes;
    try {
      final result = await Process.run('/bin/df', <String>['-kP', path]);
      if (result.exitCode != 0) return null;
      final lines = '${result.stdout}'.trim().split('\n');
      if (lines.length < 2) return null;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      // POSIX df: Filesystem 1024-blocks Used Available Capacity Mounted on
      final available = cols.length >= 4 ? int.tryParse(cols[3]) : null;
      return available == null ? null : available * 1024;
    } catch (_) {
      return null;
    }
  }

  Future<void> _downloadArchive(DownloadUrl source, File target) async {
    final idle = _downloadIdleTimeoutOverride ?? _downloadIdleTimeout;
    Object? lastError;
    for (var attempt = 1; attempt <= _downloadAttempts; attempt++) {
      try {
        await _downloadArchiveOnce(source, target, idle);
        return;
      } catch (error) {
        lastError = error;
        // A missing asset (404/403) will not appear on retry: let the caller
        // move on to the next mirror. Transient errors get one more attempt.
        if (attempt == _downloadAttempts || !_isTransientDownloadError(error)) rethrow;
        _log('[dsh-go] runtime download attempt $attempt failed from ${source.url}: $error; retrying');
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {}
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
    throw lastError!;
  }

  Future<void> _downloadArchiveOnce(DownloadUrl source, File target, Duration idle) async {
    _log('[dsh-go] downloading runtime from ${source.url}');
    final client = HttpClient()..connectionTimeout = _downloadConnectTimeout;
    IOSink? sink;
    try {
      final request = await client.getUrl(source.url).timeout(_downloadConnectTimeout);
      for (final entry in source.headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      final response = await request.close().timeout(idle);
      if (response.statusCode != 200) throw _DownloadHttpError(response.statusCode);
      final total = response.contentLength > 0 ? response.contentLength : 0;
      var done = 0;
      sink = target.openWrite();
      // A stalled connection fails after [idle] instead of hanging the install
      // forever; a body shorter than its content length is not accepted.
      await for (final chunk in response.timeout(idle)) {
        sink.add(chunk);
        done += chunk.length;
        _progress('download', done, total);
      }
      await sink.close();
      sink = null;
      if (total > 0 && done < total) {
        throw HttpException('incomplete download: $done of $total bytes', uri: source.url);
      }
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
    }
  }

  bool _isTransientDownloadError(Object error) {
    if (error is _DownloadHttpError) {
      return error.statusCode >= 500 || error.statusCode == 429 || error.statusCode == 408;
    }
    return error is SocketException || error is HttpException || error is TimeoutException || error is HandshakeException;
  }

  Future<void> _moveDirectory(Directory from, Directory to) async {
    final code = await Process.run('/bin/mv', <String>[from.path, to.path]);
    if (code.exitCode != 0) {
      throw StateError('mv failed: ${code.stderr}');
    }
  }

  /// 补齐启动需要、但 tar 里可能没有的目录与安全模式 overlay。
  /// 自动电脑操作的 helper 来自 App 内的 tar；带着浏览器下载的隔离属性时
  /// Gatekeeper 会拦下它。解包后去掉隔离属性并确认签名还在。
  Future<void> _prepareCuaHelper(Directory runtimeDir) async {
    final native = Directory('${runtimeDir.path}/dsh/node_modules/@deepseek-ai/dsh-cua-macos/native');
    if (!await native.exists()) return;
    try {
      await Process.run('xattr', ['-dr', 'com.apple.quarantine', native.path]);
      final apps = await native.list(recursive: true).where((e) => e.path.endsWith('.app')).toList();
      for (final app in apps) {
        final verify = await Process.run('codesign', ['--verify', '--strict', app.path]);
        if (verify.exitCode != 0) {
          _log('[dsh-go] DSH Computer Use helper signature check failed: ${verify.stderr}');
        }
      }
    } catch (error) {
      _log('[dsh-go] could not prepare DSH Computer Use helper: $error');
    }
  }

  Future<void> _ensureRuntimeLayout(Directory runtimeDir, Map<String, Object?> manifest) async {
    final home = Directory('${runtimeDir.path}/home');
    final dshHome = Directory('${home.path}/.dsh');
    await dshHome.create(recursive: true);
    final etc = Directory('${runtimeDir.path}/etc/dsh-app');
    await etc.create(recursive: true);
    // overlay 里是绝对路径（bridge 在运行时的安装位置），所以每次启动前重写。
    final patch = File('${etc.path}/dsh-web.patch.yml');
    await patch.writeAsString(macLaunchOverlay(runtimeDir.path, cuaHelper: await cuaHelperPath(runtimeDir)));
    final safe = File('${etc.path}/safe-mode.patch.yml');
    await safe.writeAsString(macSafeOverlay);
  }

  // ---------------------------------------------------------------------------
  // 启动 / 停止

  @override
  Future<void> start({
    Map<String, String> env = const {},
    bool phoneStorage = false,
    EngineMode? mode,
    bool visualReplies = true,
  }) async {
    if (_official) {
      // 官方模式下 start() 只刷新连接：官方 App 没开时发出 error 状态即可。
      // 这里抛异常会让 EngineControl.ensureStarted 变成未捕获异常——它从
      // RootGate 的自动启动调用，返回值没人等，UI 就会卡在 error 上。
      final found = await _probeOfficial(force: true);
      _emitMap(_officialStatusMap(found));
      return;
    }
    if (_starting || _process != null || _resetting) return;
    // A first install reports `installed` before its cleanup finishes. A start
    // requested by that status (the setup-beside flow) waits for the install to
    // end instead of silently returning while `_installing` is still set.
    if (_installing) {
      final done = _installDone;
      if (done != null) await done.future;
      if (_starting || _process != null || _installing || _resetting) return;
    }
    // 占位必须在第一个 await 之前：自动启动可能从 build 和 listener 各来一次。
    _starting = true;
    final epoch = _epoch;
    final attempt = _startAttempt = Completer<void>();
    bool stale() => _epoch != epoch;
    void cancelled() {
      if (_process == null) _syncIdlePhase();
      _starting = false;
    }

    try {
      await _loadInstalledState();
      StartupMarks.mark('engine: state loaded');
      if (stale()) {
        cancelled();
        return;
      }
      if (_installedVersion == null) {
        _starting = false;
        throw PlatformException(code: 'not_installed', message: 'runtime is not installed');
      }
      // 随 App 带来的运行时比已装的新（如 macos-r8 → macos-r9）：先升级再启动。
      // install() 会保留 home（对话、插件、设置），旧运行时留作备份，失败自动回滚。
      final outdated = _bundledVersion != null && _installedVersion != _bundledVersion;
      if (outdated) {
        _starting = false;
        if (!attempt.isCompleted) attempt.complete();
        if (identical(_startAttempt, attempt)) _startAttempt = null;
        _log('[dsh-go] upgrading runtime $_installedVersion -> $_bundledVersion');
        await install();
        return await start(env: env, phoneStorage: phoneStorage, mode: mode, visualReplies: visualReplies);
      }
      if (mode != null) _mode = mode;
      _phase = RuntimePhase.starting;
      _error = null;
      _failure = null;
      _baseUrl = null;
      _token = null;
      _emit();
      final manifest = await _loadManifest();
      if (stale()) {
        cancelled();
        return;
      }
      if (manifest == null) throw StateError('runtime manifest missing');
      // A runtime for another CPU architecture must never be started: its
      // Node binary and native modules are single-architecture.
      final mismatch = manifestArchMismatch(manifest);
      if (mismatch != null) {
        InsightsDiagnosticBus.report(DiagnosticCode.runtimeArchMismatch);
        throw PlatformException(code: 'arch_mismatch', message: mismatch);
      }
      final runtimeDir = await _runtimeDir();
      final home = await _homeDir();
      await home.create(recursive: true);
      // 覆盖层里写的是绝对路径：App 被移动、运行时被手工替换后，启动前都要重写，
      // 否则 dsh-app-boot 会因读不到 overlay 直接崩溃。
      await _ensureRuntimeLayout(runtimeDir, manifest);
      StartupMarks.mark('engine: layout');
      if (stale()) {
        cancelled();
        return;
      }
      // 上次退出没能收掉的引擎（崩溃、强制退出）不能占着端口。
      await _reapStale(runtimeDir);
      if (stale()) {
        cancelled();
        return;
      }
      await _ensureSupportSkill(await _dshHome());
      if (stale()) {
        cancelled();
        return;
      }
      final port = await _pickPort();
      if (stale()) {
        cancelled();
        return;
      }
      _port = port;
      StartupMarks.mark('engine: prepared');

      final safe = _safeState != SafeModeState.off;
      final argv = _expandArgs(manifest, runtimeDir: runtimeDir.path, home: home.path, port: port, safe: safe);
      final launchEnv = <String, String>{
        'HOME': home.path,
        'DSH_HOME': '${home.path}/.dsh',
        'USER': Platform.environment['USER'] ?? 'dsh',
        'LOGNAME': Platform.environment['LOGNAME'] ?? 'dsh',
        'PATH': '${runtimeDir.path}/node/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin',
        'TMPDIR': '${(await _supportDir()).path}/tmp',
        'LANG': 'en_US.UTF-8',
        'TERM': 'xterm-256color',
        'NODE_OPTIONS': '--dns-result-order=ipv4first',
        // Node 24's V8 compile cache: the first boot fills it, later boots
        // load bytecode instead of compiling DSH's modules again. It lives
        // inside the installed runtime, so a runtime upgrade starts fresh.
        'NODE_COMPILE_CACHE': '${runtimeDir.path}/tmp/node-compile-cache',
        ...env,
      };
      if (safe) launchEnv['DSH_APP_SAFE_MODE'] = '1';
      final manifestEnv = (manifest['launchEnv'] as Map?) ?? const {};
      for (final entry in manifestEnv.entries) {
        final value = '${entry.value}'.replaceAll('{RUNTIME}', runtimeDir.path).replaceAll('{HOME}', home.path);
        launchEnv['${entry.key}'] = value;
      }
      await Directory(launchEnv['TMPDIR']!).create(recursive: true);
      // Stripping quarantine every launch walks the whole runtime tree; once
      // per installed runtime version is enough.
      await _stripQuarantineOnce(runtimeDir);
      if (stale()) {
        cancelled();
        return;
      }

      _log('[dsh-go] starting ${argv.join(' ')}');
      if (stale()) {
        cancelled();
        return;
      }
      final process = _processStarterOverride != null
          ? await _processStarterOverride(argv, launchEnv, home.path)
          : await Process.start(argv.first, argv.sublist(1), environment: launchEnv, workingDirectory: home.path);
      StartupMarks.mark('engine: spawned');
      if (stale()) {
        // Stop/reset/exit arrived while spawning: reclaim the late process so
        // it can never become a duplicate or orphan.
        await _reclaimLateProcess(process);
        cancelled();
        return;
      }
      _process = process;
      _stopping = false;
      _exitHandled = Completer<void>();
      try {
        await File('${runtimeDir.path}/tmp/dsh-web.pid').writeAsString('${process.pid}');
      } catch (_) {}
      _starting = false;

      process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (identical(_process, process) && !stale()) _onLine(line, 'stdout', process, epoch);
      }, onError: (Object e) => _log('[dsh-go] stdout: $e', 'stderr'));
      process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (identical(_process, process) && !stale()) _onLine(line, 'stderr', process, epoch);
      }, onError: (Object e) => _log('[dsh-go] stderr: $e', 'stderr'));
      unawaited(
        process.exitCode.then((code) {
          if (identical(_process, process)) unawaited(_onExit(code, process));
        }),
      );
    } catch (error) {
      if (stale()) {
        cancelled();
        return;
      }
      _starting = false;
      _process = null;
      _phase = RuntimePhase.error;
      _error = 'start failed: $error';
      // 引擎失败只由 main.dart 的 phase 监听按 starting→error / running→error 上报一次
      // （error_engine_start / error_engine_run），这里不再重复上报 error_runtime。
      if (error is! PlatformException || error.code != 'arch_mismatch') {
        InsightsDiagnosticBus.report(DiagnosticCode.engineStartFailed);
      }
      _emit();
      rethrow;
    } finally {
      if (identical(_startAttempt, attempt)) _startAttempt = null;
      if (!attempt.isCompleted) attempt.complete();
    }
  }

  /// Kills a process that finished spawning after its start attempt was
  /// cancelled, and waits for it to actually exit.
  Future<void> _reclaimLateProcess(Process process) async {
    try {
      process.kill(ProcessSignal.sigterm);
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          _log('[dsh-go] cancelled launch pid ${process.pid} did not exit', 'stderr');
        }
      }
      process.stdout.listen((_) {}, onError: (_) {});
      process.stderr.listen((_) {}, onError: (_) {});
    } catch (_) {
      // Already gone.
    }
  }

  void _syncIdlePhase() {
    if (_process != null) return;
    _baseUrl = null;
    _token = null;
    _phase = _installedVersion == null ? RuntimePhase.notInstalled : RuntimePhase.installed;
    _emit();
  }

  Future<void> _stripQuarantineOnce(Directory runtimeDir) async {
    final marker = File('${runtimeDir.path}/tmp/.quarantine-stripped');
    final version = _installedVersion ?? 'unknown';
    try {
      if (await marker.exists() && (await marker.readAsString()).trim() == version) return;
    } catch (_) {
      // Fall through to stripping.
    }
    try {
      await Process.run('/usr/bin/xattr', <String>['-dr', 'com.apple.quarantine', runtimeDir.path]);
      await marker.parent.create(recursive: true);
      await marker.writeAsString(version);
    } catch (_) {
      // Best effort: the next start tries again.
    }
  }

  List<String> _expandArgs(
    Map<String, Object?> manifest, {
    required String runtimeDir,
    required String home,
    required int port,
    required bool safe,
  }) => expandMacLaunchArgs(manifest, runtimeDir: runtimeDir, home: home, port: port, safe: safe);

  void _onLine(String line, String stream, Process process, int epoch) {
    // Parse the handshake from the raw line, but log only the redacted form.
    final match = _tokenLine.firstMatch(line);
    _log(line, stream);
    if (match == null || _token != null) return;
    if (!identical(_process, process) || _epoch != epoch) return;
    _baseUrl = match.group(1);
    _token = match.group(2);
    StartupMarks.mark('engine: token');
    unawaited(_becameReady(process, epoch));
  }

  Future<void> _becameReady(Process process, int epoch) async {
    final port = _port;
    final base = _baseUrl;
    final token = _token;
    if (port == null || base == null || token == null) return;
    bool current() => identical(_process, process) && _epoch == epoch && !_stopping;
    // The phone attach handshake and the support diagnostics are files and
    // process spawns the app does not wait for; run them beside the readiness
    // probe so they never hold the running state back.
    final phoneAttach = _official
        ? Future<void>.value()
        : _publishPhoneAttach(processId: process.pid, base: Uri.parse(base), token: token);
    unawaited(phoneAttach.catchError((Object _) {}));
    for (var i = 0; i < 120; i++) {
      if (!current()) return;
      try {
        final socket = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 500));
        socket.destroy();
        if (!current()) return;
        _healthyAt = DateTime.now();
        _phase = RuntimePhase.running;
        StartupMarks.mark('engine: ready');
        InsightsFeatureBus.report(InsightsFeature.engineStartOk);
        _strikes = 0;
        if (_safeState == SafeModeState.probation) _safeState = SafeModeState.off;
        _emit();
        _healthTimer?.cancel();
        _healthTimer = Timer(const Duration(milliseconds: _healthyMs), () {
          _log('[dsh-go] engine stayed healthy for ${_healthyMs ~/ 1000}s');
        });
        unawaited(_writeDiagnostics().catchError((Object _) {}));
        await _saveState();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    if (!current()) return;
    _log('[dsh-go] token seen but port $port never accepted connections', 'stderr');
    await _fail(
      kind: FailureKind.startupFailed,
      exitCode: 0,
      summary: 'engine did not listen',
      code: DiagnosticCode.engineStartTimeout,
    );
  }

  Future<void> _onExit(int code, Process process) async {
    if (!identical(_process, process)) return;
    final expected = _stopping;
    _process = null;
    _healthTimer?.cancel();
    final upSeconds = _healthyAt == null ? null : DateTime.now().difference(_healthyAt!).inSeconds;
    _baseUrl = null;
    _token = null;
    try {
      if (expected) {
        _stopping = false;
        _phase = _installedVersion == null ? RuntimePhase.notInstalled : RuntimePhase.installed;
        _emit();
        await _saveState();
        return;
      }
      _log('[dsh-go] engine exited ($code)', 'stderr');
      final kind = switch (code) {
        0 => FailureKind.killed,
        _ => upSeconds != null && upSeconds < 120 ? FailureKind.crashedEarly : FailureKind.crashedLate,
      };
      await _fail(kind: kind, exitCode: code, summary: 'engine exited with $code', upSeconds: upSeconds);
    } finally {
      final handled = _exitHandled;
      _exitHandled = null;
      if (handled != null && !handled.isCompleted) handled.complete();
    }
  }

  Future<void> _fail({
    required FailureKind kind,
    required int exitCode,
    String? summary,
    int? upSeconds,
    DiagnosticCode? code,
  }) async {
    final diagnostic = code ?? switch (kind) {
      FailureKind.startupFailed || FailureKind.launchFailed => DiagnosticCode.engineStartFailed,
      FailureKind.crashedEarly => DiagnosticCode.engineExitedEarly,
      FailureKind.crashedLate => DiagnosticCode.engineExitedLate,
      FailureKind.noSpace => DiagnosticCode.storageWriteFailed,
      FailureKind.killed => null,
    };
    if (diagnostic != null) InsightsDiagnosticBus.report(diagnostic);
    final safeMode = _safeState != SafeModeState.off;
    final failure = RuntimeFailure(
      kind: kind,
      at: DateTime.now(),
      exitCode: exitCode,
      safeMode: safeMode,
      summary: summary,
      recent: _logs.length > 40 ? _logs.sublist(_logs.length - 40) : List<String>.of(_logs),
      upSeconds: upSeconds,
    );
    _failure = failure;
    _phase = RuntimePhase.error;
    _error = 'engine failed: ${summary ?? kind.name}';
    // 同 _start：引擎失败由 phase 监听统一上报一次，避免 runtime + engineRun 双计。
    if (!safeMode && kind.counts) {
      _strikes += 1;
      if (_safeState == SafeModeState.probation) {
        _safeState = SafeModeState.on;
        _safeReason = 'probation';
        _notice('正常模式还是起不来，已回到安全模式。');
      } else if (_strikes >= 2 && _autoSafe) {
        _safeState = SafeModeState.on;
        _safeReason = 'auto';
        _notice('DSH 连续两次启动失败，已用安全模式启动。你的对话都在。');
      }
    }
    _emit();
    await _saveState();
  }

  @override
  Future<void> stop() {
    if (_official) {
      // 官方 DSH 由它自己的 App 管理，这里只是断开连接。
      _log('[dsh-go] official DSH keeps running; quit DeepSeek Harness to stop it');
      return Future<void>.value();
    }
    return _stoppingFuture ??= _stop().whenComplete(() => _stoppingFuture = null);
  }

  Future<void> _stop() async {
    // Invalidate any in-flight start before waiting on it: a cancelled start
    // observes the changed epoch after its next await and reclaims its process.
    _epoch += 1;
    final attempt = _startAttempt;
    if (attempt != null) {
      try {
        await attempt.future.timeout(const Duration(seconds: 15));
      } on TimeoutException {
        // Start is wedged in native IO; the epoch check still discards its result.
      }
    }
    final process = _process;
    if (process == null) {
      _stopping = false;
      _syncIdlePhase();
      await _saveState();
      await _clearPidFile();
      await _stopPhoneProxy();
      await _clearPhoneAttach();
      return;
    }
    _stopping = true;
    _phase = RuntimePhase.stopping;
    _emit();
    final exitHandled = _exitHandled;
    process.kill(ProcessSignal.sigterm);
    var exited = false;
    try {
      await process.exitCode.timeout(const Duration(seconds: 8));
      exited = true;
    } on TimeoutException {
      _log('[dsh-go] engine did not stop in 8s, killing it', 'stderr');
      process.kill(ProcessSignal.sigkill);
      try {
        await process.exitCode.timeout(const Duration(seconds: 4));
        exited = true;
      } on TimeoutException {
        _log('[dsh-go] engine pid ${process.pid} still alive after SIGKILL', 'stderr');
      }
    }
    if (exited && exitHandled != null && !exitHandled.isCompleted) {
      try {
        await exitHandled.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // _onExit is still persisting state; don't hang stop forever.
      }
    }
    if (_process != null && identical(_process, process)) {
      if (exited) {
        // The exit listener never ran (unexpected); settle the state ourselves.
        _process = null;
        _healthTimer?.cancel();
        _baseUrl = null;
        _token = null;
        _stopping = false;
        _phase = _installedVersion == null ? RuntimePhase.notInstalled : RuntimePhase.installed;
        _emit();
        await _saveState();
      } else {
        // Still alive: keep the reference so a new start cannot double-spawn.
        _stopping = false;
        _phase = RuntimePhase.error;
        _error = 'engine did not exit';
        _emit();
      }
    } else {
      _stopping = false;
    }
    await _clearPidFile();
    await _stopPhoneProxy();
    await _clearPhoneAttach();
  }

  /// 收掉上一次运行残留的引擎（pid 文件里的进程仍是本运行时启动的才动）。
  Future<void> _reapStale(Directory runtimeDir) async {
    final file = File('${runtimeDir.path}/tmp/dsh-web.pid');
    try {
      if (!await file.exists()) return;
      final pid = int.tryParse((await file.readAsString()).trim());
      if (pid == null || pid <= 0) {
        await file.delete();
        return;
      }
      final ps = await Process.run('/bin/ps', <String>['-o', 'command=', '-p', '$pid']);
      final command = ps.exitCode == 0 ? '${ps.stdout}' : '';
      if (command.contains(runtimeDir.path)) {
        await Process.run('/bin/kill', <String>['-TERM', '$pid']);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await Process.run('/bin/kill', <String>['-KILL', '$pid']);
        _log('[dsh-go] reaped stale engine (pid $pid)', 'stderr');
      }
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清不掉就算了，下一次启动还会再试。
    }
  }

  Future<void> _clearPidFile() async {
    try {
      final file = File('${(await _runtimeDir()).path}/tmp/dsh-web.pid');
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// 手机端（DSH Go）用 SSH 连这台 Mac 时，会读 `~/.dsh-app-remote/` 里 dsh-app 的握手文件
  /// 来复用已在运行的 `dsh web`（web.pid / web.st / web.cmd / web.log）。这里把内置引擎的
  /// pid、启动时间、默认启动命令和带 token 的地址写进去——手机就不会再起第二个 DSH，
  /// 也不会碰到官方 DSH 的 `~/.dsh`。
  Future<void> _publishPhoneAttach({required int processId, required Uri base, required String token}) async {
    final home = _userHome;
    if (home == null) return;
    try {
      final dir = Directory('$home/.dsh-app-remote');
      await dir.create(recursive: true);
      await Process.run('/bin/chmod', <String>['700', dir.path]);
      final st = await Process.run('/bin/ps', <String>['-p', '$processId', '-o', 'lstart=']);
      await File('${dir.path}/web.pid').writeAsString('$processId');
      // 手机端用 $(ps -p PID -o lstart=) 比较，保留列宽空格，只去掉行尾换行。
      await File('${dir.path}/web.st').writeAsString('${st.stdout}'.replaceFirst(RegExp(r'\n+$'), ''));
      await File('${dir.path}/web.cmd').writeAsString('dsh web');
      await File('${dir.path}/web.log').writeAsString('dsh web: $base?token=$token\n');
      for (final name in <String>['web.pid', 'web.st', 'web.cmd', 'web.log']) {
        await Process.run('/bin/chmod', <String>['600', '${dir.path}/$name']);
      }
      _log('[dsh-go] phone attach ready: ~/.dsh-app-remote (SSH reuses this engine)');
    } catch (error) {
      _log('[dsh-go] phone attach failed: $error', 'stderr');
    }
  }

  /// 引擎起来后写一份脱敏诊断，供 AI（dsh-go-support 技能）排查。
  /// 日志在进入缓冲区前已统一脱敏，这里再做一次防御性清洗。
  Future<void> _writeDiagnostics() async {
    try {
      final dshHome = await _dshHome();
      final dir = Directory('${dshHome.path}/dsh-app');
      await dir.create(recursive: true);
      final model = await Process.run('/usr/sbin/sysctl', <String>['-n', 'hw.model']);
      final arch = await Process.run('/usr/bin/uname', <String>['-m']);
      final tail = _logs.length > 60 ? _logs.sublist(_logs.length - 60) : List<String>.of(_logs);
      final archText = '${arch.stdout}'.trim();
      final modelText = '${model.stdout}'.trim();
      final appVersion = AppInfo.version.split('+').first;
      final buffer = StringBuffer()
        ..writeln('# DSH Go Mac diagnostics')
        ..writeln()
        ..writeln('- app: DSH Go Mac $appVersion')
        ..writeln('- platform: macOS ${Platform.operatingSystemVersion}')
        ..writeln('- arch: $archText')
        ..writeln('- model: $modelText')
        ..writeln('- engine: bundled (DSH ${_dshVersion ?? '?'}, Node ${_nodeVersion ?? '?'})')
        ..writeln('- runtime: ${_installedVersion ?? 'not installed'}')
        ..writeln('- phase: ${_phase.name}')
        ..writeln('- baseUrl: ${_baseUrl ?? '-'}')
        ..writeln('- safe mode: ${_safeState.name}${_safeReason == null ? '' : ' ($_safeReason)'}')
        ..writeln('- strikes: $_strikes')
        ..writeln('- recent failure: ${_failure?.summary ?? '-'}')
        ..writeln()
        ..writeln('## Log tail')
        ..writeln('```')
        ..writeAll(tail.map(redactRuntimeLine), '\n')
        ..writeln()
        ..writeln('```');
      final file = File('${dir.path}/diagnostics.md');
      await file.writeAsString(buffer.toString());
      await Process.run('/bin/chmod', <String>['600', file.path]);
      await _ensureSupportSkill(dshHome);
    } catch (_) {
      // 诊断写不出来不影响引擎。
    }
  }

  /// 内置技能：告诉模型先读诊断，再按症状回答。
  Future<void> _ensureSupportSkill(Directory dshHome) async {
    final dir = Directory('${dshHome.path}/skills/dsh-go-support');
    final file = File('${dir.path}/SKILL.md');
    if (await file.exists()) return;
    await dir.create(recursive: true);
    await file.writeAsString('''---
name: dsh-go-support
description: DSH Go Mac 的排障。用户说 App 连不上、引擎起不来、手机连不上、更新异常，或要你「看下诊断」时，先读 \$DSH_HOME/dsh-app/diagnostics.md（脱敏的版本、设备、运行时、启动方式、最近错误和日志尾部），再按症状给出结论和可直接粘贴的 issue 草稿。
whenToUse: 用户在 DSH Go Mac 上遇到连接、引擎、手机连接或更新问题，或直接要求排查这个 App。
---

# DSH Go Mac 排障

1. 先读 `\$DSH_HOME/dsh-app/diagnostics.md`。里面已有版本、macOS 版本与机型、引擎类型、启动方式、
   连接地址、安全模式、最近失败和日志尾部；不要重复问用户这些。
2. 日志里的 token 已被替换为 `<redacted>`，不要尝试恢复。
3. 手机连接问题：确认 App 在「本地 DSH · 自带」模式、内置引擎运行中，且 `~/.dsh-app-remote/`
   里有 `web.pid`、`web.st`、`web.cmd`、`web.log`；再检查 Mac 的「远程登录」是否开启。
4. 官方 DSH 与内置引擎是两套数据：官方用 `~/.dsh`，内置引擎用 App 自己的数据目录；不要把两者混在一起排查。
5. 结论要短：现象 → 原因 → 下一步。需要报 issue 时给一段可以直接粘贴的中文草稿，附上诊断里的版本与错误行。
''');
  }

  /// 官方模式下给手机一个可复用的本地代理；端口或 cookie 变了就重建。
  Future<void> _ensurePhoneProxy(OfficialDsh official) async {
    if (_phoneProxy != null && _phoneProxyTarget == official.port) return;
    await _stopPhoneProxy();
    try {
      final proxy = OfficialProxy(
        upstream: official.baseUri,
        cookie: official.cookie,
        onLog: (message) => _log('[dsh-go] $message'),
      );
      final started = await proxy.start();
      _phoneProxy = proxy;
      _phoneProxyTarget = official.port;
      await _publishPhoneAttach(
        processId: pid,
        base: Uri.parse('http://127.0.0.1:${started.port}/'),
        token: started.token,
      );
    } catch (error) {
      _log('[dsh-go] official phone proxy failed: $error', 'stderr');
      await _clearPhoneAttach();
    }
  }

  Future<void> _stopPhoneProxy() async {
    await _phoneProxy?.stop();
    _phoneProxy = null;
    _phoneProxyTarget = null;
  }

  Future<void> _clearPhoneAttach() async {
    final home = _userHome;
    if (home == null) return;
    for (final name in <String>['web.pid', 'web.st']) {
      try {
        final file = File('$home/.dsh-app-remote/$name');
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<int> _pickPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  // ---------------------------------------------------------------------------
  // 其余契约

  @override
  Future<List<String>> logs({int lines = 500}) async {
    if (_logs.length <= lines) return List<String>.of(_logs);
    return _logs.sublist(_logs.length - lines);
  }

  @override
  Future<RuntimeLogSnapshot> logSnapshot({int lines = 300}) async {
    final entries = _logEntries.length <= lines
        ? List<RuntimeLogEntry>.of(_logEntries)
        : _logEntries.sublist(_logEntries.length - lines);
    return RuntimeLogSnapshot(entries, _logSeq);
  }

  // macOS 没有移动端那套后台保活 / 提醒权限 / 重开 App：给出明确的“不支持”，
  // 而不是让调用方撞上 MissingPluginException。

  @override
  Future<String?> reminderAccess() async => null;

  @override
  Future<BackgroundProtection?> backgroundProtection() async => null;

  @override
  Future<BackgroundProtection?> setBackgroundProtection({
    bool? audioEnabled,
    bool? locationEnabled,
    bool? taskEnabled,
  }) async => null;

  @override
  Future<bool> openBackgroundProtectionSettings() async => false;

  @override
  Future<void> reopenApp() async {}

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<void> resetAndReinstall({ResetKeep keep = const ResetKeep()}) async {
    await reset(keep: keep);
    await install();
  }

  File _journalFile(Directory support) => File('${support.path}/reset-journal.json');

  Future<Map<String, Object?>?> _readJournal(Directory support) async {
    try {
      final file = _journalFile(support);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? decoded.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  /// Atomic journal write (tmp + rename) so a crash leaves either the old or
  /// the new recovery record, never a torn one.
  Future<void> _writeJournal(Directory support, Map<String, Object?> journal) async {
    final file = _journalFile(support);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(journal), flush: true);
    await tmp.rename(file.path);
  }

  Future<void> _deleteJournal(Directory support) async {
    try {
      final file = _journalFile(support);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _syncInstalledFromDisk() async {
    final dir = await _runtimeDir();
    final nodeBin = File('${dir.path}/node/bin/node');
    if (!await nodeBin.exists()) {
      _installedVersion = null;
      _phase = RuntimePhase.notInstalled;
      return;
    }
    if (_installedVersion == null) {
      try {
        final file = await _stateFile();
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) _installedVersion = decoded['installedVersion'] as String?;
        }
      } catch (_) {}
      _installedVersion ??= _bundledVersion;
    }
    _phase = _process != null ? RuntimePhase.running : RuntimePhase.installed;
  }

  /// Transactional reset: copy kept data to a new generation first, persist
  /// the recovery journal, then remove the runtime. Any failure before the
  /// journal is written leaves the runtime and state untouched.
  @override
  Future<void> reset({ResetKeep keep = const ResetKeep()}) async {
    if (_installing || _resetting) throw PlatformException(code: 'reset_busy');
    _resetting = true;
    _epoch += 1;
    try {
      await stop();
      final support = await _supportDir();
      final runtimeDir = await _runtimeDir();
      final journal = await _readJournal(support);
      final keeps = <Map<String, Object?>>[
        if (journal?['keeps'] is List)
          for (final entry in journal!['keeps']! as List)
            if (entry is Map) entry.cast<String, Object?>(),
      ];
      final home = Directory('${runtimeDir.path}/home/.dsh');
      final wantKeep = await home.exists() && (keep.uiAndSkills || keep.pluginsAndSettings);
      if (wantKeep) {
        final gen = DateTime.now().toUtc().microsecondsSinceEpoch.toString();
        final relDir = '$_keepStagingPrefix/$gen';
        final stash = Directory('${support.path}/$relDir');
        final tmp = Directory('${support.path}/$_keepStagingPrefix/.staging-$gen');
        final items = <String>[];
        try {
          if (await tmp.exists()) await tmp.delete(recursive: true);
          await tmp.create(recursive: true);
          if (keep.uiAndSkills) {
            for (final name in const <String>['dsh-go', 'skills']) {
              final from = Directory('${home.path}/$name');
              if (!await from.exists()) continue;
              await _copyDirectory(from, Directory('${tmp.path}/$name'));
              items.add(name);
            }
          }
          if (keep.pluginsAndSettings) {
            for (final name in const <String>['cordis.patch.yml', '.env', 'plugins', 'package.json']) {
              final fromFile = File('${home.path}/$name');
              final fromDir = Directory('${home.path}/$name');
              if (await fromFile.exists()) {
                final target = File('${tmp.path}/$name');
                await target.parent.create(recursive: true);
                await fromFile.copy(target.path);
                items.add(name);
              } else if (await fromDir.exists()) {
                await _copyDirectory(fromDir, Directory('${tmp.path}/$name'));
                items.add(name);
              }
            }
          }
          // Verify every copied top-level item landed in the staging tree.
          for (final name in items) {
            final ok = await File('${tmp.path}/$name').exists() || await Directory('${tmp.path}/$name').exists();
            if (!ok) throw StateError('kept item missing: $name');
          }
          if (items.isNotEmpty) {
            await Directory('${support.path}/$_keepStagingPrefix').create(recursive: true);
            if (await stash.exists()) await stash.delete(recursive: true);
            await tmp.rename(stash.path);
            keeps.add({'gen': gen, 'dir': relDir, 'items': items});
          } else {
            await tmp.delete(recursive: true);
          }
        } catch (error) {
          try {
            if (await tmp.exists()) await tmp.delete(recursive: true);
          } catch (_) {}
          InsightsErrorBus.report(InsightsErrorCategory.storage);
          // Nothing was moved or removed: the installed runtime stays valid.
          throw PlatformException(code: 'reset_failed', message: 'keep failed: $error');
        }
      }
      // Persisted recovery record comes before the destructive step.
      if (keeps.isNotEmpty) {
        await _writeJournal(support, {'v': 1, 'keeps': keeps, 'runtimeRemoved': false});
      }
      var runtimeGone = true;
      try {
        if (await runtimeDir.exists()) await runtimeDir.delete(recursive: true);
      } catch (error) {
        runtimeGone = !await runtimeDir.exists();
        if (!runtimeGone) {
          // The runtime is still (at least partially) on disk: reflect that
          // truthfully instead of claiming notInstalled.
          await _syncInstalledFromDisk();
          await _saveState();
          _emit();
          InsightsErrorBus.report(InsightsErrorCategory.storage);
          throw PlatformException(code: 'reset_failed', message: 'runtime: $error');
        }
      }
      try {
        final staging = Directory('${runtimeDir.path}.staging');
        if (await staging.exists()) await staging.delete(recursive: true);
      } catch (_) {}
      if (runtimeGone) {
        _installedVersion = null;
        _phase = RuntimePhase.notInstalled;
        _baseUrl = null;
        _token = null;
        _failure = null;
        _error = null;
        _strikes = 0;
        _safeState = SafeModeState.off;
        _safeReason = null;
        await _saveState();
        _emit();
        if (keeps.isNotEmpty) {
          await _writeJournal(support, {'v': 1, 'keeps': keeps, 'runtimeRemoved': true});
        } else {
          await _deleteJournal(support);
        }
      }
    } finally {
      _resetting = false;
    }
  }

  Future<void> _copyDirectory(Directory from, Directory to) async {
    await to.create(recursive: true);
    final result = await Process.run('/bin/cp', <String>['-R', '${from.path}/.', to.path]);
    if (result.exitCode != 0) throw StateError('cp failed: ${result.stderr}');
  }

  /// Clone a directory on APFS; fall back to a full copy on other volumes.
  Future<void> _cloneDirectory(Directory from, Directory to) async {
    await to.create(recursive: true);
    final clone = await Process.run('/bin/cp', <String>['-cR', '${from.path}/.', to.path]);
    if (clone.exitCode == 0) return;
    await _copyDirectory(from, to);
  }

  Future<void> _deleteKeepDir(Directory support, Map<String, Object?> entry) async {
    final rel = '${entry['dir'] ?? ''}';
    if (rel.isEmpty || rel.contains('..') || rel.startsWith('/')) return;
    try {
      final dir = Directory('${support.path}/$rel');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// Restores every pending kept generation into the new runtime's `.dsh`.
  /// Each generation is copied into a staging dir, moved into place and only
  /// then deleted; a failure leaves that generation and the journal intact.
  Future<String?> _restorePendingKeeps(Directory support, Directory runtimeDir, {required bool dropKept}) async {
    final journal = await _readJournal(support);
    final keeps = <Map<String, Object?>>[
      if (journal?['keeps'] is List)
        for (final entry in journal!['keeps']! as List)
          if (entry is Map) entry.cast<String, Object?>(),
    ];
    final referenced = keeps.map((e) => '${e['dir'] ?? ''}').toSet();
    final legacy = Directory('${support.path}/pending-keep');
    if (await legacy.exists() && !referenced.contains('pending-keep')) {
      keeps.add({'gen': 'legacy', 'dir': 'pending-keep', 'items': const <String>[]});
      referenced.add('pending-keep');
    }
    final keptRoot = Directory('${support.path}/$_keepStagingPrefix');
    if (await keptRoot.exists()) {
      try {
        final dirs = await keptRoot.list().where((e) => e is Directory).cast<Directory>().toList();
        dirs.sort((a, b) => a.path.compareTo(b.path));
        for (final dir in dirs) {
          final name = dir.path.split(Platform.pathSeparator).last;
          if (name.startsWith('.staging-')) continue;
          final rel = '$_keepStagingPrefix/$name';
          if (referenced.contains(rel)) continue;
          keeps.add({'gen': name, 'dir': rel, 'items': const <String>[]});
          referenced.add(rel);
        }
      } catch (_) {}
    }
    if (keeps.isEmpty) {
      await _deleteJournal(support);
      return null;
    }
    keeps.sort((a, b) => '${a['gen']}'.compareTo('${b['gen']}'));
    final dshHome = Directory('${runtimeDir.path}/home/.dsh');
    final remaining = List<Map<String, Object?>>.of(keeps);
    String? error;
    for (final entry in keeps) {
      if (dropKept) {
        await _deleteKeepDir(support, entry);
        remaining.remove(entry);
        continue;
      }
      final rel = '${entry['dir'] ?? ''}';
      if (rel.isEmpty || rel.contains('..') || rel.startsWith('/')) {
        remaining.remove(entry);
        continue;
      }
      final source = Directory('${support.path}/$rel');
      if (!await source.exists()) {
        remaining.remove(entry);
        continue;
      }
      final tmp = Directory('${dshHome.path}/.restore-${entry['gen'] ?? 'x'}');
      try {
        await dshHome.create(recursive: true);
        if (await tmp.exists()) await tmp.delete(recursive: true);
        await tmp.create(recursive: true);
        await _copyDirectory(source, tmp);
        await for (final entity in tmp.list(followLinks: false)) {
          final name = entity.path.split(Platform.pathSeparator).last;
          final target = '${dshHome.path}/$name';
          if (entity is Directory) {
            final existingDir = Directory(target);
            final existingFile = File(target);
            if (await existingDir.exists())
              await existingDir.delete(recursive: true);
            else if (await existingFile.exists())
              await existingFile.delete();
            await entity.rename(target);
          } else if (entity is File) {
            final existingDir = Directory(target);
            if (await existingDir.exists()) await existingDir.delete(recursive: true);
            await entity.rename(target);
          }
        }
        await tmp.delete(recursive: true);
        await _deleteKeepDir(support, entry);
        remaining.remove(entry);
      } catch (e) {
        error = '$e';
        try {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        } catch (_) {}
        break;
      }
    }
    if (remaining.isEmpty) {
      await _deleteJournal(support);
    } else {
      await _writeJournal(support, {'v': 1, 'keeps': remaining, 'runtimeRemoved': true});
    }
    return error;
  }

  @override
  Future<ManagedSkillInstallResponse> installManagedSkill({
    required String requestId,
    required String expectedRoot,
    required String expectedToken,
    required int? expectedGeneration,
    required String name,
    required Map<String, String> files,
  }) {
    final existing = _skillInstalls[requestId];
    if (existing != null) return existing;
    final future = _installManagedSkill(
      requestId: requestId,
      expectedToken: expectedToken,
      expectedGeneration: expectedGeneration,
      name: name,
      files: files,
    );
    _skillInstalls[requestId] = future;
    return future.whenComplete(() {
      _skillInstalls.remove(requestId);
      _cancelledSkillRequests.remove(requestId);
    });
  }

  Future<ManagedSkillInstallResponse> _installManagedSkill({
    required String requestId,
    required String expectedToken,
    required int? expectedGeneration,
    required String name,
    required Map<String, String> files,
  }) async {
    const stale = ManagedSkillInstallResponse(result: null, current: false, reason: 'stale');
    const cancelled = ManagedSkillInstallResponse(result: null, current: false, reason: 'cancelled');
    const invalid = ManagedSkillInstallResponse(result: null, current: false, reason: 'invalid');
    if (expectedToken != 'macos') return stale;
    if (_cancelledSkillRequests.contains(requestId)) return cancelled;
    if (expectedGeneration != null && expectedGeneration != _generation) return stale;
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safe.isEmpty) return invalid;
    bool cancelledNow() =>
        _cancelledSkillRequests.contains(requestId) ||
        (expectedGeneration != null && expectedGeneration != _generation);
    final dshHome = await _dshHome();
    final skillsDir = Directory('${dshHome.path}/skills');
    final dir = Directory('${skillsDir.path}/$safe');
    final nonce = requestId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final staged = Directory('${skillsDir.path}/.install-$safe-$nonce');
    final backup = Directory('${skillsDir.path}/.backup-$safe-$nonce');
    try {
      if (cancelledNow()) return cancelled;
      if (await staged.exists()) await staged.delete(recursive: true);
      await staged.create(recursive: true);
      for (final entry in files.entries) {
        if (cancelledNow()) return cancelled;
        final rel = entry.key.replaceAll('\\', '/');
        final segments = rel.split('/');
        if (rel.isEmpty || rel.startsWith('/') || segments.any((s) => s.isEmpty || s == '..' || s == '.')) {
          return invalid;
        }
        final target = File('${staged.path}/$rel');
        await target.parent.create(recursive: true);
        await target.writeAsString(entry.value, flush: true);
      }
      if (cancelledNow()) return cancelled;
      // Commit atomically: stage is complete, old copy moves aside first.
      await skillsDir.create(recursive: true);
      if (await backup.exists()) await backup.delete(recursive: true);
      final hadOld = await dir.exists();
      if (hadOld) await dir.rename(backup.path);
      try {
        await staged.rename(dir.path);
      } catch (_) {
        if (hadOld && await backup.exists() && !await dir.exists()) await backup.rename(dir.path);
        rethrow;
      }
      if (cancelledNow()) {
        // Cancel arrived during commit: roll back and report not current.
        try {
          await dir.delete(recursive: true);
          if (hadOld && await backup.exists()) await backup.rename(dir.path);
        } catch (_) {}
        return cancelled;
      }
      try {
        if (await backup.exists()) await backup.delete(recursive: true);
      } catch (_) {}
      _generation += 1;
      await _saveState();
      return ManagedSkillInstallResponse(result: dir.path, current: true);
    } catch (_) {
      return const ManagedSkillInstallResponse(result: null, current: false, reason: 'failed');
    } finally {
      try {
        if (await staged.exists()) await staged.delete(recursive: true);
      } catch (_) {}
    }
  }

  @override
  Future<void> cancelManagedSkill(String requestId) async {
    if (requestId.isEmpty) return;
    _cancelledSkillRequests.add(requestId);
    while (_cancelledSkillRequests.length > 64) {
      _cancelledSkillRequests.remove(_cancelledSkillRequests.first);
    }
  }

  @override
  Future<LastKnownGood> lastKnownGood() async => const LastKnownGood.none();

  @override
  Future<LastKnownGood> restoreLastKnownGood() async => const LastKnownGood.none();

  @override
  Future<List<SafeHazard>> safePreflight() async => const <SafeHazard>[];

  @override
  Future<List<String>> moveAside(List<String> paths) async => const <String>[];

  @override
  Future<void> clearFailure() async {
    _failure = null;
    if (_phase == RuntimePhase.error) {
      _phase = _installedVersion == null ? RuntimePhase.notInstalled : RuntimePhase.installed;
    }
    _emit();
  }

  @override
  Future<void> setAutoSafe(bool enabled) async {
    _autoSafe = enabled;
    await _saveState();
    _emit();
  }

  @override
  Future<void> setDirectEngine(bool enabled) async {
    // macOS 没有 PRoot / 直启之分，这个开关原样保留但不生效。
  }

  @override
  Future<void> setWorkspaceRecovery(bool enabled) async {
    // macOS 不需要 Android 的 workspace index 恢复路径。
  }

  File _profileFile(Directory dshHome, String profile) => File('${dshHome.path}/profiles/$profile/package.json');

  static const _coreBundles = <String>{'@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app'};

  @override
  Future<List<String>> thirdPartyPlugins() async {
    final dshHome = Directory('${(await _homeDir()).path}/.dsh');
    final file = _profileFile(dshHome, 'web');
    if (!await file.exists()) return const <String>[];
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is! Map) return const <String>[];
      final dsh = json['dsh'];
      if (dsh is! Map) return const <String>[];
      final profile = dsh['profile'];
      if (profile is! Map) return const <String>[];
      final bundles = profile['bundles'];
      if (bundles is! List) return const <String>[];
      return [
        for (final name in bundles)
          if (name is String && name.isNotEmpty && !_coreBundles.contains(name)) name,
      ];
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<List<String>> disableThirdPartyPlugins() async {
    final dshHome = Directory('${(await _homeDir()).path}/.dsh');
    final disabled = <String>[];
    for (final profile in const ['web', 'dsh-app-safe']) {
      final file = _profileFile(dshHome, profile);
      if (!await file.exists()) continue;
      try {
        final json = jsonDecode(await file.readAsString());
        if (json is! Map) continue;
        final dsh = json['dsh'];
        if (dsh is! Map) continue;
        final profileNode = dsh['profile'];
        if (profileNode is! Map) continue;
        final bundles = profileNode['bundles'];
        if (bundles is! List) continue;
        final kept = <String>[];
        final removed = <String>[];
        for (final name in bundles) {
          if (name is String && !_coreBundles.contains(name)) {
            removed.add(name);
          } else if (name is String) {
            kept.add(name);
          }
        }
        if (removed.isEmpty) continue;
        profileNode['bundles'] = kept;
        await file.writeAsString(const JsonEncoder.withIndent('  ').convert(json));
        disabled.addAll(removed);
      } catch (_) {
        // 配置损坏时不动它：恢复流程会提示用户。
      }
    }
    return disabled;
  }

  @override
  Future<void> setWorkspaceShare(bool enabled) async {
    // macOS 直接读写工作区，没有 Android 的 SAF 共享开关。
  }

  @override
  Future<void> setRootMaintenance(bool enabled) async {
    // macOS 不维护 rootfs。
  }

  @override
  Future<bool> openDocumentsUi({String scope = 'workspace'}) async {
    // macOS 用 Finder 打开工作区。
    if (!Platform.isMacOS) return false;
    final workspace = Directory('${(await _homeDir()).path}/workspace');
    if (!await workspace.exists()) return false;
    try {
      await Process.run('open', [workspace.path]);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setTawcEngine(bool enabled) async {
    // tawcroot 只适用于 Android 的 PRoot 启动方式。
  }

  @override
  Future<List<String>> failureLog() async =>
      _failure?.recent ?? (_logs.length > 40 ? _logs.sublist(_logs.length - 40) : List<String>.of(_logs));

  @override
  Future<StorageAccess> storageStatus() async => const StorageAccess(granted: true, permission: true, legacy: false);

  @override
  Future<StorageAccess> requestStorage() async => const StorageAccess(granted: true, permission: true, legacy: false);

  @override
  Future<bool> openAllFilesAccess() async => true;

  @override
  Future<bool?> batteryExempt() async => null;

  @override
  Future<bool?> requestBatteryExempt() async => null;

  @override
  Future<BackgroundSettingsInfo?> backgroundSettings() async => null;

  @override
  Future<String?> openBackgroundSettings() async => null;

  @override
  Future<String?> openVendorSettings(String vendorSwitch) async => null;

  @override
  Future<bool?> networkMetered() async => false;

  @override
  Future<void> setLocalWorkRunning(bool running) async {}
}

/// 存进 state 文件的安全模式状态名。
abstract final class SafeStateStateNames {
  static SafeModeState parse(String? wire) => switch (wire) {
    'on' => SafeModeState.on,
    'probation' => SafeModeState.probation,
    _ => SafeModeState.off,
  };
}

/// 展开运行时清单里的启动 argv（`{RUNTIME}` / `{HOME}` / `{PORT}` / `{DSH_PROFILE_ARGS}`）。
///
/// 单独拿出来是为了能在 `flutter test` 里验证，不需要真的装一份运行时。
List<String> expandMacLaunchArgs(
  Map<String, Object?> manifest, {
  required String runtimeDir,
  required String home,
  required int port,
  required bool safe,
}) {
  final launch = manifest['launch'];
  final raw = (launch is Map ? launch['argv'] as List? : null)?.cast<Object?>() ?? const <Object?>[];
  final args = <String>[];
  for (final item in raw) {
    var value = '$item'.replaceAll('{RUNTIME}', runtimeDir).replaceAll('{HOME}', home).replaceAll('{PORT}', '$port');
    if (value == '{DSH_PROFILE_ARGS}') {
      args.addAll(
        safe
            ? <String>[
                '--profile',
                'dsh-app-safe',
                '--from-default-profile',
                'web',
                '--patch',
                '$runtimeDir/etc/dsh-app/safe-mode.patch.yml',
              ]
            : <String>['web', '--patch', '$runtimeDir/etc/dsh-app/dsh-web.patch.yml'],
      );
      continue;
    }
    if (value == '{SAFE_PATCH}') {
      value = '$runtimeDir/etc/dsh-app/safe-mode.patch.yml';
    }
    args.add(value);
  }
  return args;
}

/// A manifest built for another CPU architecture cannot run here: the bundled
/// Node binary and native modules are single-architecture. Null when the
/// manifest does not name its abi or the process architecture is unknown.
String? manifestArchMismatch(Map<String, Object?> manifest) {
  final abi = manifest['abi'];
  final process = macProcessAbi();
  if (abi is! String || abi.isEmpty || process == null) return null;
  if (abi == process) return null;
  return '运行环境（$abi）与当前进程（$process）架构不一致，请安装对应架构的 DSH Go Mac 安装包。';
}

/// DSH's own Computer Use helper (`DSH Computer Use.app`), when this Mac can
/// run it and the person turned Mac control on. The helper ships inside the
/// bundled runtime's `@deepseek-ai/dsh-cua-macos` package.
Future<String?> cuaHelperPath(Directory runtimeDir) async {
  if (!Platform.isMacOS) return null;
  final major =
      int.tryParse(RegExp(r'^Version\s+(\d+)').firstMatch(Platform.operatingSystemVersion)?.group(1) ?? '') ?? 0;
  if (major < 14) return null;
  final config = File('${runtimeDir.parent.path}/mac-cua.json');
  if (!await config.exists()) return null;
  try {
    final json = jsonDecode(await config.readAsString());
    if (json is! Map || json['enabled'] != true) return null;
  } catch (_) {
    return null;
  }
  final abi = macProcessAbi();
  if (abi == null) return null;
  final bin = Directory('${runtimeDir.path}/dsh/node_modules/@deepseek-ai/dsh-cua-macos/native/bin/darwin-$abi');
  final current = File('${bin.path}/current.json');
  if (!await current.exists()) return null;
  try {
    final json = jsonDecode(await current.readAsString());
    final bundle = json is Map ? json['bundle'] : null;
    if (bundle is! String) return null;
    final helper = File('${bin.path}/$bundle/DSH Computer Use.app/Contents/MacOS/dsh-cua-native');
    if (await helper.exists()) return helper.path;
  } catch (_) {
    return null;
  }
  return null;
}

/// 正常启动的 overlay：插件安装走镜像 + 官方源，并加载 dsh-go-bridge 与 DSH 官方
/// 自动电脑操作（Computer Use）。只有用户打开「Mac 操控」时才挂载 CUA 工具。
String macLaunchOverlay(String runtimeDir, {String? cuaHelper}) {
  final helper = cuaHelper;
  final extra = helper == null
      ? ''
      : '''
    - id: cua-provider-registry
      name: '@deepseek-ai/dsh-computer-use'
    - id: cua-macos
      name: '@deepseek-ai/dsh-cua-macos'
      config:
        agentPreset: ptc
        offerSkill: true
        helperPath: '$helper'
        # 默认后台操作；少数应用需要系统键鼠时再向用户申请。
        blockSystemInput: false
        requireSystemInputApproval: true
''';
  return '''
# dsh-app: overlay for `dsh web`, written by DSH Go for macOS (edits here do not survive a restart).
- id: plugin-manager
  config:
    fallbackRegistries:
      - https://registry.npmmirror.com
      - https://registry.npmjs.org
- insert:
    - id: dsh-go-bridge
      name: $runtimeDir/bridge/lib/index.js
      config:
        appExecHosts: true
$extra${_bridgeSharedRows(runtimeDir)}''';
}

/// bridge bundle 的 cordis.patch.yml 里 `# --- shared rows ---` 之后的条目（伙伴预设等），
/// 与上游 rtbuild.py 的 bridge_shared_rows() 一致：bridge 以路径加载时不走 profile 的
/// bundle patch，只能由 overlay 带上。文件缺失（旧运行时/测试夹具）时返回空串。
String _bridgeSharedRows(String runtimeDir) {
  try {
    final source = File('$runtimeDir/bridge/cordis.patch.yml');
    if (!source.existsSync()) return '';
    final text = source.readAsStringSync();
    const marker = '    # --- shared rows ---\n';
    final index = text.indexOf(marker);
    if (index < 0) return '';
    return text
        .substring(index + marker.length)
        .replaceAll('name: dsh-go-bridge/companion/full-context', 'name: $runtimeDir/bridge/lib/companion/full-context.js');
  } catch (_) {
    return '';
  }
}

/// 安全模式 overlay：不加载插件管理。
const String macSafeOverlay = '''
# dsh-app safe mode overlay (written by DSH Go for macOS on every safe start).
- id: plugin-manager
  disabled: true
- id: tool-plugin-manager
  disabled: true
''';

/// A failed runtime install whose message is meant for the UI as-is (and for
/// the localized humanizer in engine_status.dart).
class _RuntimeInstallError implements Exception {
  const _RuntimeInstallError(this.message);

  final String message;

  @override
  String toString() => message;
}

class _DownloadHttpError implements Exception {
  const _DownloadHttpError(this.statusCode);

  final int statusCode;

  @override
  String toString() => 'HTTP $statusCode';
}
