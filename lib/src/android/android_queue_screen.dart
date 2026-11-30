import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../domain/models/track.dart';
import '../queue/playback_queue_service.dart';
import '../queue/queue_state.dart';
import 'android_artist_link.dart';

final class AndroidQueueScreen extends StatelessWidget {
  const AndroidQueueScreen({super.key, required this.queue, this.onArtist});

  final PlaybackQueueService queue;
  final ValueChanged<String>? onArtist;

  void _edit(BuildContext context, List<Track> displayed, VoidCallback action) {
    if (queue.state.isChoosingNext ||
        !listEquals(displayed, queue.state.manualQueue)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Очередь изменилась. Повторите действие.')));
      return;
    }
    action();
  }

  Future<void> _play(BuildContext context, int index) async {
    await queue.playQueuedTrackNow(index);
    if (context.mounted && queue.state.lastError != null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Не удалось воспроизвести трек из очереди.')));
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<QueueState>(
        stream: queue.stateStream,
        initialData: queue.state,
        builder: (context, snapshot) {
          final state = snapshot.data ?? queue.state;
          final tracks = state.manualQueue;
          final current = state.currentTrack;
          final occurrences = <String, int>{};
          final keys = [
            for (final track in tracks)
              ValueKey((
                track.filePath,
                occurrences.update(track.filePath, (count) => count + 1,
                    ifAbsent: () => 0)
              )),
          ];
          return Scaffold(
            appBar: AppBar(title: const Text('Очередь'), actions: [
              IconButton(
                tooltip: 'Очистить очередь',
                onPressed: tracks.isEmpty || state.isChoosingNext
                    ? null
                    : () => _edit(context, tracks, queue.clearQueue),
                icon: const Icon(Icons.clear_all_rounded),
              ),
            ]),
            body: SafeArea(
              top: false,
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                header: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (current != null) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Text('Текущий трек',
                            style: Theme.of(context).textTheme.titleSmall),
                      ),
                      ListTile(
                        leading: const Icon(Icons.music_note_rounded),
                        title: Text(current.displayTitle,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: AndroidArtistLink(
                            track: current, onArtist: onArtist),
                      ),
                    ],
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Text(
                          tracks.isEmpty
                              ? 'Очередь пуста. Добавьте треки через меню в медиатеке или плейлисте.'
                              : 'Добавленные треки',
                          style: Theme.of(context).textTheme.titleSmall),
                    ),
                  ],
                ),
                itemCount: tracks.length,
                onReorder: (from, to) => _edit(context, tracks,
                    () => queue.moveQueuedTrack(from, from < to ? to - 1 : to)),
                itemBuilder: (context, index) => ListTile(
                  key: keys[index],
                  leading: tracks.length < 2 || state.isChoosingNext
                      ? const Icon(Icons.music_note_outlined)
                      : ReorderableDragStartListener(
                          index: index,
                          child: const Tooltip(
                              message: 'Перетащить трек',
                              child: Padding(
                                  padding: EdgeInsets.all(8),
                                  child: Icon(Icons.drag_handle_rounded)))),
                  title: Text(tracks[index].displayTitle,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: AndroidArtistLink(
                      track: tracks[index], onArtist: onArtist),
                  onTap: state.isChoosingNext
                      ? null
                      : () =>
                          _edit(context, tracks, () => _play(context, index)),
                  trailing: PopupMenuButton<_QueueAction>(
                    tooltip: 'Действия с треком очереди',
                    enabled: !state.isChoosingNext,
                    onSelected: (action) => _edit(context, tracks, () {
                      switch (action) {
                        case _QueueAction.play:
                          _play(context, index);
                        case _QueueAction.moveUp:
                          queue.moveQueuedTrack(index, index - 1);
                        case _QueueAction.moveDown:
                          queue.moveQueuedTrack(index, index + 1);
                        case _QueueAction.remove:
                          queue.removeQueuedTrack(index);
                      }
                    }),
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                          value: _QueueAction.play,
                          child: Text('Воспроизвести сейчас')),
                      if (index > 0)
                        const PopupMenuItem(
                            value: _QueueAction.moveUp,
                            child: Text('Поднять выше')),
                      if (index + 1 < tracks.length)
                        const PopupMenuItem(
                            value: _QueueAction.moveDown,
                            child: Text('Опустить ниже')),
                      const PopupMenuItem(
                          value: _QueueAction.remove,
                          child: Text('Убрать из очереди')),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
}

enum _QueueAction { play, moveUp, moveDown, remove }
