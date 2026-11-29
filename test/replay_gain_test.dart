import 'dart:convert';
import 'dart:io';

import 'package:clever_music_player/src/library/metadata_reader_service.dart';
import 'package:clever_music_player/src/player/local_replay_gain_reader.dart';
import 'package:clever_music_player/src/player/replay_gain.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads gain and peaks and keeps album-relative volume', () {
    final tags = ReplayGainTags.fromTags({
      'REPLAYGAIN_TRACK_GAIN': ' -6.0206 dB ',
      'replaygain_track_peak': '0.8',
      'replaygain_album_gain': '6 dB',
      'replaygain_album_peak': '1.25',
    });
    expect(tags.multiplier((mode: ReplayGainMode.track, preampDb: 0)),
        closeTo(.5, .00001));
    expect(tags.multiplier((mode: ReplayGainMode.album, preampDb: 0)), .8);
    expect(tags.multiplier(defaultReplayGain), 1);
  });

  test('falls back to track gain and preserves audio without valid tags', () {
    final tags = ReplayGainTags.fromTags({
      'replaygain_track_gain': '0',
      'replaygain_album_gain': 'Infinity',
      'replaygain_album_peak': '-1',
    });
    expect(tags.multiplier((mode: ReplayGainMode.album, preampDb: -6)),
        closeTo(.501187, .00001));
    expect(tags.multiplier((mode: ReplayGainMode.track, preampDb: 12)), 1);
    expect(
        const ReplayGainTags()
            .multiplier((mode: ReplayGainMode.album, preampDb: -12)),
        1);
  });

  test('MP3 reads separated genres and terminated user text', () async {
    final directory = await Directory.systemTemp.createTemp('cmp_mp3_gain_');
    addTearDown(() => directory.delete(recursive: true));
    List<int> frame(String name, List<int> data) => [
          ...ascii.encode(name),
          0,
          0,
          0,
          data.length,
          0,
          0,
          ...data,
        ];
    final body = [
      ...frame('TCON', [3, ...utf8.encode('Indie Rock\u0000R&B\u0000')]),
      ...frame('TXXX',
          [3, ...utf8.encode('REPLAYGAIN_TRACK_GAIN\u0000-6 dB\u0000')]),
    ];
    final file = File.fromUri(directory.uri.resolve('test.mp3'));
    await file.writeAsBytes([
      ...ascii.encode('ID3'),
      4,
      0,
      0,
      0,
      0,
      0,
      body.length,
      ...body,
      ...List.filled(24, 0),
    ]);
    expect(readFileReplayGain(file).trackDb, -6);
    expect(await const AudioMetadataReaderService().readEmbeddedGenres(file),
        'Indie Rock; R&B');
  });
}
