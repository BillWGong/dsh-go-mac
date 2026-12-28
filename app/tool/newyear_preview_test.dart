// Preview renderer for the 2027 New Year moment (not part of the normal test
// suite: lives under tool/ and writes PNG frames for the release preview GIF).
//
//   flutter test tool/newyear_preview_test.dart
//
// Output: /tmp/newyear_frames/frame_XX.png (dark) + still_light.png + still_en.png

import 'dart:io';
import 'dart:ui' as ui;

import 'package:dsh_app/newyear/new_year_2027.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/test_fonts.dart';

const _outDir = '/tmp/newyear_frames';
const _boundaryKey = ValueKey('newyear-preview-boundary');

Widget _frame({required Brightness brightness}) => RepaintBoundary(
  key: _boundaryKey,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: withTestFonts(buildLightTheme()),
    darkTheme: withTestFonts(buildDarkTheme()),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: NewYear2027Moment(key: UniqueKey(), onDone: _noop, reducedMotion: false),
  ),
);

void _noop() {}

Future<void> _save(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_boundaryKey));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('$_outDir/$name').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('render 2027 New Year preview frames', (tester) async {
    await tester.runAsync(loadTestFonts);
    Directory(_outDir).createSync(recursive: true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_frame(brightness: Brightness.dark));
    await tester.pump();
    // 46 frames across the 2.9 s moment (≈ 63 ms apart).
    for (var i = 0; i < 46; i++) {
      await tester.pump(const Duration(milliseconds: 63));
      await _save(tester, 'frame_${i.toString().padLeft(2, '0')}.png');
    }
    await tester.pump(const Duration(seconds: 2));

    await tester.pumpWidget(_frame(brightness: Brightness.light));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2400));
    await _save(tester, 'still_light.png');
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });
}
