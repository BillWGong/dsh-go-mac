// 2027 New Year moment: the date window, once-per-day persistence, login-item
// launches, skipping, reduced motion, and clean disposal.

import 'package:dsh_app/macos/launch_context.dart';
import 'package:dsh_app/newyear/new_year_2027.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the window is exactly 1 January 2027 in local time', () {
    expect(isNewYear2027(DateTime(2026, 12, 31, 23, 59, 59)), isFalse);
    expect(isNewYear2027(DateTime(2027, 1, 1, 0, 0, 0)), isTrue);
    expect(isNewYear2027(DateTime(2027, 1, 1, 12, 30)), isTrue);
    expect(isNewYear2027(DateTime(2027, 1, 1, 23, 59, 59)), isTrue);
    expect(isNewYear2027(DateTime(2027, 1, 2, 0, 0, 0)), isFalse);
  });

  Future<void> pumpHost(WidgetTester tester, DateTime now, {bool openedAtLogin = false}) async {
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          newYearClockProvider.overrideWithValue(() => now),
          openedAtLoginProvider.overrideWith(() => _OpenedAtLogin(openedAtLogin)),
        ],
        child: MaterialApp(
          home: NewYear2027Host(
            key: UniqueKey(),
            minimumDelay: Duration.zero,
            child: const Scaffold(body: Text('home')),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 20));
  }

  testWidgets('does not show outside 2027-01-01', (tester) async {
    await pumpHost(tester, DateTime(2026, 12, 31, 23, 59));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
    expect(find.text('新年快乐，创造不止。'), findsNothing);
    await pumpHost(tester, DateTime(2027, 1, 2, 0, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(newYear2027ShownKey), isNull);
  });

  testWidgets('shows once at 00:00, plays ~2.9s and never replays the same day', (tester) async {
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 0, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    expect(find.text('2027'), findsNothing, reason: 'the year is drawn digit by digit');
    expect(find.text('6'), findsOneWidget, reason: 'starts on 2026');
    expect(find.text('7'), findsNothing);
    expect(find.text('新年快乐，创造不止。'), findsOneWidget);
    expect(find.text('感谢你与 DSH Go Mac 一起走进新的一年。'), findsOneWidget);

    // Mid-animation: the last digit has rolled to 7.
    await tester.pump(const Duration(milliseconds: 1800));
    expect(find.text('7'), findsOneWidget);
    expect(find.text('6'), findsNothing);
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);

    // The moment ends on its own shortly after 2.9 s and leaves nothing behind.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(newYear2027ShownKey), isTrue);

    // Same day, second launch: nothing.
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 5));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
  });

  testWidgets('shows during the day and late on 1 January', (tester) async {
    await pumpHost(tester, DateTime(2027, 1, 1, 9, 30));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);

    SharedPreferences.setMockInitialValues({});
    await pumpHost(tester, DateTime(2027, 1, 1, 23, 59, 30));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
  });

  testWidgets('login-item launches stay quiet and do not consume the day', (tester) async {
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 0, 0), openedAtLogin: true);
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(newYear2027ShownKey), isNull);

    // Opening the app normally later that day still shows it.
    await pumpHost(tester, DateTime(2027, 1, 1, 8, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a click anywhere skips the moment immediately', (tester) async {
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 0, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('newyear-2027-moment')));
    await tester.pump();
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
    expect(find.text('home'), findsOneWidget);
    // No timers or tickers remain.
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Esc skips the moment', (tester) async {
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 0, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
  });

  testWidgets('reduced motion shows a static card without the rolling digits', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpHost(tester, DateTime(2027, 1, 1, 0, 0, 0));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsOneWidget);
    expect(find.text('6'), findsNothing);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('新年快乐，创造不止。'), findsOneWidget);
    await tester.pump(NewYear2027Moment.staticDuration + const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('newyear-2027-moment')), findsNothing);
  });
}

class _OpenedAtLogin extends OpenedAtLogin {
  _OpenedAtLogin(this._initial);

  final bool _initial;

  @override
  bool build() => _initial;
}
