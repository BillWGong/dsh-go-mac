// v2.4.0 ships with Skydive disabled through a build-time feature flag: no
// settings entry, no host dialog, no menu-bar action, no platform call. These
// tests lock in that the release default stays off and cannot be opened by
// ordinary in-app entry points.

import 'package:dsh_app/macos/skydive_feature.dart';
import 'package:dsh_app/macos/skydive_mac_page.dart';
import 'package:dsh_app/macos/window_chrome.dart' show debugForceMacChrome;
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/account_state.dart';
import 'package:dsh_app/state/balance_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../account/support.dart' show FixedAccount, sampleBalance, sampleProfile;
import '../phone/support.dart' show FixedActiveHost, FixedHosts;
import '../shell/golden_harness.dart';

class _FixedVersion extends AppUpdateController {
  @override
  AppUpdateState build() => super.build().copyWith(current: const AppVersion(2, 4, 0, build: 5));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugSkydiveEnabled = false;
    debugForceMacChrome = false;
  });

  tearDown(() {
    debugSkydiveEnabled = false;
    debugForceMacChrome = false;
  });

  test('the release build flag keeps Skydive off by default', () {
    expect(skydiveEnabled, isFalse);
  });

  testWidgets('with Skydive off the host ignores open requests', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: MaterialApp(home: MacSkydiveHost(child: _Opener()))));
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(MacSkydivePage), findsNothing);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('settings shows no Skydive tile when the build flag is off', (tester) async {
    await _pumpSettings(tester);
    expect(find.byKey(const ValueKey('settings-skydive')), findsNothing);
    expect(find.text('Skydive for Mac'), findsNothing);
  });

  testWidgets('the retained Skydive tile only appears when the flag is on', (tester) async {
    debugSkydiveEnabled = true;
    await _pumpSettings(tester);
    expect(find.byKey(const ValueKey('settings-skydive')), findsOneWidget);
  });
}

class _Opener extends ConsumerWidget {
  const _Opener();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => ref.read(macSkydiveRequestProvider.notifier).open(),
        child: const Text('open'),
      ),
    ),
  );
}

Future<void> _pumpSettings(WidgetTester tester) async {
  debugForceMacChrome = true;
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(390 * 2, 2420 * 2);
  tester.view.padding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
  tester.view.viewPadding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    goldenApp(
      home: ProviderScope(
        overrides: [accountWalletBalanceProvider.overrideWithValue(sampleBalance)],
        child: const SettingsScreen(),
      ),
      brightness: Brightness.light,
      overrides: [
        appUpdateProvider.overrideWith(_FixedVersion.new),
        activeHostProvider.overrideWith(() => FixedActiveHost(HostRef.local)),
        hostsProvider.overrideWith(FixedHosts.new),
        localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus))),
        settingsProvider.overrideWith(() => FakeSettings(AppSettings(loaded: true))),
        batteryExemptProvider.overrideWith((ref) async => false),
        accountProvider.overrideWith(
          () => FixedAccount(const AccountState(phase: AccountPhase.signedIn, connected: true, profile: sampleProfile)),
        ),
      ],
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}
