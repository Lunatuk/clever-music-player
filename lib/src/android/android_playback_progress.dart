import 'package:flutter/material.dart';

import '../domain/models/track.dart';
import '../player/player_progress.dart';
import '../player/player_service.dart';
import '../player/player_state.dart';

typedef _TrackSource = ({int? id, String path});

_TrackSource? _sourceOf(Track? track) =>
    track == null ? null : (id: track.id, path: track.filePath);

final class AndroidPlaybackProgress extends StatefulWidget {
  const AndroidPlaybackProgress({
    super.key,
    required this.player,
    required this.state,
    this.showTime = false,
  });

  final PlayerService player;
  final PlayerState state;
  final bool showTime;

  @override
  State<AndroidPlaybackProgress> createState() =>
      _AndroidPlaybackProgressState();
}

final class _AndroidPlaybackProgressState
    extends State<AndroidPlaybackProgress> {
  _TrackSource? _dragSource;
  Duration? _preview;
  int _revision = 0;

  @override
  void didUpdateWidget(AndroidPlaybackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.player != oldWidget.player ||
        _sourceOf(widget.state.currentTrack) !=
            _sourceOf(oldWidget.state.currentTrack) ||
        widget.state.status == PlayerPlaybackStatus.loading ||
        widget.state.status == PlayerPlaybackStatus.error) {
      _dragSource = null;
      _preview = null;
      _revision++;
    }
  }

  Future<void> _seek(_TrackSource source, double value) async {
    if (_dragSource != source) return;
    final player = widget.player;
    final state = player.state;
    final duration = state.duration ?? state.currentTrack?.duration;
    final revision = ++_revision;
    try {
      if (_sourceOf(state.currentTrack) == source &&
          duration != null &&
          duration > Duration.zero &&
          state.status != PlayerPlaybackStatus.loading &&
          state.status != PlayerPlaybackStatus.error) {
        await player.seek(PlayerProgress.fromSliderValue(value, duration));
      }
    } on Object {
      if (mounted && _revision == revision) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось изменить позицию воспроизведения.')));
      }
    } finally {
      if (mounted && _revision == revision) {
        setState(() {
          _dragSource = null;
          _preview = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final source = _sourceOf(state.currentTrack);
    final duration = state.duration ?? state.currentTrack?.duration;
    final progress = PlayerProgress(
        position: state.position,
        duration: duration,
        dragPosition: _dragSource == source ? _preview : null);
    final canSeek = source != null &&
        (duration?.inMilliseconds ?? 0) > 0 &&
        state.status != PlayerPlaybackStatus.loading &&
        state.status != PlayerPlaybackStatus.error;
    final slider = Slider(
      value: progress.valueMilliseconds,
      max: progress.maxMilliseconds < 1 ? 1 : progress.maxMilliseconds,
      semanticFormatterCallback: (value) =>
          PlayerProgress.formatDuration(Duration(milliseconds: value.round())),
      onChangeStart: canSeek
          ? (value) {
              _revision++;
              _dragSource = source;
            }
          : null,
      onChanged: canSeek
          ? (value) {
              if (_dragSource != source) return;
              setState(() =>
                  _preview = PlayerProgress.fromSliderValue(value, duration!));
            }
          : null,
      onChangeEnd: canSeek ? (value) => _seek(source, value) : null,
    );
    if (!widget.showTime) return slider;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        slider,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(PlayerProgress.formatDuration(progress.displayPosition)),
              Text(PlayerProgress.formatDuration(progress.displayDuration)),
            ],
          ),
        ),
      ],
    );
  }
}
