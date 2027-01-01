// macOS Mission Control & Deliverables: every quick task is a real record with
// a pre-task workspace snapshot. When the turn ends, deliverables are the files
// that actually appeared or changed on disk during the task window, and the
// optional conditions the person set (required files, a verification command)
// are checked by running them. Nothing is marked verified on the model's word.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../insights/insights_models.dart';
import '../l10n/l10n.dart';

/// How a task ended, as reported by the chat state.
enum MacTaskOutcome { completed, failed, cancelled }

enum MacTaskKind { quickTask, chat }

enum MacTaskStatus {
  running,
  waitingApproval,
  waitingInput,

  /// The live stream dropped while this process is still alive: the task may
  /// still settle from a reconnect snapshot.
  disconnected,

  /// Restored from disk: the app went away before the task ended, so its real
  /// outcome is unknown and nothing may settle it.
  interrupted,
  failed,
  cancelled,
  completed,
  readyForReview;

  String get label => switch (this) {
    running => AppLocale.isEnglish ? 'Running' : '运行中',
    waitingApproval => AppLocale.isEnglish ? 'Waiting for approval' : '等待批准',
    waitingInput => AppLocale.isEnglish ? 'Waiting for input' : '等待输入',
    disconnected => AppLocale.isEnglish ? 'Reconnecting' : '重连中',
    interrupted => AppLocale.isEnglish ? 'Interrupted' : '已中断',
    failed => AppLocale.isEnglish ? 'Failed' : '失败',
    cancelled => AppLocale.isEnglish ? 'Cancelled' : '已取消',
    completed => AppLocale.isEnglish ? 'Finished' : '运行结束',
    readyForReview => AppLocale.isEnglish ? 'Ready for review' : '等待验收',
  };
}

enum DeliveryConditionKind { file, command }

class DeliveryCondition {
  const DeliveryCondition.file(String this.value) : kind = DeliveryConditionKind.file;
  const DeliveryCondition.command(String this.value) : kind = DeliveryConditionKind.command;

  final DeliveryConditionKind kind;
  final String value;

  Map<String, Object?> toJson() => {'kind': kind.name, 'value': value};

  static DeliveryCondition? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final value = raw['value'];
    if (value is! String || value.trim().isEmpty) return null;
    return switch (raw['kind']) {
      'command' => DeliveryCondition.command(value),
      _ => DeliveryCondition.file(value),
    };
  }
}

class DeliveryCheck {
  const DeliveryCheck({required this.label, required this.passed, this.detail});

  final String label;
  final bool passed;
  final String? detail;

  Map<String, Object?> toJson() => {'label': label, 'passed': passed, if (detail != null) 'detail': detail};

  static DeliveryCheck? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final label = raw['label'];
    if (label is! String) return null;
    return DeliveryCheck(label: label, passed: raw['passed'] == true, detail: raw['detail'] as String?);
  }
}

class MacDeliverable {
  const MacDeliverable({
    required this.path,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.kind,
    this.verified = true,
  });

  final String path;
  final int sizeBytes;
  final DateTime modifiedAt;
  final String kind;
  final bool verified;

  String get name => path.split('/').last;

  Map<String, Object?> toJson() => {
    'path': path,
    'size': sizeBytes,
    'modifiedAt': modifiedAt.millisecondsSinceEpoch,
    'kind': kind,
    'verified': verified,
  };

  static MacDeliverable? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    if (path is! String) return null;
    return MacDeliverable(
      path: path,
      sizeBytes: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(raw['modifiedAt'] is num ? (raw['modifiedAt'] as num).toInt() : 0),
      kind: raw['kind'] as String? ?? 'file',
      verified: raw['verified'] == true,
    );
  }
}

class MacTaskRecord {
  MacTaskRecord({
    required this.id,
    required this.kind,
    required this.title,
    required this.prompt,
    required this.startedAt,
    required this.status,
    this.sessionId,
    this.hostId = 'local',
    this.hostLabel = '本机',
    this.projectDir,
    this.remote = false,
    this.endedAt,
    this.lastActivityAt,
    this.conditions = const [],
    this.checks = const [],
    this.deliverables = const [],
    this.verified = false,
    this.error,
    this.acceptedAt,
  });

  final String id;
  final MacTaskKind kind;
  final String title;
  final String prompt;
  final DateTime startedAt;
  final String? sessionId;
  final String hostId;
  final String hostLabel;
  final String? projectDir;

