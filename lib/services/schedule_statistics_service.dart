import '../models/category.dart';
import '../models/category_labels.dart';
import '../models/daily_statistics.dart';
import '../models/deleted_event_relation.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import 'event_attribution_index.dart';

typedef _EventStatisticsKey = ({String label, String? categoryId});

/// 统计缓存的一次快照；保存失败回滚时用来恢复，避免把编辑期间算出的
/// 结果带回到旧数据上。
class StatisticsCacheSnapshot {
  const StatisticsCacheSnapshot({
    this.statsCache,
    this.statsCacheKey,
    this.dailyStatsCache,
    this.dailyStatsCacheKey,
    this.occurrenceCache,
    this.occurrenceCacheKey,
  });

  final Map<String, double>? statsCache;
  final String? statsCacheKey;
  final List<DailyStatistics>? dailyStatsCache;
  final String? dailyStatsCacheKey;
  final Map<String, int>? occurrenceCache;
  final String? occurrenceCacheKey;
}

/// 时间块统计：总时长、按父事件汇总、临时聚合、连续块次数与每日趋势。
///
/// 服务只做聚合与缓存，槽位、分类、删除关系通过构造参数注入；Provider 负责
/// 提供数据与在编辑后调用 [invalidate]，不再自己维护四份缓存和失效边界。
class ScheduleStatisticsService {
  ScheduleStatisticsService({
    required List<TimeSlot> Function(String dateKey) slotsOnDate,
    required Iterable<String> Function() recordedDateKeys,
    required List<Category> Function() categories,
    required List<DeletedEventRelation> Function() deletedRelations,
  })  : _slotsOnDate = slotsOnDate,
        _recordedDateKeys = recordedDateKeys,
        _categories = categories,
        _deletedRelations = deletedRelations;

  final List<TimeSlot> Function(String dateKey) _slotsOnDate;
  final Iterable<String> Function() _recordedDateKeys;
  final List<Category> Function() _categories;
  final List<DeletedEventRelation> Function() _deletedRelations;

  String? _statsCacheKey;
  Map<String, double>? _statsCache;
  String? _eventStatsCacheKey;
  Map<_EventStatisticsKey, double>? _eventStatsCache;
  String? _dailyStatsCacheKey;
  List<DailyStatistics>? _dailyStatsCache;
  String? _occurrenceCacheKey;
  Map<String, int>? _occurrenceCache;

  /// 按日期升序返回每日总时长与不同事件数，供趋势图复用独立缓存。
  List<DailyStatistics> daily(DateTime start, DateTime end) {
    final cacheKey = _rangeKey(start, end);
    if (_dailyStatsCacheKey == cacheKey && _dailyStatsCache != null) {
      return _dailyStatsCache!;
    }
    final daily = <DailyStatistics>[];
    for (final key in _dateKeys(start, end)) {
      final stats = <String, double>{};
      _addDayStatistics(key, stats);
      daily.add((
        hours: stats.values.fold(0.0, (sum, hours) => sum + hours),
        count: stats.length,
      ));
    }
    _dailyStatsCacheKey = cacheKey;
    return _dailyStatsCache = List<DailyStatistics>.unmodifiable(daily);
  }

  /// 事件名 → 总时长（小时）。
  Map<String, double> totals(DateTime start, DateTime end) {
    final cacheKey = _rangeKey(start, end);
    if (_statsCacheKey == cacheKey && _statsCache != null) {
      // 返回不可变包装，防止调用方修改污染缓存
      return Map.unmodifiable(_statsCache!);
    }

    final stats = <String, double>{};
    for (final key in _dateKeys(start, end)) {
      _addDayStatistics(key, stats);
    }

    _statsCacheKey = cacheKey;
    _statsCache = stats;
    return Map.unmodifiable(stats);
  }

