import 'dart:async';

import '../models/time_slot.dart';
import '../services/app_log_service.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_pull.dart';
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
    required this.currentDateKey,
    required this.canContinueRemoteView,
    required this.markSlotsDirty,
    required this.markAllSlotsDirty,
    required this.invalidateTargetDate,
    required this.markFeishuPending,
    required this.storeRemoteViewCache,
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
  final String Function(DateTime? date) currentDateKey;
  final bool Function(String userCode, {bool allowRemoteViewTransition})
      canContinueRemoteView;
  final void Function(String dateKey) markSlotsDirty;
  final void Function() markAllSlotsDirty;
  final void Function(String dateKey) invalidateTargetDate;
  final void Function(String dateKey) markFeishuPending;
  final void Function(String code, String dateKey, List<Map<String, dynamic>> entries)
      storeRemoteViewCache;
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

  late final ScheduleDayPullCoordinator dayPull =
      ScheduleDayPullCoordinator(owner: this);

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

/// 单日 / 增量日程拉取：只负责拉取、合并与缓存，不参与覆盖事务。
///
/// 共享覆盖事务的互斥标记（overwriteInProgress / mergePullsInProgress /
/// pullRevision），因此持有覆盖协调器的引用，而不是复制一份状态。
class ScheduleDayPullCoordinator {
  ScheduleDayPullCoordinator({required this.owner});

  final GiteeScheduleOverwriteCoordinator owner;

  /// 拉取单日日程并与本地双向合并，返回是否成功。
  ///
  /// `changed` 表示本地内容是否真的被改动；`sha` 是正文实际对应的远端版本。
  Future<({bool success, bool changed, String? sha})> pullScheduleDay(
    String token,
    String dateKey, {
    required String userCode,
  }) async {
    final existing = owner.days[dateKey];
    final localEntries = existing == null
        ? const <Map<String, dynamic>>[]
        : ScheduleDayStore.encodeDay(existing);
    final result = await pullScheduleDayInto(
      dependencies: owner.dependencies,
      token: token,
      dateKey: dateKey,
      userCode: userCode,
      localEntries: localEntries,
      canContinue: () => owner.effects.canContinueRemoteView(userCode),
    );
    switch (result.failure) {
      case ScheduleDayPullFailure.cancelled:
        return (success: false, changed: false, sha: null);
      case ScheduleDayPullFailure.notFound:
        owner.log.warning('日程拉取无数据：$dateKey', source: 'schedule_sync');
        return (success: false, changed: false, sha: null);
      case ScheduleDayPullFailure.requestFailed:
        owner.log.warning(
          '日程拉取失败：$dateKey${result.error == null ? '' : '，${result.error}'}',
          source: 'schedule_sync',
        );
        return (success: false, changed: false, sha: null);
      case ScheduleDayPullFailure.invalidRemote:
        // 远端含非法记录（如 l:null 空标签）：拒绝应用到本地，单日失败不中断整体。
        owner.log.warning(
          '日程拉取拒绝：$dateKey 远端数据异常：${result.error}',
          source: 'schedule_sync',
        );
        return (success: false, changed: false, sha: null);
      case ScheduleDayPullFailure.none:
        break;
    }

    // 拉取成功后才建当天槽位表，失败时不在内存里留下空日期。
    final daySlots = owner.days.ensure(dateKey);
    ScheduleDayStore.applyEntries(daySlots, result.mergedEntries);
    // 远端只是重新提交了等价内容时：不标脏、不落盘、不通知、不写日志。
    if (!result.changed) {
      return (success: true, changed: false, sha: result.sha);
    }
    owner.effects.markSlotsDirty(dateKey);
    owner.effects.invalidateTargetDate(dateKey);
    owner.effects.markFeishuPending(dateKey);
    owner.log.info(
      '日程拉取成功：$dateKey（远端 ${result.remoteEntryCount} 条，合并后 ${result.mergedEntries.length} 条）',
      source: 'schedule_sync',
    );
    return (success: true, changed: true, sha: result.sha);
  }

