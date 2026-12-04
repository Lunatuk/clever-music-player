import '../domain/models/models.dart';
import '../domain/repositories/repositories.dart';
import '../library/exact_track_copies.dart';
import 'artist_credits.dart';
import 'listening_preferences.dart';

const waveRankedPoolLimit = 10;

final class RecommendationService {
  const RecommendationService({
    required this.tracks,
    required this.trackUserState,
    required this.playbackEvents,
  });

  final TrackRepository tracks;
  final TrackUserStateRepository trackUserState;
  final PlaybackEventRepository playbackEvents;

  Future<List<RecommendationResult>> recommend({
    WaveMode waveMode = WaveMode.balanced,
    int limit = 25,
    int recentHistoryLimit = 50,
    DateTime? now,
  }) async {
    if (limit <= 0) {
      return const [];
    }

    final generatedAt = now ?? DateTime.now();
    final candidates = await _listAllCandidateTracks();
    final trackIds = candidates.map((track) => track.id).whereType<int>();
    final states = await trackUserState.findByTrackIds(trackIds);
    final recentEvents = await playbackEvents.recentEvents(
      limit: recentHistoryLimit,
    );

    return recommendFromInput(
      RecommendationInput(
        tracks: candidates,
        userStates: states,
        recentEvents: recentEvents,
        waveMode: waveMode,
        limit: limit,
        generatedAt: generatedAt,
      ),
    );
  }

  List<RecommendationResult> recommendFromInput(
    RecommendationInput input, {
    RecommendationArtistCredits? artistCredits,
  }) {
    if (input.limit <= 0) return const [];
    return _top(_rank(input, artistCredits ?? RecommendationArtistCredits()),
        input.limit);
  }

  ({List<RecommendationResult> recommendations, RecommendationResult? explored})
      recommendForWave(
    RecommendationInput input, {
    required RecommendationArtistCredits artistCredits,
    required double? explorationPosition,
  }) {
    final ranked = _rank(input, artistCredits);
    RecommendationResult? explored;
    if (explorationPosition != null && ranked.length > waveRankedPoolLimit) {
      final eligible = ranked.skip(waveRankedPoolLimit).where((result) {
        return result.score >= 1 &&
            !result.reasons.any((reason) => switch (reason.code) {
                  'recent_play_penalty' ||
                  'early_skip' ||
                  'partial_skip' ||
                  'skip_penalty' =>
                    true,
                  _ => false,
                });
      }).toList(growable: false);
      if (eligible.isNotEmpty) {
        final selection = eligible[(explorationPosition * eligible.length)
            .floor()
            .clamp(0, eligible.length - 1)];
        explored = selection.copyWith(
          candidatesConsidered: ranked.length,
          reasons: [
            const RecommendationScoreReason(
              code: 'library_exploration',
              message: 'Эта запись выбрана для разнообразия подборки.',
              weight: 0,
            ),
            ...selection.reasons,
          ],
        );
      }
    }
    return (recommendations: _top(ranked, input.limit), explored: explored);
  }

  List<RecommendationResult> _rank(
      RecommendationInput input, RecommendationArtistCredits credits) {
    final candidates = withoutExactTrackCopies(
      input.tracks.where((track) => !track.isMissing),
    );
    final history = _RecommendationHistory.from(
      recentEvents: input.recentEvents,
      artistCredits: credits,
      tracksById: {
        for (final track in input.historyTracks ?? candidates)
          if (track.id != null) track.id!: track,
      },
    );
    final preferences = ListeningPreferences(
      input.preferenceTracks ?? input.tracks,
      recordingKey: input.recordingKey ?? recommendationRecordingKey,
      artistCredits: credits,
      includeParentGenres: input.genrePreference.subgenres,
      evidenceFor: (track) {
        final state = input.userStates[track.id];
        if (isExcludedFromRecommendations(state)) return -1;
        if (state != null && (state.isFavorite || (state.rating ?? 0) >= 4)) {
          return 1;
        }
        final event = history.latestOutcome[track.id];
        if (event == null ||
            event.type != PlaybackEventType.completed ||
            (_listenedFraction(event, event.listenedDuration) ?? 0) < .65) {
          return 0;
        }
        return .5 * _listeningStrength(event, input.generatedAt);
      },
    );
    final (artistWeight, genreWeight) = switch (input.waveMode) {
      WaveMode.balanced => (3.0, 2.0),
      WaveMode.discovery => (1.5, 1.5),
      WaveMode.focus => (3.0, 2.5),
      WaveMode.favorites => (5.0, 2.5),
      WaveMode.deepCuts => (2.5, 2.0),
    };
    final results = <RecommendationResult>[];

    for (final track in candidates) {
      final state = track.id == null ? null : input.userStates[track.id];
      if (isExcludedFromRecommendations(state)) {
        continue;
      }

      final artists = credits.forTrack(track);
      final affinity = preferences.forTrack(track, artists);
      final scored = _scoreTrack(
        track: track,
        state: state,
        history: history,
        waveMode: input.waveMode,
        generatedAt: input.generatedAt,
        recentArtistRank: history.artistRank(artists),
        artistTaste: affinity.artist * artistWeight,
        genreTaste: affinity.genre * genreWeight,
      );

      const preference = RecommendationScoreReason(
        code: 'preferred_genre',
        message: 'Предпочитаемый жанр.',
        weight: 2,
      );
      results.add(input.genrePreference.favors(track)
          ? scored.copyWith(
              score: scored.score + preference.weight,
              reasons: [...scored.reasons, preference],
            )
          : scored);
    }

    results.sort((left, right) => right.score.compareTo(left.score));
    return results;
  }

