import '../models/target.dart';
import '../models/target_activity_stats.dart';
import '../models/target_progress.dart';
import '../models/target_stats_cache.dart';
import '../models/time_point_status.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import '../utils/time_parsing.dart';
import 'target_progress_calculator.dart';

/// 目标统计：按时间块计算某天/某周期的完成值、时间点状态与达标率。
///
/// 只做计算与缓存，不持有日程或分类状态；读取能力通过构造参数注入，
/// 状态层（TimeProvider）只需提供「某天槽位」「有记录的日期」「槽位是否
/// 计入目标」三件事。这样统计逻辑可以脱离 Flutter 与 SharedPreferences 单测。
class TargetStatsService {
  TargetStatsService({
    required List<TimeSlot> Function(String dateKey) slotsOnDate,
    required Iterable<String> Function() recordedDateKeys,
    required bool Function(TimeSlot slot, Target target) slotMatchesTarget,
    TargetStatsCache? cache,
  })  : _slotsOnDate = slotsOnDate,
        _recordedDateKeys = recordedDateKeys,
        _slotMatchesTarget = slotMatchesTarget,
        _cache = cache ?? TargetStatsCache();

  final List<TimeSlot> Function(String dateKey) _slotsOnDate;
  final Iterable<String> Function() _recordedDateKeys;
  final bool Function(TimeSlot slot, Target target) _slotMatchesTarget;
  final TargetStatsCache _cache;

  /// 365 天汇总结果的缓存：每个目标每种窗口只保留当天的一份。
  /// 逐日结果已由 [_cache] 缓存，这里避免每次 build 重新遍历一年。
  final Map<String, ({String dayKey, TargetActivityStats stats})>
      _activityCache = {};
  int _activityCacheRevision = -1;

  /// 缓存版本号：任何失效操作都会递增，供 UI 判断是否需要重算。
  int get revision => _cache.revision;

  void invalidate() => _cache.invalidate();

  void invalidateDate(String dateKey) => _cache.invalidateDate(dateKey);

  /// 时长以小时计，次数按连续的匹配时间块计；缓存随日期编辑失效。
  double valueOnDate(Target target, DateTime date) {
    final key = scheduleDateKeyOf(date);
    final cached = _cache.getCachedCount(target.id, key);
    if (cached != null) return cached;
    final slots = _slotsOnDate(key);
    var value = 0.0;
    var inBlock = false;
    for (final slot in slots) {
      final matches = _slotMatchesTarget(slot, target);
      if (target.type == TargetType.frequency) {
        if (matches && !inBlock) value++;
        inBlock = matches;
      } else if (matches) {
        value += 10;
      }
    }
    if (target.type != TargetType.frequency) value /= 60;
    _cache.cacheCount(target.id, key, value);
    return value;
  }

  /// 目标在指定日期首次命中的时间块分钟数；没有记录返回 null。
  int? firstMinute(Target target, DateTime date) {
    final slots = _slotsOnDate(scheduleDateKeyOf(date));
    final start =
        target.startTime.isNotEmpty ? parseMinuteOfDay(target.startTime) : 0;
    final end =
        target.endTime.isNotEmpty ? parseMinuteOfDay(target.endTime) : 1440;
    int? first;
    for (final slot in slots) {
      final minute = slot.hour * 60 + slot.minute10 * 10;
      if (_slotMatchesTarget(slot, target) &&
          minute >= start &&
          minute < end &&
          (first == null || minute < first)) {
        first = minute;
      }
    }
    return first;
  }

  /// 时间点使用有效区间内的首次记录，兼容旧版少于/超过条件。
  TimePointStatus timePointStatus(Target target, DateTime date) {
    final key = scheduleDateKeyOf(date);
    final cached = _cache.getCachedTimePointStatus(target.id, key);
    if (cached != null) return cached;
    final first = firstMinute(target, date);
    var status = TimePointStatus.notDone;
    if (first != null) {
      final goal = parseMinuteOfDay(target.targetTime);
      final before =
          target.compareType.contains('前') || target.compareType.contains('少');
      final matches = before ? first <= goal : first >= goal;
      status = matches ? TimePointStatus.onTime : TimePointStatus.late;
    }
    _cache.cacheTimePointStatus(target.id, key, status);
    return status;
  }

