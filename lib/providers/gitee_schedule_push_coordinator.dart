import 'dart:async';

import '../models/diary_kind.dart';
import '../models/sync_center_state.dart';
import '../models/time_slot.dart';
import '../services/app_log_service.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_push.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_diff_message.dart';
import '../services/schedule_gitee_service.dart';
import '../services/schedule_sync_baseline.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_reporter.dart';

/// Gitee 日程推送队列与推送流程需要的宿主门禁与状态端口。
class GiteeSchedulePushEffects {
  const GiteeSchedulePushEffects({
    required this.isScheduleReady,
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.isDisposed,
    required this.identityMutationInProgress,
    required this.overwriteJournalCleanupPending,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.remoteViewTransitionInProgress,
    required this.remoteViewEnabled,
    required this.hasSelectedScheduleUser,
    required this.isAppForeground,
    required this.syncBlocked,
    required this.canContinue,
    required this.currentDateKey,
    required this.scheduleUserCode,
    required this.pendingGiteeDates,
    required this.markGiteePending,
    required this.clearGiteePending,
    required this.setSyncDirty,
    required this.setBackgroundFlushOwed,
    required this.reportPending,
    required this.markSlotsDirty,
    required this.invalidateTargetDate,
    required this.saveData,
    required this.notify,
    required this.reportSyncBegin,
    required this.reportSyncResult,
    required this.reportError,
    required this.debounce,
  });

  final bool Function() isScheduleReady;
  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final bool Function() isDisposed;
  final bool Function() identityMutationInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() hasSelectedScheduleUser;
  final bool Function() isAppForeground;
  final bool Function() syncBlocked;
  final bool Function(String userCode) canContinue;
  final String Function() currentDateKey;
  final String Function() scheduleUserCode;
  final Set<String> Function() pendingGiteeDates;
  final void Function(String dateKey) markGiteePending;
  final void Function(String dateKey) clearGiteePending;
  final void Function() setSyncDirty;
  final void Function(bool value) setBackgroundFlushOwed;
  final void Function(
    SyncModule module, {
    required int uploadCount,
    String? message,
    String source,
  }) reportPending;
  final void Function(String dateKey) markSlotsDirty;
  final void Function(String dateKey) invalidateTargetDate;
  final Future<bool> Function() saveData;
  final void Function() notify;
  final void Function(
    SyncModule module, {
    String? message,
    String? scope,
    String source,
  }) reportSyncBegin;
  final void Function(
    SyncModule module,
    SyncOperationResult result, {
    String? scope,
    String source,
  }) reportSyncResult;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final Duration debounce;
}

/// Gitee 日程的待推送队列与单日推送流程。
///
/// 队列状态（日期、修订号、身份归属、防抖定时器）由本类持有，门面用同名桥接
/// 给检查/拉取侧和身份切换复用；推送实现只依赖注入的服务与端口。
class GiteeSchedulePushCoordinator {
  GiteeSchedulePushCoordinator({
    required this.effects,
    required this.days,
    required this.reporter,
    required this.dependencies,
    required this.log,
  });

  final GiteeSchedulePushEffects effects;
  final ScheduleDayStore days;
  final ScheduleSyncReporter reporter;
  final ScheduleSyncDependencies dependencies;
  final AppLogService log;

  Timer? timer;
  bool syncing = false;
  final Set<String> pendingDates = {};
  final Map<String, int> revisions = {};
  final Map<String, Set<String>> owners = {};

  bool get hasPendingUpload => pendingDates.isNotEmpty;

  int get _pendingScheduleUploadCount => <String>{
        ...pendingDates,
        ...effects.pendingGiteeDates(),
      }.length;

  bool _canMarkPending() =>
      effects.isScheduleReady() &&
      !effects.overwriteJournalCleanupPending() &&
      !effects.overwriteInProgress() &&
      !effects.overwriteCleanupInProgress() &&
      !effects.remoteViewTransitionInProgress() &&
      !effects.remoteViewEnabled();

  /// 标记某日期需要同步（带防抖）。多日期编辑时保留所有待同步日期。
  void markPending([String? dateKey]) {
    if (!_canMarkPending()) return;
    final target = dateKey ?? effects.currentDateKey();
    pendingDates.add(target);
    revisions[target] = (revisions[target] ?? 0) + 1;
    effects.reportPending(
      SyncModule.schedule,
      uploadCount: _pendingScheduleUploadCount,
      message: '有日程修改待上传',
      source: '日程页',
    );
    timer?.cancel();
    timer = Timer(effects.debounce, () {
      timer = null;
      unawaited(flushPending());
    });
  }

