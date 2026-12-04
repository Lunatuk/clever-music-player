import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/models.dart';
import '../domain/repositories/playlist_repository.dart';
import '../library/genre_preferences.dart';
import '../player/player_service.dart';
import '../player/player_state.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import '../ui/genre_filter_button.dart';
import '../ui/track_artwork.dart';
import '../ui/track_display_helpers.dart';
import 'android_artist_link.dart';
import 'android_performance_diagnostics.dart';
import 'android_now_playing_screen.dart';
import 'android_track_actions.dart';
import 'android_track_editor.dart';
import 'android_wave_surface.dart';

typedef _WavePlayback = ({
  Track? track,
  bool playing,
  PlayerPlaybackStatus status
});

_WavePlayback _playbackOf(PlayerState state) => (
      track: state.currentTrack,
      playing: state.isPlaying,
      status: state.status,
    );

final class AndroidWaveScreen extends StatefulWidget {
  const AndroidWaveScreen({
    super.key,
    required this.player,
    required this.queue,
    required this.playlists,
    this.editor,
    this.stop,
    this.onSettings,
    this.onOpenPlayer,
    this.onArtist,
    this.playerGesture,
    this.performance,
  });

  final PlayerService player;
  final PlaybackQueueService queue;
  final PlaylistRepository playlists;
  final AndroidTrackEditor? editor;
  final Future<void> Function()? stop;
  final VoidCallback? onSettings, onOpenPlayer;
  final ValueChanged<String>? onArtist;
  final Widget Function(Widget child)? playerGesture;
  final AndroidPerformanceDiagnostics? performance;

  @override
  State<AndroidWaveScreen> createState() => _AndroidWaveScreenState();
}

final class _AndroidWaveScreenState extends State<AndroidWaveScreen> {
  late final _playback = widget.player.stateStream.map(_playbackOf).distinct();