  TargetProgress progressForPeriod(
    Target target,
    TargetPeriodRange period,
    DateTime now,
  ) {
    if (target.type == TargetType.timePoint) {
      final first = firstMinute(target, period.start);
      return TargetProgressCalculator.evaluate(
        target: target,
        period: period,
        now: now,
        value: timePointStatus(target, period.start) == TimePointStatus.onTime
            ? 1
            : 0,
        hasRecords: first != null,
        firstMinute: first,
      );
    }
    var value = 0.0;
    if (period.isValid) {
      for (var date = period.start;
          date.isBefore(period.end);
          date = TargetProgressCalculator.nextDay(date)) {
        value += valueOnDate(target, date);
      }
    }
    return TargetProgressCalculator.evaluate(
      target: target,
      period: period,
      now: now,
      value: value,
      hasRecords: value > 0,
    );
  }

  /// 卡片与日期明细共用完整周期的进度。
  TargetProgress progress(Target target, {DateTime? date, DateTime? now}) {
    final clock = now ?? DateTime.now();
    return progressForPeriod(
      target,
      TargetProgressCalculator.periodFor(target, date ?? clock),
      clock,
    );
  }

  /// 多日目标的日期格只显示当天记录；每日目标才显示当天的达标状态。
  TargetProgress dayProgress(Target target, DateTime date, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    final period = TargetProgressCalculator.periodFor(target, date);
    if (period.isDaily || target.type == TargetType.timePoint) {
      if (!period.contains(TargetProgressCalculator.day(date))) {
        return TargetProgress(
            target: target,
            period: period,
            value: 0,
            goal: target.type == TargetType.duration
                ? target.durationHours
                : target.frequencyCount.toDouble(),
            hasRecords: false,
            status: TargetProgressStatus.outsidePeriod);
      }
      return progressForPeriod(target, period, clock);
    }
    final inside = period.contains(TargetProgressCalculator.day(date));
    final value = inside ? valueOnDate(target, date) : 0.0;
    return TargetProgress(
      target: target,
      period: period,
      value: value,
      goal: target.type == TargetType.duration
          ? target.durationHours
          : target.frequencyCount.toDouble(),
      hasRecords: value > 0,
      recordOnly: true,
      status: !period.isValid
          ? TargetProgressStatus.invalid
          : !inside
              ? TargetProgressStatus.outsidePeriod
              : value > 0
                  ? TargetProgressStatus.inProgress
                  : TargetProgressStatus.notRecorded,
    );
  }

  /// 已记录周期中的达标率；等于/少于目标只统计已经结束的周期。
  double achievementRate(Target target, DateTime start, DateTime end,
      {DateTime? now}) {
    final clock = now ?? DateTime.now();
    var recorded = 0;
    var achieved = 0;
    for (final period
        in TargetProgressCalculator.periodsInRange(target, start, end)) {
      // 历史图按周期结束日归属月份，避免同一周/年被重复计入多个柱。
      final last =
          DateTime(period.end.year, period.end.month, period.end.day - 1);
      if (last.isBefore(start) ||
          !last.isBefore(end) ||
          period.start.isAfter(clock)) {
        continue;
      }
      if (target.type != TargetType.timePoint &&
          (target.compareType == '少于' || target.compareType == '等于') &&
          !period.isFinishedAt(clock)) {
        continue;
      }
      final progress = progressForPeriod(target, period, clock);
      if (!progress.hasRecords) continue;
      recorded++;
      if (progress.isAchieved) achieved++;
    }
    return recorded > 0 ? achieved / recorded : 0;
  }

  /// 累计达标 / 有记录的天数（目标卡片展示用）。
  int persistenceDays(Target target) {
    var count = 0;
    for (final key in _recordedDateKeys()) {
      final date = parseScheduleDateKey(key);
      if (date == null) continue;
      final progress = dayProgress(target, date);
      if (progress.recordOnly ? progress.hasRecords : progress.isAchieved) {
        count++;
      }
    }
    return count;
  }

  // --- 365 天活动汇总 ---

  /// 目标最近 [windowDays] 天的连续区间、星期分布与月度频率矩阵。
  ///
  /// 三项结果来自同一批逐日判定，一次算完一起返回。缓存由 [_cache] 的版本号
  /// 驱动：数据一变，逐日结果与汇总结果一起失效；同一天内重复 build 直接
  /// 复用上一次的遍历结果。
  TargetActivityStats activityStats(
    Target target, {
    DateTime? now,
    int windowDays = 365,
    int months = 12,
  }) {
    final today = TargetProgressCalculator.day(now ?? DateTime.now());
    if (_activityCacheRevision != _cache.revision) {
      _activityCache.clear();
      _activityCacheRevision = _cache.revision;
    }
    final dayKey = scheduleDateKeyOf(today);
    final key = '${target.id}|$windowDays|$months';
    final cached = _activityCache[key];
    if (cached != null && cached.dayKey == dayKey) return cached.stats;
    final stats = _buildActivityStats(target, today, windowDays, months);
    _activityCache[key] = (dayKey: dayKey, stats: stats);
    return stats;
  }

