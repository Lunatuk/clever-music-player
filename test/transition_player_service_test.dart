import 'dart:async';
import 'dart:io';

import 'package:clever_music_player/src/data/drift/app_database.dart';
import 'package:clever_music_player/src/data/repositories/drift_repositories.dart';
import 'package:clever_music_player/src/diagnostics/diagnostics_service.dart';
import 'package:clever_music_player/src/domain/models/genre_filter.dart';
import 'package:clever_music_player/src/domain/models/models.dart';
import 'package:clever_music_player/src/domain/repositories/track_repository.dart';
import 'package:clever_music_player/src/library/genre_preferences.dart';
import 'package:clever_music_player/src/player/just_audio_player_service.dart';
import 'package:clever_music_player/src/player/player_state.dart';
import 'package:clever_music_player/src/player/replay_gain.dart';
import 'package:clever_music_player/src/player/transition_player_service.dart';
import 'package:clever_music_player/src/player/windows_playback_cache.dart';
import 'package:clever_music_player/src/queue/playback_queue_service.dart';
import 'package:clever_music_player/src/queue/playback_session.dart';
import 'package:clever_music_player/src/queue/queue_state.dart';
import 'package:clever_music_player/src/recommendation/recommendation_service.dart';
import 'package:clever_music_player/src/recommendation/wave_selection.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/test_audio_engine.dart';

