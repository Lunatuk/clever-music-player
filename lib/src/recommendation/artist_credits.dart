import '../domain/models/track.dart';

/// Resolves track-level credits for one recommendation pass.
final class RecommendationArtistCredits {
  final _tagCache = <String, Set<String>>{};

  Set<String> forTrack(Track? track) {
    if (track == null) return const {};
    final artists = _fromTag(track.artist);
    final main = artists.isEmpty ? _fromTag(track.albumArtist) : artists;
    final title = track.title;
    if (title == null || !_feature.hasMatch(title)) return main;
    return {...main, ..._featuredArtists(title)};
  }

  Set<String> _fromTag(String? value) {
    if (value == null) return const {};
    return _tagCache.putIfAbsent(value, () {
      final firstFeature = _feature.firstMatch(value);
      final main = value.substring(0, firstFeature?.start);
      return {..._names(main, _artistSeparator), ..._featuredArtists(value)};
    });
  }

  static Iterable<String> _featuredArtists(String text) sync* {
    for (final feature in _feature.allMatches(text)) {
      yield* _names(feature.group(1)!, _guestSeparator);
    }
  }

  static Iterable<String> _names(String text, RegExp separator) sync* {
    for (final part in text.split(separator)) {
      final name = part.trim().toLowerCase().replaceAll(_space, ' ');
      if (!_placeholders.contains(name)) yield name;
    }
  }

  static final _feature = RegExp(
    r'(?:\s|\(|\[)\s*(?:feat(?:uring)?|ft)\.?\s+([^()\[\]]+)',
    caseSensitive: false,
  );
  // A bare ampersand can be part of a band's name. Split it only in a
  // marked guest list, where it normally separates individual credits.
  static final _artistSeparator =
      RegExp(r'[,;\x00]|\s+[x×]\s+', caseSensitive: false);
  static final _guestSeparator =
      RegExp(r'[,;&\x00]|\s+[x×]\s+', caseSensitive: false);
  static final _space = RegExp(r'\s+');
  static const _placeholders = {
    '',
    '<unknown>',
    'unknown',
    'unknown artist',
    'неизвестный исполнитель',
    'various artists',
    'разные исполнители',
  };
}