  void retainPending(String dateKey) {
    pendingDates.add(dateKey);
    recordOwner(dateKey);
    effects.markGiteePending(dateKey);
    effects.setSyncDirty();
  }

  /// 返回是否真的处理了队列：false 表示被同步锁/未就绪挡下，仍需重试。
  Future<bool> flushPending() async {
    if (!effects.isScheduleReady()) return false;
    if (effects.overwriteJournalCleanupPending()) return false;
    if (pendingDates.isEmpty) return true;
    if (effects.syncBlocked()) {
      // 后台不重试：在后台反复排 100ms 定时器等于持续唤醒，
      // 挂起的修改留给轮询收尾或回到前台后的第一轮刷新补推。
      if (!effects.isAppForeground()) return false;
      timer = Timer(const Duration(milliseconds: 100), () {
        timer = null;
        unawaited(flushPending());
      });
      return false;
    }

    // 真的要推了：切后台那次"欠账"可以销掉。
    effects.setBackgroundFlushOwed(false);
    final targets = List<String>.from(pendingDates);
    for (final target in targets) {
      await syncScheduleToGitee(dateKey: target);
    }
    return true;
  }

  /// 标记远端需要下载/本地需要上传，但不启动防抖定时器。
  void markPendingWithoutScheduling(String dateKey) {
    // 归属必须先记：这一天可能已经在共享队列里（属于别的身份），
    // 但当前身份同样欠着它——比如远端文件被删时也要能自动重建。
    recordOwner(dateKey);
    // PendingSyncState.giteeDates 是不可变视图，必须走 markGitee。
    if (effects.pendingGiteeDates().contains(dateKey)) return;
    effects.markGiteePending(dateKey);
    effects.setSyncDirty();
  }

  /// 记下这个待同步日期属于哪个身份。
  void recordOwner(String dateKey) {
    if (!effects.hasSelectedScheduleUser()) return;
    final ownerSet = owners.putIfAbsent(dateKey, () => <String>{});
    if (!ownerSet.add(effects.scheduleUserCode())) return;
    effects.setSyncDirty();
  }

  ({bool removed, bool empty}) releaseOwner(
    String dateKey,
    String userCode,
  ) {
    final ownerSet = owners[dateKey];
    if (ownerSet == null) return (removed: false, empty: true);
    final removed = ownerSet.remove(userCode);
    if (ownerSet.isEmpty) owners.remove(dateKey);
    return (removed: removed, empty: ownerSet.isEmpty);
  }

  void clearPendingWithoutScheduling(
    String dateKey, {
    String? userCode,
  }) {
    final release = releaseOwner(dateKey, userCode ?? effects.scheduleUserCode());
    var changed = pendingDates.remove(dateKey) || release.removed;
    if (release.empty && effects.pendingGiteeDates().contains(dateKey)) {
      effects.clearGiteePending(dateKey);
      changed = true;
    }
    if (changed) effects.setSyncDirty();
  }

  /// 清除某天在 [userCode] 下的待推送状态；仍有其它身份欠着时保留在队列里。
  void clearPendingForDate([String? dateKey, String? userCode]) {
    if (!effects.isScheduleReady() ||
        effects.overwriteCleanupInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return;
    }
    final key = dateKey ?? effects.currentDateKey();
    final release = releaseOwner(key, userCode ?? effects.scheduleUserCode());
    var changed = release.removed;
    if (release.empty && effects.pendingGiteeDates().contains(key)) {
      effects.clearGiteePending(key);
      changed = true;
    }
    if (!changed) return;
    effects.setSyncDirty();
    effects.notify();
    unawaited(effects.saveData());
  }

