import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../domain/models/genre_filter.dart';
import '../domain/repositories/settings_repository.dart';

enum GenreScope { library, wave }

final class GenrePreferences extends ChangeNotifier {
  GenrePreferences(this._settings);

  static const _key = 'library.genreFilters.v1';
  final SettingsRepository? _settings;
  GenreFilter _library = const GenreFilter();
  GenreFilter _wave = const GenreFilter();
  Future<void>? _writeInProgress;
  bool _closed = false;

  GenreFilter operator [](GenreScope scope) =>
      scope == GenreScope.library ? _library : _wave;

  Future<void> restore() async {
    try {
      final raw = await _settings?.readString(_key);
      if (_closed || raw == null || raw.length > 128 * 1024) return;
      final value = jsonDecode(raw);
      if (value is Map && value['version'] == 1) {
        _library = GenreFilter.decode(value['library']);
        _wave = GenreFilter.decode(value['wave']);
        notifyListeners();
      }
    } on FormatException {
      // Keep defaults for damaged settings.
    }
  }

  Future<void> update(GenreScope scope, GenreFilter value) {
    Future<void> write() async {
      if (_closed) return;
      final library = scope == GenreScope.library ? value : _library;
      final wave = scope == GenreScope.wave ? value : _wave;
      await _settings?.writeString(
          _key,
          jsonEncode({
            'version': 1,
            'library': library.encode(),
            'wave': wave.encode(),
          }));
      if (_closed) return;
      _library = library;
      _wave = wave;
      notifyListeners();
    }

    final result = _writeInProgress?.then((_) => write()) ?? write();
    final pending =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _writeInProgress = pending;
    unawaited(pending.then((_) {
      if (identical(_writeInProgress, pending)) _writeInProgress = null;
    }));
    return result;
  }

  Future<void> close() async {
    _closed = true;
    await _writeInProgress;
    dispose();
  }
}
