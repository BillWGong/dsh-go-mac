// The hive: every device and agent on one honeycomb, the last hour to play back, the
// rooms they work in, and what was last said. The map shows it happen, the cards say
// how far things are, the list is for reading.
//
// ```
//   ‹            蜂巢               ＋
//        2 台设备 · 5 个 Agent · 3 个在忙
//        ⬡⬡ ⬡───⬡⬡                      (hive_map.dart)
//   ▁▃▂▅▁▁▂▃▂▁▅▂▁▁▃▂▁  最近 1 小时       (hive_timeline.dart)
//   等你决定                              (hive_ask.dart, hive_question.dart)
//   正在进行                              (room_live.dart)
//   ╭ 登录重构     2/5 ╮ ╭ 发版检查 1/2 ╮ (hive_rooms.dart)
//   动态                                  (hive_news.dart)
// ```

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart' show HostRef;
import '../common/expand_reveal.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_ask.dart';
import 'hive_bits.dart';
import 'hive_front.dart';
import 'hive_map.dart';
import 'hive_news.dart';
import 'hive_panel.dart';
import 'hive_question.dart';
import 'hive_rooms.dart';
import 'hive_timeline.dart';
import 'new_room_sheet.dart';
import 'room_live.dart';
import 'room_page.dart';

/// The present; a test sets it.
final hiveClockProvider = Provider<int Function()>(
  (ref) =>
      () => DateTime.now().millisecondsSinceEpoch,
);

class HivePage extends ConsumerStatefulWidget {
  const HivePage({super.key});

  static Route<void> route() => MaterialPageRoute<void>(builder: (_) => const HiveInFront(child: HivePage()));

  /// From here on the rooms, the map and what was said stand side by side.
  ///
  /// Matches the desktop shell's expanded width (840): the macOS window minimum
  /// is 860, so a normal desktop window never falls back to the phone layout.
  /// The phone layout only appears in the phone window mode (470pt content).
  static const wideMin = 840.0;

  /// From here on the right inspector (devices & agents, waiting, activity)
  /// stands as its own column; narrower desktop windows open it over the map.
  static const inspectorMin = 1120.0;

  @override
  ConsumerState<HivePage> createState() => _HivePageState();
}

class _HivePageState extends ConsumerState<HivePage> {
  static const _span = 3600 * 1000;

  /// The moment shown while the past is played; null: now.
  int? _head;
  bool _held = false;
  Timer? _play;
  late final Timer _clock;
  String? _picked;
  HostRef? _device;

  /// Desktop: room search, collapsible inspector and the live strip memory.
  final _search = TextEditingController();
  String _query = '';
  bool _inspectorOpen = false;
  final _liveMemory = HiveLiveMemory();

  final _map = GlobalKey();

  /// Where on the page the finger last was on the map: the panel grows from there.
  Offset? _from;

  /// How tall the panel is, and how much of the map's foot lies under it.
  double _tall = 0;
  double _cover = 0;

  int get _now => ref.read(hiveClockProvider)();

  @override
  void initState() {
    super.initState();
    // 「刚刚」 does not stay so.
    _clock = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_head == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _play?.cancel();
    _clock.cancel();
    _search.dispose();
    super.dispose();
  }

  void _seek(double part) {
    _held = true;
    final now = _now;
    setState(() => _head = part > 0.985 ? null : now - ((1 - part) * _span).round());
  }

  /// Let go: from there it plays on, a hundred times as fast, up to now.
  void _release() {
    _held = false;
    _play?.cancel();
    if (_head == null) return;
    const beat = Duration(milliseconds: 100);
    _play = Timer.periodic(beat, (timer) {
      if (_held) return;
      final next = _head! + beat.inMilliseconds * 100;
      if (next >= _now) timer.cancel();
      setState(() => _head = next >= _now ? null : next);
    });
  }

  void _live() {
    _play?.cancel();
    setState(() => _head = null);
  }

  void _open(String room) => unawaited(Navigator.of(context).push(RoomPage.route(room)));

  /// Into the conversation of the one that asks.
  void _enter(HiveAskView ask) {
    final model = ref.read(hiveProvider), cell = model.cells[ask.cell];
    if (cell != null) unawaited(openHiveSession(ref, Navigator.of(context), model, cell, from: context.l10n.hiveTitle));
  }