  static List<RecommendationResult> _top(
          List<RecommendationResult> ranked, int limit) =>
      ranked
          .take(limit)
          .map((result) => result.copyWith(candidatesConsidered: ranked.length))
          .toList(growable: false);

  RecommendationResult _scoreTrack({
    required Track track,
    required TrackUserState? state,
    required _RecommendationHistory history,
    required WaveMode waveMode,
    required DateTime generatedAt,
    required int? recentArtistRank,
    required double artistTaste,
    required double genreTaste,
  }) {
    final reasons = <RecommendationScoreReason>[
      const RecommendationScoreReason(
        code: 'technical_base_score',
        message: 'Базовый технический балл.',
        weight: 1,
      ),
    ];

    var score = 1.0;

    void addReason(String code, String message, double weight) {
      score += weight;
      reasons.add(
        RecommendationScoreReason(
          code: code,
          message: message,
          weight: weight,
        ),
      );
    }

    if (track.artist != null || track.album != null) {
      addReason(
        'metadata_present',
        'У трека есть метаданные, их можно учитывать при подборе.',
        2,
      );
    }

    if (artistTaste > 0) {
      addReason(
        'familiar_artist',
        'Ты уже слушал или оценил другие записи этого исполнителя.',
        artistTaste,
      );
    }
    if (genreTaste > 0) {
      addReason(
        'familiar_genre',
        'Этот жанр встречается среди понравившихся и прослушанных записей.',
        genreTaste,
      );
    }

    final trackId = track.id;
    final listening = history.latestOutcome[trackId];
    final listened = listening?.listenedDuration;
    if (listening != null && listened != null) {
      final reason = _listeningSignal(listening, listened, generatedAt);
      if (reason != null) addReason(reason.code, reason.message, reason.weight);
    }
    final recentTrackRank =
        trackId == null ? null : history.recentTrackRank[trackId];
    if (recentTrackRank != null) {
      addReason(
        'recent_play_penalty',
        'Трек недавно играл, поэтому временно понижен в приоритете.',
        _recentTrackPenalty(recentTrackRank),
      );
    }

    if (recentArtistRank != null && recentTrackRank != 0) {
      addReason(
        'artist_repeat_penalty',
        'Этот исполнитель уже недавно встречался.',
        -_repeatPenalty(waveMode, recentArtistRank, artist: true),
      );
    }

    final albumKey = recommendationAlbumKey(track);
    final recentAlbumRank =
        albumKey == null ? null : history.recentAlbumRank[albumKey];
    if (recentAlbumRank != null && recentTrackRank != 0) {
      addReason(
        'album_repeat_penalty',
        'Этот альбом уже недавно встречался.',
        -_repeatPenalty(waveMode, recentAlbumRank, artist: false),
      );
    }

    if (state == null) {
      addReason(
        'no_user_state',
        'По треку ещё нет истории, можно попробовать его в подборке.',
        _discoveryWeight(waveMode),
      );
    } else {
      if (state.isFavorite) {
        addReason(
          'favorite',
          'Трек отмечен как понравившийся.',
          _favoriteWeight(waveMode),
        );
      }

      final rating = state.rating;
      if (rating != null && rating > 0) {
        addReason(
          'rating',
          'Ручная оценка влияет на итоговый балл.',
          (rating.clamp(0, 5).toDouble() / 5) * 8,
        );
      }

      if (state.playCount == 0) {
        addReason(
          'unplayed',
          'Трек ещё не запускался, подходит для открытия нового.',
          _discoveryWeight(waveMode),
        );
      }

      if (state.skipCount > 0 && listened == null) {
        final skipPenalty = _skipPenalty(state, generatedAt);
        if (skipPenalty != 0) {
          addReason(
            'skip_penalty',
            'Трек недавно пропускался, поэтому временно понижен.',
            skipPenalty,
          );
        }
      }

      if (state.userScoreBoost != 0) {
        addReason(
          'manual_boost',
          'Ручная поправка предпочтения влияет на итоговый балл.',
          state.userScoreBoost,
        );
      }

      final lastPlayedAt = state.lastPlayedAt;
      if (lastPlayedAt != null) {
        final daysSincePlayed = generatedAt.difference(lastPlayedAt).inDays;
        if (daysSincePlayed >= 14) {
          addReason(
            'not_recently_played',
            'Трек давно не играл, его можно вернуть в ротацию.',
            waveMode == WaveMode.deepCuts ? 18 : 6,
          );
        } else if (waveMode == WaveMode.discovery) {
          addReason(
            'recent_play_penalty',
            'Трек недавно играл, поэтому временно понижен в приоритете.',
            -8,
          );
        }
      }

      if (waveMode == WaveMode.focus && state.skipCount == 0) {
        addReason(
          'focus_low_skip',
          'Трек редко пропускался, подходит для спокойного прослушивания.',
          8,
        );
      }

      if (waveMode == WaveMode.deepCuts &&
          state.playCount > 0 &&
          state.playCount <= 3) {
        addReason(
          'deep_cut',
          'Низкое число прослушиваний делает трек редкой находкой.',
          14,
        );
      }
    }

    return RecommendationResult(
      track: track,
      score: score,
      waveMode: waveMode,
      reasons: reasons,
      generatedAt: generatedAt,
    );
  }

