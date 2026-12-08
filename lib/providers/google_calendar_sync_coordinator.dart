import 'dart:async';

import '../models/calendar_block.dart';
import '../models/pending_sync_state.dart';
import '../models/sync_center_state.dart';
import '../services/app_identity_service.dart';
import '../services/calendar_block_merge.dart';
import '../services/google_calendar_service.dart';
import '../services/pending_google_day_sync.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_editor.dart';
import '../models/time_slot.dart';

/// Google 日历同步需要的宿主门禁与动作。
///
/// 状态对象（槽位存储、撤销栈、忽略列表）直接注入，其余跨关注点能力走闭包；
/// 协调器不认识 TimeProvider，也不读写同步中心或身份切换的内部状态。
class GoogleCalendarSyncEffects {
  const GoogleCalendarSyncEffects({
    required this.isDisposed,
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.initializationFailed,
    required this.scheduleReady,
    required this.identityMutationInProgress,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.overwriteJournalCleanupPending,
    required this.remoteViewTransitionInProgress,
    required this.remoteViewEnabled,
    required this.googleCalendarSyncEnabled,
    required this.googleSignedIn,
    required this.googleSyncGeneration,
    required this.currentDate,
    required this.dateKeyOf,
    required this.pendingGoogleDates,
    required this.markGooglePending,
    required this.clearGooglePending,
    required this.setSyncDirty,
    required this.notify,
    required this.addStatus,
    required this.addScheduleStatus,
    required this.reportSyncBegin,
    required this.reportSyncResult,
    required this.reportDisabled,
    required this.reportError,
    required this.saveData,
    required this.pushGoogleDay,
  });

  final bool Function() isDisposed;
  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() initializationFailed;
  final bool Function() scheduleReady;
  final bool Function() identityMutationInProgress;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() googleCalendarSyncEnabled;
  final bool Function() googleSignedIn;
  final int Function() googleSyncGeneration;
  final DateTime Function() currentDate;
  final String Function(DateTime date) dateKeyOf;
  final Set<String> Function() pendingGoogleDates;
  final void Function(String dateKey) markGooglePending;
  final void Function(String dateKey) clearGooglePending;
  final void Function() setSyncDirty;
  final void Function() notify;
  final void Function(String message) addStatus;
  final void Function(String message) addScheduleStatus;
  final void Function(SyncModule module, {String? scope, String source})
      reportSyncBegin;
  final void Function(
    SyncModule module,
    SyncOperationResult result, {
    String? scope,
    String source,
  }) reportSyncResult;
  final void Function() reportDisabled;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final Future<bool> Function() saveData;
  final Future<bool> Function(List<TimeSlot> slots, DateTime day) pushGoogleDay;
}

/// Google 日历的自动/批量同步、按日期拉取合并、日历导入忽略与删除。
///
/// 同步状态（锁、按日期拉取计数、防抖定时器）由本类持有，门面只保留同名桥接；
/// 结果播报、落盘、待同步标记等通过 [GoogleCalendarSyncEffects] 完成。
class GoogleCalendarSyncCoordinator {
  GoogleCalendarSyncCoordinator({
    required this.effects,
    required this.days,
    required this.imports,
    required this.debounce,
  });

  final GoogleCalendarSyncEffects effects;
  final ScheduleDayStore days;
  final GoogleImportCoordinator imports;
  final Duration debounce;

  bool isSyncing = false;

  /// 防抖计时器只由本协调器读写：外部想取消排队的自动同步，
  /// 一律调用 [cancelDebounce]，不再直接改这个字段。
  Timer? _debounceTimer;

