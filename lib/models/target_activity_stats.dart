/// 一段连续达标/连续记录区间。
///
/// 纯数据：由 `TargetStatsService` 计算，界面只负责渲染。
class TargetStreak {
  final DateTime startDate;
  final DateTime endDate;
  final int days;

  const TargetStreak({
    required this.startDate,
    required this.endDate,
    required this.days,
  });
}

/// 目标最近一段时间的活动汇总。
///
/// 连续记录、星期分布、最新记录月与 12 个月频率矩阵都是同一批 365 天遍历的
/// 产物，一次算完一起返回，避免界面层各算各的、缓存各失效各的。
class TargetActivityStats {
  /// 连续区间，按天数从多到少排序。
  final List<TargetStreak> streaks;

  /// weekday（1 = 周一 … 7 = 周日）→ 完成天数；7 个键始终存在。
  final Map<int, int> weekdayCounts;

  /// 最近一次有记录的月份（当月 1 日）；完全没有记录时为 null。
  final DateTime? latestRecordMonth;

  /// weekday → 最近 N 个月每月的完成次数（由旧到新）。
  final Map<int, List<int>> monthlyWeekdayCounts;

  const TargetActivityStats({
    required this.streaks,
    required this.weekdayCounts,
    required this.latestRecordMonth,
    required this.monthlyWeekdayCounts,
  });

  static const empty = TargetActivityStats(
    streaks: <TargetStreak>[],
    weekdayCounts: <int, int>{},
    latestRecordMonth: null,
    monthlyWeekdayCounts: <int, List<int>>{},
  );
}
