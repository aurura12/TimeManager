import 'dart:async';

import '../models/sync_center_state.dart';

/// 同步入口编排需要的宿主门禁与动作。
///
/// 协调器只决定「什么时候同步哪个模块、什么顺序」，真正的同步实现留在门面，
/// 通过这里注入；所有跨关注点状态都经闭包读写，协调器不认识 TimeProvider。
class ScheduleSyncEffects {
  const ScheduleSyncEffects({
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.initializationFailureMessage,
    required this.isDisposed,
    required this.identityMutationInProgress,
    required this.remoteViewTransitionInProgress,
    required this.remoteViewEnabled,
    required this.hasScheduleSyncInFlight,
    required this.overwriteJournalCleanupPending,
    required this.hasSelectedScheduleUser,
    required this.googleCalendarSyncEnabled,
    required this.googleSignedIn,
    required this.isDesktop,
    required this.currentDateKey,
    required this.scheduleUserCode,
    required this.pendingGoogleDates,
    required this.giteeDatesForSync,
    required this.hasPendingCategories,
    required this.hasPendingTargets,
    required this.appForeground,
    required this.setAppForeground,
    required this.backgroundFlushOwed,
    required this.setBackgroundFlushOwed,
    required this.autoRefreshInFlight,
    required this.stopAutoRefreshTimer,
    required this.ensureAutoRefreshTimer,
    required this.advanceToTodayIfNeeded,
    required this.refreshHomeWidget,
    required this.refreshSchedulesFromRemote,
    required this.pullCategories,
    required this.requeueFeishuRetries,
    required this.saveData,
    required this.flushPendingGitee,
    required this.cancelScheduleGiteeTimer,
    required this.cancelCategoriesGiteeTimer,
    required this.cancelTargetsGiteeTimer,
    required this.cancelGoogleDebounce,
    required this.syncAllSchedules,
    required this.syncCategories,
    required this.pullCategoriesResult,
    required this.syncTargets,
    required this.pullTargets,
    required this.syncScheduleDay,
    required this.syncAllPendingGoogle,
    required this.syncGoogle,
    required this.addCenterOwned,
    required this.removeCenterOwned,
    required this.addStatus,
    required this.setTargetsPending,
    required this.setTargetsUserCode,
    required this.reportError,
  });

  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final String? Function() initializationFailureMessage;
  final bool Function() isDisposed;
  final bool Function() identityMutationInProgress;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() hasScheduleSyncInFlight;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() hasSelectedScheduleUser;
  final bool Function() googleCalendarSyncEnabled;
  final bool Function() googleSignedIn;
  final bool Function() isDesktop;
  final String Function() currentDateKey;
  final String Function() scheduleUserCode;
  final Set<String> Function() pendingGoogleDates;
  final Iterable<String> Function(String currentKey) giteeDatesForSync;
  final bool Function() hasPendingCategories;
  final bool Function() hasPendingTargets;
  final bool Function() appForeground;
  final void Function(bool) setAppForeground;
  final bool Function() backgroundFlushOwed;
  final void Function(bool) setBackgroundFlushOwed;
  final Future<bool>? Function() autoRefreshInFlight;
  final void Function() stopAutoRefreshTimer;
  final void Function() ensureAutoRefreshTimer;
  final bool Function() advanceToTodayIfNeeded;
  final Future<void> Function() refreshHomeWidget;
  final Future<void> Function() refreshSchedulesFromRemote;
  final Future<void> Function({bool force}) pullCategories;
  final void Function() requeueFeishuRetries;
  final Future<bool> Function() saveData;
  final Future<bool> Function() flushPendingGitee;
  final void Function() cancelScheduleGiteeTimer;
  final void Function() cancelCategoriesGiteeTimer;
  final void Function() cancelTargetsGiteeTimer;
  final void Function() cancelGoogleDebounce;
  final Future<SyncOperationResult?> Function() syncAllSchedules;
  final Future<SyncOperationResult?> Function() syncCategories;
  final Future<SyncOperationResult?> Function({bool force})
      pullCategoriesResult;
  final Future<SyncOperationResult> Function() syncTargets;
  final Future<SyncOperationResult> Function() pullTargets;
  final Future<void> Function({String? dateKey}) syncScheduleDay;
  final Future<SyncOperationResult?> Function() syncAllPendingGoogle;
  final Future<SyncOperationResult?> Function() syncGoogle;
  final void Function(SyncModule) addCenterOwned;
  final void Function(SyncModule) removeCenterOwned;
  final void Function(String) addStatus;
  final void Function() setTargetsPending;
  final void Function(String) setTargetsUserCode;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
}

