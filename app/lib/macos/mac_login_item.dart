// macOS 登录项（SMAppService.mainApp，macOS 13+）：登录电脑后自动启动 DSH Go。
// 原生实现在 macos/Runner/MacDesktopChannel.swift，走 `dsh/desktop` 通道；
// 其他平台或原生缺席时一律返回 false，不抛异常。

import 'dart:io' show Platform;

import 'package:flutter/services.dart';

class MacLoginItem {
  MacLoginItem._();

  static const _channel = MethodChannel('dsh/desktop');

  /// 本次启动是否由登录项拉起。
  static Future<bool> openedAtLogin() async {
    if (!Platform.isMacOS) return false;
    try {
      return await _channel.invokeMethod<bool>('openedAtLogin') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 当前是否已登记为登录项。
  static Future<bool> isEnabled() async {
    if (!Platform.isMacOS) return false;
    try {
      return await _channel.invokeMethod<bool>('getAutoStart') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 打开/关闭登录项。macOS 13 以下、或在系统设置里被拒绝时返回 false。
  static Future<bool> setEnabled(bool enabled) async {
    if (!Platform.isMacOS) return false;
    try {
      return await _channel.invokeMethod<bool>('setAutoStart', {'enabled': enabled}) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
