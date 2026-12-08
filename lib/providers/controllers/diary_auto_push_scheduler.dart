import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/sync_center_state.dart';
import '../../services/diary_auto_sync_service.dart';
import '../../services/sync_status_coordinator.dart';

/// 日记页的「停止输入后自动上传」排期与同步状态上报。
///
/// 原来这几个定时器、在途标志和修订号散在页面的 State 里：任何一处忘了取消，
/// 页面销毁后还会装一个没人负责的定时器；判断「推上去了没有」也要同时看
/// 脏标记、修订号和当前上下文三个字段。收进来之后，页面只回答两个问题：
/// 用户是不是改了字（[markDirty] + [schedule]），以及冲突要不要刷新（回调）。
class DiaryAutoPushScheduler {
  DiaryAutoPushScheduler({
    required DiaryAutoSyncService autoSync,
    required SyncStatusCoordinator? statusCoordinator,
    required String Function() syncScope,
    required String Function() contextKey,
    required void Function() onConflictDetected,
    required VoidCallback onSynced,
    Duration delay = const Duration(seconds: 3),
  })  : _autoSync = autoSync,
        _statusCoordinator = statusCoordinator,
        _syncScope = syncScope,
        _contextKey = contextKey,
        _onConflictDetected = onConflictDetected,
        _onSynced = onSynced,
        _delay = delay;

  final DiaryAutoSyncService _autoSync;
  final SyncStatusCoordinator? _statusCoordinator;
  final String Function() _syncScope;
  final String Function() _contextKey;
  final void Function() _onConflictDetected;
  final VoidCallback _onSynced;
  final Duration _delay;

  Timer? _debounce;
  bool _running = false;
  bool _dirty = false;
  int _revision = 0;
  bool _disposed = false;

  /// 当前上下文是否还有未上传的修改。
  bool get isDirty => _dirty;

  void setDirty(bool value) => _dirty = value;

  /// 本地内容变了：置脏并递增修订号，作废在途推送的「已同步」判定。
  void markDirty() {
    _dirty = true;
    _revision++;
  }

  /// 上报「有草稿待上传」到同步中心。
  void markPending() {
    _statusCoordinator?.markPending(
      SyncModule.diary,
      uploadCount: 1,
      message: '有日记草稿待上传',
      source: '日记页',
      scope: _syncScope(),
    );
  }

  /// 上报一次同步结果。
  void report(SyncOperationResult result) {
    _statusCoordinator?.report(
      SyncModule.diary,
      result,
      scope: _syncScope(),
      source: '日记页',
    );
  }

  /// 上报「正在同步日记」。
  void begin() {
    _statusCoordinator?.begin(
      SyncModule.diary,
      scope: _syncScope(),
      source: '日记页',
      message: '正在同步日记',
    );
  }

  /// 停止输入后自动上传。日记的拉取本来就在进页面 / 切日时自动执行，
  /// 上传也用同一节奏，用户不需要再手动点同步。
  void schedule() {
    // 页面销毁后不再排新的上传：离开页面时的那次补推还在飞，它回来时
    // 可能发现「期间有新编辑」，不能再装一个没人取消的定时器。
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(_delay, () => unawaited(flush()));
  }

  /// 立即补推一次；并发触发时只保留一次在途任务（由 service 去重）。
  ///
  /// 只有「本次推送成功，且推送期间没有新编辑、也没有切到别的日期」才把
  /// 当前上下文标记为已同步，否则下一次编辑、切日或回前台还会重试。
  Future<void> flush() async {
    _debounce?.cancel();
    _debounce = null;
    if (_running || !_dirty) return;
    _running = true;
    final revision = _revision;
    final contextKey = _contextKey();
    try {
      final result = await _autoSync.flush(coordinator: _statusCoordinator);
      if (result == null) return;
      if (result.status == SyncModuleStatus.conflict) {
        // 批量同步覆盖多个日期，冲突不一定属于当前这一天：让页面补跑一次
        // 当前上下文的远端对比，把冲突记录到正确的日期上。
        _onConflictDetected();
        return;
      }
      if (!result.succeeded) return;
      if (revision != _revision || contextKey != _contextKey()) {
        schedule();
        return;
      }
      _dirty = false;
      _onSynced();
    } finally {
      _running = false;
    }
  }

  /// 取消尚未触发的排期（切日、切后台、离开页面时用）。
  void cancelScheduled() {
    _debounce?.cancel();
    _debounce = null;
  }

  void dispose() {
    _disposed = true;
    cancelScheduled();
  }
}
