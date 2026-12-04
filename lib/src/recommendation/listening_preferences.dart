import 'dart:math' as math;

import '../domain/models/audio_document_identity.dart';
import '../domain/models/genre_filter.dart';
import '../domain/models/track.dart';
import '../library/file_content_hasher.dart';

Object recommendationRecordingKey(Track track) =>
    verifiedFileContentKey(track.contentHash,
        expectedSizeBytes: track.fileSizeBytes) ??
    audioDocumentIdentity(track.filePath) ??
    track.id ??
    track.filePath;

typedef _RecordingVote = ({Track track, double weight});
typedef _PreferenceVote = ({
  Set<String> artists,
  Set<String> genres,
  double weight,
});

final class ListeningPreferences {
  /// Negative evidence vetoes votes for the entire confirmed recording.
  ListeningPreferences(
    Iterable<Track> tracks, {
    required double Function(Track) evidenceFor,
    required Object Function(Track) recordingKey,
    required bool includeParentGenres,
  })  : _recordingKey = recordingKey,
        _includeParentGenres = includeParentGenres {
    final recordings = <Object, _RecordingVote>{};
    final blocked = <Object>{};
    for (final track in tracks) {
      if (track.isMissing) continue;
      final weight = evidenceFor(track);
      if (weight == 0) continue;
      final key = recordingKey(track);
      if (weight < 0) {
        blocked.add(key);
      } else if (weight > (recordings[key]?.weight ?? 0)) {
        recordings[key] = (track: track, weight: weight);
      }
    }
    for (final entry in recordings.entries) {
      if (blocked.contains(entry.key)) continue;
      final vote = (
        artists: _artistKeys(entry.value.track),
        genres: _genreKeys(entry.value.track),
        weight: entry.value.weight,
      );
      _votes[entry.key] = vote;
      _add(_artists, vote.artists, vote.weight);
      _add(_genres, vote.genres, vote.weight);
    }
  }

  final Object Function(Track) _recordingKey;
  final bool _includeParentGenres;
  final _votes = <Object, _PreferenceVote>{};
  final _artists = <String, double>{};
  final _genres = <String, double>{};
  final _artistCache = <String, Set<String>>{};
  final _genreCache = <String, Set<String>>{};

  ({double artist, double genre}) forTrack(Track track) {
    if (_artists.isEmpty && _genres.isEmpty) return (artist: 0, genre: 0);
    final artists = _artists.isEmpty ? const <String>{} : _artistKeys(track);
    final genres = _genres.isEmpty ? const <String>{} : _genreKeys(track);
    if (!artists.any(_artists.containsKey) &&
        !genres.any(_genres.containsKey)) {
      return (artist: 0, genre: 0);
    }
    final own = _votes[_recordingKey(track)];
    return (
      artist: _strength(_artists, artists, own?.artists, own?.weight ?? 0),
      genre: _strength(_genres, genres, own?.genres, own?.weight ?? 0),
    );
  }

  Set<String> _artistKeys(Track track) {
    final credit = track.artist ?? track.albumArtist;
    if (credit == null) return const {};
    return _artistCache.putIfAbsent(credit, () {
      const unknown = {
        '',
        'unknown artist',
        'неизвестный исполнитель',
        'various artists',
        'разные исполнители',
      };
      return {
        for (final part in credit.split(';'))
          if (part.trim().toLowerCase() case final artist
              when !unknown.contains(artist))
            artist
      };
    });
  }

  Set<String> _genreKeys(Track track) {
    final raw = track.genre;
    if (raw == null) return const {};
    return _genreCache.putIfAbsent(
        raw, () => genreKeys(raw, subgenres: _includeParentGenres));
  }

  static void _add(
      Map<String, double> totals, Set<String> keys, double weight) {
    for (final key in keys) {
      totals.update(key, (value) => value + weight, ifAbsent: () => weight);
    }
  }

  static double _strength(Map<String, double> totals, Set<String> keys,
      Set<String>? ownKeys, double ownWeight) {
    var strongest = 0.0;
    for (final key in keys) {
      final other =
          (totals[key] ?? 0) - (ownKeys?.contains(key) == true ? ownWeight : 0);
      strongest = math.max(strongest, other);
    }
    // Two explicit votes saturate the signal. Multiple credits never stack.
    return math.min(strongest / 2, 1);
  }
}
