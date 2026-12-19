// macOS 窗口与顶栏的合并：隐藏原生标题栏文字，让 Flutter 内容铺到顶部，
// 交通灯浮在内容上；Dart 侧按这里给的常量给顶栏留安全区并支持拖拽。

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'window_mode.dart';

class MacWindowChrome {
  static const _channel = MethodChannel('dsh/window');

  /// 交通灯占用的左侧宽度（含边距），顶栏控件从这里开始。
  static const trafficLightsInset = 78.0;

  /// 全尺寸内容下，交通灯那条的高度；二级页面用它把内容压下来。
  static const titleBarHeight = 28.0;

  /// 顶栏空白处按下时拖动窗口。原生用 performDrag(with:) 接管。
  static Future<void> drag() async {
    try {
      await _channel.invokeMethod<void>('drag');
    } catch (_) {}
  }

  /// 双击顶栏空白处缩放窗口（macOS 的「连按标题栏以缩放」）。
  static Future<void> zoom() async {
    try {
      await _channel.invokeMethod<void>('zoom');
    } catch (_) {}
  }
}

/// 是否启用 macOS 桌面版专属的界面适配（标题栏安全区、居中弹层、桌面文案等）。
///
/// `flutter test` 下默认关闭，既有的手机形状 golden 与测试断言保持原样；
/// macOS 桌面 UI 测试用 [debugForceMacChrome] 打开。
bool get macDesktopUi =>
    !kIsWeb && Platform.isMacOS && (Platform.environment['FLUTTER_TEST'] != 'true' || debugForceMacChrome);

@visibleForTesting
bool debugForceMacChrome = false;


/// 统一的页面顶部安全区：macOS 全尺寸内容下，页面自己画顶栏时用这个替代
/// `MediaQuery.paddingOf(context)`，其 top 会额外包含标题栏高度（28），
/// 返回按钮、页面标题就不会压到红黄绿窗口按钮。测试与手机竖屏版式下不变。
EdgeInsets dshPagePadding(BuildContext context) {
  final padding = MediaQuery.paddingOf(context);
  if (!macDesktopUi || MacWindow.mode.value == MacWindowMode.phone) return padding;
  return padding.copyWith(top: padding.top + MacWindowChrome.titleBarHeight);
}
