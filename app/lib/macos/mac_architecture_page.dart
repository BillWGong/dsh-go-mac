import 'dart:io' show exit;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/app_info.dart';
import '../state/locale_state.dart';
import 'mac_architecture.dart';

bool _prefersChinese() => switch (AppLanguageController.initial) {
  AppLanguage.zh => true,
  AppLanguage.en => false,
  AppLanguage.system => PlatformDispatcher.instance.locale.languageCode == 'zh',
};

/// 真正的 Intel Mac 上启动时显示的原生提示页：当前版本只正式支持 Apple Silicon，
/// 内置引擎是 ARM64 运行时，因此不进入主界面，也不会下载或安装任何运行时。
class MacUnsupportedHardwareApp extends StatelessWidget {
  const MacUnsupportedHardwareApp({super.key});

  @override
  Widget build(BuildContext context) {
    final zh = _prefersChinese();
    final colorScheme = ColorScheme.fromSeed(seedColor: const Color(0xFF4D6BFE));
    return MaterialApp(
      title: AppInfo.name,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: colorScheme),
      darkTheme: ThemeData(colorScheme: colorScheme.copyWith(brightness: Brightness.dark)),
      themeMode: ThemeMode.system,
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    zh ? '此 Mac 不受支持' : 'This Mac is not supported',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    zh
                        ? '这个 DSH Go Mac 安装包内置的运行环境不适用于这台 Mac 的处理器架构'
                            '（例如仅带 Apple Silicon 运行时的安装包在 Intel Mac 上运行）。'
                            '应用不会启动不兼容的引擎，也不会下载任何运行时组件。'
                            '请到发布页下载与这台 Mac 架构对应的安装包。'
                        : 'The engine bundled with this DSH Go Mac build does not match this Mac’s processor '
                            'architecture (for example an Apple Silicon-only build on an Intel Mac). '
                            'The app will not start an incompatible engine or download any runtime components. '
                            'Download the installer that matches this Mac from the releases page.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => launchUrl(Uri.parse(AppInfo.releasesUrl), mode: LaunchMode.externalApplication),
                        child: Text(zh ? '打开发布页' : 'Open releases'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () => exit(0),
                        child: Text(zh ? '退出' : 'Quit'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Apple Silicon 上通过 Rosetta 转译启动时的提示：功能可用，但不是原生运行。
/// 每个应用版本提示一次，可直接继续使用，不阻断主界面。
class MacRosettaNoticeHost extends StatefulWidget {
  const MacRosettaNoticeHost({super.key, required this.child});

  final Widget child;

  @override
  State<MacRosettaNoticeHost> createState() => _MacRosettaNoticeHostState();
}

class _MacRosettaNoticeHostState extends State<MacRosettaNoticeHost> {
  static const _seenKey = 'mac_rosetta_notice_version';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShow());
  }

  Future<void> _maybeShow() async {
    if (!mounted || MacArchitecture.cached?.isRosetta != true) return;
    final version = AppInfo.version;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_seenKey) == version) return;
      await prefs.setString(_seenKey, version);
    } catch (_) {
      // 读不到偏好也照常提示，只影响是否重复出现。
    }
    if (!mounted) return;
    final zh = Localizations.maybeLocaleOf(context)?.languageCode != 'en';
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(zh ? '正在通过 Rosetta 转译运行' : 'Running under Rosetta translation'),
        content: Text(
          zh
              ? '检测到当前进程运行在 Apple Silicon 的 Rosetta 转译环境。功能可用，但性能与功耗不如原生运行。\n\n'
                  '请退出后正常重新打开 DSH Go Mac；如果曾在访达「显示简介」里勾选「使用 Rosetta 打开」，请取消勾选。'
              : 'This process is running through Rosetta on Apple Silicon. It works, but native execution is faster '
                  'and uses less power.\n\nQuit and reopen DSH Go Mac normally; if "Open using Rosetta" is checked in '
                  'Finder\'s Get Info window, uncheck it.',
        ),
        actions: [
          TextButton(onPressed: () => exit(0), child: Text(zh ? '退出应用' : 'Quit')),
          FilledButton(
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
            child: Text(zh ? '继续使用' : 'Continue'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
