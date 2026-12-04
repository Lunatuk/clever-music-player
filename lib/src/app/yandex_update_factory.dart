import 'dart:ffi';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../android/android_download_workspace.dart';
import '../android/android_yandex_destination_guard.dart';
import '../android/android_yandex_download_pipeline.dart';
import '../diagnostics/diagnostics_service.dart';
import '../domain/repositories/repositories.dart';
import '../library/artwork_cache_service.dart';
import '../library_sync/downloaded_asset_checker.dart';
import '../library_sync/source_fingerprint_probe.dart';
import '../library_sync/yandex_connection_controller.dart';
import '../library_sync/yandex_credential_store.dart';
import '../library_sync/yandex_download_runner.dart';
import '../library_sync/yandex_library_client.dart';
import '../library_sync/yandex_http_transport.dart';
import '../library_sync/yandex_library_update_controller.dart';
import '../library_sync/yandex_local_copy_matcher.dart';
import '../library_sync/desktop_yandex_download_pipeline.dart';

YandexLibraryUpdateController createYandexUpdate({
  required AppRepositories repositories,
  required YandexConnectionController connection,
  required SourceFingerprintProbe Function() sourceFingerprintProbeFactory,
  required DiagnosticsService diagnostics,
}) =>
    YandexLibraryUpdateController(
        connection: connection,
        library: repositories.libraryFolders,
        plans: repositories.librarySync,
        settings: repositories.settings,
        backgroundJobs: Platform.isAndroid ? repositories.downloadJobs : null,
        supported: {Abi.windowsX64, Abi.androidArm64}.contains(Abi.current()),
        validateDestination: Abi.current() == Abi.androidArm64
            ? AndroidYandexDestinationGuard(settings: repositories.settings)
                .call
            : null,
        diagnostics: diagnostics,
        localMatcherFactory: () => YandexLocalCopyMatcher.forPlatform(
            repositories.librarySync as LocalDownloadCandidateRepository),
        checkerFactory: () => DownloadedAssetChecker(
            repository: repositories.downloadedAssets,
            probe: sourceFingerprintProbeFactory()),
        runnerFactory: () => YandexDownloadRunner(
            sessions: repositories.yandexSessions,
            credentials: const SecureYandexCredentialStore(),
            jobs: repositories.downloadJobs,
            readerFactory: (token) => YandexLibraryClient(
                token: token,
                diagnostics: diagnostics,
                transport: YandexHttpTransport(diagnostics: diagnostics)),
            pipelineFactory: (reader, control) async {
              control.throwIfCancelled();
              if (Platform.isAndroid) {
                final parent = await androidDownloadWorkspaceParent();
                control.throwIfCancelled();
                return AndroidYandexDownloadPipeline.open(
                    reader: reader,
                    temporaryParent: parent,
                    jobs: repositories.downloadJobs,
                    accounts: repositories.remoteLibrary,
                    imports: repositories.downloadImports,
                    retention: repositories.publicationRetention,
                    artworkCache: AppSupportArtworkCacheService(),
                    control: control,
                    diagnostics: diagnostics);
              }
              final support = await getApplicationSupportDirectory();
              control.throwIfCancelled();
              final parent = Directory(
                  p.join(support.path, 'CleverMusicPlayer', 'downloads'));
              await parent.create(recursive: true);
              control.throwIfCancelled();
              return DesktopYandexDownloadPipeline.open(
                  reader: reader,
                  temporaryParent: parent,
                  jobs: repositories.downloadJobs,
                  accounts: repositories.remoteLibrary,
                  imports: repositories.downloadImports,
                  retention: repositories.publicationRetention,
                  artworkCache: AppSupportArtworkCacheService(),
                  control: control,
                  diagnostics: diagnostics);
            }));
