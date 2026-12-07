import '../models/target.dart';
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
}