  /// 每日格子口径：多日目标看当天是否有记录，每日目标看当天是否达标。
  bool _isCompletedOnDate(Target target, DateTime date) {
    final progress = dayProgress(target, date);
    return progress.recordOnly ? progress.hasRecords : progress.isAchieved;
  }

  TargetActivityStats _buildActivityStats(
    Target target,
    DateTime today,
    int windowDays,
    int months,
  ) {
    final completionDates = <DateTime>[];
    for (var i = 0; i < windowDays; i++) {
      final date = DateTime(today.year, today.month, today.day - i);
      if (_isCompletedOnDate(target, date)) completionDates.add(date);
    }

    // 7 个键始终存在，频率图才能画出完整的一周。
    final weekdayCounts = <int, int>{
      for (var weekday = 1; weekday <= 7; weekday++) weekday: 0,
    };
    for (final date in completionDates) {
      weekdayCounts[date.weekday] = weekdayCounts[date.weekday]! + 1;
    }

    final latestRecordMonth = _latestRecordMonth(target, today, windowDays);
    final endMonth = latestRecordMonth ?? DateTime(today.year, today.month, 1);

    return TargetActivityStats(
      streaks: _buildStreaks(completionDates),
      weekdayCounts: weekdayCounts,
      latestRecordMonth: latestRecordMonth,
      monthlyWeekdayCounts: _monthlyWeekdayCounts(target, endMonth, months),
    );
  }

  DateTime? _latestRecordMonth(
    Target target,
    DateTime today,
    int windowDays,
  ) {
    for (var i = 0; i < windowDays; i++) {
      final date = DateTime(today.year, today.month, today.day - i);
      if (dayProgress(target, date).hasRecords) {
        return DateTime(date.year, date.month, 1);
      }
    }
    return null;
  }

  /// 连续区间按天数从多到少排序；单日不算一段。
  List<TargetStreak> _buildStreaks(List<DateTime> completionDates) {
    if (completionDates.isEmpty) return const <TargetStreak>[];
    final sortedDates = completionDates..sort((a, b) => a.compareTo(b));
    final streaks = <TargetStreak>[];
    var streakStart = sortedDates.first;
    var streakEnd = sortedDates.first;
    var streakDays = 1;

    for (var i = 1; i < sortedDates.length; i++) {
      if (sortedDates[i] == TargetProgressCalculator.nextDay(streakEnd)) {
        streakEnd = sortedDates[i];
        streakDays++;
      } else {
        if (streakDays > 1) {
          streaks.add(TargetStreak(
            startDate: streakStart,
            endDate: streakEnd,
            days: streakDays,
          ));
        }
        streakStart = sortedDates[i];
        streakEnd = sortedDates[i];
        streakDays = 1;
      }
    }

    if (streakDays > 1) {
      streaks.add(TargetStreak(
        startDate: streakStart,
        endDate: streakEnd,
        days: streakDays,
      ));
    }

    streaks.sort((a, b) => b.days.compareTo(a.days));
    return streaks;
  }

  /// weekday → 最近 [months] 个月每月的完成次数（由旧到新）。
  Map<int, List<int>> _monthlyWeekdayCounts(
    Target target,
    DateTime endMonth,
    int months,
  ) {
    final matrix = <int, List<int>>{};
    for (var weekday = 1; weekday <= 7; weekday++) {
      final row = <int>[];
      for (var index = 0; index < months; index++) {
        final offset = months - 1 - index;
        final monthStart = DateTime(endMonth.year, endMonth.month - offset, 1);
        final monthEnd =
            DateTime(endMonth.year, endMonth.month - offset + 1, 0);
        var count = 0;
        for (var date = monthStart;
            !date.isAfter(monthEnd);
            date = TargetProgressCalculator.nextDay(date)) {
          if (date.weekday == weekday && _isCompletedOnDate(target, date)) {
            count++;
          }
        }
        row.add(count);
      }
      matrix[weekday] = row;
    }
    return matrix;
  }
}