void main() {
  late _Fixture f;
  setUp(() async {
    f = await _Fixture.create();
  });
  tearDown(() async {
    await f.dispose();
  });

  test('saved session opens a fresh decoder paused and keeps the queue order',
      () async {
    PlaybackSession session(_Fixture fixture) => PlaybackSession(
        settings: fixture.repositories.settings,
        tracks: fixture.repositories.tracks as PlaybackSessionTrackRepository,
        player: fixture.player,
        queue: fixture.queue,
        diagnostics: const NoopDiagnosticsService());
    final old = session(f);
    await old.restoreAndListen();
    addTearDown(old.close);
    await f.library();
    await f.queue.addToQueue(f.c);
    await f.player.seek(const Duration(seconds: 21));
    f.queue.setRepeatMode(PlaybackRepeatMode.playlist);
    f.queue.setWaveMode(WaveMode.discovery);
    await old.close();
    final reopened = _Fixture(f.database, f.repositories, f.tracks);
    final restore = session(reopened);
    try {
      await restore.restoreAndListen();
      expect(reopened.player.state.status, PlayerPlaybackStatus.paused);
      expect(reopened.player.position, const Duration(seconds: 21));
      expect(reopened.player.currentTrack?.id, f.a.id);
      expect(
          reopened.queue.state.manualQueue.map((track) => track.id), [f.c.id]);
      expect(
          reopened.queue.state.playbackContext.tracks.map((track) => track.id),
          [f.a.id, f.b.id, f.c.id]);
      expect(reopened.queue.state.repeatMode, PlaybackRepeatMode.playlist);
      expect(reopened.queue.state.selectedWaveMode, WaveMode.discovery);
      expect(reopened.first.playCalls + reopened.second.playCalls, 0);
      expect(await f.starts(f.a), 1);
      await reopened.player.play();
      expect(reopened.player.isPlaying, isTrue);
      await reopened.queue.next();
      expect(reopened.player.currentTrack?.id, f.c.id);
    } finally {
      await restore.close();
      await reopened.queue.dispose();
      await reopened.player.dispose();
    }
  });

  test('session omits unavailable tracks and survives corrupt saved data',
      () async {
    await f.repositories.tracks.deleteTrack(f.b.id!);
    final settings = f.repositories.settings;
    final session = PlaybackSession(
      settings: settings,
      tracks: f.repositories.tracks as PlaybackSessionTrackRepository,
      player: f.player,
      queue: f.queue,
      diagnostics: const NoopDiagnosticsService(),
    );
    await settings.writeString(PlaybackSession.settingsKey, '{broken');
    final damaged = PlaybackSession(
      settings: settings,
      tracks: f.repositories.tracks as PlaybackSessionTrackRepository,
      player: f.player,
      queue: f.queue,
      diagnostics: const NoopDiagnosticsService(),
    );
    await damaged.restoreAndListen();
    expect(f.player.currentTrack, isNull);
    await damaged.close();
    await settings.writeString(PlaybackSession.settingsKey,
        '{"version":1,"current":${f.b.id},"queue":[${f.b.id},${f.c.id},null]}');
    addTearDown(session.close);
    await session.restoreAndListen();
    expect(f.player.currentTrack, isNull);
    expect(f.queue.state.manualQueue.map((track) => track.id), [f.c.id]);
    expect(f.first.playCalls + f.second.playCalls, 0);
  });

  test(
      'preparation opens the decoder silently without changing current/history',
      () async {
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    await flush();
    expect(f.player.currentTrack, f.a);
    expect(f.second.setFilePathPreloads, [true]);
    expect(f.second.playCalls, 0);
    expect(f.second.setVolumes.last, 0);
    expect(await f.starts(f.b), 0);
    expect(await f.starts(f.a), 1);
  });

  test(
      'prepared track starts with no new load; disabled crossfade still preloads',
      () async {
    await f.player.setCrossfadeDuration(Duration.zero);
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    final loads = f.second.setFilePathCalls;
    await f.player.playAutomatically(f.b);
    await flush();
    expect(f.second.setFilePathCalls, loads);
    expect(f.second.playCalls, 1);
    expect(f.first.playing, isFalse);
    expect(f.second.setVolumes.last, 1);
    expect(f.player.currentTrack, f.b);
    expect(await f.starts(f.b), 1);
  });

  test('natural playlist transition consumes prepared decoder exactly once',
      () async {
    await f.player.setCrossfadeDuration(Duration.zero);
    await f.library();
    await until(() => f.second.setFilePathCalls == 1);
    f.first.emitState(const AudioEngineState(
        isPlaying: true,
        processingState: AudioEngineProcessingState.completed));
    await until(() => f.player.currentTrack == f.b && f.second.playCalls == 1);
    await flush();
    expect(f.second.setFilePathCalls, 1);
    expect(f.queue.state.playbackContext.currentIndex, 1);
    expect(await f.starts(f.b), 1);
    expect(await f.completions(f.a), 1);
  });

  test(
      'crossfade overlaps decks, uses complementary gains and keeps one current track',
      () async {
    await f.startFade();
    expect(f.first.playing, isTrue);
    expect(f.second.playing, isTrue);
    expect(f.player.currentTrack, f.b);
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    expect(f.first.setVolumes.last, closeTo(2 / 3, .001));
    expect(f.second.setVolumes.last, closeTo(1 / 3, .001));
    expect(
        f.first.setVolumes.last + f.second.setVolumes.last, closeTo(1, .001));
    expect(await f.starts(f.b), 1);
    f.clock.advance(const Duration(seconds: 2));
    await tick();
    await until(() => !f.first.playing);
    expect(f.second.setVolumes.last, 1);
    expect(await f.completions(f.a), 1);
    expect(f.player.currentTrack, f.b);
  });

  test('pause freezes both decks and fade; resume continues it', () async {
    await f.startFade();
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    await f.player.pause();
    await flush();
    expect(f.first.playing, isFalse);
    expect(f.second.playing, isFalse);
    final volume = f.second.setVolumes.last;
    f.clock.advance(const Duration(seconds: 10));
    await tick();
    expect(f.second.setVolumes.last, volume);
    expect(f.player.state.status, PlayerPlaybackStatus.paused);
    await f.player.play();
    await flush();
    expect(f.first.playing, isTrue);
    expect(f.second.playing, isTrue);
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    expect(f.second.setVolumes.last, closeTo(2 / 3, .001));
    expect(await f.starts(f.b), 1);
  });

  test('ReplayGain follows each deck in a fade and restores after restart',
      () async {
    const trackGain = (mode: ReplayGainMode.track, preampDb: 0.0);
    await f.player.setReplayGain(trackGain);
    await f.startFade();
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    expect(f.first.setVolumes.last, closeTo(.5 * 2 / 3, .001));
    expect(f.second.setVolumes.last, closeTo(.25 / 3, .001));
    expect(f.player.volume, 1);
    await f.player.setReplayGain(defaultReplayGain);
    expect(f.first.setVolumes.last, closeTo(2 / 3, .001));
    expect(f.second.setVolumes.last, closeTo(1 / 3, .001));
    await f.player.setReplayGain(trackGain);

    final reopened = _Fixture(f.database, f.repositories, f.tracks);
    try {
      await reopened.player.restoreSettings();
      expect(reopened.player.replayGain, trackGain);
      await reopened.player.playTrack(f.b);
      expect(reopened.first.setVolumes.last, closeTo(.25, .001));
    } finally {
      await reopened.player.dispose();
    }
  });

  test('Wave requires selected genres without filtering the manual queue',
      () async {
    await f.repositories.tracks.upsertTrack(f.a.copyWith(genre: 'Indie Rock'));
    await f.repositories.tracks.upsertTrack(f.b.copyWith(genre: 'Jazz'));
    await f.queue.genres.update(GenreScope.wave,
        const GenreFilter(included: {'rock'}, subgenres: true));
    await f.queue.playSmartNext();
    expect(f.player.currentTrack?.id, f.a.id);
    expect(f.queue.state.recommendationCandidates.map((item) => item.track.id),
        everyElement(f.a.id));

    await f.queue.genres.update(
        GenreScope.wave,
        const GenreFilter(
            included: {'rock'}, excluded: {'indie rock'}, subgenres: true));
    await f.queue.playSmartNext();
    expect(f.player.currentTrack?.id, f.a.id);
    expect(f.queue.state.lastError, contains('жанровый фильтр'));
    await f.queue.addToQueue(f.b);
    await f.queue.next();
    expect(f.player.currentTrack?.id, f.b.id);
  });

  test('mute and volume affect both fade outputs without changing the gains',
      () async {
    await f.startFade();
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    await f.player.setVolume(.6);
    expect(f.first.setVolumes.last, closeTo(.4, .001));
    expect(f.second.setVolumes.last, closeTo(.2, .001));
    expect(f.player.volume, .6);
    await f.player.toggleMute();
    expect(f.first.setVolumes.last, 0);
    expect(f.second.setVolumes.last, 0);
    await f.player.toggleMute();
    expect(f.player.volume, .6);
    expect(
        f.first.setVolumes.last + f.second.setVolumes.last, closeTo(.6, .001));
  });

  test('seek cancels outgoing audio and never fabricates its completion',
      () async {
    await f.startFade();
    await f.player.seek(const Duration(seconds: 25));
    await flush();
    expect(f.first.playing, isFalse);
    expect(f.second.seekPositions.last, const Duration(seconds: 25));
    expect(f.second.setVolumes.last, 1);
    expect(await f.completions(f.a), 0);
    f.clock.advance(const Duration(seconds: 10));
    await tick();
    expect(f.player.currentTrack, f.b);
  });

  test('manual next uses prepared decoder without starting an overlap',
      () async {
    await f.library();
    await until(() => f.second.setFilePathCalls == 1);
    f.first.emitPosition(const Duration(seconds: 20));
    await f.queue.next();
    await flush();
    expect(f.player.currentTrack, f.b);
    expect(f.first.playing, isFalse);
    expect(f.second.setFilePathCalls, 1);
    expect(f.second.setVolumes.last, 1);
    expect(await f.completions(f.a), 0);
  });

  test('prepared promotion confirms audible gain before native Play', () async {
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    final gainEntered = Completer<void>();
    final gainReleased = Completer<void>();
    f.second.volumeHandler = (volume) async {
      if (volume > 0 && !gainEntered.isCompleted) {
        gainEntered.complete();
        await gainReleased.future;
      }
    };
    final promotion = f.player.playTrack(f.b);
    try {
      await gainEntered.future;
      await flush();
      expect(f.second.playCalls, 0,
          reason: 'The prepared decoder is still physically muted');
    } finally {
      gainReleased.complete();
      await promotion;
    }
    await until(() => f.second.playCalls == 1);
    expect(f.second.setVolumes.last, 1);
  });

  test('source opening cannot leave the foreground decoder muted', () async {
    double nativeVolume = 0;
    final volumesAtPlay = <double>[];
    f.first.volumeHandler = (volume) async => nativeVolume = volume;
    f.first.setFilePathHandler = (_, __) async {
      // A native decoder is recreated by stop/load. Its output can still have
      // the standby/default settings, independently of the logical UI volume.
      nativeVolume = 0;
      return const Duration(seconds: 60);
    };
    f.first.playHandler = (_) async => volumesAtPlay.add(nativeVolume);
    await f.player.playTrack(f.a);
    await f.player.playTrack(f.c);
    expect(volumesAtPlay, [1, 1]);
  });

  test('late fade gain cannot overwrite a newer full-volume selection',
      () async {
    await f.startFade();
    final gainEntered = Completer<void>();
    final gainReleased = Completer<void>();
    double nativeVolume = 0;
    f.second.volumeHandler = (volume) async {
      if (volume > 0 && volume < 1 && !gainEntered.isCompleted) {
        gainEntered.complete();
        await gainReleased.future;
      }
      nativeVolume = volume;
    };
    f.clock.advance(const Duration(milliseconds: 300));
    await gainEntered.future;
    final selection = f.player.playTrack(f.c);
    try {
      await flush();
    } finally {
      gainReleased.complete();
      await selection;
    }
    await flush();
    expect(f.player.currentTrack, f.c);
    expect(nativeVolume, 1);
  });

  test('pause during startup output confirmation cancels native autoplay',
      () async {
    final entered = Completer<void>();
    final released = Completer<void>();
    var sourceOpened = false;
    f.first.setFilePathHandler = (_, __) async {
      sourceOpened = true;
      return const Duration(seconds: 60);
    };
    f.first.volumeHandler = (_) async {
      if (sourceOpened && !entered.isCompleted) {
        entered.complete();
        await released.future;
      }
    };
    final playing = f.player.playTrack(f.a);
    await entered.future;
    final pausing = f.player.pause();
    try {
      await flush();
      expect(f.player.isPlaying, isFalse);
    } finally {
      released.complete();
      await Future.wait([playing, pausing]);
    }
    expect(f.first.playCalls, 0);
    expect(await f.starts(f.a), 0);
    expect(f.player.state.status, PlayerPlaybackStatus.paused);
  });

  for (final action in ['stop', 'replace', 'dispose']) {
    test('$action invalidates a pending output-confirmed startup', () async {
      final entered = Completer<void>();
      final released = Completer<void>();
      var sourceOpened = false;
      f.first.setFilePathHandler = (_, __) async {
        sourceOpened = true;
        return const Duration(seconds: 60);
      };
      f.first.volumeHandler = (_) async {
        if (sourceOpened && !entered.isCompleted) {
          entered.complete();
          await released.future;
        }
      };
      final playing = f.player.playTrack(f.a);
      await entered.future;
      final command = switch (action) {
        'stop' => f.player.stop(),
        'replace' => f.player.playTrack(f.c),
        _ => f.player.dispose(),
      };
      released.complete();
      await Future.wait([playing, command]);
      expect(await f.starts(f.a), 0);
      expect(f.first.playCalls, action == 'replace' ? 1 : 0);
      if (action == 'replace') {
        expect(f.player.currentTrack, f.c);
        expect(await f.starts(f.c), 1);
      }
    });
  }

  test('mute remains silent through fresh loads, promotion and resume',
      () async {
    await f.player.setVolume(.4);
    await f.player.toggleMute();
    final volumesAtPlay = <double>[];
    double firstVolume = 1, secondVolume = 1;
    f.first.volumeHandler = (value) async => firstVolume = value;
    f.second.volumeHandler = (value) async => secondVolume = value;
    f.first.playHandler = (_) async => volumesAtPlay.add(firstVolume);
    f.second.playHandler = (_) async => volumesAtPlay.add(secondVolume);
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    await f.player.playTrack(f.b);
    await f.player.pause();
    await f.player.play();
    expect(volumesAtPlay, [0, 0, 0]);
    expect(f.player.volume, 0);
    await f.player.toggleMute();
    expect(f.player.volume, .4);
    expect(secondVolume, .4);
  });

  test('resume reapplies user volume without loading or recording a new start',
      () async {
    await f.player.setVolume(.35);
    double nativeVolume = 0;
    final volumesAtPlay = <double>[];
    f.first.volumeHandler = (value) async => nativeVolume = value;
    f.first.playHandler = (_) async => volumesAtPlay.add(nativeVolume);
    await f.player.playTrack(f.a);
    await f.player.pause();
    nativeVolume = 0;
    await f.player.play();
    expect(volumesAtPlay, [.35, .35]);
    expect(f.first.setFilePathCalls, 1);
    expect(await f.starts(f.a), 1);
    expect(await f.count(f.a, PlaybackEventType.resumed), 1);
  });

  test('failed startup output never plays or records a listening start',
      () async {
    var sourceOpened = false;
    f.first.setFilePathHandler = (_, __) async {
      sourceOpened = true;
      return const Duration(seconds: 60);
    };
    f.first.volumeHandler = (_) async {
      if (sourceOpened) throw StateError('volume failed');
    };
    await f.player.playTrack(f.a);
    await flush();
    expect(f.first.playCalls, 0);
    expect(f.player.state.hasError, isTrue);
    expect(await f.starts(f.a), 0);
  });

  test('resume output failure stops safely and later playback still works',
      () async {
    await f.player.playTrack(f.a);
    await f.player.pause();
    final plays = f.first.playCalls;
    f.first.volumeHandler = (_) async => throw StateError('volume failed');
    await f.player.play().timeout(const Duration(seconds: 2));
    await flush();
    expect(f.player.state.hasError, isTrue);
    expect(f.first.playCalls, plays);
    expect(f.first.playing, isFalse);
    f.first.volumeHandler = null;
    await f.player.playTrack(f.c);
    await until(() => f.first.playing);
    expect(f.player.currentTrack, f.c);
    expect(await f.starts(f.c), 1);
  });

  test(
      'manual selection during a fade stops the old tail and cancels its timer',
      () async {
    await f.startFade();
    await f.player.playTrack(f.c);
    await flush();
    f.clock.advance(const Duration(seconds: 8));
    await tick();
    expect(f.player.currentTrack, f.c);
    expect(f.first.playing, isFalse);
    expect(f.second.setVolumes.last, 1);
    expect(await f.completions(f.a), 0);
  });

  test('pause immediately after selecting a track cancels pending autoplay',
      () async {
    final load = Completer<Duration?>();
    f.first.setFilePathHandler = (_, __) => load.future;
    final playing = f.player.playTrack(f.a);
    await f.player.pause();
    load.complete(const Duration(seconds: 60));
    await playing;
    await flush();
    expect(f.first.playCalls, 0);
    expect(f.player.state.status, PlayerPlaybackStatus.paused);
  });

  test('background load error leaves current audio and state intact', () async {
    await f.player.playTrack(f.a);
    f.second.setFilePathError = StateError('broken file');
    await f.player.prepareNextTrack(f.b);
    await flush();
    expect(f.first.playing, isTrue);
    expect(f.player.currentTrack, f.a);
    expect(f.player.state.hasError, isFalse);
    expect(await f.starts(f.b), 0);
  });

  test(
      'pause while prepared promotion is awaiting volume confirmation stays paused',
      () async {
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    final volume = Completer<void>();
    f.second.volumeHandler = (_) => volume.future;
    final promotion = f.player.playAutomatically(f.b);
    await f.player.pause();
    volume.complete();
    await promotion;
    await flush();
    expect(f.player.currentTrack, f.b);
    expect(f.player.state.status, PlayerPlaybackStatus.paused);
    expect(f.second.playing, isFalse);
  });

  test('dispose during preparation cancels both decks and late preparation',
      () async {
    final load = Completer<Duration?>();
    f.second.setFilePathHandler = (_, __) => load.future;
    final preparation = f.player.prepareNextTrack(f.b);
    await flush();
    final closing = f.player.dispose();
    load.complete(const Duration(seconds: 60));
    await preparation;
    await closing;
    expect(f.first.disposeCalls, 1);
    expect(f.second.disposeCalls, 1);
    expect(f.second.playCalls, 0);
    expect(await f.starts(f.b), 0);
  });

  test(
      'failed fade gain command stops affected output without an uncaught error',
      () async {
    await f.startFade();
    f.second.volumeHandler = (_) async {
      throw StateError('volume failed');
    };
    f.clock.advance(const Duration(seconds: 1));
    await tick();
    await flush();
    expect(f.player.state.hasError, isTrue);
    expect(f.first.playing, isFalse);
    expect(f.second.playing, isFalse);
  });

  test('slow preparation cannot block a different manual selection', () async {
    await f.player.playTrack(f.a);
    final load = Completer<Duration?>();
    f.second.setFilePathHandler = (_, __) => load.future;
    final preparation = f.player.prepareNextTrack(f.b);
    await flush();
    await f.player.playTrack(f.c).timeout(const Duration(seconds: 1));
    expect(f.player.currentTrack, f.c);
    load.complete(const Duration(seconds: 60));
    await preparation;
    await flush();
    expect(f.second.playCalls, 0);
    expect(await f.starts(f.b), 0);
  });

  test('changing queue invalidates prepared item before automatic transition',
      () async {
    await f.library();
    await until(() => f.second.setFilePathCalls == 1);
    await f.queue.addToQueue(f.c);
    await until(() => f.second.setFilePathCalls == 2);
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.player.currentTrack == f.c);
    expect(f.queue.state.activeSource, PlaybackSource.manualQueue);
    expect(await f.starts(f.b), 0);
    expect(await f.starts(f.c), 1);
  });

  test('moving the queue head prepares the new first track before crossing',
      () async {
    await f.library();
    await f.queue.addToQueue(f.b);
    await f.queue.addToQueue(f.c, playNext: true);
    await until(() =>
        f.second.setFilePaths.isNotEmpty &&
        f.second.setFilePaths.last == f.c.filePath);

    f.queue.moveQueuedTrack(0, 1);
    await until(() => f.second.setFilePaths.last == f.b.filePath);
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.player.currentTrack == f.b);
    expect(f.queue.state.manualQueue.single, f.c);
    expect(await f.starts(f.c), 0);
    expect(await f.starts(f.b), 1);
  });

  test('repeat-one prepares same track as a separate listening session',
      () async {
    await f.library();
    f.queue.setRepeatMode(PlaybackRepeatMode.track);
    await until(() =>
        f.second.setFilePaths.isNotEmpty &&
        f.second.setFilePaths.last.endsWith('a.mp3'));
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.second.playCalls == 1);
    expect(f.player.currentTrack, f.a);
    expect(f.queue.state.playbackContext.currentIndex, 0);
    expect(await f.starts(f.a), 2);
  });

  test('shuffle preparation does not consume or redraw the selected item',
      () async {
    await f.playlist();
    f.queue.setPlaylistShuffleEnabled(true);
    await until(() => f.second.setFilePathCalls >= 1);
    await flush();
    final path = f.second.setFilePaths.last;
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.second.playCalls == 1);
    expect(f.player.currentTrack!.filePath, path);
    expect(f.queue.state.isPlaylistShuffleEnabled, isTrue);
  });

  test('Wave preselects next candidate and promotes that same candidate',
      () async {
    await f.queue.playSmartNext();
    await until(() => f.second.setFilePathCalls == 1);
    final prepared = f.second.setFilePaths.single;
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.second.playCalls == 1);
    expect(f.player.currentTrack!.filePath, prepared);
    expect(
        f.queue.state.lastRecommendationResult!.track, f.player.currentTrack);
  });

  test('Next shares Wave work already started by preloading', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final requests = <WaveSelectionRequest>[];
    final recommendation = RecommendationService(
        tracks: f.repositories.tracks,
        trackUserState: f.repositories.trackUserState,
        playbackEvents: f.repositories.playbackEvents);
    f.waveCandidates = (request) async {
      requests.add(request);
      if (requests.length == 2) {
        started.complete();
        await release.future;
      }
      return loadWaveCandidates(recommendation, request);
    };
    await f.queue.playSmartNext();
    final original = f.player.currentTrack;
    await started.future;
    final next = f.queue.next();
    await until(() => f.queue.state.isChoosingNext);
    await flush();
    expect(requests, hasLength(2));
    release.complete();
    await next;
    expect(f.player.currentTrack, isNot(original));
    expect(
        requests.where((request) => request.current == original), hasLength(1));
  });

  test('feedback refreshes a Wave selection already in progress', () async {
    final stale = Completer<Track>();
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    var initialSelections = 0;
    final recommendation = RecommendationService(
        tracks: f.repositories.tracks,
        trackUserState: f.repositories.trackUserState,
        playbackEvents: f.repositories.playbackEvents);
    f.waveCandidates = (request) async {
      final ranked = await loadWaveCandidates(recommendation, request);
      if (request.current == null && ++initialSelections == 1) {
        stale.complete(ranked.recommendations.first.track);
        await release.future;
      }
      return ranked;
    };
    final starting = f.queue.playSmartNext();
    final rejected = await stale.future.timeout(const Duration(seconds: 3));
    await f.queue.toggleDislike(rejected);
    release.complete();
    await starting;
    expect(initialSelections, 2);
    expect(f.player.currentTrack?.id, isNot(rejected.id));
  });

  test(
      'native completion of outgoing during fade is recorded once and cannot advance queue',
      () async {
    await f.startFade();
    f.first.emitState(const AudioEngineState(
        isPlaying: true,
        processingState: AudioEngineProcessingState.completed));
    await flush();
    await flush();
    expect(f.player.currentTrack, f.b);
    expect(await f.completions(f.a), 1);
    expect(await f.starts(f.b), 1);
  });

  test('stop cancels fade, prepared successor and both audio outputs',
      () async {
    await f.startFade();
    await f.player.prepareNextTrack(f.c);
    await f.player.stop();
    f.clock.advance(const Duration(seconds: 10));
    await tick();
    expect(f.player.currentTrack, isNull);
    expect(f.first.playing, isFalse);
    expect(f.second.playing, isFalse);
    expect(await f.starts(f.c), 0);
  });

  test('unknown native duration never starts a fade from metadata alone',
      () async {
    await f.player.playTrack(f.a);
    await f.player.prepareNextTrack(f.b);
    f.first.loadedDuration = null;
    final requests = <Track>[];
    final sub = f.player.automaticTransitionStream.listen(requests.add);
    addTearDown(sub.cancel);
    f.first.emitPosition(const Duration(seconds: 59));
    await flush();
    expect(requests, isEmpty);
  });

  test('crossfade setting persists and clamps excessive durations', () async {
    await f.player.setCrossfadeDuration(const Duration(seconds: 7));
    expect(
        await f.repositories.settings
            .readString('player.crossfadeMilliseconds'),
        '7000');
    await f.player.restoreSettings();
    expect(f.player.crossfadeDuration, const Duration(seconds: 7));
    await f.player.setCrossfadeDuration(const Duration(seconds: 99));
    expect(f.player.crossfadeDuration, const Duration(seconds: 10));
  });

  test(
      'removing queued item replaces its prepared decoder with the context successor',
      () async {
    await f.library();
    await f.queue.addToQueue(f.c);
    await until(() =>
        f.second.setFilePaths.isNotEmpty &&
        f.second.setFilePaths.last == f.c.filePath);
    f.queue.clearQueue();
    await until(() => f.second.setFilePaths.last == f.b.filePath);
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.player.currentTrack == f.b);
    expect(await f.starts(f.c), 0);
  });

  test('disliking the prepared Wave candidate selects a new candidate',
      () async {
    await f.queue.playSmartNext();
    await until(() => f.second.setFilePathCalls == 1);
    final prepared = f.tracks
        .singleWhere((track) => track.filePath == f.second.setFilePaths.single);
    await f.queue.toggleDislike(prepared);
    await until(() => f.second.setFilePathCalls >= 2);
    final replacement = f.second.setFilePaths.last;
    expect(replacement, isNot(prepared.filePath));
    f.first.emitPosition(const Duration(seconds: 57));
    await until(() => f.player.currentTrack!.filePath == replacement);
    expect(await f.starts(prepared), 0);
  });

  test(
      'shuffle lookahead does not start another cycle after repeat is disabled',
      () async {
    await f.playlist();
    f.queue.setPlaylistShuffleEnabled(true);
    await f.queue.next();
    await f.queue.next();
    f.queue.setRepeatMode(PlaybackRepeatMode.playlist);
    await flush();
    await flush();
    f.queue.setRepeatMode(PlaybackRepeatMode.none);
    await flush();
    await flush();
    // At the end of the exhausted shuffle bag the established behaviour is Wave.
    await f.queue.next();
    expect(f.queue.state.activeSource, PlaybackSource.wave);
    expect(f.queue.state.isPlaylistShuffleEnabled, isFalse);
  });

  test(
      'outgoing source failure ends the fade without skipping the healthy incoming track',
      () async {
    await f.startFade();
    f.first.emitError(StateError('outgoing decoder failed'));
    await flush();
    expect(f.player.currentTrack, f.b);
    expect(f.player.isPlaying, isTrue);
    expect(f.first.playing, isFalse);
    expect(f.second.setVolumes.last, 1);
    expect(await f.completions(f.a), 0);
  });

  for (final action in ['stop', 'dispose', 'load failure', 'cancelled load']) {
    test('cache decoder lease is released after $action', () async {
      final cache = _LeasedCache();
      final engine = TestAudioEngine();
      final deck = JustAudioPlayerService(
          playbackEvents: f.repositories.playbackEvents,
          audioEngine: engine,
          playbackCache: cache,
          isWindows: true,
          fileExists: (_) => true);
      addTearDown(deck.dispose);
      final track = f.a.copyWith(filePath: r'C:\Музыка\a.mp3');
      if (action == 'cancelled load') {
        cache.pending = Completer<PlaybackCacheEntry>();
        final loading = deck.prepareTrack(track);
        await flush();
        final stopping = deck.stop();
        cache.pending!.complete(_LeasedCache.entry);
        await Future.wait([loading, stopping]);
        expect(engine.setFilePathCalls, 0);
      } else {
        if (action == 'load failure') {
          engine.setFilePathError = StateError('broken decoder');
        }
        await deck.prepareTrack(track);
        if (action == 'stop') await deck.stop();
        if (action == 'dispose') await deck.dispose();
      }
      expect(cache.releases, [_LeasedCache.entry.filePath]);
      expect(engine.playCalls, 0);
    });
  }
}

