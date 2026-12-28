// 2027 New Year moment — a one-time, skippable 2.9 s greeting shown on the
// first normal launch on 1 January 2027 (local time).
//
// - Only on 2027-01-01 00:00:00–23:59:59 local time, at most once per day
//   (SharedPreferences flag), never for login-item/background launches.
// - It is an in-app overlay, not a route or a dialog: the engine keeps
//   initialising underneath and a click anywhere or Esc ends it at once.
// - Everything is drawn with Flutter (gradients, text, a small deterministic
//   particle painter): no video, no audio, no bundled assets. The animation
//   controller and timers are disposed when the moment ends; nothing runs
//   afterwards.
// - Respects the system "reduce motion" preference (static card, no particles
//   or rolling digits).
// - There is no user-facing test entry; tests inject the clock through
//   [newYearClockProvider].

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/l10n.dart';
import '../launch/launch_state.dart';
import '../macos/launch_context.dart';
import '../ui/shell/brand_mark.dart';
import '../ui/theme/theme.dart';

/// Injectable clock: production uses the local clock, tests pin a date.
final newYearClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Set once the moment has been shown on 2027-01-01.
const newYear2027ShownKey = 'newyear_2027_shown';

/// Local-time check: 1 January 2027, 00:00:00 through 23:59:59.
bool isNewYear2027(DateTime local) => local.year == 2027 && local.month == 1 && local.day == 1;

String _t(String en, String zh) => AppLocale.isEnglish ? en : zh;

/// Host: wraps the app content and draws the moment over it when due.
class NewYear2027Host extends ConsumerStatefulWidget {
  const NewYear2027Host({super.key, required this.child, this.minimumDelay = const Duration(milliseconds: 500)});

  final Widget child;

  /// Small pause after the first frame so the moment never races the first
  /// paint or the launch screen.
  final Duration minimumDelay;

  @override
  ConsumerState<NewYear2027Host> createState() => _NewYear2027HostState();
}

class _NewYear2027HostState extends ConsumerState<NewYear2027Host> {
  bool _show = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_maybePlay()));
  }

  Future<void> _maybePlay() async {
    if (_started) return;
    _started = true;
    if (!isNewYear2027(ref.read(newYearClockProvider)())) return;
    if (ref.read(openedAtLoginProvider)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(newYear2027ShownKey) == true) return;
    } catch (_) {}
    await Future<void>.delayed(widget.minimumDelay);
    if (!mounted) return;
    await _waitForLaunch();
    if (!mounted) return;
    if (!isNewYear2027(ref.read(newYearClockProvider)())) return;
    if (ref.read(openedAtLoginProvider)) return;
    if ((WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) != AppLifecycleState.resumed) return;
    // Remember before playing: quitting mid-animation must not replay it.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(newYear2027ShownKey, true);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _show = true);
  }

  /// The cold-start launch picture finishes first; bounded wait.
  Future<void> _waitForLaunch() async {
    for (var i = 0; i < 32; i++) {
      final launch = LaunchController.active.value;
      if (launch == null || launch.phase == LaunchPhase.leaving || launch.phase == LaunchPhase.gone) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
    }
  }

  void _finish() {
    if (mounted && _show) setState(() => _show = false);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_show)
          Positioned.fill(
            child: NewYear2027Moment(
              onDone: _finish,
              reducedMotion: MediaQuery.disableAnimationsOf(context),
            ),
          ),
      ],
    );
  }
}

/// The moment itself: a skippable full-window overlay.
class NewYear2027Moment extends StatefulWidget {
  const NewYear2027Moment({super.key, required this.onDone, this.reducedMotion = false});

  final VoidCallback onDone;

  /// System "reduce motion": static card, no rolling digits or particles.
  final bool reducedMotion;

  /// Total length of the animated moment.
  static const duration = Duration(milliseconds: 2900);

  /// How long the static (reduced motion) card stays up.
  static const staticDuration = Duration(milliseconds: 2400);

  @override
  State<NewYear2027Moment> createState() => _NewYear2027MomentState();
}

