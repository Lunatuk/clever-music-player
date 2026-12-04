import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:clever_music_player/src/android/android_diagnostics_settings.dart';
import 'package:clever_music_player/src/android/android_performance_diagnostics.dart';
import 'package:clever_music_player/src/diagnostics/diagnostics_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late LocalDiagnosticsService diagnostics;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cmp_android_report_');
    diagnostics =
        LocalDiagnosticsService(directoryProvider: () async => directory);
    diagnostics.record(DiagnosticEvent.androidDownloadCoordinated,
        fields: {
          DiagnosticField.needsReconciliation: true,
          DiagnosticField.coordinationStage: 3
        },
        error: StateError('PRIVATE_MUSIC_TITLE_AND_TOKEN'));
  });
  tearDown(() async {
    await diagnostics.flush();
    await directory.delete(recursive: true);
  });
  Future<void> pump(
      WidgetTester tester, Future<String?> Function(String, Uint8List) save,
      {DiagnosticsService? service}) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: AndroidDiagnosticsSettings(
                    diagnostics: service ?? diagnostics, save: save)))));
    await tester.runAsync(
        () => tester.tap(find.text('Сохранить диагностический отчёт')));
  }

  Future<void> until(WidgetTester tester, String text) async {
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.textContaining(text).evaluate().isNotEmpty) return;
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    fail('Expected export result');
  }

  testWidgets(
      'opt-in performance capture records frames, audio work and lifecycle',
      (tester) async {
    final journal = _CaptureDiagnostics();
    final capture = AndroidPerformanceDiagnostics(journal,
        activity: () => {DiagnosticField.downloading: true})
      ..screen = 1;
    addTearDown(capture.dispose);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AndroidDiagnosticsSettings(
            diagnostics: journal, performance: capture),
      ),
    ));
    final toggle =
        find.byKey(const ValueKey('android-performance-diagnostics'));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(journal.records, isEmpty);
    await tester.tap(toggle);
    await tester.pump();
    final slow = FrameTiming(
      vsyncStart: 1000000,
      buildStart: 1001000,
      buildFinish: 1040000,
      rasterStart: 1040000,
      rasterFinish: 1085000,
      rasterFinishWallTime: 1085000,
    );
    tester.binding.platformDispatcher.onReportTimings!.call([slow]);
    capture.waveRead(const Duration(milliseconds: 50), usable: false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final samples = journal.records.where(
        (record) => record.$1 == DiagnosticEvent.androidPerformanceWindow);
    expect(samples, hasLength(1));
    expect(samples.single.$2, containsPair(DiagnosticField.frameCount, 1));
    expect(samples.single.$2, containsPair(DiagnosticField.slowBuildFrames, 1));
    expect(
        samples.single.$2, containsPair(DiagnosticField.slowRasterFrames, 1));
    expect(samples.single.$2, containsPair(DiagnosticField.waveReadMisses, 1));
    expect(samples.single.$2, containsPair(DiagnosticField.screen, 1));
    expect(samples.single.$2, containsPair(DiagnosticField.downloading, true));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(AndroidPerformanceDiagnostics.captureDuration);
    expect(capture.enabled, isFalse);
    expect(journal.records.last.$1, DiagnosticEvent.androidPerformanceCapture);
    expect(journal.records.last.$2,
        containsPair(DiagnosticField.captureActive, false));
  });

  testWidgets(
      'explicit export passes basename and actual sanitized JSON bytes to system save seam',
      (tester) async {
    String? name;
    Uint8List? bytes;
    await pump(tester, (n, b) async {
      name = n;
      bytes = b;
      return '/PRIVATE_DESTINATION/report.json';
    });
    await until(tester, 'Отчёт сохранён.');
    expect(name, startsWith('report-'));
    expect(name, endsWith('.json'));
    expect(name, isNot(contains(directory.path)));
    final text = utf8.decode(bytes!);
    expect(jsonDecode(text), isA<Map>());
    expect(text, contains('androidDownloadCoordinated'));
    expect(text, contains('needsReconciliation'));
    expect(text, isNot(contains('PRIVATE_MUSIC_TITLE_AND_TOKEN')));
    expect(find.textContaining('PRIVATE_DESTINATION'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'picker cancellation is clear and permits another explicit export',
      (tester) async {
    var calls = 0;
    await pump(tester, (n, b) async {
      calls++;
      return null;
    });
    await until(tester, 'Сохранение отменено.');
    await tester.runAsync(
        () => tester.tap(find.text('Сохранить диагностический отчёт')));
    await until(tester, 'Сохранение отменено.');
    expect(calls, 2);
  });
  testWidgets(
      'export failure cannot expose private exception text or open picker',
      (tester) async {
    var saves = 0;
    await pump(tester, (n, b) async {
      saves++;
      return 'unused';
    }, service: _FailedDiagnostics());
    await until(tester, 'Не удалось сохранить отчёт.');
    expect(saves, 0);
    expect(find.textContaining('PRIVATE_FAILURE'), findsNothing);
  });
  testWidgets(
      'accepted export blocks duplicate action and late picker reply after route close is drained',
      (tester) async {
    final entered = Completer<void>(), release = Completer<String?>();
    var calls = 0;
    await pump(tester, (n, b) {
      calls++;
      entered.complete();
      return release.future;
    });
    for (var i = 0; i < 100 && !entered.isCompleted; i++) {
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(entered.isCompleted, isTrue);
    final button = find.byType(OutlinedButton);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    release.complete('saved');
    await tester.pump();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });
}

final class _FailedDiagnostics implements DiagnosticsService {
  @override
  Future<File> exportReport() async => throw StateError('PRIVATE_FAILURE');
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _CaptureDiagnostics implements DiagnosticsService {
  final records = <(DiagnosticEvent, Map<DiagnosticField, Object?>)>[];
  @override
  void record(DiagnosticEvent event,
      {Map<DiagnosticField, Object?> fields = const {}, Object? error}) {
    records.add((event, fields));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('unused');
}
