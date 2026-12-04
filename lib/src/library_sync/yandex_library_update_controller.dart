import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../diagnostics/diagnostics_service.dart';

import '../domain/models/models.dart';
import '../domain/repositories/download_job_repository.dart';
import '../domain/repositories/library_repository.dart';
import '../domain/repositories/library_sync_repository.dart';
import '../domain/repositories/settings_repository.dart';
import '../domain/services/library_sync_planner.dart';
import '../library/library_scan_control.dart';
import 'downloaded_asset_checker.dart';
import 'yandex_audio_selection.dart';
import 'yandex_connection_controller.dart';
import 'yandex_download_runner.dart';
import 'yandex_local_copy_matcher.dart';

enum YandexUpdateQuality { mp3, flac, m4a }

extension YandexUpdateQualitySelection on YandexUpdateQuality {
  YandexAudioSelection get selection => switch (this) {
        YandexUpdateQuality.mp3 => YandexAudioSelection.lossy(
            quality: YandexFileQuality.hq,
            encoding: YandexFileEncoding.mp3,
            minimumDeclaredKbps: 128,
            minimumMeasuredBitRate: 96000),
        YandexUpdateQuality.flac => const YandexAudioSelection.losslessFlac(),
        YandexUpdateQuality.m4a => YandexAudioSelection.lossy(
            quality: YandexFileQuality.hq,
            encoding: YandexFileEncoding.aacMp4,
            minimumDeclaredKbps: 128,
            minimumMeasuredBitRate: 96000),
      };
}

enum YandexUpdateStage {
  idle,
  loading,
  saving,
  refreshing,
  checkingFiles,
  planning,
  running,
  checkingLocalCopies,
}

enum YandexUpdateFailure {
  unsupported,
  connection,
  noAccount,
  noCollections,
  destination,
  stale,
  storage,
  fileAccess,
  cancelled,
  download
}

final class _UpdateFailure implements Exception {
  const _UpdateFailure(this.failure);
  final YandexUpdateFailure failure;
}

/// App-owned explicit update. Closing the settings view does not stop an
/// accepted update; application shutdown does. Construction performs no IO.
final class YandexLibraryUpdateController extends ChangeNotifier {
  YandexLibraryUpdateController(
      {required this.connection,
      required LibraryRepository library,
      required LibrarySyncRepository plans,
      required SettingsRepository settings,
      required DownloadedAssetChecker Function() checkerFactory,
      required YandexDownloadRunService Function() runnerFactory,
      this.backgroundJobs,
      YandexLocalCopyMatcher Function()? localMatcherFactory,
      Future<bool> Function(LibraryFolder, LibraryScanControl)?
          validateDestination,
      required this.supported,
      this.diagnostics = const NoopDiagnosticsService(),
      DateTime Function()? clock})
      : _library = library,
        _plans = plans,
        _settings = settings,
        _checkerFactory = checkerFactory,
        _runnerFactory = runnerFactory,
        _localMatcherFactory = localMatcherFactory,
        _validateDestination = validateDestination,
        _clock = clock ?? DateTime.now {
    connection.addListener(_connectionChanged);
  }
  static const optionsKey = 'library_sync.yandex.options.v1';
  static const _backgroundKey = 'library_sync.yandex.background.v1';
  static const limits = [3, 10, 50, LibrarySyncSnapshot.maxEntries];
  final bool supported;
  final DownloadJobRepository? backgroundJobs;
  final Future<bool> Function(LibraryFolder, LibraryScanControl)?
      _validateDestination;
  final DiagnosticsService diagnostics;
  final YandexConnectionController connection;
  final LibraryRepository _library;
  final LibrarySyncRepository _plans;
  final SettingsRepository _settings;
  final DownloadedAssetChecker Function() _checkerFactory;
  final YandexDownloadRunService Function() _runnerFactory;
  final YandexLocalCopyMatcher Function()? _localMatcherFactory;
  final DateTime Function() _clock;
  StreamSubscription<List<LibraryFolder>>? _folderSubscription;
  List<LibraryFolder> _folders = const [];
  int? _folderId;
  YandexUpdateQuality _quality = YandexUpdateQuality.mp3;
  int _limit = 3;
  bool _closed = false, _initialized = false, _refreshing = false;
  Completer<void>? _active;
  Future<void>? _initializing, _closing;
  bool _scheduled = false;
  bool _manualPending = false;
  bool get manualPending => _manualPending;
  bool _manualStarting = false;
  bool _manualRunning = false;
  LibraryScanControl? _control;
  RemoteLibraryAccount? _accountInUse;
  Set<RemoteCollectionKey>? _selectionInUse;
  YandexDownloadRunService? _runner;
  YandexUpdateStage _stage = YandexUpdateStage.idle;
  YandexUpdateFailure? _failure;
  String? _message;
  YandexDownloadRunProgress? _progress;
  YandexDownloadRunResult? _result;
  int _checked = 0, _toCheck = 0, _planned = 0, _needsAction = 0;
  int _localCopies = 0;
  bool get isBusy => _active != null || _manualPending || _manualStarting;
  bool get isWorking => _active != null;
  bool get initialized => _initialized;
  List<LibraryFolder> get folders => _folders;
  int? get folderId =>
      _folders.any((f) => f.id == _folderId) ? _folderId : null;
  YandexUpdateQuality get quality => _quality;
  int get limit => _limit;
  YandexUpdateStage get stage => _stage;
  YandexUpdateFailure? get failure => _failure;
  String? get message => _message;
  YandexDownloadRunProgress? get progress => _progress;
  YandexDownloadRunResult? get result => _result;
  int get checked => _checked;
  int get toCheck => _toCheck;
  int get planned => _planned;
  int get needsAction => _needsAction;
  int get localCopies => _localCopies;
  String get _localCopiesSummary =>
      _localCopies == 0 ? '' : ' Уже есть в библиотеке: $_localCopies.';

