import 'dart:async';

import '../models/sync_center_state.dart';
import '../services/app_log_service.dart';
import '../services/schedule_check_planner.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_overwrite.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_manifest_store.dart';
import '../services/schedule_sync_reporter.dart';
import 'gitee_schedule_push_coordinator.dart';

/// 日程批量同步（状态检查 / 全量推送 / 全量拉取）需要的宿主端口。
class GiteeScheduleBatchEffects {
  const GiteeScheduleBatchEffects({
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.initializationFailureMessage,
    required this.isDisposed,
    required this.identityMutationInProgress,
    required this.overwriteJournalCleanupPending,
    required this.overwriteInProgress,
    required this.remoteViewTransitionInProgress,
    required this.remoteViewEnabled,
    required this.hasSelectedScheduleUser,
    required this.hasScheduleModuleSyncInFlight,
    required this.canContinue,
    required this.scheduleUserCode,
    required this.googleSyncScope,
    required this.pendingGiteeDates,
    required this.pendingUploadCount,
    required this.isSyncDirty,
    required this.setSyncDirty,
    required this.normalizeDateKey,
    required this.markSlotsDirty,
    required this.invalidateTargetDate,
    required this.markFeishuPending,
    required this.saveData,
    required this.notify,
    required this.reportSyncBegin,
    required this.reportSyncResult,
    required this.reportError,
    required this.pullDay,
  });

  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final String? Function() initializationFailureMessage;
  final bool Function() isDisposed;
  final bool Function() identityMutationInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() overwriteInProgress;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() hasSelectedScheduleUser;
  final bool Function() hasScheduleModuleSyncInFlight;
  final bool Function(String userCode) canContinue;
  final String Function() scheduleUserCode;
  final String Function() googleSyncScope;
  final Set<String> Function() pendingGiteeDates;
  final int Function() pendingUploadCount;
  final bool Function() isSyncDirty;
  final void Function() setSyncDirty;
  final String Function(String raw) normalizeDateKey;
  final void Function(String dateKey) markSlotsDirty;
  final void Function(String dateKey) invalidateTargetDate;
  final void Function(String dateKey) markFeishuPending;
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
  final Future<({bool success, bool changed, String? sha})> Function(
    String token,
    String dateKey, {
    required String userCode,
  }) pullDay;
}

/// 日程批量同步：状态检查、全量推送、全量拉取。
///
/// 推送队列由 [GiteeSchedulePushCoordinator] 持有；本协调器只编排批量流程，
/// 所有跨关注点能力经 [GiteeScheduleBatchEffects] 注入，不认识 TimeProvider。
class GiteeScheduleBatchCoordinator {
  GiteeScheduleBatchCoordinator({
    required this.effects,
    required this.days,
    required this.push,
    required this.reporter,
    required this.log,
    required this.dependencies,
  });

  final GiteeScheduleBatchEffects effects;
  final ScheduleDayStore days;
  final GiteeSchedulePushCoordinator push;
  final ScheduleSyncReporter reporter;
  final AppLogService log;
  final ScheduleSyncDependencies dependencies;

  bool syncChecking = false;
  bool allSyncing = false;
  bool allPulling = false;
  Future<SyncOperationResult>? checkFuture;

  Future<SyncOperationResult> checkScheduleSyncState() {
    final ongoing = checkFuture;
    if (ongoing != null) return ongoing;
    final future = _checkScheduleSyncState();
    checkFuture = future;
    future.then<void>(
      (_) {
        if (identical(checkFuture, future)) checkFuture = null;
      },
      onError: (Object _, StackTrace __) {
        if (identical(checkFuture, future)) checkFuture = null;
      },
    );
    return future;
  }

