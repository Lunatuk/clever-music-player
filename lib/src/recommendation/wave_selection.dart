import '../domain/models/genre_filter.dart';
import '../domain/models/models.dart';
import '../domain/repositories/track_repository.dart';
import '../domain/repositories/track_user_state_repository.dart';
import '../library/library_track_variants.dart';
import 'listening_preferences.dart';
import 'recommendation_service.dart';

typedef WaveSelectionRequest = ({
  GenreFilter filter,
  LibraryVariantEvidence evidence,
  Track? current,
  Set<Object> excludedSources,
  WaveMode mode,
  DateTime generatedAt,
});

typedef WaveSelectionCandidates = ({
  int indexedCount,
  List<RecommendationResult> recommendations,
  String? repeatMessage,
  String? noSelectionMessage,
});

typedef LoadWaveCandidates = Future<WaveSelectionCandidates> Function(
    WaveSelectionRequest request);

Future<List<Track>> readWaveLibrary(TrackRepository tracks,
    {void Function()? checkActive}) async {
  if (tracks case final TrackLibrarySnapshotRepository repository) {
    return repository.listAvailableTracks();
  }
  final available = <Track>[];
  const pageSize = 500;
  for (var offset = 0;; offset += pageSize) {
    final page = await tracks.listTracks(limit: pageSize, offset: offset);
    checkActive?.call();
    available.addAll(page.where((track) => !track.isMissing));
    if (page.length < pageSize) return available;
  }
}

Future<WaveSelectionCandidates> loadWaveCandidates(
    RecommendationService service, WaveSelectionRequest request,
    {void Function()? checkActive}) async {
  checkActive?.call();
  final tracks =
      await readWaveLibrary(service.tracks, checkActive: checkActive);
  checkActive?.call();
  final filter = request.filter;
  final evidence = request.evidence;
  final availableTracks = tracks
      .where(
        (track) =>
            filter.matches(track) &&
            !request.excludedSources.contains(track.id ?? track.filePath),
      )
      .toList();
  if (availableTracks.isEmpty) {
    return (
      indexedCount: tracks.length,
      recommendations: const <RecommendationResult>[],
      repeatMessage: null,
      noSelectionMessage: filter.active
          ? 'Нет треков, подходящих под жанровый фильтр «Волны».'
          : 'В библиотеке нет треков, доступных для воспроизведения.'
    );
  }
  final groups = groupLibraryTrackVersions(tracks, evidence,
      showExactCopies: false, showMissingTracks: false);
  final groupById = {
    for (final group in groups)
      for (final member in group.sourceTracks)
        if (member.id case final id?) id: group,
  };
  final candidatesByGroup = <LibraryTrackVariants, List<Track>>{};
  final ungrouped = <Track>[];
  for (final track in availableTracks) {
    final group = groupById[track.id];
    if (group == null) {
      ungrouped.add(track);
    } else {
      (candidatesByGroup[group] ??= []).add(track);
    }
  }
  final availableIds = {
    for (final track in tracks)
      if (track.id case final id?) id,
  };
  final repository = service.trackUserState;
  final states = switch (repository) {
    final WaveTrackStateRepository wave when filter.active =>
      await wave.findWaveStates(
        available: availableIds,
        candidates: {
          for (final track in ungrouped)
            if (track.id case final id?) id,
          for (final group in candidatesByGroup.keys)
            for (final track in group.sourceTracks)
              if (track.id case final id?) id,
        },
      ),
    _ => await repository.findByTrackIds(availableIds),
  };
  checkActive?.call();
  final recentEvents = await service.playbackEvents.recentEvents(limit: 50);
  checkActive?.call();
  final recentIds = recentEvents.map((event) => event.trackId).toSet();
  final historyTracks =
      tracks.where((track) => recentIds.contains(track.id)).toList();
  final candidates = [
    for (final track in ungrouped)
      if (!isExcludedFromRecommendations(states[track.id])) track,
    for (final entry in candidatesByGroup.entries)
      if (!entry.key.sourceTracks
          .any((track) => isExcludedFromRecommendations(states[track.id])))
        selectLibraryTrackVersion(entry.value, entry.key.preferredId, evidence),
  ];
  final guarded = _applyRepeatGuard(
      currentTrack: request.current,
      candidates: candidates,
      recentEvents: recentEvents,
      tracks: historyTracks,
      groupById: groupById);
  final recommendations = service.recommendFromInput(RecommendationInput(
      tracks: guarded.candidates,
      historyTracks: historyTracks,
      preferenceTracks: tracks,
      recordingKey: (track) => _waveRecordingKey(track, groupById),
      userStates: states,
      recentEvents: recentEvents,
      waveMode: request.mode,
      genrePreference: filter,
      limit: 20,
      generatedAt: request.generatedAt));
  return (
    indexedCount: tracks.length,
    recommendations: recommendations,
    repeatMessage: guarded.message,
    noSelectionMessage: recommendations.isEmpty
        ? 'Нет треков, подходящих под текущие настройки волны.'
        : null,
  );
}

