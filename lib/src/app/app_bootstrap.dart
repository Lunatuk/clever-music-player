import 'dart:ffi';
import 'dart:io';

import '../android/android_audio_comparison_reader.dart';
import '../android/android_media_controls.dart';
import '../data/drift/app_database.dart';
import '../data/repositories/drift_repositories.dart';
import '../data/repositories/drift_library_variant_repository.dart';
import '../data/repositories/drift_wave_selection.dart';
import '../diagnostics/diagnostics_service.dart';
import '../domain/repositories/repositories.dart';
import '../library/artwork_cache_service.dart';
import '../library/audio_comparison.dart';
import '../library/custom_artwork_service.dart';
import '../library/directory_picker_service.dart';
import '../library/library_controller.dart';
import '../library/library_management_service.dart';
import '../library/library_scanner_service.dart';
import '../library/metadata_reader_service.dart';
import '../library_sync/source_fingerprint_probe.dart';
import '../player/player_service.dart';
import '../queue/playback_queue_service.dart';
import '../queue/playback_session.dart';
import '../recommendation/recommendation_service.dart';
import '../smtc/smtc_service.dart';
import 'app_dependencies.dart';
import 'resource_cleanup.dart';

final class LocalLibraryAdapters {
  const LocalLibraryAdapters(
      {required this.metadataReader,
      required this.artworkCache,
      required this.directoryPicker,
      required this.customArtwork,
      this.sourceFingerprintProbeFactory});
  final MetadataReaderService metadataReader;
  final ArtworkCacheService artworkCache;
  final DirectoryPickerService directoryPicker;
  final CustomArtworkService customArtwork;
  final SourceFingerprintProbe Function()? sourceFingerprintProbeFactory;
}

final class AppPlayerRuntime {
  const AppPlayerRuntime({required this.player, required this.initialize});
  final PlayerService player;
  final Future<void> Function() initialize;
}

/// Native construction lives behind this boundary. UI, queue and system media
/// controls receive the same logical player/queue, including its two decoders.
abstract interface class AppPlatformAdapters {
  Future<AppDatabase> openDatabase(DiagnosticsService diagnostics);
  LocalLibraryAdapters createLocalLibrary();
  Future<AppPlayerRuntime> createPlayer(
      AppRepositories repositories, DiagnosticsService diagnostics);
  SmtcService createMediaControls(PlayerService player,
      PlaybackQueueService queue, DiagnosticsService diagnostics);
}

Future<AppDependencies> bootstrapApplication(
    {required AppPlatformAdapters adapters,
    bool scheduleEnabled = false,
    DiagnosticsService diagnostics = const NoopDiagnosticsService()}) async {
  final owned = <AppCleanupAction>[];
  try {
    final local = adapters.createLocalLibrary();
    final database = await adapters.openDatabase(diagnostics);
    owned.add(AppCleanupAction(AppResource.database, database.close));
    // Force lazy open/migration while rollback still owns the connection.
    await database.customSelect('SELECT 1').get();
    final repositories =
        DriftRepositories(database, shareDocumentFeedback: Platform.isAndroid);
    final audioRevision = switch (Abi.current()) {
      Abi.windowsX64 => readDesktopAudioRevision,
      Abi.androidArm64 => readAndroidAudioRevision,
      _ => null,
    };
    final libraryVariants = DriftLibraryVariantRepository(
        database, repositories.settings,
        revisionReader: audioRevision);
    final recommendations = RecommendationService(
        tracks: repositories.tracks,
        trackUserState: repositories.trackUserState,
        playbackEvents: repositories.playbackEvents);
    final scanner = LibraryScannerService(
        libraryRepository: repositories.libraryFolders,
        trackRepository: repositories.tracks,
        settingsRepository: repositories.settings,
        metadataReader: local.metadataReader,
        artworkCache: local.artworkCache,
        diagnostics: diagnostics);
    final runtime = await adapters.createPlayer(repositories, diagnostics);
    owned.add(AppCleanupAction(AppResource.player, runtime.player.dispose));
    await runtime.initialize();
    final queue = PlaybackQueueService(
        playerService: runtime.player,
        tracks: repositories.tracks,
        trackUserState: repositories.trackUserState,
        playbackEvents: repositories.playbackEvents,
        recommendationService: recommendations,
        waveCandidates: (request) => loadDriftWaveCandidates(database, request,
            shareDocumentFeedback: Platform.isAndroid),
        libraryVariants: libraryVariants,
        settings: repositories.settings,
        diagnostics: diagnostics);
    owned.add(AppCleanupAction(AppResource.queue, queue.dispose));
    await queue.genres.restore();
    final library = LibraryController(
        directoryPicker: local.directoryPicker,
        scanFolder: scanner.scanFolder,
        controlledScanFolder: scanner.scanFolder,
        management: LibraryManagementService(
            libraryRepository: repositories.libraryFolders,
            scanFolder: scanner.scanFolder,
            controlledScanFolder: scanner.scanFolder),
        diagnostics: diagnostics);
    owned.add(AppCleanupAction(AppResource.library, library.close));
    final media =
        adapters.createMediaControls(runtime.player, queue, diagnostics);
    owned.add(AppCleanupAction(AppResource.mediaControls, media.dispose));
    if (media is AndroidMediaControlsService) {
      if (repositories.tracks case final TrackDetailsRepository details) {
        media.handler.useTrackDetails(details);
      }
    }
    await media.initialize();
    final session = runtime.player is PausedPlayerRestoration
        ? PlaybackSession(
            settings: repositories.settings,
            tracks: repositories.tracks as PlaybackSessionTrackRepository,
            player: runtime.player,
            queue: queue,
            diagnostics: diagnostics)
        : null;
    if (session != null) {
      owned.add(AppCleanupAction(AppResource.playbackSession, session.close));
      await session.restoreAndListen();
    }
    return AppDependencies(
        database: database,
        repositories: repositories,
        libraryVariants: libraryVariants,
        audioComparison: switch (Abi.current()) {
          Abi.windowsX64 => AudioComparisonService(openDesktopAudioComparison,
              revisionReader: audioRevision, diagnostics: diagnostics),
          Abi.androidArm64 => AudioComparisonService(
              AndroidAudioComparisonReader.open,
              revisionReader: audioRevision,
              diagnostics: diagnostics),
          _ => null,
        },
        recommendationService: recommendations,
        libraryScanner: scanner,
        directoryPicker: local.directoryPicker,
        customArtwork: local.customArtwork,
        playerService: runtime.player,
        playbackQueue: queue,
        playbackSession: session,
        scheduleEnabled: scheduleEnabled,
        isAndroid: Platform.isAndroid,
        smtcService: media,
        libraryController: library,
        sourceFingerprintProbeFactory: local.sourceFingerprintProbeFactory,
        diagnostics: diagnostics);
  } on Object catch (error, stack) {
    // Native disposal can release a command started by media initialization.
    // Start service shutdown together, but keep SQLite open until all settle.
    final closing = <AppCleanupAction>[];
    for (final action in owned.reversed) {
      if (action.resource == AppResource.database) {
        closing.add(action);
        continue;
      }
      final operation = Future<void>.sync(action.close);
      operation.ignore();
      closing.add(AppCleanupAction(action.resource, () => operation));
    }
    await closeAppResources(closing, diagnostics);
    // Cleanup failures are reported separately; keep the original startup cause.
    Error.throwWithStackTrace(error, stack);
  }
}
