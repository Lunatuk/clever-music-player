import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../diagnostics/diagnostics_service.dart';

/// Bounded opt-in capture. Frame samples stay in counters, never in the journal
/// individually. Pausing the app ends the foreground window instead of
/// counting screen-off time as a stall on the Dart isolate.
final class AndroidPerformanceDiagnostics extends ChangeNotifier {
  AndroidPerformanceDiagnostics(this.journal, {required this.activity});

  static const captureDuration = Duration(minutes: 10);
  static const _probeInterval = Duration(milliseconds: 250);
  static const _channel =
      MethodChannel('dev.lunatuk.clever_music_player/performance');
  final DiagnosticsService journal;
  final Map<DiagnosticField, Object?> Function() activity;
  final _clock = Stopwatch();
  Timer? _expiry, _probe;
  AppLifecycleListener? _lifecycle;
  bool _sampling = false, _devicePending = false;
  int _epoch = 0, _windowStart = 0, _lastProbe = 0;
  int screen = 0;
  int _frames = 0, _slowBuild = 0, _slowRaster = 0, _slowTotal = 0;
  int _buildMax = 0, _rasterMax = 0, _spanMax = 0, _stallMax = 0;
  int _waveReads = 0, _waveMisses = 0, _waveReadMax = 0;
  final _activitySeen = <DiagnosticField, Object?>{};

  bool get enabled => _expiry != null;

  void setEnabled(bool enabled) {
    if (enabled == this.enabled) return;
    if (enabled) {
      _clock
        ..reset()
        ..start();
      _epoch++;
      _expiry = Timer(captureDuration, () => setEnabled(false));
      _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
      final state = WidgetsBinding.instance.lifecycleState;
      _lifecycleChanged(state ?? AppLifecycleState.resumed);
      _record(DiagnosticEvent.androidPerformanceCapture,
          {DiagnosticField.captureActive: true});
    } else {
      _stop();
    }
    notifyListeners();
  }

  void _lifecycleChanged(AppLifecycleState state) {
    _record(DiagnosticEvent.androidPerformanceLifecycle,
        {DiagnosticField.lifecycleState: state.index});
    if (state == AppLifecycleState.resumed && !_sampling) {
      _sampling = true;
      _windowStart = _lastProbe = _clock.elapsedMicroseconds;
      SchedulerBinding.instance.addTimingsCallback(_framesReported);
      _probe = Timer.periodic(_probeInterval, (_) => _tick());
      _observeActivity();
    } else if (state != AppLifecycleState.resumed) {
      _pause();
    }
  }

  int get _frameBudget {
    final views = PlatformDispatcher.instance.views;
    final hz = views.isEmpty ? 60.0 : views.first.display.refreshRate;
    return (1000000 / (hz.isFinite && hz >= 20 ? hz : 60)).round();
  }

  void _framesReported(List<FrameTiming> timings) {
    if (!_sampling) return;
    final budget = _frameBudget;
    for (final timing in timings) {
      final build = timing.buildDuration.inMicroseconds;
      final raster = timing.rasterDuration.inMicroseconds;
      final span = timing.totalSpan.inMicroseconds;
      _frames++;
      if (build > budget) _slowBuild++;
      if (raster > budget) _slowRaster++;
      if (span > budget * 2) _slowTotal++;
      _buildMax = math.max(_buildMax, build);
      _rasterMax = math.max(_rasterMax, raster);
      _spanMax = math.max(_spanMax, span);
    }
  }

  void _observeActivity() {
    for (final entry in activity().entries) {
      if (entry.value is bool) {
        _activitySeen[entry.key] =
            _activitySeen[entry.key] == true || entry.value == true;
      } else {
        _activitySeen[entry.key] = entry.value;
      }
    }
  }

  void _tick() {
    final now = _clock.elapsedMicroseconds;
    _stallMax =
        math.max(_stallMax, now - _lastProbe - _probeInterval.inMicroseconds);
    _lastProbe = now;
    _observeActivity();
    if (now - _windowStart >= 5000000) {
      flushWindow();
      unawaited(_readDevice());
    }
  }

  void waveRead(Duration elapsed, {required bool usable}) {
    if (!_sampling) return;
    _waveReads++;
    if (!usable) _waveMisses++;
    _waveReadMax = math.max(_waveReadMax, elapsed.inMicroseconds);
  }

  void flushWindow() {
    if (!_sampling) return;
    final now = _clock.elapsedMicroseconds;
    if (now <= _windowStart && _frames == 0) return;
    _observeActivity();
    _record(DiagnosticEvent.androidPerformanceWindow, {
      ..._activitySeen,
      DiagnosticField.durationMs: (now - _windowStart) ~/ 1000,
      DiagnosticField.screen: screen,
      DiagnosticField.frameBudgetUs: _frameBudget,
      DiagnosticField.frameCount: _frames,
      DiagnosticField.slowBuildFrames: _slowBuild,
      DiagnosticField.slowRasterFrames: _slowRaster,
      DiagnosticField.longSpanFrames: _slowTotal,
      DiagnosticField.maxBuildUs: _buildMax,
      DiagnosticField.maxRasterUs: _rasterMax,
      DiagnosticField.maxSpanUs: _spanMax,
      DiagnosticField.maxIsolateDelayUs: _stallMax,
      DiagnosticField.waveReads: _waveReads,
      DiagnosticField.waveReadMisses: _waveMisses,
      DiagnosticField.maxWaveReadUs: _waveReadMax,
      DiagnosticField.processRssMiB: ProcessInfo.currentRss ~/ (1024 * 1024),
    });
    _windowStart = now;
    _frames = _slowBuild = _slowRaster = _slowTotal = 0;
    _buildMax = _rasterMax = _spanMax = _stallMax = 0;
    _waveReads = _waveMisses = _waveReadMax = 0;
    _activitySeen.clear();
  }

  Future<void> _readDevice() async {
    if (_devicePending) return;
    _devicePending = true;
    final epoch = _epoch;
    try {
      final device = await _channel.invokeMapMethod<String, Object?>('state');
      if (device == null || !_sampling || epoch != _epoch) return;
      _record(DiagnosticEvent.androidPerformanceDevice, {
        DiagnosticField.availableMemoryMiB: device['availableMiB'],
        DiagnosticField.lowMemory: device['lowMemory'],
        DiagnosticField.thermalState: device['thermal'],
        DiagnosticField.powerSave: device['powerSave'],
      });
    } on MissingPluginException {
      // Frame timings remain available in a host test.
    } on PlatformException {
      // Device snapshots are optional during a lifecycle change.
    } finally {
      _devicePending = false;
    }
  }

  void _record(DiagnosticEvent event, Map<DiagnosticField, Object?> fields) =>
      journal.record(event, fields: {
        DiagnosticField.captureElapsedMs: _clock.elapsedMilliseconds,
        ...fields,
      });

  void _pause() {
    if (!_sampling) return;
    flushWindow();
    _sampling = false;
    SchedulerBinding.instance.removeTimingsCallback(_framesReported);
    _probe?.cancel();
    _probe = null;
  }

  void _stop() {
    if (!enabled) return;
    _pause();
    _lifecycle?.dispose();
    _lifecycle = null;
    _expiry?.cancel();
    _expiry = null;
    _record(DiagnosticEvent.androidPerformanceCapture,
        {DiagnosticField.captureActive: false});
    _clock.stop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}
