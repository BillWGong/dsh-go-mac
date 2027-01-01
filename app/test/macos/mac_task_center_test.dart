// Mission Control & Deliverables center: real statuses and waiting reasons,
// returning to the original conversation, and honest deliverable states
// (on disk / moved or deleted / not accessible).

import 'dart:io';

import 'package:dsh_app/macos/mac_tasks.dart';
import 'package:dsh_app/macos/task_center.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/session_attention_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSessions extends SessionsController {
  _FakeSessions(this.rows);

  final List<SessionSummary> rows;

  @override
  Future<List<SessionSummary>> build() async => rows;
}

class _FakeCurrentSession extends CurrentSessionController {
  @override
  String? build() => null;

  @override
  void select(String? sessionId) => state = sessionId;
}

class _FakePending extends PendingInteractionsController {
  _FakePending(this.initial);

  final Map<String, PendingKind> initial;

  @override
  Map<String, PendingKind> build() => initial;
}

SessionSummary _session(String id) => SessionSummary(
  sessionId: id,
  updatedAt: DateTime(2027, 1, 1),
  running: false,
  blank: false,
  agentAvailable: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<ProviderContainer> containerFor(Directory storeDir, {Map<String, PendingKind> pending = const {}}) async {
    final container = ProviderContainer(
      overrides: [
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => storeDir)),
        sessionsProvider.overrideWith(() => _FakeSessions([_session('s1'), _session('s2')])),
        currentSessionProvider.overrideWith(_FakeCurrentSession.new),
        pendingInteractionsProvider.overrideWith(() => _FakePending(pending)),
        activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionsProvider.future);
    await container.read(macTaskRegistryProvider.notifier).ready;
    return container;
  }

  Future<void> pumpCenter(WidgetTester tester, ProviderContainer container) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(context: context, builder: (_) => const TaskCenterDialog()),
                child: const Text('open-center'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-center'));
    await tester.pumpAndSettle();
  }

  testWidgets('a live task shows its real status, waiting reason and activity times', (tester) async {
    final setup = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('dsh_task_center_');
      final project = Directory('${dir.path}/project')..createSync();
      final container = await containerFor(Directory('${dir.path}/store'));
      final registry = container.read(macTaskRegistryProvider.notifier);
      await registry.begin(
        title: '整理报告',
        prompt: '整理报告',
        kind: MacTaskKind.quickTask,
        sessionId: 's1',
        projectDir: project.path,
      );
      registry.markActivity('s1', MacTaskStatus.waitingApproval);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      return (dir: dir, project: project, container: container);
    });
    final dir = setup!.dir;
    final project = setup.project;
    final container = setup.container;
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpCenter(tester, container);

    expect(find.text('等待批准'), findsOneWidget);
    expect(find.text('等待你批准一次工具调用。'), findsOneWidget);
    expect(find.textContaining('最近活动'), findsOneWidget);
    expect(find.textContaining('耗时'), findsOneWidget);
    expect(find.textContaining('会话 s1'), findsOneWidget);
    expect(find.textContaining(project.path), findsOneWidget);

    await tester.runAsync(() async {
      container.read(macTaskRegistryProvider.notifier).markActivity('s1', MacTaskStatus.waitingInput);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(find.text('等待输入'), findsOneWidget);
    expect(find.text('等待你的回答后继续。'), findsOneWidget);

    await tester.runAsync(() async {
      container.read(macTaskRegistryProvider.notifier).markDisconnected('s1');
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    expect(find.text('重连中'), findsOneWidget);
    expect(find.text('与引擎的连接中断，正在重连并等待结果。'), findsOneWidget);
  });

  testWidgets('restored interrupted and failed tasks explain themselves and return to their session', (
    tester,
  ) async {
    final setup = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('dsh_task_center_');
      final storeDir = Directory('${dir.path}/store')..createSync(recursive: true);
      final now = DateTime.now();
      await MacTaskStore(dir: () async => storeDir).save([
        MacTaskRecord(
          id: 'r1',
          kind: MacTaskKind.quickTask,
          title: '旧任务',
          prompt: '旧任务',
          startedAt: now.subtract(const Duration(minutes: 5)),
          endedAt: now.subtract(const Duration(minutes: 1)),
          lastActivityAt: now.subtract(const Duration(minutes: 1)),
          status: MacTaskStatus.interrupted,
          sessionId: 's2',
        ),
        MacTaskRecord(
          id: 'r2',
          kind: MacTaskKind.quickTask,
          title: '失败任务',
          prompt: '失败任务',
          startedAt: now.subtract(const Duration(minutes: 3)),
          endedAt: now.subtract(const Duration(minutes: 2)),
          lastActivityAt: now.subtract(const Duration(minutes: 2)),
          status: MacTaskStatus.failed,
          sessionId: 's1',
          error: 'bridge exploded',
        ),
      ]);
      final container = await containerFor(storeDir);
      return (dir: dir, container: container);
    });
    final dir = setup!.dir;
    final container = setup.container;
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpCenter(tester, container);

    expect(find.text('已中断'), findsOneWidget);
    expect(find.text('应用退出时任务尚未结束，结果未知。'), findsOneWidget);
    expect(find.text('失败'), findsOneWidget);
    expect(find.text('错误：bridge exploded'), findsOneWidget);

    // The failed task is the newest record, so its action comes first; it
    // returns to its original conversation and closes the center.
    await tester.tap(find.text('查看原会话').first);
    await tester.pumpAndSettle();
    expect(container.read(currentSessionProvider), 's1');
    expect(find.byType(TaskCenterDialog), findsNothing);
    await tester.pump(const Duration(seconds: 61));
  });

  testWidgets('deliverables show on-disk, moved/deleted and inaccessible states', (tester) async {
    final setup = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('dsh_task_center_');
      final project = Directory('${dir.path}/project')..createSync();
      final present = File('${project.path}/report.md')..writeAsStringSync('done');
      final gone = File('${project.path}/gone.md')..writeAsStringSync('was here');
      gone.deleteSync();
      final locked = File('${project.path}/locked.md')..writeAsStringSync('secret');
      Process.runSync('/bin/chmod', ['000', locked.path]);
      final storeDir = Directory('${dir.path}/store')..createSync(recursive: true);
      final now = DateTime.now();
      MacDeliverable deliverable(String path) => MacDeliverable(
        path: path,
        sizeBytes: 4,
        modifiedAt: now,
        kind: 'Markdown',
        verified: true,
      );
      await MacTaskStore(dir: () async => storeDir).save([
        MacTaskRecord(
          id: 'd1',
          kind: MacTaskKind.quickTask,
          title: '交付任务',
          prompt: '交付任务',
          startedAt: now.subtract(const Duration(minutes: 2)),
          endedAt: now,
          lastActivityAt: now,
          status: MacTaskStatus.readyForReview,
          sessionId: 's1',
          projectDir: project.path,
          verified: true,
          deliverables: [deliverable(present.path), deliverable(gone.path), deliverable(locked.path)],
        ),
      ]);
      final container = await containerFor(storeDir);
      return (dir: dir, container: container);
    });
    final dir = setup!.dir;
    final container = setup.container;
    addTearDown(() {
      try {
        Process.runSync('/bin/chmod', ['-R', 'u+rwX', dir.path]);
      } catch (_) {}
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpCenter(tester, container);
    await tester.tap(find.text('交付物'));
    await tester.pumpAndSettle();

    expect(find.text('核验'), findsOneWidget);
    expect(find.text('已删除或移动'), findsOneWidget);
    expect(find.text('无法访问'), findsOneWidget);
    expect(find.text('打开原工作区'), findsOneWidget);
    expect(find.text('返回原会话'), findsOneWidget);
    // Only the file that is really on disk can be revealed in Finder.
    final showButtons = tester.widgetList<TextButton>(find.widgetWithText(TextButton, '显示')).toList();
    expect(showButtons.length, 3);
    expect(showButtons.where((b) => b.onPressed != null).length, 1);
    // No git repository here, so no diff action is offered.
    expect(find.text('差异'), findsNothing);

    await tester.tap(find.text('返回原会话'));
    await tester.pumpAndSettle();
    expect(container.read(currentSessionProvider), 's1');
    expect(find.byType(TaskCenterDialog), findsNothing);
    await tester.pump(const Duration(seconds: 61));
  });
}
