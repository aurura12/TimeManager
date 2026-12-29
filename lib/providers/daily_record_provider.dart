import 'dart:async';

import 'package:flutter/widgets.dart';

import '../models/diary_kind.dart';
import '../models/sync_center_state.dart';
import '../models/daily_record_document.dart';
import '../models/daily_time_record.dart';
import '../services/app_identity_service.dart';
import '../services/app_log_service.dart';
import '../services/sync_operation_lock.dart';
import '../services/sync_status_coordinator.dart';
import '../services/daily_record_local_store.dart';
import '../services/daily_record_sync_dependencies.dart';

/// 保存持有原身份的状态对象；切身份只更换视图，不改变保存的归属。
class _DailyIdentityState {
  _DailyIdentityState(this.kind, this.owner, this.document);
  final DiaryKind owner;
  bool get writable => kind == owner;
  final DiaryKind kind;
  DailyRecordDocument document;
  SyncModuleStatus status = SyncModuleStatus.idle;
}

abstract class DailyRecordProvider extends ChangeNotifier
    with WidgetsBindingObserver {
  DailyRecordProvider({
    required this.module,
    this.sharedOwner,
    required this.directory,
    DailyRecordLocalStore? store,
    DateTime Function()? clock,
    DailyRecordSyncDependencies? syncDependencies,
    SyncStatusCoordinator? statusCoordinator,
    bool autoSync = true,
    Duration syncDebounce = const Duration(seconds: 3),
    Duration autoRefreshInterval = const Duration(seconds: 60),
  })  : _store = store ?? DailyRecordLocalStore(),
        _clock = clock ?? DateTime.now,
        _syncDependencies =
            syncDependencies ?? DailyRecordSyncDependencies.disabled(),
        _statusCoordinator = statusCoordinator,
        _autoSync = autoSync,
        _syncDebounce = syncDebounce,
        _autoRefreshInterval = autoRefreshInterval {
    _isForeground = !_isBackgrounded(WidgetsBinding.instance.lifecycleState);
    WidgetsBinding.instance.addObserver(this);
    _identitySubscription = AppIdentityService.changes.listen((_) {
      unawaited(_loadIdentity());
    });
    ready = _initialize();
  }

  // 指定共享身份后，其他身份只读同一份缓存和远端文件。
  final DiaryKind? sharedOwner;
  final SyncModule module;
  final String directory;
  String get _label => module.label;
  final DailyRecordLocalStore _store;
  final DateTime Function() _clock;
  final DailyRecordSyncDependencies _syncDependencies;
  final SyncStatusCoordinator? _statusCoordinator;
  final bool _autoSync;
  final Duration _syncDebounce;
  final Duration _autoRefreshInterval;
  late final StreamSubscription<void> _identitySubscription;
  late final Future<void> ready;
  _DailyIdentityState? _state;
  DiaryKind? _kind;
  bool _hasLoadedIdentity = false;
  bool _isLoaded = false;
  bool _disposed = false;
  bool _isForeground = true;
  int _generation = 0;
  int _pendingWrites = 0;
  Future<void>? _writeQueue;
  Future<void>? _pendingLoad;
  Future<SyncOperationResult>? _inFlight;
  _DailyIdentityState? _syncingState;
  _DailyIdentityState? _backgroundFlushState;
  bool _reportCurrentSync = true;
  bool _autoSyncOwed = false;
  Timer? _pushTimer;
  Timer? _refreshTimer;
  String? _loadError;

  DiaryKind? get kind => _kind;
  DateTime get now => _clock();
  bool get isLoaded => _isLoaded;
  bool get isSaving => _pendingWrites > 0;
  String? get loadError => _loadError;
  bool get readOnly => _state?.writable == false;
  bool get canRecord => !readOnly && _state != null && _isLoaded && !isSaving;
  bool get syncEnabled => _syncDependencies.enabled;
  bool get hasPendingSync =>
      !readOnly && (_state?.document.pendingSync ?? false);
  SyncModuleStatus get syncStatus => _state?.status ?? SyncModuleStatus.idle;

  DailyTimeRecord? recordFor(DateTime date) =>
      _state?.document.records[DailyTimeRecord.keyForDate(date)];

  /// 按自然日筛选（含首尾日期），未指定边界时读取全部记录，最新日期在前。
  List<DailyTimeRecord> recordsInRange({DateTime? start, DateTime? end}) {
    final startKey = start == null ? null : DailyTimeRecord.keyForDate(start);
    final endKey = end == null ? null : DailyTimeRecord.keyForDate(end);
    final records = [
      for (final record
          in _state?.document.records.values ?? <DailyTimeRecord>[])
        if ((startKey == null || record.dateKey.compareTo(startKey) >= 0) &&
            (endKey == null || record.dateKey.compareTo(endKey) <= 0))
          record,
    ]..sort((a, b) => b.time.compareTo(a.time));
    return List.unmodifiable(records);
  }

  /// 固定取最近七个自然日，未记录的日期不参与平均值。
  List<DailyTimeRecord> recentRecords(DateTime today) => [
        for (var offset = 0; offset < 7; offset++)
          if (recordFor(DateTime(today.year, today.month, today.day - offset))
              case final record?)
            record,
      ];

  Future<void> _initialize({bool force = false}) async {
    try {
      if (!AppIdentityService.isLoaded) await AppIdentityService.load();
      if (!_disposed) await _loadIdentity(force: force);
    } catch (error, stackTrace) {
      if (!_disposed) {
        _reportLoadError(error, stackTrace);
        _notify();
      }
    }
  }

  Future<void> reload() => _initialize(force: true);

  Future<void> _loadIdentity({bool force = false}) {
    if (_disposed) return Future.value();
    final nextKind = AppIdentityService.personKind;
    if (!force && _hasLoadedIdentity && nextKind == _kind) {
      return _pendingLoad ?? Future.value();
    }
    _stopTimers();
    final generation = ++_generation;
    _hasLoadedIdentity = true;
    _kind = nextKind;
    _state = null;
    _isLoaded = false;
    _loadError = null;
    _backgroundFlushState = null;
    _notify();
    return _pendingLoad = _readRecords(nextKind, generation);
  }

  Future<void> _readRecords(DiaryKind? kind, int generation) async {
    try {
      // 切回身份前先等其之前的保存，不能读到旧快照。
      await _writeQueue;
      final owner = sharedOwner ?? kind;
      var document =
          kind == null ? DailyRecordDocument() : await _store.load(owner!);
      if (_disposed || generation != _generation) return;
      if (kind != null && kind == owner && document.hasLegacyRecords) {
        document = document.migrateLegacyRecords();
        await _store.save(kind, document);
        if (_disposed || generation != _generation) return;
      }
      _state =
          kind == null ? null : _DailyIdentityState(kind, owner!, document);
      _isLoaded = true;
      if (_state case final state?) {
        if (state.writable && state.document.pendingSync) _markPending(state);
        _ensureRefreshTimer();
        _requestAutoSync();
      }
    } catch (error, stackTrace) {
      if (_disposed || generation != _generation) return;
      _reportLoadError(error, stackTrace);
    } finally {
      if (!_disposed && generation == _generation) _notify();
    }
  }

  void _reportLoadError(Object error, StackTrace stackTrace) {
    _isLoaded = false;
    _loadError = '$_label读取失败，请重试';
    AppLogService.instance.error('读取$_label失败',
        source: directory, error: error, stackTrace: stackTrace);
  }

  Future<void> record(
    DateTime time, {
    required DiaryKind expectedKind,
    bool replaceExisting = true,
  }) async {
    _checkWritable(expectedKind);
    final value = DailyTimeRecord(time);
    if (value.time.isAfter(now)) {
      throw ArgumentError(
          module == SyncModule.wakeUp ? '起床时间不能晚于当前时间' : '记录时间不能晚于当前时间');
    }
    final state = _state!;
    await _commit(state, (document) {
      if (!replaceExisting && document.records.containsKey(value.dateKey)) {
        return document;
      }
      final record = value.withUpdatedAt(_nextRevision(document));
      return DailyRecordDocument(
          records: {...document.records, record.dateKey: record},
          deletedDates: document.deletedDates,
          pendingSync: true);
    }, allowStale: true);
    if (_isCurrent(state) && state.document.pendingSync) {
      _markPending(state);
      _schedulePush();
    }
  }

  Future<void> remove(DateTime date, {required DiaryKind expectedKind}) async {
    _checkWritable(expectedKind);
    final state = _state!;
    final key = DailyTimeRecord.keyForDate(date);
    await _commit(
        state,
        (document) => DailyRecordDocument(
              records: {...document.records}..remove(key),
              deletedDates: {
                ...document.deletedDates,
                key: _nextRevision(document)
              },
              pendingSync: true,
            ),
        allowStale: true);
    if (_isCurrent(state)) {
      _markPending(state);
      _schedulePush();
    }
  }

  /// 恢复刚删除的记录（提示条撤销专用）。
  ///
  /// 恢复的记录以 [_nextRevision] 盖新版本，严格大于删除墓碑的 revision，
  /// 与远端文档合并时记录胜出（墓碑 >= record.updatedAt 才判删除）。
  /// 该日期已被写入新记录时放弃恢复、不做覆盖，并返回 false 让提示条
  /// 给出「撤销已失效」，而不是让用户点了没反应。
  Future<bool> restore(
    DailyTimeRecord record, {
    required DiaryKind expectedKind,
  }) async {
    _checkWritable(expectedKind);
    final state = _state!;
    var restored = false;
    await _commit(state, (document) {
      if (document.records.containsKey(record.dateKey)) {
        return document;
      }
      restored = true;
      final value = record.withUpdatedAt(_nextRevision(document));
      return DailyRecordDocument(
        records: {...document.records, value.dateKey: value},
        deletedDates: {...document.deletedDates}..remove(value.dateKey),
        pendingSync: true,
      );
    }, allowStale: true);
    if (restored && _isCurrent(state) && state.document.pendingSync) {
      _markPending(state);
      _schedulePush();
    }
    return restored;
  }

  int _nextRevision(DailyRecordDocument document) {
    final current = now.millisecondsSinceEpoch;
    return current > document.latestRevision
        ? current
        : document.latestRevision + 1;
  }

  void _checkWritable(DiaryKind expectedKind) {
    if (_disposed ||
        expectedKind != _kind ||
        expectedKind != AppIdentityService.personKind) {
      throw StateError('身份已切换，请重新记录');
    }
    if (readOnly) throw StateError('当前身份只能查看记录');
    if (!canRecord) throw StateError('$_label尚未就绪，请稍后重试');
  }

  /// 合并到真正提交时才读取最新状态，保留网络请求期间的新编辑。
  Future<void> _commit(_DailyIdentityState state,
      DailyRecordDocument Function(DailyRecordDocument) transform,
      {bool allowStale = false}) {
    _pendingWrites++;
    final previous = _writeQueue;
    Future<void> save() async {
      if (previous != null) await previous;
      if (!allowStale && !_isCurrent(state)) return;
      final next = transform(state.document);
      if (next.equivalentTo(state.document) &&
          next.pendingSync == state.document.pendingSync) {
        return;
      }
      await _store.save(state.owner, next);
      state.document = next;
    }

    final operation = save();
    final completed = operation.whenComplete(() {
      _pendingWrites--;
      _notify();
    });
    // 上一次失败不能阻塞后续保存或身份加载。
    _writeQueue =
        completed.then<void>((_) {}, onError: (Object error, StackTrace stack) {
      AppLogService.instance.error('保存$_label失败',
          source: directory, error: error, stackTrace: stack);
    });
    _notify();
    return completed;
  }

  bool _isCurrent(_DailyIdentityState state) =>
      !_disposed &&
      identical(state, _state) &&
      AppIdentityService.personKind == state.kind;

  /// 自动刷新与同步中心共用入口：先拉取、合并、落盘，再按 SHA 上传。
  Future<SyncOperationResult> synchronize({
    String? source,
    bool reportStatus = true,
    bool allowBackground = false,
  }) async {
    source ??= _label;
    await ready;
    await _pendingLoad;
    if (!_syncDependencies.enabled) {
      return SyncOperationResult.disabled('$_label同步未启用');
    }
    final state = _state;
    if (state == null || !_isLoaded || !_isCurrent(state)) {
      return SyncOperationResult.offline('请先选择身份并加载$_label');
    }
    if (!_isForeground && !allowBackground) {
      return const SyncOperationResult.skipped('应用在后台，等待返回后同步');
    }
    final previous = _inFlight;
    if (previous != null) {
      if (identical(state, _syncingState)) {
        if (!reportStatus) _reportCurrentSync = false;
        return previous;
      }
      await previous;
      return synchronize(
          source: source,
          reportStatus: reportStatus,
          allowBackground: allowBackground);
    }
    _pushTimer?.cancel();
    _pushTimer = null;
    _syncingState = state;
    _reportCurrentSync = reportStatus;
    state.status = SyncModuleStatus.syncing;
    if (reportStatus) {
      _statusCoordinator?.begin(module, source: source, scope: state.kind.code);
    }
    final operation = SyncOperationLock.instance.run(module,
        () => _synchronizeState(state, allowBackground: allowBackground));
    _inFlight = operation;
    _notify();
    try {
      final result = await operation;
      state.status = result.status;
      if (_reportCurrentSync) {
        _statusCoordinator?.report(module, result,
            source: source, scope: state.kind.code);
      }
      return result;
    } finally {
      _inFlight = null;
      _syncingState = null;
      _notify();
      final backgroundState = _backgroundFlushState;
      _backgroundFlushState = null;
      if (!_isForeground &&
          backgroundState != null &&
          _isCurrent(backgroundState) &&
          backgroundState.document.pendingSync) {
        unawaited(synchronize(allowBackground: true, source: '切后台补同步'));
      } else if (_autoSyncOwed) {
        _autoSyncOwed = false;
        _schedulePush();
      }
    }
  }

  Future<SyncOperationResult> _synchronizeState(_DailyIdentityState state,
      {required bool allowBackground}) async {
    bool canContinue() =>
        _isCurrent(state) && (_isForeground || allowBackground);
    SyncOperationResult skipped() =>
        const SyncOperationResult.skipped('身份或前后台状态已变化，稍后重新同步');
    int pending() => state.writable && state.document.pendingSync ? 1 : 0;
    try {
      final token = await _syncDependencies.loadToken();
      if (!canContinue()) return skipped();
      if (token == null || token.trim().isEmpty) {
        return SyncOperationResult.offline('Gitee 未连接，$_label已保存在本机',
            pendingUploadCount: pending());
      }
      for (var attempt = 0; attempt < 3; attempt++) {
        final pull = await _syncDependencies.pull(
            token: token, userCode: state.owner.code);
        if (!canContinue()) return skipped();
        if (!pull.success && !pull.notFound) {
          return SyncOperationResult.failed(
              '$_label拉取失败：${pull.error ?? '远端不可用'}',
              pendingUploadCount: pending());
        }
        if (pull.success && (pull.content == null || pull.sha == null)) {
          return SyncOperationResult.failed('远端$_label缺少内容或版本，暂不上传',
              pendingUploadCount: pending(), pendingDownloadCount: 1);
        }
        final remote = pull.notFound
            ? DailyRecordDocument()
            : DailyRecordDocument.decode(pull.content!, allowLegacy: false);
        await _commit(state, (local) {
          final merged = DailyRecordDocument.merge(local, remote);
          // 只读刷新保留乖乖尚未上传的本地修改，不能代为确认上传。
          if (!state.writable) return merged.withPending(local.pendingSync);
          return merged.withPending(!merged.equivalentTo(remote));
        });
        if (!canContinue()) return skipped();
        if (!state.writable) {
          return SyncOperationResult.success(message: '$_label已刷新（只读）');
        }
        final outgoing = state.document;
        if (outgoing.equivalentTo(remote)) {
          return SyncOperationResult.success(message: '$_label已同步');
        }
        final push = await _syncDependencies.push(
          token: token,
          userCode: state.owner.code,
          content: outgoing.encode(),
          commitMessage: '$directory(${state.owner.code}): sync',
          expectedSha: pull.sha,
          expectNotFound: pull.notFound,
        );
        if (!canContinue()) return skipped();
        if (!push.success) {
          if (push.conflict && attempt < 2) continue;
          return push.conflict
              ? SyncOperationResult.conflict('另一台设备正在修改$_label，请稍后重试',
                  pendingUploadCount: pending())
              : SyncOperationResult.failed(
                  '$_label上传失败：${push.error ?? '远端不可用'}',
                  pendingUploadCount: pending());
        }
        // 上传期间的新修改仍需保留待上传标记。
        await _commit(state,
            (latest) => latest.withPending(!latest.equivalentTo(outgoing)));
        if (!canContinue()) return skipped();
        return state.document.pendingSync
            ? SyncOperationResult.pending('$_label已上传，仍有新修改待同步',
                pendingUploadCount: 1)
            : SyncOperationResult.success(message: '$_label已同步');
      }
      return SyncOperationResult.conflict('$_label版本冲突，请稍后重试',
          pendingUploadCount: pending());
    } catch (error, stackTrace) {
      AppLogService.instance.error('$_label同步失败',
          source: directory, error: error, stackTrace: stackTrace);
      return SyncOperationResult.failed('$_label同步失败，本地记录已保留',
          pendingUploadCount: pending(), pendingDownloadCount: 1);
    }
  }

  void _markPending(_DailyIdentityState state) {
    state.status = SyncModuleStatus.pending;
    _statusCoordinator?.markPending(module,
        uploadCount: 1,
        message: '有$_label待上传',
        source: '目标页',
        scope: state.kind.code);
    _notify();
  }

  void _schedulePush() {
    _pushTimer?.cancel();
    if (!_autoSync ||
        !syncEnabled ||
        !_isForeground ||
        _disposed ||
        _state == null) {
      return;
    }
    _pushTimer = Timer(_syncDebounce, _requestAutoSync);
  }

  void _requestAutoSync() {
    if (!_autoSync ||
        !syncEnabled ||
        !_isForeground ||
        _disposed ||
        _state == null) {
      return;
    }
    if (_inFlight != null) {
      _autoSyncOwed = true;
      return;
    }
    unawaited(synchronize(source: '$_label自动同步'));
  }

  void _ensureRefreshTimer() {
    _refreshTimer?.cancel();
    if (_autoSync &&
        syncEnabled &&
        _isForeground &&
        !_disposed &&
        _state != null) {
      _refreshTimer =
          Timer.periodic(_autoRefreshInterval, (_) => _requestAutoSync());
    }
  }

  static bool _isBackgrounded(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isBackgrounded(state)) {
      unawaited(onAppBackgrounded());
    } else if (state == AppLifecycleState.resumed) {
      onAppResumed();
    }
  }

  Future<void> onAppBackgrounded() async {
    _isForeground = false;
    _stopTimers();
    if (!_autoSync || !syncEnabled || _disposed) return;
    final state = _state;
    await _writeQueue;
    if (state == null ||
        !state.writable ||
        !_isCurrent(state) ||
        !state.document.pendingSync) {
      return;
    }
    if (_inFlight != null) {
      _backgroundFlushState = state;
      return;
    }
    await synchronize(allowBackground: true, source: '切后台补同步');
  }

  void onAppResumed() {
    _isForeground = true;
    _backgroundFlushState = null;
    _ensureRefreshTimer();
    _requestAutoSync();
  }

  void _stopTimers() {
    _pushTimer?.cancel();
    _refreshTimer?.cancel();
    _pushTimer = null;
    _refreshTimer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimers();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_identitySubscription.cancel());
    super.dispose();
  }
}
