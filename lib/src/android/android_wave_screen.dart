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
    this.embedded = false,
  });

  final PlayerService player;
  final PlaybackQueueService queue;
  final PlaylistRepository playlists;
  final AndroidTrackEditor? editor;
  final Future<void> Function()? stop;
  final VoidCallback? onSettings;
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

  Future<void> _togglePlayback() => _command(
        widget.player.isPlaying ? widget.player.pause : widget.player.play,
      );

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
          actions: [
            if (widget.onSettings != null)
              IconButton(
                tooltip: 'Настройки',
                icon: const Icon(Icons.settings_outlined),
                onPressed: widget.onSettings,
              ),
          ],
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
    final track = playback.track;
    final busy =
        state.isChoosingNext || playback.status == PlayerPlaybackStatus.loading;
    final text = Theme.of(context).textTheme;
    final unavailable = _waveError(state);
    return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
              child: Center(
                child: SizedBox(
                  width: 560,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _hero(state, playback,
                          busy: busy,
                          height: (constraints.maxHeight * .58)
                              .clamp(206.0, 340.0)),
                      if (track != null &&
                          !state.isWaveCurrentSource &&
                          playback.status != PlayerPlaybackStatus.error)
                        Align(
                          child: TextButton.icon(
                            onPressed: busy
                                ? null
                                : () => _command(widget.queue.playSmartNext),
                            icon: const Icon(Icons.graphic_eq_rounded),
                            label: const Text('Запустить волну'),
                          ),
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
                                    color:
                                        Theme.of(context).colorScheme.error))),
                      const SizedBox(height: 18),
                      Text('Режим подбора', style: text.titleMedium),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final mode in WaveMode.values)
                            ChoiceChip(
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(mode.label),
                              ),
                              selected: mode == state.selectedWaveMode,
                              onSelected: busy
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
                  ),
                ),
              ),
            ));
  }

  Widget _hero(QueueState queueState, _WavePlayback playback,
      {required bool busy, required double height}) {
    final colors = Theme.of(context).colorScheme;
    final track = playback.track;
    final canControl =
        track != null && playback.status != PlayerPlaybackStatus.error;
    final glass = colors.surface.withValues(alpha: .66);
    final centerGlass = Color.alphaBlend(colors.primary.withValues(alpha: .22),
        colors.surface.withValues(alpha: .65));
    final outline =
        BorderSide(color: colors.outlineVariant.withValues(alpha: .68));
    Widget transport(IconData icon, String label, VoidCallback? command,
            {bool main = false}) =>
        IconButton(
          tooltip: label,
          icon: Icon(icon, size: main ? 38 : 29),
          onPressed: command,
          style: IconButton.styleFrom(
            minimumSize: Size.square(main ? 76 : 56),
            backgroundColor: main ? centerGlass : glass,
            foregroundColor: colors.onSurface,
            side: outline,
          ),
        );

    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Stack(
        children: [
          Positioned.fill(
            child: AndroidWaveSurface(playing: playback.playing && canControl),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (canControl)
                      Wrap(
                        key: const ValueKey('android-wave-controls'),
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          transport(
                              Icons.skip_previous_rounded,
                              'Предыдущий трек',
                              busy
                                  ? null
                                  : () => _command(widget.queue.previous)),
                          transport(
                            playback.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            playback.playing
                                ? 'Пауза'
                                : (queueState.isWaveCurrentSource
                                    ? 'Продолжить волну'
                                    : 'Воспроизвести'),
                            busy ? null : _togglePlayback,
                            main: true,
                          ),
                          transport(
                              Icons.skip_next_rounded,
                              'Следующий трек',
                              busy || !queueState.canAdvance
                                  ? null
                                  : () => _command(widget.queue.next)),
                        ],
                      )
                    else
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () => _command(widget.queue.playSmartNext),
                        style: FilledButton.styleFrom(
                          backgroundColor: centerGlass,
                          foregroundColor: colors.onSurface,
                          side: outline,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 21, vertical: 15),
                        ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 30),
                        label: const Text('Запустить волну',
                            textAlign: TextAlign.center),
                      ),
                    if (track != null)
                      AndroidTrackDetails(
                        track: track,
                        editor: widget.editor,
                        builder: (context, track) => Material(
                          color: glass,
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding:
                                const EdgeInsets.only(left: 10, right: 2),
                            leading: TrackArtwork(
                              track: track,
                              size: 44,
                              borderRadius:
                                  AppearanceTokens.of(context).coverRadius,
                            ),
                            title: Text(track.displayTitle,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(artistLabel(track),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: _openPlayer,
                            trailing: AndroidTrackActions(
                              track: track,
                              feedback:
                                  isSameTrack(track, queueState.currentTrack)
                                      ? androidTrackFeedback(
                                          queueState.currentTrackUserState)
                                      : null,
                              queue: widget.queue,
                              playlists: widget.playlists,
                              editor: widget.editor,
                              nowPlaying: true,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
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
