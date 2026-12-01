import 'dart:async';

import 'package:clever_music_player/src/android/android_exact_copies.dart';
import 'package:clever_music_player/src/data/drift/app_database.dart';
import 'package:clever_music_player/src/data/repositories/drift_repositories.dart';
import 'package:clever_music_player/src/domain/models/models.dart';
import 'package:clever_music_player/src/library/library_scan_control.dart';
import 'package:clever_music_player/src/library/library_track_list.dart';
import 'package:clever_music_player/src/library_sync/source_fingerprint_probe.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase database;
  late DriftTrackRepository tracks;
  late _Probe probe;
  late AndroidExactCopies copies;
  final clock = DateTime(2026, 11, 30);
  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    tracks = DriftTrackRepository(database);
    probe = _Probe();
    copies = AndroidExactCopies(tracks: tracks, hashes: tracks, probe: probe);
  });
  tearDown(() async {
    await copies.close();
    copies.dispose();
    await database.close();
  });

  Track song(String document, int bytes, {String? hash, DateTime? seenAt}) =>
      Track.fromSource(
        source: ContentUriAudioSource(
            'content://test/tree/music/document/$document'),
        title: 'Same title',
        fileSizeBytes: bytes,
        contentHash: hash,
        lastSeenAt: seenAt ?? clock,
        addedAt: clock,
        updatedAt: clock,
      );

  Future<List<Track>> visible({bool includeExact = false}) async =>
      buildVisibleLibraryTracks(
        tracks: await tracks.listTracks(),
        searchQuery: '',
        showMissingTracks: false,
        sortOption: LibraryTrackSortOption.title,
        showExactCopies: includeExact,
      );

  test('hashes only same-size files and keeps distinct same-title tracks',
      () async {
    final original = song('a', 3);
    final copy = song('copy', 3);
    final different = song('other', 3);
    final unique = song('unique', 4);
    await tracks.upsertScannedTracks([original, copy, different, unique]);
    await copies.check();

    expect(probe.checked,
        unorderedEquals([original.source, copy.source, different.source]));
    expect((await visible()).map((row) => row.source),
        unorderedEquals([original.source, different.source, unique.source]));
    expect(await visible(includeExact: true), hasLength(4));
    expect((await tracks.findByPath(unique.filePath))?.contentHash, isNull);

    await tracks
        .upsertScannedTracks([copy], unchangedDocuments: {copy.filePath});
    expect(await visible(), hasLength(3));
    await tracks.upsertScannedTracks([copy]);
    expect(await visible(), hasLength(4));
  });

  test('a new scan during a content read wins over the stale proof', () async {
    final original = song('a', 3);
    final copy = song('copy', 3);
    await tracks.upsertScannedTracks([original, copy]);
    probe.onRead = (source) async {
      if (source == copy.source) {
        await tracks.upsertScannedTracks(
            [song('copy', 3, seenAt: clock.add(const Duration(seconds: 2)))]);
      }
    };
    await copies.check();
    expect(
        (await tracks.findByPath(original.filePath))?.contentHash, isNotNull);
    expect((await tracks.findByPath(copy.filePath))?.contentHash, isNull);
    expect(await visible(), hasLength(2));
  });

  test('automatic checks verify new peers and keep existing proofs', () async {
    final original = song('a', 3);
    final copy = song('copy', 3);
    final different = song('other', 3);
    await tracks.upsertScannedTracks([original]);
    await copies.checkMissing();
    expect(probe.checked, isEmpty);

    await tracks.upsertScannedTracks([copy]);
    await copies.checkMissing();
    expect(probe.checked, unorderedEquals([original.source, copy.source]));
    expect(await visible(), hasLength(1));

    probe.checked.clear();
    await tracks.upsertScannedTracks([different]);
    await copies.checkMissing();
    expect(probe.checked, [different.source]);
    expect(await visible(), hasLength(2));
    expect(await visible(includeExact: true), hasLength(3));
  });

  test('closing drains an active read and cancellation leaves it unverified',
      () async {
    final original = song('a', 3);
    final copy = song('copy', 3);
    await tracks.upsertScannedTracks([original, copy]);
    final entered = Completer<void>();
    final gate = Completer<void>();
    probe.onRead = (_) {
      entered.complete();
      return gate.future;
    };
    final checking = copies.check();
    await entered.future;
    final closing = copies.close();
    expect(probe.control?.isCancellationRequested, isTrue);
    expect(probe.closed, isFalse);
    gate.complete();
    await checking;
    await closing;
    expect(probe.closed, isTrue);
    expect(
        (await tracks.listTracks()).every((track) => track.contentHash == null),
        isTrue);
  });
}

final class _Probe implements SourceFingerprintProbe {
  final checked = <AudioSourceReference>[];
  Future<void> Function(AudioSourceReference source)? onRead;
  LibraryScanControl? control;
  bool closed = false;

  @override
  Future<SourceFingerprintResult> fingerprint(AudioSourceReference source,
      {required int expectedSize, required LibraryScanControl control}) async {
    this.control = control;
    checked.add(source);
    await onRead?.call(source);
    final digest = source.storageValue.endsWith('/other') ? 'b' * 64 : 'a' * 64;
    return SourceFingerprintResult.fingerprinted(expectedSize, digest);
  }

  @override
  Future<void> close() async => closed = true;
}