  Future<void> _newRoom() async {
    final room = await showNewRoomSheet(context);
    if (room != null && mounted) _open(room);
  }

  void _pick({String? cell, HostRef? device}) {
    // The cell in hand, tapped again: into its conversation.
    if (cell != null && cell == _picked) {
      final model = ref.read(hiveProvider), picked = model.cells[cell];
      if (picked != null &&
          !picked.isYou &&
          model.devices[picked.device].direct &&
          model.devices[picked.device].watch != null) {
        unawaited(openHiveSession(ref, Navigator.of(context), model, picked, from: context.l10n.hiveTitle));
        return;
      }
      // Nothing to enter (the person, a device out of reach): put down again.
      cell = null;
    }
    if (cell != null || device != null) {
      Feel.tick();
      _lookUp();
    }
    setState(() {
      _picked = cell;
      _device = device;
    });
  }

  /// Shown from the foot of the page: how much of the map lies under that.
  void _covered(double tall) {
    final box = _map.currentContext?.findRenderObject();
    var cover = 0.0;
    if (tall > 0 && box is RenderBox && box.attached) {
      final media = MediaQuery.of(context), scrolled = Scrollable.maybeOf(_map.currentContext!)?.position.pixels ?? 0;
      final foot = box.localToGlobal(Offset(0, box.size.height)).dy + max(0, scrolled);
      cover = (foot - (media.size.height - media.padding.bottom - 8 - tall)).clamp(0.0, box.size.height * 0.55);
    }
    if (mounted && ((cover - _cover).abs() > 1 || (tall - _tall).abs() > 1)) {
      setState(() {
        _cover = cover;
        _tall = tall;
      });
    }
  }

  /// The map comes back into view for the one in hand.
  void _lookUp() {
    final at = _map.currentContext == null ? null : Scrollable.maybeOf(_map.currentContext!)?.position;
    if (at == null || at.pixels < 1) return;
    final time = AppMotion.of(context, AppMotion.slow);
    time == Duration.zero ? at.jumpTo(0) : unawaited(at.animateTo(0, duration: time, curve: AppMotion.glide));
  }

  /// All that waits for the person, to be answered here.
  Widget _waiting(HiveModel live, {required bool shown, required EdgeInsets padding, int most = 2}) => HiveAsks(
    asks: shown ? hiveAsksOf(live) : const [],
    shown: most,
    padding: padding,
    onAnswer: (ask, {option, text}) => answerHiveAsk(live, ask, option: option, text: text),
    onAllowForRoom: (ask) => allowHiveAskForRoom(live, ask),
    onApproveAllOnce: (asks) => approveAllHiveAskViewsOnce(live, asks),
    onOpen: _enter,
    also: [
      if (shown)
        for (final room in live.rooms)
          if (room.question case final task? when room.source.watch != null)
            (
              id: '${room.id} ${task.rev}',
              child: HiveQuestionCard(room: room, task: task, where: room.view.title, onOpen: () => _open(room.id)),
            ),
    ],
  );