class _NewYear2027MomentState extends State<NewYear2027Moment> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Timer? _staticTimer;
  FocusNode? _focus;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    if (widget.reducedMotion) {
      _staticTimer = Timer(NewYear2027Moment.staticDuration, _finish);
    } else {
      _controller = AnimationController(vsync: this, duration: NewYear2027Moment.duration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) _finish();
        })
        ..forward();
    }
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    _staticTimer?.cancel();
    _staticTimer = null;
    _controller?.stop();
    widget.onDone();
  }

  @override
  void dispose() {
    _staticTimer?.cancel();
    _controller?.dispose();
    _focus?.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
      _finish();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final reduced = widget.reducedMotion;
    final focus = _focus ??= FocusNode(debugLabel: 'newyear2027');
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Semantics(
        container: true,
        liveRegion: true,
        label: _t('2027 New Year greeting. Click anywhere or press Escape to skip.', '2027 新年祝福。轻点任意处或按 Esc 跳过。'),
        child: GestureDetector(
          key: const ValueKey('newyear-2027-moment'),
          behavior: HitTestBehavior.opaque,
          onTap: _finish,
          child: reduced
              ? const _MomentScene(t: 1, reducedMotion: true)
              : AnimatedBuilder(
                  animation: _controller!,
                  builder: (context, _) {
                    final t = _controller!.value;
                    final fadeIn = Curves.easeOut.transform((t / 0.10).clamp(0.0, 1.0));
                    final fadeOut = 1 - Curves.easeIn.transform(((t - 0.88) / 0.12).clamp(0.0, 1.0));
                    return Opacity(opacity: (fadeIn * fadeOut).clamp(0.0, 1.0), child: _MomentScene(t: t, reducedMotion: false));
                  },
                ),
        ),
      ),
    );
  }
}

double _interval(double t, double start, double end) => ((t - start) / (end - start)).clamp(0.0, 1.0);

class _MomentScene extends StatelessWidget {
  const _MomentScene({required this.t, required this.reducedMotion});

  final double t;
  final bool reducedMotion;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final gold = dark ? const Color(0xFFFFD78A) : const Color(0xFFB0720F);
    final goldSoft = dark ? const Color(0xFFFFE9BE) : const Color(0xFFD9A34A);
    final ink = dark ? const Color(0xFFF6F3EC) : const Color(0xFF1C1B18);
    final muted = dark ? const Color(0xFFB9B4A8) : const Color(0xFF6B655A);
    final english = AppLocale.isEnglish;

    final brandIn = reducedMotion ? 1.0 : _interval(t, 0.04, 0.30);
    final yearIn = reducedMotion ? 1.0 : _interval(t, 0.02, 0.26);
    final roll = reducedMotion ? 1.0 : Curves.easeInOutCubic.transform(_interval(t, 0.30, 0.56));
    final glow = reducedMotion ? 0.55 : (math.sin(math.pi * _interval(t, 0.42, 0.86))).clamp(0.0, 1.0);
    final titleIn = reducedMotion ? 1.0 : _interval(t, 0.40, 0.66);
    final subIn = reducedMotion ? 1.0 : _interval(t, 0.50, 0.76);
    final hintIn = reducedMotion ? 1.0 : _interval(t, 0.72, 0.96);

    final yearStyle = AppType.tabular(
      TextStyle(fontSize: 96, height: 1.02, fontWeight: FontWeight.w300, letterSpacing: 2, color: ink),
    );

