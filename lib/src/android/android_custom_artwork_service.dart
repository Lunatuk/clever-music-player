import 'package:flutter/services.dart';

import '../library/artwork_cache_service.dart';
import '../library/custom_artwork_service.dart';

final class AndroidCustomArtworkService implements CustomArtworkService {
  const AndroidCustomArtworkService({
    required this.cache,
    this.channel =
        const MethodChannel('dev.lunatuk.clever_music_player/audio_documents'),
  });

  final AppSupportArtworkCacheService cache;
  final MethodChannel channel;

  @override
  Future<CachedArtwork?> pickCustomArtwork() async {
    final bytes = await channel.invokeMethod<Uint8List>('pickArtwork');
    return bytes == null ? null : cache.saveCustomArtworkBytes(bytes);
  }
}