Future<void> flush() => Future<void>.delayed(const Duration(milliseconds: 5));
Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 65));
Future<void> until(bool Function() predicate) async {
  for (var i = 0; i < 200; i++) {
    if (predicate()) {
      await flush();
      return;
    }
    await flush();
  }
  fail('Timed out waiting for the transition');
}

class _Clock extends Stopwatch {
  Duration _elapsed = Duration.zero;
  bool _running = false;
  @override
  bool get isRunning => _running;
  @override
  int get elapsedMicroseconds => _elapsed.inMicroseconds;
  @override
  void start() {
    _running = true;
  }

  @override
  void stop() {
    _running = false;
  }

  @override
  void reset() {
    _elapsed = Duration.zero;
  }

  void advance(Duration duration) {
    if (_running) _elapsed += duration;
  }
}

class _Fixture {
  _Fixture(this.database, this.repositories, this.tracks) {
    player = TransitionPlayerService(
        first: JustAudioPlayerService(
            playbackEvents: repositories.playbackEvents,
            settings: repositories.settings,
            audioEngine: first,
            fileExists: (_) => true,
            replayGainReader: _gainForTrack,
            isWindows: false),
        second: JustAudioPlayerService(
            playbackEvents: repositories.playbackEvents,
            audioEngine: second,
            fileExists: (_) => true,
            replayGainReader: _gainForTrack,
            isWindows: false),
        settings: repositories.settings,
        fadeClock: clock);
  }
  final AppDatabase database;
  final DriftRepositories repositories;
  final List<Track> tracks;
  final first = TestAudioEngine()..loadedDuration = const Duration(seconds: 60);
  final second = TestAudioEngine()
    ..loadedDuration = const Duration(seconds: 60);
  final clock = _Clock();
  late final TransitionPlayerService player;
  Future<ReplayGainTags> _gainForTrack(Track track) async =>
      ReplayGainTags(trackDb: track.title == 'a' ? -6.0206 : -12.0412);
  PlaybackQueueService? _queue;
  LoadWaveCandidates? waveCandidates;
  PlaybackQueueService get queue => _queue ??= PlaybackQueueService(
      playerService: player,
      tracks: repositories.tracks,
      trackUserState: repositories.trackUserState,
      playbackEvents: repositories.playbackEvents,
      waveCandidates: waveCandidates,
      recommendationService: RecommendationService(
          tracks: repositories.tracks,
          trackUserState: repositories.trackUserState,
          playbackEvents: repositories.playbackEvents),
      randomDouble: () => 0);
  Track get a => tracks[0];
  Track get b => tracks[1];
  Track get c => tracks[2];

