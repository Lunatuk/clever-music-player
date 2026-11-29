import 'dart:async';
import 'dart:convert';

import '../diagnostics/diagnostics_service.dart';
import '../domain/models/models.dart';
import '../domain/repositories/repositories.dart';
import '../player/player_service.dart';
import '../player/player_state.dart';
import 'playback_queue_service.dart';
import 'queue_state.dart';

/// Restores from library IDs so moved files and edited metadata use current data.
final class PlaybackSession {
  PlaybackSession({
    required SettingsRepository settings,
    required PlaybackSessionTrackRepository tracks,
    required PlayerService player,
    required PlaybackQueueService queue,
    required DiagnosticsService diagnostics,
    this.checkpointInterval = const Duration(seconds: 8),
  })  : _settings = settings,
        _tracks = tracks,
        _player = player,
        _queue = queue,
        _diagnostics = diagnostics;

  static const settingsKey = 'playback.session.v1';
  static const _maxIds = 100000;
  static const _maxSize = 4 * 1024 * 1024;
  final SettingsRepository _settings;
  final PlaybackSessionTrackRepository _tracks;
  final PlayerService _player;
  final PlaybackQueueService _queue;
  final DiagnosticsService _diagnostics;
  final Duration checkpointInterval;
  StreamSubscription<QueueState>? _queueUpdates;
  StreamSubscription<PlayerState>? _playerUpdates;
  Timer? _timer;
  String? _committed, _pending;
  Future<void>? _write, _closing;
  PlayerState? _lastPlayerState;
  bool _started = false;

  Future<void> restoreAndListen() async {
    if (_started) return;
    try {
      final saved = await _settings.readString(settingsKey);
      if (saved != null && saved.length <= _maxSize) {
        final data = jsonDecode(saved);
        if (data is Map<String, dynamic> && data['version'] == 1) {
          await _restore(data);
          _committed = saved;
        }
      }
    } on Object catch (error) {
      _diagnostics.record(DiagnosticEvent.databaseFailure, error: error);
    }
    _started = true;
    _lastPlayerState = _player.state;
    _queueUpdates = _queue.stateStream.listen((_) => unawaited(checkpoint()));
    _playerUpdates = _player.stateStream.listen((state) {
      final previous = _lastPlayerState;
      _lastPlayerState = state;
      if (previous?.status != state.status ||
          previous?.currentTrack?.id != state.currentTrack?.id ||
          (!state.isPlaying && previous?.position != state.position)) {
        unawaited(checkpoint());
      }
    });
    _timer = Timer.periodic(checkpointInterval, (_) {
      if (_player.isPlaying) unawaited(checkpoint());
    });
  }

  Future<void> _restore(Map<String, dynamic> data) async {
    final queued = _ids(data['queue']);
    final contextIds = _ids(data['context']);
    final currentId = _id(data['current']);
    final anchor = _id(data['anchor']);
    final playlist = _id(data['playlist']);
    final available = {
      for (final track in await _tracks.listAvailableTracksById({
        ...queued,
        ...contextIds,
        if (currentId != null) currentId,
      }))
        track.id!: track,
    };
    List<Track> resolve(List<int> ids) => [
          for (final id in ids)
            if (available[id] case final track?) track
        ];

    final contextSource = _enum(
        PlaybackSource.values, data['contextSource'], PlaybackSource.none);
    final contextTracks = resolve(contextIds);
    final anchorIndex = contextTracks.indexWhere((track) => track.id == anchor);
    final context = anchorIndex >= 0 &&
            (contextSource == PlaybackSource.library ||
                (contextSource == PlaybackSource.playlist && playlist != null))
        ? PlaybackContext(
            source: contextSource,
            currentIndex: anchorIndex,
            tracks: contextTracks,
            playlistId:
                contextSource == PlaybackSource.playlist ? playlist : null,
            playlistName: data['playlistName'] is String
                ? data['playlistName'] as String
                : null,
          )
        : PlaybackContext.none();
    final current = available[currentId];
    var source =
        _enum(PlaybackSource.values, data['source'], PlaybackSource.none);
    if (current == null) {
      source = PlaybackSource.none;
    } else if (source == PlaybackSource.none ||
        (source == PlaybackSource.library && !context.isLibrary) ||
        (source == PlaybackSource.playlist && !context.isPlaylist)) {
      source = PlaybackSource.singleTrack;
    }
    final storedPosition = data['positionMs'];
    final position = storedPosition is int && storedPosition > 0
        ? Duration(milliseconds: storedPosition.clamp(0, 1 << 42))
        : Duration.zero;
    await _queue.restoreSession(
      QueueState(
        currentTrack: current,
        manualQueue: resolve(queued),
        playbackContext: context,
        activeSource: source,
        repeatMode: context.isTrackList
            ? _enum(PlaybackRepeatMode.values, data['repeat'],
                PlaybackRepeatMode.none)
            : PlaybackRepeatMode.none,
        isPlaylistShuffleEnabled: context.isPlaylist && data['shuffle'] == true,
        selectedWaveMode: WaveMode.fromStorageKey(
            data['waveMode'] is String ? data['waveMode'] as String : null),
        isWaveEnabled: data['wave'] == true,
      ),
      position,
    );
  }

  Future<void> checkpoint() {
    if (!_started || _closing != null) return Future.value();
    final player = _player.state;
    final state = _queue.state;
    if (player.status == PlayerPlaybackStatus.loading ||
        state.currentTrack?.id != player.currentTrack?.id) {
      return Future.value();
    }
    final context = state.playbackContext;
    final snapshot = jsonEncode({
      'version': 1,
      'current': player.currentTrack?.id,
      'positionMs': player.status == PlayerPlaybackStatus.completed
          ? 0
          : player.position.inMilliseconds,
      'source': state.activeSource.name,
      'queue': state.manualQueue
          .map((track) => track.id)
          .whereType<int>()
          .take(_maxIds)
          .toList(),
      'context': context.tracks
          .map((track) => track.id)
          .whereType<int>()
          .take(_maxIds)
          .toList(),
      'contextSource': context.source.name,
      'anchor': context.currentTrack?.id,
      'playlist': context.playlistId,
      'playlistName': context.playlistName,
      'repeat': state.repeatMode.name,
      'shuffle': state.isPlaylistShuffleEnabled,
      'waveMode': state.selectedWaveMode.storageKey,
      'wave': state.isWaveEnabled,
    });
    if (snapshot.length > _maxSize || snapshot == _pending) {
      return _write ?? Future.value();
    }
    if (_write == null && snapshot == _committed) return Future.value();
    _pending = snapshot;
    return _write ??= _drain();
  }

  Future<void> _drain() async {
    while (_pending != null) {
      final next = _pending!;
      _pending = null;
      if (next == _committed) continue;
      try {
        await _settings.writeString(settingsKey, next);
        _committed = next;
      } on Object catch (error) {
        _diagnostics.record(DiagnosticEvent.databaseFailure, error: error);
      }
    }
    _write = null;
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _timer?.cancel();
    final saving = checkpoint();
    await _queueUpdates?.cancel();
    await _playerUpdates?.cancel();
    await saving;
    await _write;
  }

  static int? _id(Object? value) => value is int && value > 0 ? value : null;
  static List<int> _ids(Object? value) => value is List
      ? value.take(_maxIds).map(_id).whereType<int>().toList()
      : const [];

  static T _enum<T extends Enum>(List<T> values, Object? name, T fallback) =>
      values.where((value) => value.name == name).firstOrNull ?? fallback;
}
