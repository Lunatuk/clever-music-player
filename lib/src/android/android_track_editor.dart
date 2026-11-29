import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../appearance/appearance_theme.dart';
import '../domain/models/track.dart';
import '../domain/models/track_metadata_update.dart';
import '../domain/repositories/track_repository.dart';
import '../library/custom_artwork_service.dart';
import '../ui/track_artwork.dart';
import '../ui/track_metadata_edit_dialog.dart';

enum _EditAction { metadata, chooseCover, restoreCover }

final class AndroidTrackEditor {
  AndroidTrackEditor({required this.tracks, required this.artwork});

  final TrackRepository tracks;
  final CustomArtworkService artwork;
  bool _editing = false;

  Stream<Track?>? watchTrack(int? id) => switch (tracks) {
        TrackDetailsRepository details when id != null =>
          details.watchTrackById(id),
        _ => null,
      };

  Future<void> open(BuildContext origin, Track selected) async {
    final id = selected.id;
    if (id == null || _editing) return;
    // Keep the dialog bound to the screen when Android advances to a new track.
    final context = ModalRoute.of(origin)?.subtreeContext ?? origin;
    _editing = true;
    try {
      final track = await tracks.findById(id);
      if (!context.mounted) return;
      if (track == null) throw StateError('Трек недоступен.');
      final action = await showModalBottomSheet<_EditAction>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: TrackArtwork(
                      track: track,
                      size: 44,
                      borderRadius:
                          AppearanceTokens.of(sheetContext).coverRadius),
                  title: Text(track.displayTitle,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Редактировать метаданные'),
                    onTap: () =>
                        Navigator.pop(sheetContext, _EditAction.metadata)),
                ListTile(
                    leading: const Icon(Icons.photo_outlined),
                    title: const Text('Выбрать обложку'),
                    onTap: () =>
                        Navigator.pop(sheetContext, _EditAction.chooseCover)),
                if (track.customArtworkPath != null)
                  ListTile(
                      leading: const Icon(Icons.restore_rounded),
                      title: const Text('Вернуть исходную обложку'),
                      onTap: () => Navigator.pop(
                          sheetContext, _EditAction.restoreCover)),
              ],
            ),
          ),
        ),
      );
      if (!context.mounted || action == null) return;
      switch (action) {
        case _EditAction.metadata:
          final update = await showDialog<TrackMetadataUpdate>(
              context: context,
              builder: (_) => TrackMetadataEditDialog(track: track));
          if (update == null || !context.mounted) return;
          await tracks.updateTrackMetadata(update);
        case _EditAction.chooseCover:
          final image = await artwork.pickCustomArtwork();
          if (image == null || !context.mounted) return;
          await tracks.updateCustomArtwork(
              trackId: id,
              path: image.path,
              hash: image.hash,
              mimeType: image.mimeType,
              updatedAt: DateTime.now());
        case _EditAction.restoreCover:
          await tracks.clearCustomArtwork(
              trackId: id, updatedAt: DateTime.now());
      }
      if (context.mounted) _message(context, 'Изменения сохранены');
    } on PlatformException catch (error) {
      if (context.mounted) {
        _message(
            context,
            error.code == 'invalid_artwork'
                ? 'Выберите читаемую обложку PNG, JPEG или WebP до 12 МБ.'
                : 'Не удалось выбрать обложку.');
      }
    } on Object {
      if (context.mounted) {
        _message(context, 'Не удалось сохранить изменения трека.');
      }
    } finally {
      _editing = false;
    }
  }

  void _message(BuildContext context, String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }
}

/// Updates the displayed library row without touching the playing source.
final class AndroidTrackDetails extends StatefulWidget {
  const AndroidTrackDetails(
      {super.key,
      required this.track,
      required this.editor,
      required this.builder});

  final Track track;
  final AndroidTrackEditor? editor;
  final Widget Function(BuildContext, Track) builder;

  @override
  State<AndroidTrackDetails> createState() => _AndroidTrackDetailsState();
}

final class _AndroidTrackDetailsState extends State<AndroidTrackDetails> {
  late var _changes = widget.editor?.watchTrack(widget.track.id);

  @override
  void didUpdateWidget(AndroidTrackDetails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.track.id != oldWidget.track.id ||
        widget.editor != oldWidget.editor) {
      _changes = widget.editor?.watchTrack(widget.track.id);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<Track?>(
        key: ValueKey((widget.editor, widget.track.id)),
        stream: _changes,
        builder: (context, snapshot) =>
            widget.builder(context, snapshot.data ?? widget.track),
      );
}
