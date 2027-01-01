// Regression tests for macOS Mission Control & Deliverables: only files that
// really changed during the task window count, conditions are executed for
// real, remote tasks stay unverified, and a task that was running when the app
// went away is never shown as completed.

import 'dart:io';

import 'package:dsh_app/macos/mac_tasks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late Directory project;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dsh_mac_tasks_');
    project = Directory('${temp.path}/project')..createSync();
    File('${project.path}/old.txt').writeAsStringSync('old');
    // Give the old file a timestamp well before the task starts.
    final past = DateTime.now().subtract(const Duration(days: 2));
    File('${project.path}/old.txt').setLastModifiedSync(past);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  ProviderContainer containerWithStore(String storeDir) {
    final c = ProviderContainer(
      overrides: [
        macTaskStoreProvider.overrideWithValue(MacTaskStore(dir: () async => Directory(storeDir))),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('collectDeliverables reports only new or changed files in the task window', () async {
    final before = snapshotDir(project);
    final started = DateTime.now();
    File('${project.path}/report.md').writeAsStringSync('# report');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final ended = DateTime.now();
    final files = await collectDeliverables(dir: project, before: before, startedAt: started, endedAt: ended);
    expect(files.map((f) => f.name), ['report.md']);
    expect(files.single.verified, isTrue);
    expect(files.single.kind, 'Markdown');

    // An untouched old file never appears; a modified one does.
    final before2 = snapshotDir(project);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final started2 = DateTime.now();
    File('${project.path}/old.txt').writeAsStringSync('new content');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final ended2 = DateTime.now();
    final files2 = await collectDeliverables(dir: project, before: before2, startedAt: started2, endedAt: ended2);
    expect(files2.map((f) => f.name), ['old.txt']);
  });

  test('a file that appeared with an old timestamp is not attributed to the task', () async {
    final before = snapshotDir(project);
    final started = DateTime.now();
    final past = DateTime.now().subtract(const Duration(days: 3));
    final copied = File('${project.path}/stale.bin')..writeAsStringSync('x');
    copied.setLastModifiedSync(past);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final files = await collectDeliverables(dir: project, before: before, startedAt: started, endedAt: DateTime.now());
    expect(files, isEmpty);
  });

  test('required file conditions pass only when the file was created or updated in this task', () async {
    final before = snapshotDir(project);
    final started = DateTime.now();
    File('${project.path}/out.md').writeAsStringSync('done');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final ended = DateTime.now();

    final passed = await verifyTaskDelivery(
      projectDir: project,
      before: before,
      conditions: const [DeliveryCondition.file('out.md')],
      startedAt: started,
      endedAt: ended,
      remote: false,
    );
    expect(passed.verified, isTrue);
    expect(passed.checks.single.passed, isTrue);
    expect(passed.deliverables.single.name, 'out.md');

    final missing = await verifyTaskDelivery(
      projectDir: project,
      before: before,
      conditions: const [DeliveryCondition.file('missing.md')],
      startedAt: started,
      endedAt: ended,
      remote: false,
    );
    expect(missing.verified, isFalse);
    expect(missing.checks.single.passed, isFalse);
  });

  test('a verification command counts only a zero exit code', () async {
    final passed = await runVerifyCommand('true', project.path);
    expect(passed.passed, isTrue);
    final failed = await runVerifyCommand('exit 3', project.path);
    expect(failed.passed, isFalse);
    expect(failed.detail, contains('3'));
  });

  test('remote tasks are never marked verified on this Mac', () async {
    final result = await verifyTaskDelivery(
      projectDir: project,
      before: const {},
      conditions: const [DeliveryCondition.file('out.md')],
      startedAt: DateTime.now(),
      endedAt: DateTime.now(),
      remote: true,
    );
    expect(result.verified, isFalse);
    expect(result.deliverables, isEmpty);
    expect(result.checks.single.passed, isFalse);
  });

  test('registry verifies a quick task, persists it, and requires explicit acceptance', () async {
    final storeDir = '${temp.path}/store';
    final c = containerWithStore(storeDir);
    final registry = c.read(macTaskRegistryProvider.notifier);
    final id = await registry.begin(
      title: '写一份报告',
      prompt: '写一份报告',
      kind: MacTaskKind.quickTask,
      sessionId: 's1',
      projectDir: project.path,
      conditions: const [DeliveryCondition.file('out.md'), DeliveryCondition.command('test -f out.md')],
    );
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.running);
    File('${project.path}/out.md').writeAsStringSync('done');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    registry.noteTurnEnded('s1', MacTaskOutcome.completed);
    // Verification is async: wait for the record to settle.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final done = c.read(macTaskRegistryProvider).single;
    expect(done.status, MacTaskStatus.readyForReview);
    expect(done.verified, isTrue);
    expect(done.deliverables.map((d) => d.name), contains('out.md'));
    expect(done.checks.every((ch) => ch.passed), isTrue);
    expect(done.acceptedAt, isNull);

    await registry.accept(id);
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.completed);
    expect(c.read(macTaskRegistryProvider).single.acceptedAt, isNotNull);

    // A fresh container reloads the record from disk.
    final c2 = containerWithStore(storeDir);
    final registry2 = c2.read(macTaskRegistryProvider.notifier);
    await registry2.ready;
    expect(c2.read(macTaskRegistryProvider).single.id, id);
    expect(c2.read(macTaskRegistryProvider).single.verified, isTrue);
    expect(registry2, isNotNull);
  });

  test('a task still running when the app went away loads as interrupted, not done', () async {
    final storeDir = '${temp.path}/store2';
    final c = containerWithStore(storeDir);
    await c.read(macTaskRegistryProvider.notifier).begin(
      title: '长任务',
      prompt: '长任务',
      kind: MacTaskKind.quickTask,
      sessionId: 's2',
      projectDir: project.path,
    );
    // Simulate a crash: reload the same file without finishing the task.
    final c2 = containerWithStore(storeDir);
    final reloaded = c2.read(macTaskRegistryProvider.notifier);
    await reloaded.ready;
    reloaded.noteTurnEnded('s2', MacTaskOutcome.cancelled);
    final loaded = c2.read(macTaskRegistryProvider).single;
    expect(loaded.status, MacTaskStatus.interrupted);
    expect(loaded.verified, isFalse);
  });

  test('cancelled and failed turns keep their real outcome', () async {
    final storeDir = '${temp.path}/store3';
    final c = containerWithStore(storeDir);
    final registry = c.read(macTaskRegistryProvider.notifier);
    await registry.begin(title: 'a', prompt: 'a', kind: MacTaskKind.quickTask, sessionId: 'c1', projectDir: project.path);
    registry.noteTurnEnded('c1', MacTaskOutcome.cancelled);
    await registry.begin(title: 'b', prompt: 'b', kind: MacTaskKind.quickTask, sessionId: 'f1', projectDir: project.path);
    registry.noteTurnEnded('f1', MacTaskOutcome.failed, error: 'engine error');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final records = c.read(macTaskRegistryProvider);
    expect(records.firstWhere((r) => r.sessionId == 'c1').status, MacTaskStatus.cancelled);
    final failed = records.firstWhere((r) => r.sessionId == 'f1');
    expect(failed.status, MacTaskStatus.failed);
    expect(failed.error, 'engine error');
    expect(failed.verified, isFalse);
  });

  test('every active state restored from disk becomes interrupted', () {
    for (final status in [
      MacTaskStatus.running,
      MacTaskStatus.waitingApproval,
      MacTaskStatus.waitingInput,
      MacTaskStatus.disconnected,
    ]) {
      final record = MacTaskRecord.fromJson({
        'id': 'x',
        'kind': 'quickTask',
        'title': 't',
        'prompt': 'p',
        'startedAt': DateTime.now().millisecondsSinceEpoch,
        'status': status.name,
      });
      expect(record!.status, MacTaskStatus.interrupted);
    }
  });

  test('a terminal outcome settles once even when two events race', () async {
    final storeDir = '${temp.path}/store4';
    final c = containerWithStore(storeDir);
    final registry = c.read(macTaskRegistryProvider.notifier);
    await registry.begin(
      title: 't',
      prompt: 't',
      kind: MacTaskKind.quickTask,
      sessionId: 'r1',
      projectDir: project.path,
      conditions: const [DeliveryCondition.file('out.md')],
    );
    File('${project.path}/out.md').writeAsStringSync('done');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    registry.noteTurnEnded('r1', MacTaskOutcome.completed);
    registry.noteTurnEnded('r1', MacTaskOutcome.failed, error: 'late duplicate');
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final done = c.read(macTaskRegistryProvider).single;
    expect(done.status, MacTaskStatus.readyForReview);
    expect(done.error, isNull);
  });

  test('only a task begun here follows live activity or settles after a disconnect', () async {
    final storeDir = '${temp.path}/store5';
    final c = containerWithStore(storeDir);
    final registry = c.read(macTaskRegistryProvider.notifier);
    await registry.begin(title: 't', prompt: 't', kind: MacTaskKind.quickTask, sessionId: 'a1', projectDir: project.path);
    registry.markActivity('a1', MacTaskStatus.waitingApproval);
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.waitingApproval);
    registry.markActivity('a1', MacTaskStatus.running);
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.running);
    registry.markDisconnected('a1');
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.disconnected);
    registry.noteTurnEnded('a1', MacTaskOutcome.cancelled);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.read(macTaskRegistryProvider).single.status, MacTaskStatus.cancelled);

    // A restored task from the previous process ignores live activity.
    await registry.begin(title: 'u', prompt: 'u', kind: MacTaskKind.quickTask, sessionId: 'a2', projectDir: project.path);
    final c2 = containerWithStore(storeDir);
    final restored = c2.read(macTaskRegistryProvider.notifier);
    await restored.ready;
    expect(c2.read(macTaskRegistryProvider).firstWhere((r) => r.sessionId == 'a2').status, MacTaskStatus.interrupted);
    restored.markActivity('a2', MacTaskStatus.waitingApproval);
    restored.noteTurnEnded('a2', MacTaskOutcome.completed);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c2.read(macTaskRegistryProvider).firstWhere((r) => r.sessionId == 'a2').status, MacTaskStatus.interrupted);
  });

  test('last activity time follows real state changes and survives a reload', () async {
    final storeDir = '${temp.path}/store6';
    final c = containerWithStore(storeDir);
    final registry = c.read(macTaskRegistryProvider.notifier);
    final id = await registry.begin(title: 't', prompt: 't', kind: MacTaskKind.quickTask, sessionId: 'l1', projectDir: project.path);
    final started = c.read(macTaskRegistryProvider).single;
    expect(started.lastActivityAt, isNotNull);
    expect(started.lastActivity, started.startedAt);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    registry.markActivity('l1', MacTaskStatus.waitingApproval);
    final waiting = c.read(macTaskRegistryProvider).single;
    expect(waiting.lastActivityAt!.isAfter(started.startedAt), isTrue);
    expect(waiting.duration.inMilliseconds, greaterThanOrEqualTo(0));

    // A reload keeps the recorded activity time instead of inventing a new one.
    final c2 = containerWithStore(storeDir);
    await c2.read(macTaskRegistryProvider.notifier).ready;
    final reloaded = c2.read(macTaskRegistryProvider).single;
    expect(reloaded.id, id);
    // Persisted timestamps keep millisecond precision (like the other times).
    expect(reloaded.lastActivityAt!.millisecondsSinceEpoch, waiting.lastActivityAt!.millisecondsSinceEpoch);
  });

  test('deliverable state reports on disk, moved or deleted, and inaccessible files', () async {
    final file = File('${project.path}/result.md')..writeAsStringSync('done');
    expect(deliverableState(file.path), DeliverableState.onDisk);

    final moved = '${project.path}/moved/result.md';
    Directory('${project.path}/moved').createSync();
    file.renameSync(moved);
    expect(deliverableState(file.path), DeliverableState.missing);
    expect(deliverableState(moved), DeliverableState.onDisk);

    File(moved).deleteSync();
    expect(deliverableState(moved), DeliverableState.missing);

    final locked = File('${project.path}/locked.md')..writeAsStringSync('secret');
    Process.runSync('/bin/chmod', ['000', locked.path]);
    addTearDown(() => Process.runSync('/bin/chmod', ['644', locked.path]));
    expect(deliverableState(locked.path), DeliverableState.inaccessible);
  });

  test('git diff for a deliverable is read-only and only exists for tracked changes', () async {
    Future<ProcessResult> git(List<String> args) => Process.run('git', ['-C', project.path, ...args]);
    expect((await git(['init', '-q'])).exitCode, 0);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test']);
    final tracked = File('${project.path}/notes.md')..writeAsStringSync('first\n');
    await git(['add', 'notes.md']);
    expect((await git(['commit', '-q', '-m', 'init'])).exitCode, 0);
    // Unchanged tracked file: no diff.
    expect(await gitDiffForDeliverable(tracked.path, project.path), isNull);
    // Untracked new file: no diff (nothing committed to compare against).
    final fresh = File('${project.path}/fresh.md')..writeAsStringSync('new\n');
    expect(await gitDiffForDeliverable(fresh.path, project.path), isNull);
    // Modified tracked file: unified diff with the real change.
    tracked.writeAsStringSync('first\nsecond\n');
    final diff = await gitDiffForDeliverable(tracked.path, project.path);
    expect(diff, isNotNull);
    expect(diff, contains('+second'));
    // The working tree is untouched by reading the diff.
    final status = await git(['status', '--porcelain']);
    expect('${status.stdout}', contains(' M notes.md'));
    // A file outside the project directory has no diff in that repository.
    expect(await gitDiffForDeliverable('/tmp/elsewhere.md', project.path), isNull);
    expect(await gitDiffForDeliverable(tracked.path, null), isNull);
  });
}
