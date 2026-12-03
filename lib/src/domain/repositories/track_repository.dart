import '../models/track.dart';
import '../models/track_metadata_update.dart';
import '../models/external_track_ref.dart';

abstract interface class TrackRepository {
  Future<int> upsertTrack(Track track);

  Future<void> updateTrackMetadata(TrackMetadataUpdate metadata);

  Future<void> updateCustomArtwork({
    required int trackId,
    required String path,
    required String hash,
    required String? mimeType,
    required DateTime updatedAt,
  });

  Future<void> clearCustomArtwork({
    required int trackId,
    required DateTime updatedAt,
  });

  Future<Track?> findById(int id);

  /// Returns a match only when the metadata signature is unambiguous.
  ///
  /// A signature is not a unique file identity and must not authorize upserts.
  Future<Track?> findByStableId(String stableId);

  Future<Track?> findByPath(String filePath);

  Future<List<Track>> listTracks({
    int limit = 100,
    int offset = 0,
    bool includeDisabledFolders = false,
  });

  Future<List<Track>> listTracksByLibraryFolder(
    int libraryFolderId, {
    bool includeMissing = true,
  });

  Stream<List<Track>> watchAllTracks({
    bool includeMissing = false,
    bool includeDisabledFolders = false,
  });

  Stream<List<Track>> watchTracks({
    int limit = 100,
    bool includeDisabledFolders = false,
  });

  Future<void> deleteTracksByLibraryFolder(int libraryFolderId);

  Future<void> deleteTrack(int id);
}

abstract interface class TrackDetailsRepository {
  Stream<Track?> watchTrackById(int trackId);
}

abstract interface class PlaybackSessionTrackRepository {
  Future<List<Track>> listAvailableTracksById(Set<int> ids);
}

abstract interface class TrackLibrarySnapshotRepository {
  Future<List<Track>> listAvailableTracks();
}

abstract interface class TrackScanRepository {
  Future<void> markTracksSeen({
    required Iterable<int> trackIds,
    required DateTime seenAt,
  });

  Future<void> markTracksMissing({
    required Iterable<int> trackIds,
    required DateTime updatedAt,
  });
}

/// Updates only scan-owned content identity, preserving concurrent tag edits.
abstract interface class TrackContentHashRepository {
  Future<void> updateContentHashes(Map<int, String?> hashesByTrackId);
}

abstract interface class ObservedTrackHashRepository {
  /// Ignore a proof when its source row was replaced during file I/O.
  Future<void> updateObservedHashes(
      List<({Track observed, String? hash})> proofs);
}

/// A short, atomic import of already prepared tracks, identified by file path.
/// No file IO belongs inside this transaction. Existing IDs, source ownership,
/// user metadata (including cleared fields) and custom covers must survive.
/// On failure nothing in the batch is committed; IDs follow input order.
abstract interface class TrackImportRepository {
  static const maxBatchSize = 64;

  /// Supplied paths replace file-derived Yandex links in the same transaction.
  /// A null identity clears that file's former embedded link. Other origins
  /// retain their provenance. Omitted paths leave their links alone.
  /// Unchanged documents have a validated metadata-cache revision. Their
  /// existing full-file proof can survive the metadata upsert.
  Future<List<int>> upsertScannedTracks(List<Track> tracks,
      {Map<String, ExternalTrackIdentity?> embeddedYandexIdentities = const {},
      Set<String> unchangedDocuments = const {}});
}

abstract interface class TrackExternalIdentityCountRepository {
  Future<int> countTracksWithExternalIdentity(
      {required int libraryFolderId, required String provider});
}

abstract interface class TrackLibraryCountRepository {
  /// All indexed file records, including missing/disabled sources.
  Stream<int> watchIndexedTrackCount();
}
