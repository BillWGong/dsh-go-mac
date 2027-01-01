// DSH Insights controller: consent, identity, local queue, transport and
// deletion. Independent of the upstream usage statistics in every way
// (preferences keys, install id, queue, server).
//
// Default off. Nothing is collected, queued or sent until the person joins;
// revoking stops sending at once and clears the queue.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../diagnostics/app_error_log.dart' show appErrorLog;
import '../diagnostics/diagnostic_codes.dart';
import 'insights_config.dart';
import 'insights_models.dart';
import 'insights_queue.dart';
import 'insights_transport.dart';

enum InsightsConsent { undecided, denied, granted }

enum InsightsDeleteStatus { none, pending, failed }

class InsightsState {
  const InsightsState({
    this.loaded = false,
    this.consent = InsightsConsent.undecided,
    this.hasIdentity = false,
    this.deleteStatus = InsightsDeleteStatus.none,
    this.pendingDays = 0,
    this.pendingEvents = 0,
    this.lastSentAt,
    this.sending = false,
    this.lastError,
  });

  final bool loaded;
  final InsightsConsent consent;
  final bool hasIdentity;
  final InsightsDeleteStatus deleteStatus;
  final int pendingDays;
  final int pendingEvents;
  final DateTime? lastSentAt;
  final bool sending;
  final String? lastError;

  bool get enrolled => loaded && consent == InsightsConsent.granted;

  InsightsState copyWith({
    bool? loaded,
    InsightsConsent? consent,
    bool? hasIdentity,
    InsightsDeleteStatus? deleteStatus,
    int? pendingDays,
    int? pendingEvents,
    DateTime? lastSentAt,
    bool? sending,
    String? lastError,
    bool clearError = false,
  }) => InsightsState(
    loaded: loaded ?? this.loaded,
    consent: consent ?? this.consent,
    hasIdentity: hasIdentity ?? this.hasIdentity,
    deleteStatus: deleteStatus ?? this.deleteStatus,
    pendingDays: pendingDays ?? this.pendingDays,
    pendingEvents: pendingEvents ?? this.pendingEvents,
    lastSentAt: lastSentAt ?? this.lastSentAt,
    sending: sending ?? this.sending,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );
}

/// One queued metric row, for the in-app "what is stored" view.
class InsightsQueuedItem {
  const InsightsQueuedItem({required this.day, required this.kind, required this.name, required this.count});

  final String day;
  final String kind;
  final String name;
  final int count;
}

// Seams for tests.
final insightsClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
final insightsTransportProvider = Provider<InsightsTransport>((ref) => const IoInsightsTransport());
final insightsOriginProvider = Provider<Uri>((ref) => insightsOrigin);
final insightsPlatformProvider = Provider<InsightsPlatformFacts Function()>((ref) => InsightsPlatformFacts.current);
final insightsResumesProvider = Provider<void Function() Function(void Function())>(
  (ref) => (onResume) => AppLifecycleListener(onResume: onResume).dispose,
);

class InsightsController extends Notifier<InsightsState> {
  static const consentKey = 'insights.consent.v1';
  static const privacyKey = 'insights.privacy_version';
  static const installIdKey = 'insights.install_id';
  static const deleteTokenKey = 'insights.delete_token';
  static const queueKey = 'insights.queue.v1';
  static const lastRunVersionKey = 'insights.last_run_version';
  static const deletePendingKey = 'insights.delete_pending';
  static const sessionOpenKey = 'insights.session_open';

  /// 原生层在系统注销 / 重启 / 关机放行退出前写入（AppDelegate，UserDefaults 的
  /// `flutter.` 前缀键）：这种退出不是应用异常，下一次启动不计 abnormal_exit。
  static const systemQuitKey = 'dsh_pending_system_quit';

  static const flushDebounce = Duration(seconds: 6);
  static const minRetry = Duration(minutes: 30);
  static const maxRetry = Duration(hours: 24);

  InsightsQueue _queue = InsightsQueue();
  Future<void> _loaded = Future.value();
  bool _started = false;
  bool _sessionRecorded = false;
  bool _cleanExitRecorded = false;
  bool _deleteInFlight = false;
  int _epoch = 0;
  String? _installId;
  String? _deleteToken;
  String _acceptedPrivacy = '';
  DateTime? _lastSentAt;
  Timer? _periodic;
  Timer? _flushTimer;
  Timer? _retryTimer;
  Future<void>? _flushing;
  StreamSubscription<InsightsErrorCategory>? _errors;
  StreamSubscription<DiagnosticSignal>? _diagnostics;
  StreamSubscription<InsightsFeature>? _features;
  void Function()? _disposeResume;
  Future<void> _writes = Future.value();
  DateTime Function() _clock = DateTime.now;