  Future<void> _run(YandexUpdateStage stage,
      Future<void> Function(LibraryScanControl) action) {
    if (_closed || _active != null) return Future.value();
    final done = Completer<void>(), control = LibraryScanControl();
    _active = done;
    _control = control;
    _stage = stage;
    _failure = null;
    _message = null;
    _progress = null;
    _result = null;
    _record(DiagnosticEvent.yandexUpdateStarted);
    notifyListeners();
    final operation = () async {
      try {
        control.throwIfCancelled();
        await action(control);
      } on LibraryScanCancelled {
        _failure ??= YandexUpdateFailure.cancelled;
      } on _UpdateFailure catch (error) {
        _failure ??= error.failure;
      } on Object {
        _failure ??= YandexUpdateFailure.storage;
      } finally {
        _record(_failure == null
            ? DiagnosticEvent.yandexUpdateCompleted
            : DiagnosticEvent.yandexUpdateFailed);
        _accountInUse = null;
        _selectionInUse = null;
        _refreshing = false;
        _scheduled = false;
        _active = null;
        _control = null;
        _stage = YandexUpdateStage.idle;
        if (!_closed) notifyListeners();
        done.complete();
      }
    }();
    operation.ignore();
    return operation;
  }

  void _record(DiagnosticEvent event) {
    try {
      diagnostics.record(event, fields: {
        DiagnosticField.syncStage: _stage.index,
        if (_failure != null) DiagnosticField.syncFailure: _failure!.index,
        if (_result != null)
          DiagnosticField.syncRunOutcome: _result!.outcome.index,
        if (_result?.failure != null)
          DiagnosticField.syncRunFailure: _result!.failure!.index,
        if (_result?.jobFailure != null)
          DiagnosticField.syncJobFailure: _result!.jobFailure!.index,
        if (_result != null)
          DiagnosticField.needsReconciliation: _result!.needsReconciliation,
        DiagnosticField.plannedTracks: _planned,
        DiagnosticField.addedTracks: _result?.completed ?? 0,
        DiagnosticField.syncLocalCopies: _localCopies,
      });
    } on Object {/* Diagnostics cannot interrupt ownership or cleanup. */}
  }

