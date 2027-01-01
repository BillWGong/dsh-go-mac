// Fault-injection tests for the macOS runtime lifecycle: reset transactions
// (R1), start/stop races (R2), managed-skill cancellation (R3) and handshake
// token redaction (L1). Everything runs in temp directories with fake
// processes and fake archives; no real user data or runtime is touched.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/diagnostics/diagnostic_codes.dart';
import 'package:dsh_app/insights/insights_models.dart';
import 'package:dsh_app/macos/mac_architecture.dart' show macProcessAbi;
import 'package:dsh_app/macos/mac_runtime.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart';
import 'package:dsh_app/ui/engine/engine_status.dart' show humanizeRuntimeError;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _manifest = <String, Object?>{
  'runtimeVersion': 'test-r1',
  'dshVersion': '0.0.0-test',
  'nodeVersion': '24.0.0',
  'launch': <String, Object?>{
    'argv': <String>['{RUNTIME}/node/bin/node', 'web', '--port', '{PORT}'],
  },
};

Future<Directory> _support() async {
  final dir = await Directory.systemTemp.createTemp('dsh-mac-lifecycle-');
  addTearDown(() async {
    try {
      await Process.run('/bin/chmod', ['-R', 'u+rwX', dir.path]);
    } catch (_) {}
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

Future<void> _writeInstalled(Directory support, {Set<String> skills = const {}}) async {
  final runtime = Directory('${support.path}/runtime');
  final node = File('${runtime.path}/node/bin/node');
  await node.parent.create(recursive: true);
  await node.writeAsString('#!/bin/sh\nsleep 30\n');
  for (final skill in skills) {
    final file = File('${runtime.path}/home/.dsh/skills/$skill/SKILL.md');
    await file.parent.create(recursive: true);
    await file.writeAsString('skill $skill\n');
  }
  await File('${support.path}/runtime-state.json')
      .writeAsString(jsonEncode({'installedVersion': 'test-r1', 'managedSkillGeneration': 0}));
}

Future<File> _runtimeArchive(Directory dir) async {
  final pkg = Directory('${dir.path}/pkg/runtime');
  final node = File('${pkg.path}/node/bin/node');
  await node.parent.create(recursive: true);
  await node.writeAsString('#!/bin/sh\nexit 0\n');
  final readme = File('${pkg.path}/home/.dsh/README.md');
  await readme.parent.create(recursive: true);
  await readme.writeAsString('new runtime\n');
  final archive = File('${dir.path}/runtime.tar.gz');
  final result = await Process.run('/usr/bin/tar', ['-czf', archive.path, '-C', '${dir.path}/pkg', 'runtime']);
  if (result.exitCode != 0) throw StateError('tar failed: ${result.stderr}');
  return archive;
}

Future<Map<String, Object?>> _manifestFor(File archive) async {
  final digest = await sha256.bind(archive.openRead()).first;
  return {..._manifest, 'archiveSha256': digest.toString(), 'uncompressedBytes': 0};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L1 handshake token redaction', () {
    test('redactRuntimeLine removes tokens, keys, passwords and bearer values', () {
      expect(redactRuntimeLine('dsh web: http://127.0.0.1:1234/?token=SECRET_abc-123'), isNot(contains('SECRET')));
      expect(redactRuntimeLine('api_key=sk-live-123 password: hunter2'), isNot(contains('sk-live')));
      expect(redactRuntimeLine('api_key=sk-live-123 password: hunter2'), isNot(contains('hunter2')));
      expect(redactRuntimeLine('Authorization: Bearer abc.def.ghi'), isNot(contains('abc.def.ghi')));
      expect(redactRuntimeLine('hello world'), 'hello world');
    });

    test('a token printed by the engine never reaches logs, events, diagnostics or failure tails', () async {
      final support = await _support();
      await _writeInstalled(support);
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: _manifest,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) => Process.start('/bin/sh', [
          '-c',
          'printf "dsh web: http://127.0.0.1:9/?token=SECRET_TOKEN_123\\n"; sleep 20',
        ]),
      );
      final events = <RuntimeEvent>[];
      final sub = bridge.events.listen(events.add);
      addTearDown(sub.cancel);

      await bridge.start();
      // Wait until the handshake line has been processed.
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (DateTime.now().isBefore(deadline) && !(await bridge.logs()).any((line) => line.contains('redacted'))) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      // Give diagnostics a moment; it is written off the handshake path.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await bridge.stop();

      final logs = await bridge.logs();
      expect(logs, isNotEmpty);
      expect(logs.any((line) => line.contains('SECRET_TOKEN_123')), isFalse);
      expect(logs.any((line) => line.contains('token=<redacted>')), isTrue);
      final logEvents = events.whereType<RuntimeLogsEvent>().expand((e) => e.entries).map((e) => e.line);
      expect(logEvents.any((line) => line.contains('SECRET_TOKEN_123')), isFalse);
      // RuntimeStatusEvent.token is the connection credential the UI needs;
      // it is a structured field, never the raw handshake line in logs/events.
      final failureLog = await bridge.failureLog();
      expect(failureLog.any((line) => line.contains('SECRET_TOKEN_123')), isFalse);
      final diagnostics = File('${support.path}/runtime/home/.dsh/dsh-app/diagnostics.md');
      if (await diagnostics.exists()) {
        expect(await diagnostics.readAsString(), isNot(contains('SECRET_TOKEN_123')));
      }
      // The phone attach file is the documented 0600 handshake carrier; it is
      // outside logs/events and deleted on stop.
      expect(await File('${home.path}/.dsh-app-remote/web.pid').exists(), isFalse);
    });

    test('start enables the V8 compile cache and reports running before diagnostics finish', () async {
      final support = await _support();
      await _writeInstalled(support);
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      Map<String, String>? seenEnv;
      String? seenPort;
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: _manifest,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) async {
          seenEnv = env;
          seenPort = argv[argv.indexOf('--port') + 1];
          return Process.start('/bin/sh', [
            '-c',
            'printf "dsh web: http://127.0.0.1:$seenPort/?token=READY_1\\n"; sleep 20',
          ]);
        },
      );
      final phases = <RuntimePhase>[];
      final sub = bridge.events.listen((event) {
        if (event is RuntimeStatusEvent) phases.add(event.status.phase);
      });
      addTearDown(sub.cancel);
      await bridge.start();
      // The readiness probe connects to the port named in the token line; a
      // listener opened now accepts it (the probe retries every 250 ms).
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, int.parse(seenPort!));
      addTearDown(listener.close);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) && !phases.contains(RuntimePhase.running)) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(phases, contains(RuntimePhase.running));
      expect(seenEnv!['NODE_COMPILE_CACHE'], '${support.path}/runtime/tmp/node-compile-cache');
      expect(seenEnv!['NODE_OPTIONS'], '--dns-result-order=ipv4first');
      await bridge.stop();
    });
  });

  group('R2 start/stop race', () {
    test('stop while spawn is pending reclaims the late process and never reports running', () async {
      final support = await _support();
      await _writeInstalled(support);
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      final entered = Completer<void>();
      final gate = Completer<void>();
      Process? spawned;
      var spawnCount = 0;
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: _manifest,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) async {
          spawnCount += 1;
          entered.complete();
          await gate.future;
          spawned = await Process.start('/bin/sleep', ['20']);
          return spawned!;
        },
      );
      final phases = <RuntimePhase>[];
      final sub = bridge.events.listen((event) {
        if (event is RuntimeStatusEvent) phases.add(event.status.phase);
      });
      addTearDown(sub.cancel);
      await bridge.status();

      final starting = bridge.start();
      final secondStart = bridge.start(); // duplicate start is a no-op
      await entered.future;
      await secondStart;
      final stopping = bridge.stop();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gate.complete();
      await starting;
      await stopping;

      expect(spawnCount, 1);
      expect(spawned, isNotNull);
      await spawned!.exitCode.timeout(const Duration(seconds: 3));
      expect(phases, isNot(contains(RuntimePhase.running)));
      final status = await bridge.status();
      expect(status.phase, RuntimePhase.installed);
      expect(await File('${support.path}/runtime/tmp/dsh-web.pid').exists(), isFalse);
    });

    test('stop during readiness cancels the probe without failing the engine', () async {
      final support = await _support();
      await _writeInstalled(support);
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: _manifest,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) =>
            Process.start('/bin/sh', ['-c', 'printf "dsh web: http://127.0.0.1:9/?token=ready-token\\n"; sleep 20']),
      );
      await bridge.status();
      final phases = <RuntimePhase>[];
      final sub = bridge.events.listen((event) {
        if (event is RuntimeStatusEvent) phases.add(event.status.phase);
      });
      addTearDown(sub.cancel);
      await bridge.start();
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (DateTime.now().isBefore(deadline) && !(await bridge.logs()).any((line) => line.contains('redacted'))) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final stopping = bridge.stop();
      await stopping.timeout(const Duration(seconds: 6));
      expect(phases, isNot(contains(RuntimePhase.error)));
      final status = await bridge.status();
      expect(status.phase, RuntimePhase.installed);
      expect(phases, isNot(contains(RuntimePhase.running)), reason: 'stopped before healthy');
    });
  });

  group('R1 reset transaction', () {
    test('keeps data across reset/install and restores legacy pending-keep too', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      final legacy = Directory('${support.path}/pending-keep');
      await legacy.create(recursive: true);
      await File('${legacy.path}/legacy.txt').writeAsString('legacy\n');
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: _manifest);
      await bridge.status();

      await bridge.reset(keep: const ResetKeep(uiAndSkills: true));
      expect((await bridge.status()).phase, RuntimePhase.notInstalled);
      expect(await Directory('${support.path}/runtime').exists(), isFalse);
      expect(await File('${support.path}/reset-journal.json').exists(), isTrue);
      final keptEntries = await Directory('${support.path}/kept').list().toList();
      expect(keptEntries.whereType<Directory>(), hasLength(1));

      final archive = await _runtimeArchive(await _support());
      final installer = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: await _manifestFor(archive),
        archiveFileOverride: archive,
      );
      await installer.install();
      expect((await installer.status()).phase, RuntimePhase.installed);
      const restoredSkill = 'runtime/home/.dsh/skills/keep-skill/SKILL.md';
      expect(await File('${support.path}/$restoredSkill').exists(), isTrue);
      expect(await File('${support.path}/runtime/home/.dsh/legacy.txt').readAsString(), 'legacy\n');
      expect(await File('${support.path}/pending-keep').exists(), isFalse);
      expect(await File('${support.path}/reset-journal.json').exists(), isFalse);
      final keptAfter = await Directory('${support.path}/kept').list().toList();
      expect(keptAfter, isEmpty);
    });

    test('a copy failure aborts reset without touching the runtime or state', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: _manifest);
      await bridge.status();
      final keptRoot = Directory('${support.path}/kept');
      await keptRoot.create(recursive: true);
      await Process.run('/bin/chmod', ['555', keptRoot.path]);
      addTearDown(() => Process.run('/bin/chmod', ['755', keptRoot.path]));

      await expectLater(
        bridge.reset(keep: const ResetKeep(uiAndSkills: true)),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'reset_failed')),
      );
      expect(await File('${support.path}/runtime/node/bin/node').exists(), isTrue);
      expect((await bridge.status()).phase, RuntimePhase.installed);
      expect(await File('${support.path}/reset-journal.json').exists(), isFalse);
      expect(await Directory('${support.path}/kept/.staging-marker').exists(), isFalse);
    });

    test('two consecutive resets restore every kept generation', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'first'});
      final firstBridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: _manifest);
      await firstBridge.status();
      await firstBridge.reset(keep: const ResetKeep(uiAndSkills: true));

      final archive = await _runtimeArchive(await _support());
      final manifest = await _manifestFor(archive);
      final installer = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
      );
      await installer.install();
      expect(await File('${support.path}/runtime/home/.dsh/skills/first/SKILL.md').exists(), isTrue);

      // Second cycle: add another skill, reset again, reinstall again.
      final second = File('${support.path}/runtime/home/.dsh/skills/second/SKILL.md');
      await second.parent.create(recursive: true);
      await second.writeAsString('second\n');
      final secondBridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await secondBridge.status();
      await secondBridge.reset(keep: const ResetKeep(uiAndSkills: true));
      final installer2 = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
      );
      await installer2.install();
      expect(await File('${support.path}/runtime/home/.dsh/skills/first/SKILL.md').exists(), isTrue);
      expect(await File('${support.path}/runtime/home/.dsh/skills/second/SKILL.md').exists(), isTrue);
      expect(await File('${support.path}/reset-journal.json').exists(), isFalse);
    });
  });

  group('R3 managed skill cancel contract', () {
    test('installs atomically, rejects stale generations and path traversal', () async {
      final support = await _support();
      await _writeInstalled(support);
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: _manifest);
      final ok = await bridge.installManagedSkill(
        requestId: 'req-1',
        expectedRoot: '${support.path}/runtime/home/.dsh',
        expectedToken: 'macos',
        expectedGeneration: null,
        name: 'demo',
        files: {'SKILL.md': 'hello\n'},
      );
      expect(ok.current, isTrue);
      expect(ok.result, endsWith('/skills/demo'));
      expect(await File('${ok.result}/SKILL.md').readAsString(), 'hello\n');
      expect((await bridge.status()).managedSkillGeneration, 1);

      final stale = await bridge.installManagedSkill(
        requestId: 'req-stale',
        expectedRoot: '${support.path}/runtime/home/.dsh',
        expectedToken: 'macos',
        expectedGeneration: 0,
        name: 'stale',
        files: {'SKILL.md': 'nope'},
      );
      expect(stale.current, isFalse);
      expect(stale.reason, 'stale');

      final evil = await bridge.installManagedSkill(
        requestId: 'req-evil',
        expectedRoot: '${support.path}/runtime/home/.dsh',
        expectedToken: 'macos',
        expectedGeneration: 1,
        name: 'evil',
        files: {'../escape.txt': 'x'},
      );
      expect(evil.current, isFalse);
      expect(evil.reason, 'invalid');
      expect(await File('${support.path}/runtime/home/.dsh/escape.txt').exists(), isFalse);
    });

    test('cancel before or during an install prevents any success receipt or leftover', () async {
      final support = await _support();
      await _writeInstalled(support);
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: _manifest);

      await bridge.cancelManagedSkill('req-cancelled');
      final early = await bridge.installManagedSkill(
        requestId: 'req-cancelled',
        expectedRoot: '${support.path}/runtime/home/.dsh',
        expectedToken: 'macos',
        expectedGeneration: 0,
        name: 'cancelled',
        files: {'SKILL.md': 'x'},
      );
      expect(early.current, isFalse);
      expect(early.reason, 'cancelled');
      expect(await Directory('${support.path}/runtime/home/.dsh/skills/cancelled').exists(), isFalse);

      final future = bridge.installManagedSkill(
        requestId: 'req-mid',
        expectedRoot: '${support.path}/runtime/home/.dsh',
        expectedToken: 'macos',
        expectedGeneration: 0,
        name: 'midway',
        files: {for (var i = 0; i < 40; i++) 'f$i.txt': 'x' * 200},
      );
      await bridge.cancelManagedSkill('req-mid');
      final mid = await future;
      expect(mid.current, isFalse);
      expect(mid.result, isNull);
      expect(await Directory('${support.path}/runtime/home/.dsh/skills/midway').exists(), isFalse);
      // Generation must not have advanced for a cancelled request.
      expect((await bridge.status()).managedSkillGeneration, isNull);
      final skillsDir = Directory('${support.path}/runtime/home/.dsh/skills');
      final leftovers = await skillsDir.exists()
          ? await skillsDir.list().where((e) => e.path.contains('.install-') || e.path.contains('.backup-')).toList()
          : <FileSystemEntity>[];
      expect(leftovers, isEmpty);
    });
  });

  group('engine failure reporting', () {
    test('a failed start reports through the phase transition only, not error_runtime', () async {
      final support = await _support();
      await _writeInstalled(support);
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: _manifest,
        processStarterOverride: (argv, env, cwd) async => throw StateError('spawn failed'),
      );
      final reported = <InsightsErrorCategory>[];
      final bus = InsightsErrorBus.stream.listen(reported.add);
      addTearDown(bus.cancel);
      final phases = <RuntimePhase>[];
      final phaseSub = bridge.events.listen((event) {
        if (event is RuntimeStatusEvent) phases.add(event.status.phase);
      });
      addTearDown(phaseSub.cancel);
      await bridge.status();
      await expectLater(bridge.start(), throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // main.dart listens for starting→error and records error_engine_start once.
      expect(phases, contains(RuntimePhase.error));
      // The bridge itself must not also emit error_runtime for the same failure.
      expect(reported, isNot(contains(InsightsErrorCategory.runtime)));
    });
  });

  group('on-demand runtime archive', () {
    Future<File> xzArchive(Directory dir) async {
      final pkg = Directory('${dir.path}/pkg/runtime');
      final node = File('${pkg.path}/node/bin/node');
      await node.parent.create(recursive: true);
      await node.writeAsString('#!/bin/sh\nexit 0\n');
      final archive = File('${dir.path}/runtime.tar.xz');
      final result = await Process.run('/usr/bin/tar', ['-cJf', archive.path, '-C', '${dir.path}/pkg', 'runtime']);
      if (result.exitCode != 0) throw StateError('tar failed: ${result.stderr}');
      return archive;
    }

    Future<HttpServer> serve(Map<String, List<int>> files) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        final body = files[request.uri.path];
        if (body == null) {
          request.response.statusCode = 404;
        } else {
          request.response.statusCode = 200;
          request.response.contentLength = body.length;
          request.response.add(body);
        }
        unawaited(request.response.close());
      });
      return server;
    }

    // flutter_test 默认把 HttpClient 换成一律返回 400 的假实现；下载测试走本机
    // loopback HTTP 服务，需要暂时恢复真实客户端。
    Future<T> realHttp<T>(Future<T> Function() body) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        return await body();
      } finally {
        HttpOverrides.global = previous;
      }
    }

    Future<Map<String, Object?>> downloadManifest(File archive, {required Object url, Object? urls}) async {
      final digest = await sha256.bind(archive.openRead()).first;
      return {
        ..._manifest,
        'runtimeVersion': 'test-download',
        // A name no bundled asset uses, so the bridge must download it.
        'archive': 'assets/runtime-macos/runtime-download-test.tar.xz',
        'archiveSha256': digest.toString(),
        'uncompressedBytes': 0,
        'url': url,
        'urls': ?urls,
      };
    }

    test('downloads the xz archive named by the manifest and installs it', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final server = await serve({'/runtime-arm64.tar.xz': await archive.readAsBytes()});
      final manifest = await downloadManifest(
        archive,
        url: 'http://127.0.0.1:${server.port}/runtime-arm64.tar.xz',
      );
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await realHttp(bridge.install);
      expect((await bridge.status()).phase, RuntimePhase.installed);
      expect(await File('${support.path}/runtime/node/bin/node').exists(), isTrue);
    });

    test('falls back to the next url when the first source fails', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final server = await serve({'/mirror/runtime-arm64.tar.xz': await archive.readAsBytes()});
      final manifest = await downloadManifest(
        archive,
        url: 'http://127.0.0.1:${server.port}/missing.tar.xz',
        urls: ['http://127.0.0.1:${server.port}/mirror/runtime-arm64.tar.xz'],
      );
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await realHttp(bridge.install);
      expect((await bridge.status()).phase, RuntimePhase.installed);
      final logs = await bridge.logs();
      expect(logs.any((line) => line.contains('runtime download failed')), isTrue);
    });

    test('rejects a downloaded archive whose sha256 does not match', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final server = await serve({'/runtime-arm64.tar.xz': await archive.readAsBytes()});
      final manifest = await downloadManifest(
        archive,
        url: 'http://127.0.0.1:${server.port}/runtime-arm64.tar.xz',
      );
      manifest['archiveSha256'] = '0' * 64;
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await expectLater(
        realHttp(bridge.install),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'install_failed')),
      );
      // 校验失败不落盘：运行时目录被清掉，状态回到未安装（可重试）。
      expect(await Directory('${support.path}/runtime').exists(), isFalse);
      expect((await bridge.status()).phase, RuntimePhase.notInstalled);
    });

    test('a 404 mirror is not retried while a transient 500 is retried and succeeds', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final bytes = await archive.readAsBytes();
      var missingHits = 0;
      var flakyHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        if (request.uri.path == '/missing.tar.xz') {
          missingHits += 1;
          request.response.statusCode = 404;
        } else if (request.uri.path == '/flaky.tar.xz') {
          flakyHits += 1;
          if (flakyHits == 1) {
            request.response.statusCode = 500;
          } else {
            request.response.statusCode = 200;
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          }
        } else {
          request.response.statusCode = 404;
        }
        unawaited(request.response.close());
      });
      final manifest = await downloadManifest(
        archive,
        url: 'http://127.0.0.1:${server.port}/missing.tar.xz',
        urls: ['http://127.0.0.1:${server.port}/flaky.tar.xz'],
      );
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await realHttp(bridge.install);
      expect((await bridge.status()).phase, RuntimePhase.installed);
      expect(missingHits, 1);
      expect(flakyHits, 2);
    });

    test('a stalled mirror times out, cleans up, and a later install succeeds', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final bytes = await archive.readAsBytes();
      var stall = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          request.response.statusCode = 200;
          request.response.contentLength = bytes.length;
          if (stall) {
            request.response.add(bytes.sublist(0, 16));
            await request.response.flush(); // then never finish the body
          } else {
            request.response.add(bytes);
            await request.response.close();
          }
        } catch (_) {
          // The client gave up on the stalled response; that is the point.
        }
      });
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:${server.port}/runtime.tar.xz');
      final diagnostics = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(diagnostics.add);
      addTearDown(sub.cancel);
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        downloadIdleTimeoutOverride: const Duration(milliseconds: 400),
      );
      await expectLater(
        realHttp(bridge.install),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'install_failed')),
      );
      // Nothing was installed: the status reloads from disk as not installed
      // while the error message is kept for the failure card.
      expect((await bridge.status()).phase, RuntimePhase.notInstalled);
      expect(await Directory('${support.path}/runtime').exists(), isFalse);
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(diagnostics.map((d) => d.code), contains(DiagnosticCode.runtimeDownloadFailed));

      // Recovery: the mirror is healthy again; the same install can be retried.
      stall = false;
      await realHttp(bridge.install);
      expect((await bridge.status()).phase, RuntimePhase.installed);
      expect(await File('${support.path}/runtime/node/bin/node').exists(), isTrue);
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
    });

    test('a truncated download is rejected without leaving a partial runtime', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final bytes = await archive.readAsBytes();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          request.response.statusCode = 200;
          request.response.contentLength = bytes.length + 4096;
          request.response.add(bytes.sublist(0, bytes.length ~/ 2));
          await request.response.close(); // short body: fewer bytes than promised
        } catch (_) {}
      });
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:${server.port}/runtime.tar.xz');
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await expectLater(
        realHttp(bridge.install),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'install_failed')),
      );
      // Nothing was installed: the status reloads from disk as not installed
      // while the error message is kept for the failure card.
      expect((await bridge.status()).phase, RuntimePhase.notInstalled);
      expect(await Directory('${support.path}/runtime').exists(), isFalse);
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
    });

    test('a corrupt archive fails extraction and keeps the existing runtime and data', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      final garbage = File('${support.path}/garbage.tar.gz')..writeAsBytesSync(List<int>.generate(2048, (i) => i % 251));
      final digest = await sha256.bind(garbage.openRead()).first;
      final manifest = <String, Object?>{
        ..._manifest,
        'runtimeVersion': 'test-corrupt',
        'archive': 'assets/runtime-macos/runtime-download-test.tar.xz',
        'archiveSha256': digest.toString(),
        'uncompressedBytes': 0,
      };
      final diagnostics = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(diagnostics.add);
      addTearDown(sub.cancel);
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: garbage,
      );
      await expectLater(
        bridge.install(),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'install_failed')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(diagnostics.map((d) => d.code), contains(DiagnosticCode.runtimeExtractionFailed));
      // The previous installation is intact and usable; staging is gone.
      expect(await File('${support.path}/runtime/node/bin/node').exists(), isTrue);
      expect(await File('${support.path}/runtime/home/.dsh/skills/keep-skill/SKILL.md').exists(), isTrue);
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
      expect((await bridge.status()).installedVersion, 'test-r1');
    });

    test('insufficient disk space fails fast with a clear reason and keeps the existing runtime', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      final archive = await xzArchive(await _support());
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:9/unused.tar.xz');
      manifest['uncompressedBytes'] = 8 * 1024 * 1024 * 1024;
      final diagnostics = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(diagnostics.add);
      addTearDown(sub.cancel);
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
        freeDiskBytesOverride: 512 * 1024 * 1024,
      );
      await expectLater(
        bridge.install(),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'install_failed')),
      );
      final status = await bridge.status();
      // The existing installation is still the one on disk, and the failure
      // reason is kept for the failure card.
      expect(status.phase, RuntimePhase.installed);
      expect(status.installedVersion, 'test-r1');
      expect(status.error, contains('存储空间不足：需要约 8192 MB，当前可用 512 MB'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(diagnostics.map((d) => d.code), contains(DiagnosticCode.runtimeDiskSpace));
      // Nothing was written or removed: the old runtime and its data survive.
      expect(await File('${support.path}/runtime/node/bin/node').exists(), isTrue);
      expect(await File('${support.path}/runtime/home/.dsh/skills/keep-skill/SKILL.md').exists(), isTrue);
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
    });

    test('a runtime archive for another architecture is rejected before downloading', () async {
      final process = macProcessAbi();
      if (process == null) return;
      final support = await _support();
      final archive = await xzArchive(await _support());
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:9/unused.tar.xz');
      manifest['abi'] = process == 'x64' ? 'arm64' : 'x64';
      final diagnostics = <DiagnosticSignal>[];
      final sub = InsightsDiagnosticBus.stream.listen(diagnostics.add);
      addTearDown(sub.cancel);
      final bridge = MacRuntimeBridge(appSupportPath: support.path, manifestOverride: manifest);
      await expectLater(
        bridge.install(),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'arch_mismatch')),
      );
      // Nothing was installed: the status reloads from disk as not installed
      // while the error message is kept for the failure card.
      expect((await bridge.status()).phase, RuntimePhase.notInstalled);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(diagnostics.map((d) => d.code), contains(DiagnosticCode.runtimeArchMismatch));
      expect(await Directory('${support.path}/runtime').exists(), isFalse);
    });

    test('installing over the same version keeps the engine home and removes staging', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:9/unused.tar.xz');
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
      );
      await bridge.install();
      final note = File('${support.path}/runtime/home/.dsh/user-note.md');
      await note.parent.create(recursive: true);
      await note.writeAsString('my data');
      await bridge.install();
      expect((await bridge.status()).phase, RuntimePhase.installed);
      expect(await note.readAsString(), 'my data');
      expect(await Directory('${support.path}/runtime.staging').exists(), isFalse);
      expect(await Directory('${support.path}/runtime.old').exists(), isFalse);
    });

    test('after a restart the installed runtime starts without the download source', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:9/unused.tar.xz');
      final first = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
      );
      await first.install();

      // A new process: no archive override, the download URL is dead, yet the
      // installed runtime must come from disk and start.
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      String? seenPort;
      final restarted = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) async {
          seenPort = argv[argv.indexOf('--port') + 1];
          return Process.start('/bin/sh', [
            '-c',
            'printf "dsh web: http://127.0.0.1:$seenPort/?token=OFFLINE_1\\n"; sleep 20',
          ]);
        },
      );
      final phases = <RuntimePhase>[];
      final sub = restarted.events.listen((event) {
        if (event is RuntimeStatusEvent) phases.add(event.status.phase);
      });
      addTearDown(sub.cancel);
      final status = await restarted.status();
      expect(status.phase, RuntimePhase.installed);
      expect(status.installedVersion, 'test-download');
      await restarted.start();
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, int.parse(seenPort!));
      addTearDown(listener.close);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) && !phases.contains(RuntimePhase.running)) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(phases, contains(RuntimePhase.running));
      await restarted.stop();
    });

    test('a start requested while the install is still finishing waits and starts', () async {
      final support = await _support();
      final archive = await xzArchive(await _support());
      final manifest = await downloadManifest(archive, url: 'http://127.0.0.1:9/unused.tar.xz');
      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      String? seenPort;
      late final MacRuntimeBridge bridge;
      Future<void>? startRequested;
      bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
        userHomeOverride: home.path,
        processStarterOverride: (argv, env, cwd) async {
          seenPort = argv[argv.indexOf('--port') + 1];
          return Process.start('/bin/sh', [
            '-c',
            'printf "dsh web: http://127.0.0.1:$seenPort/?token=AFTER_INSTALL\\n"; sleep 20',
          ]);
        },
      );
      // The setup-beside flow reacts to the `installed` status, which is
      // emitted before the install's own cleanup has finished.
      final sub = bridge.events.listen((event) {
        if (event is RuntimeStatusEvent && event.status.phase == RuntimePhase.installed) {
          startRequested ??= bridge.start();
        }
      });
      addTearDown(sub.cancel);
      await bridge.install();
      expect(startRequested, isNotNull);
      await startRequested;
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, int.parse(seenPort!));
      addTearDown(listener.close);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) && (await bridge.status()).phase != RuntimePhase.running) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect((await bridge.status()).phase, RuntimePhase.running);
      await bridge.stop();
    });

    test('runtime install errors are humanized for the UI in both languages', () {
      expect(
        humanizeRuntimeError('install failed: 存储空间不足：需要约 8192 MB，当前可用 512 MB'),
        isNotNull,
      );
      expect(humanizeRuntimeError('install failed: StateError: runtime download failed: HTTP 404'), isNotNull);
      expect(humanizeRuntimeError('install failed: Bad state: archive checksum mismatch'), isNotNull);
    });
  });

  group('R4 runtime upgrade', () {
    test('start upgrades an older installed runtime in place and keeps home', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      await File(
        '${support.path}/runtime-state.json',
      ).writeAsString(jsonEncode({'installedVersion': 'test-r0', 'managedSkillGeneration': 0}));

      final pkgRoot = await _support();
      final pkg = Directory('${pkgRoot.path}/pkg/runtime');
      final node = File('${pkg.path}/node/bin/node');
      await node.parent.create(recursive: true);
      await node.writeAsString('''#!/bin/sh
port=""
while [ \$# -gt 0 ]; do
  if [ "\$1" = "--port" ]; then port="\$2"; shift 2; else shift; fi
done
printf 'dsh web: http://127.0.0.1:%s/?token=upgrade-token\\n' "\$port"
exec /usr/bin/nc -k -l 127.0.0.1 "\$port" >/dev/null 2>&1
''');
      await Process.run('/bin/chmod', ['+x', node.path]);
      final readme = File('${pkg.path}/home/.dsh/README.md');
      await readme.parent.create(recursive: true);
      await readme.writeAsString('new runtime\n');
      final archive = File('${pkgRoot.path}/runtime.tar.gz');
      final tar = await Process.run('/usr/bin/tar', ['-czf', archive.path, '-C', '${pkgRoot.path}/pkg', 'runtime']);
      expect(tar.exitCode, 0);
      final manifest = await _manifestFor(archive);

      final home = await Directory.systemTemp.createTemp('dsh-test-home-');
      addTearDown(() => home.delete(recursive: true));
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
        userHomeOverride: home.path,
      );
      expect((await bridge.status()).installedVersion, 'test-r0');

      await bridge.start();
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (DateTime.now().isBefore(deadline) && (await bridge.status()).phase != RuntimePhase.running) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final status = await bridge.status();
      expect(status.installedVersion, 'test-r1');
      expect(status.phase, RuntimePhase.running);
      // 升级保留旧的 home：对话、插件与设置不丢。
      expect(await File('${support.path}/runtime/home/.dsh/skills/keep-skill/SKILL.md').exists(), isTrue);
      expect(await bridge.logs().then((lines) => lines.any((l) => l.contains('upgrading runtime test-r0 -> test-r1'))), isTrue);
      await bridge.stop();
    });

    test('runtime upgrade keeps preferences, sessions, workspace and consent', () async {
      final support = await _support();
      await _writeInstalled(support, skills: {'keep-skill'});
      await File(
        '${support.path}/runtime-state.json',
      ).writeAsString(jsonEncode({'installedVersion': 'test-r0', 'managedSkillGeneration': 0}));
      final prefs = File('${support.path}/shared_preferences.json');
      await prefs.writeAsString(jsonEncode({'flutter.insights_consent': true, 'flutter.last_session': 'sess-1'}));
      final prefsBefore = await prefs.readAsString();
      final session = File('${support.path}/runtime/home/.dsh/sessions/sess-1.jsonl');
      await session.parent.create(recursive: true);
      await session.writeAsString('{"turn":1}\n');
      final workspace = File('${support.path}/runtime/home/work/project/notes.md');
      await workspace.parent.create(recursive: true);
      await workspace.writeAsString('my notes');

      final pkgRoot = await _support();
      final pkg = Directory('${pkgRoot.path}/pkg/runtime');
      final node = File('${pkg.path}/node/bin/node');
      await node.parent.create(recursive: true);
      await node.writeAsString('#!/bin/sh\nexit 0\n');
      final archive = File('${pkgRoot.path}/runtime.tar.gz');
      expect((await Process.run('/usr/bin/tar', ['-czf', archive.path, '-C', '${pkgRoot.path}/pkg', 'runtime'])).exitCode, 0);
      final manifest = await _manifestFor(archive);
      final bridge = MacRuntimeBridge(
        appSupportPath: support.path,
        manifestOverride: manifest,
        archiveFileOverride: archive,
      );
      await bridge.install();
      final status = await bridge.status();
      expect(status.phase, RuntimePhase.installed);
      expect(status.installedVersion, 'test-r1');
      // User preferences, Insights consent, session history and workspace
      // files survive the runtime replacement untouched.
      expect(await prefs.readAsString(), prefsBefore);
      expect(await session.readAsString(), '{"turn":1}\n');
      expect(await workspace.readAsString(), 'my notes');
      expect(await File('${support.path}/runtime/home/.dsh/skills/keep-skill/SKILL.md').exists(), isTrue);
      expect(await Directory('${support.path}/runtime.old').exists(), isFalse);
    });
  });
}
