import '../../models/category.dart';
import '../../models/daily_statistics.dart';
import '../../models/event_history_item.dart';
import '../../models/search_result.dart';
import '../../models/target.dart';
import '../../models/target_activity_stats.dart';
import '../../models/target_progress.dart';
import '../../models/time_point_status.dart';
import '../../models/time_slot.dart';
import '../../services/event_history_service.dart';
import '../../services/schedule_search_service.dart';
import '../../services/schedule_read_view.dart';
import '../../services/schedule_statistics_service.dart';
import '../../services/target_history_service.dart';
import '../../services/target_stats_service.dart';
import 'domain_effects.dart';

/// 统计、事件历史、搜索与目标进度：只读投影，不写任何状态。
///
/// 五个服务用共享状态的只读闭包构造；跨域查询（找分类、删除关系、目标匹配）
/// 经 [ScheduleDomainEffects] 注入，因此这一域没有任何副作用。
class StatisticsController {
  StatisticsController({
    required this.schedule,
    required this.categories,
    required this.effects,
  }) {
    _targetStats = TargetStatsService(
      slotsOnDate: (dateKey) =>
          schedule.slotsForDateKey(dateKey) ?? const <TimeSlot>[],
      recordedDateKeys: () => schedule.recordedDateKeys,
      slotMatchesTarget: effects.slotMatchesTarget,
    );
    _targetHistory = TargetHistoryService(
      slotsOnDate: (dateKey) =>
          schedule.slotsForDateKey(dateKey) ?? const <TimeSlot>[],
      recordedDateKeys: () => schedule.recordedDateKeys,
      slotMatchesTarget: effects.slotMatchesTarget,
    );
    _search = ScheduleSearchService(
      slotsOnDate: (dateKey) =>
          schedule.slotsForDateKey(dateKey) ?? const <TimeSlot>[],
      recordedDateKeys: () => schedule.recordedDateKeys,
      findCategoryById: effects.findCategoryById,
    );
    _statistics = ScheduleStatisticsService(
      slotsOnDate: (dateKey) =>
          schedule.slotsForDateKey(dateKey) ?? const <TimeSlot>[],
      recordedDateKeys: () => schedule.recordedDateKeys,
      categories: categories,
      deletedRelations: effects.effectiveDeletedRelations,
    );
    _eventHistory = EventHistoryService(
      slotsOnDate: (dateKey) =>
          schedule.slotsForDateKey(dateKey) ?? const <TimeSlot>[],
      dateKeys: () => schedule.recordedDateKeys,
      categories: categories,
      deletedRelations: effects.effectiveDeletedRelations,
      isDeletedEventName: effects.isDeletedEventName,
    );
  }

  final ScheduleReadView schedule;
  final List<Category> Function() categories;
  final ScheduleDomainEffects effects;

  late final TargetStatsService _targetStats;
  late final TargetHistoryService _targetHistory;
  late final ScheduleSearchService _search;
  late final ScheduleStatisticsService _statistics;
  late final EventHistoryService _eventHistory;

  /// 时长以小时计，次数按连续的匹配时间块计；缓存随日期编辑失效。
  double getTargetValueOnDate(Target target, DateTime date) =>
      _targetStats.valueOnDate(target, date);

  int? getTargetFirstMinute(Target target, DateTime date) =>
      _targetStats.firstMinute(target, date);

  /// 时间点使用有效区间内的首次记录，兼容旧版少于/超过条件。
  TimePointStatus getTimePointStatus(Target target, DateTime date) =>
      _targetStats.timePointStatus(target, date);

  /// 卡片与日期明细共用完整周期的进度。
  TargetProgress getTargetProgress(Target target,
          {DateTime? date, DateTime? now}) =>
      _targetStats.progress(target, date: date, now: now);

  /// 多日目标的日期格只显示当天记录；每日目标才显示当天的达标状态。
  TargetProgress getTargetDayProgress(Target target, DateTime date,
          {DateTime? now}) =>
      _targetStats.dayProgress(target, date, now: now);

