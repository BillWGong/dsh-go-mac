import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'desktop/local_computer.dart' show LocalComputerController, localHostProvider, thisComputerOverrides;
import 'desktop/platform.dart';
import 'desktop/this_computer.dart' show thisComputerProvider;
import 'desktop/ui/window_controls.dart' show windowControlsProvider;
import 'desktop/window.dart';
import 'dev/frame_probe.dart';
import 'diagnostics/app_error_log.dart';
import 'feel/feel.dart';
import 'insights/insights_controller.dart';
import 'insights/insights_models.dart';
import 'launch/launch_state.dart';
import 'links/page_links.dart' show registerPageLink, tavernPageLink;
import 'macos/isolated_test_data.dart';
import 'macos/launch_context.dart';
import 'macos/mac_architecture.dart';
import 'macos/mac_architecture_page.dart';
import 'macos/mac_login_item.dart';
import 'macos/mac_runtime.dart';
import 'macos/macos_support.dart';
import 'macos/menu_bar.dart';
import 'macos/official_dsh.dart';
import 'macos/window_mode.dart' show MacWindow;
import 'performance/performance_state.dart';
import 'runtime/local_paths.dart';
import 'runtime/runtime_bridge.dart' show RuntimePhase;
import 'runtime/runtime_state.dart';
import 'state/agent_backend_state.dart' show AgentBackendChoiceController;
import 'state/hosts_state.dart' show HostRef;
import 'state/locale_state.dart';
import 'ui/common/third_party_licenses.dart';
import 'ui/fx/metal/metal_shader.dart';
import 'ui/fx/waves/distortion_wave.dart';
import 'ui/settings/font_licenses.dart';
import 'ui/tavern/tavern_home_page.dart';
import 'ui/theme/theme.dart';

Future<void> main([List<String> args = const []]) => runWithFrameProbe(() => _startApp(args));

ProviderContainer? _insightsContainer;

Future<void> _recordCleanExit() async {
  final container = _insightsContainer;
  if (container == null) return;
  try {
    await container.read(insightsProvider.notifier).recordCleanExit();
  } catch (_) {}
}