  /// True when the project lives on another host: local file checks cannot
  /// attest its deliverables, so the task stays unverified.
  final bool remote;
  final List<DeliveryCondition> conditions;
  final List<DeliveryCheck> checks;
  final List<MacDeliverable> deliverables;
  final bool verified;
  final String? error;
  DateTime? endedAt;
  MacTaskStatus status;
  DateTime? acceptedAt;

  /// Last time the task really changed state (start, wait, reconnect, end).
  DateTime? lastActivityAt;

  bool get isActive =>
      status == MacTaskStatus.running ||
      status == MacTaskStatus.waitingApproval ||
      status == MacTaskStatus.waitingInput ||
      status == MacTaskStatus.disconnected;

  /// Wall-clock time the task has been (or was) running.
  Duration get duration => (endedAt ?? DateTime.now()).difference(startedAt);

  DateTime get lastActivity => lastActivityAt ?? endedAt ?? startedAt;

  MacTaskRecord copyWith({
    MacTaskStatus? status,
    DateTime? endedAt,
    DateTime? lastActivityAt,
    List<DeliveryCheck>? checks,
    List<MacDeliverable>? deliverables,
    bool? verified,
    String? error,
    DateTime? acceptedAt,
  }) => MacTaskRecord(
    id: id,
    kind: kind,
    title: title,
    prompt: prompt,
    startedAt: startedAt,
    sessionId: sessionId,
    hostId: hostId,
    hostLabel: hostLabel,
    projectDir: projectDir,
    remote: remote,
    endedAt: endedAt ?? this.endedAt,
    lastActivityAt: lastActivityAt ?? this.lastActivityAt,
    conditions: conditions,
    checks: checks ?? this.checks,
    deliverables: deliverables ?? this.deliverables,
    verified: verified ?? this.verified,
    error: error ?? this.error,
    acceptedAt: acceptedAt ?? this.acceptedAt,
    status: status ?? this.status,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'prompt': prompt,
    'startedAt': startedAt.millisecondsSinceEpoch,
    'sessionId': sessionId,
    'hostId': hostId,
    'hostLabel': hostLabel,
    'projectDir': projectDir,
    'remote': remote,
    'endedAt': endedAt?.millisecondsSinceEpoch,
    'lastActivityAt': lastActivityAt?.millisecondsSinceEpoch,
    'status': status.name,
    'conditions': conditions.map((c) => c.toJson()).toList(),
    'checks': checks.map((c) => c.toJson()).toList(),
    'deliverables': deliverables.map((d) => d.toJson()).toList(),
    'verified': verified,
    'error': error,
    'acceptedAt': acceptedAt?.millisecondsSinceEpoch,
  };

  static MacTaskRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final started = raw['startedAt'];
    if (id is! String || started is! num) return null;
    MacTaskStatus status = MacTaskStatus.values.firstWhere(
      (s) => s.name == raw['status'],
      orElse: () => MacTaskStatus.completed,
    );
    // A task that was still active when the app went away did not finish:
    // its real outcome is unknown, so it is shown as interrupted, never done.
    if (status == MacTaskStatus.running ||
        status == MacTaskStatus.waitingApproval ||
        status == MacTaskStatus.waitingInput ||
        status == MacTaskStatus.disconnected) {
      status = MacTaskStatus.interrupted;
    }
    return MacTaskRecord(
      id: id,
      kind: raw['kind'] == 'chat' ? MacTaskKind.chat : MacTaskKind.quickTask,
      title: raw['title'] as String? ?? '',
      prompt: raw['prompt'] as String? ?? '',
      startedAt: DateTime.fromMillisecondsSinceEpoch(started.toInt()),
      endedAt: raw['endedAt'] is num ? DateTime.fromMillisecondsSinceEpoch((raw['endedAt'] as num).toInt()) : null,
      lastActivityAt: raw['lastActivityAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch((raw['lastActivityAt'] as num).toInt())
          : null,
      status: status,
      sessionId: raw['sessionId'] as String?,
      hostId: raw['hostId'] as String? ?? 'local',
      hostLabel: raw['hostLabel'] as String? ?? '本机',
      projectDir: raw['projectDir'] as String?,
      remote: raw['remote'] == true,
      conditions: [
        for (final c in (raw['conditions'] as List? ?? const [])) ?DeliveryCondition.fromJson(c),
      ],
      checks: [for (final c in (raw['checks'] as List? ?? const [])) ?DeliveryCheck.fromJson(c)],
      deliverables: [for (final d in (raw['deliverables'] as List? ?? const [])) ?MacDeliverable.fromJson(d)],
      verified: raw['verified'] == true,
      error: raw['error'] as String?,
      acceptedAt: raw['acceptedAt'] is num ? DateTime.fromMillisecondsSinceEpoch((raw['acceptedAt'] as num).toInt()) : null,
    );
  }
}

