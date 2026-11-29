import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart' as metadata;
import 'package:flutter/services.dart';

import '../domain/models/audio_source_reference.dart';
import '../domain/models/track.dart';
import 'replay_gain.dart';

/// Read gain tags for the active or prepared decoder. The library scan and
/// downloaded-file validation are independent of this optional playback step.
final class LocalReplayGainReader {
  static const _documents =
      MethodChannel('dev.lunatuk.clever_music_player/audio_documents');
  final _recent = <(String, int?, DateTime?), Future<ReplayGainTags>>{};

  Future<ReplayGainTags> call(Track track) {
    final key = (track.filePath, track.fileSizeBytes, track.modifiedAt);
    final previous = _recent.remove(key);
    final current = previous ?? _read(track.source);
    _recent[key] = current;
    if (_recent.length > 32) _recent.remove(_recent.keys.first);
    return current;
  }

  Future<ReplayGainTags> _read(AudioSourceReference source) async {
    try {
      switch (source) {
        case FileAudioSource(:final path):
          return await Isolate.run(() => readFileReplayGain(File(path)));
        case ContentUriAudioSource(:final uri):
          final result = await _documents.invokeMapMethod<String, String>(
              'readReplayGain', {'uri': uri.toString()});
          return ReplayGainTags.fromTags(result ?? const {});
      }
    } on Object {
      return const ReplayGainTags();
    }
  }
}

ReplayGainTags readFileReplayGain(File file) {
  final tags = metadata.readAllMetadata(file, getImage: false);
  return switch (tags) {
    metadata.Mp3Metadata(:final customMetadata) =>
      ReplayGainTags.fromTags(customMetadata),
    metadata.Mp4Metadata(:final replayGain) =>
      ReplayGainTags.fromTags(replayGain),
    metadata.VorbisMetadata() => ReplayGainTags.fromTags({
        if (tags.replayGainTrackGain.firstOrNull case final value?)
          'replaygain_track_gain': value,
        if (tags.replayGainTrackPeak.firstOrNull case final value?)
          'replaygain_track_peak': value,
        if (tags.replayGainAlbumGain.firstOrNull case final value?)
          'replaygain_album_gain': value,
        if (tags.replayGainAlbumPeak.firstOrNull case final value?)
          'replaygain_album_peak': value,
      }),
    _ => const ReplayGainTags(),
  };
}
