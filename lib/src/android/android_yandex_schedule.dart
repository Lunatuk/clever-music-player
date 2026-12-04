import 'dart:async';

import 'package:flutter/services.dart';

import '../app/yandex_update_factory.dart';
import '../data/drift/app_database.dart';
import '../data/repositories/drift_repositories.dart';
import '../diagnostics/diagnostics_service.dart';
import '../library_sync/source_fingerprint_probe.dart';
import '../library_sync/yandex_connection_controller.dart';
import '../library_sync/yandex_credential_store.dart';
import '../library_sync/yandex_library_update_controller.dart';
import '../library_sync/yandex_update_schedule.dart';
import 'android_source_fingerprint_probe.dart';

const _channel =
    MethodChannel('dev.lunatuk.clever_music_player/yandex_schedule');

Future<void> attachAndroidScheduleApp() async {
  try {
    await _channel.invokeMethod<void>('attachApp');
  } on MissingPluginException {
    // A cold media-button engine can be created before the Activity attaches.
  }
}

Future<void> installAndroidYandexJob(YandexScheduleOptions value) =>
    _channel.invokeMethod<void>('configure', {
      'enabled': value.enabled,
      'hours': value.hours,
      'unmetered': value.unmetered,
      'charging': value.charging,
    });

Future<bool> offerAndroidManualYandexJob(int request) async =>
    await _channel.invokeMethod<bool>('startManual', {'request': request}) ??
    false;

Future<void> stopAndroidManualYandexJob() async {
  try {
    await _channel.invokeMethod<void>('stopManual');
  } on PlatformException {
    // A running operation also receives the controller's local cancellation.
  } on MissingPluginException {
    // A detached engine no longer owns the scheduler channel.
  }
}

Future<bool> _runManual(YandexLibraryUpdateController update, int request,
    bool Function() cancelled) async {
  var completed = 0;
  void changed() {
    final next = update.progress?.completed ?? 0;
    if (next <= completed) return;
    completed = next;
    unawaited(_channel.invokeMethod<void>(
        'manualProgress', {'completed': completed}).catchError((Object _) {}));
  }

  final diagnostics = update.diagnostics;
  diagnostics.record(DiagnosticEvent.androidDownloadJob,
      fields: {DiagnosticField.backgroundAction: 2});
  update.addListener(changed);
  try {
    final retry = await update.runBackground(request, cancelled: cancelled);
    diagnostics.record(DiagnosticEvent.androidDownloadJob, fields: {
      DiagnosticField.backgroundAction: retry
          ? 4
          : cancelled()
              ? 5
              : 3,
      DiagnosticField.addedTracks: completed,
    });
    return retry;
  } finally {
    update.removeListener(changed);
  }
}

void _cancelManual(YandexLibraryUpdateController update, Object? details) {
  update.cancelBackground();
  if (details is! Map) return;
  update.diagnostics.record(DiagnosticEvent.androidDownloadJob, fields: {
    DiagnosticField.backgroundAction: 6,
    if (details['cause'] case final int value)
      DiagnosticField.backgroundStopCause: value,
    if (details['reason'] case final int value)
      DiagnosticField.backgroundStopReason: value,
    if (details['elapsedMs'] case final int value)
      DiagnosticField.elapsedMs: value,
  });
}

Future<void> serveAndroidYandexJobs(YandexUpdateSchedule schedule,
    YandexLibraryUpdateController Function() updates) async {
  bool cancelled = false;
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'probe':
        return true;
      case 'run':
        return schedule.runAndroidJob();
      case 'runManual':
        cancelled = false;
        if (call.arguments case final int request) {
          return _runManual(updates(), request, () => cancelled);
        }
        return false;
      case 'manualPending':
        updates().setManualPending(call.arguments == true);
      case 'cancelManual':
        cancelled = true;
        _cancelManual(updates(), call.arguments);
      case 'cancel':
        schedule.cancel();
    }
  });
  try {
    if (await _channel.invokeMethod<bool>('ready') == true) {
      updates().setManualPending(true);
    }
  } on MissingPluginException {
    // The Activity will retry registration when it attaches its engine.
  }
}

/// Headless mode shares the production database and pipeline, without
/// initializing a player, audio focus, media session or widget tree.
Future<void> serveColdAndroidYandexJobs() async {
  YandexUpdateSchedule? schedule;
  YandexLibraryUpdateController? activeUpdate;
  bool cancelled = false;
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'run' || 'runManual':
        final diagnostics = LocalDiagnosticsService();
        final database = AppDatabase.open(diagnostics: diagnostics);
        final repositories =
            DriftRepositories(database, shareDocumentFeedback: true);
        final connection = YandexConnectionController(
          repository: repositories.remoteLibrary,
          sessions: repositories.yandexSessions,
          credentials: const SecureYandexCredentialStore(),
          diagnostics: diagnostics,
        );
        final update = activeUpdate = createYandexUpdate(
          repositories: repositories,
          connection: connection,
          diagnostics: diagnostics,
          sourceFingerprintProbeFactory: () => RoutedSourceFingerprintProbe(
            files: FileSourceFingerprintProbe(),
            documents: AndroidSourceFingerprintProbe(),
          ),
        );
        final work = schedule = YandexUpdateSchedule(
            settings: repositories.settings, updates: () => update);
        try {
          if (call.method == 'runManual') {
            final request = call.arguments;
            return request is int &&
                !cancelled &&
                await _runManual(update, request, () => cancelled);
          }
          await work.initialize(install: false);
          return !cancelled && await work.runAndroidJob();
        } finally {
          try {
            await work.close();
          } finally {
            try {
              await update.close();
            } finally {
              try {
                await connection.close();
              } finally {
                await database.close();
                await diagnostics.flush();
              }
            }
          }
        }
      case 'cancel':
        cancelled = true;
        schedule?.cancel();
      case 'cancelManual':
        cancelled = true;
        if (activeUpdate case final update?) {
          _cancelManual(update, call.arguments);
        }
    }
  });
  await _channel.invokeMethod<void>('ready');
}