class _FileStamp {
  const _FileStamp(this.size, this.modifiedMs);
  final int size;
  final int modifiedMs;

  bool same(_FileStamp other) => size == other.size && modifiedMs == other.modifiedMs;
}

const _skipDirs = {'.git', 'node_modules', 'build', '.dart_tool', '.idea', '.gradle', '.next', 'dist', 'target'};

/// Walks [dir] for a baseline/after snapshot. Bounded so a huge repository
/// cannot stall the UI isolate; ignored build/VCS folders are skipped.
Map<String, _FileStamp> snapshotDir(Directory dir, {int maxFiles = 4000}) {
  final out = <String, _FileStamp>{};
  if (!dir.existsSync()) return out;
  final stack = <Directory>[dir];
  while (stack.isNotEmpty && out.length < maxFiles) {
    final current = stack.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = current.listSync(followLinks: false);
    } catch (_) {
      continue;
    }
    for (final entry in entries) {
      if (out.length >= maxFiles) break;
      final name = entry.path.split('/').last;
      if (entry is Directory) {
        if (_skipDirs.contains(name)) continue;
        stack.add(entry);
      } else if (entry is File) {
        try {
          final stat = entry.statSync();
          out[entry.path] = _FileStamp(stat.size, stat.modified.millisecondsSinceEpoch);
        } catch (_) {}
      }
    }
  }
  return out;
}

String describeKind(String path) {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' || 'svg' => '图片',
    'pdf' => 'PDF',
    'md' || 'markdown' => 'Markdown',
    'doc' || 'docx' || 'odt' || 'rtf' || 'txt' => '文档',
    'xls' || 'xlsx' || 'csv' || 'tsv' || 'ods' => '表格',
    'ppt' || 'pptx' || 'odp' || 'key' => '幻灯片',
    'zip' || 'tar' || 'gz' || 'tgz' || '7z' || 'rar' => '压缩包',
    'mp3' || 'wav' || 'm4a' || 'aac' || 'flac' || 'ogg' => '音频',
    'mp4' || 'mov' || 'webm' || 'mkv' => '视频',
    'html' || 'htm' => '网页',
    'dart' || 'swift' || 'kt' || 'ts' || 'tsx' || 'js' || 'py' || 'go' || 'rs' => '代码',
    '' => '文件',
    _ => ext.toUpperCase(),
  };
}

/// Files that are new or changed compared with [before], inside the task
/// window, existing now. Old untouched files never become deliverables.
Future<List<MacDeliverable>> collectDeliverables({
  required Directory dir,
  required Map<String, _FileStamp> before,
  required DateTime startedAt,
  required DateTime endedAt,
  int max = 30,
  List<String> requiredFiles = const [],
}) async {
  final after = snapshotDir(dir);
  final windowStart = startedAt.millisecondsSinceEpoch - 1000;
  final found = <MacDeliverable>[];
  for (final entry in after.entries) {
    final prev = before[entry.key];
    final changed = prev == null || !prev.same(entry.value);
    if (!changed) continue;
    // A changed stamp alone must also fall inside the task window: a file
    // touched by something else hours earlier is not this task's output.
    if (entry.value.modifiedMs < windowStart || entry.value.modifiedMs > endedAt.millisecondsSinceEpoch + 2000) {
      continue;
    }
    final file = File(entry.key);
    if (!file.existsSync()) continue;
    found.add(
      MacDeliverable(
        path: entry.key,
        sizeBytes: entry.value.size,
        modifiedAt: DateTime.fromMillisecondsSinceEpoch(entry.value.modifiedMs),
        kind: describeKind(entry.key),
      ),
    );
    if (found.length >= max) break;
  }
  found.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
  return found;
}