  Future<void> initialize() {
    if (_initialized || _closed) return Future.value();
    return _initializing ??= _run(YandexUpdateStage.loading, (control) async {
      if (!supported) {
        _initialized = true;
        return;
      }
      final saved = await _settings.readString(optionsKey);
      control.throwIfCancelled();
      if (saved != null && saved.length <= 2048) {
        try {
          final data = jsonDecode(saved) as Map<String, dynamic>;
          final folder = data['folder'];
          final quality =
              YandexUpdateQuality.values.byName(data['quality'] as String);
          final limit = data['limit'];
          if (data['version'] == 1 &&
              (folder == null || (folder is int && folder > 0)) &&
              limits.contains(limit)) {
            _folderId = folder as int?;
            _quality = quality;
            _limit = limit as int;
          }
        } on Object {
          /* Corrupt options do not select a different destination. */
        }
      }
      _folders =
          List.unmodifiable(await _library.listFolders(includeDisabled: false));
      control.throwIfCancelled();
      _folderSubscription ??= _library
          .watchFolders(includeDisabled: false)
          .listen(_foldersChanged, onError: (Object _) {
        if (_closed) return;
        _failure = YandexUpdateFailure.storage;
        _control?.cancel();
        if (_refreshing) connection.cancel();
        notifyListeners();
      });
      _initialized = true;
    }).whenComplete(() => _initializing = null);
  }

  void _foldersChanged(List<LibraryFolder> folders) {
    if (_closed) return;
    _folders = List.unmodifiable(folders.where((f) => f.isEnabled));
    if (_accountInUse != null && folderId == null) {
      _failure = YandexUpdateFailure.destination;
      cancel();
    }
    notifyListeners();
  }

  Set<RemoteCollectionKey> get _selected => connection.choices
      .where((choice) => choice.isSelected)
      .map((choice) => choice.key)
      .toSet();
  void _connectionChanged() {
    final account = _accountInUse, selection = _selectionInUse;
    if (_closed || account == null) return;
    if (connection.account != account ||
        (selection != null && !setEquals(selection, _selected))) {
      _failure = YandexUpdateFailure.stale;
      cancel();
    }
  }

  Future<void> configure(
      {int? folderId,
      YandexUpdateQuality? quality,
      int? limit,
      bool clearFolder = false}) async {
    await initialize();
    if (!supported || _closed || isBusy) return;
    await _run(YandexUpdateStage.saving, (control) async {
      _folders =
          List.unmodifiable(await _library.listFolders(includeDisabled: false));
      control.throwIfCancelled();
      final nextFolder = clearFolder ? null : folderId ?? this.folderId;
      final nextQuality = quality ?? _quality, nextLimit = limit ?? _limit;
      if ((nextFolder != null && !_folders.any((f) => f.id == nextFolder)) ||
          !limits.contains(nextLimit)) {
        return;
      }
      final value = jsonEncode({
        'version': 1,
        'folder': nextFolder,
        'quality': nextQuality.name,
        'limit': nextLimit
      });
      await _settings.writeString(
          optionsKey, value); // Accepted small write drains.
      _folderId = nextFolder;
      _quality = nextQuality;
      _limit = nextLimit;
    });
  }

  Future<LibrarySyncPlan> _capture(RemoteLibraryAccount account, int folder,
      DateTime freshSince, bool retryFailed) async {
    final snapshot = await _plans.capture(account,
        libraryFolderId: folder,
        quality: _quality.selection.resourceQuality,
        minimumCompletedAt: freshSince);
    if (snapshot == null) throw const _UpdateFailure(YandexUpdateFailure.stale);
    if (snapshot.collections.isEmpty) {
      throw const _UpdateFailure(YandexUpdateFailure.noCollections);
    }
    final plan = const LibrarySyncPlanner()
        .build(snapshot, retryTerminalJobs: retryFailed);
    if (!plan.isReady) throw const _UpdateFailure(YandexUpdateFailure.stale);
    return plan;
  }

  bool get canStartScheduled =>
      supported &&
      _initialized &&
      !_closed &&
      !isBusy &&
      !connection.isBusy &&
      connection.account != null &&
      folderId != null &&
      _selected.isNotEmpty;

  void setManualPending(bool pending) {
    if (_manualPending == pending || _closed) return;
    _manualPending = pending;
    notifyListeners();
  }

