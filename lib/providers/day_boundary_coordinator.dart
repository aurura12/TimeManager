import 'dart:async';

import '../utils/local_day_range.dart';

/// 跨日推进与切日补拉需要的宿主端口。
class DayBoundaryEffects {
  const DayBoundaryEffects({
    required this.isDisposed,
    required this.initializationFailed,
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.allowScheduleNavigation,
    required this.hasSelectedScheduleUser,
    required this.currentDate,
    required this.dateKeyOf,
    required this.goToDate,
    required this.onScheduleCommitted,
    required this.bumpPullRevision,
    required this.remoteViewEnabled,
    required this.pullRemoteViewSchedules,
    required this.scheduleDatesForView,
    required this.usesDesktopScheduleView,
    required this.pullScheduleDate,
  });

  final bool Function() isDisposed;
  final bool Function() initializationFailed;
  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() allowScheduleNavigation;
  final bool Function() hasSelectedScheduleUser;
  final DateTime Function() currentDate;
  final String Function(DateTime date) dateKeyOf;
  final void Function(DateTime date) goToDate;
  final void Function() onScheduleCommitted;
  final int Function() bumpPullRevision;
  final bool Function() remoteViewEnabled;
  final void Function({
    required int requestRevision,
    required bool showProgress,
  }) pullRemoteViewSchedules;
  final List<DateTime> Function(DateTime date, {required bool desktop})
      scheduleDatesForView;
  final bool Function() usesDesktopScheduleView;
  final Future<void> Function(
    DateTime date, {
    required int requestRevision,
    required bool showProgress,
  }) pullScheduleDate;
}

/// 跨日推进与切日后的日程补拉。
///
/// 只持有「上一次认识的今天」这一份基线，不碰定时器与对账流程。
class DayBoundaryCoordinator {
  DayBoundaryCoordinator({
    required this.effects,
  }) : lastKnownToday = localDayOf(effects.currentDate());

  final DayBoundaryEffects effects;

  DateTime lastKnownToday;

  /// 只在用户没有主动翻到历史日期时跟随；返回是否真的切换。
  ///
  /// 导航被身份切换 / 覆盖恢复挡住时返回 false 且不更新基线，下次检查会重试。
  bool advanceToTodayIfNeeded({DateTime? now}) {
    if (effects.isDisposed() || effects.initializationFailed()) return false;
    final today = localDayOf(now ?? DateTime.now());
    final previousToday = lastKnownToday;
    if (isSameLocalDay(today, previousToday)) return false;
    if (!isSameLocalDay(effects.currentDate(), previousToday)) {
      // 用户停留在历史日期：只推进基线，避免之后每一轮都重复判断。
      lastKnownToday = today;
      return false;
    }
    if (!effects.allowScheduleNavigation()) return false;
    lastKnownToday = today;
    effects.goToDate(today);
    effects.onScheduleCommitted();
    return true;
  }

  /// 各平台切日/初始化后的日程拉取：
  /// 远程视图开启时拉取对方可见日期；否则拉取当前日期"自己身份"的日程并合并（union）。
  /// Windows 拉取三列，Android 拉取当前选中日，失败静默，不打断用户操作。
  void pullOwnScheduleOnDateChange() {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed()) {
      return;
    }
    if (!effects.hasSelectedScheduleUser()) return;
    final requestRevision = effects.bumpPullRevision();
    if (effects.remoteViewEnabled()) {
      effects.pullRemoteViewSchedules(
        requestRevision: requestRevision,
        showProgress: false,
      );
    } else {
      for (final date in _visibleDates()) {
        unawaited(effects.pullScheduleDate(
          date,
          requestRevision: requestRevision,
          showProgress: false,
        ));
      }
    }
  }

  List<DateTime> _visibleDates() => effects.scheduleDatesForView(
        effects.currentDate(),
        desktop: effects.usesDesktopScheduleView(),
      );
}