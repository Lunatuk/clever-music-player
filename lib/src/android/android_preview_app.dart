import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../app/app_dependencies.dart';
import '../appearance/appearance_controller.dart';
import '../appearance/appearance_theme.dart';
import '../core/async_lifecycle.dart';
import '../diagnostics/diagnostics_service.dart';
import '../ui/library/audio_comparison_dialog.dart';
import '../ui/library/track_variants_dialog.dart';
import '../ui/track_display_helpers.dart';
import '../domain/models/track.dart';
import '../domain/models/track_user_state.dart';
import '../domain/repositories/playlist_repository.dart';
import '../domain/repositories/track_repository.dart';
import '../domain/repositories/track_user_state_repository.dart';
import '../library/artwork_cache_service.dart';
import '../library/library_track_list.dart';
import '../library/genre_preferences.dart';
import '../domain/models/genre_filter.dart';
import '../ui/genre_filter_button.dart';
import '../library/library_track_variants.dart';
import '../player/player_service.dart';
import '../player/playback_transitions.dart';
import '../player/player_state.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import 'android_import_controller.dart';
import 'android_import_metadata_cache.dart';
import 'android_download_storage_controller.dart';
import 'android_diagnostics_settings.dart';
import 'android_performance_diagnostics.dart';
import 'android_exact_copies.dart';
import 'android_exact_copies_screen.dart';
import 'android_recording_versions.dart';
import 'android_media_check_controller.dart';
import 'audio_documents.dart';
import 'android_media_controls.dart';
import 'android_folder_bookmarks.dart';
import 'android_now_playing_screen.dart';
import 'android_artist_link.dart';
import 'android_playback_progress.dart';
import 'android_playlists_screen.dart';
import 'android_queue_screen.dart';
import 'android_settings_screen.dart';
import 'android_source_fingerprint_probe.dart';
import 'android_track_actions.dart';
import 'android_track_editor.dart';
import 'android_wave_screen.dart';
import 'drift_android_folder_library.dart';
import 'android_yandex_settings_screen.dart';

/// Android entry point for the shared library, player and queue.
final class AndroidPreviewApp extends StatefulWidget {
  const AndroidPreviewApp(
      {super.key, required this.dependencies, this.bookmarks});
  final AppDependencies dependencies;
  final AndroidFolderBookmarks? bookmarks;
  @override
  State<AndroidPreviewApp> createState() => _AndroidPreviewAppState();
}