/// Runs the user's own verification command in the project folder. Only an
/// explicit exit code 0 counts as passing; output is shown locally, never sent.
Future<DeliveryCheck> runVerifyCommand(String command, String? projectDir) async {
  if (projectDir == null || projectDir.isEmpty) {
    return DeliveryCheck(label: '命令：$command', passed: false, detail: '没有可用的项目目录');
  }
  try {
    final result = await Process.run(
      '/bin/zsh',
      ['-lc', command],
      workingDirectory: projectDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 120));
    final tail = '${result.stderr ?? ''}'.trim().split('\n').where((l) => l.trim().isNotEmpty).take(3).join('\n');
    return DeliveryCheck(
      label: '命令：$command',
      passed: result.exitCode == 0,
      detail: result.exitCode == 0 ? '退出码 0' : '退出码 ${result.exitCode}${tail.isEmpty ? '' : ' · $tail'}',
    );
  } on TimeoutException {
    return DeliveryCheck(label: '命令：$command', passed: false, detail: '超过 120 秒未结束');
  } catch (e) {
    return DeliveryCheck(label: '命令：$command', passed: false, detail: '无法执行：${e.runtimeType}');
  }
}

/// Evaluates a finished task's conditions against the files on disk.
Future<({bool verified, List<DeliveryCheck> checks, List<MacDeliverable> deliverables})> verifyTaskDelivery({
  required Directory? projectDir,
  required Map<String, _FileStamp> before,
  required List<DeliveryCondition> conditions,
  required DateTime startedAt,
  required DateTime endedAt,
  required bool remote,
}) async {
  if (remote) {
    return (
      verified: false,
      checks: const [DeliveryCheck(label: '远程主机的交付物', passed: false, detail: '无法在本机核验，未验证')],
      deliverables: const <MacDeliverable>[],
    );
  }
  if (projectDir == null) {
    return (
      verified: false,
      checks: const [DeliveryCheck(label: '项目目录', passed: false, detail: '未知，无法核验交付物')],
      deliverables: const <MacDeliverable>[],
    );
  }
  final required = [
    for (final c in conditions)
      if (c.kind == DeliveryConditionKind.file) c.value,
  ];
  final deliverables = await collectDeliverables(
    dir: projectDir,
    before: before,
    startedAt: startedAt,
    endedAt: endedAt,
    requiredFiles: required,
  );
  final changedPaths = deliverables.map((d) => d.path).toSet();
  final checks = <DeliveryCheck>[];
  for (final condition in conditions) {
    if (condition.kind == DeliveryConditionKind.file) {
      final raw = condition.value;
      final path = raw.startsWith('/') ? raw : '${projectDir.path}/$raw';
      final exists = File(path).existsSync();
      final changed = changedPaths.contains(path);
      checks.add(
        DeliveryCheck(
          label: '文件：$raw',
          passed: exists && changed,
          detail: !exists ? '文件不存在' : (!changed ? '未在本次任务中创建或更新' : '已创建或更新'),
        ),
      );
    } else {
      checks.add(await runVerifyCommand(condition.value, projectDir.path));
    }
  }
  final bool verified;
  if (conditions.isEmpty) {
    verified = deliverables.any((d) => d.verified);
  } else {
    verified = checks.isNotEmpty && checks.every((c) => c.passed);
  }
  return (verified: verified, checks: checks, deliverables: deliverables);
}

/// What is true about a recorded deliverable on disk right now: it can have
/// been deleted or moved after the task ended, or sit somewhere this process
/// may not read. The center shows that instead of a dead button.
enum DeliverableState { onDisk, missing, inaccessible }

DeliverableState deliverableState(String path) {
  try {
    final type = FileSystemEntity.typeSync(path, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      final parent = File(path).parent;
      if (!parent.existsSync()) return DeliverableState.missing;
      try {
        parent.listSync(followLinks: false);
      } on FileSystemException {
        return DeliverableState.inaccessible;
      }
      return DeliverableState.missing;
    }
    if (type == FileSystemEntityType.file) {
      try {
        File(path).openSync(mode: FileMode.read).closeSync();
      } on FileSystemException {
        return DeliverableState.inaccessible;
      }
    }
    return DeliverableState.onDisk;
  } on FileSystemException {
    return DeliverableState.inaccessible;
  }
}

