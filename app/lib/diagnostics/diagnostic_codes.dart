// Stable, privacy-preserving diagnostic codes and the throttle that keeps
// repeated failures from inflating DSH Insights.
//
// Only these fixed strings ever leave the device: no exception text, stack
// trace, file path, user name, prompt, reply, source, key, command or request
// parameter is part of a code or of the signal that carries it. Classification
// reads the error in memory and returns one enum value.

import 'dart:async';
import 'dart:io' show FileSystemException, HandshakeException, HttpException, SocketException;

import 'package:flutter/services.dart' show MissingPluginException, PlatformException;

/// Fixed error codes reported with `stability` events (wire name `diag_*`).
enum DiagnosticCode {
  runtimeArchMismatch('diag_runtime_arch_mismatch'),
  runtimeInstallFailed('diag_runtime_install_failed'),
  runtimeExtractionFailed('diag_runtime_extraction_failed'),
  runtimeChecksumMismatch('diag_runtime_checksum_mismatch'),
  runtimeDownloadFailed('diag_runtime_download_failed'),
  runtimeDiskSpace('diag_runtime_disk_space'),
  engineStartFailed('diag_engine_start_failed'),
  engineStartTimeout('diag_engine_start_timeout'),
  engineExitedEarly('diag_engine_exited_early'),
  engineExitedLate('diag_engine_exited_late'),
  bridgeConnectFailed('diag_bridge_connect_failed'),
  bridgeReconnectTimeout('diag_bridge_reconnect_timeout'),
  chatStreamInterrupted('diag_chat_stream_interrupted'),
  modelRequestFailed('diag_model_request_failed'),
  networkUnavailable('diag_network_unavailable'),
  storageWriteFailed('diag_storage_write_failed'),
  updateCheckFailed('diag_update_check_failed'),
  updateDownloadFailed('diag_update_download_failed'),
  updateInstallFailed('diag_update_install_failed'),
  platformChannelUnavailable('diag_platform_channel_unavailable'),
  nativeException('diag_native_exception'),
  flutterFrameworkException('diag_flutter_framework_exception'),
  dartUnhandledException('diag_dart_unhandled_exception'),
  unexpectedTermination('diag_unexpected_termination'),
  unknown('diag_unknown');

  const DiagnosticCode(this.wire);

  /// Wire name; the server accepts exactly this set.
  final String wire;

  static DiagnosticCode? fromWire(String wire) {
    for (final code in values) {
      if (code.wire == wire) return code;
    }
    return null;
  }
}

/// Classifies an in-memory error into one code. [flutter] marks errors from
/// `FlutterError.onError` (framework exceptions); [platform] marks errors
/// delivered by `PlatformDispatcher.onError` (unhandled asynchronous errors
/// unless they are channel exceptions).
DiagnosticCode diagnosticCodeFor(Object error, {required bool flutter, required bool platform}) {
  if (error is PlatformException) {
    final code = error.code;
    if (code == 'arch_mismatch') return DiagnosticCode.runtimeArchMismatch;
    if (code == 'install_failed' ||
        code == 'install_busy' ||
        code == 'reset_busy' ||
        code == 'keep_failed' ||
        code == 'not_installed') {
      return DiagnosticCode.runtimeInstallFailed;
    }
    if (code == 'replace_failed' || code.startsWith('update_')) return DiagnosticCode.updateInstallFailed;
    if (code.startsWith('native_') || code.startsWith('mac_')) return DiagnosticCode.nativeException;
    final message = '${error.message ?? ''} ${error.details ?? ''}'.toLowerCase();
    if (RegExp(r'socket|network|connection|timed out|timeout').hasMatch(message)) {
      return DiagnosticCode.networkUnavailable;
    }
    return DiagnosticCode.platformChannelUnavailable;
  }
  if (error is MissingPluginException) return DiagnosticCode.platformChannelUnavailable;
  if (error is SocketException || error is HttpException || error is HandshakeException) {
    return DiagnosticCode.networkUnavailable;
  }
  if (error is TimeoutException) return DiagnosticCode.networkUnavailable;
  if (error is FileSystemException) return DiagnosticCode.storageWriteFailed;
  if (flutter) return DiagnosticCode.flutterFrameworkException;
  if (platform) return DiagnosticCode.dartUnhandledException;
  return DiagnosticCode.unknown;
}

