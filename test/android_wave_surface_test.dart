import 'dart:ui' as ui;

import 'package:clever_music_player/src/android/android_wave_surface.dart';
import 'package:clever_music_player/src/appearance/appearance_settings.dart';
import 'package:clever_music_player/src/appearance/appearance_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'water moves while playing, settles on pause and uses the current accent',
      (tester) async {
    Future<void> surface(bool playing,
            {int accent = 0x62abdc, bool reduced = false}) =>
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
                  child: AndroidWaveSurface(playing: playing))),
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