/// Unified diff of [path] against the repository's HEAD, or null when the
/// file is untracked, unchanged, outside [projectDir]'s git work tree, or git
/// is unavailable. Strictly read-only: nothing is staged or modified, and the
/// output is bounded for display.
bool _insideGitWorkTree(String projectDir) {
  var dir = Directory(projectDir).absolute;
  for (var i = 0; i < 8; i++) {
    if (FileSystemEntity.typeSync('${dir.path}/.git', followLinks: true) != FileSystemEntityType.notFound) return true;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return false;
}

Future<String?> gitDiffForDeliverable(String path, String? projectDir, {int maxChars = 160 * 1024}) async {
  if (projectDir == null || projectDir.isEmpty) return null;
  if (!_insideGitWorkTree(projectDir)) return null;
  try {
    final top = await Process.run('git', ['-C', projectDir, 'rev-parse', '--show-toplevel']);
    if (top.exitCode != 0) return null;
    final root = '${top.stdout}'.trim();
    if (root.isEmpty) return null;
    // git reports the resolved path (/private/var/...) while the recorded
    // deliverable path may use the symlinked form (/var/...).
    String resolved(String p) {
      try {
        return File(p).resolveSymbolicLinksSync();
      } catch (_) {
        return p;
      }
    }

    final realPath = resolved(path);
    if (!realPath.startsWith('$root/')) return null;
    final result = await Process.run('git', ['-C', root, 'diff', '--no-color', '--', realPath]);
    if (result.exitCode != 0) return null;
    final text = '${result.stdout}';
    if (text.trim().isEmpty) return null;
    return text.length > maxChars ? '${text.substring(0, maxChars)}\n…' : text;
  } catch (_) {
    return null;
  }
}

/// JSON file storage for task records (`Application Support/.../mac_tasks.json`).
class MacTaskStore {
  MacTaskStore({Future<Directory> Function()? dir}) : _dir = dir ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _dir;

  Future<File> _file() async => File('${(await _dir()).path}/mac_tasks.json');

  Future<List<MacTaskRecord>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final raw = jsonDecode(await f.readAsString());
      if (raw is! List) return [];
      return [for (final item in raw) ?MacTaskRecord.fromJson(item)];
    } catch (_) {
      return [];
    }
  }

  Future<void> save(List<MacTaskRecord> records) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    // Keep the newest 100 records; the file is local to this Mac.
    final keep = records.length <= 100 ? records : records.sublist(records.length - 100);
    await f.writeAsString(jsonEncode(keep.map((r) => r.toJson()).toList()));
  }

  Future<void> clear() async {
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

final macTaskStoreProvider = Provider<MacTaskStore>((ref) => MacTaskStore());

class MacTaskRegistry extends Notifier<List<MacTaskRecord>> {
  final Map<String, Map<String, _FileStamp>> _baselines = {};
  // Tasks begun by this process. Restored records never settle from a new
  // turn, while a task interrupted by a disconnect here can still finish.
  final Set<String> _live = {};
  // A terminal outcome is settled once even when two events race.
  final Set<String> _settling = {};
  int _seq = 0;
  late Future<void> _ready;
  Future<void> get ready => _ready;
  Future<void> _writes = Future.value();

  @override
  List<MacTaskRecord> build() {
    _ready = _load();
    return const [];
  }

  Future<void> _load() async {
    final stored = await ref.read(macTaskStoreProvider).load();
    if (!ref.mounted || stored.isEmpty) return;
    // Keep any record created while loading.
    state = [...stored, ...state];
  }

  // A fast turn can end before its initial "running" write finishes.
  // Serialize snapshots so older writes cannot resurrect settled tasks.
  Future<void> _persist() {
    final store = ref.read(macTaskStoreProvider);
    final records = state;
    return _writes = _writes.then((_) async {
      try {
        await store.save(records);
      } catch (_) {}
    });
  }

  Future<String> begin({
    required String title,
    required String prompt,
    required MacTaskKind kind,
    String? sessionId,
    String? projectDir,
    String hostId = 'local',
    String hostLabel = '本机',
    bool remote = false,
    List<DeliveryCondition> conditions = const [],
  }) async {
    await _ready;
    final id = '${DateTime.now().microsecondsSinceEpoch}-${_seq++}';
    _live.add(id);
    if (!remote && projectDir != null) {
      final dir = Directory(projectDir);
      if (dir.existsSync()) _baselines[id] = snapshotDir(dir);
    }
    final startedAt = DateTime.now();
    final record = MacTaskRecord(
      id: id,
      kind: kind,
      title: title,
      prompt: prompt,
      startedAt: startedAt,
      lastActivityAt: startedAt,
      status: MacTaskStatus.running,
      sessionId: sessionId,
      hostId: hostId,
      hostLabel: hostLabel,
      projectDir: projectDir,
      remote: remote,
      conditions: conditions,
    );
    state = [...state, record];
    await _persist();
    return id;
  }

  void noteTurnEnded(String? sessionId, MacTaskOutcome outcome, {String? error}) {
    if (sessionId == null) return;
    // Restored, disconnected tasks belong to a previous process. A new
    // chat in the same session must not re-run their delivery checks; only a
    // task this process began may settle after a disconnect.
    final match = state.lastWhereOrNull(
      (r) => r.sessionId == sessionId && r.isActive && (r.status != MacTaskStatus.disconnected || _live.contains(r.id)),
    );
    if (match == null) return;
    unawaited(_finish(match.id, outcome, error: error));
  }

  /// The live stream for [sessionId] dropped: a task begun here is
  /// interrupted, not finished. Its baseline is kept so a reconnect can still
  /// verify it once the turn really ends.
  void markDisconnected(String? sessionId) {
    if (sessionId == null) return;
    _setActivity(sessionId, MacTaskStatus.disconnected);
  }

  /// What the live chat shows for a running task: running, waiting for an
  /// approval or waiting for an answer. Only tasks begun in this process move.
  void markActivity(String? sessionId, MacTaskStatus status) {
    if (sessionId == null) return;
    if (status != MacTaskStatus.running && status != MacTaskStatus.waitingApproval && status != MacTaskStatus.waitingInput) {
      return;
    }
    _setActivity(sessionId, status);
  }

  void _setActivity(String sessionId, MacTaskStatus status) {
    final next = <MacTaskRecord>[];
    var changed = false;
    final now = DateTime.now();
    for (final record in state) {
      if (record.sessionId == sessionId && record.isActive && _live.contains(record.id) && record.status != status) {
        next.add(record.copyWith(status: status, lastActivityAt: now));
        changed = true;
      } else {
        next.add(record);
      }
    }
    if (!changed) return;
    state = next;
    unawaited(_persist());
  }

  Future<void> _finish(String id, MacTaskOutcome outcome, {String? error}) async {
    if (!_settling.add(id)) return;
    try {
      final index = state.indexWhere((r) => r.id == id);
      if (index < 0) return;
      final record = state[index];
      if (!record.isActive) return;
      final endedAt = DateTime.now();
      _live.remove(id);
      if (outcome != MacTaskOutcome.completed) {
        _baselines.remove(id);
        state = [
          ...state.take(index),
          record.copyWith(
            status: outcome == MacTaskOutcome.cancelled ? MacTaskStatus.cancelled : MacTaskStatus.failed,
            endedAt: endedAt,
            lastActivityAt: endedAt,
            verified: false,
            error: error,
          ),
          ...state.skip(index + 1),
        ];
        await _persist();
        return;
      }
      final baseline = _baselines.remove(record.id) ?? const <String, _FileStamp>{};
      final result = await verifyTaskDelivery(
        projectDir: record.projectDir == null ? null : Directory(record.projectDir!),
        before: baseline,
        conditions: record.conditions,
        startedAt: record.startedAt,
        endedAt: endedAt,
        remote: record.remote,
      );
      final verified = result.verified;
      final updated = record.copyWith(
        status: verified ? MacTaskStatus.readyForReview : MacTaskStatus.completed,
        endedAt: endedAt,
        lastActivityAt: endedAt,
        verified: verified,
        checks: result.checks,
        deliverables: result.deliverables,
        error: error,
      );
      // The record may have been removed while verification was running.
      if (!ref.mounted) return;
      final now = state.indexWhere((r) => r.id == id);
      if (now < 0) return;
      state = [...state.take(now), updated, ...state.skip(now + 1)];
      if (verified && !record.remote) InsightsFeatureBus.report(InsightsFeature.deliverableVerified);
      await _persist();
    } finally {
      _settling.remove(id);
    }
  }

  Future<void> accept(String id) async {
    final index = state.indexWhere((r) => r.id == id);
    if (index < 0) return;
    final now = DateTime.now();
    state = [
      ...state.take(index),
      state[index].copyWith(status: MacTaskStatus.completed, acceptedAt: now, lastActivityAt: now),
      ...state.skip(index + 1),
    ];
    await _persist();
  }

  Future<void> remove(String id) async {
    _baselines.remove(id);
    _live.remove(id);
    state = state.where((r) => r.id != id).toList();
    await _persist();
  }

  Future<void> clearAll() async {
    _baselines.clear();
    _live.clear();
    state = const [];
    final store = ref.read(macTaskStoreProvider);
    await (_writes = _writes.then((_) => store.clear()));
  }
}

final macTaskRegistryProvider = NotifierProvider<MacTaskRegistry, List<MacTaskRecord>>(MacTaskRegistry.new);

extension _LastOrNull<E> on Iterable<E> {
  E? lastWhereOrNull(bool Function(E) test) {
    for (final e in toList().reversed) {
      if (test(e)) return e;
    }
    return null;
  }
}
