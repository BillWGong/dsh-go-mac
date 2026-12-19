// macOS desktop update contract (U1): only DMG installers are offered, APK-only
// manifests are ignored, mixed manifests choose the DMG, and the DMG is
// re-hashed right before it is handed to Finder.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

const _dmgName = 'dsh-go-mac-2.1.1-macos-arm64.dmg';
final _dmgBytes = utf8.encode('pretend this is a signed disk image for 2.1.1');
final _dmgSha = sha256.convert(_dmgBytes).toString();

Map<String, Object?> _githubRelease({required bool withDmg}) => {
  'tag_name': 'v2.1.1',
  'name': 'DSH Go Mac 2.1.1',
  'body': 'notes',
  'html_url': 'https://github.com/BillWGong/dsh-go-mac/releases/tag/v2.1.1',
  'published_at': '2026-12-16T00:00:00Z',
  'assets': [
    {
      'name': 'dsh-go-2.1.1-arm64.apk',
      'browser_download_url': 'https://github.com/BillWGong/dsh-go-mac/releases/download/v2.1.1/dsh-go-2.1.1-arm64.apk',
      'size': 10,
      'digest': 'sha256:${'a' * 64}',
    },
    if (withDmg)
      {
        'name': _dmgName,
        'browser_download_url': 'https://github.com/BillWGong/dsh-go-mac/releases/download/v2.1.1/$_dmgName',
        'size': _dmgBytes.length,
        'digest': 'sha256:$_dmgSha',
      },
  ],
};

void main() {
  late Directory dir;
  late FakeHttp http;
  late FakeInstaller installer;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dsh_update_desktop');
    http = FakeHttp();
    installer = FakeInstaller(
      app: const InstalledApp(versionName: '2.0.0', versionCode: 1, abi: 'arm64', freeBytes: 8 << 30),
    );
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        updateHttpProvider.overrideWithValue(http),
        updateInstallerProvider.overrideWithValue(installer),
        updateSourcesProvider.overrideWithValue(const UpdateSources(mirrors: [UpdateMirror.github])),
        updateClockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 17, 9)),
        updateFlavorNameProvider.overrideWithValue('arm64'),
        updateDesktopDiskImageOnlyProvider.overrideWithValue(true),
        updateDirectoryProvider.overrideWithValue(() async => dir),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('an APK-only release is not offered on the macOS desktop track', () async {
    http.routes[githubLatestApi.toString()] = (_, _) => textResponse(jsonEncode(_githubRelease(withDmg: false)));
    final c = container();
    final controller = c.read(appUpdateProvider.notifier);
    await controller.ready;
    final phase = await controller.check();
    expect(phase, UpdateCheckPhase.upToDate);
    expect(c.read(appUpdateProvider).latest, isNull);
  });

  test('a mixed release selects the DMG (never the APK) and requires a matching digest before opening', () async {
    http.routes[githubLatestApi.toString()] = (_, _) => textResponse(jsonEncode(_githubRelease(withDmg: true)));
    http.routes['https://github.com/BillWGong/dsh-go-mac/releases/download/v2.1.1/$_dmgName'] = fileRoute(_dmgBytes);
    final c = container();
    final controller = c.read(appUpdateProvider.notifier);
    await controller.ready;
    final phase = await controller.check();
    expect(phase, UpdateCheckPhase.available);
    final state = c.read(appUpdateProvider);
    expect(state.latest?.diskImage?.name, _dmgName);
    expect(state.flavor, isNull, reason: 'macOS desktop builds have no APK flavor');
    expect(state.asset?.isDiskImage, isTrue);

    await controller.startDownload();
    expect(c.read(appUpdateProvider).task, UpdateTaskPhase.ready);
    expect(await controller.installWithSystem(), isTrue);
    expect(installer.calls, contains('openWithSystemInstaller'));
  });

  test('a DMG modified after download is refused before opening', () async {
    http.routes[githubLatestApi.toString()] = (_, _) => textResponse(jsonEncode(_githubRelease(withDmg: true)));
    http.routes['https://github.com/BillWGong/dsh-go-mac/releases/download/v2.1.1/$_dmgName'] = fileRoute(_dmgBytes);
    final c = container();
    final controller = c.read(appUpdateProvider.notifier);
    await controller.ready;
    expect(await controller.check(), UpdateCheckPhase.available);
    await controller.startDownload();
    expect(c.read(appUpdateProvider).task, UpdateTaskPhase.ready);

    final file = File('${dir.path}/$_dmgName');
    expect(file.existsSync(), isTrue);
    file.writeAsBytesSync([..._dmgBytes, 0x21]); // same offer, different bytes
    expect(await controller.installWithSystem(), isFalse);
    expect(c.read(appUpdateProvider).problem, UpdateProblem.checksum);
    expect(installer.calls, isNot(contains('openWithSystemInstaller')));
  });
}