  /// 取消尚未触发的防抖同步。
  void cancelDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
  }

  String get _googleSyncScope => AppIdentityService.googleUser?.id ?? 'none';
  bool get canSyncToCalendar =>
      effects.googleCalendarSyncEnabled() && effects.googleSignedIn();

  bool _hasLocalScheduleState(String dateKey) =>
      days[dateKey]?.any(
        (slot) =>
            !slot.isFromCalendar && (slot.recorded || slot.deletedAt != null),
      ) ??
      false;

  /// 走防抖自动同步（待同步标记由调用方在 _saveData 前写入）
  void scheduleCalendarSync() {
    unawaited(synchronizeCalendar(delay: true));
  }

  bool _blocked({bool includeSyncing = false}) {
    if (effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return true;
    }
    return includeSyncing &&
        (effects.overwriteInProgress() || isSyncing);
  }

  /// 批量同步期间自己持有 isSyncing，门禁不能再把自己判成“已在同步”。
  bool _batchBlocked() => _blocked() || effects.overwriteInProgress();

  Future<SyncOperationResult?> synchronizeCalendar({bool delay = false}) async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.googleCalendarSyncEnabled()) {
      if (!delay) {
        effects.addStatus('Google 日历同步已关闭');
        effects.reportDisabled();
      }
      return delay
          ? null
          : const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (effects.overwriteInProgress()) {
      return delay
          ? null
          : const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }
    final generation = effects.googleSyncGeneration();
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();

    Future<SyncOperationResult> executeSync() async {
      if (_blocked(includeSyncing: true) ||
          generation != effects.googleSyncGeneration()) {
        return const SyncOperationResult.skipped('Google 日历同步已取消');
      }

      if (!effects.googleSignedIn()) {
        final result = SyncOperationResult.offline(
          GoogleCalendarService.needsCalendarReconnect
              ? '日历未连接，请在设置中重新连接'
              : '未登录 Google 账号，无法同步',
          pendingUploadCount: effects.pendingGoogleDates().length,
        );
        effects.reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) {
          effects.addStatus(GoogleCalendarService.needsCalendarReconnect
              ? '日历未连接，请在设置中重新连接'
              : '未登录 Google 账号，无法同步');
        }
        return result;
      }

      final currentKey = effects.dateKeyOf(effects.currentDate());
      final hadPending = effects.pendingGoogleDates().contains(currentKey);
      final hadLocalState = _hasLocalScheduleState(currentKey);
      isSyncing = true;
      effects.reportSyncBegin(
        SyncModule.googleCalendar,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      SyncOperationResult cancellationResult() {
        const result = SyncOperationResult.skipped('Google 日历同步已取消');
        effects.reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        return result;
      }

      try {
        effects.addStatus("开始同步");
        if (delay) await Future.delayed(const Duration(milliseconds: 500));
        if (_blocked(includeSyncing: true) ||
            generation != effects.googleSyncGeneration()) {
          return cancellationResult();
        }

        effects.addStatus("SYNCING");

        var pullOk = await imports.pullGoogleCalendarForDate(
          effects.currentDate(),
          notify: false,
          syncGeneration: generation,
        );
        // The pull itself is asynchronous. An overwrite can begin after the
        // debounce check above, so guard immediately before the upload API.
        if (_blocked(includeSyncing: true) ||
            generation != effects.googleSyncGeneration()) {
          return cancellationResult();
        }
        if (!pullOk) {
          if (hadPending || hadLocalState) {
            effects.markGooglePending(currentKey);
            effects.setSyncDirty();
          }
          var result = SyncOperationResult.failed(
            'Google 日历拉取失败，请稍后重试',
            pendingUploadCount: effects.pendingGoogleDates().length,
          );
          if (!await effects.saveData()) {
            result = SyncOperationResult.failed(
              'Google 日历同步状态保存失败，请稍后重试',
              pendingUploadCount: effects.pendingGoogleDates().length,
            );
          }
          effects.reportSyncResult(
            SyncModule.googleCalendar,
            result,
            scope: _googleSyncScope,
            source: 'Google 日历',
          );
          if (!delay) effects.addStatus('从 Google 日历拉取失败');
          return result;
        }

        final success = await effects.pushGoogleDay(
          days.ensure(currentKey),
          effects.currentDate(),
        );

        if (effects.isDisposed() ||
            effects.initializationFailed() ||
            effects.overwriteJournalCleanupPending() ||
            effects.remoteViewTransitionInProgress() ||
            effects.remoteViewEnabled() ||
            generation != effects.googleSyncGeneration() ||
            effects.overwriteInProgress()) {
          return cancellationResult();
        }

        final completeSuccess = success && pullOk;
        if (completeSuccess) {
          if (effects.pendingGoogleDates().contains(currentKey)) {
            effects.clearGooglePending(currentKey);
            effects.setSyncDirty();
          }
        } else if (hadPending || hadLocalState) {
          // 即使本次是首次尝试，也要把已有本地状态或显式 pending 的日期
          // 留下来，确保同步中心下一次重试仍然有确定的目标。
          effects.markGooglePending(currentKey);
          effects.setSyncDirty();
        }

        var result = completeSuccess
            ? SyncOperationResult.success(
                message: 'Google 日历同步完成',
                pendingUploadCount: effects.pendingGoogleDates().length,
              )
            : SyncOperationResult.failed(
                success
                    ? 'Google 日历拉取失败，请稍后重试'
                    : 'Google 日历同步失败，请稍后重试',
                pendingUploadCount: effects.pendingGoogleDates().length,
              );
        if (!await effects.saveData()) {
          if (hadPending || hadLocalState) {
            effects.markGooglePending(currentKey);
            effects.setSyncDirty();
          }
          result = SyncOperationResult.failed(
            'Google 日历同步状态保存失败，请稍后重试',
            pendingUploadCount: effects.pendingGoogleDates().length,
          );
        }

        effects.reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) {
          effects.addStatus(result.succeeded
              ? '同步成功'
              : (pullOk ? '同步失败，请稍后重试' : '从 Google 日历拉取失败'));
        }

        // 延迟重置状态
        unawaited(Future.delayed(const Duration(seconds: 3), () {
          effects.addStatus("IDLE");
        }));
        return result;
      } catch (e, stackTrace) {
        if (hadPending || hadLocalState) {
          effects.markGooglePending(currentKey);
          effects.setSyncDirty();
        }
        effects.reportError('Google 日历同步失败', e, stackTrace);
        final result = SyncOperationResult.failed(
          'Google 日历同步失败：$e',
          pendingUploadCount: effects.pendingGoogleDates().length,
        );
        effects.reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) effects.addStatus('同步失败，请稍后重试');
        return result;
      } finally {
        isSyncing = false;
      }
    }

    if (delay) {
      _debounceTimer = Timer(debounce, () {
        unawaited(executeSync().then<void>((_) {}));
      });
    } else {
      return await executeSync();
    }
    return null;
  }

  /// 手动同步所有待同步日期（用于个人中心“待同步”按钮）
  Future<SyncOperationResult?> synchronizeAllPendingCalendars() async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.googleCalendarSyncEnabled()) {
      effects.addStatus('Google 日历同步已关闭');
      return effects.googleCalendarSyncEnabled()
          ? const SyncOperationResult.skipped('Google 日历同步未执行')
          : const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (effects.overwriteInProgress()) {
      return const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();

    // 可能与自动同步并发：等待当前同步完成，避免手动点击被无声忽略
    var waitedMs = 0;
    while (isSyncing && waitedMs < 10000) {
      await Future.delayed(const Duration(milliseconds: 200));
      waitedMs += 200;
    }
    if (effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        isSyncing ||
        effects.overwriteInProgress()) {
      effects.addStatus("同步进行中，请稍后重试");
      return const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }

    if (!effects.googleSignedIn()) {
      effects.addStatus("未登录 Google 账号，无法同步");
      final result = SyncOperationResult.offline(
        '未登录 Google 账号，无法同步',
        pendingUploadCount: effects.pendingGoogleDates().length,
      );
      effects.reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return result;
    }

    final currentKey = effects.dateKeyOf(effects.currentDate());
    final pendingKeys = PendingSyncState.orderDates(
      {...effects.pendingGoogleDates(), currentKey},
      priorityDate: currentKey,
    );

    isSyncing = true;
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('Google 日历同步已取消');
      effects.reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return result;
    }

    try {
      effects.addStatus("SYNCING");

      var allSuccess = true;
      final failedDates = <String>[];
      for (final rawKey in pendingKeys) {
        if (_batchBlocked()) return cancellationResult();
        final dateKey = rawKey.trim();
        final parts = dateKey.split('-');
        if (parts.length != 3) continue;

        final year = int.tryParse(parts[0]);
        final month = int.tryParse(parts[1]);
        final day = int.tryParse(parts[2]);
        if (year == null || month == null || day == null) {
          // 异常 key 直接清掉，避免状态永远卡在“待同步”
          effects.clearGooglePending(rawKey);
          effects.setSyncDirty();
          allSuccess = false;
          failedDates.add(rawKey);
          continue;
        }

        final date = DateTime(year, month, day);
        final explicitlyPending = effects.pendingGoogleDates().contains(dateKey);
        final hadLocalState = _hasLocalScheduleState(dateKey);
        if (effects.isDisposed() ||
            effects.initializationFailed() ||
            effects.identityMutationInProgress() ||
            effects.overwriteJournalCleanupPending() ||
            effects.overwriteInProgress()) {
          return cancellationResult();
        }
        final result = await synchronizePendingGoogleDay(
          days: days,
          dateKey: dateKey,
          explicitlyPending: explicitlyPending,
          pull: () => imports.pullGoogleCalendarForDate(date, notify: false),
          canContinue: () =>
              effects.initialLoadFinished() &&
              !effects.isDisposed() &&
              !effects.initializationFailed() &&
              !effects.identityMutationInProgress() &&
              !effects.overwriteJournalCleanupPending() &&
              !effects.remoteViewTransitionInProgress() &&
              !effects.remoteViewEnabled() &&
              !effects.overwriteInProgress(),
          push: (slotsForDay) {
            if (_batchBlocked()) {
              return Future.value(false);
            }
            return effects.pushGoogleDay(slotsForDay, date);
          },
        );

        if (_batchBlocked()) return cancellationResult();

        final completeSuccess =
            result.pullSucceeded && result.pushSucceeded == true;
        if (completeSuccess) {
          effects.clearGooglePending(dateKey);
          effects.setSyncDirty();
        } else if (result.pushSucceeded == false || !result.pullSucceeded) {
          allSuccess = false;
          failedDates.add(dateKey);
          if (explicitlyPending || hadLocalState) {
            effects.markGooglePending(dateKey);
            effects.setSyncDirty();
          }
        }
      }

      if (_blocked()) return cancellationResult();
      final saved = await effects.saveData();
      if (_blocked() || !saved) {
        final result = SyncOperationResult.failed(
          'Google 日历同步状态保存失败，请稍后重试',
          pendingUploadCount: effects.pendingGoogleDates().length,
        );
        effects.reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        return result;
      }
      effects.notify();
      final isComplete = effects.pendingGoogleDates().isEmpty && allSuccess;
      final operationResult = isComplete
          ? const SyncOperationResult.success(message: 'Google 日历同步完成')
          : SyncOperationResult.failed(
              failedDates.isEmpty
                  ? 'Google 日历同步未完成，请稍后重试'
                  : 'Google 日历有 ${failedDates.length} 天同步失败，请稍后重试',
              pendingUploadCount: effects.pendingGoogleDates().length,
            );
      if (isComplete) {
        effects.addStatus("同步成功");
      } else {
        effects.addStatus(
          "部分同步失败（剩余${effects.pendingGoogleDates().length}天）",
        );
      }
      effects.reportSyncResult(
        SyncModule.googleCalendar,
        operationResult,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return operationResult;
    } catch (e, stackTrace) {
      effects.reportError('Google 日历批量同步失败', e, stackTrace);
      final result = SyncOperationResult.failed(
        'Google 日历同步失败：$e',
        pendingUploadCount: effects.pendingGoogleDates().length,
      );
      effects.reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      effects.addStatus('同步失败，请稍后重试');
      return result;
    } finally {
      isSyncing = false;
      unawaited(Future.delayed(const Duration(seconds: 3), () {
        effects.addStatus("IDLE");
      }));
    }
  }
}

