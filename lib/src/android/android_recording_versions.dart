import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import '../diagnostics/diagnostics_service.dart';
import '../domain/models/track.dart';
import '../domain/repositories/settings_repository.dart';
import '../domain/repositories/track_repository.dart';
import '../library/audio_comparison.dart';
import '../library/library_scan_control.dart';
import '../library/library_track_list.dart';
import '../library/library_track_variants.dart';
import '../library/recording_candidate_selection.dart';

/// Checks a bounded set of likely alternate encodings off the UI path.
final class AndroidRecordingVersions {
  AndroidRecordingVersions(
      this.tracks, this.variants, this.matches, this.comparison, this.settings);

  static const _cacheKey = 'library.recording-review.v2';
  static const _cacheLimit = 1024;
  final TrackRepository tracks;
  final LibraryVariantRepository variants;
  final AudioMatchRepository matches;
  final AudioComparisonService comparison;
  final SettingsRepository settings;
  LibraryScanControl? _control;
  Future<void>? _pending;
  Completer<void>? _scrolling;
  bool get running => _pending != null;

  void setScrolling(bool scrolling) {
    if (scrolling) {
      _scrolling ??= Completer<void>();
    } else {
      _scrolling?.complete();
      _scrolling = null;
    }
  }

  Future<void> check({String query = ''}) {
    if (_pending case final pending?) return pending;
    final control = _control = LibraryScanControl();
    return _pending = _run(control, query).whenComplete(() {
      _control = null;
      _pending = null;
    });
  }

  Future<void> stop() async {
    _control?.cancel();
    try {
      await _pending;
    } on Object {
      // The caller of check owns the result. Stop only drains accepted work.
    }
  }

  Future<void> _run(LibraryScanControl control, String query) async {
    final clock = Stopwatch()..start();
    var candidates = 0, checked = 0, saved = 0, conflicts = 0;
    try {
      await _waitForScrollEnd(control);
      if (control.isCancellationRequested) return;
      final current = await tracks.watchAllTracks().first;
      final pairs = await _candidatePairs(current, query);
      candidates = pairs.length;
      if (pairs.isEmpty || control.isCancellationRequested) return;
      final evidence = await variants.watchEvidence().first;
      final known = Map<int, String>.of(evidence.audioMatches);
      final anchors = <String, int>{};
      for (final entry in known.entries) {
        anchors.update(entry.value, (id) => id < entry.key ? id : entry.key,
            ifAbsent: () => entry.key);
      }
      final examined = await _readCache();
      final previousLength = examined.length;
      for (final (first, second) in pairs) {
        await _waitForScrollEnd(control);
        if (control.isCancellationRequested) break;
        final firstGroup = known[first.id], secondGroup = known[second.id];
        final firstIdentities = evidence.identities[first.id];
        final secondIdentities = evidence.identities[second.id];
        if ((firstGroup != null && anchors[firstGroup] != first.id) ||
            (secondGroup != null && anchors[secondGroup] != second.id) ||
            (firstGroup != null && secondGroup != null) ||
            (firstIdentities != null &&
                (secondIdentities?.any(firstIdentities.contains) ?? false))) {
          continue;
        }
        final pairControl = LibraryScanControl();
        control.addCancellationListener(pairControl.cancel);
        try {
          final timer = Timer(comparison.timeout, pairControl.cancel);
          final ({String? examined, AudioMatchProof? proof}) result;
          try {
            result = await comparison.checkRecordingPair(first, second,
                control: pairControl, examined: examined);
          } finally {
            timer.cancel();
          }
          if (pairControl.isCancellationRequested) continue;
          await _waitForScrollEnd(control);
          if (control.isCancellationRequested) break;
          if (result.examined != null) checked++;
          if (result.proof case final proof?) {
            final outcome = await matches.rememberAudioMatch(proof);
            if (outcome == AudioMatchSaveResult.saved) {
              saved++;
              final key = firstGroup ?? secondGroup ?? proof.key;
              known[first.id!] = known[second.id!] = key;
              anchors.putIfAbsent(key, () => first.id!);
            } else {
              conflicts++;
              // Catalogue conflicts can change after editing or rescanning tags.
              if (outcome != AudioMatchSaveResult.groupConflict) continue;
            }
          }
          if (result.examined case final key?) examined.add(key);
        } on LibraryScanCancelled {
          if (control.isCancellationRequested) break;
        } on Object {
          // A busy decoder or unreadable file can be retried on the next pass.
        } finally {
          control.removeCancellationListener(pairControl.cancel);
        }
      }
      if (examined.length != previousLength) {
        await settings.writeString(
            _cacheKey,
            jsonEncode(examined
                .skip((examined.length - _cacheLimit).clamp(0, examined.length))
                .toList()));
      }
    } finally {
      comparison.diagnostics
          .record(DiagnosticEvent.androidRecordingReviewFinished, fields: {
        DiagnosticField.elapsedMs: clock.elapsedMilliseconds,
        DiagnosticField.candidateCount: candidates,
        DiagnosticField.candidateChecked: checked,
        DiagnosticField.candidateMatches: saved,
        DiagnosticField.errorCount: conflicts,
      });
    }
  }

  Future<void> _waitForScrollEnd(LibraryScanControl control) async {
    while (_scrolling != null && !control.isCancellationRequested) {
      final scrolling = _scrolling!;
      final cancelled = Completer<void>();
      control.addCancellationListener(cancelled.complete);
      try {
        await Future.any([scrolling.future, cancelled.future]);
      } finally {
        control.removeCancellationListener(cancelled.complete);
      }
    }
  }

  Future<Set<String>> _readCache() async {
    final stored = await settings.readString(_cacheKey);
    if (stored == null || stored.length > 80 * _cacheLimit) return {};
    try {
      final value = jsonDecode(stored);
      return value is List
          ? value.whereType<String>().where(isRecordingMatchKey).toSet()
          : {};
    } on FormatException {
      return {};
    }
  }
}

Future<List<(Track, Track)>> _candidatePairs(
        List<Track> tracks, String query) =>
    Isolate.run(() => automaticRecordingPairs(tracks)
        .where((pair) =>
            query.isEmpty ||
            trackMatchesSearch(pair.$1, query) ||
            trackMatchesSearch(pair.$2, query))
        .toList());
