import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/models.dart';
import '../domain/repositories/playlist_repository.dart';
import '../library/genre_preferences.dart';
import '../player/player_service.dart';
import '../player/player_state.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import '../ui/track_artwork.dart';
import '../ui/genre_filter_button.dart';
import '../ui/track_display_helpers.dart';
import 'android_now_playing_screen.dart';
import 'android_track_actions.dart';
import 'android_track_editor.dart';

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
    this.embedded = false,
  });

  final PlayerService player;
  final PlaybackQueueService queue;
  final PlaylistRepository playlists;
  final AndroidTrackEditor? editor;
  final Future<void> Function()? stop;
  final bool embedded;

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

  Future<void> _toggle() {
    final player = widget.player;
    final queue = widget.queue;
    final state = player.state;
    if (!queue.state.isWaveCurrentSource ||
        state.currentTrack == null ||
        state.status == PlayerPlaybackStatus.error) {
      return _command(queue.playSmartNext);
    }
    return _command(state.isPlaying ? player.pause : player.play);
  }

  void _openPlayer() => Navigator.of(context).push(appearanceRoute<void>(
      context,
      (_) => AndroidNowPlayingScreen(
          player: widget.player,
          queue: widget.queue,
          playlists: widget.playlists,
          editor: widget.editor,
          stop: widget.stop)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !widget.embedded,
          title: const Text('Волна'),
        ),
        body: SafeArea(
          top: false,
          bottom: !widget.embedded,
          child: StreamBuilder<QueueState>(
            stream: widget.queue.stateStream,
            initialData: widget.queue.state,
            builder: (context, queueSnapshot) => StreamBuilder<_WavePlayback>(
              stream: _playback,
              initialData: _playbackOf(widget.player.state),
              builder: (context, playbackSnapshot) => _content(
                  queueSnapshot.data ?? widget.queue.state,
                  playbackSnapshot.data ?? _playbackOf(widget.player.state)),
            ),
          ),
        ),
      );

  Widget _content(QueueState state, _WavePlayback playback) {
    final waveTrack = state.isWaveCurrentSource ? playback.track : null;
    final resume =
        waveTrack != null && playback.status != PlayerPlaybackStatus.error;
    final busy =
        state.isChoosingNext || playback.status == PlayerPlaybackStatus.loading;
    final playing = resume && playback.playing;
    final label = playing
        ? 'Пауза'
        : resume
            ? 'Продолжить волну'
            : 'Запустить волну';
    final text = Theme.of(context).textTheme;
    final unavailable = _waveError(state);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: Center(
        child: SizedBox(
          width: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (waveTrack == null)
                Card(
                  margin: EdgeInsets.zero,
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(children: [
                      Icon(Icons.graphic_eq_rounded,
                          color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Text('Подбор из локальной медиатеки',
                              style: text.titleMedium)),
                    ]),
                  ),
                )
              else
                AndroidTrackDetails(
                    track: waveTrack,
                    editor: widget.editor,
                    builder: (context, waveTrack) => Card(
                          margin: EdgeInsets.zero,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            leading: TrackArtwork(
                                track: waveTrack,
                                size: 48,
                                borderRadius:
                                    AppearanceTokens.of(context).coverRadius),
                            title: Text(waveTrack.displayTitle,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(artistLabel(waveTrack),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: _openPlayer,
                            trailing: AndroidTrackActions(
                                track: waveTrack,
                                feedback:
                                    isSameTrack(waveTrack, state.currentTrack)
                                        ? androidTrackFeedback(
                                            state.currentTrackUserState)
                                        : null,
                                queue: widget.queue,
                                playlists: widget.playlists,
                                editor: widget.editor,
                                nowPlaying: true),
                          ),
                        )),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (waveTrack != null && !widget.embedded)
                    IconButton(
                        tooltip: 'Предыдущий трек',
                        onPressed:
                            busy ? null : () => _command(widget.queue.previous),
                        icon: const Icon(Icons.skip_previous_rounded)),
                  FilledButton.icon(
                    onPressed: busy ? null : _toggle,
                    icon: Icon(playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded),
                    label: Text(label),
                  ),
                  if (waveTrack != null && !widget.embedded)
                    IconButton(
                        tooltip: 'Следующий трек',
                        onPressed: busy || !state.canAdvance
                            ? null
                            : () => _command(widget.queue.next),
                        icon: const Icon(Icons.skip_next_rounded)),
                ],
              ),
              if (busy)
                const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator()),
              if (unavailable != null)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(unavailable,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error))),
              const SizedBox(height: 24),
              Text('Режим подбора', style: text.titleMedium),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final mode in WaveMode.values)
                    ChoiceChip(
                      label: Text(mode.label),
                      selected: mode == state.selectedWaveMode,
                      onSelected: busy
                          ? null
                          : (selected) {
                              if (selected) widget.queue.setWaveMode(mode);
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
          ),
        ),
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
