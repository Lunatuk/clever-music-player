import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/track.dart';
import '../player/player_service.dart';
import 'android_wave_audio.dart';

final class AndroidWaveSurface extends StatefulWidget {
  const AndroidWaveSurface(
      {super.key, required this.playing, this.track, this.player});

  final bool playing;
  final Track? track;
  final PlayerService? player;

  @override
  State<AndroidWaveSurface> createState() => _AndroidWaveSurfaceState();
}

final class _AndroidWaveSurfaceState extends State<AndroidWaveSurface>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _phase = AnimationController(vsync: this);
  late final _swell = AnimationController(vsync: this)
    ..addStatusListener(_stopWhenCalm);
  late final _painting = Listenable.merge([_phase, _swell]);
  Duration? _period;
  final _audio = AndroidWaveAudio();
  late bool _foreground;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(AndroidWaveSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  void _syncMotion() {
    final tokens = AppearanceTokens.of(context);
    final period = tokens.duration(context, 6400);
    final visible = _foreground &&
        period != Duration.zero &&
        TickerMode.valuesOf(context).enabled;
    _audio.sync(widget.track, widget.player,
        enabled: visible && widget.playing);
    if (!visible) {
      _phase.stop();
      _swell.value = 0;
      _period = null;
      return;
    }
    final transition = tokens.duration(context, 320);
    if (widget.playing) {
      if (!_phase.isAnimating || _period != period) {
        _period = period;
        _phase.repeat(period: period);
      }
      if (_swell.value < 1) {
        _swell.animateTo(1, duration: transition, curve: Curves.easeOutCubic);
      }
    } else if (_swell.value > 0) {
      _swell.animateBack(0, duration: transition, curve: Curves.easeOutCubic);
    } else {
      _phase.stop();
    }
  }

  void _stopWhenCalm(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.playing) _phase.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _audio.dispose();
    _swell.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('android-wave-water'),
          painter: _WaterPainter(
              colors: Theme.of(context).colorScheme,
              accent: AppearanceTokens.of(context).accent,
              phase: _phase,
              swell: _swell,
              energy: () => _audio.level(_phase.lastElapsedDuration),
              repaint: _painting),
        ),
      );
}

final class _WaterPainter extends CustomPainter {
  _WaterPainter(
      {required this.colors,
      required this.accent,
      required this.phase,
      required this.swell,
      required this.energy,
      required Listenable repaint})
      : super(repaint: repaint);

  final ColorScheme colors;
  final Color accent;
  final Animation<double> phase, swell;
  final double Function() energy;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final atmosphere =
        Color.alphaBlend(accent.withValues(alpha: .18), colors.surface);
    canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(.56, -.45),
            radius: 1.2,
            colors: [atmosphere, colors.surfaceContainerLow, colors.surface],
            stops: const [0, .62, 1],
          ).createShader(rect));

    final angle = phase.value * math.pi * 2;
    final level = energy();
    final amplitude =
        swell.value * math.min(74, size.height * .125) * (.52 + level * .57);
    const bands = 10;
    const samples = 64;
    for (var band = 0; band < bands; band++) {
      final baseline = size.height * (.065 + band * .096);
      final ridge = Path();
      final phaseOffset = angle * (band.isEven ? 1 : -1) + band * .86;
      for (var point = 0; point <= samples; point++) {
        final x = point / samples;
        final envelope = .52 + .44 * math.sin(math.pi * x + band * .14);
        final motion = math.sin(x * (6.6 + band * .28) + phaseOffset) +
            (.22 + .12 * level) * math.sin(x * 20.8 - 2 * phaseOffset) +
            .08 * math.sin(x * 36.0 + 3 * phaseOffset);
        final y = baseline + amplitude * envelope * motion * (1 - band * .038);
        if (point == 0) {
          ridge.moveTo(0, y);
        } else {
          ridge.lineTo(x * size.width, y);
        }
      }
      final water = Path.from(ridge)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      final tint = Color.lerp(accent, colors.tertiary, band * .055)!;
      final waterRect =
          Rect.fromLTRB(0, baseline - amplitude * 1.5, size.width, size.height);
      canvas.drawPath(
          water,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tint.withValues(
                    alpha: .11 + band * .017 + level * .035 * swell.value),
                tint.withValues(alpha: .026)
              ],
            ).createShader(waterRect));
      canvas.drawPath(
          ridge,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = band.isEven ? 1.6 : .8
            ..shader = LinearGradient(colors: [
              tint.withValues(alpha: .14),
              Color.lerp(tint, colors.onSurface, .38)!
                  .withValues(alpha: band.isEven ? .66 : .33),
              tint.withValues(alpha: .27),
            ], stops: const [
              0,
              .58,
              1
            ]).createShader(rect));
    }
  }

  @override
  bool shouldRepaint(covariant _WaterPainter oldDelegate) =>
      oldDelegate.colors != colors ||
      oldDelegate.accent != accent ||
      oldDelegate.phase != phase ||
      oldDelegate.swell != swell;
}
