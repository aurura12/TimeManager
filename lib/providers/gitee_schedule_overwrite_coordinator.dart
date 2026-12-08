import 'dart:async';

import '../models/time_slot.dart';
import '../services/app_log_service.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_overwrite.dart';
import '../services/schedule_overwrite_transaction.dart';
import '../services/schedule_sync_baseline.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_reporter.dart';

/// 覆盖拉取需要的宿主门禁、保存与状态端口。
class GiteeScheduleOverwriteEffects {
  const GiteeScheduleOverwriteEffects({
    required this.isDisposed,
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.initializationFailureMessage,
    required this.overwriteJournalCleanupPending,
    required this.remoteViewEnabled,
    required this.remoteViewTransitionInProgress,
    required this.hasSelectedScheduleUser,
    required this.identityMutationInProgress,
    required this.isScheduleIdentityReady,
    required this.scheduleGiteeSyncing,
    required this.scheduleSyncChecking,
    required this.allScheduleSyncing,
    required this.allSchedulePulling,
    required this.googleSyncing,
    required this.googlePullsInProgress,
    required this.scheduleUserCode,
    required this.slotsRevision,
    required this.setSlotsRevision,
    required this.setOverwriteCleanupInProgress,
    required this.incrementGoogleSyncGeneration,
    required this.cancelGiteeTimer,
    required this.cancelGoogleDebounce,
    required this.saveWithSnapshot,
    required this.saveData,
    required this.cancelSaveDebounce,
    required this.markSaveDeferred,
    required this.consumeSaveDeferred,
    required this.clearPendingState,
    required this.clearStatsCache,
    required this.journalPhaseObserver,
    required this.reportError,
    required this.notify,
  });

  final bool Function() isDisposed;
  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final String? Function() initializationFailureMessage;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() remoteViewEnabled;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() hasSelectedScheduleUser;
  final bool Function() identityMutationInProgress;
  final bool Function() isScheduleIdentityReady;
  final bool Function() scheduleGiteeSyncing;
  final bool Function() scheduleSyncChecking;
  final bool Function() allScheduleSyncing;
  final bool Function() allSchedulePulling;
  final bool Function() googleSyncing;
  final int Function() googlePullsInProgress;
  final String Function() scheduleUserCode;
  final int Function() slotsRevision;
  final void Function(int value) setSlotsRevision;
  final void Function(bool value) setOverwriteCleanupInProgress;
  final void Function() incrementGoogleSyncGeneration;
  final void Function() cancelGiteeTimer;
  final void Function() cancelGoogleDebounce;
  final Future<bool> Function(
    Map<String, List<TimeSlot>> dailySlots,
    Set<String> giteePendingDates,
    Set<String> googlePendingDates,
    bool Function() isStillValid,
  ) saveWithSnapshot;
  final Future<bool> Function() saveData;
  final bool Function() cancelSaveDebounce;
  final void Function() markSaveDeferred;
  final bool Function() consumeSaveDeferred;
  final void Function() clearPendingState;
  final void Function() clearStatsCache;
  final void Function(String phase)? journalPhaseObserver;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final void Function() notify;
}

/// 日程覆盖拉取：远端快照校验 → 事务落盘 → 发布内存 → 重建基线。
///
/// 事务锁、失败原因与合并拉取计数由本类持有；保存协调器、覆盖日志、定时器和
/// 内存状态清理经 [GiteeScheduleOverwriteEffects] 请求宿主完成。
class GiteeScheduleOverwriteCoordinator {
  GiteeScheduleOverwriteCoordinator({
    required this.effects,
    required this.days,
    required this.reporter,
    required this.log,
    required this.dependencies,
    required this.journal,
  });

  final GiteeScheduleOverwriteEffects effects;
  final ScheduleDayStore days;
  final ScheduleSyncReporter reporter;
  final AppLogService log;
  final ScheduleSyncDependencies dependencies;
  final ScheduleOverwriteTransaction journal;

