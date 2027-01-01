// Stage timing for the launch path. Off unless DSH_GO_STARTUP_TRACE=1: with it
// every mark prints one `[dsh-startup] +<ms> <stage>` line to stdout, which the
// perf scripts read. Marks are cheap (a Stopwatch read and one print) and are
// never sent anywhere.

import 'dart:io' show Platform, stdout;

abstract final class StartupMarks {
  static final Stopwatch _clock = Stopwatch()..start();
  static bool enabled = Platform.environment['DSH_GO_STARTUP_TRACE'] == '1';
  static String _last = '';

  static int get elapsedMs => _clock.elapsedMilliseconds;

  /// Records [stage] once; a repeated name in a row is ignored.
  static void mark(String stage) {
    if (!enabled || stage == _last) return;
    _last = stage;
    stdout.writeln('[dsh-startup] +${_clock.elapsedMilliseconds}ms $stage');
  }

  /// Starts a new sequence from zero (tests).
  static void restartForTest({bool? on}) {
    if (on != null) enabled = on;
    _clock
      ..reset()
      ..start();
    _last = '';
  }
}
