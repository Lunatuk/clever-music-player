import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../domain/repositories/settings_repository.dart';
import 'yandex_library_update_controller.dart';

const yandexScheduleIntervals = [6, 12, 24, 48];

typedef YandexScheduleOptions = ({
  bool enabled,
  int hours,
  bool unmetered,
  bool charging,
});

const defaultYandexSchedule = (
  enabled: false,
  hours: 24,
  unmetered: true,
  charging: false,
);

/// Desktop runs missed work once on startup. Android delegates waking up to
/// the system and enters the same coordinator when its constraints are met.
final class YandexUpdateSchedule extends ChangeNotifier {
  YandexUpdateSchedule({
    required SettingsRepository settings,
    required YandexLibraryUpdateController Function() updates,
    this.installAndroidJob,
    DateTime Function()? clock,
  })  : _settings = settings,
        _updates = updates,
        _clock = clock ?? DateTime.now;

  static const settingsKey = 'yandex.updateSchedule.v1';
  final SettingsRepository _settings;
  final YandexLibraryUpdateController Function() _updates;
  final Future<void> Function(YandexScheduleOptions)? installAndroidJob;
  final DateTime Function() _clock;
  YandexScheduleOptions _options = defaultYandexSchedule;
  YandexScheduleOptions get options => _options;
  DateTime? _next;
  Future<void>? _loading, _saving, _closing;
  Future<bool>? _running;
  YandexLibraryUpdateController? _activeUpdates;
  Timer? _timer;
  bool _cancelRequested = false;
  bool initialized = false;
  bool failed = false;
  bool get busy => _saving != null;
  bool get android => installAndroidJob != null;

  Future<void> initialize({bool install = true}) => _loading ??= _load(install);

  Future<void> _load(bool install) async {
    try {
      final saved = await _settings.readString(settingsKey);
      if (saved != null && saved.length < 2048) {
        final data = jsonDecode(saved);
        if (data is Map<String, dynamic> && data['version'] == 1) {
          final hours = data['hours'];
          _options = (
            enabled: data['enabled'] == true,
            hours: yandexScheduleIntervals.contains(hours) ? hours as int : 24,
            unmetered: data['unmetered'] != false,
            charging: data['charging'] == true,
          );
          final next = data['next'];
          _next = next is int && next.abs() <= 8640000000000000
              ? DateTime.fromMillisecondsSinceEpoch(next, isUtc: true)
              : null;
        }
      }
      if (install && _closing == null) await installAndroidJob?.call(_options);
    } on Object {
      failed = true;
    } finally {
      initialized = true;
      if (_closing == null) {
        notifyListeners();
        if (install) _arm();
      }
    }
  }

  Future<void> configure(YandexScheduleOptions value) async {
    await initialize();
    if (_closing != null ||
        busy ||
        _running != null ||
        !yandexScheduleIntervals.contains(value.hours)) {
      return;
    }
    if (value == _options && !failed) return;
    final saving = Completer<void>();
    _saving = saving.future;
    _timer?.cancel();
    notifyListeners();
    try {
      // Persist only a successfully installed schedule. On a failed DB write,
      // roll back Android's job to the last durable options.
      await installAndroidJob?.call(value);
      final next =
          value.enabled ? _clock().add(Duration(hours: value.hours)) : null;
      try {
        await _store(value, next);
      } on Object {
        await installAndroidJob?.call(_options);
        rethrow;
      }
      _options = value;
      _next = next;
      failed = false;
      if (!value.enabled) cancel();
    } on Object {
      failed = true;
    } finally {
      _saving = null;
      saving.complete();
      if (_closing == null) {
        notifyListeners();
        _arm();
      }
    }
  }

  Future<void> _store(YandexScheduleOptions options, DateTime? next) =>
      _settings.writeString(
          settingsKey,
          jsonEncode({
            'version': 1,
            'enabled': options.enabled,
            'hours': options.hours,
            'unmetered': options.unmetered,
            'charging': options.charging,
            'next': next?.millisecondsSinceEpoch,
          }));

  void _arm({Duration? retry}) {
    _timer?.cancel();
    if (android || !_options.enabled || _closing != null || busy) return;
    final now = _clock();
    final delay = retry ?? (_next ?? now).difference(now);
    _timer = Timer(delay, () => unawaited(checkDesktop()));
  }

  Future<void> checkDesktop() async {
    if (android ||
        !initialized ||
        busy ||
        !_options.enabled ||
        _closing != null ||
        _running != null) {
      return;
    }
    final now = _clock();
    if (_next?.isAfter(now) == true) {
      _arm();
      return;
    }
    _timer?.cancel();
    _cancelRequested = false;
    await _run(desktop: true);
    if (_next?.isAfter(_clock()) == true) {
      _arm();
    } else {
      _arm(retry: const Duration(minutes: 2));
    }
  }

  Future<bool> runAndroidJob() async {
    if (_running != null) return false;
    _cancelRequested = false;
    await initialize(install: false);
    if (_cancelRequested ||
        _closing != null ||
        !_options.enabled ||
        busy ||
        _running != null) {
      return false;
    }
    return _run(desktop: false);
  }

  Future<bool> _run({required bool desktop}) {
    final result = Completer<bool>();
    _running = result.future;
    unawaited(() async {
      var accepted = false;
      try {
        final update = _activeUpdates = _updates();
        await update.connection.initialize();
        await update.initialize();
        if (_cancelRequested || _closing != null || !update.canStartScheduled) {
          return;
        }
        if (desktop) {
          final options = _options;
          final next = _clock().add(Duration(hours: options.hours));
          // Reserve a single catch-up before network IO. If saving fails, the
          // scheduled action stays pending and will retry later.
          if (busy || !options.enabled) return;
          await _store(options, next);
          _next = next;
        }
        if (!_cancelRequested && _closing == null && _options.enabled) {
          accepted = await update.start(scheduled: true);
        }
      } on Object {
        failed = true;
        if (_closing == null) notifyListeners();
      } finally {
        _activeUpdates = null;
        _running = null;
        result.complete(accepted);
      }
    }());
    return result.future;
  }

  void cancel() {
    _cancelRequested = true;
    _activeUpdates?.cancelScheduled();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _timer?.cancel();
    cancel();
    await _loading;
    await _saving;
    await _running;
    dispose();
  }
}