  bool overwriteInProgress = false;
  String? lastFailure;
  int mergePullsInProgress = 0;
  int pullRevision = 0;

  Future<bool> _rejectOverwrite(String message) async {
    if (effects.isDisposed()) return false;
    lastFailure = message;
    log.warning(message, source: 'schedule_sync');
    reporter.addScheduleStatus(message);
    reporter.addStatus(message);
    final current = reporter.progress;
    if (current == null || current.isFinished || current.isError) {
      reporter.failProgress(message);
    }
    reporter.addScheduleStatus('');
    return false;
  }

  Future<bool> overwriteAllSchedulesFromGitee() async {
    if (effects.isDisposed()) return false;
    lastFailure = null;
    if (!effects.initialLoadFinished()) {
      return _rejectOverwrite('覆盖拉取未开始：本地日程仍在加载');
    }
    if (!effects.scheduleUserLoadFinished()) {
      return _rejectOverwrite('覆盖拉取未开始：日程身份仍在加载');
    }
    if (effects.initializationFailed()) {
      return _rejectOverwrite(
        effects.initializationFailureMessage() ?? '覆盖拉取未开始：本地日程恢复失败',
      );
    }
    if (effects.overwriteJournalCleanupPending()) {
      return _rejectOverwrite('覆盖拉取未开始：上一次提交清理尚未完成');
    }
    if (effects.remoteViewEnabled()) {
      return _rejectOverwrite('覆盖拉取未开始：当前正在查看对方日程');
    }
    if (effects.remoteViewTransitionInProgress()) {
      return _rejectOverwrite('覆盖拉取未开始：远程视图切换进行中');
    }
    if (!effects.hasSelectedScheduleUser()) {
      return _rejectOverwrite('覆盖拉取未开始：请先选择身份');
    }
    if (effects.identityMutationInProgress()) {
      return _rejectOverwrite('覆盖拉取未开始：身份切换进行中');
    }
    if (overwriteInProgress ||
        effects.scheduleGiteeSyncing() ||
        effects.scheduleSyncChecking() ||
        effects.allScheduleSyncing() ||
        effects.allSchedulePulling() ||
        effects.googleSyncing() ||
        mergePullsInProgress > 0 ||
        effects.googlePullsInProgress() > 0) {
      return _rejectOverwrite('覆盖拉取未开始：已有日程同步任务');
    }

    final selectedUserCode = effects.scheduleUserCode();
    overwriteInProgress = true;
    // 覆盖成功后时间块已落盘；失败时仍须保存覆盖前尚未落盘的编辑。
    if (effects.cancelSaveDebounce()) effects.markSaveDeferred();
    log.info('覆盖拉取开始（身份 $selectedUserCode）', source: 'schedule_sync');
    reporter.startProgress('覆盖拉取：准备读取远端文件');
    effects.incrementGoogleSyncGeneration();
    effects.cancelGiteeTimer();
    effects.cancelGoogleDebounce();
    final startSlotsRevision = effects.slotsRevision();

    bool stillValid() =>
        effects.isScheduleIdentityReady() &&
        !effects.initializationFailed() &&
        !effects.overwriteJournalCleanupPending() &&
        !effects.identityMutationInProgress() &&
        !effects.remoteViewTransitionInProgress() &&
        effects.hasSelectedScheduleUser() &&
        effects.scheduleUserCode() == selectedUserCode;

    var succeeded = false;
    try {
      reporter.addScheduleStatus('覆盖拉取中...');
      final token = await dependencies.loadToken();
      if (!stillValid() || token == null || token.isEmpty) {
        lastFailure = '覆盖拉取未开始或失败，请稍后重试';
        log.warning('覆盖拉取失败：未配置同步 Token', source: 'schedule_sync');
        reporter.failProgress('覆盖拉取失败：未配置同步 Token');
        return false;
      }

      reporter.setProgress(
        message: '覆盖拉取：正在读取远端文件列表',
        completed: 0,
        total: 0,
      );
      final listResult = await dependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!stillValid() || !listResult.success) {
        final message = listResult.error ?? '读取远端日程列表失败';
        log.warning('覆盖拉取失败：$message', source: 'schedule_sync');
        reporter.failProgress('覆盖拉取失败：$message');
        return false;
      }

      final canonicalPaths = listResult.pathShaMap.keys.where((path) {
        return ScheduleOverwriteSnapshot.isCanonicalSchedulePath(
          path,
          userCode: selectedUserCode,
        );
      }).toList()
        ..sort();

      log.info(
        '覆盖拉取远端文件列表完成：${canonicalPaths.length} 个文件',
        source: 'schedule_sync',
      );
      reporter.setProgress(
        message: '覆盖拉取：准备拉取 ${canonicalPaths.length} 天日程',
        completed: 0,
        total: canonicalPaths.length,
      );

      final contentsByPath = <String, String>{};
      for (var index = 0; index < canonicalPaths.length; index++) {
        final path = canonicalPaths[index];
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          path,
          userCode: selectedUserCode,
        );
        if (dateKey == null) continue;
        if (!stillValid()) return false;
        reporter.setProgress(
          message: '覆盖拉取：正在拉取日程 ${index + 1}/${canonicalPaths.length}',
          completed: index,
          total: canonicalPaths.length,
        );
        final pullResult = await dependencies.pullDay(
          token: token,
          dateKey: dateKey,
          userCode: selectedUserCode,
        );
        if (!stillValid() ||
            !pullResult.success ||
            pullResult.content == null ||
            pullResult.content!.trim().isEmpty ||
            pullResult.sha == null ||
            pullResult.sha != listResult.pathShaMap[path]) {
          final reason = pullResult.error ??
              (pullResult.sha != listResult.pathShaMap[path]
                  ? '远端文件版本发生变化'
                  : '远端文件内容无效');
          log.warning('覆盖拉取失败：$dateKey，$reason', source: 'schedule_sync');
          reporter.failProgress(
            '覆盖拉取失败：第 ${index + 1}/${canonicalPaths.length} 天，$reason',
            completed: index,
            total: canonicalPaths.length,
          );
          return false;
        }
        contentsByPath[path] = pullResult.content!;
        log.info(
          '覆盖拉取远端日程成功：$dateKey（${index + 1}/${canonicalPaths.length}）',
          source: 'schedule_sync',
        );
        reporter.setProgress(
          message: '覆盖拉取：已拉取日程 ${index + 1}/${canonicalPaths.length}',
          completed: index + 1,
          total: canonicalPaths.length,
        );
      }