  Future<void> requestBackground(
      bool retryFailed, Future<bool> Function(int) offer) async {
    if (backgroundJobs == null || !canStartScheduled) return;
    final account = connection.account!, folder = folderId!;
    final request = _clock().microsecondsSinceEpoch;
    _manualStarting = true;
    _failure = null;
    _message = null;
    notifyListeners();
    try {
      await _settings.writeString(
          _backgroundKey,
          jsonEncode({
            'id': request,
            'account': account.id,
            'revision': account.revision,
            'folder': folder,
            'quality': _quality.name,
            'limit': _limit,
            'selection': _backgroundSelection,
            'retry': retryFailed,
          }));
      final submitted = !_closed && await offer(request);
      if (!submitted) {
        _message = 'Android не принял задачу загрузки. Повтори запуск.';
      }
    } on Object catch (error) {
      _message = 'Не удалось запланировать фоновую загрузку.';
      diagnostics.record(DiagnosticEvent.androidDownloadJob,
          error: error, fields: {DiagnosticField.backgroundAction: 1});
    } finally {
      _manualStarting = false;
      if (!_closed) notifyListeners();
    }
  }

  List<String> get _backgroundSelection => [
        for (final key in _selected)
          jsonEncode([key.kind.name, key.externalId, key.ownerId])
      ]..sort();