  /// The map, and its last hour right under it: dragging along that shows the map as it was.
  Widget _mapped(HiveModel live, HiveModel model, String? picked, int? device, {double? height, bool roomy = false}) {
    HiveMap map(double height) => HiveMap(
      key: _map,
      model: model,
      height: height,
      roomy: roomy,
      picked: picked,
      device: device,
      cover: _cover,
      onPick: (cell) => _pick(cell: cell),
      onPickDevice: (index) => _pick(device: device == index ? null : model.devices[index].host),
    );
    return Listener(
      onPointerDown: (event) => _from = event.position,
      child: Column(
        mainAxisSize: height == null ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (height != null)
            map(height)
          else
            Expanded(child: LayoutBuilder(builder: (context, box) => map(box.maxHeight))),
          if (live.events.isNotEmpty)
            Padding(
              padding: roomy ? const EdgeInsets.only(bottom: 18) : const EdgeInsets.symmetric(horizontal: 20),
              // After the hive itself has begun to open.
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: AppMotion.reduced(context) ? 1 : 0, end: 1),
                duration: AppMotion.of(context, const Duration(milliseconds: 620)),
                curve: const Interval(0.35, 1, curve: Curves.easeOut),
                builder: (context, here, child) => Opacity(opacity: here, child: child),
                child: HiveTimeline(
                  times: [for (final event in live.events) event.time],
                  now: _now,
                  head: _head,
                  span: _span,
                  onSeek: _seek,
                  onRelease: _release,
                  onLive: _live,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _counts(BuildContext context, HiveModel model) => model.busy > 0
      ? context.l10n.hiveCounts(model.devices.length, model.agents, model.busy)
      : context.l10n.hiveCountsQuiet(model.devices.length, model.agents);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), now = _now, head = _head;
    final live = ref.watch(hiveProvider), model = head == null ? live : HiveModel.of(live.devices, until: head);
    final height = (MediaQuery.sizeOf(context).height * 0.38).clamp(270.0, 360.0);
    final news = hiveNews(model);
    final picked = model.cells.containsKey(_picked) ? _picked : null;
    final index = model.devices.indexWhere((source) => source.host == _device);
    final device = index < 0 ? null : index;
    if (device == null) _device = null;
    // Whoever is at work or held up, but for those whose question stands above already. Which
    // device is said where it is not all on one.
    final asked = head != null
        ? const <String>{}
        : {
            for (final ask in hiveAsksOf(live)) ask.cell,
            for (final room in live.rooms)
              if (room.source.watch != null) ?room.cells[room.question?.who],
          };
    final busy = [
      for (final cell in model.cells.values)
        if (!cell.isYou && (cell.busy || cell.waiting) && !asked.contains(cell.id)) cell,
    ]..sort((a, b) => (a.waiting ? 0 : 1) - (b.waiting ? 0 : 1));
    final apart = {for (final cell in busy) cell.device}.length > 1;
    final atWork = <HiveLiveOf>[
      for (final cell in busy) (cell: cell, task: cell.task, where: apart ? model.devices[cell.device].name : null),
    ];
    if (MediaQuery.sizeOf(context).width >= HivePage.wideMin) {
      return _wide(context, live, model, news, picked, device, now, head, atWork);
    }

    return Stack(
      children: [
        AppPage(
          title: l10n.hiveTitle,
          showLargeTitle: false,
          actions: [
            if (live.agents > 0)
              GlassIconButton(icon: AppIcons.add, tooltip: l10n.hiveNewRoom, onPressed: () => unawaited(_newRoom())),
          ],
          slivers: [
            SliverToBoxAdapter(
              child: AnimatedOpacity(
                // The map may need the room while one is in hand.
                opacity: picked == null && device == null ? 1 : 0,
                duration: AppMotion.of(context, AppMotion.quick),
                child: Text(
                  _counts(context, model),
                  textAlign: TextAlign.center,
                  style: AppType.tabular(
                    theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(child: _mapped(live, model, picked, device, height: height)),
            // What stands still until the person decides comes before everything else.
            SliverToBoxAdapter(
              child: _waiting(live, shown: head == null, padding: const EdgeInsets.fromLTRB(16, 18, 16, 0)),
            ),
            SliverToBoxAdapter(
              child: ExpandReveal(
                open: atWork.isNotEmpty,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Label(l10n.hiveNowTitle, atWork.length),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: HiveLive(
                        who: atWork,
                        now: now,
                        onOpen: (cell) => _pick(cell: cell.id),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (model.rooms.isNotEmpty) ...[
              SliverToBoxAdapter(child: _Label(l10n.desktopHiveRooms, model.rooms.length)),
              SliverToBoxAdapter(
                child: HiveRoomRow(model: model, now: now, onOpen: _open),
              ),
            ],
            if (news.isEmpty && model.rooms.isEmpty)
              SliverToBoxAdapter(
                child: HiveFirstRoom(
                  nobody: live.agents == 0,
                  onNew: live.agents == 0 ? null : () => unawaited(_newRoom()),
                ),
              )
            else if (news.isNotEmpty) ...[
              SliverToBoxAdapter(child: _Label(l10n.desktopHiveActivity)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                sliver: HiveNewsList(
                  model: model,
                  events: news,
                  now: now,
                  onOpen: _open,
                  onPick: (cell) => _pick(cell: cell),
                ),
              ),
            ],
            // What is under the panel can still be brought out from under it.
            if (picked != null || device != null) SliverToBoxAdapter(child: SizedBox(height: max(0, _tall - 24))),
          ],
        ),
        _panel(model, picked, device, now),
      ],
    );
  }

  Widget _panel(HiveModel model, String? picked, int? device, int now) => HivePanel(
    model: model,
    cell: picked,
    device: device,
    now: now,
    onClose: _pick,
    onPick: (cell) => _pick(cell: cell),
    from: _from,
    onHeight: _covered,
  );

  /// A wide desktop window: rooms on the left, the map and what is happening now in
  /// the middle, and (from [HivePage.inspectorMin]) devices, waiting items and activity
  /// on the right. Narrower desktop windows keep two columns and open the inspector
  /// over the map on demand — the phone layout only appears in phone window mode.
  Widget _wide(
    BuildContext context,
    HiveModel live,
    HiveModel model,
    List<HiveEvent> news,
    String? picked,
    int? device,
    int now,
    int? head,
    List<HiveLiveOf> atWork,
  ) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final media = MediaQuery.of(context);
    final width = media.size.width;
    final threeColumn = width >= HivePage.inspectorMin;
    // Native traffic-light inset on macOS adaptive layout (0 in phone mode/full screen).
    final top = media.padding.top;
    final query = _query.trim().toLowerCase();
    final roomsShown = query.isEmpty
        ? model.rooms
        : [for (final room in model.rooms) if (room.view.title.toLowerCase().contains(query)) room];
    Widget label(String text, [int? count]) => SizedBox(
      height: 28,
      child: Row(
        spacing: 7,
        children: [
          Text(text, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          if (count != null && count > 0)
            Text('$count', style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary))),
        ],
      ),
    );
    final newRoom = live.agents == 0 ? null : HiveNewRoomRow(key: const ValueKey('hive-new-room-row'), onTap: () => unawaited(_newRoom()));
    final rooms = ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final room in roomsShown)
          Padding(
            key: ValueKey(room.id),
            padding: const EdgeInsets.only(bottom: 10),
            child: HiveRoomCard(room: room, model: model, now: now, onTap: () => _open(room.id)),
          ),
        if (model.rooms.isEmpty) HiveFirstRoom(nobody: live.agents == 0),
        if (model.rooms.isNotEmpty && roomsShown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              l10n.botsNoResults,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
            ),
          ),
        ?newRoom,
      ],
    );
    final header = Padding(
      padding: EdgeInsets.fromLTRB(12, top + 8, 16, 8),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('hive-back'),
            tooltip: l10n.commonBack,
            icon: Icon(AppIcons.back, size: 20),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 2),
          Icon(AppIcons.hive, size: 20, color: HiveTint.of(context).honey),
          const SizedBox(width: 8),
          Semantics(
            header: true,
            child: Text(l10n.hiveTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              _counts(context, model),
              overflow: TextOverflow.ellipsis,
              style: AppType.tabular(theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ),
          ),
          const Spacer(),
          if (!threeColumn)
            IconButton(
              key: const ValueKey('hive-inspector-toggle'),
              tooltip: l10n.desktopHiveActivity,
              isSelected: _inspectorOpen,
              icon: const Icon(Icons.view_sidebar_outlined, size: 20),
              onPressed: () => setState(() => _inspectorOpen = !_inspectorOpen),
            ),
          if (live.agents > 0) ...[
            const SizedBox(width: 6),
            IconButton.filledTonal(
              key: const ValueKey('hive-new-room'),
              tooltip: l10n.hiveNewRoom,
              onPressed: () => unawaited(_newRoom()),
              icon: Icon(AppIcons.add, size: 18),
            ),
          ],
        ],
      ),
    );
    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('hive-room-search'),
          controller: _search,
          onChanged: (value) => setState(() => _query = value),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: MaterialLocalizations.of(context).clearButtonTooltip,
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                  ),
            hintText: l10n.activityVerbSearch,
            border: const OutlineInputBorder(),
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        if (head == null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              child: _waiting(live, shown: true, most: 1, padding: const EdgeInsets.only(bottom: 12)),
            ),
          ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 4),
          child: label(l10n.desktopHiveRooms, roomsShown.length),
        ),
        const SizedBox(height: 6),
        Expanded(child: rooms),
      ],
    );
    final rightInspector = _inspector(context, live, model, news, now, head, label);
    return HiveBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Past this the columns stop growing apart and stand together in the middle.
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1760),
            child: Column(
              children: [
                header,
                Expanded(
                  child: Stack(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 20,
                          children: [
                            SizedBox(width: (width * 0.22).clamp(236.0, 320.0), child: leftColumn),
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, box) => MediaQuery(
                                  // The panel over the map keeps to this column.
                                  data: MediaQuery.of(context).copyWith(size: box.biggest),
                                  child: Stack(
                                    children: [
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(child: _mapped(live, model, picked, device, roomy: true)),
                                          if (atWork.isNotEmpty)
                                            ConstrainedBox(
                                              constraints: const BoxConstraints(maxHeight: 148),
                                              child: SingleChildScrollView(
                                                padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
                                                child: HiveLive(
                                                  who: atWork,
                                                  now: now,
                                                  memory: _liveMemory,
                                                  trail: true,
                                                  onOpen: (cell) => _pick(cell: cell.id),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      _panel(model, picked, device, now),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (threeColumn) SizedBox(width: (width * 0.24).clamp(280.0, 360.0), child: rightInspector),
                          ],
                        ),
                      ),
                      if (!threeColumn && _inspectorOpen)
                        Positioned(
                          top: 0,
                          right: 0,
                          bottom: 0,
                          width: (width * 0.34).clamp(280.0, 360.0),
                          child: Material(
                            key: const ValueKey('hive-inspector-overlay'),
                            elevation: 8,
                            color: theme.colorScheme.surfaceContainerLow,
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(AppShape.lg),
                              bottomLeft: Radius.circular(AppShape.lg),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          l10n.desktopHiveActivity,
                                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      IconButton(
                                        key: const ValueKey('hive-inspector-close'),
                                        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                                        icon: const Icon(Icons.close_rounded, size: 18),
                                        onPressed: () => setState(() => _inspectorOpen = false),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(child: rightInspector),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Desktop inspector: devices & agents (with live state), what waits for the
  /// person, and the room activity feed. Independent of the map's scroll.
  Widget _inspector(
    BuildContext context,
    HiveModel live,
    HiveModel model,
    List<HiveEvent> news,
    int now,
    int? head,
    Widget Function(String text, [int? count]) label,
  ) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final devices = <Widget>[];
    for (var index = 0; index < model.devices.length; index++) {
      final source = model.devices[index];
      final cells = [
        for (final cell in model.cells.values)
          if (cell.device == index && !cell.isYou) cell,
      ];
      devices.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    source.mobile ? Icons.phone_iphone_rounded : Icons.computer_rounded,
                    size: 15,
                    color: colors.textTertiary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      source.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (cells.isNotEmpty)
                    Text('${cells.length}', style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary))),
                ],
              ),
              const SizedBox(height: 4),
              for (final cell in cells)
                InkWell(
                  key: ValueKey('hive-inspector-cell-${cell.id}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _pick(cell: cell.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
                    child: Row(
                      children: [
                        HiveGlyph.of(cell, size: 15),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            cell.task?.title ?? cell.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        Icon(
                          cell.waiting
                              ? Icons.pause_circle_filled_rounded
                              : (cell.busy ? Icons.circle : Icons.circle_outlined),
                          size: cell.busy || cell.waiting ? 10 : 8,
                          color: cell.waiting
                              ? scheme.tertiary
                              : (cell.busy ? scheme.primary : scheme.onSurfaceVariant.withValues(alpha: 0.6)),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return CustomScrollView(
      key: const ValueKey('hive-inspector'),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              label(l10n.desktopDevices, model.devices.length),
              ...devices,
              if (head == null)
                _waiting(live, shown: true, most: 2, padding: const EdgeInsets.only(bottom: 10)),
              label(l10n.desktopHiveActivity, news.length),
              const SizedBox(height: 2),
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 16),
          sliver: HiveNewsList(
            model: model,
            events: news,
            now: now,
            onOpen: _open,
            onPick: (cell) => _pick(cell: cell),
          ),
        ),
      ],
    );
  }
}

/// A head line over a part of the page, and how many there are of what it heads.
class _Label extends StatelessWidget {
  const _Label(this.text, [this.count]);

  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Row(
        spacing: 7,
        children: [
          Text(text, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          if (count case final count? when count > 0)
            Text(
              '$count',
              style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: DshColors.of(context).textTertiary)),
            ),
        ],
      ),
    );
  }
}
