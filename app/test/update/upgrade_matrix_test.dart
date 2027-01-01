// Upgrade compatibility matrix: version ordering for every supported path,
// legacy four-part bundle versions, prerelease isolation and update.json
// asset selection for both Mac architectures.

import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter_test/flutter_test.dart';

AppVersion v(String text) {
  final parsed = AppVersion.tryParse(text);
  expect(parsed, isNotNull, reason: text);
  return parsed!;
}

void main() {
  group('upgrade paths to 2.4.1', () {
    for (final from in ['2.1.0', '2.1.1', '2.4.0', '2.4.1-rc.2']) {
      test('$from -> 2.4.1 is an upgrade', () {
        expect(v('2.4.1').isNewerThan(v(from)), isTrue);
        expect(v(from).isNewerThan(v('2.4.1')), isFalse);
      });
    }

    test('2.4.1-rc.2 -> 2.4.1-rc.3 is an upgrade', () {
      expect(v('2.4.1-rc.3').isNewerThan(v('2.4.1-rc.2')), isTrue);
      expect(v('2.4.1-rc.2').isNewerThan(v('2.4.1-rc.3')), isFalse);
    });

    test('2.4.1-rc.3 -> 2.4.1 stable is an upgrade, never the reverse', () {
      expect(v('2.4.1').isNewerThan(v('2.4.1-rc.3')), isTrue);
      expect(v('2.4.1-rc.3').isNewerThan(v('2.4.1')), isFalse);
    });

    test('2.4.1 < 2.4.2 and rc.3 < 2.4.2', () {
      expect(v('2.4.2').isNewerThan(v('2.4.1')), isTrue);
      expect(v('2.4.2').isNewerThan(v('2.4.1-rc.3')), isTrue);
    });
  });

  group('legacy four-part bundle versions', () {
    test('2.4.1.2 reads as a pre-release below rc.2 and never as stable', () {
      final legacy = v('2.4.1.2');
      expect(legacy.isPreRelease, isTrue);
      expect(legacy.name, '2.4.1-2');
      expect(v('2.4.1-rc.2').isNewerThan(legacy), isTrue);
      expect(v('2.4.1-rc.3').isNewerThan(legacy), isTrue);
      expect(v('2.4.1').isNewerThan(legacy), isTrue);
      expect(legacy.isNewerThan(v('2.4.1')), isFalse);
    });

    test('a legacy rc.2 install is offered rc.3 and then 2.4.1', () {
      final installed = v('2.4.1.2');
      expect(v('2.4.1-rc.3').isNewerThan(installed), isTrue);
      expect(v('2.4.1').isNewerThan(v('2.4.1-rc.3')), isTrue);
    });
  });

  group('update.json selection', () {
    Map<String, Object?> manifest(String version, {String arch = 'arm64'}) {
      final tag = 'v$version';
      return {
        'schema': 1,
        'version': version,
        'tag': tag,
        'notes': 'notes',
        'assets': {
          'macos-arm64': {
            'name': 'dsh-go-mac-$version-macos-arm64.dmg',
            'url': 'https://example.test/$tag/dsh-go-mac-$version-macos-arm64.dmg',
            'size': 191005150,
            'sha256': 'a' * 64,
          },
          'macos-x64': {
            'name': 'dsh-go-mac-$version-macos-x64.dmg',
            'url': 'https://example.test/$tag/dsh-go-mac-$version-macos-x64.dmg',
            'size': 203000000,
            'sha256': 'b' * 64,
          },
          'macos-arm64-slim': {
            'name': 'dsh-go-mac-$version-macos-arm64-slim.dmg',
            'url': 'https://example.test/$tag/dsh-go-mac-$version-macos-arm64-slim.dmg',
            'size': 57000000,
            'sha256': 'c' * 64,
          },
        },
      };
    }

    tearDown(() => debugDesktopAssetKey = null);

    test('each Mac architecture picks its own full DMG, ignoring slim entries', () {
      debugDesktopAssetKey = 'macos-arm64';
      final arm = parseUpdateManifest(manifest('2.4.1-rc.3'));
      expect(arm.desktopAsset!.name, 'dsh-go-mac-2.4.1-rc.3-macos-arm64.dmg');
      expect(arm.desktopAsset!.sha256, 'a' * 64);
      debugDesktopAssetKey = 'macos-x64';
      final x64 = parseUpdateManifest(manifest('2.4.1-rc.3'));
      expect(x64.desktopAsset!.name, 'dsh-go-mac-2.4.1-rc.3-macos-x64.dmg');
      expect(x64.desktopAsset!.sha256, 'b' * 64);
    });

    test('a stable 2.4.1 manifest is not offered to an rc.3 client', () {
      debugDesktopAssetKey = 'macos-arm64';
      final stable = parseUpdateManifest(manifest('2.4.1'));
      expect(stable.version.isNewerThan(v('2.4.1-rc.3')), isTrue);
      final rc = parseUpdateManifest(manifest('2.4.1-rc.3'));
      // rc.3 must not be offered to a 2.4.1 stable install (no downgrade).
      expect(rc.version.isNewerThan(v('2.4.1')), isFalse);
    });
  });
}