final class _AndroidPreviewAppState extends State<AndroidPreviewApp>
    with WidgetsBindingObserver {
  late final AndroidImportController _importer;
  late final AndroidFolderBookmarks _bookmarks;
  late final AndroidDownloadStorageController _downloadStorage;
  late final AndroidMediaCheckController _mediaCheck;
  late final AppearanceController _appearance;
  late final AndroidTrackEditor _trackEditor;
  late final AndroidExactCopies? _copies;
  late final AndroidRecordingVersions? _recordings;
  late final _updates = widget.dependencies.yandexUpdate;
  late final _tracks = widget.dependencies.repositories.tracks.watchAllTracks();
  late final _performance =
      AndroidPerformanceDiagnostics(widget.dependencies.diagnostics,
          activity: () => {
                DiagnosticField.playing:
                    widget.dependencies.playerService.isPlaying,
                DiagnosticField.preparing:
                    widget.dependencies.playerService.state.status ==
                        PlayerPlaybackStatus.loading,
                DiagnosticField.choosingNext:
                    widget.dependencies.playbackQueue.state.isChoosingNext,
                DiagnosticField.importing: _importer.busy,
                DiagnosticField.downloading: _updates.isWorking,
                DiagnosticField.checkingVersions: _recordings?.running ?? false,
                DiagnosticField.comparingAudio: _comparing,
              });
  bool _wasUpdating = false;
  bool _wasImporting = false;
  bool _inForeground = true;
  bool _comparing = false;
  Timer? _searchReview;
  String _reviewQuery = '';
  @override
  void initState() {
    super.initState();
    final tracks = widget.dependencies.repositories.tracks;
    _copies = tracks is ObservedTrackHashRepository
        ? AndroidExactCopies(
            tracks: tracks,
            hashes: tracks as ObservedTrackHashRepository,
            probe: AndroidSourceFingerprintProbe())
        : null;
    final comparison = widget.dependencies.audioComparison;
    final variants = widget.dependencies.libraryVariants;
    final matches = widget.dependencies.audioMatches;
    _recordings = comparison != null && variants != null && matches != null
        ? AndroidRecordingVersions(tracks, variants, matches, comparison,
            widget.dependencies.repositories.settings)
        : null;
    if (_copies != null || _recordings != null) {
      _updates.addListener(_checkAfterDownloads);
    }
    if (_recordings != null) WidgetsBinding.instance.addObserver(this);
    _trackEditor = AndroidTrackEditor(
        tracks: widget.dependencies.repositories.tracks,
        artwork: widget.dependencies.customArtwork);
    _appearance = AppearanceController(
        settings: widget.dependencies.repositories.settings);
    unawaited(_appearance.initialize());
    _mediaCheck = AndroidMediaCheckController(
        diagnostics: widget.dependencies.diagnostics);
    _bookmarks = widget.bookmarks ??
        AndroidFolderBookmarks(
            settings: widget.dependencies.repositories.settings,
            library: DriftAndroidFolderLibrary(widget.dependencies.database),
            access: const AndroidAudioDocuments());
    _downloadStorage = AndroidDownloadStorageController(
        diagnostics: widget.dependencies.diagnostics,
        settings: widget.dependencies.repositories.settings,
        onUseDestination: (tree, name) async {
          final updates = widget.dependencies.yandexUpdate;
          if (updates.isBusy) throw StateError('Обновление уже выполняется.');
          await _bookmarks.initialize();
          await _bookmarks.remember(tree, name: name);
          final id = _bookmarks.folderIdFor(tree);
          if (id == null) throw StateError('Папка не подключена.');
          await updates.configure(folderId: id);
          if (updates.folderId != id || updates.failure != null) {
            throw StateError('Папка не сохранена.');
          }
        },
        onClearDestination: () async {
          final updates = widget.dependencies.yandexUpdate;
          if (updates.isBusy) throw StateError('Обновление уже выполняется.');
          await updates.configure(clearFolder: true);
          if (updates.folderId != null || updates.failure != null) {
            throw StateError('Выбор папки не сброшен.');
          }
        });
    unawaited(_downloadStorage.initialize());
    unawaited(_bookmarks
        .initialize()
        .then((_) => _checkVersions())
        .catchError((Object error, StackTrace stack) {
      widget.dependencies.diagnostics
          .record(DiagnosticEvent.libraryOperationFailed, error: error);
    }));
    _importer = AndroidImportController(
        documents: const AndroidAudioDocuments(),
        imports:
            widget.dependencies.repositories.tracks as TrackImportRepository,
        artworkCache: AppSupportArtworkCacheService(),
        metadataCache:
            DriftAndroidImportMetadataCache(widget.dependencies.database),
        diagnostics: widget.dependencies.diagnostics,
        onImportCompleted: _scheduleVersionCheck,
        bookmarks: _bookmarks);
    _importer.addListener(_pauseReviewsForImport);
  }

  void _pauseReviewsForImport() {
    if (!_wasImporting && _importer.busy) unawaited(_recordings?.stop());
    _wasImporting = _importer.busy;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _inForeground = false;
      unawaited(_recordings?.stop());
    } else if (state == AppLifecycleState.resumed && !_inForeground) {
      _inForeground = true;
      _scheduleSearchReview(_reviewQuery);
    }
  }

  void _checkAfterDownloads() {
    final finished = _wasUpdating && !_updates.isBusy;
    if (!_wasUpdating && _updates.isBusy) unawaited(_recordings?.stop());
    _wasUpdating = _updates.isBusy;
    if (finished && (_updates.result?.completed ?? 0) > 0) {
      _scheduleVersionCheck();
    }
  }

  void _scheduleVersionCheck() =>
      unawaited(_checkVersions(query: _reviewQuery));

  void _scheduleSearchReview(String value) {
    _searchReview?.cancel();
    final query = _reviewQuery = value.trim();
    final recordings = _recordings;
    if (recordings == null) return;
    _searchReview = Timer(const Duration(milliseconds: 350), () async {
      await recordings.stop();
      if (_reviewQuery == query) {
        await _checkVersions(query: query, checkExact: false);
      }
    });
  }

  Future<void> _checkVersions(
      {String query = '', bool checkExact = true}) async {
    try {
      if (checkExact) await _copies?.checkMissing();
      final recordings = _recordings;
      if (recordings != null &&
          mounted &&
          _inForeground &&
          !_comparing &&
          !_importer.busy &&
          !_updates.isBusy) {
        await recordings.check(query: query);
      }
    } on Object catch (error) {
      widget.dependencies.diagnostics
          .record(DiagnosticEvent.libraryOperationFailed, error: error);
    }
  }

  @override
  void dispose() {
    _performance.dispose();
    _searchReview?.cancel();
    _importer.removeListener(_pauseReviewsForImport);
    WidgetsBinding.instance.removeObserver(this);
    if (_copies != null || _recordings != null) {
      _updates.removeListener(_checkAfterDownloads);
    }
    // Stop accepting appearance edits immediately. Let import/native shutdown
    // start before awaiting SQLite writes, then drain them before closing DB.
    final appearanceClosing = _appearance.close();
    appearanceClosing.ignore();
    final copiesClosing = _copies?.close();
    copiesClosing?.ignore();
    final recordingClosing = _recordings?.stop();
    recordingClosing?.ignore();
    unawaited(finishCleanup([
      _importer.close,
      _downloadStorage.close,
      _bookmarks.close,
      _mediaCheck.close,
      () async => await copiesClosing,
      () async => await recordingClosing,
      () async => _importer.dispose(),
      () async => _bookmarks.dispose(),
      () async => _downloadStorage.dispose(),
      () async => _mediaCheck.dispose(),
      () async => _copies?.dispose(),
      () => appearanceClosing,
      () async => _appearance.dispose(),
      widget.dependencies.dispose,
    ]).catchError((Object error, StackTrace stack) {
      widget.dependencies.diagnostics
          .record(DiagnosticEvent.appCleanupFailed, error: error);
    }));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: _appearance,
      builder: (context, _) => MaterialApp(
            title: 'Clever Music Player',
            debugShowCheckedModeBanner: false,
            themeMode: appearanceThemeMode(_appearance.value.mode),
            theme: createAppearanceTheme(_appearance.value, Brightness.light),
            darkTheme:
                createAppearanceTheme(_appearance.value, Brightness.dark),
            themeAnimationDuration:
                (MediaQuery.maybeOf(context)?.disableAnimations ??
                        WidgetsBinding.instance.platformDispatcher
                            .accessibilityFeatures.disableAnimations)
                    ? Duration.zero
                    : appearanceDuration(_appearance.value.motion),
            home: AndroidLibraryScreen(
                performance: _performance,
                appearance: _appearance,
                copies: _copies,
                importer: _importer,
                tracks: _tracks,
                libraryVariants: widget.dependencies.libraryVariants,
                feedbackRepository:
                    widget.dependencies.repositories.trackUserState,
                playlists: widget.dependencies.repositories.playlists,
                trackEditor: _trackEditor,
                queue: widget.dependencies.playbackQueue,
                compareAudio: widget.dependencies.audioComparison == null
                    ? null
                    : _compareAudio,
                onLibrarySearch: _scheduleSearchReview,
                onLibraryScroll: _recordings?.setScrolling,
                player: widget.dependencies.playerService,
                playTrack: (track, visible) => widget.dependencies.playbackQueue
                    .playLibraryTrack(track: track, visibleTracks: visible),
                previous: widget.dependencies.playbackQueue.previous,
                next: widget.dependencies.playbackQueue.next,
                sourceSettings: (context) => AndroidYandexSettingsScreen(
                    connection: widget.dependencies.yandexConnection,
                    updates: widget.dependencies.yandexUpdate,
                    schedule: widget.dependencies.yandexSchedule,
                    storage: _downloadStorage,
                    media: _mediaCheck,
                    diagnostics: widget.dependencies.diagnostics),
                stop: (widget.dependencies.smtcService
                        as AndroidMediaControlsService)
                    .stop),
          ));

  Future<void> _compareAudio(BuildContext context, String query,
      LibraryVariantEvidence evidence) async {
    if (_comparing) return;
    _comparing = true;
    _searchReview?.cancel();
    try {
      await _recordings?.stop();
      final comparison = widget.dependencies.audioComparison!;
      final tracks =
          await widget.dependencies.repositories.tracks.watchAllTracks().first;
      if (!context.mounted) return;
      await showAudioComparisonDialog(context,
          tracks: tracks,
          comparison: comparison,
          matches: widget.dependencies.audioMatches,
          evidence: evidence,
          searchQuery: query);
    } finally {
      _comparing = false;
      if (mounted && _reviewQuery.isNotEmpty) {
        _scheduleSearchReview(_reviewQuery);
      }
    }
  }
}

