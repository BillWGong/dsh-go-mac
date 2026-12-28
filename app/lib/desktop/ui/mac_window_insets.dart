import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../macos/window_chrome.dart';
import '../../macos/window_mode.dart';

/// macOS keeps its three window buttons over whatever page is in front
/// (full-size content view with a transparent title bar). This layer carries
/// the native chrome geometry — measured from the real traffic-light frames in
/// `MacHost.chromeMetrics()` — into `MediaQuery.padding.top` / `viewPadding.top`,
/// so every page (drawer, headers, dialogs, lists) clears the buttons without
/// page-specific magic numbers or double padding.
///
/// Phone layout: the system title bar reserves its own space, native reports 0.
/// Full screen: buttons are hidden, native reports 0.
/// Widget tests and other platforms: no-op unless `macDesktopUi` is forced.
class MacWindowInsets extends StatelessWidget {
  const MacWindowInsets({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!macDesktopUi) return child;
    return ValueListenableBuilder<MacWindowChromeMetrics>(
      valueListenable: MacWindow.chrome,
      child: child,
      builder: (context, chrome, child) => ValueListenableBuilder<MacWindowMode>(
        valueListenable: MacWindow.mode,
        child: child,
        builder: (context, mode, child) {
          final media = MediaQuery.of(context);
          final top = mode == MacWindowMode.phone || chrome.fullScreen ? 0.0 : chrome.topInset;
          if (top <= 0) return child!;
          return MediaQuery(
            data: media.copyWith(
              padding: media.padding.copyWith(top: math.max(media.padding.top, top)),
              viewPadding: media.viewPadding.copyWith(top: math.max(media.viewPadding.top, top)),
            ),
            child: child!,
          );
        },
      ),
    );
  }
}
