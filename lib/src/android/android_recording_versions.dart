import 'dart:async';
import 'dart:convert';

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
    final timer = Timer(const Duration(seconds: 40), control.cancel);
    try {
      final current = await tracks.watchAllTracks().first;
      final pairs = automaticRecordingPairs(current)
          .where((pair) =>
              query.isEmpty ||
              trackMatchesSearch(pair.$1, query) ||
              trackMatchesSearch(pair.$2, query))
          .toList();
      if (pairs.isEmpty || control.isCancellationRequested) return;
      final evidence = await variants.watchEvidence().first;
      final examined = await _readCache();
      final previousLength = examined.length;
      for (final (first, second) in pairs) {
        if (control.isCancellationRequested) break;
        final firstIdentities = evidence.identities[first.id];
        final secondIdentities = evidence.identities[second.id];
        if (evidence.audioMatches.containsKey(first.id) ||
            evidence.audioMatches.containsKey(second.id) ||
            (firstIdentities != null &&
                (secondIdentities?.any(firstIdentities.contains) ?? false))) {
          continue;
        }
        try {
          final result = await comparison.checkRecordingPair(first, second,
              control: control, examined: examined);
          if (control.isCancellationRequested) break;
          if (result.proof case final proof?) {
            final saved = await matches.rememberAudioMatch(proof);
            if (saved == AudioMatchSaveResult.changed) continue;
          }
          if (result.examined case final key?) examined.add(key);
        } on LibraryScanCancelled {
          break;
        } on Object {
          // A busy decoder or unreadable file can be retried on the next pass.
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
      timer.cancel();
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