  /// Returns whether JobScheduler should wait for a still-owned checkpoint.
  Future<bool> runBackground(int request,
      {required bool Function() cancelled}) async {
    await connection.initialize();
    await initialize();
    if (cancelled()) return false;
    if (_closed) return true;
    if (_active != null || connection.isBusy) return true;
    final raw = await _settings.readString(_backgroundKey);
    if (raw == null || raw.length > 3 * 1024 * 1024 || backgroundJobs == null) {
      return false;
    }
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        data['id'] != request ||
        cancelled() ||
        _closed) {
      return false;
    }
    var retryLease = false;
    _manualRunning = true;
    try {
      await _start(
          retryFailed: data['retry'] == true,
          background: data,
          blocked: () => retryLease = true,
          cancelled: cancelled);
    } finally {
      _manualRunning = false;
    }
    return retryLease || _closed && !cancelled();
  }

  void cancelBackground() {
    if (_manualRunning) cancel();
  }

  Future<bool> start({bool retryFailed = false, bool scheduled = false}) =>
      _start(retryFailed: retryFailed, scheduled: scheduled);

  Future<bool> _start(
      {required bool retryFailed,
      bool scheduled = false,
      Map<String, dynamic>? background,
      VoidCallback? blocked,
      bool Function()? cancelled}) async {
    await initialize();
    if (_closed ||
        _active != null ||
        cancelled?.call() == true ||
        (background == null && isBusy) ||
        (scheduled && !canStartScheduled)) {
      return false;
    }
    await _run(YandexUpdateStage.refreshing, (control) async {
      _scheduled = scheduled;
      if (!supported) {
        throw const _UpdateFailure(YandexUpdateFailure.unsupported);
      }
      if (connection.isBusy) {
        throw const _UpdateFailure(YandexUpdateFailure.connection);
      }
      final account = connection.account, folder = folderId;
      if (account == null) {
        throw const _UpdateFailure(YandexUpdateFailure.noAccount);
      }
      if (folder == null) {
        throw const _UpdateFailure(YandexUpdateFailure.destination);
      }
      if (background != null &&
          (background['account'] != account.id ||
              background['revision'] != account.revision ||
              background['folder'] != folder ||
              background['quality'] != _quality.name ||
              background['limit'] != _limit ||
              background['selection'] is! List ||
              !listEquals(
                  background['selection'] as List, _backgroundSelection))) {
        throw const _UpdateFailure(YandexUpdateFailure.stale);
      }
      final validate = _validateDestination;
      if (validate != null) {
        final current = await _library.listFolders(includeDisabled: false);
        control.throwIfCancelled();
        final matches = current.where((f) => f.id == folder).toList();
        if (matches.length != 1 || !await validate(matches.single, control)) {
          throw const _UpdateFailure(YandexUpdateFailure.destination);
        }
        control.throwIfCancelled();
      }
      if (_selected.isEmpty) {
        throw const _UpdateFailure(YandexUpdateFailure.noCollections);
      }
      _accountInUse = account;
      _selectionInUse = _selected;
      _checked = 0;
      _toCheck = 0;
      _planned = 0;
      _needsAction = 0;
      _localCopies = 0;
      if (background?['jobs'] case final List<dynamic> saved) {
        final ids = saved.whereType<int>().where((id) => id > 0).toSet();
        if (ids.length != saved.length || ids.length > _limit) {
          throw const _UpdateFailure(YandexUpdateFailure.storage);
        }
        _planned = ids.length;
        await _runBackgroundDownloads(account, folder, ids, control,
            resuming: true, blocked: blocked);
        return;
      }
      final freshSince = _clock();
      _refreshing = true;
      try {
        await connection.checkCollections();
      } finally {
        _refreshing = false;
      }
      control.throwIfCancelled();
      if (connection.failure != null || connection.isBusy) {
        throw const _UpdateFailure(YandexUpdateFailure.connection);
      }
      var plan = await _capture(account, folder, freshSince, retryFailed);
      control.throwIfCancelled();
      final candidates = {
        for (final item in plan.items)
          for (final candidate in item.candidates)
            candidate.publication.trackId: candidate
      }.values.toList();
      _toCheck = candidates.length;
      if (candidates.isNotEmpty) {
        _stage = YandexUpdateStage.checkingFiles;
        notifyListeners();
        final checker = _checkerFactory();
        try {
          for (final candidate in candidates) {
            control.throwIfCancelled();
            final outcome = await checker.check(candidate, control: control);
            control.throwIfCancelled();
            if (outcome == AssetCheckOutcome.accessDenied ||
                outcome == AssetCheckOutcome.unreadable) {
              throw const _UpdateFailure(YandexUpdateFailure.fileAccess);
            }
            if (outcome == AssetCheckOutcome.stale) {
              throw const _UpdateFailure(YandexUpdateFailure.stale);
            }
            if (outcome == AssetCheckOutcome.cancelled) {
              throw const LibraryScanCancelled();
            }
            _checked++;
            notifyListeners();
          }
        } finally {
          await checker.close();
        }
        plan = await _capture(account, folder, freshSince, retryFailed);
      }
      control.throwIfCancelled();
      var localCopies = const <DownloadJobKey, LocalDownloadCandidate>{};
      final matcherFactory = _localMatcherFactory;
      if (matcherFactory != null && plan.items.any(canUseLocalDownload)) {
        _stage = YandexUpdateStage.checkingLocalCopies;
        notifyListeners();
        final matcher = matcherFactory();
        try {
          localCopies = await matcher.match(plan, _quality.selection, control);
        } finally {
          await matcher.close();
        }
      }
      control.throwIfCancelled();
      _stage = YandexUpdateStage.planning;
      notifyListeners();
      final applied =
          await _plans.apply(plan, now: _clock(), localCopies: localCopies);
      control.throwIfCancelled();
      if (applied.status != LibrarySyncApplyStatus.applied) {
        throw const _UpdateFailure(YandexUpdateFailure.stale);
      }
      _localCopies = applied.localCopies.length;
      _planned = plan.items
          .where((item) =>
              !applied.localCopies.contains(item.key) &&
              item.action != LibrarySyncAction.checkExisting &&
              item.action != LibrarySyncAction.needsAction)
          .length;
      _needsAction = plan.items
          .where((item) => item.action == LibrarySyncAction.needsAction)
          .length;
      if (_planned == 0) {
        if (background != null) {
          await _settings.writeString(
              _backgroundKey, jsonEncode({...background, 'jobs': const []}));
        }
        _message = (_needsAction == 0
                ? 'Новых заданий для загрузки нет.'
                : 'Доступных новых заданий нет.') +
            _localCopiesSummary;
        return;
      }
      if (background != null) {
        final jobs = await _backgroundScope(account, folder);
        final now = _clock();
        final ids = jobs
            .where((job) =>
                !applied.excludedJobIds.contains(job.id) &&
                (job.state == DownloadJobState.queued ||
                    job.state == DownloadJobState.needsReconciliation) &&
                job.remainingAttempts > 0 &&
                !job.updatedAt.isAfter(now) &&
                job.retryAt?.isAfter(now) != true)
            .take(_limit)
            .map((job) => job.id)
            .toSet();
        control.throwIfCancelled();
        await _settings.writeString(
            _backgroundKey, jsonEncode({...background, 'jobs': ids.toList()}));
        _planned = ids.length;
        await _runBackgroundDownloads(account, folder, ids, control,
            resuming: false, blocked: blocked);
      } else {
        await _runDownloads(account, folder, applied.excludedJobIds, control);
      }
    });
    return true;
  }

  Future<List<DownloadJob>> _backgroundScope(
      RemoteLibraryAccount account, int folder) async {
    final jobs = await backgroundJobs!
        .listForDestination(folder, provider: account.identity.provider);
    return jobs
        .where((job) =>
            job.accountId == account.id &&
            job.accountRevision == account.revision &&
            job.key.quality == _quality.selection.resourceQuality)
        .toList();
  }

  Future<void> _runBackgroundDownloads(RemoteLibraryAccount account, int folder,
      Set<int> ids, LibraryScanControl control,
      {required bool resuming, VoidCallback? blocked}) async {
    await backgroundJobs!.recoverExpired(now: _clock());
    final jobs = await _backgroundScope(account, folder);
    if (resuming) {
      for (final job in jobs) {
        control.throwIfCancelled();
        if (ids.contains(job.id) &&
            job.state == DownloadJobState.cancelled &&
            job.failure == DownloadFailure.cancelled) {
          await backgroundJobs!.retry(job, account, now: _clock());
        }
      }
    }
    if (jobs.any((job) => ids.contains(job.id) && job.isExecuting)) {
      blocked?.call();
      _message = 'Продолжим загрузку, когда освободится сохранённое задание.';
      return;
    }
    final previous = jobs
        .where((job) =>
            ids.contains(job.id) && job.state == DownloadJobState.completed)
        .length;
    if (previous == ids.length) {
      _message = previous == 0
          ? 'Новых заданий для загрузки нет.'
          : 'Добавлено треков: $previous.';
      return;
    }
    await _runDownloads(
        account,
        folder,
        {
          for (final job in jobs)
            if (!ids.contains(job.id)) job.id,
        },
        control,
        previous: previous,
        limit: ids.length - previous);
  }

  Future<void> _runDownloads(RemoteLibraryAccount account, int folder,
      Set<int> excluded, LibraryScanControl control,
      {int previous = 0, int? limit}) async {
    _stage = YandexUpdateStage.running;
    notifyListeners();
    control.throwIfCancelled();
    final runner = _runner ??= _runnerFactory();
    final result = await runner.run(
        account: account,
        libraryFolderId: folder,
        selection: _quality.selection,
        maxJobs: limit ?? _limit,
        excludedJobIds: excluded,
        control: control,
        onProgress: (value) {
          _progress = previous == 0
              ? value
              : YandexDownloadRunProgress(value.stage, value.started + previous,
                  value.completed + previous,
                  bytes: value.bytes,
                  attempt: value.attempt,
                  isFinalAttempt: value.isFinalAttempt,
                  deferred: value.deferred);
          if (!_closed) notifyListeners();
        });
    _result = result;
    final added = previous + result.completed;
    switch (result.outcome) {
      case YandexDownloadRunOutcome.completed:
        _message = added == 0
            ? 'Новых заданий для загрузки нет.'
            : 'Добавлено треков: $added.';
      case YandexDownloadRunOutcome.limited:
        _message =
            'Добавлено треков: $added. Достигнут выбранный лимит; можно продолжить обновление.';
      case YandexDownloadRunOutcome.completedWithFailures:
        _message =
            'Добавлено треков: $added. Не удалось скачать после повторов: ${result.failed}. Для нового запуска этих треков включи повтор неудачных загрузок.';
      case YandexDownloadRunOutcome.cancelled:
        _failure ??= YandexUpdateFailure.cancelled;
      case YandexDownloadRunOutcome.staleSession:
        _failure ??= YandexUpdateFailure.stale;
      case YandexDownloadRunOutcome.failed ||
            YandexDownloadRunOutcome.cleanupFailed:
        _failure ??= YandexUpdateFailure.download;
    }
    if (_message != null) _message = _message! + _localCopiesSummary;
  }

  void cancelScheduled() {
    if (_scheduled) cancel();
  }

  void cancel() {
    _control?.cancel();
    if (_refreshing) connection.cancel();
    _runner?.cancel();
  }

  Future<void> close() {
    _closed = true;
    cancel();
    return _closing ??= _close();
  }

  Future<void> _close() async {
    await _active?.future;
    Object? first;
    StackTrace? stack;
    for (final close in <Future<void> Function()>[
      if (_runner != null) _runner!.close,
      () async {
        await _folderSubscription?.cancel();
      },
    ]) {
      try {
        await close();
      } on Object catch (error, trace) {
        first ??= error;
        stack ??= trace;
      }
    }
    connection.removeListener(_connectionChanged);
    super.dispose();
    if (first != null) Error.throwWithStackTrace(first, stack!);
  }
}