  Future<void> _command(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось выполнить действие «Волны».')));
      }
    }
  }

  void _openPlayer() {
    if (widget.onOpenPlayer case final open?) {
      open();
      return;
    }
    Navigator.of(context).push(appearanceRoute<void>(
      context,
      (_) => AndroidNowPlayingScreen(
        player: widget.player,
        queue: widget.queue,
        playlists: widget.playlists,
        editor: widget.editor,
        stop: widget.stop,
        onArtist: widget.onArtist,
      ),
    ));
  }

  Future<void> _openWaveSettings() => showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        sheetAnimationStyle: AnimationStyle(
          duration: AppearanceTokens.of(context).duration(context),
          reverseDuration: AppearanceTokens.of(context).duration(context),
        ),
        builder: (context) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: StreamBuilder<QueueState>(
              initialData: widget.queue.state,
              stream: widget.queue.stateStream,
              builder: (context, snapshot) {
                final state = snapshot.data ?? widget.queue.state;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Настройки волны',
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final mode in WaveMode.values)
                          ChoiceChip(
                            label: FittedBox(
                                fit: BoxFit.scaleDown, child: Text(mode.label)),
                            selected: state.selectedWaveMode == mode,
                            onSelected: state.isChoosingNext
                                ? null
                                : (selected) {
                                    if (selected) {
                                      widget.queue.setWaveMode(mode);
                                    }
                                  },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    GenreFilterButton(
                      preferences: widget.queue.genres,
                      scope: GenreScope.wave,
                      loadTracks: widget.queue.genreCandidates,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => StreamBuilder<QueueState>(
        stream: widget.queue.stateStream,
        initialData: widget.queue.state,
        builder: (context, queueSnapshot) => StreamBuilder<_WavePlayback>(
          stream: _playback,
          initialData: _playbackOf(widget.player.state),
          builder: (context, playbackSnapshot) => _content(
              queueSnapshot.data ?? widget.queue.state,
              playbackSnapshot.data ?? _playbackOf(widget.player.state)),
        ),
      );

  Widget _content(QueueState state, _WavePlayback playback) {
    final track = playback.track;
    final playing =
        playback.playing && playback.status == PlayerPlaybackStatus.playing;
    final canControl =
        track != null && playback.status != PlayerPlaybackStatus.error;
    final busy =
        state.isChoosingNext || playback.status == PlayerPlaybackStatus.loading;
    final colors = Theme.of(context).colorScheme;
    final largeText = MediaQuery.textScalerOf(context).scale(16) >= 24;
    final glass = colors.surface.withValues(alpha: .53);
    final edge =
        BorderSide(color: colors.outlineVariant.withValues(alpha: .46));
    final label = !canControl
        ? 'Запустить волну'
        : playback.playing
            ? 'Пауза'
            : state.isWaveCurrentSource
                ? 'Продолжить волну'
                : 'Воспроизвести';
    final unavailable = _waveError(state);

    return Stack(
      fit: StackFit.expand,
      children: [
        AndroidWaveSurface(
            playing: playing,
            track: track,
            player: widget.player,
            performance: widget.performance),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, limits) => SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: IconButton(
                        tooltip:
                            widget.onSettings == null ? 'Назад' : 'Настройки',
                        onPressed: widget.onSettings ??
                            () => Navigator.maybePop(context),
                        icon: Icon(widget.onSettings == null
                            ? Icons.arrow_back
                            : Icons.settings_outlined),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: (limits.maxHeight * (largeText ? .42 : .55))
                        .clamp(132, 450)
                        .toDouble(),
                    child: Material(
                      type: MaterialType.transparency,
                      child: Row(
                        key: const ValueKey('android-wave-controls'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 3,
                            child: _tapZone(
                              'Предыдущий трек',
                              !canControl || busy
                                  ? null
                                  : () => _command(widget.queue.previous),
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: _tapZone(
                              label,
                              busy
                                  ? null
                                  : () => _command(!canControl
                                      ? widget.queue.playSmartNext
                                      : playback.playing
                                          ? widget.player.pause
                                          : widget.player.play),
                              child: Align(
                                alignment: const Alignment(0, .34),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: glass,
                                    border: Border.fromBorderSide(edge),
                                  ),
                                  child: SizedBox.square(
                                    dimension: limits.maxWidth < 355 ? 86 : 104,
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration: AppearanceTokens.of(context)
                                            .duration(context, 150),
                                        child: Icon(
                                          playback.playing
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          key: ValueKey(playback.playing),
                                          size: 47,
                                          color: colors.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: _tapZone(
                              'Следующий трек',
                              !canControl || busy || !state.canAdvance
                                  ? null
                                  : () => _command(widget.queue.next),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (track != null)
                    _trackCard(track, state, glass, edge)
                  else
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _command(widget.queue.playSmartNext),
                      child: const Text('Запустить волну'),
                    ),
                  if (unavailable != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                      child: Text(unavailable, textAlign: TextAlign.center),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('android-wave-settings'),
                        style: OutlinedButton.styleFrom(
                            backgroundColor: glass,
                            foregroundColor: colors.onSurface,
                            side: edge),
                        onPressed: _openWaveSettings,
                        icon: const Icon(Icons.tune_rounded),
                        label: const Text('Фильтры и настроение'),
                      ),
                      if (canControl && !state.isWaveCurrentSource)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _command(widget.queue.playSmartNext),
                          child: const Text('Запустить волну'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        if (busy)
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: LinearProgressIndicator(
                  key: ValueKey('android-wave-loading'),
                  minHeight: 2,
                  semanticsLabel: 'Подготовка трека',
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _tapZone(String label, VoidCallback? action, {Widget? child}) =>
      Tooltip(
        message: label,
        child: Semantics(
          button: true,
          enabled: action != null,
          child: InkWell(
            onTap: action,
            child: child ?? const SizedBox.expand(),
          ),
        ),
      );

  Widget _trackCard(
          Track track, QueueState state, Color glass, BorderSide edge) =>
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 470),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: AndroidTrackDetails(
            track: track,
            editor: widget.editor,
            builder: (context, track) {
              final result = state.lastRecommendationResult;
              final card = Material(
                key: const ValueKey('android-wave-current-track'),
                color: glass,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(22), side: edge),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 12, right: 3),
                  leading: TrackArtwork(
                      track: track,
                      size: 46,
                      borderRadius: AppearanceTokens.of(context).coverRadius),
                  title: Text(track.displayTitle,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: AndroidArtistLink(
                      track: track, onArtist: widget.onArtist),
                  onTap: _openPlayer,
                  trailing: AndroidTrackActions(
                    track: track,
                    feedback: isSameTrack(track, state.currentTrack)
                        ? androidTrackFeedback(state.currentTrackUserState)
                        : null,
                    queue: widget.queue,
                    playlists: widget.playlists,
                    editor: widget.editor,
                    nowPlaying: true,
                    onExplainRecommendation: state.isWaveCurrentSource &&
                            result != null &&
                            isSameTrack(track, result.track)
                        ? () => _explain(result)
                        : null,
                  ),
                ),
              );
              return widget.playerGesture?.call(card) ?? card;
            },
          ),
        ),
      );

  void _explain(RecommendationResult result) {
    final codes = {
      for (final reason in result.reasons)
        if (reason.code == 'library_exploration' ||
            reason.weight > 0 &&
                (reason.code != 'rating' || reason.weight >= 6.4))
          reason.code,
    };
    final explanations = [
      if (codes.contains('library_exploration'))
        'Запись добавлена для разнообразия подборки.',
      if (codes.contains('favorite') || codes.contains('rating'))
        'Ты отметил эту запись или поставил ей высокую оценку.',
      if (codes.contains('familiar_artist'))
        'Ты слушал или оценивал другие записи исполнителя.',
      if (codes.contains('preferred_genre'))
        'Ты попросил чаще включать этот жанр.',
      if (codes.contains('familiar_genre') &&
          !codes.contains('preferred_genre'))
        'Этот жанр встречается среди записей, которые ты слушал или оценивал.',
      if (codes.contains('not_recently_played') || codes.contains('deep_cut'))
        'Эта запись давно или редко звучала.',
      if (codes.contains('unplayed') || codes.contains('no_user_state'))
        'Этой записи пока нет в истории прослушивания.',
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Почему этот трек?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(result.track.displayTitle,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final explanation in explanations.isEmpty
                ? ['Подходит для режима «${result.waveMode.label}».']
                : explanations.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(explanation),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  String? _waveError(QueueState state) {
    final error = state.lastError;
    if (!state.isWaveEnabled || error == null) return null;
    if (error.startsWith('В библиотеке нет треков') ||
        error.startsWith('Нет треков, подходящих')) {
      return error;
    }
    return 'Не удалось продолжить «Волну». Попробуйте ещё раз.';
  }
}