/// Google 日历拉取 / 导入忽略所需的端口。
class GoogleCalendarImportEffects {
  const GoogleCalendarImportEffects({
    required this.addStatus,
    required this.currentDate,
    required this.dateKeyOf,
    required this.googleCalendarSyncEnabled,
    required this.googleSignedIn,
    required this.googleSyncGeneration,
    required this.identityMutationInProgress,
    required this.initialLoadFinished,
    required this.initializationFailed,
    required this.invalidateTargetDate,
    required this.isDisposed,
    required this.markSlotsDirty,
    required this.notify,
    required this.overwriteCleanupInProgress,
    required this.overwriteInProgress,
    required this.overwriteJournalCleanupPending,
    required this.pullGoogleDay,
    required this.remoteViewEnabled,
    required this.remoteViewTransitionInProgress,
    required this.saveData,
    required this.scheduleReady,
    required this.scheduleUserLoadFinished,
    required this.setCalendarDirty,
  });

  final void Function(String message) addStatus;
  final DateTime Function() currentDate;
  final String Function(DateTime date) dateKeyOf;
  final bool Function() googleCalendarSyncEnabled;
  final bool Function() googleSignedIn;
  final int Function() googleSyncGeneration;
  final bool Function() identityMutationInProgress;
  final bool Function() initialLoadFinished;
  final bool Function() initializationFailed;
  final void Function(String dateKey) invalidateTargetDate;
  final bool Function() isDisposed;
  final void Function(String dateKey) markSlotsDirty;
  final void Function() notify;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final Future<List<CalendarBlock>?> Function(DateTime day) pullGoogleDay;
  final bool Function() remoteViewEnabled;
  final bool Function() remoteViewTransitionInProgress;
  final Future<bool> Function() saveData;
  final bool Function() scheduleReady;
  final bool Function() scheduleUserLoadFinished;
  final void Function() setCalendarDirty;
}

