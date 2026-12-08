import 'dart:async';

import '../models/sync_center_state.dart';
import '../services/app_log_service.dart';
import '../services/schedule_check_planner.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_overwrite.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_manifest_store.dart';
import 'gitee_schedule_push_coordinator.dart';

/// 只读状态检查需要的宿主端口：远端列表、逐日对账与差异上报。
class SyncStateCheckEffects {
  const SyncStateCheckEffects({
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.initializationFailureMessage,
    required this.isDisposed,
    required this.remoteViewEnabled,
    required this.hasSelectedScheduleUser,
    required this.hasScheduleModuleSyncInFlight,
    required this.scheduleUserCode,
    required this.notify,
    required this.canContinue,
    required this.pendingUploadCount,
    required this.pendingGiteeDates,
    required this.markSlotsDirty,
    required this.invalidateTargetDate,
    required this.markFeishuPending,
    required this.setSyncDirty,
    required this.isSyncDirty,
    required this.saveData,
    required this.reportError,
  });

  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final String? Function() initializationFailureMessage;
  final bool Function() isDisposed;
  final bool Function() remoteViewEnabled;
  final bool Function() hasSelectedScheduleUser;
  final bool Function() hasScheduleModuleSyncInFlight;
  final String Function() scheduleUserCode;
  final void Function() notify;
  final bool Function(String userCode) canContinue;
  final int Function() pendingUploadCount;
  final Set<String> Function() pendingGiteeDates;
  final void Function(String dateKey) markSlotsDirty;
  final void Function(String dateKey) invalidateTargetDate;
  final void Function(String dateKey) markFeishuPending;
  final void Function() setSyncDirty;
  final bool Function() isSyncDirty;
  final Future<bool> Function() saveData;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
}

/// 只读检查当前身份的日程是否与远端一致。
class ScheduleSyncStateChecker {
  ScheduleSyncStateChecker({
    required this.effects,
    required this.days,
    required this.push,
    required this.log,
    required this.dependencies,
  });

  final SyncStateCheckEffects effects;
  final ScheduleDayStore days;
  final GiteeSchedulePushCoordinator push;
  final AppLogService log;
  final ScheduleSyncDependencies dependencies;

  bool syncChecking = false;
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
}
