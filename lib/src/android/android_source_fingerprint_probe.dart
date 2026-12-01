import 'dart:async';

import 'package:flutter/services.dart';

import '../domain/models/audio_source_reference.dart';
import '../library/library_scan_control.dart';
import '../library_sync/source_fingerprint_probe.dart';

/// SAF reads stay in the provider: no temporary copy or main-thread hashing.
final class AndroidSourceFingerprintProbe implements SourceFingerprintProbe {
  AndroidSourceFingerprintProbe({MethodChannel? channel})
      : _channel = channel ??
            const MethodChannel(
                'dev.lunatuk.clever_music_player/audio_fingerprint');
  final MethodChannel _channel;
  // The library and downloader share a single reader on the Flutter engine.
  static int _nextRequestId = 0;
  static Future<void>? _lastRead;
  bool _closed = false;
  Completer<void>? _active;
  LibraryScanControl? _control;
  Future<void>? _closing;

  @override
  Future<SourceFingerprintResult> fingerprint(AudioSourceReference source,
      {required int expectedSize, required LibraryScanControl control}) async {
    if (_closed) throw StateError('Проверка документов закрыта.');
    if (_active != null) throw StateError('Документ уже проверяется.');
    if (expectedSize <= 0) throw ArgumentError.value(expectedSize);
    if (control.isCancellationRequested) {
      return SourceFingerprintResult.failure(SourceFingerprintStatus.cancelled);
    }
    if (source is! ContentUriAudioSource) {
      return SourceFingerprintResult.failure(
          SourceFingerprintStatus.unreadable);
    }
    final done = Completer<void>();
    _active = done;
    _control = control;
    final previous = _lastRead;
    _lastRead = done.future;
    try {
      if (previous != null) await previous;
      if (control.isCancellationRequested) {
        return SourceFingerprintResult.failure(
            SourceFingerprintStatus.cancelled);
      }
      return await _read(source, expectedSize, control);
    } finally {
      _control = null;
      _active = null;
      if (identical(_lastRead, done.future)) _lastRead = null;
      done.complete();
    }
  }

  Future<SourceFingerprintResult> _read(ContentUriAudioSource source,
      int expectedSize, LibraryScanControl control) async {
    _nextRequestId = _nextRequestId == 0x7fffffff ? 1 : _nextRequestId + 1;
    final id = _nextRequestId;
    // Send the read first so a cancellation cannot arrive before admission.
    final read = _channel.invokeMapMethod<String, dynamic>('fingerprintAudio', {
      'requestId': id,
      'uri': source.storageValue,
      'expectedSize': expectedSize
    });
    void cancel() {
      _channel.invokeMethod<void>('cancelAudioFingerprint',
          {'requestId': id}).catchError((Object _) {});
    }

    control.addCancellationListener(cancel);
    try {
      final result = await read;
      if (control.isCancellationRequested) {
        return SourceFingerprintResult.failure(
            SourceFingerprintStatus.cancelled);
      }
      if (result == null ||
          result['requestId'] is! int ||
          result['requestId'] != id) {
        throw const FormatException('Ответ проверки не соответствует запросу.');
      }
      final status = SourceFingerprintStatus.values.firstWhere(
          (value) => value.name == result['status'],
          orElse: () =>
              throw const FormatException('Неизвестный ответ проверки.'));
      if (status == SourceFingerprintStatus.fingerprinted) {
        final size = result['sizeBytes'];
        final digest = result['digest'];
        if (size is! int || digest is! String || size != expectedSize) {
          throw const FormatException('Некорректный результат проверки.');
        }
        return SourceFingerprintResult.fingerprinted(size, digest);
      }
      return SourceFingerprintResult.failure(status);
    } finally {
      control.removeCancellationListener(cancel);
    }
  }

  @override
  Future<void> close() {
    _closed = true;
    _control?.cancel();
    return _closing ??= _drain(_active?.future);
  }

  Future<void> _drain(Future<void>? active) async => await active;
}
