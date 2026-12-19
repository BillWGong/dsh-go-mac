// macOS desktop UI behaviour introduced in 2.0.1: the redesigned
// download-source notice, title-bar safe area, centered sheets, and the
// Mac-only settings / attribution cleanup.
//
// Mac desktop adaptations are off under `flutter test` by default (phone
// goldens stay as they were); these tests opt in with [debugForceMacChrome].

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/macos/quick_task.dart';
import 'package:dsh_app/macos/window_chrome.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/common/app_sheet.dart';
import 'package:dsh_app/ui/onboarding/official_channels_page.dart';
import 'package:dsh_app/ui/settings/about_page.dart';
import 'package:dsh_app/ui/settings/index/spot_anchor.dart';
import 'package:dsh_app/ui/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';

void useMacSurface(WidgetTester tester, {double width = 1180, double height = 820}) {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = Size(width * 2, height * 2);
  tester.view.padding = const FakeViewPadding();
  tester.view.viewPadding = const FakeViewPadding();
  addTearDown(tester.view.reset);
}

List<Override> get _running => [
  localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus))),
  settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
];

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugForceMacChrome = true;
  });
  tearDown(() => debugForceMacChrome = false);

  testWidgets('Mac download-source notice: ownership, trusted channel and upstream credit', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester);
    var continued = 0;
    await tester.pumpWidget(goldenApp(home: OfficialChannelsPage(onContinue: () => continued++), brightness: Brightness.light));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    final l10n = appL10n;
    expect(find.text(l10n.shellMacSourceTitle), findsOneWidget);
    expect(find.text(l10n.shellMacSourceMessage), findsOneWidget);
    expect(find.text(l10n.shellMacSourceReleases), findsOneWidget);
    expect(find.text('github.com/BillWGong/dsh-go-mac/releases'), findsOneWidget);
    expect(find.text(l10n.shellMacSourceMacProject), findsOneWidget);
    expect(find.text(l10n.shellMacSourceUpstream), findsOneWidget);
    // The old scary/upstream-only lines are gone from the Mac port page.
    expect(find.text(l10n.shellOfficialChannelsTitle), findsNothing);
    expect(find.text('go.chimneys.ai'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('official-channels-continue')));
    await tester.pump();
    expect(continued, 1);
  });

  testWidgets('Mac download-source notice fits the minimum window without scrolling', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester, width: 860, height: 620);
    await tester.pumpWidget(goldenApp(home: OfficialChannelsPage(onContinue: () {}), brightness: Brightness.light));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    final button = find.byKey(const ValueKey('official-channels-continue'));
    expect(button, findsOneWidget);
    expect(tester.getBottomRight(button).dy, lessThanOrEqualTo(620));
    // Content starts below the title-bar band (28) and the fixed top row (56).
    final firstSection = find.byKey(const ValueKey('official-channel-section-download'));
    expect(tester.getTopLeft(firstSection).dy, greaterThan(MacWindowChrome.titleBarHeight + 56));
  });

  testWidgets('Mac sheets open as a centered dialog, not a bottom sheet', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open-sheet'),
                onPressed: () => showAppSheet<void>(
                  context,
                  builder: (_) => const SizedBox(height: 160, child: Center(child: Text('sheet-body'))),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-sheet')));
    await tester.pumpAndSettle();

    expect(find.text('sheet-body'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    final center = tester.getCenter(find.text('sheet-body'));
    expect(center.dx, closeTo(1180 / 2, 1));
    expect(center.dy, closeTo(820 / 2, 1));

    // Tapping the barrier dismisses a drag-style (content-sized) sheet.
    await tester.tapAt(const Offset(16, 16));
    await tester.pumpAndSettle();
    expect(find.text('sheet-body'), findsNothing);
  });

  testWidgets('Mac settings hub hides Android-only background and system-access rows', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester, width: 1180, height: 2400);
    await tester.pumpWidget(goldenApp(home: const SettingsScreen(), brightness: Brightness.light, overrides: _running));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    bool hasSpot(String id) => find
        .byWidgetPredicate((w) => w is SpotAnchor && w.spot.id == id, skipOffstage: false)
        .evaluate()
        .isNotEmpty;
    expect(hasSpot('page:background'), isFalse);
    expect(hasSpot('page:systemAccess'), isFalse);
    expect(hasSpot('page:privacy'), isTrue);
  });

  testWidgets('Mac About separates the port project, maintainer and upstream author', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester, width: 1180, height: 2400);
    await tester.pumpWidget(goldenApp(home: const AboutPage(), brightness: Brightness.light, overrides: _running));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final l10n = appL10n;
    expect(find.text(l10n.hubMacProjectSection), findsOneWidget);
    expect(find.text(l10n.hubMacMaintainerSection), findsOneWidget);
    expect(find.text(l10n.hubMacRepo), findsOneWidget);
    expect(find.text(l10n.hubMacReleases), findsOneWidget);
    expect(find.text('@BillWGong'), findsOneWidget);
    expect(find.text('@ccch1mneyyy'), findsOneWidget);
    expect(find.text('ccch1mneyyy'), findsOneWidget);
  });

  testWidgets('Mac Quick Task launcher opens from the menu-bar request and closes on Esc', (tester) async {
    await tester.runAsync(loadGoldenFonts);
    useMacSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const MacQuickTaskHost(child: Scaffold(body: Center(child: Text('home-body')))),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.text('home-body')));
    container.read(quickTaskRequestProvider.notifier).open();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('quick-task-input')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick-task-send')), findsOneWidget);
    expect(find.text(appL10n.shellQuickTaskTargetNew), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-task-input')), findsNothing);
    expect(find.text('home-body'), findsOneWidget);
  });
}