Future<void> _startApp([List<String> args = const []]) async {
  if (!frameProbeEnabled) SteadyFrameBinding();
  WidgetsFlutterBinding.ensureInitialized();
  // 本地验收 / 性能测试：DSH_GO_ISOLATED_HOME 存在时把偏好设置、凭据、引擎运行时
  // 与数据都存进隔离目录，不读写用户真实的偏好设置、钥匙串和会话；正常启动不受影响。
  final isolatedHome = enableIsolatedTestData();
  appErrorCapture.install();
  // The first frame is already in the chosen language (设置 → 语言), and is the launch
  // window's own picture (启动画面, lib/launch/launch_state.dart).
  // Preload language, launch frame, local paths, and startup agent so frame 1
  // enters the configured engine directly without flashing DSH.
  await Future.wait([
    AppLanguageController.load(),
    LaunchController.begin(),
    LocalPaths.load(),
    AgentBackendChoiceController.preload(defaultHost: isDesktop ? HostRef.thisComputer : HostRef.local),
  ]);
  // MIT / OFL notices must ship with the APK, not just the sources.
  // 声音与触感: the stored choices and the launch sound first; the remaining 16 WAVs
  // and shader warmups defer until after the first frame / launch settles.
  unawaited(Feel.load(deferRest: true));
  registerThirdPartyLicenses();
  registerFontLicenses();
  // dshgo://open/tavern: the page lives in ui/, which links/ does not import.
  registerPageLink(tavernPageLink, () => const TavernHomePage());
  // Edge-to-edge with transparent system bars; pages refine the icon brightness
  // through AnnotatedRegion(dshSystemOverlay(...)).
  if (isDesktop) {
    // No system bars to colour; the window is set up (frameless, remembered place, tray) first.
    await DesktopWindow.instance.init(startMinimized: args.contains('--minimized'));
    final container = ProviderContainer(
      overrides: [...thisComputerOverrides(), windowControlsProvider.overrideWithValue(DesktopWindow.instance)],
    );
    DesktopWindow.instance.onBeforeQuit = () => container.exists(thisComputerProvider)
        ? (container.read(thisComputerProvider.notifier) as LocalComputerController).stopForQuit()
        : container.read(localHostProvider).stop();
    runApp(UncontrolledProviderScope(container: container, child: const DshApp()));
    _scheduleDeferredWarmup();
    return;
  }
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(dshSystemOverlay(PlatformDispatcher.instance.platformBrightness));
  if (!isMacDesktop) {
    runApp(const ProviderScope(child: DshApp()));
    _scheduleDeferredWarmup();
    return;
  }
  // macOS: 窗口版式。原生缺席时立刻返回。
  await startMacSupport();
  // 原生运行环境：真正的 Intel Mac 只有在这个安装包内置了同架构运行时时才进入主界面；
  // 仅带 ARM64 运行时的包仍显示不受支持页（不下载、不启动不兼容的二进制）。
  // Apple Silicon 上的 Rosetta 转译由 MacRosettaNoticeHost 提示，不阻断。
  final architecture = await MacArchitecture.detect();
  if (architecture.isIntelMac && !await _bundledRuntimeRunsHere()) {
    runApp(const MacUnsupportedHardwareApp());
    return;
  }
  // macOS 的本机引擎换成原生 Node 实现；其他平台保持 Kotlin/Android 原样。
  // 「使用官方 DSH」的开关在启动时读一次（切换时由设置页调用 setOfficial）。
  var officialDsh = false;
  try {
    officialDsh = (await SharedPreferences.getInstance()).getBool(macOfficialDshPref) ?? false;
  } catch (_) {}
  final macRuntime = MacRuntimeBridge(official: officialDsh, appSupportPath: isolatedHome?.path);
  // 关窗/退出时先停引擎，别留下孤儿 Node 进程占着端口。
  // 监听器由 WidgetsBinding 持有，不需要另外保存。
  AppLifecycleListener(
    onExitRequested: () async {
      await _recordCleanExit();
      await macRuntime.stop();
      return AppExitResponse.exit;
    },
    onDetach: () => unawaited(_recordCleanExit()),
  );
  final container = ProviderContainer(
    overrides: [
      runtimeBridgeProvider.overrideWithValue(macRuntime),
      macRuntimeBridgeProvider.overrideWithValue(macRuntime),
      // Mac 是桌面性能档：自动模式按原生快照（物理内存分档、热状态、内存压力）
      // 决定效果档位；桌宠和本地自启默认保留，手动偏好始终优先。
      performanceDefaultsProvider.overrideWith((ref) {
        final prefs = ref.watch(performancePrefsProvider);
        final snapshot = ref.watch(performanceProvider);
        final base = PerformanceDefaults.resolve(snapshot, prefs);
        return PerformanceDefaults(
          lightweight: base.lightweight,
          blur: base.blur,
          reduceMotion: base.reduceMotion,
          fluidMotion: base.fluidMotion,
          progressiveBlur: base.progressiveBlur,
          textShimmer: base.textShimmer,
          textScramble: base.textScramble,
          dynamicToolbar: base.dynamicToolbar,
          petEnabled: true,
          autoStartLocal: true,
          recommendRemote: false,
        );
      }),
    ],
  );
  MacMenuBar(container).start();
  _insightsContainer = container;
  // 登录项启动（设置 › 本机引擎 › 登录时自动启动）：不弹窗口，留在菜单栏。
  unawaited(
    MacLoginItem.openedAtLogin()
        .timeout(const Duration(seconds: 2), onTimeout: () => false)
        .then((atLogin) {
          if (atLogin) {
            container.read(openedAtLoginProvider.notifier).set(true);
            return MacWindow.hide();
          }
        })
        .catchError((Object _) {}),
  );
  // DSH Insights: an engine failure while running is an engine error, not an
  // app crash; only the engine's own failure signal is reported.
  container.listen<RuntimePhase>(localRuntimeProvider.select((s) => s.status.phase), (previous, next) {
    if (previous == RuntimePhase.running && next == RuntimePhase.error) {
      container.read(insightsProvider.notifier).recordErrorCategory(InsightsErrorCategory.engineRun);
    } else if (previous == RuntimePhase.starting && next == RuntimePhase.error) {
      container.read(insightsProvider.notifier).recordErrorCategory(InsightsErrorCategory.engineStart);
    }
  });
  runApp(UncontrolledProviderScope(container: container, child: const DshApp()));
  _scheduleDeferredWarmup();
}

/// The runtime bundled in this build must be built for the architecture this
/// process runs as. A missing manifest or an unknown abi is not proof of
/// compatibility, so Intel Macs stay on the unsupported screen without one.
Future<bool> _bundledRuntimeRunsHere() async {
  final process = macProcessAbi();
  if (process == null) return false;
  try {
    final raw = await rootBundle.loadString('assets/runtime-macos/manifest.json');
    final decoded = jsonDecode(raw);
    final abi = decoded is Map ? decoded['abi'] : null;
    return abi is String && abi == process;
  } catch (_) {
    return false;
  }
}

void _scheduleDeferredWarmup() {
  void runWarmup() {
    unawaited(Feel.loadRestSounds());
    // The effects' shaders load off the launch path so the first wave or metal
    // word is ready without contending with cold start or the whale motion.
    unawaited(DistortionWave.precache());
    unawaited(MetalShader.load());
  }

  WidgetsBinding.instance.addPostFrameCallback((_) {
    final launch = LaunchController.active.value;
    if (launch == null || launch.phase == LaunchPhase.leaving || launch.phase == LaunchPhase.gone) {
      runWarmup();
      return;
    }
    void onLaunch() {
      if (launch.phase == LaunchPhase.leaving || launch.phase == LaunchPhase.gone) {
        launch.removeListener(onLaunch);
        runWarmup();
      }
    }

    launch.addListener(onLaunch);
  });
}