/// 同步入口编排：同步中心按模块分发、全量同步、前后台切换时的补推顺序。
///
/// 具体实现（Gitee/Google/飞书的拉取与合并）仍由宿主持有，本协调器只负责门禁、
/// 顺序与结果归一化，因此这些流程可以脱离页面状态单独测试。
class ScheduleSyncCoordinator {
  ScheduleSyncCoordinator(this.effects) {
    lifecycle = AppLifecycleSyncCoordinator(owner: this);
  }

  late final AppLifecycleSyncCoordinator lifecycle;

  final ScheduleSyncEffects effects;

  bool get _baseReady =>
      effects.initialLoadFinished() && effects.scheduleUserLoadFinished();

  bool _transitionBlocked() =>
      effects.remoteViewTransitionInProgress() || effects.remoteViewEnabled();

  Future<SyncOperationResult> syncModuleForCenter(SyncModule module) async {
    effects.addCenterOwned(module);
    try {
      return await _syncModule(module);
    } finally {
      effects.removeCenterOwned(module);
    }
  }

  Future<SyncOperationResult> _syncModule(SyncModule module) async {
    if (!_baseReady) {
      return const SyncOperationResult.offline('本地同步状态仍在准备，请稍后重试');
    }
    if (effects.initializationFailed()) {
      return SyncOperationResult.offline(
        effects.initializationFailureMessage() ?? '本地数据未准备好，暂时无法同步',
      );
    }
    if (effects.isDisposed()) {
      return const SyncOperationResult.failed('同步服务已结束，请重新打开应用');
    }
    if (module == SyncModule.googleCalendar &&
        !effects.googleCalendarSyncEnabled()) {
      return const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (module == SyncModule.googleCalendar && !effects.googleSignedIn()) {
      return const SyncOperationResult.offline(
        'Google 日历尚未连接，联网并重新连接后再试',
      );
    }
    if (module == SyncModule.schedule && effects.remoteViewEnabled()) {
      return const SyncOperationResult.skipped('远程视图下不推送');
    }
    if (!effects.hasSelectedScheduleUser()) {
      return const SyncOperationResult.offline('请先在“我的”中选择身份后再同步');
    }
    if (effects.hasScheduleSyncInFlight()) {
      return const SyncOperationResult.busy('已有同步任务正在进行，请稍后再试');
    }

    try {
      switch (module) {
        case SyncModule.schedule:
          effects.cancelScheduleGiteeTimer();
          return await effects.syncAllSchedules() ??
              const SyncOperationResult.skipped('日程同步未执行，请稍后重试');
        case SyncModule.categories:
          effects.cancelCategoriesGiteeTimer();
          if (effects.hasPendingCategories()) {
            return await effects.syncCategories() ??
                const SyncOperationResult.skipped('分类同步未执行，请稍后重试');
          }
          final result = await effects.pullCategoriesResult(force: true);
          if (result == null) {
            return const SyncOperationResult.skipped('分类同步未执行，请稍后重试');
          }
          if (result.succeeded && effects.hasPendingCategories()) {
            return const SyncOperationResult.pending(
              '分类已拉取，但仍有修复内容待上传',
              pendingUploadCount: 1,
            );
          }
          return result;
        case SyncModule.targets:
          final hadPending = effects.hasPendingTargets();
          effects.cancelTargetsGiteeTimer();
          if (hadPending) {
            // 目标待上传标记此前只存在内存中。若应用在防抖或失败后重启，
            // 真实待处理事实来自状态中心；把它恢复为本次写入队列，确保
            // “全部重试”不会只拉取而不上传。
            effects.setTargetsPending();
            effects.setTargetsUserCode(effects.scheduleUserCode());
            return await effects.syncTargets();
          }
          return await effects.pullTargets();
        case SyncModule.diary:
        case SyncModule.wakeUp:
        case SyncModule.indulgence:
        case SyncModule.travel:
        case SyncModule.checkIn:
          return const SyncOperationResult.failed('该模块由同步中心服务处理');
        case SyncModule.googleCalendar:
          if (effects.pendingGoogleDates().isNotEmpty) {
            return await effects.syncAllPendingGoogle() ??
                const SyncOperationResult.skipped(
                  'Google 日历同步未执行，请稍后重试',
                );
          }
          return await effects.syncGoogle() ??
              const SyncOperationResult.skipped(
                'Google 日历同步未执行，请稍后重试',
              );
      }
    } catch (e, stackTrace) {
      effects.reportError('同步中心${module.label}同步失败', e, stackTrace);
      return SyncOperationResult.failed('同步失败：$e');
    }
  }

  Future<void> syncAll() async {
    if (!_baseReady ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        _transitionBlocked()) {
      return;
    }
    await effects.pullCategories(force: true);
    if (effects.isDisposed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        _transitionBlocked()) {
      return;
    }
    if (effects.isDesktop()) {
      effects.cancelScheduleGiteeTimer();
      await effects.syncAllSchedules();
      return;
    }
    // 保持当天优先，随后处理其他待同步日期。
    effects.cancelScheduleGiteeTimer();
    final currentKey = effects.currentDateKey();
    // 保持当天优先，随后处理其他待同步日期。
    for (final dateKey in effects.giteeDatesForSync(currentKey)) {
      if (effects.initializationFailed() ||
          effects.overwriteJournalCleanupPending() ||
          _transitionBlocked()) {
        return;
      }
      await effects.syncScheduleDay(dateKey: dateKey);
    }
    // 若开启了 Google 日历同步则同步所有 Google 待同步日期。
    if (effects.googleCalendarSyncEnabled()) {
      await effects.syncAllPendingGoogle();
    }
  }
}


/// 前后台切换时的补推与触发。
///
/// 只做生命周期入口，模块分发见 [ScheduleSyncCoordinator]。
class AppLifecycleSyncCoordinator {
  AppLifecycleSyncCoordinator({required this.owner});

