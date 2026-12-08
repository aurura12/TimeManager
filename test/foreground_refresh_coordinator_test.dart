import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/providers/auto_refresh_coordinator.dart';
import 'package:time_manager/providers/day_boundary_coordinator.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

({DayBoundaryCoordinator day, AutoRefreshCoordinator auto, List<DateTime> goToCalls, void Function(bool) setAllow, void Function(DateTime) setCurrent}) _fixture({
  DateTime? today,
  DateTime? current,
  bool allowNavigation = true,
  Duration? refreshInterval,
}) {
  final goToCalls = <DateTime>[];
  var allow = allowNavigation;
  var activeDate = today ?? DateTime(2026, 1, 1);
  final day = DayBoundaryCoordinator(
    effects: DayBoundaryEffects(
      isDisposed: () => false,
      initializationFailed: () => false,
      initialLoadFinished: () => true,
      scheduleUserLoadFinished: () => true,
      allowScheduleNavigation: () => allow,
      hasSelectedScheduleUser: () => false,
      currentDate: () => current ?? activeDate,
      dateKeyOf: (date) =>
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      goToDate: goToCalls.add,
      onScheduleCommitted: () {},
      bumpPullRevision: () => 1,
      remoteViewEnabled: () => false,
      pullRemoteViewSchedules:
          ({required requestRevision, required showProgress}) {},
      scheduleDatesForView: (date, {required desktop}) => [date],
      usesDesktopScheduleView: () => false,
      pullScheduleDate: (_, {required requestRevision, required showProgress}) async {},
    ),
  );
  final auto = AutoRefreshCoordinator(
    effects: AutoRefreshEffects(
      isDisposed: () => false,
      initializationFailed: () => false,
      initialLoadFinished: () => true,
      scheduleUserLoadFinished: () => true,
      isAppForeground: () => true,
      remoteViewEnabled: () => false,
      remoteViewTransitionInProgress: () => false,
      hasSelectedScheduleUser: () => false,
      currentUserCode: () => 'j',
      overwriteInProgress: () => false,
      overwriteCleanupInProgress: () => false,
      overwriteJournalCleanupPending: () => false,
      identityMutationInProgress: () => false,
      hasScheduleSyncInFlight: () => false,
      isAnyScheduleSyncBlocked: () => false,
      canContinueScheduleSync: (_) => true,
      currentDate: () => current ?? activeDate,
      dateKeyOf: (date) =>
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      normalizeDateKey: (key) => key,
      scheduleDatesForView: (date, {required desktop}) => [date],
      usesDesktopScheduleView: () => false,
      syncChecking: () => false,
      setSyncChecking: (_) {},
      bumpPullRevision: () => 1,
      pendingGiteeDates: () => const {},
      pendingGiteeOwners: () => const {},
      pendingGiteeKeys: () => <String>{},
      markScheduleGiteePendingWithoutScheduling: (_) {},
      flushPendingGiteeSync: () async {},
      pullDay: (_, __, {required userCode}) async =>
          (success: false, changed: false, sha: null),
      pullScheduleDate: (_, {required requestRevision, required showProgress}) async {},
      setSyncDirty: () {},
      saveData: () async => true,
      notify: () {},
      logInfo: (_, {source = 'test'}) {},
      autoRefreshInterval: () => refreshInterval,
    ),
    days: ScheduleDayStore(),
    dependencies: ScheduleSyncDependencies.production(),
    log: AppLogService(),
  );
  return (
    day: day,
    auto: auto,
    goToCalls: goToCalls,
    setAllow: (value) => allow = value,
    setCurrent: (value) => activeDate = value,
  );
}

void main() {
  test('用户停留在历史日期时只推进跨日基线，不抢走视图', () {
    final f = _fixture(today: DateTime(2026, 1, 1));
    f.setCurrent(DateTime(2025, 12, 31)); // 用户翻到了历史日期

    final advanced =
        f.day.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2));

    expect(advanced, isFalse);
    expect(f.goToCalls, isEmpty);
  });

  test('导航被挡住时不更新基线，下次可以重试', () {
    final f = _fixture(allowNavigation: false);

    expect(
      f.day.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2)),
      isFalse,
    );
    expect(f.goToCalls, isEmpty);

    // 基线未推进，导航放开后同一天再次检查仍会尝试。
    f.setAllow(true);
    expect(
      f.day.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2)),
      isTrue,
    );
    expect(f.goToCalls, hasLength(1));
  });

  test('前台定时器可按需创建并停止', () {
    final f = _fixture(refreshInterval: const Duration(hours: 1));

    f.auto.ensureAutoRefreshTimer();
    expect(f.auto.hasAutoRefreshTimer, isTrue);

    f.auto.stopAutoRefreshTimer();
    expect(f.auto.hasAutoRefreshTimer, isFalse);
  });
}