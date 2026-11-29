import 'dart:convert';
import 'dart:io';

import 'package:clever_music_player/src/android/android_custom_artwork_service.dart';
import 'package:clever_music_player/src/library/artwork_cache_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.android/artwork');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('Android cover is cached by content and cancel leaves the cache alone',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('cmp_artwork_test_');
    addTearDown(() => directory.delete(recursive: true));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = AndroidCustomArtworkService(
        channel: channel,
        cache:
            AppSupportArtworkCacheService(customArtworkDirectory: directory));
    final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=');
    Uint8List? reply = bytes;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickArtwork');
      expect(call.arguments, isNull);
      return reply;
    });

    final first = (await service.pickCustomArtwork())!;
    final second = (await service.pickCustomArtwork())!;
    expect(second.path, first.path);
    expect(first.mimeType, 'image/png');
    expect(await File(first.path).readAsBytes(), bytes);
    reply = null;
    expect(await service.pickCustomArtwork(), isNull);
    reply = Uint8List.fromList([1, 2, 3]);
    await expectLater(service.pickCustomArtwork(), throwsFormatException);
    expect(
        await directory.list().map((file) => file.path).toList(), [first.path]);
  });
}