  double _discoveryWeight(WaveMode waveMode) {
    return switch (waveMode) {
      WaveMode.discovery => 25,
      WaveMode.deepCuts => 12,
      WaveMode.balanced => 8,
      WaveMode.focus => 2,
      WaveMode.favorites => -5,
    };
  }

  double _favoriteWeight(WaveMode waveMode) {
    return switch (waveMode) {
      WaveMode.balanced => 2,
      WaveMode.discovery => 0,
      WaveMode.focus => 2,
      WaveMode.favorites => 12,
      WaveMode.deepCuts => 2,
    };
  }

  Future<List<Track>> _listAllCandidateTracks() async {
    const pageSize = 500;
    const maxCandidates = 10000;
    final candidates = <Track>[];
    var offset = 0;

    while (candidates.length < maxCandidates) {
      final page = await tracks.listTracks(limit: pageSize, offset: offset);
      if (page.isEmpty) {
        break;
      }

      candidates.addAll(page);
      if (page.length < pageSize) {
        break;
      }
      offset += page.length;
    }

    return candidates;
  }

  double _recentTrackPenalty(int rank) {
    return switch (rank) {
      0 => -100,
      <= 2 => -60,
      <= 5 => -35,
      <= 10 => -18,
      _ => -8,
    };
  }

  double _repeatPenalty(
    WaveMode waveMode,
    int rank, {
    required bool artist,
  }) {
    final basePenalty = artist ? 10.0 : 7.0;
    final recencyMultiplier = rank <= 2 ? 1.4 : 1.0;
    final modeMultiplier = switch (waveMode) {
      WaveMode.focus => 1.8,
      WaveMode.discovery => 1.25,
      WaveMode.deepCuts => 1.1,
      WaveMode.balanced => 1,
      WaveMode.favorites => 0.5,
    };

    return basePenalty * recencyMultiplier * modeMultiplier;
  }

  double _skipPenalty(TrackUserState state, DateTime generatedAt) {
    final skipCount = state.skipCount;
    if (skipCount <= 0) {
      return 0;
    }

    var penalty = -((skipCount - 1).clamp(0, 8).toDouble() * 0.5);
    penalty = penalty.clamp(-4, 0).toDouble();

    final lastSkippedAt = state.lastSkippedAt;
    if (lastSkippedAt == null) {
      return penalty;
    }

    final age = generatedAt.difference(lastSkippedAt);
    if (age <= const Duration(days: 1)) {
      return penalty - 8;
    }
    if (age <= const Duration(days: 7)) {
      return penalty - 4;
    }
    return penalty - 1;
  }

