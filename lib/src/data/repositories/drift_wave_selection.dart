import '../../recommendation/recommendation_service.dart';
import '../../recommendation/wave_selection.dart';
import '../drift/app_database.dart';
import 'drift_repositories.dart';

/// Perform row conversion, SAF alias handling and ranking off the UI isolate.
/// Drift connects the worker to the existing database and closes it on return.
Future<WaveSelectionCandidates> loadDriftWaveCandidates(
  AppDatabase database,
  WaveSelectionRequest request, {
  required bool shareDocumentFeedback,
}) =>
    database.computeWithDatabase<WaveSelectionCandidates, AppDatabase>(
      connect: AppDatabase.new,
      computation: (connection) {
        final repositories = DriftRepositories(connection,
            shareDocumentFeedback: shareDocumentFeedback);
        return loadWaveCandidates(
          RecommendationService(
            tracks: repositories.tracks,
            trackUserState: repositories.trackUserState,
            playbackEvents: repositories.playbackEvents,
          ),
          request,
        );
      },
    );
