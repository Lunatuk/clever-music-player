import 'binary_download.dart';
import 'binary_http_download_transport.dart';

/// Provider artwork capability, never an arbitrary URL or an authenticated API
/// request. A fixed rendition avoids fetching unbounded original-size artwork.
final class YandexCoverAddress {
  const YandexCoverAddress._(this.address);
  static const _hosts = {
    'avatars.yandex.net',
    'music-avatars.music.yandex.net',
  };
  static final _templatePath =
      RegExp(r'^/get-music-content/([A-Za-z0-9_-]+)/([A-Za-z0-9_.-]+)/%%$');

  final BinaryDownloadAddress address;

  static YandexCoverAddress? fromTemplate(Object? value, {Uri? testOrigin}) {
    if (value == null) return null;
    try {
      if (value is! String || value.length > 2048) {
        throw const FormatException();
      }
      final template =
          value.startsWith('https://') ? value.substring(8) : value;
      final slash = template.indexOf('/');
      if (slash <= 0) throw const FormatException();
      final host = template.substring(0, slash);
      if (!_hosts.contains(host)) throw const FormatException();
      // Exact CDN, collection path, two opaque identifiers and one size token.
      // No query, credentials, port, escapes, traversal or provider-supplied size.
      final match = _templatePath.firstMatch(template.substring(slash));
      if (match == null || {'.', '..'}.contains(match.group(2))) {
        throw const FormatException();
      }
      final path =
          '/get-music-content/${match.group(1)}/${match.group(2)}/600x600';
      final address = testOrigin == null
          ? BinaryDownloadAddress.https('https://$host$path',
              trustedHosts: _hosts)
          : BinaryDownloadAddress.loopbackForTesting(
              testOrigin.replace(path: path).toString());
      return YandexCoverAddress._(address);
    } on Object {
      throw const BinaryDownloadException(BinaryDownloadFailure.invalidAddress);
    }
  }

  @override
  String toString() => 'YandexCoverAddress(<redacted>)';
}
