import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../insights/insights_controller.dart';
import '../insights/insights_models.dart';
import '../l10n/l10n.dart';
import '../state/engine_control.dart';
import '../state/hosts_state.dart';
import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_state.dart';
import '../ui/common/list_page_row.dart';
import '../ui/shell/page_frame.dart';
import '../ui/theme/app_icons.dart';
import 'mac_cua.dart';

/// Settings → Mac 操控. Drives DSH's official Computer Use provider
/// (`@deepseek-ai/dsh-cua-macos`): the helper needs macOS 14+ plus Screen
/// Recording and Accessibility, and the engine loads the tools only while the
/// switch is on.
class MacCuaPage extends ConsumerStatefulWidget {
  const MacCuaPage({super.key});

  @override
  ConsumerState<MacCuaPage> createState() => _MacCuaPageState();
}

class _MacCuaPageState extends ConsumerState<MacCuaPage> with WidgetsBindingObserver {
  final _client = MacCuaClient();
  MacCuaStatus? _status;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final status = await _client.status();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loading = false;
    });
  }

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    if (!ref.read(activeHostProvider).isLocal) {
      _flash(AppLocale.isEnglish ? 'Mac control only works on this Mac' : 'Mac 操控只在这台 Mac 上可用');
      return;
    }
    setState(() {
      _busy = true;
    });
    final container = ProviderScope.containerOf(context);
    try {
      await _client.setEnabled(value);
      if (value) ref.read(insightsProvider.notifier).recordFeature(InsightsFeature.cua);
      if (!mounted) return;
      await _refresh();
      final runtime = ref.read(localRuntimeProvider).status;
      if (runtime.phase == RuntimePhase.running ||
          runtime.phase == RuntimePhase.starting ||
          runtime.phase == RuntimePhase.stopping) {
        await EngineControl.restart(container);
      }
      if (!mounted) return;
      _flash(
        value
            ? (AppLocale.isEnglish ? 'Mac control is on' : 'Mac 操控已开启')
            : (AppLocale.isEnglish ? 'Mac control is off' : 'Mac 操控已关闭'),
      );
    } catch (e) {
      if (mounted) _flash(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _permission(String kind) async {
    setState(() => _busy = true);
    try {
      final status = await _client.requestPermission(kind);
      if (mounted) setState(() => _status = status);
    } catch (e) {
      if (mounted) _flash(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _flash(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = _status;
    final english = AppLocale.isEnglish;
    final official = ref.watch(localRuntimeProvider.select((s) => s.status.official));
    final installed = ref.watch(localRuntimeProvider.select((s) => s.status.installedVersion != null));
    return AppPage.list(
      title: l10n.phoneControlTitle,
      subtitle: Text(english ? 'Powered by DSH Computer Use · macOS 14+' : '由 DSH 自动电脑操作提供 · macOS 14+'),
      children: [
        if (_loading)
          const ListPageCard(children: [ListPageRow(title: '…')])
        else if (status == null || !status.supported)
          ListPageCard(
            children: [
              ListPageRow(
                icon: AppIcons.phoneControl,
                title: l10n.phoneControlModuleNotReady,
                subtitle: english
                    ? 'Mac control needs macOS 14. This Mac is running macOS ${status?.osVersion ?? '?'}.'
                    : 'Mac 操控需要 macOS 14，这台 Mac 是 ${status?.osVersion ?? '?'}。',
              ),
            ],
          )
        else if (official)
          ListPageCard(
            children: [
              ListPageRow(
                icon: AppIcons.phoneControl,
                title: english ? 'Switch to the bundled engine first' : '请先切换到内置引擎',
                subtitle: english
                    ? 'Mac control runs through the bundled engine. Official DSH mode does not load the Computer Use tools.'
                    : 'Mac 操控通过内置引擎运行；官方 DSH 模式不会加载自动电脑操作工具。',
              ),
            ],
          )
        else if (!installed)
          ListPageCard(
            children: [
              ListPageRow(
                icon: AppIcons.phoneControl,
                title: english ? 'Install the bundled runtime first' : '请先安装内置运行时',
                subtitle: english
                    ? 'Go to Settings › Local engine and install the runtime; DSH Computer Use ships inside it.'
                    : '到 设置 › 本机引擎 安装运行时；DSH Computer Use 随运行时一起安装。',
              ),
            ],
          )
        else ...[
          ListPageCard(
            children: [
              ListPageRow(
                icon: AppIcons.phoneControl,
                title: l10n.phoneControlTitle,
                subtitle: status.enabled
                    ? (english ? 'DSH can operate apps on this Mac' : 'DSH 可以操作这台 Mac 上的应用')
                    : (english ? 'Let DSH see and operate this Mac through Computer Use' : '通过自动电脑操作让 DSH 查看和操作这台 Mac'),
                trailing: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : Switch(value: status.enabled, onChanged: _toggle),
                onTap: _busy ? null : () => _toggle(!status.enabled),
              ),
              if (!status.helperReady || status.error != null)
                ListPageRow(
                  icon: AppIcons.permissionRisky,
                  title: english ? 'Computer Use helper is not ready' : '自动电脑操作组件未就绪',
                  subtitle: status.error ?? (english ? 'Reinstall the app or check permissions.' : '请重新安装 App 或检查权限。'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          ListPageCard(
            title: english ? 'System permissions' : '系统权限',
            children: [
              _permissionRow(
                icon: AppIcons.phoneControl,
                title: english ? 'Screen Recording' : '屏幕录制',
                granted: status.screenRecording,
                kind: 'screenRecording',
              ),
              _permissionRow(
                icon: AppIcons.accessibility,
                title: english ? 'Accessibility' : '辅助功能',
                granted: status.accessibility,
                kind: 'accessibility',
              ),
            ],
          ),
          const SizedBox(height: 16),
          ListPageCard(
            title: english ? 'How it works' : '工作方式',
            children: [
              ListPageRow(
                icon: AppIcons.phoneControl,
                title: english ? 'Works in the background' : '在后台操作',
                subtitle: english
                    ? 'DSH reads the accessibility tree and screenshots, clicks, types, scrolls and opens menus.'
                    : 'DSH 读取辅助功能树和截图，点击、输入、滚动并操作菜单。',
              ),
              ListPageRow(
                icon: AppIcons.permissionRisky,
                title: english ? 'Apps need your approval' : '操作应用前会先问你',
                subtitle: english
                    ? 'The first time DSH touches an app, allow it for the session or always. You can reset access here later.'
                    : '第一次操作某个应用时会请求授权，可选择本次允许或始终允许；之后可在这里重置。',
              ),
            ],
          ),
          const SizedBox(height: 16),
          ListPageCard(
            children: [
              ListPageRow(
                icon: AppIcons.info,
                title: 'DSH Computer Use',
                subtitle: english
                    ? 'Permissions belong to DSH Computer Use.app, which runs as the engine’s helper. Turning this off or restarting the engine removes the tools.'
                    : '权限授予的是 DSH Computer Use.app，它作为引擎的 helper 运行。关闭开关或重启引擎后，工具会移除。',
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _permissionRow({required IconData icon, required String title, required bool granted, required String kind}) {
    final english = AppLocale.isEnglish;
    return ListPageRow(
      icon: icon,
      iconColor: granted ? null : Theme.of(context).colorScheme.error,
      title: title,
      subtitle: granted ? (english ? 'Granted' : '已允许') : (english ? 'Not granted' : '未允许'),
      trailing: granted
          ? const Icon(Icons.check, size: 18)
          : TextButton(onPressed: _busy ? null : () => _permission(kind), child: Text(english ? 'Allow' : '去授权')),
    );
  }
}
