// 隔离测试数据（仅本地真机验收 / 性能测试用）：设置环境变量
// DSH_GO_ISOLATED_HOME=<目录> 时，把 SharedPreferences 与安全存储（API Key 等）
// 改存到该目录下的 JSON 文件，不读写用户真实的偏好设置与登录钥匙串。
// 未设置该变量时完全不生效，生产行为不变。

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../secrets/secure_storage.dart';

/// 若设置了 DSH_GO_ISOLATED_HOME，启用隔离存储并返回该目录；否则返回 null。
Directory? enableIsolatedTestData() {
  final raw = Platform.environment['DSH_GO_ISOLATED_HOME']?.trim();
  if (raw == null || raw.isEmpty) return null;
  final root = Directory(raw)..createSync(recursive: true);
  SharedPreferencesStorePlatform.instance = _FileSharedPreferencesStore(
    File('${root.path}/shared_preferences.json'),
  );
  AppSecureStorage.isolatedSecretsFile = '${root.path}/secrets.json';
  return root;
}

class _FileSharedPreferencesStore extends SharedPreferencesStorePlatform {
  _FileSharedPreferencesStore(this.file);

  final File file;

  Map<String, Object> _read() {
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) {
        return {for (final entry in decoded.entries) '${entry.key}': entry.value as Object};
      }
    } catch (_) {
      // 缺失或损坏都按空存储处理。
    }
    return <String, Object>{};
  }

  void _write(Map<String, Object> data) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(data));
  }

  @override
  Future<bool> remove(String key) async {
    final data = _read()..remove(key);
    _write(data);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final data = _read()..[key] = value;
    _write(data);
    return true;
  }

  @override
  Future<bool> clear() => clearWithParameters(ClearParameters(filter: PreferencesFilter(prefix: 'flutter.')));

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final filter = parameters.filter;
    final data = _read()
      ..removeWhere(
        (key, _) => key.startsWith(filter.prefix) && (filter.allowList == null || filter.allowList!.contains(key)),
      );
    _write(data);
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: 'flutter.')));

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) async {
    final filter = parameters.filter;
    return Map<String, Object>.from(_read())..removeWhere(
      (key, _) => !key.startsWith(filter.prefix) || (filter.allowList != null && !filter.allowList!.contains(key)),
    );
  }
}
