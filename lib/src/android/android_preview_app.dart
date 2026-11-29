import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app/app_dependencies.dart';
import '../appearance/appearance_controller.dart';
import '../appearance/appearance_settings_screen.dart';
import '../appearance/appearance_theme.dart';
import '../core/async_lifecycle.dart';
import '../diagnostics/diagnostics_service.dart';
import '../ui/app_version_info.dart';
import '../ui/library/audio_comparison_dialog.dart';
import '../ui/library/track_variants_dialog.dart';
import '../ui/track_metadata_subtitle.dart';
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
import '../player/player_state.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import '../ui/design_preview/design_preview_screen.dart';
import 'android_import_controller.dart';
import 'android_import_metadata_cache.dart';
import 'android_download_storage_controller.dart';
import 'android_media_check_controller.dart';
import 'audio_documents.dart';
import 'android_media_controls.dart';
import 'android_folder_bookmarks.dart';
import 'android_folders_screen.dart';
import 'android_now_playing_screen.dart';
import 'android_playback_progress.dart';
import 'android_playlists_screen.dart';
import 'android_queue_screen.dart';
import 'android_track_actions.dart';
import 'android_track_editor.dart';
import 'android_wave_screen.dart';
import 'drift_android_folder_library.dart';
import 'android_yandex_settings_screen.dart';

/// A small Android prototype using the same database, player and queue.
/// The Android application ID isolates its sandbox from the future release.
final class AndroidPreviewApp extends StatefulWidget {
  const AndroidPreviewApp(
      {super.key, required this.dependencies, this.bookmarks});
  final AppDependencies dependencies;
  final AndroidFolderBookmarks? bookmarks;
  @override
  State<AndroidPreviewApp> createState() => _AndroidPreviewAppState();
}