final class AndroidLibraryScreen extends StatefulWidget {
  const AndroidLibraryScreen(
      {super.key,
      required this.importer,
      required this.tracks,
      required this.player,
      required this.playTrack,
      required this.previous,
      required this.next,
      this.sourceSettings,
      this.performance,
      this.stop,
      this.appearance,
      this.copies,
      this.startOnWave = true,
      this.libraryVariants,
      this.feedbackRepository,
      this.playlists,
      this.trackEditor,
      this.queue,
      this.onLibrarySearch,
      this.onLibraryScroll,
      this.compareAudio});
  final AppearanceController? appearance;
  final AndroidExactCopies? copies;
  final bool startOnWave;
  final AndroidImportController importer;
  final Stream<List<Track>> tracks;
  final PlayerService player;
  final Future<void> Function(Track, List<Track>) playTrack;
  final Future<void> Function() previous, next;
  final WidgetBuilder? sourceSettings;
  final AndroidPerformanceDiagnostics? performance;
  final Future<void> Function()? stop;
  final LibraryVariantRepository? libraryVariants;
  final TrackUserStateRepository? feedbackRepository;
  final PlaylistRepository? playlists;
  final AndroidTrackEditor? trackEditor;
  final PlaybackQueueService? queue;
  final ValueChanged<String>? onLibrarySearch;
  final ValueChanged<bool>? onLibraryScroll;
  final Future<void> Function(BuildContext, String, LibraryVariantEvidence)?
      compareAudio;
  @override
  State<AndroidLibraryScreen> createState() => _AndroidLibraryScreenState();
}

enum _AndroidTab { library, wave, playlists }

enum _ImportAction { files, folder }

typedef _LibraryViewOptions = ({
  String query,
  LibraryTrackSortOption sort,
  _FeedbackFilter filter,
  GenreFilter genres,
  bool showCopies,
  String? artist,
});

enum _FeedbackFilter {
  all('Все треки', null),
  favorites('Избранное', TrackFeedback.like),
  disliked('Не нравится', TrackFeedback.dislike);

  const _FeedbackFilter(this.label, this.feedback);
  final String label;
  final TrackFeedback? feedback;
}