  Future<bool> pullScheduleFromGitee({
    String? userCode,
    DateTime? date,
    int? requestRevision,
    bool allowRemoteViewTransition = false,
    bool showProgress = true,
  }) async {
    if (!owner.effects.initialLoadFinished() ||
        !owner.effects.scheduleUserLoadFinished() ||
        owner.effects.initializationFailed() ||
        owner.effects.isDisposed() ||
        owner.effects.identityMutationInProgress() ||
        owner.effects.overwriteJournalCleanupPending() ||
        // 后台轮询正在读写槽位/落盘时不能并发进入，否则会重复请求、
        // 交错保存、重复通知。轮询结束后会补一次切日拉取。
        owner.effects.scheduleSyncChecking() ||
        ((owner.effects.remoteViewTransitionInProgress() ||
                owner.effects.remoteViewEnabled()) &&
            !allowRemoteViewTransition)) {
      return false;
    }
    if (owner.overwriteInProgress) return false;
    if (!owner.effects.hasSelectedScheduleUser()) {
      owner.reporter.addScheduleStatus('请先选择身份');
      return false;
    }
    final dateKey = owner.effects.currentDateKey(date);
    final code = userCode ?? owner.effects.scheduleUserCode();
    final selectedUserCode = owner.effects.scheduleUserCode();
    owner.mergePullsInProgress++;
    owner.log.info('日程拉取开始：$dateKey（身份 $code）', source: 'schedule_sync');
    if (showProgress) {
      owner.reporter.startProgress('正在拉取日程 $dateKey', total: 1);
    }
    try {
      final token = await owner.dependencies.loadToken();
      if (!owner.effects.canContinueRemoteView(
            selectedUserCode,
            allowRemoteViewTransition: allowRemoteViewTransition,
          ) ||
          owner.overwriteInProgress ||
          token == null ||
          token.isEmpty) {
        owner.reporter.addScheduleStatus('未配置同步 Token');
        owner.log.warning('日程拉取未开始：未配置同步 Token', source: 'schedule_sync');
        if (showProgress) {
          owner.reporter.failProgress('拉取失败：未配置同步 Token');
        }
        return false;
      }
      owner.reporter.addScheduleStatus('拉取中...');
      if (showProgress) {
        owner.reporter.setProgress(
          message: '正在拉取日程 $dateKey',
          completed: 0,
          total: 1,
        );
      }
      final result = await owner.dependencies.pullDay(
        token: token,
        dateKey: dateKey,
        userCode: code,
      );
      if (!owner.effects.canContinueRemoteView(
            selectedUserCode,
            allowRemoteViewTransition: allowRemoteViewTransition,
          ) ||
          owner.overwriteInProgress) {
        return false;
      }
      if (result.notFound) {
        owner.reporter.addScheduleStatus('远端无数据');
        owner.log.warning('日程拉取无数据：$dateKey', source: 'schedule_sync');
        if (showProgress) {
          owner.reporter.finishProgress(
            '远端无数据：$dateKey',
            completed: 1,
            total: 1,
          );
        }
        unawaited(Future.delayed(const Duration(seconds: 3), () {
          owner.reporter.addScheduleStatus('');
        }));
        if (allowRemoteViewTransition &&
            (requestRevision == null || requestRevision == owner.pullRevision)) {
          // 远端这天没有文件：缓存空条目，避免下次切换重复拉空日期。
          owner.effects.storeRemoteViewCache(code, dateKey, const []);
        }
        return false;
      }
      if (!result.success || result.content == null) {
        final message = result.error ?? '拉取失败';
        owner.reporter.addScheduleStatus(message);
        owner.log.warning('日程拉取失败：$dateKey，$message', source: 'schedule_sync');
        if (showProgress) {
          owner.reporter.failProgress('拉取失败：$message', completed: 0, total: 1);
        }
        return false;
      }
      if (requestRevision != null && requestRevision != owner.pullRevision) {
        return false;
      }

      if (owner.effects.initializationFailed() ||
          owner.effects.overwriteJournalCleanupPending()) {
        return false;
      }
      final remote = parseScheduleContent(result.content);
      if (!remote.isValid) {
        // 远端含非法记录（如 l:null 空标签）：拒绝合并/应用，本地保持原状。
        final message = '远端日程数据异常（$dateKey）：${remote.error}';
        owner.reporter.addScheduleStatus(message);
        owner.log.warning(
          '日程拉取拒绝：$dateKey 远端数据异常：${remote.error}',
          source: 'schedule_sync',
        );
        if (showProgress) {
          owner.reporter.failProgress('拉取失败：$message', completed: 0, total: 1);
        }
        return false;
      }
      final daySlots = owner.days.ensure(dateKey);
      final localEntries = ScheduleDayStore.encodeDay(daySlots);
      final merged = mergeScheduleSlots(
        localEntries: localEntries,
        remoteEntries: remote.slots,
      );
      final localChanged = !scheduleSlotsEquivalent(merged, localEntries);
      ScheduleDayStore.applyEntries(daySlots, merged);
      owner.effects.markAllSlotsDirty();
      if (!owner.effects.remoteViewEnabled()) {
        final saved = await owner.effects.saveData();
        if (!owner.effects.canContinueRemoteView(
              selectedUserCode,
              allowRemoteViewTransition: allowRemoteViewTransition,
            ) ||
            !saved) {
          return false;
        }
      }
      if (!owner.effects.canContinueRemoteView(
        selectedUserCode,
        allowRemoteViewTransition: allowRemoteViewTransition,
      )) {
        return false;
      }
      if (allowRemoteViewTransition) {
        // 只缓存校验过的远端原始条目（不是 merged），供远程视图下次切换秒显。
        owner.effects.storeRemoteViewCache(code, dateKey, remote.slots);
      }
      if (localChanged &&
          !allowRemoteViewTransition &&
          code == selectedUserCode) {
        // 远端（另一台设备）真的改动了这一天：补推一次飞书，避免镜像长期落后。
        owner.effects.markFeishuPending(dateKey);
      }
      owner.effects.notify();
      owner.reporter.addScheduleStatus('已同步');
      owner.log.info(
        '日程拉取成功：$dateKey（远端 ${remote.slots.length} 条，合并后 ${merged.length} 条）',
        source: 'schedule_sync',
      );
      if (showProgress) {
        owner.reporter.finishProgress(
          '日程拉取完成：$dateKey',
          completed: 1,
          total: 1,
        );
      }
      unawaited(Future.delayed(const Duration(seconds: 3), () {
        owner.reporter.addScheduleStatus('');
      }));
      return true;
    } catch (e, stackTrace) {
      owner.reporter.addScheduleStatus('拉取失败: $e');
      if (showProgress) {
        owner.reporter.failProgress('拉取失败：$e', completed: 0, total: 1);
      }
      owner.effects.reportError('日程拉取失败', e, stackTrace);
      return false;
    } finally {
      if (showProgress && owner.reporter.isProgressRunning) {
        owner.reporter.failProgress('日程拉取已取消', completed: 0, total: 1);
      }
      owner.mergePullsInProgress--;
    }
  }
}
