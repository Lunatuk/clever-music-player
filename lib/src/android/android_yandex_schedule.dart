import 'dart:async';

import 'package:flutter/services.dart';

import '../app/yandex_update_factory.dart';
import '../data/drift/app_database.dart';
import '../data/repositories/drift_repositories.dart';
import '../diagnostics/diagnostics_service.dart';
import '../library_sync/source_fingerprint_probe.dart';
import '../library_sync/yandex_connection_controller.dart';
import '../library_sync/yandex_credential_store.dart';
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

Future<void> serveAndroidYandexJobs(YandexUpdateSchedule schedule) async {
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'probe':
        return true;
      case 'run':
        return schedule.runAndroidJob();
      case 'cancel':
        schedule.cancel();
    }
  });
  try {
    await _channel.invokeMethod<void>('ready');
  } on MissingPluginException {
    // The Activity will retry registration when it attaches its engine.
  }
}

/// Headless mode shares the production database and pipeline, without
/// initializing a player, audio focus, media session or widget tree.
Future<void> serveColdAndroidYandexJobs() async {
  YandexUpdateSchedule? schedule;
  bool cancelled = false;
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'run':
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
        final update = createYandexUpdate(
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
    }
  });
  await _channel.invokeMethod<void>('ready');
}
