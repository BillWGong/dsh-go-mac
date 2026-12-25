// macOS 自动电脑操作（DSH Computer Use）的设置与权限状态。
//
// DSH 0.3 自带官方 Computer Use：引擎通过 `@deepseek-ai/dsh-cua-macos` 启动
// `DSH Computer Use.app` 辅助程序，模型用辅助功能树和截图操作应用。这个文件只
// 负责开关、组件位置和两项系统权限；真正的工具由引擎加载。
//
// 权限查询/申请走 helper 的 host-only JSON-lines 协议。直接启动 helper 的
// 共享服务（`--ensure-shared`），连上它在该用户临时目录里的 Unix socket。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../insights/insights_models.dart';

class MacCuaStatus {
  const MacCuaStatus({
    this.supported = false,
    this.osVersion = '',
    this.enabled = false,
    this.helperReady = false,
    this.helperPath,
    this.accessibility = false,
    this.screenRecording = false,
    this.error,
  });

  final bool supported;
  final String osVersion;
  final bool enabled;
  final bool helperReady;
  final String? helperPath;
  final bool accessibility;
  final bool screenRecording;
  final String? error;

  bool get permissionsReady => accessibility && screenRecording;

  MacCuaStatus copyWith({bool? enabled, bool? accessibility, bool? screenRecording, String? error}) => MacCuaStatus(
    supported: supported,
    osVersion: osVersion,
    enabled: enabled ?? this.enabled,
    helperReady: helperReady,
    helperPath: helperPath,
    accessibility: accessibility ?? this.accessibility,
    screenRecording: screenRecording ?? this.screenRecording,
    error: error ?? this.error,
  );
}

class MacCuaClient {
  MacCuaClient({Future<Directory> Function()? supportDir}) : _supportDir = supportDir ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDir;

