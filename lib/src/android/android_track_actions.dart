import 'package:flutter/material.dart';

import '../domain/models/track.dart';
import '../domain/models/track_user_state.dart';
import '../domain/repositories/playlist_repository.dart';
import '../queue/playback_queue_service.dart';
import 'android_playlists_screen.dart';
import 'android_track_editor.dart';

enum _TrackAction { like, dislike, playNext, queue, playlist, edit, explain }

TrackFeedback? androidTrackFeedback(TrackUserState? state) {
  if (state?.isHidden == true) return TrackFeedback.dislike;
  return state?.isFavorite == true ? TrackFeedback.like : null;
}

final class AndroidTrackActions extends StatelessWidget {
  const AndroidTrackActions({
    super.key,
    required this.track,
    required this.feedback,
    required this.queue,
    this.playlists,
    this.editor,
    this.nowPlaying = false,
    this.onExplainRecommendation,
  });

  final Track track;
  final TrackFeedback? feedback;
  final PlaybackQueueService queue;
  final PlaylistRepository? playlists;
  final AndroidTrackEditor? editor;
  final bool nowPlaying;
  final VoidCallback? onExplainRecommendation;

  Future<void> _apply(BuildContext context, _TrackAction action) async {
    try {
      switch (action) {
        case _TrackAction.like:
          await queue.toggleLike(track);
        case _TrackAction.dislike:
          await queue.toggleDislike(track);
        case _TrackAction.playNext || _TrackAction.queue:
          await queue.addToQueue(track,
              playNext: action == _TrackAction.playNext);
        case _TrackAction.playlist:
          await addAndroidTrackToPlaylist(context, playlists!, track);
          return;
        case _TrackAction.edit:
          await editor?.open(context, track);
          return;
        case _TrackAction.explain:
          onExplainRecommendation?.call();
          return;
      }
      if (queue.state.lastError != null) {
        throw StateError('Действие с треком не выполнено.');
      }
      if (context.mounted &&
          (action == _TrackAction.playNext || action == _TrackAction.queue)) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Трек в очереди')));
      }
    } on Object {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Не удалось выполнить действие с треком.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (track.id == null) return const SizedBox.shrink();
    return PopupMenuButton<_TrackAction>(
      tooltip: nowPlaying ? 'Действия с текущим треком' : 'Действия с треком',
      icon: Icon(switch (feedback) {
        TrackFeedback.like => Icons.favorite_rounded,
        TrackFeedback.dislike => Icons.thumb_down_rounded,
        null => Icons.more_vert_rounded,
      }),
      onSelected: (action) => _apply(context, action),
      itemBuilder: (_) => [
        if (onExplainRecommendation != null)
          const PopupMenuItem(
              value: _TrackAction.explain, child: Text('Почему этот трек?')),
        PopupMenuItem(
          value: _TrackAction.like,
          child: Text(feedback == TrackFeedback.like
              ? 'Убрать из избранного'
              : 'В избранное'),
        ),
        PopupMenuItem(
          value: _TrackAction.dislike,
          child: Text(feedback == TrackFeedback.dislike
              ? 'Убрать дизлайк'
              : 'Не нравится'),
        ),
        if (playlists != null) ...const [
          PopupMenuItem(
              value: _TrackAction.playNext, child: Text('Включить следующим')),
          PopupMenuItem(
              value: _TrackAction.queue, child: Text('В конец очереди')),
          PopupMenuItem(
              value: _TrackAction.playlist, child: Text('Добавить в плейлист')),
        ],
        if (editor != null)
          const PopupMenuItem(
              value: _TrackAction.edit, child: Text('Редактировать трек')),
      ],
    );
  }
}
