import 'package:flutter/material.dart';

import '../domain/models/playlist.dart';
import '../domain/models/track.dart';
import '../domain/repositories/playlist_repository.dart';
import '../queue/playback_queue_service.dart';
import '../ui/track_display_helpers.dart';
import 'android_artist_link.dart';
import 'android_track_editor.dart';

Future<void> addAndroidTrackToPlaylist(
    BuildContext context, PlaylistRepository repository, Track track) async {
  final trackId = track.id;
  if (trackId == null) return;
  final destination = await showDialog<({int? id})>(
    context: context,
    builder: (context) => _PlaylistDestinationDialog(repository: repository),
  );
  if (destination == null || !context.mounted) return;
  var playlistId = destination.id;
  if (playlistId == null) {
    final name = await _askPlaylistName(context, 'Создать плейлист');
    if (name == null || !context.mounted) return;
    playlistId = await repository.createPlaylist(name);
  }
  await repository.addTrackToPlaylist(playlistId, trackId);
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Трек в плейлисте')));
  }
}

final class AndroidPlaylistsScreen extends StatefulWidget {
  const AndroidPlaylistsScreen(
      {super.key,
      required this.repository,
      required this.queue,
      this.editor,
      this.onArtist,
      this.embedded = false});

  final PlaylistRepository repository;
  final PlaybackQueueService queue;
  final AndroidTrackEditor? editor;
  final ValueChanged<String>? onArtist;
  final bool embedded;

  @override
  State<AndroidPlaylistsScreen> createState() => _AndroidPlaylistsScreenState();
}

enum _PlaylistAction { rename, delete }

final class _AndroidPlaylistsScreenState extends State<AndroidPlaylistsScreen> {
  late final _playlists = widget.repository.watchPlaylists();
  bool _busy = false;

  Future<void> _edit(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await write();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось сохранить изменения плейлиста.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _edit(() async {
        final name = await _askPlaylistName(context, 'Создать плейлист');
        if (name == null || !mounted) return;
        await widget.repository.createPlaylist(name);
      });

  Future<void> _change(PlaylistWithCount playlist, _PlaylistAction action) =>
      _edit(() async {
        final id = playlist.id!;
        switch (action) {
          case _PlaylistAction.rename:
            final name = await _askPlaylistName(
                context, 'Переименовать плейлист',
                initialName: playlist.name);
            if (name == null || !mounted) return;
            await widget.repository.renamePlaylist(id, name);
          case _PlaylistAction.delete:
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Удалить плейлист?'),
                content: const Text('Треки останутся в медиатеке.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Отмена')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Удалить')),
                ],
              ),
            );
            if (confirmed != true || !mounted) return;
            await widget.repository.deletePlaylist(id);
        }
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            automaticallyImplyLeading: !widget.embedded,
            title: const Text('Плейлисты'),
            actions: [
              IconButton(
                  tooltip: 'Создать плейлист',
                  onPressed: _busy ? null : _create,
                  icon: const Icon(Icons.playlist_add_rounded)),
            ]),
        body: SafeArea(
          top: false,
          bottom: !widget.embedded,
          child: StreamBuilder<List<PlaylistWithCount>>(
            stream: _playlists,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(
                    child: Text('Не удалось открыть плейлисты.'));
              }
              final playlists = snapshot.data;
              if (playlists == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (playlists.isEmpty) {
                return Center(
                    child: FilledButton.icon(
                        onPressed: _busy ? null : _create,
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('Создать плейлист')));
              }
              return ListView.builder(
                itemCount: playlists.length,
                itemBuilder: (context, index) {
                  final playlist = playlists[index];
                  return ListTile(
                    leading: const Icon(Icons.queue_music_rounded),
                    title: Text(playlist.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(trackCountLabel(playlist.trackCount)),
                    trailing: PopupMenuButton<_PlaylistAction>(
                      tooltip: 'Действия с плейлистом',
                      enabled: !_busy,
                      onSelected: (action) => _change(playlist, action),
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                            value: _PlaylistAction.rename,
                            child: Text('Переименовать')),
                        PopupMenuItem(
                            value: _PlaylistAction.delete,
                            child: Text('Удалить плейлист')),
                      ],
                    ),
                    onTap: _busy
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => _PlaylistTracksScreen(
                                    playlist: playlist.playlist,
                                    repository: widget.repository,
                                    queue: widget.queue,
                                    onArtist: widget.onArtist,
                                    editor: widget.editor))),
                  );
                },
              );
            },
          ),
        ),
      );
}

