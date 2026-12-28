// Hive on a desktop window: three columns when there is room, two columns with a
// collapsible inspector at the macOS minimum width (860), and the phone layout
// only in phone-sized windows.

import 'package:dsh_app/state/agent_backend_state.dart' show agentNewChatCwdProvider;
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/hive/hive_page.dart';
import 'package:dsh_app/ui/hive/hive_rooms.dart';
import 'package:dsh_app/ui/hive/room_board.dart';
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:dsh_app/ui/shell/page_frame.dart' show AppPage;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

class _Settings extends SettingsController {
  @override
  AppSettings build() => AppSettings(loaded: true, hiveAcross: true);
}

void main() {
  setUpAll(loadTestFonts);

  Future<void> open(WidgetTester tester, Widget home, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hiveSourcesProvider.overrideWithValue(hiveSample()),
          settingsProvider.overrideWith(_Settings.new),
          hiveClockProvider.overrideWithValue(() => hiveNow),
          agentNewChatCwdProvider.overrideWithValue('/work/dsh-app'),
        ],
        child: MaterialApp(
          theme: testTheme(Brightness.light),
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: home,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('1180×820: three columns with rooms, map and the inspector', (tester) async {
    await open(tester, const HivePage(), const Size(1180, 820));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('hive-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-room-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-new-room')), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-inspector')), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-inspector-toggle')), findsNothing);
    expect(find.byType(HiveRoomCard), findsWidgets);
    expect(find.byType(AppPage), findsNothing);
  });

  testWidgets('900×700: two columns, inspector opens over the map on demand', (tester) async {
    await open(tester, const HivePage(), const Size(900, 700));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('hive-inspector')), findsNothing);
    final toggle = find.byKey(const ValueKey('hive-inspector-toggle'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('hive-inspector-overlay')), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-inspector')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hive-inspector-close')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('hive-inspector-overlay')), findsNothing);
  });

  testWidgets('860×620 (macOS minimum): desktop layout, not the phone one', (tester) async {
    await open(tester, const HivePage(), const Size(860, 620));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('hive-back')), findsOneWidget);
    expect(find.byType(AppPage), findsNothing);
    expect(find.byKey(const ValueKey('hive-room-search')), findsOneWidget);
  });

  testWidgets('470×800 (phone window): phone layout stays', (tester) async {
    await open(tester, const HivePage(), const Size(470, 800));
    expect(tester.takeException(), isNull);
    expect(find.byType(AppPage), findsOneWidget);
    expect(find.byKey(const ValueKey('hive-back')), findsNothing);
  });

  testWidgets('room search filters the desktop room list', (tester) async {
    await open(tester, const HivePage(), const Size(1180, 820));
    final before = tester.widgetList(find.byType(HiveRoomCard)).length;
    expect(before, greaterThan(1));
    await tester.enterText(find.byKey(const ValueKey('hive-room-search')), '登录');
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.widgetList(find.byType(HiveRoomCard)).length, 1);
    expect(find.descendant(of: find.byType(HiveRoomCard), matching: find.text('登录重构')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('hive-room-search')), '');
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.widgetList(find.byType(HiveRoomCard)).length, before);
  });

  testWidgets('room page at 900×700 shows talk and task board side by side', (tester) async {
    await open(tester, const RoomPage(room: 'r1'), const Size(900, 700));
    expect(tester.takeException(), isNull);
    expect(find.byType(RoomBoard), findsOneWidget);
  });
}
