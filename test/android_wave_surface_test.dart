import 'dart:ui' as ui;

import 'package:clever_music_player/src/android/android_wave_audio.dart';
import 'package:clever_music_player/src/android/android_wave_surface.dart';
import 'package:clever_music_player/src/appearance/appearance_settings.dart';
import 'package:clever_music_player/src/appearance/appearance_theme.dart';
import 'package:clever_music_player/src/domain/models/models.dart';
import 'package:clever_music_player/src/player/player_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('wave reacts to local audio at the current playhead',
      (tester) async {
    const channel =
        MethodChannel('dev.lunatuk.clever_music_player/wave_levels');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return Uint8List.fromList([0, 0, 12, ...List.filled(12, 130)]);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final track = Track.fromSource(
        source: ContentUriAudioSource('content://test/wave'),
        title: 'Wave QA',
        addedAt: DateTime(2026),
        updatedAt: DateTime(2026));
    final player = _TestPlayhead();
    final audio = AndroidWaveAudio();
    addTearDown(audio.dispose);
    audio.sync(track, player, enabled: false);
    await tester.pump();
    expect(calls, isEmpty);
    audio.sync(track, player, enabled: true);
    await tester.pump();
    expect(calls.single.method, 'read');
    expect(calls.single.arguments['source'], track.filePath);
    double levelAt(int frameMs) => audio.level(Duration(milliseconds: frameMs));
    expect(levelAt(0), closeTo(.13, .001));
    for (var frame = 10; frame < 1200; frame += 10) {
      levelAt(frame);
    }
    final quiet = levelAt(1200);
    expect(quiet, lessThan(.01));
    player.position = const Duration(milliseconds: 150);
    final firstLoudFrame = levelAt(1210);
    expect((firstLoudFrame - quiet).abs(), lessThan(.08));
    for (var frame = 1220; frame < 1600; frame += 10) {
      levelAt(frame);
    }
    final loud = levelAt(1600);
    expect(loud, greaterThan(.6));
    player.position = Duration.zero;
    expect(levelAt(1610), closeTo(loud, .03));
    audio.sync(track, player, enabled: false);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, hasLength(1));
  });

  testWidgets('wave follows sound between sparse position updates',
      (tester) async {
    const channel =
        MethodChannel('dev.lunatuk.clever_music_player/wave_levels');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,
        (_) async => Uint8List.fromList([0, 0, 0, 0, ...List.filled(16, 160)]));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final track = Track.fromSource(
        source: ContentUriAudioSource('content://test/steady-wave'),
        title: 'Wave QA',
        addedAt: DateTime(2026),
        updatedAt: DateTime(2026));
    final player = _TestPlayhead();
    final audio = AndroidWaveAudio()..sync(track, player, enabled: true);
    addTearDown(audio.dispose);
    await tester.pump();

    var frame = 0;
    double tick() => audio.level(Duration(milliseconds: frame += 16));
    for (var i = 0; i < 65; i++) {
      tick();
    }
    expect(tick(), lessThan(.02));
    player.position = const Duration(milliseconds: 100);
    // The next reported position is still at 100 ms, but the louder samples
    // begin at 200 ms and are reached by the visual clock in between reports.
    final rising = List.generate(13, (_) => tick());
    expect(rising.last, greaterThan(.3));
    for (var i = 1; i < rising.length; i++) {
      expect((rising[i] - rising[i - 1]).abs(), lessThan(.09));
    }
    player.position = Duration.zero;
    final before = tick();
    for (var i = 0; i < 25; i++) {
      tick();
    }
    expect(tick(), lessThan(before * .5));
    audio.dispose();
  });

  testWidgets(
      'water moves while playing, settles on pause and uses the current accent',
      (tester) async {
    Future<void> surface(bool playing,
            {int accent = 0x62abdc,
            bool reduced = false,
            bool visible = true}) =>
        tester.pumpWidget(MaterialApp(
          theme: createAppearanceTheme(
              AppearanceSettings(accentRgb: accent), Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: child!,
          ),
          home: Center(
              child: SizedBox(
                  width: 100,
                  height: 100,
                  child: TickerMode(
                      enabled: visible,
                      child: AndroidWaveSurface(playing: playing)))),
        ));
    Future<Uint8List> raster() async {
      final customPaint = tester.widget<CustomPaint>(
          find.byKey(const ValueKey('android-wave-water')));
      final recorder = ui.PictureRecorder();
      customPaint.painter!.paint(Canvas(recorder), const Size(100, 100));
      final picture = recorder.endRecording();
      final pixels = await tester.runAsync(() async {
        final image = await picture.toImage(100, 100);
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!.buffer.asUint8List();
      });
      picture.dispose();
      return pixels!;
    }

    await surface(false);
    final calm = await raster();
    await surface(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    final moving = await raster();
    expect(listEquals(calm, moving), isFalse);
    await tester.pump(const Duration(milliseconds: 450));
    expect(listEquals(moving, await raster()), isFalse);

    await surface(true, visible: false);
    await tester.pumpAndSettle();
    expect(listEquals(calm, await raster()), isTrue);
    await surface(true);
    await tester.pump(const Duration(milliseconds: 420));
    expect(listEquals(calm, await raster()), isFalse);
    await surface(false);
    await tester.pumpAndSettle();
    expect(listEquals(calm, await raster()), isTrue);
    await surface(true, reduced: true);
    await tester.pumpAndSettle();
    expect(listEquals(calm, await raster()), isTrue);
    await surface(true, accent: 0xe25e74, reduced: true);
    await tester.pumpAndSettle();
    expect(listEquals(calm, await raster()), isFalse);
  });
}

class _TestPlayhead extends Fake implements PlayerService {
  @override
  Duration position = Duration.zero;

  @override
  Duration get duration => const Duration(minutes: 3);
}