final class _AndroidPreviewAppState extends State<AndroidPreviewApp> {
  late final AndroidImportController _importer;
  late final AndroidFolderBookmarks _bookmarks;
  late final AndroidDownloadStorageController _downloadStorage;
  late final AndroidMediaCheckController _mediaCheck;
  late final AppearanceController _appearance;
  late final AndroidTrackEditor _trackEditor;
  late final _tracks = widget.dependencies.repositories.tracks.watchAllTracks();
  @override
  void initState() {
    super.initState();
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
    unawaited(
        _bookmarks.initialize().catchError((Object error, StackTrace stack) {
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
        bookmarks: _bookmarks);
  }

  @override
  void dispose() {
    // Stop accepting appearance edits immediately. Let import/native shutdown
    // start before awaiting SQLite writes, then drain them before closing DB.
    final appearanceClosing = _appearance.close();
    appearanceClosing.ignore();
    unawaited(finishCleanup([
      _importer.close,
      _downloadStorage.close,
      _bookmarks.close,
      _mediaCheck.close,
      () async => _importer.dispose(),
      () async => _bookmarks.dispose(),
      () async => _downloadStorage.dispose(),
      () async => _mediaCheck.dispose(),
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
            title: 'Clever Music Preview',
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
                appearance: _appearance,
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
      this.stop,
      this.appearance,
      this.libraryVariants,
      this.feedbackRepository,
      this.playlists,
      this.trackEditor,
      this.queue,
      this.compareAudio});
  final AppearanceController? appearance;
  final AndroidImportController importer;
  final Stream<List<Track>> tracks;
  final PlayerService player;
  final Future<void> Function(Track, List<Track>) playTrack;
  final Future<void> Function() previous, next;
  final WidgetBuilder? sourceSettings;
  final Future<void> Function()? stop;
  final LibraryVariantRepository? libraryVariants;
  final TrackUserStateRepository? feedbackRepository;
  final PlaylistRepository? playlists;
  final AndroidTrackEditor? trackEditor;
  final PlaybackQueueService? queue;
  final Future<void> Function(BuildContext, String, LibraryVariantEvidence)?
      compareAudio;
  @override
  State<AndroidLibraryScreen> createState() => _AndroidLibraryScreenState();
}

enum _FeedbackFilter {
  all('Все треки', null),
  favorites('Избранное', TrackFeedback.like),
  disliked('Не нравится', TrackFeedback.dislike);

  const _FeedbackFilter(this.label, this.feedback);
  final String label;
  final TrackFeedback? feedback;
}

final class _AndroidLibraryScreenState extends State<AndroidLibraryScreen> {
  final _search = TextEditingController();
  String _query = '';
  LibraryTrackSortOption _sort = LibraryTrackSortOption.title;
  _FeedbackFilter _filter = _FeedbackFilter.all;
  Stream<LibraryVariantEvidence>? _variantEvidenceStream;
  Stream<Map<int, TrackFeedback>>? _feedbackStream;
  List<Track>? _feedbackTracks;
  List<int> _feedbackIds = const [];
  (
    List<Track>,
    LibraryVariantEvidence,
    String,
    LibraryTrackSortOption,
    _FeedbackFilter,
    Map<int, TrackFeedback>?,
    GenreFilter,
  )? _viewInput;
  LibraryTrackView? _cachedView;

  @override
  void initState() {
    super.initState();
    _variantEvidenceStream = widget.libraryVariants?.watchEvidence();
    widget.queue?.genres.addListener(_onGenresChanged);
  }

  @override
  void didUpdateWidget(AndroidLibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    final input = (
      tracks,
      evidence,
      _query,
      _sort,
      _filter,
      filter == null ? null : feedback,
      genres,
    );
    if (input == _viewInput) return _cachedView!;
    final view = buildLibraryTrackView(
        tracks: filter == null
            ? tracks
            : tracks.where((track) => feedback[track.id] == filter),
        searchQuery: _query,
        showMissingTracks: false,
        sortOption: _sort,
        evidence: evidence,
        genreFilter: genres);
    _viewInput = input;
    _cachedView = view;
    return view;
  }

  void _onGenresChanged() {
    if (mounted &&
        !identical(_viewInput?.$7, widget.queue?.genres[GenreScope.library])) {
      setState(() {});
    }
  }

  Future<List<Track>> _libraryGenreTracks() async {
    final input = _viewInput;
    if (input == null) return const [];
    final (tracks, evidence, query, sort, filter, feedback, _) = input;
    return buildLibraryTrackView(
      tracks: filter.feedback == null
          ? tracks
          : tracks.where((track) => feedback?[track.id] == filter.feedback),
      searchQuery: query,
      showMissingTracks: false,
      sortOption: sort,
      evidence: evidence,
    ).tracks;
  }

  @override
  void dispose() {
    widget.queue?.genres.removeListener(_onGenresChanged);
    _search.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _query = '');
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
    final title =
        Text(track.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis);
    final summary = Row(children: [
      _Cover(track: track, size: 40),
      const SizedBox(width: 12),
      Expanded(child: title),
      if (widget.queue != null) const Icon(Icons.expand_less_rounded, size: 20),
    ]);
    final queue = widget.queue;
    if (queue == null) return summary;
    return Tooltip(
      message: 'Открыть полный плеер',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => Navigator.of(context).push(appearanceRoute<void>(
            context,
            (_) => AndroidNowPlayingScreen(
                player: widget.player,
                queue: queue,
                playlists: widget.playlists,
                editor: widget.trackEditor,
                stop: widget.stop))),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: summary,
        ),
      ),
    );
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

  Widget _libraryNavigation() {
    final queue = widget.queue!;
    final playlists = widget.playlists!;
    Widget button(String title, WidgetBuilder builder) => Expanded(
          child: TextButton(
            style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4)),
            onPressed: () => Navigator.of(context)
                .push(appearanceRoute<void>(context, builder)),
            child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        button(
            'Волна',
            (_) => AndroidWaveScreen(
                player: widget.player,
                queue: queue,
                playlists: playlists,
                editor: widget.trackEditor,
                stop: widget.stop)),
        button(
            'Плейлисты',
            (_) => AndroidPlaylistsScreen(
                repository: playlists,
                queue: queue,
                editor: widget.trackEditor)),
        button('Очередь', (_) => AndroidQueueScreen(queue: queue)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Моя музыка'), actions: [
          if (widget.appearance != null)
            IconButton(
                tooltip: 'Внешний вид',
                icon: const Icon(Icons.palette_outlined),
                onPressed: () => Navigator.of(context).push(appearanceRoute(
                    context,
                    (_) => AppearanceSettingsScreen(
                        controller: widget.appearance!)))),
          if (widget.sourceSettings != null)
            IconButton(
                tooltip: 'Яндекс Музыка',
                icon: const Icon(Icons.cloud_sync_outlined),
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: widget.sourceSettings!))),
          IconButton(
              tooltip: 'О версии',
              icon: const Icon(Icons.info_outline_rounded),
              onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                        title: const Text('Clever Music Preview'),
                        content: const SingleChildScrollView(
                            child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppVersionInfo(),
                            SizedBox(height: 16),
                            Text(
                                'Android-версия для проверки музыки на телефоне. '
                                'Можно выбирать отдельные файлы или папку с музыкой и вложенными каталогами. '
                                'Импорт можно остановить; уже добавленные треки сохранятся.\n\n'
                                'Сохранённые папки доступны через кнопку папки. '
                                'Кнопка обновления повторно сканирует сохранённые папки без нового выбора.\n\n'
                                'Музыка продолжает играть при блокировке экрана. '
                                'Управление доступно в уведомлении и на экране блокировки.\n\n'
                                'После прерывания или отключения наушников музыка ставится на паузу. '
                                'Нажми Play, чтобы продолжить.'),
                          ],
                        )),
                        actions: [
                          TextButton(
                              onPressed: () {
                                Navigator.of(dialogContext).pop();
                                Navigator.of(context).push(
                                    appearanceRoute<void>(
                                        context,
                                        (_) => DesignPreviewScreen(
                                            appearance: widget.appearance)));
                              },
                              child: const Text('Варианты дизайна')),
                          TextButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop(),
                              child: const Text('Понятно'))
                        ],
                      ))),
          ListenableBuilder(
              listenable: widget.importer,
              builder: (context, _) =>
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    if (widget.importer.bookmarks != null)
                      IconButton(
                          tooltip: 'Папки библиотеки',
                          onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                  builder: (_) => AndroidFoldersScreen(
                                      bookmarks: widget.importer.bookmarks!,
                                      importer: widget.importer))),
                          icon: const Icon(Icons.folder_open_outlined)),
                    if (widget.importer.supportsFolders &&
                        widget.importer.bookmarks == null)
                      IconButton(
                          tooltip: 'Добавить папку',
                          onPressed: widget.importer.busy
                              ? null
                              : () => _command(widget.importer.importFolder),
                          icon: const Icon(Icons.create_new_folder_outlined)),
                    IconButton(
                        tooltip: 'Добавить музыку',
                        onPressed: widget.importer.busy
                            ? null
                            : () => _command(widget.importer.importSelection),
                        icon: const Icon(Icons.add_rounded)),
                  ])),
          if (widget.importer.bookmarks != null)
            ListenableBuilder(
                listenable: Listenable.merge(
                    [widget.importer, widget.importer.bookmarks!]),
                builder: (context, _) => IconButton(
                    tooltip: 'Обновить библиотеку',
                    onPressed: widget.importer.busy ||
                            !widget.importer.bookmarks!.loaded ||
                            widget.importer.bookmarks!.folders.isEmpty
                        ? null
                        : () => _command(widget.importer.refreshSavedFolders),
                    icon: const Icon(Icons.sync_rounded))),
        ]),
        body: SafeArea(
            top: false,
            child: Column(children: [
              if (widget.playlists != null &&
                  widget.queue != null &&
                  MediaQuery.viewInsetsOf(context).bottom == 0)
                _libraryNavigation(),
              Padding(
                  padding: EdgeInsets.fromLTRB(
                      16,
                      MediaQuery.sizeOf(context).height < 500 ? 0 : 8,
                      8,
                      MediaQuery.sizeOf(context).height < 500 ? 0 : 8),
                  child: Row(children: [
                    Expanded(
                        child: TextField(
                            key: const ValueKey('android-library-search'),
                            controller: _search,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) =>
                                FocusScope.of(context).unfocus(),
                            onChanged: (value) =>
                                setState(() => _query = value),
                            decoration: InputDecoration(
                                labelText: 'Поиск в музыке',
                                hintText: 'Название, исполнитель, альбом',
                                prefixIcon: const Icon(Icons.search_rounded),
                                suffixIcon: _query.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Очистить поиск',
                                        onPressed: _clearSearch,
                                        icon:
                                            const Icon(Icons.close_rounded))))),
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
                                LibraryTrackSortOption
                                    .metadataCompletenessLowFirst,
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
                        onPressed: () => _command(() => widget.compareAudio!(
                            context,
                            _query,
                            _viewInput?.$2 ?? const LibraryVariantEvidence())),
                        icon: const Icon(Icons.compare_arrows),
                      ),
                  ])),
              if (widget.feedbackRepository != null &&
                  MediaQuery.viewInsetsOf(context).bottom == 0)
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
              ListenableBuilder(
                  listenable: widget.importer,
                  builder: (context, _) {
                    final importer = widget.importer;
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
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall),
                                  TextButton(
                                      onPressed: importer.canCancel
                                          ? () => _command(importer.cancel)
                                          : null,
                                      child: const Text('Остановить импорт')),
                                ])),
                      if (importer.message != null)
                        Padding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                            child: Text(importer.message!,
                                style: Theme.of(context).textTheme.bodySmall)),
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
                          return const Center(
                              child: CircularProgressIndicator());
                        }
                        final all = snapshot.data!;
                        if (all.isEmpty) {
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
                                        const Text(
                                            'Добавь папку с музыкой или выбери отдельные файлы через +. Доступ сохранится после перезапуска.',
                                            textAlign: TextAlign.center),
                                      ])));
                        }
                        return StreamBuilder<LibraryVariantEvidence>(
                          key: ObjectKey(widget.libraryVariants),
                          stream: _variantEvidenceStream,
                          initialData: const LibraryVariantEvidence(),
                          builder: (context, evidenceSnapshot) => StreamBuilder<
                                  Map<int, TrackFeedback>>(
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
                                return ListView.builder(
                                    key: ValueKey(_filter),
                                    itemCount: tracks.length,
                                    // Same ListTile geometry and text scaling as real
                                    // rows, without reading a prototype cover file.
                                    prototypeItem: const ListTile(
                                        leading: SizedBox.square(dimension: 52),
                                        title: Text(' ', maxLines: 1),
                                        subtitle: Text(' ', maxLines: 1)),
                                    itemBuilder: (context, index) {
                                      final track = tracks[index];
                                      final group =
                                          view.versions[track.filePath];
                                      return ListTile(
                                          leading: _Cover(track: track),
                                          title: Text(track.displayTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                          subtitle: Text(
                                              track.artist ??
                                                  'Неизвестный исполнитель',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                          trailing: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (group != null)
                                                TrackVariantsButton(
                                                  group: group,
                                                  onPressed: () => unawaited(
                                                      showTrackVariantsDialog(
                                                    context,
                                                    group: group,
                                                    repository:
                                                        widget.libraryVariants!,
                                                    play: (track) =>
                                                        widget.playTrack(
                                                            track,
                                                            group
                                                                .withPlaybackVersion(
                                                                    track,
                                                                    tracks)),
                                                  )),
                                                ),
                                              Tooltip(
                                                  message:
                                                      buildMetadataCompletenessTooltip(
                                                          track),
                                                  child: Text(
                                                      buildMetadataCompletenessLabel(
                                                          track),
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .labelSmall)),
                                              if (widget.queue != null)
                                                _trackActions(
                                                    track, feedback[track.id]),
                                            ],
                                          ),
                                          onTap: () => _command(() =>
                                              widget.playTrack(track, tracks)));
                                    });
                              }),
                        );
                      })),
              if (MediaQuery.viewInsetsOf(context).bottom == 0)
                StreamBuilder<PlayerState>(
                    stream: widget.player.stateStream,
                    initialData: widget.player.state,
                    builder: (context, snapshot) {
                      final state = snapshot.data ?? widget.player.state;
                      final track = state.currentTrack;
                      if (track == null) return const SizedBox.shrink();
                      final compact = MediaQuery.sizeOf(context).height < 500;
                      return AndroidTrackDetails(
                          track: track,
                          editor: widget.trackEditor,
                          builder: (context, track) => Material(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainer,
                              child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 10, 16, 4),
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(children: [
                                          Expanded(
                                              child: _nowPlayingSummary(track)),
                                          if (compact)
                                            ..._playbackButtons(state),
                                          if (state.status ==
                                              PlayerPlaybackStatus.loading)
                                            const Padding(
                                                padding: EdgeInsets.all(8),
                                                child: SizedBox.square(
                                                    dimension: 18,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2))),
                                        ]),
                                        if (state.hasError)
                                          const Text(
                                              'Не удалось открыть трек. Выберите файл заново через +.',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis),
                                        Row(children: [
                                          Expanded(
                                              child: AndroidPlaybackProgress(
                                                  key: const ValueKey(
                                                      'android-mini-player-progress'),
                                                  player: widget.player,
                                                  state: state)),
                                          _nowPlayingFeedback(track),
                                        ]),
                                        if (!compact)
                                          Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children:
                                                  _playbackButtons(state)),
                                      ]))));
                    }),
            ])),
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