/// 从 Google 拉取会议并合并进本地槽位、忽略导入与删除事件。
class GoogleImportCoordinator {
  GoogleImportCoordinator({
    required this.effects,
    required this.days,
    required this.editor,
    required this.ignoredCalendarImports,
  });

  final GoogleCalendarImportEffects effects;
  final ScheduleDayStore days;
  final ScheduleEditor editor;
  final Map<String, Set<String>> ignoredCalendarImports;

  int pullsInProgress = 0;

  /// 移除日历导入事件；返回是否真的清掉了一格。
  Future<void> dismissCalendarImportAt(int index, {DateTime? date}) async {
    if (!effects.scheduleReady() ||
        effects.overwriteCleanupInProgress()) {
      return;
    }
    final targetDate = date ?? effects.currentDate();
    final dateKey = effects.dateKeyOf(targetDate);
    final daySlots = days.ensure(dateKey);

    final label = daySlots[index].label ?? '';
    int start = index;
    while (start > 0 &&
        daySlots[start - 1].isFromCalendar &&
        daySlots[start - 1].label == label) {
      start--;
    }
    int end = index + 1;
    while (end < daySlots.length &&
        daySlots[end].isFromCalendar &&
        daySlots[end].label == label) {
      end++;
    }

    final rangeStart = _slotIndexToDateTime(start, targetDate);
    final rangeEnd = _slotIndexToDateTime(end, targetDate);
    final eventId = daySlots[index].calendarEventId;
    for (var i = 0; i < daySlots.length; i++) {
      final sameEvent = eventId != null &&
          eventId.isNotEmpty &&
          daySlots[i].calendarEventId == eventId;
      final inRange = i >= start &&
          i < end &&
          daySlots[i].isFromCalendar &&
          daySlots[i].label == label;
      if (sameEvent || inRange) {
        editor.clearSlotAt(daySlots, i, markDeleted: true);
      }
    }

    effects.markSlotsDirty(dateKey);
    effects.setCalendarDirty();
    effects.invalidateTargetDate(dateKey);
    if (!effects.isDisposed()) effects.notify();

    // Publish the tombstone immediately so callers see a synchronous local
    // deletion. The network deletion and any ignore marker are persisted below.
    final initialSave = effects.saveData();
    var resolvedEventId = eventId;
    if (resolvedEventId == null || resolvedEventId.isEmpty) {
      resolvedEventId = await _resolveGoogleEventId(
        label,
        rangeStart,
        rangeEnd,
        targetDate,
      );
    }
    if (effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.overwriteJournalCleanupPending()) {
      return;
    }

    var needsSecondSave = false;
    if (resolvedEventId != null && resolvedEventId.isNotEmpty) {
      final deleted = await GoogleCalendarService.deleteExternalEvent(
        resolvedEventId,
      );
      if (effects.isDisposed() ||
          effects.initializationFailed() ||
          effects.overwriteJournalCleanupPending()) {
        return;
      }
      if (!deleted) {
        ignoredCalendarImports
            .putIfAbsent(dateKey, () => {})
            .add(resolvedEventId);
        needsSecondSave = true;
        effects.addStatus("删除 Google 日历事件失败");
      }
    } else {
      ignoredCalendarImports.putIfAbsent(dateKey, () => {}).add(
            _calendarBlockFingerprint(label, rangeStart, rangeEnd),
          );
      needsSecondSave = true;
    }

    final saved = await initialSave;
    if (!saved ||
        effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.overwriteJournalCleanupPending()) {
      return;
    }
    if (needsSecondSave) {
      final ignoredSaved = await effects.saveData();
      if (!ignoredSaved || effects.isDisposed()) return;
      effects.notify();
    }
  }