  Future<Directory> _support() async {
    final dir = await _supportDir();
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> _configFile() async => File('${(await _support()).path}/mac-cua.json');

  /// Helper 的可执行文件：`native/bin/darwin-arm64/current.json` 指向的签名 App。
  Future<File?> helper() async {
    if (!Platform.isMacOS) return null;
    final support = await _support();
    final bin = Directory('${support.path}/runtime/dsh/node_modules/@deepseek-ai/dsh-cua-macos/native/bin/darwin-arm64');
    final current = File('${bin.path}/current.json');
    if (!await current.exists()) return null;
    try {
      final json = jsonDecode(await current.readAsString());
      final bundle = json is Map ? json['bundle'] : null;
      if (bundle is! String) return null;
      final file = File('${bin.path}/$bundle/DSH Computer Use.app/Contents/MacOS/dsh-cua-native');
      if (await file.exists()) return file;
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<bool> enabled() async {
    final file = await _configFile();
    if (!await file.exists()) return false;
    try {
      final json = jsonDecode(await file.readAsString());
      return json is Map && json['enabled'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setEnabled(bool value) async {
    final file = await _configFile();
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert({'enabled': value}));
    await Process.run('chmod', ['600', file.path]);
  }

  Future<MacCuaStatus> status() async {
    final helper = await this.helper();
    final enabled = await this.enabled();
    final osVersion = Platform.operatingSystemVersion;
    final major = int.tryParse(RegExp(r'^Version\s+(\d+)').firstMatch(osVersion)?.group(1) ?? '') ?? 0;
    if (!Platform.isMacOS || major < 14) {
      return MacCuaStatus(osVersion: osVersion, enabled: enabled, helperReady: false);
    }
    if (helper == null) {
      return MacCuaStatus(
        supported: true,
        osVersion: osVersion,
        enabled: enabled,
        helperReady: false,
        error: '安装包缺少 DSH Computer Use 组件',
      );
    }
    try {
      final result = await _call(helper, 'permissionStatus', const {});
      return MacCuaStatus(
        supported: true,
        osVersion: osVersion,
        enabled: enabled,
        helperReady: true,
        helperPath: helper.path,
        accessibility: result['accessibility'] == true,
        screenRecording: result['screenRecording'] == true,
      );
    } catch (e) {
      return MacCuaStatus(
        supported: true,
        osVersion: osVersion,
        enabled: enabled,
        helperReady: true,
        helperPath: helper.path,
        error: '$e',
      );
    }
  }

  Future<MacCuaStatus> requestPermission(String kind) async {
    final helper = await this.helper();
    if (helper == null) throw StateError('安装包缺少 DSH Computer Use 组件');
    final permission = kind == 'screenRecording' ? 'screenRecording' : 'accessibility';
    final zh = permission == 'accessibility';
    final result = await _call(helper, 'requestPermission', {
      'permission': permission,
      'settingsMessage': zh ? '在系统设置中打开 DSH Computer Use 的开关。' : 'Turn on DSH Computer Use in System Settings.',
      'instruction': zh ? '拖动 DSH Computer Use.app 到列表，然后打开开关。' : 'Drag DSH Computer Use.app into the list, then turn it on.',
      'backLabel': zh ? '返回' : 'Back',
      'finderLabel': zh ? '在访达中显示' : 'Show in Finder',
      'unavailableMessage': zh ? '无法打开系统设置，请手动打开。' : 'System Settings could not be opened; open it manually.',
      'pollIntervalMs': 1000,
    });
    final status = MacCuaStatus(
      supported: true,
      osVersion: Platform.operatingSystemVersion,
      enabled: await enabled(),
      helperReady: true,
      helperPath: helper.path,
      accessibility: result['accessibility'] == true,
      screenRecording: result['screenRecording'] == true,
    );
    if (status.accessibility || status.screenRecording) {
      InsightsFeatureBus.report(InsightsFeature.cuaAuth);
    }
    return status;
  }

  Future<void> openSettings(String kind) async {
    final helper = await this.helper();
    if (helper == null) return;
    final permission = kind == 'screenRecording' ? 'screenRecording' : 'accessibility';
    await _call(helper, 'openPermissionSettings', {
      'permission': permission,
      'settingsMessage': '在系统设置中打开 DSH Computer Use 的开关。',
    });
  }

  /// 与 helper 共享服务握手，然后发一条请求。
  Future<Map<String, Object?>> _call(File helper, String method, Map<String, Object?> params) async {
    final bytes = await helper.readAsBytes();
    final runtimeKey = sha256.convert(bytes).toString();
    final uid = (await Process.run('id', ['-u'])).stdout.toString().trim();
    final dir = Directory('/tmp/dsh-cua-$uid');
    await dir.create(recursive: true);
    await Process.run('chmod', ['700', dir.path]);

    final launch = await Process.run(helper.path, [
      '--ensure-shared',
      '--runtime-key',
      runtimeKey,
      '--runtime-directory',
      dir.path,
      '--startup-timeout-ms',
      '8000',
    ]).timeout(const Duration(seconds: 12));
    if (launch.exitCode != 0) {
      throw StateError('DSH Computer Use 启动失败：${launch.stdout}${launch.stderr}');
    }

    final socket = await _connect(File('${dir.path}/$runtimeKey.sock'));
    try {
      final channel = _Channel(socket);
      await channel.handshake(runtimeKey);
      final result = await channel.request(method, params);
      return result;
    } finally {
      socket.kill();
    }
  }

  /// Dart 没有 Unix domain socket；macOS 自带的 nc 可以把它接到 stdin/stdout。
  Future<Process> _connect(File socket) async {
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    Object? last;
    while (DateTime.now().isBefore(deadline)) {
      try {
        if (await socket.exists()) {
          return await Process.start('/usr/bin/nc', ['-U', socket.path]);
        }
      } catch (e) {
        last = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('连不上 DSH Computer Use${last == null ? '' : '：$last'}');
  }
}

class _Channel {
  _Channel(this.process) {
    process.stdout.transform(utf8.decoder).listen(
      _receive,
      onError: (Object e) {
        _pending?.completeError(e);
        _handshake?.completeError(e);
      },
      onDone: () {
        const error = 'DSH Computer Use 已断开';
        if (_pending case final pending? when !pending.isCompleted) pending.completeError(StateError(error));
        if (_handshake case final handshake? when !handshake.isCompleted) handshake.completeError(StateError(error));
      },
    );
  }

  final Process process;
  final _buffer = StringBuffer();
  Completer<Map<String, Object?>>? _handshake;
  Completer<Map<String, Object?>>? _pending;

  void _write(String line) => process.stdin.write('$line\n');

  void _receive(String chunk) {
    _buffer.write(chunk);
    while (true) {
      final text = _buffer.toString();
      final newline = text.indexOf('\n');
      if (newline < 0) return;
      final line = text.substring(0, newline);
      _buffer
        ..clear()
        ..write(text.substring(newline + 1));
      if (line.trim().isEmpty) continue;
      final decoded = jsonDecode(line);
      if (decoded is! Map) continue;
      final map = decoded.cast<String, Object?>();
      if (_handshake case final handshake? when !handshake.isCompleted) {
        if (map['type'] == 'ready') {
          handshake.complete(const {});
        } else {
          handshake.completeError(StateError('${map['code'] ?? 'NATIVE_PROTOCOL'}：${map['message'] ?? line}'));
        }
      } else {
        _pending?.complete(map);
        _pending = null;
      }
    }
  }

  Future<void> handshake(String runtimeKey) async {
    final completer = _handshake = Completer<Map<String, Object?>>();
    _write(
      jsonEncode({
        'type': 'hello',
        'protocol': 1,
        'runtimeKey': runtimeKey,
        'config': {
          'maxRequestBytes': 1048576,
          'maxResponseBytes': 33554432,
          'axTimeoutMs': 3000,
          'textEventIntervalMs': 0.25,
          'maxClickHoldMs': 5000,
          'screenshotTimeoutMs': 5000,
          'timeoutMs': 30000,
          'graceMs': 5000,
          'recentActivityWindowMs': 30000,
          'inputGap': {
            'show': {'quietForMs': 500, 'maxWaitMs': 2000, 'events': 'keyboard'},
            'activate': {'quietForMs': 1000, 'maxWaitMs': 4000, 'events': 'keyboard'},
            'useSystemInput': {'quietForMs': 500, 'maxWaitMs': 1000, 'events': 'all'},
          },
          'activityReadKey': _uuid(),
        },
      }),
    );
    await completer.future.timeout(const Duration(seconds: 8));
  }

  Future<Map<String, Object?>> request(String method, Map<String, Object?> params) async {
    final completer = _pending = Completer<Map<String, Object?>>();
    final id = _uuid();
    _write(jsonEncode({'id': id, 'method': method, 'params': params}));
    final reply = await completer.future.timeout(const Duration(seconds: 20));
    final error = reply['error'];
    if (error is Map) throw StateError('${error['code'] ?? 'ERROR'}：${error['message'] ?? ''}');
    final result = reply['result'];
    return result is Map ? result.cast<String, Object?>() : const {};
  }

  static String _uuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
