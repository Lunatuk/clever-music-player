import '../domain/models/genre_filter.dart';
import '../domain/models/models.dart';
import '../domain/repositories/track_repository.dart';
import '../domain/repositories/track_user_state_repository.dart';
import '../library/library_track_variants.dart';
import 'artist_credits.dart';
import 'listening_preferences.dart';
import 'recommendation_service.dart';

typedef WaveSelectionRequest = ({
  GenreFilter filter,
  LibraryVariantEvidence evidence,
  Track? current,
  Set<Object> excludedSources,
  WaveMode mode,
  DateTime generatedAt,
  double? explorationPosition,
});

typedef WaveSelectionCandidates = ({
  int indexedCount,
  List<RecommendationResult> recommendations,
  RecommendationResult? explored,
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
      explored: null,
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
  final artistCredits = RecommendationArtistCredits();
  final guarded = _applyRepeatGuard(
      currentTrack: request.current,
      candidates: candidates,
      recentEvents: recentEvents,
      tracks: historyTracks,
      groupById: groupById,
      artistCredits: artistCredits);
  final ranked = service.recommendForWave(
      RecommendationInput(
          tracks: guarded.candidates,
          historyTracks: historyTracks,
          preferenceTracks: tracks,
          recordingKey: (track) => _waveRecordingKey(track, groupById),
          userStates: states,
          recentEvents: recentEvents,
          waveMode: request.mode,
          genrePreference: filter,
          limit: 20,
          generatedAt: request.generatedAt),
      artistCredits: artistCredits,
      explorationPosition: request.explorationPosition);
  return (
    indexedCount: tracks.length,
    recommendations: ranked.recommendations,
    explored: ranked.explored,
    repeatMessage: guarded.message,
    noSelectionMessage: ranked.recommendations.isEmpty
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
  required RecommendationArtistCredits artistCredits,
}) {
  final signals = _RepeatGuardSignals.from(
    currentTrack: currentTrack,
    recentEvents: recentEvents,
    tracks: tracks,
    groupById: groupById,
    artistCredits: artistCredits,
  );

  // Keep the least repetitive tier present anywhere in the eligible pool.
  var bestTier = _RepeatTier.currentRecording;
  final guarded = <Track>[];
  for (final track in candidates) {
    final tier = signals.tierFor(track);
    if (tier.index > bestTier.index) continue;
    if (tier.index < bestTier.index) {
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

enum _RepeatTier {
  fresh,
  recentAlbum,
  previousArtists,
  latestArtists,
  recentRecording,
  currentRecording,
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
    required this.artistHistory,
    required this.recentAlbumKeys,
    required this.groupById,
    required this.artistCredits,
  });

  final Object? currentTrackKey;
  final Set<Object> recentTrackKeys;
  final List<Set<String>> artistHistory;
  final Set<(String?, String)> recentAlbumKeys;
  final Map<int, LibraryTrackVariants> groupById;
  final RecommendationArtistCredits artistCredits;

  static _RepeatGuardSignals from({
    required Track? currentTrack,
    required Iterable<PlaybackEvent> recentEvents,
    required Iterable<Track> tracks,
    required Map<int, LibraryTrackVariants> groupById,
    required RecommendationArtistCredits artistCredits,
  }) {
    final tracksById = {
      for (final track in tracks)
        if (track.id != null) track.id!: track,
    };
    final recentTrackKeys = <Object>{};
    final artistHistory = <Set<String>>[];
    final artistHistoryRecordings = <Object>{};
    final recentAlbumKeys = <(String?, String)>{};

    void addArtistAlbum(Track track, Object recording) {
      // Count recordings rather than names or playback events. All credited
      // artists occupy the same history slot, including on collaborations.
      if (artistHistory.length < 2 && artistHistoryRecordings.add(recording)) {
        artistHistory.add(artistCredits.forTrack(track));
      }

      final albumKey = recommendationAlbumKey(track);
      if (albumKey != null && recentAlbumKeys.length < 2) {
        recentAlbumKeys.add(albumKey);
      }
    }

    final currentTrackKey = currentTrack == null
        ? null
        : _waveRecordingKey(currentTrack, groupById);
    if (currentTrack != null) addArtistAlbum(currentTrack, currentTrackKey!);

    for (final event in recentEvents) {
      if (!_countsAsRecentListening(event.type)) {
        continue;
      }

      final track = tracksById[event.trackId];
      final key =
          track == null ? event.trackId : _waveRecordingKey(track, groupById);
      if (recentTrackKeys.length < 3) {
        recentTrackKeys.add(key);
      }
      if (track != null) addArtistAlbum(track, key);

      if (recentTrackKeys.length >= 3 &&
          artistHistory.length >= 2 &&
          recentAlbumKeys.length >= 2) {
        break;
      }
    }

    return _RepeatGuardSignals(
      currentTrackKey: currentTrackKey,
      recentTrackKeys: recentTrackKeys,
      artistHistory: artistHistory,
      recentAlbumKeys: recentAlbumKeys,
      groupById: groupById,
      artistCredits: artistCredits,
    );
  }

  _RepeatTier tierFor(Track track) {
    final key = _waveRecordingKey(track, groupById);
    if (key == currentTrackKey) return _RepeatTier.currentRecording;
    if (recentTrackKeys.contains(key)) return _RepeatTier.recentRecording;
    if (artistHistory.isNotEmpty) {
      final artists = artistCredits.forTrack(track);
      if (artists.any(artistHistory.first.contains)) {
        return _RepeatTier.latestArtists;
      }
      if (artistHistory.length == 2 &&
          artists.any(artistHistory.last.contains)) {
        return _RepeatTier.previousArtists;
      }
    }
    return recentAlbumKeys.contains(recommendationAlbumKey(track))
        ? _RepeatTier.recentAlbum
        : _RepeatTier.fresh;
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
