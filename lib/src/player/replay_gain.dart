import 'dart:math' as math;

enum ReplayGainMode {
  off('Выключено'),
  track('По треку'),
  album('По альбому');

  const ReplayGainMode(this.label);
  final String label;
}

typedef ReplayGainSettings = ({ReplayGainMode mode, double preampDb});
const defaultReplayGain = (mode: ReplayGainMode.off, preampDb: -6.0);

abstract interface class ReplayGainControls {
  ReplayGainSettings get replayGain;
  Stream<ReplayGainSettings> get replayGainStream;
  Future<void> setReplayGain(ReplayGainSettings settings);
}

final class ReplayGainTags {
  const ReplayGainTags(
      {this.trackDb, this.trackPeak, this.albumDb, this.albumPeak});

  factory ReplayGainTags.fromTags(Map<String, String> raw) {
    final tags = {
      for (final entry in raw.entries)
        entry.key.toLowerCase(): entry.value.trim()
    };
    return ReplayGainTags(
      trackDb: _gain(tags['replaygain_track_gain']),
      trackPeak: _peak(tags['replaygain_track_peak']),
      albumDb: _gain(tags['replaygain_album_gain']),
      albumPeak: _peak(tags['replaygain_album_peak']),
    );
  }

  final double? trackDb, trackPeak, albumDb, albumPeak;

  double multiplier(ReplayGainSettings settings) {
    if (settings.mode == ReplayGainMode.off) return 1;
    final useAlbum = settings.mode == ReplayGainMode.album && albumDb != null;
    final db = useAlbum ? albumDb : trackDb;
    if (db == null) return 1;
    // An unavailable album peak can use the per-track peak. Untagged peaks
    // conservatively use full scale as an upper bound before amplification.
    final peak = (useAlbum ? albumPeak ?? trackPeak : trackPeak) ?? 1;
    final requested = math.pow(10, (db + settings.preampDb) / 20).toDouble();
    return math.min(requested, 1 / peak);
  }

  static double? _gain(String? raw) {
    if (raw == null) return null;
    final value = double.tryParse(
        raw.replaceFirst(RegExp(r'\s*dB$', caseSensitive: false), ''));
    return value != null && value.isFinite && value >= -60 && value <= 40
        ? value
        : null;
  }

  static double? _peak(String? raw) {
    final value = raw == null ? null : double.tryParse(raw);
    return value != null && value.isFinite && value > 0 && value <= 16
        ? value
        : null;
  }
}
