import 'package:flutter/foundation.dart';

import '../domain/models/audio_source_reference.dart';
import '../domain/models/file_content_identity.dart';
import '../domain/models/track.dart';
import '../domain/repositories/track_repository.dart';
import '../library/exact_track_copies.dart';
import '../library/library_scan_control.dart';
import '../library_sync/source_fingerprint_probe.dart';

/// Explicit check of equal-size SAF documents. A single file of a given size
/// cannot have a byte-identical peer in the indexed library.
final class AndroidExactCopies extends ChangeNotifier {
  AndroidExactCopies(
      {required this.tracks, required this.hashes, required this.probe});

  final TrackRepository tracks;
  final ObservedTrackHashRepository hashes;
  final SourceFingerprintProbe probe;
  LibraryScanControl? _control;
  Future<void>? _operation, _closing;
  bool _closed = false;
  bool _showCopies = false;
  int _total = 0, _processed = 0;
  String? _message;

  bool get showCopies => _showCopies;
  bool get busy => _control != null;
  int get total => _total;
  int get processed => _processed;
  String? get message => _message;

  void setShowCopies(bool value) {
    if (_closed || value == _showCopies) return;
    _showCopies = value;
    notifyListeners();
  }

  Future<void> check() {
    return _start(onlyMissing: false);
  }

  Future<void> checkMissing() async {
    await _operation;
    await _start(onlyMissing: true);
  }

  Future<void> _start({required bool onlyMissing}) {
    if (_closed || busy) return Future.value();
    final control = LibraryScanControl();
    _control = control;
    return _operation =
        Future<void>.microtask(() => _run(control, onlyMissing: onlyMissing));
  }

  void cancel() => _control?.cancel();

  Future<void> close() {
    _closed = true;
    cancel();
    return _closing ??= _drain();
  }

  Future<void> _drain() async {
    await _operation;
    await probe.close();
  }

  Future<void> _run(LibraryScanControl control,
      {required bool onlyMissing}) async {
    _total = _processed = 0;
    _message = null;
    final proofs = <({Track observed, String? hash})>[];
    var unread = 0;
    final watch = Stopwatch()..start();
    _notify();
    try {
      final candidates = await _candidates(control);
      final tracks = onlyMissing
          ? candidates
              .where((track) =>
                  FileContentIdentity.tryParse(track.contentHash)?.sizeBytes !=
                  track.fileSizeBytes)
              .toList(growable: false)
          : candidates;
      _total = tracks.length;
      _notify();
      for (final track in tracks) {
        if (control.isCancellationRequested) break;
        try {
          final result = await probe.fingerprint(track.source,
              expectedSize: track.fileSizeBytes!, control: control);
          if (control.isCancellationRequested) break;
          if (result.status == SourceFingerprintStatus.fingerprinted &&
              result.sizeBytes == track.fileSizeBytes) {
            final hash = FileContentIdentity(
                    sizeBytes: result.sizeBytes!, sha256: result.digest!)
                .storageKey;
            if (hash != track.contentHash) {
              proofs.add((observed: track, hash: hash));
            }
          } else {
            unread++;
            if (track.contentHash != null &&
                (result.status == SourceFingerprintStatus.changed ||
                    result.status == SourceFingerprintStatus.missing ||
                    result.status == SourceFingerprintStatus.accessDenied)) {
              proofs.add((observed: track, hash: null));
            }
          }
        } on Object {
          if (control.isCancellationRequested) break;
          unread++;
        }
        _processed++;
        if (watch.elapsedMilliseconds >= 120) {
          watch.reset();
          _notify();
        }
      }
      if (proofs.isNotEmpty) await hashes.updateObservedHashes(proofs);
      final prefix =
          control.isCancellationRequested ? 'Проверка остановлена. ' : '';
      if (!onlyMissing || _processed > 0 || control.isCancellationRequested) {
        _message = '$prefix'
            'Проверено файлов: ${_processed - unread}.'
            '${unread == 0 ? '' : ' Не удалось проверить: $unread.'}';
      }
    } on Object {
      _message = 'Не удалось завершить проверку копий.';
    } finally {
      _control = null;
      _operation = null;
      _notify();
    }
  }

  Future<List<Track>> _candidates(LibraryScanControl control) async {
    final all = <Track>[];
    const pageSize = 500;
    for (var offset = 0; !control.isCancellationRequested; offset += pageSize) {
      final page = await tracks.listTracks(limit: pageSize, offset: offset);
      all.addAll(page);
      if (page.length < pageSize) break;
    }
    final bySize = <int, List<Track>>{};
    for (final track in withoutRepeatedAudioSources(all)) {
      final size = track.fileSizeBytes;
      if (track.id != null &&
          track.source is ContentUriAudioSource &&
          size != null &&
          size > 0) {
        (bySize[size] ??= []).add(track);
      }
    }
    return [
      for (final group in bySize.values)
        if (group.length > 1) ...group
    ];
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }
}