  static Future<_Fixture> create() async {
    final db = AppDatabase(NativeDatabase.memory());
    final repositories = DriftRepositories(db);
    final tracks = <Track>[];
    for (final name in ['a', 'b', 'c']) {
      final id = await repositories.tracks.upsertTrack(Track(
          filePath: p.join(Directory.systemTemp.path, 'cmp-music', '$name.mp3'),
          title: name,
          artist: 'artist $name',
          duration: const Duration(seconds: 60),
          addedAt: DateTime(2026),
          updatedAt: DateTime(2026)));
      tracks.add((await repositories.tracks.findById(id))!);
    }
    return _Fixture(db, repositories, tracks);
  }

  Future<void> library() =>
      queue.playLibraryTrack(track: a, visibleTracks: tracks);
  Future<void> playlist() => queue.playPlaylist(
          playlistId: 1,
          playlistName: 'Test',
          startTrackId: a.id!,
          entries: [
            for (var i = 0; i < tracks.length; i++)
              PlaylistEntry(
                  playlistId: 1,
                  trackId: tracks[i].id!,
                  position: i,
                  addedAt: DateTime(2026),
                  track: tracks[i]),
          ]);
  Future<void> startFade() async {
    await player.playTrack(a);
    await player.prepareNextTrack(b);
    first.emitPosition(const Duration(seconds: 57));
    await flush();
    await player.playAutomatically(b);
    await flush();
  }

