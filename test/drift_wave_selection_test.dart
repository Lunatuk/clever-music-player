import 'package:clever_music_player/src/data/drift/app_database.dart';
import 'package:clever_music_player/src/data/repositories/drift_repositories.dart';
import 'package:clever_music_player/src/data/repositories/drift_wave_selection.dart';
import 'package:clever_music_player/src/domain/models/genre_filter.dart';
import 'package:clever_music_player/src/domain/models/models.dart';
import 'package:clever_music_player/src/library/library_track_variants.dart';
import 'package:clever_music_player/src/recommendation/recommendation_service.dart';
import 'package:clever_music_player/src/recommendation/wave_selection.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'Wave worker uses current SQLite data and keeps recording and genre rules',
      () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final repositories =
        DriftRepositories(database, shareDocumentFeedback: true);
    final now = DateTime.utc(2026);
    const size = 3133;
    final match = '2:${'a' * 64}';
    final evidence = LibraryVariantEvidence(audioMatches: {1: match, 2: match});
    await database.batch((batch) => batch.insertAll(database.tracks, [
          for (var id = 1; id <= size; id++)
            TracksCompanion.insert(
              id: Value(id),
              filePath: 'content://test/document/$id',
              title: Value('Song $id'),
              artist: Value(id == size || id == 2 ? 'Different' : 'Familiar'),
              album: Value(id == size || id == 2 ? 'Different' : 'Familiar'),
              genre: Value(id == 1 ? 'jazz' : 'rock'),
              addedAt: now,
              updatedAt: now,
            ),
        ]));
    final original = (await repositories.tracks.findById(1))!;
    final service = RecommendationService(
        tracks: repositories.tracks,
        trackUserState: repositories.trackUserState,
        playbackEvents: repositories.playbackEvents);
    final WaveSelectionRequest request = (
      filter: const GenreFilter(included: {'rock'}),
      evidence: evidence,
      current: original,
      excludedSources: const {},
      mode: WaveMode.balanced,
      generatedAt: now,
    );
    final inline = await loadWaveCandidates(service, request);
    final ranked = await loadDriftWaveCandidates(database, request,
        shareDocumentFeedback: true);
    expect(ranked.indexedCount, size);
    expect(ranked.recommendations, inline.recommendations);
    expect(ranked.recommendations.single.track.id, size);
    await repositories.trackUserState
        .upsertState(TrackUserState(trackId: size, rating: 1, updatedAt: now));
    final changed = await loadDriftWaveCandidates(database, request,
        shareDocumentFeedback: true);
    expect(changed.recommendations, isNotEmpty);
    expect(changed.recommendations.map((item) => item.track.id),
        isNot(contains(anyOf(1, 2, size))));
  });
}