enum _PlaylistTrackAction { playNext, queue, moveUp, moveDown, remove, edit }

final class _PlaylistTracksScreen extends StatefulWidget {
  const _PlaylistTracksScreen({
    required this.playlist,
    required this.repository,
    required this.queue,
    required this.editor,
    this.onArtist,
  });

  final Playlist playlist;
  final PlaylistRepository repository;
  final PlaybackQueueService queue;
  final AndroidTrackEditor? editor;
  final ValueChanged<String>? onArtist;

  @override
  State<_PlaylistTracksScreen> createState() => _PlaylistTracksScreenState();
}

final class _PlaylistTracksScreenState extends State<_PlaylistTracksScreen> {
  late final int _id = widget.playlist.id!;
  late final _entries = widget.repository.watchPlaylistTracks(_id);
  bool _busy = false;

  Future<void> _command(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Не удалось выполнить действие с треком.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(List<PlaylistEntry> entries, PlaylistEntry entry) =>
      _command(() async {
        await widget.queue.playPlaylist(
            playlistId: _id,
            playlistName: widget.playlist.name,
            entries: entries,
            startTrackId: entry.trackId);
        if (widget.queue.state.lastError != null) {
          throw StateError('Не удалось запустить плейлист.');
        }
      });

  Future<void> _reorder(List<PlaylistEntry> entries, int from, int to) =>
      _command(() async {
        if (from == to || to < 0 || to >= entries.length) return;
        final ids = entries.map((entry) => entry.trackId).toList();
        final moved = ids.removeAt(from);
        ids.insert(to, moved);
        await widget.repository
            .reorderPlaylistTracks(playlistId: _id, trackIds: ids);
      });

  Future<void> _change(
      List<PlaylistEntry> entries, int index, _PlaylistTrackAction action) {
    final entry = entries[index];
    return switch (action) {
      _PlaylistTrackAction.moveUp => _reorder(entries, index, index - 1),
      _PlaylistTrackAction.moveDown => _reorder(entries, index, index + 1),
      _PlaylistTrackAction.remove => _command(
          () => widget.repository.removeTrackFromPlaylist(_id, entry.trackId)),
      _PlaylistTrackAction.edit =>
        _command(() => widget.editor!.open(context, entry.track)),
      _PlaylistTrackAction.playNext ||
      _PlaylistTrackAction.queue =>
        _command(() async {
          await widget.queue.addToQueue(entry.track,
              playNext: action == _PlaylistTrackAction.playNext);
          if (widget.queue.state.lastError != null) {
            throw StateError('Трек не добавлен в очередь.');
          }
        }),
    };
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<List<PlaylistEntry>>(
        stream: _entries,
        builder: (context, snapshot) {
          final entries = snapshot.data;
          final first = entries?.where((entry) => entry.isPlayable).firstOrNull;
          return Scaffold(
            appBar: AppBar(title: Text(widget.playlist.name), actions: [
              IconButton(
                  tooltip: 'Воспроизвести плейлист',
                  onPressed: first == null || _busy
                      ? null
                      : () => _play(entries!, first),
                  icon: const Icon(Icons.play_arrow_rounded)),
            ]),
            body: SafeArea(
              top: false,
              child: switch (entries) {
                _ when snapshot.hasError => const Center(
                    child: Text('Не удалось открыть треки плейлиста.')),
                null => const Center(child: CircularProgressIndicator()),
                [] => const Center(
                      child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Добавьте треки через меню в медиатеке.',
                        textAlign: TextAlign.center),
                  )),
                _ => ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    itemCount: entries.length,
                    onReorder: (from, to) =>
                        _reorder(entries, from, from < to ? to - 1 : to),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      return ListTile(
                        key: ValueKey(entry.trackId),
                        leading: _busy || entries.length < 2
                            ? const Icon(Icons.music_note_rounded)
                            : ReorderableDragStartListener(
                                index: index,
                                child: const Tooltip(
                                    message: 'Перетащить трек',
                                    child: Padding(
                                        padding: EdgeInsets.all(8),
                                        child:
                                            Icon(Icons.drag_handle_rounded)))),
                        title: Text(entry.track.displayTitle,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: entry.isPlayable
                            ? AndroidArtistLink(
                                track: entry.track, onArtist: widget.onArtist)
                            : Text(
                                entry.unavailableReason ?? 'Трек недоступен'),
                        onTap: entry.isPlayable && !_busy
                            ? () => _play(entries, entry)
                            : null,
                        trailing: PopupMenuButton<_PlaylistTrackAction>(
                          tooltip: 'Действия с треком плейлиста',
                          enabled: !_busy,
                          onSelected: (action) =>
                              _change(entries, index, action),
                          itemBuilder: (_) => [
                            if (entry.isPlayable) ...const [
                              PopupMenuItem(
                                  value: _PlaylistTrackAction.playNext,
                                  child: Text('Включить следующим')),
                              PopupMenuItem(
                                  value: _PlaylistTrackAction.queue,
                                  child: Text('В конец очереди')),
                            ],
                            if (index > 0)
                              const PopupMenuItem(
                                  value: _PlaylistTrackAction.moveUp,
                                  child: Text('Поднять выше')),
                            if (index + 1 < entries.length)
                              const PopupMenuItem(
                                  value: _PlaylistTrackAction.moveDown,
                                  child: Text('Опустить ниже')),
                            if (widget.editor != null)
                              const PopupMenuItem(
                                  value: _PlaylistTrackAction.edit,
                                  child: Text('Редактировать трек')),
                            const PopupMenuItem(
                                value: _PlaylistTrackAction.remove,
                                child: Text('Убрать из плейлиста')),
                          ],
                        ),
                      );
                    },
                  ),
              },
            ),
          );
        },
      );
}

