import 'track.dart';

const _aliases = {
  'hip hop': 'хип-хоп',
  'hip-hop': 'хип-хоп',
  'хип хоп': 'хип-хоп',
  'rhythm and blues': 'r&b',
  'rhythm & blues': 'r&b',
  'r & b': 'r&b',
  'рок': 'rock',
  'электроника': 'electronic',
  'метал': 'metal',
  'металл': 'metal',
  'джаз': 'jazz',
};

// Explicit relationships keep unknown labels and compound genres intact.
const _parentGenres = {
  'alternative rock': 'rock',
  'indie rock': 'rock',
  'hard rock': 'rock',
  'progressive rock': 'rock',
  'punk rock': 'rock',
  'death metal': 'metal',
  'black metal': 'metal',
  'heavy metal': 'metal',
  'progressive metal': 'metal',
  'house': 'electronic',
  'techno': 'electronic',
  'trance': 'electronic',
  'drum and bass': 'electronic',
  'boom bap': 'хип-хоп',
  'bebop': 'jazz',
};

final _genreSpaces = RegExp(r'\s+', unicode: true);
final _genreDashes = RegExp('[‐‑‒–—−]');
final _genreSeparators = RegExp(r'[;\x00\r\n]+');

String normalizeGenre(String raw) {
  final folded = String.fromCharCodes(raw.runes.map((code) {
    if (code >= 0xff01 && code <= 0xff5e) return code - 0xfee0;
    return code == 0x3000 ? 0x20 : code;
  }));
  final normal = folded
      .toLowerCase()
      .replaceAll(_genreDashes, '-')
      .replaceAll(_genreSpaces, ' ')
      .trim();
  return _aliases[normal] ?? normal;
}

Iterable<String> genreLabels(String? raw) => (raw ?? '')
    .split(_genreSeparators)
    .map((part) => part.trim())
    .where((value) => value.isNotEmpty && value.length <= 128);

Set<String> genreKeys(String? raw, {bool subgenres = false}) {
  final keys =
      genreLabels(raw).map(normalizeGenre).where((x) => x.isNotEmpty).toSet();
  if (!subgenres) return keys;
  return {
    ...keys,
    for (final key in keys)
      if (_parentGenres[key] case final parent?) parent,
  };
}

String? joinGenreTags(Iterable<String> genres) {
  final raw = genres
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toSet();
  return raw.isEmpty ? null : raw.join('; ');
}

final class GenreFilter {
  const GenreFilter({
    this.included = const {},
    this.excluded = const {},
    this.preferred = const {},
    this.matchAll = false,
    this.untagged = false,
    this.subgenres = false,
  });

  final Set<String> included, excluded, preferred;
  final bool matchAll, untagged, subgenres;

  bool get active => included.isNotEmpty || excluded.isNotEmpty || untagged;
  bool get configured => active || preferred.isNotEmpty;

  bool matches(Track track) {
    if (!active) return true;
    return matchesKeys(genreKeys(track.genre, subgenres: subgenres));
  }

  bool matchesKeys(Set<String> keys) {
    if (excluded.any(keys.contains)) return false;
    if (keys.isEmpty) return untagged || included.isEmpty;
    if (included.isEmpty) return !untagged;
    return matchAll
        ? included.every(keys.contains)
        : included.any(keys.contains);
  }

  bool favors(Track track) =>
      preferred.isNotEmpty &&
      genreKeys(track.genre, subgenres: subgenres).any(preferred.contains);

  Map<String, Object> encode() => {
        'in': included.toList(),
        'out': excluded.toList(),
        'prefer': preferred.toList(),
        'all': matchAll,
        'untagged': untagged,
        'subgenres': subgenres,
      };

  static GenreFilter decode(Object? raw) {
    if (raw is! Map) return const GenreFilter();
    Set<String> values(String key) => Set.unmodifiable(
          (raw[key] is List ? raw[key] as List : const [])
              .take(200)
              .whereType<String>()
              .where((item) => item.length <= 128)
              .map(normalizeGenre)
              .where((item) => item.isNotEmpty),
        );
    return GenreFilter(
      included: values('in'),
      excluded: values('out'),
      preferred: values('prefer'),
      matchAll: raw['all'] == true,
      untagged: raw['untagged'] == true,
      subgenres: raw['subgenres'] == true,
    );
  }
}
