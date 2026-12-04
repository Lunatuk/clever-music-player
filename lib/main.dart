import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, PlatformDispatcher;

import 'package:flutter/material.dart';

import 'src/app/clever_music_player_app.dart';
import 'src/app/dependency_scope.dart';
import 'src/diagnostics/diagnostics_service.dart';
import 'src/app/app_bootstrap.dart';
import 'src/app/default_platform_adapters.dart';
import 'src/android/android_preview_app.dart';
import 'src/android/android_yandex_schedule.dart';
import 'src/appearance/appearance_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final diagnostics = LocalDiagnosticsService();
  final startupTimer = Stopwatch()..start();
  diagnostics.record(DiagnosticEvent.appStarted);
  final previousFlutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    diagnostics.record(DiagnosticEvent.frameworkFailure,
        error: details.exception);
    previousFlutterHandler?.call(details);
  };
  final previousPlatformHandler = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    diagnostics.record(DiagnosticEvent.asyncFailure, error: error);
    return previousPlatformHandler?.call(error, stack) ?? false;
  };
  try {
    await _startApplication(diagnostics, startupTimer);
  } on Object catch (error) {
    diagnostics.record(DiagnosticEvent.appFailure, error: error);
    await diagnostics.flush();
    rethrow;
  }
}

Future<void> _startApplication(
    DiagnosticsService diagnostics, Stopwatch startupTimer) async {
  if (Platform.isAndroid) await attachAndroidScheduleApp();
  final dependencies = await bootstrapApplication(
      adapters: DefaultAppPlatformAdapters(),
      scheduleEnabled: Platform.isAndroid || Platform.isWindows,
      diagnostics: diagnostics);
  final schedule = dependencies.yandexSchedule;
  if (schedule != null) {
    unawaited(schedule.initialize());
    if (Platform.isAndroid) {
      unawaited(
          serveAndroidYandexJobs(schedule, () => dependencies.yandexUpdate));
    }
  }

  WidgetsBinding.instance.addPostFrameCallback((_) {
    diagnostics.record(DiagnosticEvent.appReady,
        fields: {DiagnosticField.elapsedMs: startupTimer.elapsedMilliseconds});
  });
  runApp(
    _LifecycleHooks(
      dependencies: dependencies,
      child: Platform.isAndroid
          ? AndroidPreviewApp(dependencies: dependencies)
          : _DependencyRoot(dependencies: dependencies),
    ),
  );
}

@pragma('vm:entry-point')
Future<void> yandexScheduleBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  await serveColdAndroidYandexJobs();
}

final class _LifecycleHooks extends StatefulWidget {
  const _LifecycleHooks({required this.dependencies, required this.child});
  final AppDependencies dependencies;
  final Widget child;
  @override
  State<_LifecycleHooks> createState() => _LifecycleHooksState();
}

final class _LifecycleHooksState extends State<_LifecycleHooks> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          unawaited(dependencies.yandexSchedule?.checkDesktop());
        } else {
          unawaited(dependencies.playbackSession?.checkpoint());
        }
      },
      onExitRequested: () async {
        await dependencies.playbackSession?.checkpoint();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

final class _DependencyRoot extends StatefulWidget {
  const _DependencyRoot({required this.dependencies});

  final AppDependencies dependencies;

  @override
  State<_DependencyRoot> createState() => _DependencyRootState();
}

final class _DependencyRootState extends State<_DependencyRoot> {
  late final AppearanceController _appearance;

  @override
  void initState() {
    super.initState();
    _appearance = AppearanceController(
      settings: widget.dependencies.repositories.settings,
      defaults: desktopAppearanceDefaults,
    );
    unawaited(_appearance.initialize());
  }

  @override
  void dispose() {
    final appearanceClosing = _appearance.close();
    _appearance.dispose();
    unawaited(appearanceClosing
        .whenComplete(widget.dependencies.dispose)
        .catchError((Object error, StackTrace stack) {
      // The owner has already reported its cleanup failure.
    }));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDependenciesScope(
      dependencies: widget.dependencies,
      child: CleverMusicPlayerApp(appearance: _appearance),
    );
  }
}