final class _AndroidLibraryScreenState extends State<AndroidLibraryScreen>
    with TickerProviderStateMixin {
  final _search = TextEditingController();
  late final _AndroidTab _homeTab;
  late final Set<_AndroidTab> _visited;
  late _AndroidTab _tab;
  bool _showCopies = false;
  late final _panel = AnimationController(vsync: this);
  late final _tabMotion = AnimationController(vsync: this, value: 1);
  double _dragOrigin = 0, _dragDelta = 0;
  String? _artist;
  String _query = '';
  String? _dismissedImportMessage;
  LibraryTrackSortOption _sort = LibraryTrackSortOption.title;
  _FeedbackFilter _filter = _FeedbackFilter.all;
  late Stream<Track?> _playingTracks =
      widget.player.stateStream.map((state) => state.currentTrack).distinct();
  Stream<LibraryVariantEvidence>? _variantEvidenceStream;
  Stream<Map<int, TrackFeedback>>? _feedbackStream;
  List<Track>? _feedbackTracks;
  List<int> _feedbackIds = const [];
  (
    List<Track>,
    LibraryVariantEvidence,
    Map<int, TrackFeedback>?,
    _LibraryViewOptions
  )? _viewInput;
  LibraryTrackView? _cachedView;
  Map<Object, int> _rowIndices = const {};
  bool _libraryScrolling = false;
  bool _deferredLibraryUpdate = false;

  @override
  void initState() {
    super.initState();
    _homeTab =
        widget.startOnWave && widget.queue != null && widget.playlists != null
            ? _AndroidTab.wave
            : _AndroidTab.library;
    _tab = _homeTab;
    widget.performance?.screen = _tab.index;
    _visited = {_tab};
    _showCopies = widget.copies?.showCopies ?? false;
    widget.copies?.addListener(_onCopiesChanged);
    _variantEvidenceStream = widget.libraryVariants?.watchEvidence();
    widget.queue?.genres.addListener(_onGenresChanged);
  }

  @override
  void didUpdateWidget(AndroidLibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.copies, widget.copies)) {
      oldWidget.copies?.removeListener(_onCopiesChanged);
      widget.copies?.addListener(_onCopiesChanged);
      _showCopies = widget.copies?.showCopies ?? false;
    }
    if (!identical(oldWidget.player, widget.player)) {
      _playingTracks = widget.player.stateStream
          .map((state) => state.currentTrack)
          .distinct();
    }
    if (!identical(oldWidget.queue, widget.queue)) {
      oldWidget.queue?.genres.removeListener(_onGenresChanged);
      widget.queue?.genres.addListener(_onGenresChanged);
    }
    if (!identical(oldWidget.libraryVariants, widget.libraryVariants)) {
      _variantEvidenceStream = widget.libraryVariants?.watchEvidence();
    }
    if (!identical(oldWidget.feedbackRepository, widget.feedbackRepository)) {
      _feedbackStream = null;
      _feedbackTracks = null;
    }
  }

  Stream<Map<int, TrackFeedback>>? _watchFeedback(List<Track> tracks) {
    final repository = widget.feedbackRepository;
    if (repository == null || identical(_feedbackTracks, tracks)) {
      return _feedbackStream;
    }
    _feedbackTracks = tracks;
    final ids = tracks.map((track) => track.id).whereType<int>().toList()
      ..sort();
    if (_feedbackStream == null || !listEquals(ids, _feedbackIds)) {
      _feedbackIds = ids;
      _feedbackStream = repository
          .watchTrackStatesByTrackIds(ids)
          .map((states) => {
                for (final entry in states.entries)
                  if (androidTrackFeedback(entry.value) case final item?)
                    entry.key: item,
              })
          .distinct(mapEquals);
    }
    return _feedbackStream;
  }

  LibraryTrackView _trackView(List<Track> tracks,
      LibraryVariantEvidence evidence, Map<int, TrackFeedback> feedback) {
    final filter = _filter.feedback;
    final genres =
        widget.queue?.genres[GenreScope.library] ?? const GenreFilter();
    final options = (
      query: _query,
      sort: _sort,
      filter: _filter,
      genres: genres,
      showCopies: _showCopies,
      artist: _artist,
    );
    final input = (tracks, evidence, filter == null ? null : feedback, options);
    if (input == _viewInput) return _cachedView!;
    // Background index writes can otherwise regenerate and reorder thousands
    // of rows while the user is dragging or a fling is still moving.
    if (_libraryScrolling && options == _viewInput?.$4) {
      _deferredLibraryUpdate = true;
      return _cachedView!;
    }
    if (options.filter != _viewInput?.$4.filter ||
        options.artist != _viewInput?.$4.artist) {
      _setLibraryScrolling(false);
    }
    final view = buildLibraryTrackView(
        tracks: tracks.where((track) =>
            _matchesArtist(track, _artist) &&
            (filter == null || feedback[track.id] == filter)),
        searchQuery: _query,
        showMissingTracks: false,
        showExactCopies: _showCopies,
        sortOption: _sort,
        evidence: evidence,
        genreFilter: genres);
    _viewInput = input;
    _cachedView = view;
    _deferredLibraryUpdate = false;
    _rowIndices = {
      for (var index = 0; index < view.tracks.length; index++)
        _rowIdentity(view, view.tracks[index]): index,
    };
    return view;
  }

  Object _rowIdentity(LibraryTrackView view, Track track) =>
      view.versions[track.filePath]?.identity ?? track.id ?? track.filePath;

  bool _onLibraryScroll(ScrollNotification notification) {
    if (notification.depth == 0) {
      if (notification is ScrollStartNotification) {
        _setLibraryScrolling(true);
      } else if (notification is ScrollEndNotification) {
        _setLibraryScrolling(false);
        if (_deferredLibraryUpdate) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_libraryScrolling && _deferredLibraryUpdate) {
              setState(() {});
            }
          });
        }
      }
    }
    return false;
  }

  void _setLibraryScrolling(bool scrolling) {
    if (_libraryScrolling == scrolling) return;
    _libraryScrolling = scrolling;
    widget.onLibraryScroll?.call(scrolling);
  }

  void _onGenresChanged() {
    if (mounted &&
        !identical(
            _viewInput?.$4.genres, widget.queue?.genres[GenreScope.library])) {
      setState(() {});
    }
  }

  Future<List<Track>> _libraryGenreTracks() async {
    final input = _viewInput;
    if (input == null) return const [];
    final (tracks, evidence, feedback, options) = input;
    return buildLibraryTrackView(
      tracks: tracks.where((track) =>
          _matchesArtist(track, options.artist) &&
          (options.filter.feedback == null ||
              feedback?[track.id] == options.filter.feedback)),
      searchQuery: options.query,
      showMissingTracks: false,
      showExactCopies: options.showCopies,
      sortOption: options.sort,
      evidence: evidence,
    ).tracks;
  }

  @override
  void dispose() {
    widget.copies?.removeListener(_onCopiesChanged);
    widget.queue?.genres.removeListener(_onGenresChanged);
    _search.dispose();
    _panel.dispose();
    _tabMotion.dispose();
    super.dispose();
  }

  void _onCopiesChanged() {
    final show = widget.copies?.showCopies ?? false;
    if (mounted && show != _showCopies) setState(() => _showCopies = show);
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _query = '');
    widget.onLibrarySearch?.call('');
  }

  Future<void> _command(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content:
                Text('Не удалось выполнить действие. Попробуйте ещё раз.')));
      }
    }
  }

  Widget _trackActions(Track track, TrackFeedback? feedback,
      {bool nowPlaying = false}) {
    final queue = widget.queue;
    if (queue == null) return const SizedBox.shrink();
    return AndroidTrackActions(
        track: track,
        feedback: feedback,
        queue: queue,
        playlists: widget.playlists,
        editor: widget.trackEditor,
        nowPlaying: nowPlaying);
  }

  Widget _nowPlayingFeedback(Track track) {
    final queue = widget.queue;
    if (queue == null || track.id == null) return const SizedBox.shrink();
    return StreamBuilder<QueueState>(
      stream: queue.stateStream,
      initialData: queue.state,
      builder: (context, snapshot) {
        final state = snapshot.data ?? queue.state;
        final feedback = state.currentTrack?.id == track.id
            ? androidTrackFeedback(state.currentTrackUserState)
            : null;
        return _trackActions(track, feedback, nowPlaying: true);
      },
    );
  }

  Widget _nowPlayingSummary(Track track) {
    final theme = Theme.of(context);
    final summary = Row(children: [
      _Cover(track: track, size: 44),
      const SizedBox(width: 8),
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(track.displayTitle,
                style: theme.textTheme.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            AndroidArtistLink(
                track: track,
                onArtist: _openArtist,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    ]);
    final queue = widget.queue;
    if (queue == null) return summary;
    return Tooltip(
      message: 'Открыть полный плеер',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: _openNowPlaying,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: summary,
        ),
      ),
    );
  }

  void _setPlayerExpanded(bool expanded) {
    if (widget.queue == null) return;
    final duration = AppearanceTokens.of(context).duration(context, 300);
    final target = expanded ? 1.0 : 0.0;
    if (duration == Duration.zero) {
      _panel.value = target;
    } else {
      _panel.animateTo(target, duration: duration, curve: Curves.easeOutCubic);
    }
  }

  void _openNowPlaying() => _setPlayerExpanded(true);

  Widget _playerGesture(Widget child, {required bool expand}) {
    if (widget.queue == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: (_) {
        _panel.stop();
        _dragOrigin = _panel.value;
        _dragDelta = 0;
      },
      onVerticalDragUpdate: (details) {
        _dragDelta += details.primaryDelta ?? 0;
        if (AppearanceTokens.of(context).duration(context) != Duration.zero) {
          _panel.value = (_dragOrigin - _dragDelta / _playerTravel(context))
              .clamp(0.0, 1.0);
        }
      },
      onVerticalDragCancel: () => _setPlayerExpanded(!expand),
      onVerticalDragEnd: (details) {
        final distance = _dragDelta * (expand ? -1 : 1);
        final speed = (details.primaryVelocity ?? 0) * (expand ? -1 : 1);
        final completed = distance >= 52 || (distance >= 14 && speed >= 380);
        _setPlayerExpanded(completed ? expand : !expand);
      },
      child: child,
    );
  }

  double _playerTravel(BuildContext context) =>
      (MediaQuery.sizeOf(context).height - 72).clamp(180.0, 3000.0);

  static bool _matchesArtist(Track track, String? artist) =>
      artist == null ||
      track.artist?.trim().toLowerCase() == artist.toLowerCase();

  void _openArtist(String artist) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    _setPlayerExpanded(false);
    _search.clear();
    widget.onLibrarySearch?.call('');
    setState(() {
      _artist = artist;
      _query = '';
      _filter = _FeedbackFilter.all;
    });
    _selectTab(_AndroidTab.library);
  }

  List<Widget> _playbackButtons(PlayerState state) => [
        IconButton(
            tooltip: 'Предыдущий трек',
            onPressed: () => _command(widget.previous),
            icon: const Icon(Icons.skip_previous_rounded)),
        IconButton.filled(
            tooltip: state.isPlaying ? 'Пауза' : 'Воспроизвести',
            onPressed: () => _command(
                state.isPlaying ? widget.player.pause : widget.player.play),
            icon: Icon(state.isPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded)),
        IconButton(
            tooltip: 'Следующий трек',
            onPressed: () => _command(widget.next),
            icon: const Icon(Icons.skip_next_rounded)),
      ];

  void _selectTab(_AndroidTab tab) {
    if (_tab == tab) return;
    if (_tab == _AndroidTab.library) _setLibraryScrolling(false);
    FocusScope.of(context).unfocus();
    setState(() {
      _visited.add(tab);
      widget.performance?.flushWindow();
      widget.performance?.screen = tab.index;
      _tab = tab;
    });
    final duration = AppearanceTokens.of(context).duration(context, 205);
    if (duration == Duration.zero) {
      _tabMotion.value = 1;
    } else {
      _tabMotion.duration = duration;
      _tabMotion.forward(from: 0);
    }
  }

  void _openSettings() {
    final player = widget.player;
    final queue = widget.queue;
    final copies = widget.copies;
    final performance = widget.performance;
    performance?.flushWindow();
    performance?.screen = 3;
    unawaited(Navigator.of(context)
        .push(appearanceRoute<void>(
            context,
            (_) => AndroidSettingsScreen(
                  importer: widget.importer,
                  refreshLibrary: () =>
                      unawaited(_command(widget.importer.refreshSavedFolders)),
                  sourceSettings: widget.sourceSettings,
                  diagnosticsScreen: performance == null
                      ? null
                      : (_) => Scaffold(
                            appBar: AppBar(title: const Text('Диагностика')),
                            body: SafeArea(
                              child: ListView(
                                padding: const EdgeInsets.all(16),
                                children: [
                                  AndroidDiagnosticsSettings(
                                      diagnostics: performance.journal,
                                      performance: performance),
                                ],
                              ),
                            ),
                          ),
                  appearance: widget.appearance,
                  copiesScreen: copies == null
                      ? null
                      : (_) => AndroidExactCopiesScreen(
                          copies: copies, importer: widget.importer),
                  queueScreen: queue == null
                      ? null
                      : (_) => AndroidQueueScreen(
                          queue: queue, onArtist: _openArtist),
                  playback: player is PlaybackTransitions
                      ? player as PlaybackTransitions
                      : null,
                )))
        .whenComplete(() {
      if (!mounted) return;
      performance?.flushWindow();
      performance?.screen = _tab.index;
    }));
  }

  void _openQueue() {
    final queue = widget.queue;
    if (queue == null) return;
    Navigator.of(context).push(appearanceRoute<void>(context,
        (_) => AndroidQueueScreen(queue: queue, onArtist: _openArtist)));
  }

  PreferredSizeWidget _libraryHeader() => AppBar(
        automaticallyImplyLeading: false,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text('Моя музыка'),
        ),
        actions: [
          ListenableBuilder(
            listenable: widget.importer,
            builder: (context, _) {
              final importer = widget.importer;
              if (!importer.supportsFolders) {
                return IconButton(
                  tooltip: 'Добавить музыку',
                  onPressed: importer.busy
                      ? null
                      : () => _command(importer.importSelection),
                  icon: const Icon(Icons.add_rounded),
                );
              }
              return PopupMenuButton<_ImportAction>(
                key: const ValueKey('android-library-import'),
                tooltip: 'Добавить музыку',
                enabled: !importer.busy,
                icon: const Icon(Icons.add_rounded),
                onSelected: (action) => _command(action == _ImportAction.folder
                    ? importer.importFolder
                    : importer.importSelection),
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: _ImportAction.folder,
                    child: Text('Добавить папку'),
                  ),
                  PopupMenuItem(
                    value: _ImportAction.files,
                    child: Text('Выбрать файлы'),
                  ),
                ],
              );
            },
          ),
          IconButton(
            tooltip: 'Настройки',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final short = MediaQuery.sizeOf(context).height < 500;
    final queue = widget.queue;
    final playlists = widget.playlists;
    final library = Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: _libraryHeader(),
      body: SafeArea(
          top: false, bottom: false, child: _libraryContents(keyboard)),
    );
    final hasTabs = queue != null && playlists != null;
    final onWave = hasTabs && _tab == _AndroidTab.wave;
    final screen = Scaffold(
      extendBody: onWave,
      body: hasTabs
          ? IndexedStack(
              index: _tab.index,
              sizing: StackFit.expand,
              children: [
                _tabBody(_AndroidTab.library, (_) => library),
                _tabBody(
                    _AndroidTab.wave,
                    (_) => AndroidWaveScreen(
                          performance: widget.performance,
                          player: widget.player,
                          queue: queue,
                          playlists: playlists,
                          editor: widget.trackEditor,
                          stop: widget.stop,
                          onSettings: _openSettings,
                          onOpenPlayer: _openNowPlaying,
                          onArtist: _openArtist,
                          playerGesture: (child) =>
                              _playerGesture(child, expand: true),
                        )),
                _tabBody(
                    _AndroidTab.playlists,
                    (_) => AndroidPlaylistsScreen(
                          repository: playlists,
                          queue: queue,
                          editor: widget.trackEditor,
                          onArtist: _openArtist,
                          embedded: true,
                        )),
              ],
            )
          : library,
      bottomNavigationBar: keyboard
          ? null
          : SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!onWave) _miniPlayer(),
                  if (hasTabs)
                    NavigationBar(
                      height: short ? 52 : 64,
                      backgroundColor: onWave
                          ? Theme.of(context)
                              .colorScheme
                              .surface
                              .withValues(alpha: .24)
                          : null,
                      elevation: onWave ? 0 : null,
                      labelBehavior: short
                          ? NavigationDestinationLabelBehavior.alwaysHide
                          : NavigationDestinationLabelBehavior.alwaysShow,
                      animationDuration:
                          AppearanceTokens.of(context).duration(context),
                      selectedIndex: _tab.index,
                      onDestinationSelected: (index) =>
                          _selectTab(_AndroidTab.values[index]),
                      destinations: const [
                        NavigationDestination(
                          icon: Icon(Icons.library_music_outlined),
                          selectedIcon: Icon(Icons.library_music_rounded),
                          label: 'Медиатека',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.graphic_eq_outlined),
                          selectedIcon: Icon(Icons.graphic_eq_rounded),
                          label: 'Волна',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.queue_music_outlined),
                          selectedIcon: Icon(Icons.queue_music_rounded),
                          label: 'Плейлисты',
                        ),
                      ],
                    ),
                ],
              ),
            ),
    );
    final panel = queue == null
        ? null
        : _playerGesture(
            AndroidNowPlayingScreen(
              key: const ValueKey('android-expanded-player'),
              player: widget.player,
              queue: queue,
              playlists: playlists,
              editor: widget.trackEditor,
              stop: widget.stop,
              onArtist: _openArtist,
              onCollapse: () => _setPlayerExpanded(false),
              collapseGesture: (child) => _playerGesture(child, expand: false),
            ),
            expand: false,
          );
    return AnimatedBuilder(
      animation: _panel,
      child: screen,
      builder: (context, child) {
        final visible = panel != null && _panel.value > 0;
        return PopScope(
          canPop: !visible && (!hasTabs || _tab == _homeTab),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (visible) {
              _setPlayerExpanded(false);
            } else if (hasTabs) {
              _selectTab(_homeTab);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: _panel.value == 1,
                child: TickerMode(
                  enabled: _panel.value < 1,
                  child: ExcludeFocus(
                    excluding: visible,
                    child: ExcludeSemantics(
                      excluding: visible,
                      child: IgnorePointer(ignoring: visible, child: child),
                    ),
                  ),
                ),
              ),
              if (visible)
                Transform.translate(
                  offset:
                      Offset(0, _playerTravel(context) * (1 - _panel.value)),
                  child: panel,
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _tabBody(_AndroidTab tab, WidgetBuilder buildPage) {
    if (!_visited.contains(tab)) return const SizedBox.shrink();
    final active = _tab == tab;
    final page = buildPage(context);
    return TickerMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: FadeTransition(
          opacity: active ? _tabMotion : const AlwaysStoppedAnimation(1.0),
          child: page,
        ),
      ),
    );
  }

  Widget _libraryControls(bool keyboard) {
    final search = TextField(
      key: const ValueKey('android-library-search'),
      controller: _search,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => FocusScope.of(context).unfocus(),
      onChanged: (value) {
        setState(() => _query = value);
        widget.onLibrarySearch?.call(value);
      },
      decoration: InputDecoration(
        labelText: 'Поиск',
        hintText: 'Трек, исполнитель, альбом',
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: 'Очистить поиск',
                onPressed: _clearSearch,
                icon: const Icon(Icons.close_rounded),
              ),
      ),
    );
    final actions = <Widget>[
      PopupMenuButton<LibraryTrackSortOption>(
          key: const ValueKey('android-library-sort'),
          tooltip: 'Сортировка треков',
          initialValue: _sort,
          onSelected: (value) => setState(() => _sort = value),
          icon: const Icon(Icons.sort_rounded),
          itemBuilder: (_) => [
                for (final option in const [
                  LibraryTrackSortOption.title,
                  LibraryTrackSortOption.artist,
                  LibraryTrackSortOption.album,
                  LibraryTrackSortOption.recentlyAdded,
                ])
                  CheckedPopupMenuItem(
                      value: option,
                      checked: _sort == option,
                      child: Text(option.label)),
              ]),
      if (widget.queue case final queue?)
        GenreFilterButton(
          preferences: queue.genres,
          scope: GenreScope.library,
          loadTracks: _libraryGenreTracks,
          compact: true,
        ),
      if (widget.compareAudio != null)
        IconButton(
          tooltip: 'Сравнить аудио',
          onPressed: () => _command(() => widget.compareAudio!(context, _query,
              _viewInput?.$2 ?? const LibraryVariantEvidence())),
          icon: const Icon(Icons.compare_arrows),
        ),
    ];
    final hasFeedback = widget.feedbackRepository != null;
    final short = MediaQuery.sizeOf(context).height < 500;
    return LayoutBuilder(builder: (context, constraints) {
      final stacked = constraints.maxWidth < 430 && _largeText(context);
      final tools = Column(
        children: [
          Row(children: [
            Expanded(child: search),
            if (!keyboard && !stacked) ...actions,
          ]),
          if (!keyboard && stacked)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (hasFeedback)
                  Expanded(
                    child: PopupMenuButton<_FeedbackFilter>(
                      tooltip: 'Фильтр по оценкам',
                      initialValue: _filter,
                      onSelected: (value) => setState(() => _filter = value),
                      itemBuilder: (_) => [
                        for (final filter in _FeedbackFilter.values)
                          CheckedPopupMenuItem(
                            value: filter,
                            checked: filter == _filter,
                            child: Text(filter.label),
                          ),
                      ],
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(_filter.label,
                                style: Theme.of(context).textTheme.labelLarge),
                          ),
                        ),
                      ),
                    ),
                  ),
                ...actions,
              ],
            ),
        ],
      );
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, short ? 0 : 8, 8, short ? 0 : 8),
            child: tools,
          ),
          if (hasFeedback && !keyboard && !stacked)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                for (final filter in _FeedbackFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(filter.label),
                      selected: filter == _filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ),
              ]),
            ),
        ],
      );
    });
  }

  bool _largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(16) >= 24;

  Widget _libraryContents(bool keyboard) => Column(children: [
        _libraryControls(keyboard),
        if (_artist case final artist?)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: InputChip(
                label:
                    Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                deleteButtonTooltipMessage: 'Сбросить фильтр исполнителя',
                onDeleted: () => setState(() => _artist = null),
              ),
            ),
          ),
        if (!keyboard)
          ListenableBuilder(
              listenable: widget.importer,
              builder: (context, _) {
                final importer = widget.importer;
                final message = importer.message;
                if (importer.busy) _dismissedImportMessage = null;
                return Column(mainAxisSize: MainAxisSize.min, children: [
                  if (importer.busy)
                    LinearProgressIndicator(
                        value: importer.folderImport || importer.total == 0
                            ? null
                            : importer.processed / importer.total),
                  if (importer.busy)
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            children: [
                              Text(
                                  importer.cancelling
                                      ? 'Остановка импорта…'
                                      : importer.folderImport
                                          ? 'Найдено: ${importer.total} · Обработано: ${importer.processed}'
                                          : 'Обработано: ${importer.processed} / ${importer.total}',
                                  style: Theme.of(context).textTheme.bodySmall),
                              TextButton(
                                  onPressed: importer.canCancel
                                      ? () => _command(importer.cancel)
                                      : null,
                                  child: const Text('Остановить импорт')),
                            ])),
                  if (message != null && message != _dismissedImportMessage)
                    Padding(
                        padding: const EdgeInsets.only(left: 16, right: 8),
                        child: Row(children: [
                          Expanded(
                              child: Text(message,
                                  style:
                                      Theme.of(context).textTheme.bodySmall)),
                          if (!importer.busy)
                            IconButton(
                              tooltip: 'Скрыть результат обновления',
                              onPressed: () => setState(
                                  () => _dismissedImportMessage = message),
                              icon: const Icon(Icons.close_rounded),
                            ),
                        ])),
                ]);
              }),
        Expanded(
            child: StreamBuilder<List<Track>>(
                stream: widget.tracks,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return const Center(
                        child: Text('Не удалось открыть библиотеку.'));
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final all = snapshot.data!;
                  if (all.isEmpty) {
                    _setLibraryScrolling(false);
                    _viewInput = null;
                    _cachedView = null;
                    return Center(
                        child: SingleChildScrollView(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.library_music_outlined,
                                      size: 64),
                                  const SizedBox(height: 20),
                                  Text('Музыка с твоего телефона',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge,
                                      textAlign: TextAlign.center),
                                  const SizedBox(height: 12),
                                  if (widget.importer.supportsFolders)
                                    OutlinedButton.icon(
                                      onPressed: widget.importer.busy
                                          ? null
                                          : () => _command(
                                              widget.importer.importFolder),
                                      icon: const Icon(
                                          Icons.create_new_folder_outlined),
                                      label: const Text('Добавить папку'),
                                    )
                                  else
                                    const Text('Файлы добавляются кнопкой +.',
                                        textAlign: TextAlign.center),
                                ])));
                  }
                  return StreamBuilder<LibraryVariantEvidence>(
                    key: ObjectKey(widget.libraryVariants),
                    stream: _variantEvidenceStream,
                    initialData: const LibraryVariantEvidence(),
                    builder: (context, evidenceSnapshot) =>
                        StreamBuilder<Map<int, TrackFeedback>>(
                            stream: _watchFeedback(all),
                            builder: (context, feedbackSnapshot) {
                              final feedback = feedbackSnapshot.data ??
                                  const <int, TrackFeedback>{};
                              if (_filter != _FeedbackFilter.all &&
                                  !feedbackSnapshot.hasData) {
                                return Center(
                                    child: feedbackSnapshot.hasError
                                        ? const Text(
                                            'Не удалось загрузить оценки треков.')
                                        : const CircularProgressIndicator());
                              }
                              final view = _trackView(
                                  all,
                                  evidenceSnapshot.data ??
                                      const LibraryVariantEvidence(),
                                  feedback);
                              final tracks = view.tracks;
                              if (tracks.isEmpty) {
                                _setLibraryScrolling(false);
                                return Center(
                                    child: SingleChildScrollView(
                                        padding: const EdgeInsets.all(24),
                                        child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(_query.isNotEmpty ||
                                                      _filter ==
                                                          _FeedbackFilter.all
                                                  ? 'Ничего не найдено'
                                                  : _filter ==
                                                          _FeedbackFilter
                                                              .favorites
                                                      ? 'В избранном пока пусто'
                                                      : 'Треков с дизлайком пока нет'),
                                              const SizedBox(height: 8),
                                              if (_query.isNotEmpty)
                                                TextButton(
                                                    onPressed: _clearSearch,
                                                    child: const Text(
                                                        'Сбросить поиск')),
                                            ])));
                              }
                              return _libraryRows(view, feedback);
                            }),
                  );
                })),
      ]);

  Widget _libraryRows(LibraryTrackView view, Map<int, TrackFeedback> feedback) {
    final tracks = view.tracks;
    final colors = Theme.of(context).colorScheme;
    final largeText = _largeText(context);
    final titleLines = largeText ? 2 : 1;
    return StreamBuilder<Track?>(
      stream: _playingTracks,
      initialData: widget.player.currentTrack,
      builder: (context, playing) => NotificationListener<ScrollNotification>(
          onNotification: _onLibraryScroll,
          child: ListView.builder(
              key: ValueKey((_filter, _artist)),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              itemCount: tracks.length,
              findChildIndexCallback: (key) =>
                  key is ValueKey<Object> ? _rowIndices[key.value] : null,
              // Same ListTile geometry and text scaling as real
              // rows, without reading a prototype cover file.
              prototypeItem: ListTile(
                  horizontalTitleGap: 12,
                  leading: const SizedBox.square(dimension: 52),
                  title: Text(largeText ? ' \n ' : ' ', maxLines: titleLines),
                  subtitle: const Text(' ', maxLines: 1)),
              itemBuilder: (context, index) {
                final track = tracks[index];
                final group = view.versions[track.filePath];
                return ListTile(
                    key: ValueKey(_rowIdentity(view, track)),
                    selected: isSameTrack(track, playing.data),
                    selectedTileColor:
                        colors.primaryContainer.withValues(alpha: .55),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    horizontalTitleGap: 12,
                    leading: _Cover(track: track),
                    title: Text(track.displayTitle,
                        maxLines: titleLines, overflow: TextOverflow.ellipsis),
                    subtitle:
                        AndroidArtistLink(track: track, onArtist: _openArtist),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (group != null)
                          TrackVariantsButton(
                            group: group,
                            onPressed: () => unawaited(showTrackVariantsDialog(
                              context,
                              group: group,
                              repository: widget.libraryVariants!,
                              play: (track) => widget.playTrack(track,
                                  group.withPlaybackVersion(track, tracks)),
                            )),
                          ),
                        if (widget.queue != null)
                          _trackActions(track, feedback[track.id]),
                      ],
                    ),
                    onTap: () =>
                        _command(() => widget.playTrack(track, tracks)));
              })),
    );
  }

  Widget _miniPlayer() => StreamBuilder<PlayerState>(
        stream: widget.player.stateStream,
        initialData: widget.player.state,
        builder: (context, snapshot) {
          final state = snapshot.data ?? widget.player.state;
          final track = state.currentTrack;
          if (track == null) return const SizedBox.shrink();
          final colors = Theme.of(context).colorScheme;
          return AndroidTrackDetails(
            track: track,
            editor: widget.trackEditor,
            builder: (context, track) => Material(
              key: const ValueKey('android-mini-player'),
              color: colors.surfaceContainer,
              child: _playerGesture(
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(children: [
                        Expanded(child: _nowPlayingSummary(track)),
                        ..._playbackButtons(state),
                      ]),
                      if (state.status == PlayerPlaybackStatus.loading)
                        const LinearProgressIndicator(minHeight: 2),
                      if (state.hasError)
                        const Text('Не удалось открыть трек.',
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                      Row(children: [
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context)
                                .copyWith(trackHeight: 2),
                            child: AndroidPlaybackProgress(
                              key: const ValueKey(
                                  'android-mini-player-progress'),
                              player: widget.player,
                              state: state,
                            ),
                          ),
                        ),
                        if (widget.queue != null)
                          IconButton(
                            tooltip: 'Открыть очередь',
                            icon: const Icon(Icons.queue_music_rounded),
                            onPressed: _openQueue,
                          ),
                        _nowPlayingFeedback(track),
                      ]),
                    ],
                  ),
                ),
                expand: true,
              ),
            ),
          );
        },
      );
}

final class _Cover extends StatelessWidget {
  const _Cover({required this.track, this.size = 52});
  final Track track;
  final double size;
  @override
  Widget build(BuildContext context) {
    final path = track.customArtworkPath ?? track.artworkPath;
    Widget fallback() => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: const Center(child: Icon(Icons.music_note_rounded)));
    return ClipRRect(
        borderRadius:
            BorderRadius.circular(AppearanceTokens.of(context).coverRadius),
        child: SizedBox.square(
            dimension: size,
            child: path == null
                ? fallback()
                : Image.file(File(path),
                    width: size,
                    height: size,
                    cacheWidth: 156,
                    cacheHeight: 156,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stack) => fallback())));
  }
}
