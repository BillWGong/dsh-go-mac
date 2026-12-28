import 'dart:io';

import 'package:dsh_app/macos/mac_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// macOS 本机引擎的启动参数 / overlay：不用真装运行时就该能验证。
void main() {
  const manifest = <String, Object?>{
    'launch': <String, Object?>{
      'argv': <String>[
        '{RUNTIME}/node/bin/node',
        '{RUNTIME}/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
        '{DSH_PROFILE_ARGS}',
        '--host',
        '127.0.0.1',
        '--port',
        '{PORT}',
        '--no-open',
      ],
    },
  };

  List<String> expand({bool safe = false}) =>
      expandMacLaunchArgs(manifest, runtimeDir: '/R', home: '/H', port: 4123, safe: safe);

  test('正常启动：web + 正常 overlay', () {
    expect(expand(), <String>[
      '/R/node/bin/node',
      '/R/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
      'web',
      '--patch',
      '/R/etc/dsh-app/dsh-web.patch.yml',
      '--host',
      '127.0.0.1',
      '--port',
      '4123',
      '--no-open',
    ]);
  });

  test('安全模式：救援 profile + 安全 overlay，端口照常', () {
    expect(expand(safe: true), <String>[
      '/R/node/bin/node',
      '/R/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
      '--profile',
      'dsh-app-safe',
      '--from-default-profile',
      'web',
      '--patch',
      '/R/etc/dsh-app/safe-mode.patch.yml',
      '--host',
      '127.0.0.1',
      '--port',
      '4123',
      '--no-open',
    ]);
  });

  test('overlay 里是运行时的绝对路径，DSH 才能按路径加载 bridge', () {
    expect(macLaunchOverlay('/R'), contains('name: /R/bridge/lib/index.js'));
    expect(macLaunchOverlay('/R'), contains('- id: plugin-manager'));
    // bridge 0.5.0：外部 agent 后端 / 蜂巢在宿主进程里运行。
    expect(macLaunchOverlay('/R'), contains('appExecHosts: true'));
    final cua = macLaunchOverlay('/R', cuaHelper: '/C/DSH Computer Use.app/Contents/MacOS/dsh-cua-native');
    expect(cua, contains('cua-macos'));
    expect(cua, contains('@deepseek-ai/dsh-cua-macos'));
    expect(cua, contains("helperPath: '/C/DSH Computer Use.app/Contents/MacOS/dsh-cua-native'"));
    expect(cua, contains('agentPreset: ptc'));
  });

  test('overlay 带上 bridge 的 shared rows（伙伴预设），并把 full-context 指到运行时路径', () async {
    final root = await Directory.systemTemp.createTemp('dsh-overlay-');
    addTearDown(() => root.delete(recursive: true));
    final bridge = Directory('${root.path}/bridge')..createSync();
    File('${bridge.path}/cordis.patch.yml').writeAsStringSync('''
- insert:
    - id: dsh-go-bridge
      name: dsh-go-bridge
    # --- shared rows ---
    - id: preset-dsh-go-companion
      name: '@deepseek-ai/dsh-agent-preset'
    - id: full
      name: dsh-go-bridge/companion/full-context
''');
    final overlay = macLaunchOverlay(root.path);
    expect(overlay, contains('preset-dsh-go-companion'));
    expect(overlay, contains('name: ${root.path}/bridge/lib/companion/full-context.js'));
    expect(overlay, isNot(contains('name: dsh-go-bridge/companion/full-context')));
  });

  test('CUA helper is only injected when enabled and present', () async {
    final root = await Directory.systemTemp.createTemp('dsh-cua-gate-');
    addTearDown(() => root.delete(recursive: true));
    final runtime = Directory('${root.path}/runtime')..createSync();
    final bin = Directory('${runtime.path}/dsh/node_modules/@deepseek-ai/dsh-cua-macos/native/bin/darwin-arm64')
      ..createSync(recursive: true);
    File('${bin.path}/current.json').writeAsStringSync('{"bundle":"abc"}');
    final helper = File('${bin.path}/abc/DSH Computer Use.app/Contents/MacOS/dsh-cua-native')
      ..createSync(recursive: true);
    final config = File('${root.path}/mac-cua.json');

    expect(await cuaHelperPath(runtime), isNull);
    await config.writeAsString('{"enabled":true}');
    expect(await cuaHelperPath(runtime), helper.path);
    await config.writeAsString('{"enabled":false}');
    expect(await cuaHelperPath(runtime), isNull);
  });

  test('安全模式 overlay 不加载 bridge', () {
    expect(macSafeOverlay, contains('disabled: true'));
    expect(macSafeOverlay, isNot(contains('dsh-go-bridge')));
  });
}