  Future<String?> _resolveGoogleEventId(
    String title,
    DateTime rangeStart,
    DateTime rangeEnd,
    DateTime targetDate,
  ) async {
    if (!effects.scheduleReady() ||
        effects.overwriteCleanupInProgress()) {
      return null;
    }
    final blocks = await GoogleCalendarService.fetchExternalEvents(targetDate);
    if (blocks == null ||
        effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.overwriteJournalCleanupPending()) {
      return null;
    }

    for (final block in blocks) {
      if (block.title != title) continue;
      if (block.eventId == null || block.eventId!.isEmpty) continue;
      if (block.start.isAtSameMomentAs(rangeStart) &&
          block.end.isAtSameMomentAs(rangeEnd)) {
        return block.eventId;
      }
      if (!block.end.isAfter(rangeStart) || !block.start.isBefore(rangeEnd)) {
        continue;
      }
      return block.eventId;
    }
    return null;
  }

  String _calendarBlockFingerprint(
    String title,
    DateTime start,
    DateTime end,
  ) =>
      'fp:$title|${start.millisecondsSinceEpoch}|${end.millisecondsSinceEpoch}';

  bool _isCalendarBlockIgnored(String dateKey, CalendarBlock block) {
    final ignored = ignoredCalendarImports[dateKey];
    if (ignored == null || ignored.isEmpty) return false;
    if (block.eventId != null &&
        block.eventId!.isNotEmpty &&
        ignored.contains(block.eventId)) {
      return true;
    }
    return ignored.contains(_calendarBlockFingerprint(
      block.title,
      block.start,
      block.end,
    ));
  }

