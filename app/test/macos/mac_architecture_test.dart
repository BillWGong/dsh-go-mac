// Native architecture detection (sysctl-based) and its Insights reporting:
// Intel Mac, Apple Silicon native, Apple Silicon under Rosetta, unknown.

import 'package:dsh_app/insights/insights_models.dart';
import 'package:dsh_app/insights/insights_queue.dart';
import 'package:dsh_app/macos/mac_architecture.dart';
import 'package:dsh_app/macos/mac_architecture_page.dart';
import 'package:dsh_app/macos/mac_runtime.dart' show manifestArchMismatch;
import 'package:dsh_app/state/locale_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => MacArchitecture.debugSetCached(null));

  group('runtime architecture guard', () {
    test('a runtime manifest built for another abi is refused before launch', () {
      final process = macProcessAbi();
      expect(process, anyOf('arm64', 'x64'));
      expect(manifestArchMismatch({'abi': process}), isNull);
      final other = process == 'arm64' ? 'x64' : 'arm64';
      expect(manifestArchMismatch({'abi': other}), contains('架构不一致'));
      // Manifests from older builds did not name an abi: no refusal on that alone.
      expect(manifestArchMismatch(const {}), isNull);
      expect(manifestArchMismatch(const {'abi': ''}), isNull);
    });
  });

  group('MacArchitectureInfo.fromMap', () {
    test('classifies Apple Silicon native', () {
      final info = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'arm64',
        'processArch': 'arm64',
        'translation': 'native',
        'runtime': 'appleSiliconNative',
      });
      expect(info.hardware, MacHardwareArch.arm64);
      expect(info.process, MacProcessArch.arm64);
      expect(info.translation, MacTranslation.native);
      expect(info.runtime, MacRuntimeEnvironment.appleSiliconNative);
      expect(info.isAppleSilicon, isTrue);
      expect(info.isIntelMac, isFalse);
      expect(info.isRosetta, isFalse);
    });

    test('classifies Apple Silicon under Rosetta as arm64 hardware, x64 process', () {
      final info = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'arm64',
        'processArch': 'x64',
        'translation': 'rosetta',
        'runtime': 'appleSiliconRosetta',
      });
      expect(info.hardware, MacHardwareArch.arm64);
      expect(info.process, MacProcessArch.x64);
      expect(info.translation, MacTranslation.rosetta);
      expect(info.isRosetta, isTrue);
      // Rosetta is not an Intel Mac.
      expect(info.isIntelMac, isFalse);
      expect(info.isAppleSilicon, isTrue);
    });

    test('classifies a real Intel Mac', () {
      final info = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'x64',
        'processArch': 'x64',
        'translation': 'native',
        'runtime': 'intelNative',
      });
      expect(info.hardware, MacHardwareArch.x64);
      expect(info.isIntelMac, isTrue);
      expect(info.isAppleSilicon, isFalse);
    });

    test('keeps unknown when the native layer has no answer', () {
      expect(MacArchitectureInfo.fromMap(null), MacArchitectureInfo.unknown);
      expect(MacArchitectureInfo.fromMap(const {}), MacArchitectureInfo.unknown);
      final garbage = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'ppc',
        'processArch': 7,
        'translation': 'emulated',
        'runtime': 'intelNative',
      });
      expect(garbage.hardware, MacHardwareArch.unknown);
      expect(garbage.process, MacProcessArch.unknown);
      expect(garbage.translation, MacTranslation.unknown);
      expect(garbage.runtime, MacRuntimeEnvironment.unknown);
      expect(garbage.isIntelMac, isFalse);
    });

    test('drops contradictory classifications', () {
      final intelOnArm = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'arm64',
        'processArch': 'arm64',
        'translation': 'native',
        'runtime': 'intelNative',
      });
      expect(intelOnArm.runtime, MacRuntimeEnvironment.unknown);
      expect(intelOnArm.isIntelMac, isFalse);

      final rosettaOnIntel = MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'x64',
        'processArch': 'x64',
        'translation': 'rosetta',
        'runtime': 'appleSiliconRosetta',
      });
      expect(rosettaOnIntel.runtime, MacRuntimeEnvironment.unknown);
      expect(rosettaOnIntel.translation, MacTranslation.unknown);
      expect(rosettaOnIntel.isIntelMac, isFalse);
    });
  });

  test('detect reads the native channel and caches the result', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dsh/app');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'architecture');
      return const {
        'hardwareArch': 'arm64',
        'processArch': 'arm64',
        'translation': 'native',
        'runtime': 'appleSiliconNative',
      };
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );
    final info = await MacArchitecture.detect();
    expect(info.runtime, MacRuntimeEnvironment.appleSiliconNative);
    expect(MacArchitecture.cached, same(info));
  });

  test('detect falls back to the process arch when the channel is missing', () async {
    final info = await MacArchitecture.detect();
    expect(info.hardware, MacHardwareArch.unknown);
    expect(info.translation, MacTranslation.unknown);
    expect(info.isIntelMac, isFalse);
    expect(
      info.process,
      anyOf(MacProcessArch.arm64, MacProcessArch.x64),
      reason: 'flutter test runs on the host architecture',
    );
  });

  test('InsightsPlatformFacts reports native facts only when detected', () {
    MacArchitecture.debugSetCached(
      MacArchitectureInfo.fromMap(const {
        'hardwareArch': 'arm64',
        'processArch': 'x64',
        'translation': 'rosetta',
        'runtime': 'appleSiliconRosetta',
      }),
    );
    final facts = InsightsPlatformFacts.current();
    expect(facts.hardwareArch, 'arm64');
    expect(facts.processArch, 'x64');
    expect(facts.translation, 'rosetta');

    MacArchitecture.debugSetCached(null);
    final unknown = InsightsPlatformFacts.current();
    expect(unknown.hardwareArch, 'unknown');
    expect(unknown.processArch, isEmpty);
    expect(unknown.translation, isEmpty);
  });

  group('Insights queue active report', () {
    const installId = 'install_0000000000000001';
    final deleteToken = 'A' * 43;

    Map<String, Object?> batch(InsightsQueue queue, String day) => queue.batchFor(
      day,
      installId: installId,
      deleteToken: deleteToken,
      appVersion: '2.4.0',
      privacyVersion: '2026-12-17',
    );

    test('carries hardware_arch, process_arch and translation on the wire', () {
      final queue = InsightsQueue()
        ..recordActive(
          day: '2026-12-27',
          version: '2.4.0',
          macos: '27',
          arch: 'x64',
          hardwareArch: 'arm64',
          processArch: 'x64',
          translation: 'rosetta',
        );
      final active = batch(queue, '2026-12-27')['active'] as Map<String, Object?>;
      expect(active['arch'], 'x64');
      expect(active['hardware_arch'], 'arm64');
      expect(active['process_arch'], 'x64');
      expect(active['translation'], 'rosetta');
    });

    test('keeps the legacy wire shape when native facts are absent', () {
      final queue = InsightsQueue()
        ..recordActive(day: '2026-12-27', version: '2.1.1', macos: '27', arch: 'x64');
      final active = batch(queue, '2026-12-27')['active'] as Map<String, Object?>;
      expect(active.keys, unorderedEquals(['day', 'version', 'macos', 'arch']));
    });

    test('round-trips through the local queue and tolerates older queue files', () {
      final queue = InsightsQueue()
        ..recordActive(
          day: '2026-12-27',
          version: '2.4.0',
          macos: '27',
          arch: 'arm64',
          hardwareArch: 'arm64',
          processArch: 'arm64',
          translation: 'native',
        );
      final restored = InsightsQueue.decode(queue.encode());
      final active = batch(restored, '2026-12-27')['active'] as Map<String, Object?>;
      expect(active['hardware_arch'], 'arm64');
      expect(active['process_arch'], 'arm64');
      expect(active['translation'], 'native');

      // A queue written by 2.4.0 RC / 2.1.1 has only the three original fields.
      final legacy = InsightsQueue.decode(
        '{"days":{"2026-12-26":{"version":"2.1.1","active":true,"macos":"26","arch":"x64","dirty":true,"events":{}}}}',
      );
      final legacyActive = batch(legacy, '2026-12-26')['active'] as Map<String, Object?>;
      expect(legacyActive.keys, unorderedEquals(['day', 'version', 'macos', 'arch']));
      expect(legacyActive['arch'], 'x64');
    });

    test('drops invalid native fact values from a queue file', () {
      final restored = InsightsQueue.decode(
        '{"days":{"2026-12-27":{"version":"2.4.0","active":true,"macos":"27","arch":"arm64",'
        '"hardware_arch":"ppc","process_arch":"arm64","translation":"bogus","dirty":true,"events":{}}}}',
      );
      final active = batch(restored, '2026-12-27')['active'] as Map<String, Object?>;
      expect(active.containsKey('hardware_arch'), isFalse);
      expect(active['process_arch'], 'arm64');
      expect(active.containsKey('translation'), isFalse);
    });
  });

  testWidgets('unsupported Intel screen explains the limitation in Chinese and English', (tester) async {
    AppLanguageController.initial = AppLanguage.zh;
    await tester.pumpWidget(const MacUnsupportedHardwareApp());
    expect(find.text('此 Mac 不受支持'), findsOneWidget);
    expect(find.text('退出'), findsOneWidget);

    AppLanguageController.initial = AppLanguage.en;
    await tester.pumpWidget(const MacUnsupportedHardwareApp());
    await tester.pump();
    expect(find.text('This Mac is not supported'), findsOneWidget);
    expect(find.text('Quit'), findsOneWidget);
    AppLanguageController.initial = AppLanguage.zh;
  });
}
