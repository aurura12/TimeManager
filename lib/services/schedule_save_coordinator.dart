import 'dart:async';

/// 一次保存请求的调度参数：只描述「怎么调度」，不携带任何业务数据。
///
/// 业务负载（快照、保存模式等）由调用方在 [ScheduleSaveCoordinator.save] 的
/// `perform` 闭包里捕获，协调器因此不认识 Provider、快照模型或写入计划。
class ScheduleSaveRequest {
  const ScheduleSaveRequest({
    this.hasSnapshot = false,
    this.isRemoteViewTransition = false,
    this.remoteViewTransitionEpoch,
  });

  /// 显式整包快照写入（覆盖拉取用）。
  final bool hasSnapshot;

  /// 远程视图切换触发的保存，有效性由 epoch 决定。
  final bool isRemoteViewTransition;
  final int? remoteViewTransitionEpoch;

  /// 覆盖事务只拦普通增量保存；整包快照与远程视图切换有各自的写入路径。
  bool get skipsOverwriteGuard => hasSnapshot || isRemoteViewTransition;
}

/// 日程保存的调度协调器：防抖、串行化、请求版本、覆盖期间的欠账、失败横幅。
///
/// 只依赖注入的回调与 dart:async，不持有任何业务状态。Provider 保留公开
/// 签名并一行委托；真正构造保存计划并写盘的 `_saveDataImpl` 仍留在门面。
class ScheduleSaveCoordinator {
  ScheduleSaveCoordinator({
    required this.debounce,
    required this.isReady,
    required this.isPersistenceBlocked,
    required this.isAppForeground,
    required this.isOverwriteInProgress,
    required this.isDisposed,
    required this.canContinueRemoteView,
    required this.prepareOverwrite,
    required this.shouldReportFailure,
    required this.onFailureStateChanged,
    required this.onError,
    this.saveDataOverride,
  });

  final Duration debounce;
  final bool Function() isReady;
  final bool Function() isPersistenceBlocked;
  final bool Function() isAppForeground;
  final bool Function() isOverwriteInProgress;
  final bool Function() isDisposed;
  final bool Function(int epoch) canContinueRemoteView;
  final Future<bool> Function() prepareOverwrite;

  /// 只有确实会影响用户的落盘失败才值得置位（初始化失败、身份切换、
  /// 覆盖事务中的 false 是既定状态，不算写盘失败）。
  final bool Function() shouldReportFailure;
  final void Function() onFailureStateChanged;
  final void Function(Object error, StackTrace stackTrace) onError;
  final Future<bool> Function()? saveDataOverride;

  static const String _failureText = '本地数据保存失败，最近的修改可能丢失';

  Timer? _localSaveTimer;
  Future<bool>? _ongoingSave;
  int _saveRequestRevision = 0;
  bool _deferredScheduleSaveRequested = false;
  bool _localSaveFailed = false;
  String? _localSaveFailureMessage;

  /// 身份切换 / 备份导入前用它判断「还有未落盘的编辑」。
  bool get hasPendingWork => _localSaveTimer != null || _ongoingSave != null;

  bool get hasFailure => _localSaveFailed;
  String? get failureMessage => _localSaveFailureMessage;

  /// 写入期间的脏标记清理只认拍快照时的版本，后来的请求不能替它清标记。
  bool isRequestCurrent(int revision) => _saveRequestRevision == revision;

  /// 取消防抖；返回取消前是否真的有一次待写编辑。
  bool cancelDebounce() {
    final timer = _localSaveTimer;
    if (timer == null) return false;
    timer.cancel();
    _localSaveTimer = null;
    return true;
  }

  /// 覆盖事务进行中到来的保存意图先记账，事务结束后补一次。
  void markDeferred() => _deferredScheduleSaveRequested = true;

  bool consumeDeferred() {
    final pending = _deferredScheduleSaveRequested;
    _deferredScheduleSaveRequested = false;
    return pending;
  }

  void dispose() => cancelDebounce();

  /// 编辑后的防抖入口：前台按 debounce 合并，后台/零防抖立即写。
  void scheduleDataSave({required Future<bool> Function() saveData}) {
    if (!isReady() || isPersistenceBlocked()) return;
    if (isOverwriteInProgress()) {
      markDeferred();
      return;
    }
    // 防抖期间也产生了新保存意图：旧保存不能清掉新增日期的同步队列等脏标记。
    _saveRequestRevision++;
    cancelDebounce();
    if (!isAppForeground() || debounce == Duration.zero) {
      unawaited(saveData());
      return;
    }
    _localSaveTimer = Timer(debounce, () {
      _localSaveTimer = null;
      unawaited(saveData());
    });
  }

  /// 立即保存入口。所有需要等待落盘的调用都走这里，并一并写掉防抖欠账。
  Future<bool> save(
    ScheduleSaveRequest request, {
    required Future<bool> Function(int requestRevision) perform,
  }) async {
    cancelDebounce();

    bool canPersist() {
      if (request.isRemoteViewTransition) {
        final epoch = request.remoteViewTransitionEpoch;
        return epoch != null && canContinueRemoteView(epoch);
      }
      return !isPersistenceBlocked();
    }

    if (!isReady()) return false;
    if (!request.skipsOverwriteGuard && isOverwriteInProgress()) {
      markDeferred();
      return false;
    }
    if (!canPersist()) return false;
    if (!request.skipsOverwriteGuard && !await prepareOverwrite()) {
      return false;
    }
    if (!canPersist()) return false;

    if (saveDataOverride != null) {
      final saved = await saveDataOverride!();
      _applyOutcome(saved);
      return saved && canPersist();
    }

    final previous = _ongoingSave;
    final requestRevision = ++_saveRequestRevision;
    // 串行化保存：等待上一个保存完成后再启动本次，
    // 避免并发读写导致整包写回时互相覆盖丢数据。
    final pending = (previous ?? Future<bool>.value(true))
        .catchError((_) => false) // 上一个保存失败不阻断本次
        .then((_) => perform(requestRevision));
    _ongoingSave = pending;
    try {
      final saved = await pending;
      _applyOutcome(saved);
      return saved;
    } catch (e, stackTrace) {
      onError(e, stackTrace);
      if (shouldReportFailure()) markLocalSaveFailed();
      return false;
    } finally {
      if (_ongoingSave == pending) _ongoingSave = null;
    }
  }

  void _applyOutcome(bool saved) {
    if (saved) {
      clearLocalSaveFailure();
    } else if (shouldReportFailure()) {
      markLocalSaveFailed();
    }
  }

  void markLocalSaveFailed() {
    if (isDisposed()) return;
    final wasFailed = _localSaveFailed;
    _localSaveFailed = true;
    _localSaveFailureMessage = _failureText;
    if (!wasFailed) onFailureStateChanged();
  }

  void clearLocalSaveFailure() {
    if (isDisposed() || !_localSaveFailed) return;
    _localSaveFailed = false;
    _localSaveFailureMessage = null;
    onFailureStateChanged();
  }
}
