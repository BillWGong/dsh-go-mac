// Whether this run is the desktop app (docs/design/desktop.md): one Flutter app, the
// screens change on a computer.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Tests run on a computer too: they say which layout they mean.
@visibleForTesting
bool? debugDesktop;

/// The window's own title bar (desktop/ui/desktop_title_bar.dart): what a dialog leaves free.
const desktopTitleBar = 40.0;

/// Ctrl on Windows and Linux, ⌘ on a Mac.
bool get desktopUsesMeta => defaultTargetPlatform == TargetPlatform.macOS;

/// [key] with the system's command modifier, as a sentence writes it: 「Ctrl+K」, 「⌘K」.
String commandKeysInText(String key) => desktopUsesMeta ? '⌘$key' : 'Ctrl+$key';

/// macOS has its own native desktop layer (lib/macos), so the shared desktop
/// shell built around the Agent Host stays Windows/Linux only.
bool get isDesktop => debugDesktop ?? (Platform.isWindows || Platform.isLinux);

/// `flutter test` 下默认关闭（与 `macDesktopUi` 同口径），既有的手机形状测试保持原样；
/// macOS 桌面能力测试用 [debugMacDesktopRunner] 打开。
@visibleForTesting
bool debugMacDesktopRunner = false;

/// 由原生 runner 提供桌面能力（剪贴板附件、拖放文件、登录项）的运行环境：
/// Windows/Linux 桌面壳，以及 macOS 原生壳（`dsh/desktop` 通道）。
bool get usesDesktopRunner =>
    isDesktop || (!kIsWeb && Platform.isMacOS && (Platform.environment['FLUTTER_TEST'] != 'true' || debugMacDesktopRunner));