  /// 获取按父事件汇总的统计（每个父事件包含自己的时间 + 所有子事件的时间）。
  /// [includeDeleted] 为 false 时完全排除已删除事件。
  Map<String, double> parentTotals(DateTime start, DateTime end,
      {bool includeDeleted = true}) {
    final stats = <String, double>{};
    final index = _attributionIndex();
    for (final entry in _eventStatistics(start, end).entries) {
      final attribution = index.resolve(entry.key.label, entry.key.categoryId);
      if (!includeDeleted && attribution.deleted != null) continue;
      final name = attribution.category?.name ??
          (attribution.deleted == null
              ? temporaryCategoryName
              : deletedCategoryName);
      stats[name] = (stats[name] ?? 0) + entry.value;
    }
    return stats;
  }

  /// 收集日期范围内不属于任何分类的历史标签，即统计视图中应归入「临时」的项。
  Set<String> temporaryLabels([DateTime? start, DateTime? end]) {
    final index = _attributionIndex();
    final stats = start == null || end == null
        ? _eventStatisticsForDays(_recordedDateKeys())
        : _eventStatistics(start, end);
    final temps = <String>{};
    for (final key in stats.keys) {
      final attribution = index.resolve(key.label, key.categoryId);
      if (attribution.category == null && attribution.deleted == null) {
        temps.add(key.label);
      }
    }
    return temps;
  }

  /// 获取「全部事件」统计：有归属的事件保持独立，无归属历史标签合并为「临时」。
  /// [groupDeleted] 为 true 时将有效已删除事件合并为「已删除」。
  /// [includeDeleted] 为 false 时完全排除已删除事件。
  Map<String, double> totalsWithTemporaryGrouped(DateTime start, DateTime end,
      {bool groupDeleted = true, bool includeDeleted = true}) {
    final stats = <String, double>{};
    final index = _attributionIndex();
    for (final entry in _eventStatistics(start, end).entries) {
      final attribution = index.resolve(entry.key.label, entry.key.categoryId);
      if (!includeDeleted && attribution.deleted != null) continue;
      final name = attribution.deleted != null && groupDeleted
          ? deletedCategoryName
          : attribution.category == null && attribution.deleted == null
              ? temporaryCategoryName
              : entry.key.label;
      stats[name] = (stats[name] ?? 0) + entry.value;
    }
    return stats;
  }

  /// 统计每个事件在日期范围内出现的连续块次数（用于词云权重）。
  Map<String, int> occurrenceCounts(DateTime start, DateTime end) {
    final cacheKey = '_occ_${_rangeKey(start, end)}';
    if (_occurrenceCacheKey == cacheKey && _occurrenceCache != null) {
      // 返回不可变包装，防止调用方修改污染缓存
      return Map.unmodifiable(_occurrenceCache!);
    }

    final counts = <String, int>{};
    for (final key in _dateKeys(start, end)) {
      final daySlots = _slotsOnDate(key);
      if (daySlots.isEmpty) continue;

      var j = 0;
      while (j < daySlots.length) {
        final slot = daySlots[j];
        if (!(slot.recorded && slot.label != null && slot.label!.isNotEmpty)) {
          j++;
          continue;
        }

        final label = slot.label!;
        counts[label] = (counts[label] ?? 0) + 1;

        // 跳过同一连续块
        j++;
        while (j < daySlots.length &&
            daySlots[j].recorded &&
            daySlots[j].label == label) {
          j++;
        }
      }
    }

    _occurrenceCacheKey = cacheKey;
    _occurrenceCache = counts;
    return Map.unmodifiable(counts);
  }

