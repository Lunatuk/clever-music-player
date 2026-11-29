import '../android/android_yandex_schedule.dart';
import '../data/drift/app_database.dart';
import '../diagnostics/diagnostics_service.dart';
import '../domain/repositories/repositories.dart';
import '../library/custom_artwork_service.dart';
import '../library/audio_comparison.dart';
import '../library/directory_picker_service.dart';
import '../library/library_scanner_service.dart';
import '../library/library_track_variants.dart';
import '../library/library_controller.dart';
import '../library/library_management_service.dart';
import '../library_sync/downloaded_asset_checker.dart';
import '../library_sync/source_fingerprint_probe.dart';
import '../library_sync/yandex_connection_controller.dart';
import '../library_sync/yandex_credential_store.dart';
import '../library_sync/yandex_library_update_controller.dart';
import '../library_sync/yandex_update_schedule.dart';
import '../player/player_service.dart';
import '../queue/playback_queue_service.dart';
import '../queue/playback_session.dart';
import '../recommendation/recommendation_service.dart';
import '../smtc/smtc_service.dart';

import 'resource_cleanup.dart';
import 'yandex_update_factory.dart';

final class AppDependencies {
  AppDependencies({
    required this.database,
    required this.repositories,
    required this.recommendationService,
    required this.libraryScanner,
    required this.directoryPicker,
    required this.customArtwork,
    required this.playerService,
    required this.playbackQueue,
    required this.smtcService,
    this.diagnostics = const NoopDiagnosticsService(),
    this.libraryVariants,
    this.audioComparison,
    this.playbackSession,
    this.scheduleEnabled = false,
    this.isAndroid = false,
    LibraryController? libraryController,
    SourceFingerprintProbe Function()? sourceFingerprintProbeFactory,
    YandexConnectionController Function()? yandexConnectionFactory,
    YandexLibraryUpdateController Function()? yandexUpdateFactory,
  })  : _sourceFingerprintProbeFactory =
            sourceFingerprintProbeFactory ?? FileSourceFingerprintProbe.new,
        _yandexConnectionFactory = yandexConnectionFactory,
        _yandexUpdateFactory = yandexUpdateFactory,
        libraryController = libraryController ??
            LibraryController(
              directoryPicker: directoryPicker,
              scanFolder: libraryScanner.scanFolder,
              controlledScanFolder: libraryScanner.scanFolder,
              management: LibraryManagementService(
                libraryRepository: repositories.libraryFolders,
                scanFolder: libraryScanner.scanFolder,
                controlledScanFolder: libraryScanner.scanFolder,
              ),
              diagnostics: diagnostics,
            );

  final LibraryController libraryController;
  final LibraryVariantRepository? libraryVariants;
  final AudioComparisonService? audioComparison;
  AudioMatchRepository? get audioMatches => switch (libraryVariants) {
        final AudioMatchRepository matches => matches,
        _ => null,
      };
  final DiagnosticsService diagnostics;
  final AppDatabase database;
  final AppRepositories repositories;
  final RecommendationService recommendationService;
  final LibraryScannerService libraryScanner;
  final DirectoryPickerService directoryPicker;
  final CustomArtworkService customArtwork;
  final PlayerService playerService;
  final PlaybackQueueService playbackQueue;
  final PlaybackSession? playbackSession;
  final bool scheduleEnabled;
  final bool isAndroid;
  late final YandexUpdateSchedule? yandexSchedule = scheduleEnabled
      ? YandexUpdateSchedule(
          settings: repositories.settings,
          updates: () => yandexUpdate,
          installAndroidJob: isAndroid ? installAndroidYandexJob : null,
        )
      : null;
  final SmtcService smtcService;
  final SourceFingerprintProbe Function() _sourceFingerprintProbeFactory;
  DownloadedAssetChecker? _assetChecker;
  final YandexConnectionController Function()? _yandexConnectionFactory;
  YandexConnectionController? _yandexConnection;
  final YandexLibraryUpdateController Function()? _yandexUpdateFactory;
  YandexLibraryUpdateController? _yandexUpdate;
  YandexLibraryUpdateController get yandexUpdate {
    if (_closing != null) throw StateError('Приложение закрывается.');
    return _yandexUpdate ??= _yandexUpdateFactory?.call() ??
        createYandexUpdate(
            repositories: repositories,
            connection: yandexConnection,
            sourceFingerprintProbeFactory: _sourceFingerprintProbeFactory,
            diagnostics: diagnostics);
  }

  YandexConnectionController get yandexConnection {
    if (_closing != null) throw StateError('Приложение закрывается.');
    return _yandexConnection ??= _yandexConnectionFactory?.call() ??
        YandexConnectionController(
            repository: repositories.remoteLibrary,
            sessions: repositories.yandexSessions,
            diagnostics: diagnostics,
            credentials: const SecureYandexCredentialStore());
  }

  /// Lazy: ordinary playback does not open a hashing worker or read files.
  DownloadedAssetChecker get assetChecker {
    if (_closing != null) throw StateError('Приложение закрывается.');
    return _assetChecker ??= DownloadedAssetChecker(
        repository: repositories.downloadedAssets,
        probe: _sourceFingerprintProbeFactory());
  }

  Future<void>? _closing;

  Future<void> dispose() => _closing ??= _dispose();

  Future<void> _dispose() async {
    final scheduleClosing = yandexSchedule?.close();
    scheduleClosing?.ignore();
    final sessionClosing = playbackSession?.close();
    sessionClosing?.ignore();
    final updateClosing = _yandexUpdate?.close();
    updateClosing?.ignore();
    final yandexClosing = _yandexConnection?.close();
    yandexClosing?.ignore();
    final assetClosing = _assetChecker?.close();
    assetClosing?.ignore();
    // Admission closes synchronously before the first native cleanup await.
    final libraryClosing = Future<void>.sync(libraryController.close);
    libraryClosing.ignore();
    // Queue/media commands can await native loads. Begin every shutdown before
    // waiting, so player disposal can interrupt those loads without a cycle.
    final mediaClosing = Future<void>.sync(smtcService.dispose);
    mediaClosing.ignore();
    final queueClosing = Future<void>.sync(playbackQueue.dispose);
    queueClosing.ignore();
    final playerClosing = Future<void>.sync(playerService.dispose);
    playerClosing.ignore();
    final failure = await closeAppResources([
      AppCleanupAction(AppResource.mediaControls, () => mediaClosing),
      AppCleanupAction(AppResource.queue, () => queueClosing),
      AppCleanupAction(AppResource.player, () => playerClosing),
      AppCleanupAction(AppResource.library, () => libraryClosing),
      if (sessionClosing != null)
        AppCleanupAction(AppResource.playbackSession, () => sessionClosing),
      if (scheduleClosing != null)
        AppCleanupAction(AppResource.updateSchedule, () => scheduleClosing),
      if (assetClosing != null)
        AppCleanupAction(AppResource.assetVerification, () => assetClosing),
      if (yandexClosing != null)
        AppCleanupAction(AppResource.remoteLibrary, () => yandexClosing),
      if (updateClosing != null)
        AppCleanupAction(AppResource.libraryUpdate, () => updateClosing),
      AppCleanupAction(AppResource.database, database.close),
      AppCleanupAction(AppResource.diagnostics, diagnostics.flush),
    ], diagnostics);
    failure?.rethrowError();
  }
}