  Future<void> syncScheduleToGitee({String? dateKey}) async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress()) {
      return;
    }
    if (effects.remoteViewEnabled()) {
      // 远程视图下本地是对方数据，禁止推送覆盖自己的文件
      reporter.addScheduleStatus('远程视图下不推送');
      return;
    }
    if (!effects.hasSelectedScheduleUser()) {
      reporter.addScheduleStatus('请先选择身份');
      return;
    }
    if (effects.overwriteInProgress() ||
        effects.remoteViewTransitionInProgress()) {
      return;
    }
    final effectiveDateKey = dateKey ?? effects.currentDateKey();
    final syncRevision = revisions[effectiveDateKey] ?? 0;
    final selectedUserCode = effects.scheduleUserCode();
    if (effects.syncBlocked()) return;
    syncing = true;
    effects.reportSyncBegin(
      SyncModule.schedule,
      message: '正在同步日程 $effectiveDateKey',
      scope: selectedUserCode,
      source: '日程页',
    );
    reporter.startProgress('正在同步日程 $effectiveDateKey', total: 1);
    try {
      final token = await dependencies.loadToken();
      if (!effects.canContinue(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        reporter.addScheduleStatus('未配置同步 Token');
        reporter.addStatus("未配置同步 Token");
        reporter.failProgress('同步失败：未配置同步 Token');
        effects.reportSyncResult(
          SyncModule.schedule,
          const SyncOperationResult.offline(
            '日程远端未连接，本地修改会保留',
            pendingUploadCount: 1,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
        return;
      }

      final slots = days.ensure(effectiveDateKey);

      reporter.addScheduleStatus('同步中...');
      reporter.setProgress(
        message: '正在同步日程 $effectiveDateKey',
        completed: 0,
        total: 1,
      );
      reporter.addStatus("SYNCING");
      final ok = await pushScheduleDay(
        effectiveDateKey,
        slots,
        userCode: selectedUserCode,
        token: token,
        expectedRevision: syncRevision,
      );
      if (!effects.canContinue(selectedUserCode)) return;
      if (ok) {
        reporter.addScheduleStatus('已同步');
        reporter.finishProgress(
          '日程同步完成：$effectiveDateKey',
          completed: 1,
          total: 1,
        );
        if ((revisions[effectiveDateKey] ?? 0) == syncRevision) {
          pendingDates.remove(effectiveDateKey);
          clearPendingForDate(effectiveDateKey, selectedUserCode);
        }
        reporter.addStatus("日程同步成功");
        effects.reportSyncResult(
          SyncModule.schedule,
          SyncOperationResult.success(
            message: '日程同步完成：$effectiveDateKey',
            pendingUploadCount: _pendingScheduleUploadCount,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
        unawaited(Future.delayed(const Duration(seconds: 3), () {
          reporter.addScheduleStatus('');
        }));
      } else {
        reporter.addScheduleStatus('同步失败');
        reporter.failProgress(
          '日程同步失败：$effectiveDateKey',
          completed: 0,
          total: 1,
        );
        reporter.addStatus("日程同步失败");
        effects.reportSyncResult(
          SyncModule.schedule,
          SyncOperationResult.failed(
            '日程同步失败：$effectiveDateKey',
            pendingUploadCount: 1,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
      }
    } catch (e, stackTrace) {
      reporter.addScheduleStatus('同步失败: $e');
      reporter.failProgress('日程同步失败：$e', completed: 0, total: 1);
      effects.reportError('日程同步失败', e, stackTrace);
      reporter.addStatus("日程同步失败: $e");
      effects.reportSyncResult(
        SyncModule.schedule,
        SyncOperationResult.failed(
          '日程同步失败：$e',
          pendingUploadCount: 1,
        ),
        scope: selectedUserCode,
        source: '日程页',
      );
    } finally {
      if (reporter.isProgressRunning) {
        reporter.failProgress('日程同步已取消', completed: 0, total: 1);
      }
      syncing = false;
      reporter.addStatus("IDLE");
    }
  }

  /// 推送单个日期：先拉取远端 → 槽位级"后写覆盖"合并 → 推送。
  Future<bool> pushScheduleDay(
    String dateKey,
    List<TimeSlot> slots, {
    String? userCode,
    String? token,
    int? expectedRevision,
  }) =>
      pushScheduleDayForUser(
        dateKey,
        slots,
        userCode: userCode ?? effects.scheduleUserCode(),
        token: token,
        expectedRevision: expectedRevision,
      );

  Future<bool> pushScheduleDayForUser(
    String dateKey,
    List<TimeSlot> slots, {
    required String userCode,
    String? token,
    int? expectedRevision,
  }) async {
    if (!effects.canContinue(userCode)) return false;
    final resolvedToken = token ?? await dependencies.loadToken();
    if (!effects.canContinue(userCode) ||
        resolvedToken == null ||
        resolvedToken.isEmpty) {
      return false;
    }

    final localEntries = ScheduleDayStore.encodeDay(slots);
    final userLabel = userCode == DiaryKind.g.code ? '乖乖' : '晶晶';

    // 1) 拉取远端
    final pullResult = await dependencies.pullDay(
      token: resolvedToken,
      dateKey: dateKey,
      userCode: userCode,
    );
    if (!effects.canContinue(userCode)) return false;
    if (!pullResult.success && !pullResult.notFound) {
      // 远端读不到（网络/限流/权限）时不能当成"远端为空"继续推送。
      reporter.addScheduleStatus('远端日程读取失败（$dateKey），已中止同步');
      log.warning(
        '日程推送中止：$dateKey 远端读取失败：${pullResult.error ?? '未知错误'}',
        source: 'schedule_sync',
      );
      return false;
    }
    final remoteContent = pullResult.success ? pullResult.content : null;
    final expectedSha = pullResult.success ? pullResult.sha : null;
    final remoteWasNotFound = pullResult.notFound;

    // 2) 合并与内容判定都交给计划器，这里只执行副作用。
    final plan = planScheduleDayPush(
      localEntries: localEntries,
      remoteContent: remoteContent,
    );
    switch (plan.failure) {
      case SchedulePushFailure.invalidRemote:
        reporter.addScheduleStatus(
          '远端日程数据异常（$dateKey）：${plan.error}，已中止同步',
        );
        log.warning(
          '日程推送中止：$dateKey 远端数据异常：${plan.error}',
          source: 'schedule_sync',
        );
        return false;
      case SchedulePushFailure.invalidMerged:
        reporter.addScheduleStatus(
          '合并结果数据异常（$dateKey）：${plan.error}，已中止同步',
        );
        log.warning(
          '日程推送中止：$dateKey 合并结果异常：${plan.error}',
          source: 'schedule_sync',
        );
        return false;
      case SchedulePushFailure.none:
        break;
    }
    final merged = plan.entries;

    // 3) 合并结果与远端一致时不上传，只把远端新内容写回本地。
    if (plan.action == SchedulePushAction.writeBackOnly) {
      final latestLocal = ScheduleDayStore.encodeDay(slots);
      final finalEntries = mergeScheduleSlots(
        localEntries: latestLocal,
        remoteEntries: merged,
      );
      if (!scheduleSlotsEquivalent(finalEntries, latestLocal)) {
        ScheduleDayStore.applyEntries(slots, finalEntries);
        effects.markSlotsDirty(dateKey);
        effects.invalidateTargetDate(dateKey);
        final saved = await effects.saveData();
        if (!effects.canContinue(userCode) || !saved) return false;
        effects.notify();
        log.info(
          '日程已同步到本地（远端内容较新，无需上传）：$dateKey',
          source: 'schedule_sync',
        );
      } else {
        log.info(
          '日程推送跳过：$dateKey 槽位内容与远端一致',
          source: 'schedule_sync',
        );
      }
      // 这次没有上传，但已经把远端版本读全了：记进基线。
      await recordScheduleBaselineForDate(
        userCode: userCode,
        dateKey: dateKey,
        remoteSha: expectedSha,
        revisionUnchanged: () =>
            expectedRevision == null ||
            (revisions[dateKey] ?? 0) == expectedRevision,
        serializeLocal: () => ScheduleDayStore.encodeDay(slots),
      );
      return true;
    }

    // 4) 生成差异描述（对比远端原内容与合并结果）
    final commitMessage = buildScheduleDiffMessage(
      userLabel: userLabel,
      dateKey: dateKey,
      oldContent: remoteContent,
      newEntries: merged,
    );

    // 5) 推送合并结果（正文已由计划器按新格式包装）
    final pushDay = dependencies.pushDay ?? ScheduleGiteeService.pushSchedule;
    final result = await pushDay(
      token: resolvedToken,
      dateKey: dateKey,
      userCode: userCode,
      content: plan.content!,
      commitMessage: commitMessage,
      expectedSha: expectedSha,
      expectNotFound: remoteWasNotFound,
    );
    if (!effects.canContinue(userCode)) return false;
    if (!result.success) {
      // 读到写之间远端被改过而被服务端拒绝时，保留待同步标记。
      log.warning(
        '日程推送失败：$dateKey ${result.error ?? '未知错误'}',
        source: 'schedule_sync',
      );
      return false;
    }

    // 6) 将合并结果写回本地（含远端更新的槽位），保证本地 == 远端。
    final latestLocal = ScheduleDayStore.encodeDay(slots);
    final finalEntries = mergeScheduleSlots(
      localEntries: latestLocal,
      remoteEntries: merged,
    );
    ScheduleDayStore.applyEntries(slots, finalEntries);
    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    final saved = await effects.saveData();
    if (!effects.canContinue(userCode) || !saved) return false;
    effects.notify();
    // 回写新 SHA：否则下一次后台轮询会因为"远端 SHA 变了"把刚推上去的这一天
    // 重新下载一遍。
    await recordScheduleBaselineForDate(
      userCode: userCode,
      dateKey: dateKey,
      remoteSha: result.sha,
      revisionUnchanged: () =>
          expectedRevision == null ||
          (revisions[dateKey] ?? 0) == expectedRevision,
      serializeLocal: () => ScheduleDayStore.encodeDay(slots),
    );
    return true;
  }
}