  DateTime _slotIndexToDateTime(int index, [DateTime? date]) {
    final d = date ?? effects.currentDate();
    return DateTime(d.year, d.month, d.day, index ~/ 6, (index % 6) * 10);
  }

  Future<void> pullGoogleCalendarForCurrentDate() async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.googleCalendarSyncEnabled()) {
      return;
    }
    await pullGoogleCalendarForDate(effects.currentDate());
  }

  /// 从 Google 拉取外部会议并合并到指定日期；未登录 Google 时返回 false
  Future<bool> pullGoogleCalendarForDate(
    DateTime date, {
    bool notify = true,
    int? syncGeneration,
  }) async {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed() ||
        effects.isDisposed() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.googleCalendarSyncEnabled()) {
      return false;
    }
    if (syncGeneration != null &&
        syncGeneration != effects.googleSyncGeneration()) {
      return false;
    }
    if (!effects.googleSignedIn()) return false;
    if (effects.identityMutationInProgress() ||
        effects.overwriteInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return false;
    }

    pullsInProgress++;
    try {
      final blocks = await effects.pullGoogleDay(date);
      if (blocks == null ||
          effects.isDisposed() ||
          effects.initializationFailed() ||
          effects.identityMutationInProgress() ||
          effects.overwriteJournalCleanupPending() ||
          effects.remoteViewTransitionInProgress() ||
          effects.remoteViewEnabled() ||
          (syncGeneration != null &&
              syncGeneration != effects.googleSyncGeneration()) ||
          effects.overwriteInProgress()) {
        return false;
      }
      final dateKey = effects.dateKeyOf(date);
      mergeCalendarBlocksIntoDay(
        slots: days.ensure(dateKey),
        blocks: blocks,
        day: date,
        isIgnored: (block) => _isCalendarBlockIgnored(dateKey, block),
      );
      effects.markSlotsDirty(dateKey);
      effects.invalidateTargetDate(dateKey);
      final saved = await effects.saveData();
      if (effects.isDisposed() ||
          effects.initializationFailed() ||
          effects.identityMutationInProgress() ||
          effects.overwriteJournalCleanupPending() ||
          effects.remoteViewTransitionInProgress() ||
          effects.remoteViewEnabled() ||
          (syncGeneration != null &&
              syncGeneration != effects.googleSyncGeneration()) ||
          effects.overwriteInProgress() ||
          !saved) {
        return false;
      }
      if (notify) effects.notify();
      return true;
    } finally {
      pullsInProgress--;
    }
  }
}
