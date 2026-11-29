import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';

final class AndroidWaveSurface extends StatefulWidget {
  const AndroidWaveSurface({super.key, required this.playing});

  final bool playing;

  @override
  State<AndroidWaveSurface> createState() => _AndroidWaveSurfaceState();
}

final class _AndroidWaveSurfaceState extends State<AndroidWaveSurface>
    with TickerProviderStateMixin {
  late final _phase = AnimationController(vsync: this);
  late final _swell = AnimationController(vsync: this)
    ..addStatusListener(_stopWhenCalm);
  late final _painting = Listenable.merge([_phase, _swell]);
  Duration? _period;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(AndroidWaveSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing != oldWidget.playing) _syncMotion();
  }

  void _syncMotion() {
    final tokens = AppearanceTokens.of(context);
    final period = tokens.duration(context, 6400);
    if (period == Duration.zero || !TickerMode.valuesOf(context).enabled) {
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
      required Listenable repaint})
      : super(repaint: repaint);

  final ColorScheme colors;
  final Color accent;
  final Animation<double> phase, swell;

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
    final amplitude = swell.value * math.min(29, size.height * .085);
    const bands = 5;
    const samples = 64;
    for (var band = 0; band < bands; band++) {
      final baseline = size.height * (.34 + band * .103);
      final ridge = Path();
      final phaseOffset = angle * (band.isEven ? 1 : -1) + band * .86;
      for (var point = 0; point <= samples; point++) {
        final x = point / samples;
        final envelope = .48 + .5 * math.sin(math.pi * x);
        final motion = math.sin(x * 9.4 + phaseOffset) +
            .29 * math.sin(x * 20.8 - 2 * phaseOffset);
        final y = baseline + amplitude * envelope * motion * (1 - band * .095);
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
      final tint = Color.lerp(accent, colors.tertiary, band * .08)!;
      final waterRect =
          Rect.fromLTRB(0, baseline - amplitude * 1.5, size.width, size.height);
      canvas.drawPath(
          water,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tint.withValues(alpha: .14 + band * .045),
                tint.withValues(alpha: .055)
              ],
            ).createShader(waterRect));
      canvas.drawPath(
          ridge,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = band == 1 ? 1.9 : 1.1
            ..shader = LinearGradient(colors: [
              tint.withValues(alpha: .14),
              Color.lerp(tint, colors.onSurface, .38)!
                  .withValues(alpha: band == 1 ? .73 : .42),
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