  /// 已记录周期中的达标率；等于/少于目标只统计已经结束的周期。
  double getTargetAchievementRate(Target target, DateTime start, DateTime end,
          {DateTime? now}) =>
      _targetStats.achievementRate(target, start, end, now: now);

  int getTargetPersistenceDays(Target target) =>
      _targetStats.persistenceDays(target);

  /// 连续区间、星期分布与月度频率矩阵：同一批逐日判定的汇总结果。
  TargetActivityStats getTargetActivityStats(Target target, {DateTime? now}) =>
      _targetStats.activityStats(target, now: now);

  /// 目标的历史记录，合并连续时间块。
  Map<String, List<String>> getTargetHistory(Target target) =>
      _targetHistory.build(target);

  /// 兼容旧调用方，所有端的数值与状态统一走相同周期解析。
  double calculateTargetProgress(Target target) =>
      _targetStats.progress(target).value;

  /// 按日期升序返回每日总时长与不同事件数，供趋势图复用独立缓存。
  List<DailyStatistics> getDailyStatistics(DateTime start, DateTime end) =>
      _statistics.daily(start, end);

  /// 最早有「已记录且带事件名」槽位的自然日；没有任何记录时返回 null。
  DateTime? get earliestRecordedDay => schedule.earliestRecordedDay();

  Map<String, double> getStatistics(DateTime start, DateTime end) =>
      _statistics.totals(start, end);

  Map<String, double> getParentStatistics(DateTime start, DateTime end,
          {bool includeDeleted = true}) =>
      _statistics.parentTotals(start, end, includeDeleted: includeDeleted);

  Set<String> getTemporaryLabels([DateTime? start, DateTime? end]) =>
      _statistics.temporaryLabels(start, end);

  Map<String, double> getStatisticsWithTemporaryGrouped(
          DateTime start, DateTime end,
          {bool groupDeleted = true, bool includeDeleted = true}) =>
      _statistics.totalsWithTemporaryGrouped(start, end,
          groupDeleted: groupDeleted, includeDeleted: includeDeleted);

  /// 统计每个事件在日期范围内出现的连续块次数（用于词云权重）。
  Map<String, int> getEventOccurrenceCounts(DateTime start, DateTime end) =>
      _statistics.occurrenceCounts(start, end);

  Map<String, List<EventHistoryItem>> getEventHistory(
          String eventName, int tabIndex,
          {bool groupDeleted = true, bool includeDeleted = true}) =>
      _eventHistory.build(
        eventName,
        tabIndex,
        groupDeleted: groupDeleted,
        includeDeleted: includeDeleted,
      );

  /// 可搜索的事件名称：分类、子分类及历史记录中出现过的 label。
  List<String> getSearchableLabels() {
    final labels = <String>{};
    for (final cat in categories()) {
      labels.add(cat.name);
      labels.addAll(cat.subCategories);
    }
    for (final daySlots in schedule.dayLists) {
      for (final slot in daySlots) {
        if (slot.recorded && slot.label != null && slot.label!.isNotEmpty) {
          labels.add(slot.label!);
        }
      }
    }
    return labels.toList()..sort();
  }

  /// 按关键词搜索历史记录，结果按日期倒序。
  List<SearchRecordGroup> searchRecords(
    String query, {
    DateTime? startDate,
    DateTime? endDate,
  }) =>
      _search.searchRecords(
        query,
        startDate: startDate,
        endDate: endDate,
      );

  // --- 缓存失效与备份 ---

  void invalidateTargetStats() => _targetStats.invalidate();

  void invalidateTargetDate(String dateKey) =>
      _targetStats.invalidateDate(dateKey);

  void invalidateStatistics({String? dateKey}) =>
      _statistics.invalidate(dateKey: dateKey);

  StatisticsCacheSnapshot captureStatisticsCache() => _statistics.capture();

  void restoreStatisticsCache(StatisticsCacheSnapshot snapshot) =>
      _statistics.restore(snapshot);
}
