import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/track.dart';
import '../domain/repositories/playlist_repository.dart';
import '../player/playback_transitions.dart';
import '../player/player_service.dart';
import '../player/player_state.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import '../ui/playback_transition_settings.dart';
import '../ui/track_artwork.dart';
import '../ui/track_display_helpers.dart';
import 'android_playback_progress.dart';
import 'android_artist_link.dart';
import 'android_queue_screen.dart';
import 'android_track_actions.dart';
import 'android_track_editor.dart';

typedef _TransportState = ({bool playing, PlayerPlaybackStatus status});

_TransportState _transportOf(PlayerState state) =>
    (playing: state.isPlaying, status: state.status);

final class AndroidNowPlayingScreen extends StatefulWidget {
  const AndroidNowPlayingScreen({
    super.key,
    required this.player,
    required this.queue,
    this.playlists,
    this.editor,
    this.stop,
    this.onCollapse,
    this.onArtist,
    this.collapseGesture,
  });

  final PlayerService player;
  final PlaybackQueueService queue;
  final PlaylistRepository? playlists;
  final AndroidTrackEditor? editor;
  final Future<void> Function()? stop;
  final VoidCallback? onCollapse;
  final ValueChanged<String>? onArtist;
  final Widget Function(Widget)? collapseGesture;

  @override
  State<AndroidNowPlayingScreen> createState() =>
      _AndroidNowPlayingScreenState();
}

