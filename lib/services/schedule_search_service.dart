import '../models/category.dart';
import '../models/search_result.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import '../utils/time_parsing.dart';

/// 历史记录搜索：按关键词匹配事件名或分类名，把连续命中的槽位合并成一条。
///
/// 读取能力通过构造参数注入，服务只做过滤与分组；Provider 只负责把当前
/// 槽位、日期集合和分类反查能力传进来。
class ScheduleSearchService {
  ScheduleSearchService({
    required List<TimeSlot> Function(String dateKey) slotsOnDate,
    required Iterable<String> Function() recordedDateKeys,
    required Category? Function(String? categoryId) findCategoryById,
  })  : _slotsOnDate = slotsOnDate,
        _recordedDateKeys = recordedDateKeys,
        _findCategoryById = findCategoryById;

  final List<TimeSlot> Function(String dateKey) _slotsOnDate;
  final Iterable<String> Function() _recordedDateKeys;
  final Category? Function(String? categoryId) _findCategoryById;

  bool _matches(TimeSlot slot, String queryLower) {
    if (!slot.recorded || slot.label == null) return false;
    if (slot.label!.toLowerCase().contains(queryLower)) return true;
    final category = _findCategoryById(slot.categoryId);
    return category != null && category.name.toLowerCase().contains(queryLower);
  }

  /// 按关键词搜索历史记录，结果按日期倒序。
  List<SearchRecordGroup> searchRecords(
    String query, {
    DateTime? startDate,
    DateTime? endDate,
    DateTime? now,
  }) {
    final queryLower = query.trim().toLowerCase();
    if (queryLower.isEmpty) return [];

    final clock = now ?? DateTime.now();
    final endDay = endDate != null
        ? DateTime(endDate.year, endDate.month, endDate.day)
        : DateTime(clock.year, clock.month, clock.day);
    final startDay = startDate != null
        ? DateTime(startDate.year, startDate.month, startDate.day)
        : DateTime(2020);

    final startKey = scheduleDateKeyOf(startDay);
    final endKey = scheduleDateKeyOf(endDay);

    // 只遍历范围内有记录的日期，避免对每一天（含大量空日期）逐日扫描
    final keys = _recordedDateKeys()
        .where(
            (key) => key.compareTo(startKey) >= 0 && key.compareTo(endKey) <= 0)
        .toList()
      ..sort((a, b) => b.compareTo(a));

    final groups = <SearchRecordGroup>[];
    for (final dateKey in keys) {
      final daySlots = _slotsOnDate(dateKey);
      final entries = <SearchRecordEntry>[];
      var i = 0;
      while (i < daySlots.length) {
        if (!_matches(daySlots[i], queryLower)) {
          i++;
          continue;
        }
        final label = daySlots[i].label!;
        final color = daySlots[i].color;
        final startIdx = i;
        // 连续块内 label 相同且首槽已匹配，无需对每个槽位重复匹配查询
        while (i < daySlots.length &&
            daySlots[i].recorded &&
            daySlots[i].label == label) {
          i++;
        }
        entries.add(SearchRecordEntry(
          label: label,
          timeRange: formatSlotRange(startIdx, i - 1),
          color: color,
          durationMinutes: (i - startIdx) * 10,
        ));
      }
      final date = parseScheduleDateKey(dateKey);
      if (entries.isNotEmpty && date != null) {
        groups.add(SearchRecordGroup(date: date, entries: entries));
      }
    }
    return groups;
  }
}