    // Material supplies the theme's text style: the overlay sits above the
    // Navigator (MaterialApp.builder), where no Scaffold provides one.
    return Material(
      type: MaterialType.transparency,
      child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0, -0.18),
          radius: 1.15,
          colors: dark
              ? const [Color(0xFF1C2438), Color(0xFF0C101B), Color(0xFF07090F)]
              : const [Color(0xFFFFFAF0), Color(0xFFF7F2E8), Color(0xFFEEE9DF)],
          stops: const [0, 0.55, 1],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Soft warm glow behind the year, peaking as the 7 lands.
          if (glow > 0.001)
            Center(
              child: FractionallySizedBox(
                widthFactor: 0.85,
                heightFactor: 0.5,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      colors: [gold.withValues(alpha: (dark ? 0.20 : 0.16) * glow), gold.withValues(alpha: 0)],
                    ),
                  ),
                ),
              ),
            ),
          if (!reducedMotion)
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(painter: _SparkPainter(t: t, gold: gold, accent: scheme.primary, dark: dark)),
              ),
            ),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Reveal(
                    t: brandIn,
                    dy: 8,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        BrandMark(size: 18, color: dark ? const Color(0xFFE9E4D8) : const Color(0xFF2A2823)),
                        const SizedBox(width: 8),
                        Text(
                          'DSH Go Mac',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: muted,
                            letterSpacing: 1.6,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 26),
                  _Reveal(
                    t: yearIn,
                    dy: 18,
                    child: ExcludeSemantics(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final d in ['2', '0', '2'])
                            SizedBox(
                              width: 60,
                              height: 100,
                              child: Center(
                                child: ShaderMask(
                                  blendMode: BlendMode.srcIn,
                                  shaderCallback: (rect) => LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [ink, dark ? const Color(0xFFCFC9BC) : const Color(0xFF3B3831)],
                                  ).createShader(rect),
                                  child: Text(d, style: yearStyle),
                                ),
                              ),
                            ),
                          SizedBox(
                            width: 60,
                            height: 100,
                            child: ClipRect(
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  if (roll < 1)
                                    Transform.translate(
                                      offset: Offset(0, -roll * 92),
                                      child: Opacity(
                                        opacity: (1 - roll * 1.6).clamp(0.0, 1.0),
                                        child: Text('6', style: yearStyle),
                                      ),
                                    ),
                                  if (roll > 0)
                                    Transform.translate(
                                      offset: Offset(0, (1 - roll) * 92),
                                      child: Opacity(
                                        opacity: (roll * 1.6 - 0.4).clamp(0.0, 1.0),
                                        child: ShaderMask(
                                          blendMode: BlendMode.srcIn,
                                          shaderCallback: (rect) => LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [goldSoft, gold, dark ? const Color(0xFFE39B2E) : const Color(0xFF8A5608)],
                                          ).createShader(rect),
                                          child: Text('7', style: yearStyle),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  _Reveal(
                    t: titleIn,
                    dy: 14,
                    child: Text(
                      english ? 'Happy New Year.' : '新年快乐，创造不止。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _Reveal(
                    t: subIn,
                    dy: 12,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          english ? 'Keep building. Keep exploring.' : '感谢你与 DSH Go Mac 一起走进新的一年。',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyLarge?.copyWith(color: muted, height: 1.5),
                        ),
                        if (english) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Thank you for stepping into the new year with DSH Go Mac.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(color: muted, height: 1.5),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 44),
                  _Reveal(
                    t: hintIn,
                    dy: 0,
                    child: Text(
                      _t('Click anywhere or press Esc to skip', '轻点任意处或按 Esc 跳过'),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted.withValues(alpha: 0.72)),
                    ),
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
}

/// Fade + small upward slide, driven by a 0..1 progress.
class _Reveal extends StatelessWidget {
  const _Reveal({required this.t, required this.dy, required this.child});

  final double t;
  final double dy;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final eased = Curves.easeOutCubic.transform(t.clamp(0.0, 1.0));
    return Opacity(
      opacity: eased,
      child: Transform.translate(offset: Offset(0, (1 - eased) * dy), child: child),
    );
  }
}

/// Deterministic golden burst: 48 sparks drifting out from behind the year
/// with a soft twinkle. No state, no allocations beyond the paints.
class _SparkPainter extends CustomPainter {
  const _SparkPainter({required this.t, required this.gold, required this.accent, required this.dark});

  final double t;
  final Color gold;
  final Color accent;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const start = 0.40;
    const end = 0.90;
    if (t <= start) return;
    final p = ((t - start) / (end - start)).clamp(0.0, 1.0);
    final rnd = math.Random(20270101);
    final origin = Offset(size.width / 2, size.height * 0.44);
    final span = size.shortestSide;
    for (var i = 0; i < 48; i++) {
      final angle = rnd.nextDouble() * math.pi * 2;
      final speed = 0.34 + rnd.nextDouble() * 0.92;
      final drift = rnd.nextDouble() * 22 - 11;
      final sizeJitter = 0.8 + rnd.nextDouble() * 1.6;
      final twinklePhase = rnd.nextDouble() * math.pi * 2;
      final radius = (dark ? 0.46 : 0.40) * span * speed * Curves.easeOutCubic.transform(p);
      final pos = origin +
          Offset(
            math.cos(angle) * radius,
            math.sin(angle) * radius * 0.72 + drift * p * p - 14 * p * (dark ? 1 : 0.6),
          );
      final life = (1 - p) * (0.55 + 0.45 * (1 - speed / 1.26));
      final twinkle = 0.62 + 0.38 * math.sin(t * 42 + twinklePhase);
      final alpha = (life * twinkle).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;
      final r = sizeJitter * (1 - p * 0.35);
      final base = i % 6 == 0 ? accent : gold;
      final color = base.withValues(alpha: alpha * (dark ? 0.92 : 0.78));
      canvas.drawCircle(pos, r * 2.8, Paint()..color = color.withValues(alpha: alpha * 0.16)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      canvas.drawCircle(pos, r, Paint()..color = color);
      if (i % 7 == 0) {
        final star = Path()
          ..moveTo(pos.dx, pos.dy - r * 3.4)
          ..lineTo(pos.dx + r * 0.72, pos.dy)
          ..lineTo(pos.dx, pos.dy + r * 3.4)
          ..lineTo(pos.dx - r * 0.72, pos.dy)
          ..close();
        canvas.drawPath(star, Paint()..color = color.withValues(alpha: alpha * 0.85));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SparkPainter old) => old.t != t || old.dark != dark || old.gold != gold || old.accent != accent;
}
