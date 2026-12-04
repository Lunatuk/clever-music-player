import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../domain/models/track.dart';
import '../player/player_service.dart';
import 'android_performance_diagnostics.dart';

/// Keeps at most two short envelopes for the active local track.
final class AndroidWaveAudio {
  AndroidWaveAudio({this.performance});
  final AndroidPerformanceDiagnostics? performance;
  static const _channel =
      MethodChannel('dev.lunatuk.clever_music_player/wave_levels');
  static const _windowMs = 6000, _binMs = 50, _maxBins = 128;
  static int _id = 0;
  final _windows = <int, Uint8List>{};
  Timer? _timer;
  PlayerService? _player;
  (String, int?, DateTime?)? _source;
  int? _pending, _attempt;
  int _retries = 0;
  final _waited = Stopwatch();
  static const _idleLevel = .13;
  double _level = _idleLevel;
  Duration? _lastFrame;
  int? _sampleUs;
  int _sampleFrameUs = 0;
  double _visualPositionUs = 0;
  bool _advancing = false;

  void sync(Track? track, PlayerService? player, {required bool enabled}) {
    final source = track == null || !track.filePath.startsWith('content://')
        ? null
        : (track.filePath, track.fileSizeBytes, track.modifiedAt);
    if (source != _source) {
      _stop();
      _windows.clear();
      _source = source;
    }
    _player = player;
    if (!enabled || source == null || player == null) {
      _stop();
    } else if (_timer == null) {
      _timer =
          Timer.periodic(const Duration(milliseconds: 140), (_) => _poll());
      _poll();
    }
  }

  double level(Duration? elapsed) {
    final player = _player;
    if (elapsed == null || player == null || _timer == null) return _level;
    final frame = _lastFrame;
    _lastFrame = elapsed;
    if (frame == null || elapsed < frame) {
      _sampleUs = null;
      return _level;
    }
    if (elapsed == frame) return _level;
    final frameUs = elapsed.inMicroseconds - frame.inMicroseconds;
    final positionUs =
        _interpolatePosition(player.position, elapsed.inMicroseconds, frameUs);
    final target = _levelAt(positionUs / 1000);
    final dt = math.min(50, frameUs / 1000);
    final timeConstant = target > _level ? 145 : 390;
    _level += (target - _level) * (1 - math.exp(-dt / timeConstant));
    return _level;
  }

  double _interpolatePosition(Duration position, int elapsedUs, int frameUs) {
    // Position updates arrive less often than frames. Advance between samples
    // and distribute small corrections over several frames. A seek reanchors.
    const maxLeadUs = 220000;
    final sampleUs = math.max(0, position.inMicroseconds);
    final previous = _sampleUs;
    if (sampleUs != previous) {
      _sampleUs = sampleUs;
      _sampleFrameUs = elapsedUs;
      if (previous == null ||
          sampleUs < previous ||
          (sampleUs - _visualPositionUs).abs() > 300000) {
        _visualPositionUs = sampleUs.toDouble();
        _advancing = false;
      } else {
        _advancing = true;
      }
    }
    if (_advancing) {
      final expected =
          sampleUs + math.min(maxLeadUs, elapsedUs - _sampleFrameUs);
      final predicted = _visualPositionUs + frameUs;
      final correction =
          (expected - predicted) * math.min(.4, frameUs / 160000);
      _visualPositionUs = math.max(_visualPositionUs,
          math.min(sampleUs + maxLeadUs.toDouble(), predicted + correction));
    }
    return _visualPositionUs;
  }

  double _levelAt(double positionMs) {
    final window = positionMs ~/ _windowMs * _windowMs;
    final key = _windows.containsKey(window) ? window : window - _windowMs;
    final bins = _windows[key];
    final index = (positionMs - key) ~/ _binMs;
    if (bins == null || index < 0 || index >= bins.length) return _idleLevel;
    final fraction = (positionMs % _binMs) / _binMs;
    final current = bins[index] / 255;
    final next = bins[math.min(index + 1, bins.length - 1)] / 255;
    final rms = current + (next - current) * fraction;
    return math.sqrt(rms);
  }

  void _poll() {
    final source = _source;
    final player = _player;
    if (source == null || player == null || _pending != null) return;
    final position = math.max(0, player.position.inMilliseconds);
    final current = position ~/ _windowMs * _windowMs;
    final window = _windows.containsKey(current) && position - current >= 4900
        ? current + _windowMs
        : current;
    final duration = player.duration;
    if (_windows.containsKey(window) ||
        (duration != null && duration.inMilliseconds <= window)) {
      return;
    }
    if (_attempt != window) {
      _attempt = window;
      _retries = 0;
    } else if (_retries >= 2 || _waited.elapsedMilliseconds < 700) {
      return;
    }
    _retries++;
    _waited
      ..reset()
      ..start();
    final id = _id = _id == 0x7fffffff ? 1 : _id + 1;
    _pending = id;
    unawaited(_read(id, source.$1, window));
  }

  Future<void> _read(int id, String source, int window) async {
    final elapsed =
        performance?.enabled == true ? (Stopwatch()..start()) : null;
    var usable = false;
    try {
      final result = await _channel.invokeMethod<Uint8List>(
          'read', {'id': id, 'source': source, 'startMs': window});
      if (_pending == id &&
          result != null &&
          result.isNotEmpty &&
          result.length <= _maxBins) {
        usable = true;
        _windows[window] = result;
        if (_windows.length > 2) _windows.remove(_windows.keys.first);
      }
    } on PlatformException {
      // Playback is independent of the optional analysis.
    } on MissingPluginException {
      // The visual surface can also be rendered without the Android backend.
    } finally {
      if (elapsed != null) {
        performance?.waveRead(elapsed.elapsed, usable: usable);
      }
      if (_pending == id) _pending = null;
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _lastFrame = null;
    _attempt = null;
    if (_pending case final id?) {
      _pending = null;
      _channel.invokeMethod<void>('cancel', {'id': id}).ignore();
    }
  }

  void dispose() => _stop();
}