/// One code with the number of occurrences it stands for.
class DiagnosticSignal {
  const DiagnosticSignal(this.code, this.count);

  final DiagnosticCode code;
  final int count;
}

/// In-process bus from layers without a ProviderContainer to Insights. Only
/// fixed codes and counts cross it.
abstract final class InsightsDiagnosticBus {
  static final StreamController<DiagnosticSignal> _controller =
      StreamController<DiagnosticSignal>.broadcast(sync: false);

  static Stream<DiagnosticSignal> get stream => _controller.stream;

  static void report(DiagnosticCode code, {int count = 1}) {
    if (!_controller.isClosed && count > 0) _controller.add(DiagnosticSignal(code, count));
  }
}

class _CodeState {
  _CodeState(this.firstAt) : lastAt = firstAt, windowStart = firstAt;

  final DateTime firstAt;
  DateTime lastAt;
  DateTime windowStart;
  int pending = 0;
  int total = 0;
}

/// First occurrence, last occurrence and totals for one code (for the
/// in-app diagnostics view and tests; never sent as such).
class DiagnosticCodeStats {
  const DiagnosticCodeStats({
    required this.code,
    required this.firstAt,
    required this.lastAt,
    required this.total,
    required this.pending,
  });

  final DiagnosticCode code;
  final DateTime firstAt;
  final DateTime lastAt;
  final int total;

  /// Occurrences counted but not reported yet.
  final int pending;
}

/// Deduplicates and rate-limits repeated failures of the same code:
/// the first occurrence is reported at once, later ones inside [window] are
/// counted (bounded by [maxCount] per code) and reported as one count when the
/// window has passed — on the next occurrence or through [drain]. State is
/// bounded to [maxCodes] codes, so a tight error loop can neither grow the
/// queue nor flood the wire.
class DiagnosticThrottle {
  DiagnosticThrottle({
    this.window = const Duration(seconds: 60),
    this.maxCodes = 64,
    this.maxCount = 100000,
  });

  final Duration window;
  final int maxCodes;
  final int maxCount;

  final Map<DiagnosticCode, _CodeState> _states = {};
  int _suppressed = 0;
  int _reported = 0;

  /// Occurrences folded into a batch instead of a report of their own.
  int get suppressed => _suppressed;

  /// Occurrences handed out for reporting so far.
  int get reported => _reported;

  /// How many occurrences of [code] to report now (0 when held back).
  int record(DiagnosticCode code, DateTime now) {
    final state = _states[code];
    if (state == null) {
      if (_states.length >= maxCodes) _states.remove(_states.keys.first);
      // The first occurrence is reported at once; `pending` holds only repeats.
      _states[code] = _CodeState(now)..total = 1;
      return _emit(1);
    }
    if (state.total < maxCount) state.total += 1;
    state.lastAt = now;
    final elapsed = now.difference(state.windowStart);
    // A clock that moved backwards stays inside the window.
    if (elapsed.isNegative || elapsed < window) {
      if (state.pending < maxCount) state.pending += 1;
      _suppressed += 1;
      return 0;
    }
    final count = (state.pending + 1).clamp(0, maxCount);
    state.pending = 0;
    state.windowStart = now;
    return _emit(count);
  }

  /// Repeats held back so far whose window has passed. Each is reported once.
  List<DiagnosticSignal> drain(DateTime now) {
    final out = <DiagnosticSignal>[];
    for (final entry in _states.entries) {
      final state = entry.value;
      if (state.pending == 0) continue;
      final elapsed = now.difference(state.windowStart);
      if (elapsed.isNegative || elapsed < window) continue;
      final count = state.pending;
      state.pending = 0;
      state.windowStart = now;
      out.add(DiagnosticSignal(entry.key, _emit(count)));
    }
    return out;
  }

  DiagnosticCodeStats? statsFor(DiagnosticCode code) {
    final state = _states[code];
    if (state == null) return null;
    return DiagnosticCodeStats(
      code: code,
      firstAt: state.firstAt,
      lastAt: state.lastAt,
      total: state.total,
      pending: state.pending,
    );
  }

  /// Drops all held-back state (consent revoked).
  void clear() {
    _states.clear();
  }

  int _emit(int count) {
    _reported += count;
    return count;
  }
}
