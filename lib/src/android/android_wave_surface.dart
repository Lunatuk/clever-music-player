import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/track.dart';
import '../player/player_service.dart';
import 'android_performance_diagnostics.dart';
import 'android_wave_audio.dart';

final class AndroidWaveSurface extends StatefulWidget {
  const AndroidWaveSurface(
      {super.key,
      required this.playing,
      this.track,
      this.player,
      this.performance});

  final bool playing;
  final Track? track;
  final PlayerService? player;
  final AndroidPerformanceDiagnostics? performance;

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
  late final _audio = AndroidWaveAudio(performance: widget.performance);
  late bool _foreground;
  _WaterPainter? _painter;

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
      if (_swell.isAnimating || _swell.value != 0) _swell.value = 0;
      _period = null;
      return;
    }
    final transition = tokens.duration(context, 320);
    if (widget.playing) {
      if (!_phase.isAnimating || _period != period) {
        _period = period;
        _phase.repeat(period: period);
      }
      if (_swell.value < 1 && _swell.status != AnimationStatus.forward) {
        _swell.animateTo(1, duration: transition, curve: Curves.easeOutCubic);
      }
    } else if (_swell.value > 0) {
      if (_swell.status != AnimationStatus.reverse) {
        _swell.animateBack(0, duration: transition, curve: Curves.easeOutCubic);
      }
    } else if (_swell.isAnimating) {
      _swell.value = 0;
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
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = AppearanceTokens.of(context).accent;
    var painter = _painter;
    if (painter == null ||
        painter.colors != colors ||
        painter.accent != accent) {
      painter = _painter = _WaterPainter(
        colors: colors,
        accent: accent,
        phase: _phase,
        swell: _swell,
        energy: () => _audio.level(_phase.lastElapsedDuration),
        repaint: _painting,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(.56, -.45),
                radius: 1.2,
                colors: [
                  Color.alphaBlend(
                      accent.withValues(alpha: .18), colors.surface),
                  colors.surfaceContainerLow,
                  colors.surface,
                ],
                stops: const [0, .62, 1],
              ),
            ),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            key: const ValueKey('android-wave-water'),
            painter: painter,
          ),
        ),
      ],
    );
  }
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
  static const _bands = 7;
  static const _columns = 49;
  static const _rows = 5;
  static const _verticesPerBand = _columns * _rows;
  static final _indices = _triangleIndices();
  final _positions = Float32List(_bands * _verticesPerBand * 2);
  late final _colors = _vertexColors();
  final _paint = Paint();
  double? _width;

  static Uint16List _triangleIndices() {
    final indices = Uint16List(_bands * (_columns - 1) * (_rows - 1) * 6);
    var offset = 0;
    for (var band = 0; band < _bands; band++) {
      for (var column = 0; column < _columns - 1; column++) {
        for (var row = 0; row < _rows - 1; row++) {
          final a = band * _verticesPerBand + column * _rows + row;
          final b = a + _rows;
          indices[offset++] = a;
          indices[offset++] = b;
          indices[offset++] = a + 1;
          indices[offset++] = b;
          indices[offset++] = b + 1;
          indices[offset++] = a + 1;
        }
      }
    }
    return indices;
  }

  Int32List _vertexColors() {
    final result = Int32List(_bands * _verticesPerBand);
    for (var band = 0; band < _bands; band++) {
      final tint = Color.lerp(accent, colors.tertiary, band * .075)!;
      final glow = Color.lerp(tint, colors.onSurface, .28)!;
      for (var column = 0; column < _columns; column++) {
        final x = column / (_columns - 1);
        final highlight = .34 + .66 * math.sin(math.pi * x);
        final vertex = band * _verticesPerBand + column * _rows;
        result[vertex] = glow.withValues(alpha: 0).toARGB32();
        result[vertex + 1] =
            glow.withValues(alpha: highlight * (.48 + band * .022)).toARGB32();
        result[vertex + 2] =
            tint.withValues(alpha: .09 + band * .013).toARGB32();
        result[vertex + 3] =
            tint.withValues(alpha: .085 + band * .011).toARGB32();
        result[vertex + 4] = tint.withValues(alpha: 0).toARGB32();
      }
    }
    return result;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    if (_width != size.width) {
      _width = size.width;
      for (var start = 0; start < _positions.length; start += _rows * 2) {
        final x = start ~/ (_rows * 2) % _columns / (_columns - 1) * size.width;
        for (var row = 0; row < _rows; row++) {
          _positions[start + row * 2] = x;
        }
      }
    }

    final angle = phase.value * math.pi * 2;
    final level = energy();
    final amplitude =
        swell.value * math.min(62, size.height * .095) * (.70 + level * .37);
    final depth = size.height * .13;
    for (var band = 0; band < _bands; band++) {
      final baseline = size.height * (.07 + band * .139);
      final phaseOffset = (band.isEven ? angle : -angle) + band * .91;
      final bandAmplitude = amplitude * (1 - band * .055);
      for (var column = 0; column < _columns; column++) {
        final x = column / (_columns - 1);
        final envelope = .61 + .33 * math.sin(math.pi * x + band * .16);
        final curve = math.sin(x * (6.4 + band * .30) + phaseOffset) +
            .23 * math.sin(x * 17.6 - 2 * phaseOffset);
        final y = baseline + bandAmplitude * envelope * curve;
        final start = (band * _verticesPerBand + column * _rows) * 2;
        _positions[start + 1] = y - 1.8;
        _positions[start + 3] = y;
        _positions[start + 5] = y + 2.6;
        _positions[start + 7] = y + 2.6 + depth * .16;
        _positions[start + 9] = y + 2.6 + depth;
      }
    }
    // One mesh draws the crests and their shallow fades without tessellating
    // gradient paths or painting their fills down to the bottom of the screen.
    final water = ui.Vertices.raw(ui.VertexMode.triangles, _positions,
        colors: _colors, indices: _indices);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawVertices(water, BlendMode.dst, _paint);
    canvas.restore();
    water.dispose();
  }

  @override
  bool shouldRepaint(covariant _WaterPainter oldDelegate) =>
      oldDelegate.colors != colors ||
      oldDelegate.accent != accent ||
      oldDelegate.phase != phase ||
      oldDelegate.swell != swell;
}
