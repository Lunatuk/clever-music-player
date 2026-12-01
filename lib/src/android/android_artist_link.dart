import 'package:flutter/material.dart';

import '../domain/models/track.dart';
import '../ui/track_display_helpers.dart';

final class AndroidArtistLink extends StatelessWidget {
  const AndroidArtistLink(
      {super.key,
      required this.track,
      this.onArtist,
      this.style,
      this.maxLines = 1});

  final Track track;
  final ValueChanged<String>? onArtist;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final artist = track.artist?.trim();
    final label = Text(artistLabel(track),
        style: style,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        textWidthBasis: TextWidthBasis.longestLine);
    if (artist == null || artist.isEmpty || onArtist == null) return label;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: 1,
      heightFactor: 1,
      child: Tooltip(
        message: 'Треки исполнителя $artist',
        child: InkWell(
          borderRadius: BorderRadius.circular(5),
          onTap: () => onArtist!(artist),
          child: label,
        ),
      ),
    );
  }
}
