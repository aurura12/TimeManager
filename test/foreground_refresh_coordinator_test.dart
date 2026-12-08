import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/providers/foreground_refresh_coordinator.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

({ForegroundRefreshCoordinator coordinator, List<DateTime> goToCalls, void Function(bool) setAllow, void Function(DateTime) setCurrent}) _fixture({
  DateTime? today,
  DateTime? current,
  bool allowNavigation = true,
  Duration? refreshInterval,
}) {
  final goToCalls = <DateTime>[];
  var allow = allowNavigation;
  var activeDate = today ?? DateTime(2026, 1, 1);
  final coordinator = ForegroundRefreshCoordinator(
    effects: ForegroundRefreshEffects(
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
      allowScheduleNavigation: () => allow,
      usesDesktopScheduleView: () => false,
      canContinueScheduleSync: (_) => true,
      currentDate: () => current ?? activeDate,
      dateKeyOf: (date) =>
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      normalizeDateKey: (key) => key,
      scheduleDatesForView: (date, {required desktop}) => [date],
      goToDate: goToCalls.add,
      syncChecking: () => false,
      setSyncChecking: (_) {},
      pullRevision: () => 0,
      bumpPullRevision: () => 1,
      pendingGiteeDates: () => const {},
      pendingGiteeOwners: () => const {},
      pendingGiteeKeys: () => <String>{},
      markScheduleGiteePendingWithoutScheduling: (_) {},
      flushPendingGiteeSync: () async {},
      pullDay: (_, __, {required userCode}) async =>
          (success: false, changed: false, sha: null),
      pullScheduleDate: (_, {required requestRevision, required showProgress}) async {},
      pullRemoteViewSchedules:
          ({required requestRevision, required showProgress}) {},
      setSyncDirty: () {},
      saveData: () async => true,
      notify: () {},
      logInfo: (_, {source = 'test'}) {},
      onScheduleCommitted: () {},
      autoRefreshInterval: () => refreshInterval,
    ),
    days: ScheduleDayStore(),
    dependencies: ScheduleSyncDependencies.production(),
    log: AppLogService(),
  );
  return (
    coordinator: coordinator,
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
        f.coordinator.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2));

    expect(advanced, isFalse);
    expect(f.goToCalls, isEmpty);
  });

  test('导航被挡住时不更新基线，下次可以重试', () {
    final f = _fixture(allowNavigation: false);

    expect(
      f.coordinator.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2)),
      isFalse,
    );
    expect(f.goToCalls, isEmpty);

    // 基线未推进，导航放开后同一天再次检查仍会尝试。
    f.setAllow(true);
    expect(
      f.coordinator.advanceToTodayIfNeeded(now: DateTime(2026, 1, 2)),
      isTrue,
    );
    expect(f.goToCalls, hasLength(1));
  });

  test('前台定时器可按需创建并停止', () {
    final f = _fixture(refreshInterval: const Duration(hours: 1));

    f.coordinator.ensureAutoRefreshTimer();
    expect(f.coordinator.hasAutoRefreshTimer, isTrue);

    f.coordinator.stopAutoRefreshTimer();
    expect(f.coordinator.hasAutoRefreshTimer, isFalse);
  });
}
