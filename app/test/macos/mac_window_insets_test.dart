// macOS window chrome: native traffic-light metrics become MediaQuery padding,
// with no double padding in phone mode or full screen.

import 'package:dsh_app/desktop/ui/mac_window_insets.dart';
import 'package:dsh_app/macos/window_chrome.dart';
import 'package:dsh_app/macos/window_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    debugForceMacChrome = true;
    MacWindow.mode.value = MacWindowMode.adaptive;
    MacWindow.chrome.value = const MacWindowChromeMetrics(topInset: 30, leftInset: 84);
  });

  tearDown(() async {
    debugForceMacChrome = false;
    await MacWindow.reset();
  });

  test('chrome metrics parse native maps and clamp bad values', () {
    final parsed = MacWindowChromeMetrics.fromMap(const <Object?, Object?>{
      'type': 'chrome',
      'topInset': 28.5,
      'leftInset': 82,
      'fullScreen': false,
      'phone': false,
    });
    expect(parsed, isNotNull);
    expect(parsed!.topInset, 28.5);
    expect(parsed.leftInset, 82);

    final bad = MacWindowChromeMetrics.fromMap(const <Object?, Object?>{'topInset': -5, 'leftInset': double.nan});
    expect(bad!.topInset, 0);
    expect(bad.leftInset, 0);
    expect(MacWindowChromeMetrics.fromMap('nope'), isNull);
  });

  testWidgets('adaptive layout carries the native chrome inset into MediaQuery padding', (tester) async {
    late EdgeInsets padding;
    late EdgeInsets viewPadding;
    await tester.pumpWidget(
      MaterialApp(
        home: MacWindowInsets(
          child: Builder(
            builder: (context) {
              padding = MediaQuery.paddingOf(context);
              viewPadding = MediaQuery.viewPaddingOf(context);
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    expect(padding.top, 30);
    expect(viewPadding.top, 30);
  });

  testWidgets('phone layout adds no extra padding (system title bar already reserves space)', (tester) async {
    MacWindow.mode.value = MacWindowMode.phone;
    late EdgeInsets padding;
    await tester.pumpWidget(
      MaterialApp(
        home: MacWindowInsets(
          child: Builder(
            builder: (context) {
              padding = MediaQuery.paddingOf(context);
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    expect(padding.top, 0);
  });

  testWidgets('full screen adds no padding', (tester) async {
    MacWindow.chrome.value = const MacWindowChromeMetrics(topInset: 30, fullScreen: true);
    late EdgeInsets padding;
    await tester.pumpWidget(
      MaterialApp(
        home: MacWindowInsets(
          child: Builder(
            builder: (context) {
              padding = MediaQuery.paddingOf(context);
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    expect(padding.top, 0);
  });

  testWidgets('dshPagePadding does not double-count the chrome inset', (tester) async {
    late EdgeInsets pagePadding;
    await tester.pumpWidget(
      MaterialApp(
        home: MacWindowInsets(
          child: Builder(
            builder: (context) {
              pagePadding = dshPagePadding(context);
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    expect(pagePadding.top, 30);
    expect(MacWindowChrome.topInset, 30);
  });
}