  RecommendationScoreReason? _listeningSignal(
      PlaybackEvent event, Duration listened, DateTime now) {
    final strength = _listeningStrength(event, now);
    if (strength == 0) return null;
    final fraction = _listenedFraction(event, listened);
    if (event.type == PlaybackEventType.completed) {
      if (fraction == null || fraction < .65) return null;
      return RecommendationScoreReason(
        code: 'listened_completion',
        message: 'Большая часть трека недавно была прослушана.',
        weight: 4 * strength,
      );
    }
    if (listened >= const Duration(seconds: 45) ||
        fraction != null && fraction >= .5) {
      return null;
    }
    final early = listened < const Duration(seconds: 20) &&
        (fraction == null || fraction < .25);
    return RecommendationScoreReason(
      code: early ? 'early_skip' : 'partial_skip',
      message: early
          ? 'Трек недавно переключили вскоре после запуска.'
          : 'Трек недавно переключили после части прослушивания.',
      weight: (early ? -9 : -3) * strength,
    );
  }
}

double _listeningStrength(PlaybackEvent event, DateTime now) {
  final age = now.difference(event.occurredAt);
  if (age <= const Duration(days: 1)) return 1;
  if (age <= const Duration(days: 7)) return .5;
  if (age <= const Duration(days: 14)) return .25;
  return 0;
}

double? _listenedFraction(PlaybackEvent event, Duration? listened) {
  final duration = event.trackDuration;
  return listened == null || duration == null || duration <= Duration.zero
      ? null
      : listened.inMicroseconds / duration.inMicroseconds;
}

final class _RecommendationHistory {
  const _RecommendationHistory({
    required this.recentTrackRank,
    required this.recentArtistRank,
    required this.recentAlbumRank,
    required this.latestOutcome,
  });

  final Map<int, int> recentTrackRank;
  final Map<String, int> recentArtistRank;
  final Map<(String?, String), int> recentAlbumRank;
  final Map<int, PlaybackEvent> latestOutcome;

  int? artistRank(Set<String> artists) {
    int? nearest;
    for (final artist in artists) {
      final rank = recentArtistRank[artist];
      if (rank != null && (nearest == null || rank < nearest)) nearest = rank;
    }
    return nearest;
  }

  static _RecommendationHistory from({
    required Iterable<PlaybackEvent> recentEvents,
    required Map<int, Track> tracksById,
    required RecommendationArtistCredits artistCredits,
  }) {
    final recentTrackRank = <int, int>{};
    final recentArtistRank = <String, int>{};
    final recentAlbumRank = <(String?, String), int>{};
    final latestOutcome = <int, PlaybackEvent>{};
    var rank = 0;

    for (final event in recentEvents) {
      if (event.type == PlaybackEventType.skipped ||
          event.type == PlaybackEventType.completed) {
        final previous = latestOutcome[event.trackId];
        if (previous == null ||
            event.occurredAt.isAfter(previous.occurredAt) ||
            event.occurredAt.isAtSameMomentAs(previous.occurredAt) &&
                (event.id ?? -1) > (previous.id ?? -1)) {
          latestOutcome[event.trackId] = event;
        }
      }
      if (!_countsAsRecentListening(event.type)) {
        continue;
      }

      recentTrackRank.putIfAbsent(event.trackId, () => rank);

      final track = tracksById[event.trackId];
      for (final artist in artistCredits.forTrack(track)) {
        recentArtistRank.putIfAbsent(artist, () => rank);
      }

      final albumKey = recommendationAlbumKey(track);
      if (albumKey != null) {
        recentAlbumRank.putIfAbsent(albumKey, () => rank);
      }

      rank += 1;
    }

    return _RecommendationHistory(
      recentTrackRank: recentTrackRank,
      recentArtistRank: recentArtistRank,
      recentAlbumRank: recentAlbumRank,
      latestOutcome: latestOutcome,
    );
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

bool isExcludedFromRecommendations(TrackUserState? state) =>
    state != null && (state.isHidden || (state.rating ?? 5) <= 1);

(String?, String)? recommendationAlbumKey(Track? track) {
  final album = _normalizeKey(track?.album);
  if (album == null) return null;
  return (
    _normalizeKey(track?.albumArtist) ?? _normalizeKey(track?.artist),
    album
  );
}

String? _normalizeKey(String? value) {
  final normalized = value?.trim().toLowerCase();
  if (normalized == null || normalized.isEmpty) {
    return null;
  }
  return normalized;
}