_RepeatGuardResult _applyRepeatGuard({
  required Track? currentTrack,
  required List<Track> candidates,
  required List<PlaybackEvent> recentEvents,
  required List<Track> tracks,
  required Map<int, LibraryTrackVariants> groupById,
}) {
  final signals = _RepeatGuardSignals.from(
    currentTrack: currentTrack,
    recentEvents: recentEvents,
    tracks: tracks,
    groupById: groupById,
  );

  // Keep the least repetitive tier present anywhere in the eligible pool.
  var bestTier = 3;
  final guarded = <Track>[];
  for (final track in candidates) {
    final tier = signals.tierFor(track);
    if (tier > bestTier) continue;
    if (tier < bestTier) {
      bestTier = tier;
      guarded.clear();
    }
    guarded.add(track);
  }
  return _RepeatGuardResult(
    candidates: guarded,
    filteredCount: candidates.length - guarded.length,
  );
}

final class _RepeatGuardResult {
  const _RepeatGuardResult({
    required this.candidates,
    required this.filteredCount,
  });

  final List<Track> candidates;
  final int filteredCount;

  String? get message {
    if (filteredCount <= 0) {
      return null;
    }
    return 'Защита от повторов активна: исключено кандидатов: '
        '$filteredCount.';
  }
}

final class _RepeatGuardSignals {
  const _RepeatGuardSignals({
    required this.currentTrackKey,
    required this.recentTrackKeys,
    required this.recentArtistKeys,
    required this.recentAlbumKeys,
    required this.groupById,
  });

  final Object? currentTrackKey;
  final Set<Object> recentTrackKeys;
  final Set<String> recentArtistKeys;
  final Set<(String?, String)> recentAlbumKeys;
  final Map<int, LibraryTrackVariants> groupById;

  static _RepeatGuardSignals from({
    required Track? currentTrack,
    required Iterable<PlaybackEvent> recentEvents,
    required Iterable<Track> tracks,
    required Map<int, LibraryTrackVariants> groupById,
  }) {
    final tracksById = {
      for (final track in tracks)
        if (track.id != null) track.id!: track,
    };
    final recentTrackKeys = <Object>{};
    final recentArtistKeys = <String>{};
    final recentAlbumKeys = <(String?, String)>{};

    void addArtistAlbum(Track? track) {
      final artistKey =
          _normalizedMetadataKey(track?.artist ?? track?.albumArtist);
      if (artistKey != null && recentArtistKeys.length < 2) {
        recentArtistKeys.add(artistKey);
      }

      final albumKey = recommendationAlbumKey(track);
      if (albumKey != null && recentAlbumKeys.length < 2) {
        recentAlbumKeys.add(albumKey);
      }
    }

    addArtistAlbum(currentTrack);

    for (final event in recentEvents) {
      if (!_countsAsRecentListening(event.type)) {
        continue;
      }

      final track = tracksById[event.trackId];
      if (recentTrackKeys.length < 3) {
        recentTrackKeys.add(track == null
            ? event.trackId
            : _waveRecordingKey(track, groupById));
      }
      addArtistAlbum(track);

      if (recentTrackKeys.length >= 3 &&
          recentArtistKeys.length >= 2 &&
          recentAlbumKeys.length >= 2) {
        break;
      }
    }

    return _RepeatGuardSignals(
      currentTrackKey: currentTrack == null
          ? null
          : _waveRecordingKey(currentTrack, groupById),
      recentTrackKeys: recentTrackKeys,
      recentArtistKeys: recentArtistKeys,
      recentAlbumKeys: recentAlbumKeys,
      groupById: groupById,
    );
  }

  int tierFor(Track track) {
    final key = _waveRecordingKey(track, groupById);
    if (key == currentTrackKey) return 3;
    if (recentTrackKeys.contains(key)) return 2;
    final artistKey = _normalizedMetadataKey(track.artist ?? track.albumArtist);
    final albumKey = recommendationAlbumKey(track);
    if (recentArtistKeys.contains(artistKey) ||
        recentAlbumKeys.contains(albumKey)) {
      return 1;
    }
    return 0;
  }

  static bool _countsAsRecentListening(PlaybackEventType type) {
    return switch (type) {
      PlaybackEventType.started ||
      PlaybackEventType.resumed ||
      PlaybackEventType.completed =>
        true,
      PlaybackEventType.paused ||
      PlaybackEventType.skipped ||
      PlaybackEventType.stopped ||
      PlaybackEventType.seeked =>
        false,
    };
  }
}

Object _waveRecordingKey(
        Track track, Map<int, LibraryTrackVariants> groupById) =>
    groupById[track.id]?.identity ?? recommendationRecordingKey(track);

String? _normalizedMetadataKey(String? value) {
  final normalized = value?.trim().toLowerCase();
  if (normalized == null || normalized.isEmpty) {
    return null;
  }
  return normalized;
}