final class _AndroidNowPlayingScreenState
    extends State<AndroidNowPlayingScreen> {
  late final _tracks =
      widget.player.stateStream.map((state) => state.currentTrack).distinct();
  late final _transport =
      widget.player.stateStream.map(_transportOf).distinct();

  Future<void> _command(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось выполнить действие плеера.')));
      }
    }
  }

  Future<void> _showTransitions(PlaybackTransitions transitions) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (context) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Переходы между треками',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 16),
                PlaybackTransitionSettings(transitions: transitions),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final queue = widget.queue;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Свернуть плеер',
          onPressed: widget.onCollapse ?? () => Navigator.maybePop(context),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
        title: const Text('Сейчас играет'),
        actions: [
          if (player case final PlaybackTransitions transitions)
            IconButton(
              tooltip: 'Переходы между треками',
              onPressed: () => _showTransitions(transitions),
              icon: const Icon(Icons.tune_rounded),
            ),
          IconButton(
            tooltip: 'Открыть очередь',
            onPressed: () => Navigator.of(context).push(appearanceRoute<void>(
                context,
                (_) => AndroidQueueScreen(
                    queue: queue, onArtist: widget.onArtist))),
            icon: const Icon(Icons.queue_music_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            const sidePadding = 20.0;
            const topPadding = 12.0;
            const bottomPadding = 16.0;
            final width = constraints.maxWidth - sidePadding * 2;
            final height = math.max(
                0.0, constraints.maxHeight - topPadding - bottomPadding);
            final wide = width >= 560 && width > height;
            final coverSize = wide
                ? math.min(340.0, math.min(width * .36, height))
                : math.min(width, (height * .55).clamp(144.0, 400.0));
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                  sidePadding, topPadding, sidePadding, bottomPadding),
              child: StreamBuilder<Track?>(
                stream: _tracks,
                initialData: player.currentTrack,
                builder: (context, snapshot) {
                  final track = snapshot.data;
                  if (track == null) {
                    return const Center(
                        child: Text('Выберите трек в медиатеке.'));
                  }
                  return AndroidTrackDetails(
                      track: track,
                      editor: widget.editor,
                      builder: (context, track) {
                        final cover = TrackArtwork(
                          track: track,
                          size: coverSize,
                          borderRadius:
                              AppearanceTokens.of(context).coverRadius,
                        );
                        final artwork =
                            widget.collapseGesture?.call(cover) ?? cover;
                        final controls = _controls(track);
                        return wide
                            ? Row(
                                children: [
                                  Expanded(
                                      flex: 4, child: Center(child: artwork)),
                                  const SizedBox(width: 24),
                                  Expanded(flex: 6, child: controls),
                                ],
                              )
                            : Center(
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 480),
                                  child: ConstrainedBox(
                                    constraints:
                                        BoxConstraints(minHeight: height),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Padding(
                                            padding: const EdgeInsets.only(
                                                bottom: 22),
                                            child: artwork),
                                        controls,
                                      ],
                                    ),
                                  ),
                                ),
                              );
                      });
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _controls(Track track) {
    final player = widget.player;
    final queue = widget.queue;
    final text = Theme.of(context).textTheme;
    return StreamBuilder<QueueState>(
      stream: queue.stateStream,
      initialData: queue.state,
      builder: (context, snapshot) {
        final state = snapshot.data ?? queue.state;
        final sameTrack = isSameTrack(track, state.currentTrack);
        final source = sameTrack ? _sourceLabel(state) : null;
        final feedback = sameTrack
            ? androidTrackFeedback(state.currentTrackUserState)
            : null;
        final repeat = state.repeatMode;
        final repeatLabel = switch (repeat) {
          PlaybackRepeatMode.none => 'Без повтора',
          PlaybackRepeatMode.playlist => state.hasPlaylistContext
              ? 'Повторять плейлист'
              : 'Повторять медиатеку',
          PlaybackRepeatMode.track => 'Повторять трек',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(track.displayTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.headlineSmall),
                      AndroidArtistLink(
                          track: track,
                          onArtist: widget.onArtist,
                          maxLines: 2,
                          style: text.bodyLarge),
                      if (source != null)
                        Text(source,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall),
                    ],
                  ),
                ),
                AndroidTrackActions(
                    track: track,
                    feedback: feedback,
                    queue: queue,
                    playlists: widget.playlists,
                    editor: widget.editor,
                    nowPlaying: true),
              ],
            ),
            StreamBuilder<PlayerState>(
              stream: player.stateStream,
              initialData: player.state,
              builder: (context, snapshot) => AndroidPlaybackProgress(
                  key: const ValueKey('android-now-playing-progress'),
                  player: player,
                  state: snapshot.data ?? player.state,
                  showTime: true),
            ),
            StreamBuilder<_TransportState>(
              stream: _transport,
              initialData: _transportOf(player.state),
              builder: (context, snapshot) {
                final transport = snapshot.data ?? _transportOf(player.state);
                return Column(
                  children: [
                    if (transport.status == PlayerPlaybackStatus.loading)
                      const LinearProgressIndicator(),
                    if (transport.status == PlayerPlaybackStatus.error)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('Не удалось воспроизвести трек.',
                            textAlign: TextAlign.center),
                      ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          iconSize: 32,
                          tooltip: 'Предыдущий трек',
                          onPressed: state.isChoosingNext
                              ? null
                              : () => _command(queue.previous),
                          icon: const Icon(Icons.skip_previous_rounded),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: IconButton.filled(
                            style: IconButton.styleFrom(
                                minimumSize: const Size.square(64)),
                            iconSize: 34,
                            tooltip:
                                transport.playing ? 'Пауза' : 'Воспроизвести',
                            onPressed: () => _command(
                                transport.playing ? player.pause : player.play),
                            icon: Icon(transport.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded),
                          ),
                        ),
                        IconButton(
                          iconSize: 32,
                          tooltip: 'Следующий трек',
                          onPressed: state.canAdvance && !state.isChoosingNext
                              ? () => _command(queue.next)
                              : null,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  tooltip: repeatLabel,
                  isSelected: repeat != PlaybackRepeatMode.none,
                  onPressed: state.canUseRepeat ? queue.cycleRepeatMode : null,
                  icon: Icon(repeat == PlaybackRepeatMode.track
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded),
                ),
                IconButton(
                  tooltip: 'Перемешать плейлист',
                  isSelected: state.isPlaylistShuffleEnabled,
                  onPressed:
                      state.canUseShuffle ? queue.togglePlaylistShuffle : null,
                  icon: const Icon(Icons.shuffle_rounded),
                ),
                if (widget.stop case final stop?)
                  IconButton(
                    tooltip: 'Остановить',
                    onPressed: () => _command(stop),
                    icon: const Icon(Icons.stop_rounded),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  String? _sourceLabel(QueueState state) => switch (state.activeSource) {
        PlaybackSource.library => 'Моя музыка',
        PlaybackSource.playlist => state.playbackContext.playlistName,
        PlaybackSource.manualQueue => 'Очередь',
        PlaybackSource.wave => 'Волна',
        PlaybackSource.none || PlaybackSource.singleTrack => null,
      };
}