  Future<void> get ready => _loaded;

  DateTime _now() => _clock();
  String get _day => insightsUtcDay(_now());
  InsightsPlatformFacts get _platform => ref.read(insightsPlatformProvider)();

  @override
  InsightsState build() {
    _clock = ref.read(insightsClockProvider);
    _loaded = _load();
    ref.onDispose(() {
      _epoch += 1;
      _periodic?.cancel();
      _flushTimer?.cancel();
      _retryTimer?.cancel();
      unawaited(_errors?.cancel());
      unawaited(_diagnostics?.cancel());
      unawaited(_features?.cancel());
      _disposeResume?.call();
      _disposeResume = null;
    });
    return const InsightsState();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final consentRaw = prefs.getString(consentKey);
      var consent = switch (consentRaw) {
        'granted' => InsightsConsent.granted,
        'denied' => InsightsConsent.denied,
        _ => InsightsConsent.undecided,
      };
      _acceptedPrivacy = prefs.getString(privacyKey) ?? '';
      _installId = prefs.getString(installIdKey);
      _deleteToken = prefs.getString(deleteTokenKey);
      _queue = InsightsQueue.decode(prefs.getString(queueKey));
      final lastSent = prefs.getInt('insights.last_sent_at');
      _lastSentAt = lastSent == null ? null : DateTime.fromMillisecondsSinceEpoch(lastSent, isUtc: true);
      // A newer privacy notice needs a fresh, explicit opt-in before sending.
      if (consent == InsightsConsent.granted && _acceptedPrivacy != insightsPrivacyVersion) {
        consent = InsightsConsent.undecided;
      }
      // 默认关闭：新安装与从未做过选择的用户保持「未开启」，不生成标识、不收集、不发送；
      // 只有用户在设置里明确开启（enable）后才开始统计。明确关闭过（denied）或需要重新
      // 确认新隐私版本的保持关闭；可在设置中随时开启、关闭或删除数据。
      if (ref.mounted) {
        state = InsightsState(
          loaded: true,
          consent: consent,
          hasIdentity: _hasIdentity,
          deleteStatus: prefs.getBool(deletePendingKey) == true ? InsightsDeleteStatus.pending : InsightsDeleteStatus.none,
          pendingDays: _queue.days.length,
          pendingEvents: _queue.eventCount,
          lastSentAt: _lastSentAt,
        );
      }
    } catch (_) {
      if (ref.mounted) state = const InsightsState(loaded: true);
    }
  }

  bool get _hasIdentity {
    final id = _installId;
    final token = _deleteToken;
    return id != null && id.isNotEmpty && token != null && token.isNotEmpty;
  }

  Future<void> _write(Future<void> Function(SharedPreferences prefs) body) => _writes = _writes.then((_) async {
    try {
      await body(await SharedPreferences.getInstance());
    } catch (_) {
      // Storage unavailable: keep the in-memory state for this run.
    }
  });

  Future<void> _persistQueue() {
    final snapshot = _queue.encode();
    return _write((prefs) async {
      if (snapshot == InsightsQueue().encode()) {
        await prefs.remove(queueKey);
      } else {
        await prefs.setString(queueKey, snapshot);
      }
    });
  }

  void _syncState({InsightsConsent? consent, bool? hasIdentity, InsightsDeleteStatus? deleteStatus}) {
    if (!ref.mounted) return;
    state = state.copyWith(
      consent: consent,
      hasIdentity: hasIdentity,
      deleteStatus: deleteStatus,
      pendingDays: _queue.days.length,
      pendingEvents: _queue.eventCount,
      lastSentAt: _lastSentAt,
    );
  }

  String _newId(int bytes) {
    final random = Random.secure();
    final data = List<int>.generate(bytes, (_) => random.nextInt(256));
    return base64Url.encode(data).replaceAll('=', '');
  }

  /// Called once from app startup. Registers lifecycle hooks; starts sending
  /// only when the person already joined.
  Future<void> start() async {
    await _loaded;
    if (!ref.mounted || _started) return;
    _started = true;
    _errors ??= InsightsErrorBus.stream.listen(recordErrorCategory);
    _diagnostics ??= InsightsDiagnosticBus.stream.listen(recordDiagnostic);
    _features ??= InsightsFeatureBus.stream.listen(recordFeature);
    _disposeResume ??= ref.read(insightsResumesProvider)(() => unawaited(appForeground()));
    // Widget tests never wait for this timer; skip it so their tree can be torn down cleanly.
    if (Platform.environment['FLUTTER_TEST'] != 'true') {
      _periodic ??= Timer.periodic(const Duration(minutes: 10), (_) => unawaited(flush()));
    }
    if (state.enrolled) await appForeground();
  }

  /// App came to the front (or just started while enrolled).
  Future<void> appForeground() async {
    await _loaded;
    if (!ref.mounted || state.consent != InsightsConsent.granted || state.deleteStatus != InsightsDeleteStatus.none) {
      return;
    }
    if (!_hasIdentity) return;
    final platform = _platform;
    if (!_sessionRecorded) {
      _sessionRecorded = true;
      await _noteLaunch(platform);
    }
    _queue.recordActive(
      day: _day,
      version: platform.appVersion,
      macos: platform.macos,
      arch: platform.arch,
      hardwareArch: platform.hardwareArch,
      processArch: platform.processArch,
      translation: platform.translation,
    );
    _queue.prune(_day);
    _syncState();
    await _persistQueue();
    await flush(force: true);
  }

  Future<void> _noteLaunch(InsightsPlatformFacts platform) async {
    // New app version started successfully: the only real "upgraded" signal.
    var abnormalExit = false;
    var systemQuitExit = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final previous = prefs.getString(lastRunVersionKey);
      if (previous != null && previous != platform.appVersion && _versionNewer(platform.appVersion, previous)) {
        _queue.recordUpdate(_day, platform.appVersion, InsightsUpdateStage.upgraded, platform.appVersion);
      }
      // A still-open session marker from the previous process means it ended
      // without going through the normal exit path — unless the native layer
      // let a system logout / restart / shutdown through (it cannot wait for
      // Dart's clean-exit callback). Force quits and crashes look the same from
      // here, so both stay in abnormal_exit rather than being called crashes.
      final wasOpen = prefs.getBool(sessionOpenKey) == true;
      final systemQuit = prefs.getBool(systemQuitKey) == true;
      abnormalExit = wasOpen && !systemQuit;
      systemQuitExit = wasOpen && systemQuit;
      if (systemQuit) await prefs.remove(systemQuitKey);
      await prefs.setString(lastRunVersionKey, platform.appVersion);
      await prefs.setBool(sessionOpenKey, true);
    } catch (_) {}
    _queue.recordStabilityName(_day, platform.appVersion, 'session_start');
    if (systemQuitExit) _queue.recordStabilityName(_day, platform.appVersion, 'system_quit');
    if (abnormalExit) _queue.recordStabilityName(_day, platform.appVersion, 'abnormal_exit');
  }

  static bool _versionNewer(String current, String previous) {
    List<int> parts(String v) => RegExp(r'^(\d+)\.(\d+)\.(\d+)')
        .firstMatch(v)
        ?.groups([1, 2, 3])
        .map((g) => int.tryParse(g ?? '') ?? 0)
        .toList() ??
        const [0, 0, 0];
    final a = parts(current);
    final b = parts(previous);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  /// The person joined DSH Insights (explicit opt-in).
  Future<void> enable() async {
    await _loaded;
    if (!ref.mounted || state.consent == InsightsConsent.granted) return;
    _epoch += 1;
    if (!_hasIdentity) {
      _installId = _newId(16);
      _deleteToken = _newId(32);
    }
    _acceptedPrivacy = insightsPrivacyVersion;
    _sessionRecorded = false;
    _syncState(consent: InsightsConsent.granted, hasIdentity: true);
    await _write((prefs) async {
      await prefs.setString(consentKey, 'granted');
      await prefs.setString(privacyKey, insightsPrivacyVersion);
      await prefs.setString(installIdKey, _installId!);
      await prefs.setString(deleteTokenKey, _deleteToken!);
      await prefs.remove(lastRunVersionKey);
    });
    await appForeground();
  }

  /// Revoked: stop at once, drop queued data. The delete credential is kept
  /// only so the person can still erase server-side data.
  Future<void> disable() async {
    await _loaded;
    _epoch += 1;
    _sessionRecorded = false;
    _flushTimer?.cancel();
    _retryTimer?.cancel();
    _queue = InsightsQueue();
    appErrorLog.clearDiagnostics();
    _syncState(consent: InsightsConsent.denied, deleteStatus: state.deleteStatus);
    await _write((prefs) async {
      await prefs.setString(consentKey, 'denied');
      await prefs.remove(privacyKey);
      await prefs.remove(queueKey);
      await prefs.remove(lastRunVersionKey);
    });
  }

  /// Erase everything held for this install, locally and on the server, using
  /// the independent delete credential. Failure stays visible and retryable.
  Future<void> deleteData() async {
    await _loaded;
    if (_deleteInFlight) return;
    _deleteInFlight = true;
    _epoch += 1;
    _flushTimer?.cancel();
    _retryTimer?.cancel();
    _syncState(deleteStatus: InsightsDeleteStatus.pending);
    final id = _installId;
    final token = _deleteToken;
    if (id == null || token == null) {
      await _clearLocalIdentity();
      await _write((prefs) => prefs.setString(consentKey, 'denied'));
      _deleteInFlight = false;
      _syncState(consent: InsightsConsent.denied, hasIdentity: false, deleteStatus: InsightsDeleteStatus.none);
      return;
    }
    try {
      final origin = ref.read(insightsOriginProvider);
      final status = await ref.read(insightsTransportProvider).deleteJson(
        insightsInstallUrl(origin),
        jsonEncode({'installId': id, 'deleteToken': token}),
      );
      if (!ref.mounted) return;
      if (status == 200) {
        await _clearLocalIdentity();
        _queue = InsightsQueue();
        appErrorLog.clearDiagnostics();
        _sessionRecorded = false;
        // Deleted data stays off until the person opts in again (never resurrected on next launch).
        await _write((prefs) => prefs.setString(consentKey, 'denied'));
        _syncState(consent: InsightsConsent.denied, hasIdentity: false, deleteStatus: InsightsDeleteStatus.none);
      } else {
        await _write((prefs) => prefs.setBool(deletePendingKey, true));
        _syncState(deleteStatus: InsightsDeleteStatus.failed);
      }
    } catch (_) {
      if (!ref.mounted) return;
      await _write((prefs) => prefs.setBool(deletePendingKey, true));
      _syncState(deleteStatus: InsightsDeleteStatus.failed);
    } finally {
      _deleteInFlight = false;
    }
  }

  Future<void> _clearLocalIdentity() async {
    _installId = null;
    _deleteToken = null;
    await _write((prefs) async {
      for (final key in [installIdKey, deleteTokenKey, queueKey, deletePendingKey, lastRunVersionKey, privacyKey, consentKey]) {
        await prefs.remove(key);
      }
    });
  }

  void _record(void Function(InsightsQueue queue, String day, String version) change) {
    if (!ref.mounted || state.consent != InsightsConsent.granted) return;
    if (state.deleteStatus != InsightsDeleteStatus.none) return;
    final version = _platform.appVersion;
    change(_queue, _day, version);
    _queue.prune(_day);
    _syncState();
    unawaited(_persistQueue());
    _scheduleFlush();
  }

  void recordModel(String? provider, String? model) {
    if (!state.enrolled) return;
    final category = insightsModelCategory(provider, model);
    _record((queue, day, version) => queue.recordModel(day, version, category));
  }

  void recordFeature(InsightsFeature feature, {int count = 1}) {
    if (!state.enrolled || count < 1 || _queue.hasMilestone(feature)) return;
    _record((queue, day, version) => queue.recordFeature(day, version, feature, count: count));
  }

  void recordUpdate(InsightsUpdateStage stage, String targetVersion) {
    if (!state.enrolled) return;
    if (!RegExp(r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$').hasMatch(targetVersion)) return;
    _record((queue, day, version) => queue.recordUpdate(day, version, stage, targetVersion));
  }

  void recordErrorCategory(InsightsErrorCategory category) {
    if (!state.enrolled) return;
    _record((queue, day, version) => queue.recordStability(day, version, category));
  }

  /// A fixed diagnostic code with how many occurrences it stands for.
  void recordDiagnostic(DiagnosticSignal signal) {
    if (!state.enrolled || signal.count < 1) return;
    _record((queue, day, version) => queue.recordDiagnostic(day, version, signal.code, count: signal.count));
  }

  /// Normal app exit: clear the session marker so the next launch is not
  /// counted as an abnormal exit, and record the clean exit once.
  Future<void> recordCleanExit() async {
    if (!ref.mounted) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(sessionOpenKey, false);
    } catch (_) {}
    if (!state.enrolled || _cleanExitRecorded) return;
    _cleanExitRecorded = true;
    _record((queue, day, version) => queue.recordStabilityName(day, version, 'clean_exit'));
    await flush(force: true);
  }

  void _scheduleFlush() {
    if (_flushTimer != null || state.consent != InsightsConsent.granted) return;
    _flushTimer = Timer(flushDebounce, () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  Duration _retryDelay() {
    final exponent = _queue.failures.clamp(0, 8);
    final delay = minRetry * (1 << exponent);
    return delay > maxRetry ? maxRetry : delay;
  }

  /// Sends dirty days oldest first, one batch each. Failures back off
  /// exponentially; a 400/403 batch is dropped rather than retried forever.
  Future<void> flush({bool force = false}) => _flushing ??= _flush(force: force).whenComplete(() => _flushing = null);

  Future<void> _flush({required bool force}) async {
    await _loaded;
    if (!ref.mounted || state.consent != InsightsConsent.granted) return;
    if (!_hasIdentity || state.deleteStatus != InsightsDeleteStatus.none) return;
    // Repeats folded inside the error throttle window are reported as counts.
    appErrorLog.flushDiagnostics();
    await Future<void>.value();
    final days = _queue.dirtyDays();
    if (days.isEmpty) return;
    final now = _now();
    final last = _queue.lastAttemptAt;
    if (!force && last != null && now.difference(last) < _retryDelay()) return;
    final epoch = _epoch;
    bool current() => ref.mounted && epoch == _epoch && state.consent == InsightsConsent.granted;
    if (!current()) return;
    final origin = ref.read(insightsOriginProvider);
    final transport = ref.read(insightsTransportProvider);
    final platform = _platform;
    state = state.copyWith(sending: true, clearError: true);
    var failed = false;
    for (final day in days) {
      if (!current()) return;
      final entry = _queue.days[day];
      if (entry == null || !entry.dirty) continue;
      final revision = entry.revision;
      final payload = _queue.batchFor(
        day,
        installId: _installId!,
        deleteToken: _deleteToken!,
        appVersion: platform.appVersion,
        privacyVersion: insightsPrivacyVersion,
      );
      int? status;
      try {
        status = await transport.postJson(insightsBatchUrl(origin), jsonEncode(payload));
      } on Object {
        status = null;
      }
      if (!current()) return;
      if (status == 200) {
        _queue.markSent(day, revision: revision);
        _queue.failures = 0;
        _queue.lastAttemptAt = now;
        _lastSentAt = now;
        await _persistQueue();
        await _write((prefs) => prefs.setInt('insights.last_sent_at', now.millisecondsSinceEpoch));
      } else if (status == 400 || status == 403 || status == 413) {
        // Refused by schema/token: drop this batch instead of retrying forever.
        _queue.markSent(day, revision: revision);
        _queue.failures = 0;
        _queue.lastAttemptAt = now;
        await _persistQueue();
      } else {
        failed = true;
        _queue.failures += 1;
        _queue.lastAttemptAt = now;
        await _persistQueue();
        break;
      }
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      sending: false,
      pendingDays: _queue.days.length,
      pendingEvents: _queue.eventCount,
      lastSentAt: _lastSentAt,
      lastError: failed ? 'network_unavailable' : null,
      clearError: !failed,
    );
    if (failed) {
      _retryTimer?.cancel();
      final delay = _retryDelay();
      _retryTimer = Timer(delay > const Duration(hours: 1) ? const Duration(hours: 1) : delay, () {
        unawaited(flush());
      });
    }
  }

  /// Everything currently stored locally for Insights, for the in-app view.
  List<InsightsQueuedItem> queuedItems() {
    final out = <InsightsQueuedItem>[];
    final days = _queue.days.keys.toList()..sort();
    for (final day in days) {
      final entry = _queue.days[day]!;
      if (entry.active) out.add(InsightsQueuedItem(day: day, kind: 'app_open', name: entry.version, count: 1));
      for (final event in entry.events.values) {
        out.add(InsightsQueuedItem(day: day, kind: event.type, name: event.name, count: event.count));
      }
    }
    return out;
  }
}

final insightsProvider = NotifierProvider<InsightsController, InsightsState>(InsightsController.new);