      reporter.setProgress(
        message: '覆盖拉取：正在校验远端日程快照',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      final snapshot = ScheduleOverwriteSnapshot.fromRemoteFiles(
        userCode: selectedUserCode,
        contentsByPath: contentsByPath,
      );
      if (!snapshot.isValid) {
        log.warning('覆盖拉取失败：远端日程快照校验失败', source: 'schedule_sync');
        reporter.failProgress(
          '覆盖拉取失败：远端日程快照校验失败',
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }

      if (!stillValid() || effects.slotsRevision() != startSlotsRevision) {
        return false;
      }

      final nextDailySlots = <String, List<TimeSlot>>{};
      for (final entry in snapshot.entriesByDate.entries) {
        final daySlots = ScheduleDayStore.emptyDay();
        ScheduleDayStore.applyEntries(daySlots, entry.value);
        nextDailySlots[entry.key] = daySlots;
      }

      reporter.setProgress(
        message: '覆盖拉取：正在保存到本地',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      // 持久化先于内存提交。SharedPreferences 的 set* 会返回 false，
      // 因此这里失败时尚未碰触 slots、撤销栈或待同步状态。
      final persisted = await effects.saveWithSnapshot(
        nextDailySlots,
        const {},
        const {},
        () => stillValid() && effects.slotsRevision() == startSlotsRevision,
      );
      // _saveData may have waited behind an earlier save. The state that made
      // this snapshot valid must be checked again after its final async write.
      if (!persisted ||
          !stillValid() ||
          effects.slotsRevision() != startSlotsRevision) {
        if (persisted) await journal.rollbackCommitted();
        reporter.failProgress(
          '覆盖拉取失败：本地保存未完成',
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }

      // The committed journal is still present. Give the final identity /
      // revision guard one last observable phase before publishing memory.
      try {
        effects.journalPhaseObserver?.call('before_remove');
      } catch (e, stackTrace) {
        effects.reportError('覆盖快照提交阶段失败', e, stackTrace);
        await journal.rollbackCommitted();
        return false;
      }
      if (!stillValid() || effects.slotsRevision() != startSlotsRevision) {
        await journal.rollbackCommitted();
        return false;
      }

      // Cleanup is part of the overwrite transaction. Set its lock before
      // publishing memory so synchronous listeners cannot start a mutation.
      effects.setOverwriteCleanupInProgress(true);
      days.replaceAll(nextDailySlots);
      effects.clearPendingState();
      // 快照已一次性持久化；状态保持为干净，避免后续保存覆写它。
      effects.setSlotsRevision(effects.slotsRevision() + 1);
      effects.clearStatsCache();
      effects.notify();
      // 覆盖后本地 == 远端，重建同步基线，免得下一轮轮询又把这些天重新下载一遍。
      await rebuildScheduleBaselineAfterOverwrite(
        userCode: selectedUserCode,
        pathShaMap: listResult.pathShaMap,
        localEntriesByDate: days.encodedDays(),
      );
      if (effects.isDisposed()) return false;
      // Removal is cleanup only. If the platform reports a failed/ambiguous
      // remove, finalize deliberately retains the committed journal.
      final committedSlotsRevision = effects.slotsRevision();
      bool finalized;
      try {
        finalized = await journal.finalize(
          isStillValid: () =>
              stillValid() && effects.slotsRevision() == committedSlotsRevision,
        );
      } finally {
        effects.setOverwriteCleanupInProgress(false);
      }
      if (effects.isDisposed()) return false;
      if (!finalized) {
        lastFailure = effects.overwriteJournalCleanupPending()
            ? '覆盖拉取已写入，但提交日志清理未完成，请稍后重试'
            : '覆盖拉取提交后状态发生变化，请重新确认';
        reporter.failProgress(
          lastFailure!,
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }
      succeeded = true;
      reporter.addScheduleStatus('覆盖拉取完成');
      log.info(
        '覆盖拉取完成：${canonicalPaths.length}/${canonicalPaths.length} 天',
        source: 'schedule_sync',
      );
      reporter.finishProgress(
        '覆盖拉取完成',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      return true;
    } catch (e, stackTrace) {
      effects.reportError('覆盖拉取失败', e, stackTrace);
      reporter.failProgress('覆盖拉取失败：$e');
      lastFailure = '覆盖拉取未开始或失败，请稍后重试';
      return false;
    } finally {
      if (overwriteInProgress) {
        overwriteInProgress = false;
        effects.setOverwriteCleanupInProgress(false);
        final shouldFlush = effects.consumeSaveDeferred();
        if (!effects.isDisposed() && shouldFlush && !effects.initializationFailed()) {
          unawaited(effects.saveData());
        }
      }
      if (!effects.isDisposed() && !succeeded) {
        lastFailure ??= '覆盖拉取未开始或失败，请稍后重试';
        if (!reporter.isProgressRunning) {
          reporter.failProgress(lastFailure!);
        }
        reporter.addScheduleStatus('覆盖拉取失败');
      }
      if (!effects.isDisposed()) reporter.addScheduleStatus('');
    }
  }
}
