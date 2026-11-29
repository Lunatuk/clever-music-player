import 'package:clever_music_player/src/domain/models/genre_filter.dart';
import 'package:clever_music_player/src/domain/models/track.dart';
import 'package:clever_music_player/src/library/genre_preferences.dart';
import 'package:clever_music_player/src/library/library_track_list.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_audio_folders.dart';

Track track(int id, String? genre) => Track(
      id: id,
      filePath: 'music/$id.flac',
      title: 'Track $id',
      genre: genre,
      addedAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

void main() {
  test('genres keep compound tags and normalize known spelling variants', () {
    expect(genreKeys('R ＆ B; Hip Hop\u0000 Rock/Pop; пост‑панк'),
        {'r&b', 'хип-хоп', 'rock/pop', 'пост-панк'});
    expect(genreKeys(' Indie Rock; Doom Jazz ', subgenres: true),
        {'indie rock', 'doom jazz', 'rock'});
  });

  test('library allows all or any includes with exclusions and untagged', () {
    final tracks = [
      track(1, 'Indie Rock; Jazz'),
      track(2, 'Rock'),
      track(3, null),
      track(4, 'Jazz; Rock; Electronic'),
    ];
    Iterable<int?> visible(GenreFilter filter) => buildVisibleLibraryTracks(
          tracks: tracks,
          searchQuery: '',
          showMissingTracks: false,
          sortOption: LibraryTrackSortOption.title,
          genreFilter: filter,
        ).map((track) => track.id);
    expect(visible(const GenreFilter(included: {'rock', 'jazz'})), [1, 2, 4]);
    expect(
      visible(const GenreFilter(
        included: {'rock', 'jazz'},
        excluded: {'electronic'},
        matchAll: true,
        subgenres: true,
        untagged: true,
      )),
      [1, 3],
    );
    expect(visible(const GenreFilter(untagged: true)), [3]);
  });

  test('library and Wave filters survive simultaneous saves and restart',
      () async {
    final settings = TestFolderSettings();
    final initial = GenrePreferences(settings);
    await Future.wait([
      initial.update(GenreScope.library, const GenreFilter(included: {'jazz'})),
      initial.update(GenreScope.wave,
          const GenreFilter(preferred: {'rock'}, subgenres: true)),
    ]);
    await initial.close();
    final reopened = GenrePreferences(settings);
    addTearDown(reopened.close);
    await reopened.restore();
    expect(reopened[GenreScope.library].included, {'jazz'});
    expect(reopened[GenreScope.wave].active, isFalse);
    expect(reopened[GenreScope.wave].favors(track(1, 'Indie Rock')), isTrue);
  });
}