  /// 缓存跟随内存编辑立即失效，不等待防抖保存；范围外的编辑保留缓存。
  void invalidate({String? dateKey}) {
    bool intersects(String? cacheKey) {
      if (dateKey == null || cacheKey == null) return true;
      final rangeKey = cacheKey.startsWith('_occ_')
          ? cacheKey.substring('_occ_'.length)
          : cacheKey;
      final bounds = rangeKey.split('_');
      if (bounds.length != 2) return true;
      final start = bounds.first.split('T').first;
      final end = bounds.last.split('T').first;
      final day = normalizeScheduleDateKey(dateKey);
      return day.compareTo(start) >= 0 && day.compareTo(end) <= 0;
    }

    if (intersects(_statsCacheKey)) {
      _statsCache = null;
      _statsCacheKey = null;
    }
    if (intersects(_eventStatsCacheKey)) {
      _eventStatsCache = null;
      _eventStatsCacheKey = null;
    }
    if (intersects(_dailyStatsCacheKey)) {
      _dailyStatsCache = null;
      _dailyStatsCacheKey = null;
    }
    if (intersects(_occurrenceCacheKey)) {
      _occurrenceCache = null;
      _occurrenceCacheKey = null;
    }
  }

  StatisticsCacheSnapshot capture() => StatisticsCacheSnapshot(
        statsCache:
            _statsCache == null ? null : Map<String, double>.from(_statsCache!),
        statsCacheKey: _statsCacheKey,
        dailyStatsCache: _dailyStatsCache,
        dailyStatsCacheKey: _dailyStatsCacheKey,
        occurrenceCache: _occurrenceCache == null
            ? null
            : Map<String, int>.from(_occurrenceCache!),
        occurrenceCacheKey: _occurrenceCacheKey,
      );

  void restore(StatisticsCacheSnapshot snapshot) {
    _statsCache = snapshot.statsCache == null
        ? null
        : Map<String, double>.from(snapshot.statsCache!);
    _statsCacheKey = snapshot.statsCacheKey;
    // 分类归属缓存可能在导入期间被重建；回滚后必须按恢复的数据重算。
    _eventStatsCache = null;
    _eventStatsCacheKey = null;
    _dailyStatsCache = snapshot.dailyStatsCache;
    _dailyStatsCacheKey = snapshot.dailyStatsCacheKey;
    _occurrenceCache = snapshot.occurrenceCache == null
        ? null
        : Map<String, int>.from(snapshot.occurrenceCache!);
    _occurrenceCacheKey = snapshot.occurrenceCacheKey;
  }

  EventAttributionIndex _attributionIndex() =>
      EventAttributionIndex(_categories(), _deletedRelations());

  Map<_EventStatisticsKey, double> _eventStatisticsForDays(
      Iterable<String> dateKeys) {
    final stats = <_EventStatisticsKey, double>{};
    for (final dateKey in dateKeys) {
      for (final slot in _slotsOnDate(dateKey)) {
        if (!slot.recorded || slot.label == null) continue;
        final key = (label: slot.label!, categoryId: slot.categoryId);
        stats[key] = (stats[key] ?? 0) + 1 / 6;
      }
    }
    return stats;
  }

  Map<_EventStatisticsKey, double> _eventStatistics(
      DateTime start, DateTime end) {
    final key = _rangeKey(start, end);
    if (_eventStatsCacheKey == key && _eventStatsCache != null) {
      return _eventStatsCache!;
    }
    _eventStatsCacheKey = key;
    return _eventStatsCache = _eventStatisticsForDays(_dateKeys(start, end));
  }

  String _rangeKey(DateTime start, DateTime end) =>
      '${scheduleDateKeyOf(start)}_${scheduleDateKeyOf(end)}';

  // 日期统计忽略时分秒，并按自然日推进，避免跨日不足 24 小时或夏令时漏天。
  Iterable<String> _dateKeys(DateTime start, DateTime end) sync* {
    var date = DateTime(start.year, start.month, start.day);
    final lastDay = DateTime(end.year, end.month, end.day);
    while (!date.isAfter(lastDay)) {
      yield scheduleDateKeyOf(date);
      date = DateTime(date.year, date.month, date.day + 1);
    }
  }

  void _addDayStatistics(String dateKey, Map<String, double> stats) {
    for (final slot in _slotsOnDate(dateKey)) {
      if (slot.recorded && slot.label != null) {
        // 每个格子代表 1/6 小时 (10 分钟)。
        stats[slot.label!] = (stats[slot.label!] ?? 0) + (1 / 6);
      }
    }
  }
}