  Future<SyncOperationResult> _checkScheduleSyncState() async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished()) {
      return const SyncOperationResult.offline('本地同步状态仍在准备，请稍后重试');
    }
    if (effects.initializationFailed()) {
      return SyncOperationResult.offline(
        effects.initializationFailureMessage() ?? '本地数据未准备好，暂时无法检查',
      );
    }
    if (effects.isDisposed()) {
      return const SyncOperationResult.failed('同步服务已结束，请重新打开应用');
    }
    if (effects.remoteViewEnabled()) {
      return const SyncOperationResult.skipped('远程视图下不检查本地同步状态');
    }
    if (!effects.hasSelectedScheduleUser()) {
      return const SyncOperationResult.offline('请先在“我的”中选择身份后再检查');
    }
    if (effects.hasScheduleModuleSyncInFlight()) {
      return const SyncOperationResult.busy('已有日程同步任务正在进行，请稍后再试');
    }

    final selectedUserCode = effects.scheduleUserCode();
    syncChecking = true;
    effects.notify();
    try {
      final token = await dependencies.loadToken();
      if (!effects.canContinue(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        return const SyncOperationResult.offline('日程远端未连接，暂时无法检查');
      }

      final listResult = await dependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!effects.canContinue(selectedUserCode)) {
        return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
      }
      if (!listResult.success) {
        return SyncOperationResult.failed(
          '日程状态检查失败：${listResult.error ?? '远端日程列表不可用'}',
          pendingUploadCount: effects.pendingUploadCount(),
        );
      }

      final remoteDates = <String>{};
      final remoteShaByDate = <String, String>{};
      for (final entry in listResult.pathShaMap.entries) {
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          entry.key,
          userCode: selectedUserCode,
        );
        if (dateKey == null || entry.value.trim().isEmpty) continue;
        remoteDates.add(dateKey);
        remoteShaByDate[dateKey] = entry.value;
      }

      final localEntriesByDate = days.encodedDays();
      final previousManifest =
          await ScheduleSyncManifestStore.load(selectedUserCode);
      if (!effects.canContinue(selectedUserCode)) {
        return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
      }

      final allDates = <String>{
        ...remoteDates,
        ...localEntriesByDate.keys,
        ...effects.pendingGiteeDates(),
        ...push.pendingDates,
        ...?previousManifest?.remoteDates,
        ...?previousManifest?.localFingerprintByDate.keys,
        ...?previousManifest?.pendingKinds.keys,
      };
      final sortedDates = allDates.toList()..sort();
      final datesToInspect = <String>{};
      for (final dateKey in sortedDates) {
        if (scheduleCheckNeedsInspection(
          dateKey: dateKey,
          previousManifest: previousManifest,
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localEntriesByDate: localEntriesByDate,
        )) {
          datesToInspect.add(dateKey);
        }
      }

      final revisionsAtStart = <String, int>{
        for (final dateKey in datesToInspect)
          dateKey: push.revisions[dateKey] ?? 0,
      };
      final inspectList = datesToInspect.toList()..sort();
      final inspection = await inspectScheduleDates(
        dateKeys: inspectList,
        localEntriesByDate: localEntriesByDate,
        canContinue: () => effects.canContinue(selectedUserCode),
        checkDate: (dateKey, localEntries) => checkScheduleDate(
          dependencies: dependencies,
          token: token,
          userCode: selectedUserCode,
          dateKey: dateKey,
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localEntries: localEntries,
        ),
      );
      if (inspection.cancelled) {
        return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
      }
      final inspected = inspection.results;

      // 分支判断都在计划器里，这里只执行副作用。
      final plan = planScheduleCheckOutcome(
        inspectOrder: inspectList,
        inspected: inspected,
        previousPendingKinds: previousManifest?.pendingKinds ?? const {},
        knownDates: allDates,
        revisionsAtStart: revisionsAtStart,
        currentRevisions: push.revisions,
        // 检查过程中如果用户编辑了新日期，不能让本次检查覆盖它的缓存事实。
        stillPendingDates: <String>{
          ...effects.pendingGiteeDates(),
          ...push.pendingDates,
        },
        remoteShaByDate: remoteShaByDate,
        remoteDates: remoteDates,
      );
      final pendingKinds = plan.pendingKinds;
      final localChanged = plan.localChanged;
      final failedDetails = plan.failures;
      remoteShaByDate
        ..clear()
        ..addAll(plan.remoteShaByDate);

      for (final dateKey in plan.pendingUploadDates) {
        push.markPendingWithoutScheduling(dateKey);
      }
      for (final apply in plan.applyEntries) {
        final daySlots = days.ensure(apply.dateKey);
        ScheduleDayStore.applyEntries(daySlots, apply.entries);
        effects.markSlotsDirty(apply.dateKey);
        effects.invalidateTargetDate(apply.dateKey);
        effects.markFeishuPending(apply.dateKey);
      }
      for (final dateKey in plan.clearPendingDates) {
        push.clearPendingWithoutScheduling(
          dateKey,
          userCode: selectedUserCode,
        );
      }

      if (localChanged) effects.setSyncDirty();
      if (localChanged || effects.isSyncDirty()) {
        final saved = await effects.saveData();
        if (!effects.canContinue(selectedUserCode) || !saved) {
          return const SyncOperationResult.failed('日程状态检查后的本地保存失败');
        }
        effects.notify();
      }

      final finalLocalEntriesByDate = days.encodedDays();
      final finalDates = <String>{
        ...allDates,
        ...finalLocalEntriesByDate.keys,
        ...pendingKinds.keys,
      };
      final localFingerprintByDate = <String, String>{
        for (final dateKey in finalDates)
          dateKey: scheduleEntriesFingerprint(
            finalLocalEntriesByDate[dateKey] ?? const [],
          ),
      };
      final manifestSaved = await ScheduleSyncManifestStore.save(
        selectedUserCode,
        ScheduleSyncManifest(
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localFingerprintByDate: localFingerprintByDate,
          pendingKinds: pendingKinds,
        ),
      );
      if (!manifestSaved) {
        log.warning(
          '日程状态检查基线保存失败，下次将重新检查变化日期',
          source: 'schedule_sync',
        );
      }

      final pendingUploadCount =
          pendingKinds.values.where((kind) => kind == 'upload').length;
      if (failedDetails.isNotEmpty) {
        return SyncOperationResult.failed(
          '日程状态检查失败：${failedDetails.length} 天无法确认',
          pendingUploadCount: pendingUploadCount,
          details: failedDetails.take(10).toList(growable: false),
        );
      }
      if (pendingUploadCount > 0) {
        final pendingDates = pendingKinds.entries
            .where((entry) => entry.value == 'upload')
            .map((entry) => entry.key)
            .take(10)
            .toList(growable: false);
        return SyncOperationResult.pending(
          '发现 $pendingUploadCount 天本地日程待同步',
          pendingUploadCount: pendingUploadCount,
          details: pendingDates,
        );
      }
      return const SyncOperationResult.success(
        message: '已确认本地与远端日程一致',
      );
    } catch (error, stackTrace) {
      effects.reportError('日程状态检查失败', error, stackTrace);
      return SyncOperationResult.failed('日程状态检查失败：$error');
    } finally {
      syncChecking = false;
      effects.notify();
    }
  }

  /// 全量同步所有日期的日程到 Gitee
  Future<SyncOperationResult?> syncAllSchedulesToGitee() async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress()) {
      return null;
    }
    if (effects.remoteViewEnabled()) {
      reporter.addScheduleStatus('远程视图下不推送');
      return const SyncOperationResult.skipped('远程视图下不推送');
    }
    if (!effects.hasSelectedScheduleUser()) {
      reporter.addScheduleStatus('请先选择身份');
      return const SyncOperationResult.skipped('尚未选择日程身份');
    }
    if (effects.overwriteInProgress() ||
        effects.hasScheduleModuleSyncInFlight()) {
      return const SyncOperationResult.busy('已有日程同步任务正在进行，请稍后再试');
    }
    allSyncing = true;
    final selectedUserCode = effects.scheduleUserCode();
    log.info('全量日程同步开始（身份 $selectedUserCode）', source: 'schedule_sync');
    reporter.startProgress('正在准备同步所有日程');
    effects.reportSyncBegin(
      SyncModule.schedule,
      message: '正在同步全部日程',
      scope: selectedUserCode,
      source: '日程页',
    );
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('日程同步已取消');
      effects.reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      return result;
    }

    // 取消可能正在等待的当日自动同步
    push.timer?.cancel();
    try {
      final token = await dependencies.loadToken();
      if (!effects.canContinue(selectedUserCode)) return cancellationResult();
      if (token == null || token.isEmpty) {
        reporter.addScheduleStatus('未配置同步 Token');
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
        return const SyncOperationResult.offline(
          '日程远端未连接，本地修改会保留',
          pendingUploadCount: 1,
        );
      }

      // 收集所有有记录的日期
      final dateKeys = <String>{};
      for (final entry in days.entries) {
        if (entry.value.any((s) => s.recorded)) {
          dateKeys.add(entry.key);
        }
      }
      dateKeys.addAll(effects.pendingGiteeDates());
      dateKeys.addAll(push.pendingDates);

      if (dateKeys.isEmpty) {
        reporter.addScheduleStatus('无日程');
        reporter.finishProgress('无日程', completed: 0, total: 0);
        effects.reportSyncResult(
          SyncModule.schedule,
          const SyncOperationResult.success(message: '暂无日程需要同步'),
          scope: selectedUserCode,
          source: '日程页',
        );
        return const SyncOperationResult.success(message: '暂无日程需要同步');
      }

      final sortedDateKeys = dateKeys.toList()..sort();
      final total = sortedDateKeys.length;
      var done = 0;
      final failedDateKeys = <String>[];
      reporter.setProgress(
        message: '准备同步日程 0/$total',
        completed: 0,
        total: total,
      );
      for (final dateKey in sortedDateKeys) {
        if (!effects.canContinue(selectedUserCode)) return cancellationResult();
        final syncRevision = push.revisions[dateKey] ?? 0;
        final slots = days[dateKey] ?? ScheduleDayStore.emptyDay();
        reporter.addScheduleStatus('同步中 ${done + 1}/$total...');
        reporter.setProgress(
          message: '正在同步日程 ${done + 1}/$total',
          completed: done,
          total: total,
        );
        final ok = await push.pushScheduleDay(
          dateKey,
          slots,
          userCode: selectedUserCode,
          token: token,
          expectedRevision: syncRevision,
        );
        if (!effects.canContinue(selectedUserCode)) return cancellationResult();
        if (ok) {
          done++;
          reporter.setProgress(
            message: '已同步日程 $done/$total',
            completed: done,
            total: total,
          );
          if ((push.revisions[dateKey] ?? 0) == syncRevision) {
            push.clearPendingWithoutScheduling(
              dateKey,
              userCode: selectedUserCode,
            );
          }
        } else {
          failedDateKeys.add(dateKey);
          push.retainPending(dateKey);
        }
      }

      final saved = await effects.saveData();
      if (!effects.canContinue(selectedUserCode)) return cancellationResult();
      if (!saved) {
        const message = '日程同步状态保存失败，请稍后重试';
        reporter.addScheduleStatus(message);
        reporter.failProgress(message, completed: done, total: total);
        final result = SyncOperationResult.failed(
          message,
          pendingUploadCount: effects.pendingUploadCount(),
        );
        effects.reportSyncResult(
          SyncModule.schedule,
          result,
          scope: selectedUserCode,
          source: '日程页',
        );
        return result;
      }
      effects.notify();

      final hasFailures = failedDateKeys.isNotEmpty;
      final message = hasFailures
          ? '日程同步完成 $done/$total，${failedDateKeys.length} 天失败'
          : '全部同步完成 ($total 天)';
      if (!hasFailures) {
        reporter.addScheduleStatus('全部同步完成 ($total 天)');
        reporter.finishProgress(
          '全部同步完成 ($total 天)',
          completed: done,
          total: total,
        );
      } else {
        reporter.addScheduleStatus(message);
        reporter.failProgress(message, completed: done, total: total);
      }
      log.info('全量日程同步完成：$done/$total 天', source: 'schedule_sync');
      final result = hasFailures
          ? SyncOperationResult.failed(
              message,
              pendingUploadCount: effects.pendingUploadCount(),
            )
          : SyncOperationResult.success(
              message: message,
              pendingUploadCount: effects.pendingUploadCount(),
            );
      effects.reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      unawaited(Future.delayed(const Duration(seconds: 3), () {
        reporter.addScheduleStatus('');
      }));
      return result;
    } catch (e, stackTrace) {
      reporter.addScheduleStatus('全量同步失败: $e');
      reporter.failProgress('全量同步失败：$e');
      effects.reportError('全量日程同步失败', e, stackTrace);
      final result = SyncOperationResult.failed(
        '日程同步失败：$e',
        pendingUploadCount: 1,
      );
      effects.reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      return result;
    } finally {
      if (reporter.isProgressRunning) {
        reporter.failProgress('全量同步已取消');
      }
      allSyncing = false;
    }
  }

  /// 从 Gitee 拉取当前用户所有日期的日程，逐日双向合并后统一落盘。
  Future<void> pullAllSchedulesFromGitee() async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress()) {
      return;
    }
    if (effects.remoteViewEnabled()) {
      reporter.addScheduleStatus('远程视图下不拉取');
      return;
    }
    if (!effects.hasSelectedScheduleUser()) {
      reporter.addScheduleStatus('请先选择身份');
      return;
    }
    if (effects.overwriteInProgress() ||
        effects.hasScheduleModuleSyncInFlight()) {
      return;
    }
    allPulling = true;
    final selectedUserCode = effects.scheduleUserCode();
    log.info('全量日程拉取开始（身份 $selectedUserCode）', source: 'schedule_sync');
    reporter.startProgress('正在准备拉取所有日程');
    // 取消等待中的当日自动推送，避免与全量拉取并发
    push.timer?.cancel();
    try {
      final token = await dependencies.loadToken();
      if (!effects.canContinue(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        reporter.addScheduleStatus('未配置同步 Token');
        log.warning('全量日程拉取未开始：未配置同步 Token', source: 'schedule_sync');
        reporter.failProgress('全量拉取失败：未配置同步 Token');
        return;
      }

      // 1) 列出远端当前用户所有日程文件
      reporter.setProgress(
        message: '正在读取远端日程列表',
        completed: 0,
        total: 0,
      );
      final listResult = await dependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!effects.canContinue(selectedUserCode) || !listResult.success) {
        final message = listResult.error ?? '读取远端日程列表失败';
        reporter.addScheduleStatus(message);
        log.warning('全量日程拉取失败：$message', source: 'schedule_sync');
        reporter.failProgress('全量拉取失败：$message');
        return;
      }

      // 2) 从 path 提取 dateKey 并规范化（兼容旧格式），去重排序
      final dateKeys = <String>[];
      for (final path in listResult.pathShaMap.keys) {
        final fileName = path.split('/').last;
        if (!fileName.endsWith('.json')) continue;
        final raw = fileName.substring(0, fileName.length - '.json'.length);
        final normalized = effects.normalizeDateKey(raw);
        if (!dateKeys.contains(normalized)) dateKeys.add(normalized);
      }
      dateKeys.sort();
      log.info('远端日程列表读取完成：共 ${dateKeys.length} 天', source: 'schedule_sync');

      if (dateKeys.isEmpty) {
        reporter.addScheduleStatus('远端无日程');
        reporter.finishProgress('远端无日程', completed: 0, total: 0);
        unawaited(Future.delayed(const Duration(seconds: 3), () {
          reporter.addScheduleStatus('');
        }));
        return;
      }

      // 3) 逐日拉取并双向合并（单日失败不中断整体）
      final total = dateKeys.length;
      var done = 0;
      var changedDays = 0;
      reporter.setProgress(
        message: '准备拉取日程 0/$total',
        completed: 0,
        total: total,
      );
      for (final dateKey in dateKeys) {
        if (!effects.canContinue(selectedUserCode)) return;
        final current = done + 1;
        reporter.addScheduleStatus('拉取中 $current/$total...');
        reporter.setProgress(
          message: '正在拉取日程 $current/$total',
          completed: done,
          total: total,
        );
        final outcome = await effects.pullDay(
          token,
          dateKey,
          userCode: selectedUserCode,
        );
        if (!effects.canContinue(selectedUserCode)) return;
        if (outcome.success) {
          done++;
          if (outcome.changed) changedDays++;
          reporter.setProgress(
            message: '已拉取日程 $done/$total',
            completed: done,
            total: total,
          );
        }
      }

      // 4) 全部完成后统一落盘 + 通知（避免逐日保存）
      if (changedDays > 0) {
        final saved = await effects.saveData();
        if (!effects.canContinue(selectedUserCode) || !saved) return;
        effects.notify();
      }

      if (done == total) {
        reporter.addScheduleStatus('全部拉取完成 ($total 天)');
        reporter.finishProgress(
          '全部拉取完成 ($total 天)',
          completed: done,
          total: total,
        );
      } else if (done > 0) {
        reporter.addScheduleStatus('拉取完成 $done/$total');
        reporter.finishProgress(
          '拉取完成 $done/$total',
          completed: done,
          total: total,
        );
      } else {
        reporter.addScheduleStatus('拉取失败');
        reporter.failProgress('全量拉取失败', completed: done, total: total);
      }
      log.info('全量日程拉取完成：$done/$total 天', source: 'schedule_sync');
      unawaited(Future.delayed(const Duration(seconds: 3), () {
        reporter.addScheduleStatus('');
      }));
    } catch (e, stackTrace) {
      reporter.addScheduleStatus('全量拉取失败: $e');
      reporter.failProgress('全量拉取失败：$e');
      effects.reportError('全量日程拉取失败', e, stackTrace);
    } finally {
      if (reporter.isProgressRunning) {
        reporter.failProgress('全量拉取已取消');
      }
      allPulling = false;
    }
  }
}