  final ScheduleSyncCoordinator owner;

  Future<void> onAppBackgrounded() async {
    // 停轮询必须放在守卫之前：切后台时若正处于远程视图或提交清理中，
    // 提前返回会让定时器继续唤醒，等于没有后台停止。
    owner.effects.setAppForeground(false);
    owner.effects.stopAutoRefreshTimer();
    if (!owner.effects.initialLoadFinished() ||
        !owner.effects.scheduleUserLoadFinished() ||
        owner.effects.initializationFailed() ||
        owner.effects.overwriteJournalCleanupPending() ||
        owner._transitionBlocked()) {
      return;
    }
    owner.effects.cancelGoogleDebounce();
    owner.effects.cancelScheduleGiteeTimer();
    // 本地保存先完成，不能让网络等待延长普通编辑的防抖窗口。
    await owner.effects.saveData();
    // 这次补推是有意的，必须真的执行：先等正在跑的轮询释放同步锁（最多 5 秒）。
    owner.effects.setBackgroundFlushOwed(true);
    final inFlight = owner.effects.autoRefreshInFlight();
    if (inFlight != null) {
      await inFlight.timeout(const Duration(seconds: 5), onTimeout: () => false);
    }
    if (await owner.effects.flushPendingGitee()) {
      owner.effects.setBackgroundFlushOwed(false);
    }
    if (owner.effects.initializationFailed() ||
        owner.effects.overwriteJournalCleanupPending()) {
      return;
    }
    await owner.effects.saveData();
  }

  /// 应用回到前台：先起自动刷新定时器并立即检查一次日程，再在冷却时间外刷新分类。
  /// 日程必须排在分类之前——同步在飞行标志包含分类同步，顺序反过来会被自己的守卫挡掉。
  Future<void> onAppResumed() async {
    // 先把前台标志置回来，否则下面的刷新会被自己的前台守卫挡掉。
    owner.effects.setAppForeground(true);
    if (!owner.effects.initialLoadFinished() ||
        !owner.effects.scheduleUserLoadFinished() ||
        owner.effects.initializationFailed() ||
        owner.effects.isDisposed()) {
      return;
    }
    // 后台过夜后回到前台：仍停留在“今天”的话直接推进到新的一天，
    // 后面的日程刷新才会落在正确的可见日期上。
    final advancedToToday = owner.effects.advanceToTodayIfNeeded();
    owner.effects.ensureAutoRefreshTimer();
    // 同一天回前台不会经过 goToDate，这里补一次刷新，让小组件的 now 线与
    // 「当前」跟上；跨日的刷新已由 goToDate 内部完成。
    if (!advancedToToday && !owner.effects.identityMutationInProgress()) {
      await owner.effects.refreshHomeWidget();
    }
    await owner.effects.refreshSchedulesFromRemote();
    if (owner.effects.isDisposed() || owner.effects.initializationFailed()) return;
    await owner.effects.pullCategories();
    // 切后台时被取消的飞书推送、以及上一轮失败待重试的日期，回前台补一次。
    // 放在日程拉取之后：这样补推用的是刚合并过的本地数据。
    owner.effects.requeueFeishuRetries();
  }

  /// 同步中心入口：结果由同步中心控制器统一上报，内部入口不再重复上报。
}