final class _PlaylistDestinationDialog extends StatefulWidget {
  const _PlaylistDestinationDialog({required this.repository});
  final PlaylistRepository repository;

  @override
  State<_PlaylistDestinationDialog> createState() =>
      _PlaylistDestinationDialogState();
}

final class _PlaylistDestinationDialogState
    extends State<_PlaylistDestinationDialog> {
  late final _playlists = widget.repository.watchPlaylists();

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Добавить в плейлист'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          height: MediaQuery.sizeOf(context).height * 0.32,
          child: StreamBuilder<List<PlaylistWithCount>>(
            stream: _playlists,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(
                    child: Text('Не удалось открыть плейлисты.'));
              }
              final playlists = snapshot.data;
              if (playlists == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return ListView.builder(
                itemCount: playlists.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return ListTile(
                        leading: const Icon(Icons.playlist_add_rounded),
                        title: const Text('Новый плейлист'),
                        onTap: () =>
                            Navigator.pop(context, (id: null as int?)));
                  }
                  final playlist = playlists[index - 1];
                  return ListTile(
                      title: Text(playlist.name,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(trackCountLabel(playlist.trackCount)),
                      onTap: () => Navigator.pop(context, (id: playlist.id)));
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена')),
        ],
      );
}

Future<String?> _askPlaylistName(BuildContext context, String title,
        {String? initialName}) =>
    showDialog<String>(
      context: context,
      builder: (context) =>
          _PlaylistNameDialog(title: title, initialName: initialName),
    );

final class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({required this.title, this.initialName});
  final String title;
  final String? initialName;

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

final class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final _controller = TextEditingController(text: widget.initialName);
  final _form = GlobalKey<FormState>();

  void _save() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _controller.text.trim());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        scrollable: true,
        content: Form(
          key: _form,
          child: TextFormField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: 'Название плейлиста'),
            validator: (value) =>
                (value ?? '').trim().isEmpty ? 'Введите название' : null,
            onFieldSubmitted: (_) => _save(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена')),
          FilledButton(onPressed: _save, child: const Text('Сохранить')),
        ],
      );
}