  Future<int> starts(Track track) => count(track, PlaybackEventType.started);
  Future<int> completions(Track track) =>
      count(track, PlaybackEventType.completed);
  Future<int> count(Track track, PlaybackEventType type) async =>
      (await repositories.playbackEvents.recentEvents(limit: 100))
          .where((event) => event.trackId == track.id && event.type == type)
          .length;
  Future<void> dispose() async {
    await _queue?.dispose();
    await player.dispose();
    await database.close();
  }
}

class _LeasedCache implements ProtectedPlaybackCache {
  static const entry = PlaybackCacheEntry(
      filePath: r'C:\cache\audio.mp3',
      reusedExistingFile: true,
      cacheSizeBeforeCleanupBytes: 1,
      cacheSizeAfterCleanupBytes: 1,
      cleanupDeletedFileCount: 0,
      cleanupDeletedPaths: [],
      sourceSizeBytes: 1);
  Completer<PlaybackCacheEntry>? pending;
  final releases = <String>[];
  @override
  Future<PlaybackCacheEntry> acquire(Track track, String sourcePath) async =>
      pending == null ? entry : await pending!.future;
  @override
  void release(String cachedPath) {
    releases.add(cachedPath);
  }

  @override
  Future<PlaybackCacheEntry> resolve(Track track, String sourcePath) =>
      acquire(track, sourcePath);
}
