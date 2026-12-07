import '../models/category.dart';
import '../models/category_labels.dart';
import '../models/deleted_event_relation.dart';
import '../models/event_history_item.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import 'event_attribution_index.dart';

/// 事件详情页的历史：按标签 / 分类归属收集每天的连续块。
///
/// 只做查询与展示聚合，读取能力通过构造参数注入；Provider 负责提供当前数据，
/// 服务不依赖 Flutter、持久化或同步。
class EventHistoryService {
  EventHistoryService({
    required List<TimeSlot> Function(String dateKey) slotsOnDate,
    required Iterable<String> Function() dateKeys,
    required List<Category> Function() categories,
    required List<DeletedEventRelation> Function() deletedRelations,
    required bool Function(String eventName) isDeletedEventName,
  })  : _slotsOnDate = slotsOnDate,
        _dateKeys = dateKeys,
        _categories = categories,
        _deletedRelations = deletedRelations,
        _isDeletedEventName = isDeletedEventName;

  final List<TimeSlot> Function(String dateKey) _slotsOnDate;
  final Iterable<String> Function() _dateKeys;
  final List<Category> Function() _categories;
  final List<DeletedEventRelation> Function() _deletedRelations;
  final bool Function(String eventName) _isDeletedEventName;

  Map<String, List<EventHistoryItem>> build(
    String eventName,
    int tabIndex, {
    bool groupDeleted = true,
    bool includeDeleted = true,
    DateTime? now,
  }) {
    final history = <String, List<EventHistoryItem>>{};
    final clock = now ?? DateTime.now();
    final dates = _dateKeys().toList();
    final start = _startForTab(tabIndex, clock, dates);

    final categories = _categories();
    final index = EventAttributionIndex(categories, _deletedRelations());
    final deletedOnly = _isDeletedEventName(eventName);
    final eventHasLiveLabel = _liveLabels(categories).contains(eventName);
    Category? parentCategory;
    for (final category in categories) {
      if (category.name == eventName &&
          category.name != temporaryCategoryName) {
        parentCategory = category;
        break;
      }
    }

    bool matches(TimeSlot slot) {
      final label = slot.label;
      if (!slot.recorded || label == null) return false;
      final attribution = index.resolve(label, slot.categoryId);
      if (eventName == temporaryCategoryName) {
        return attribution.category == null && attribution.deleted == null;
      }
      if (eventName == deletedCategoryName) {
        return attribution.deleted != null;
      }
      if (parentCategory != null) {
        return attribution.category?.id == parentCategory.id;
      }
      if (label != eventName) return false;
      if (deletedOnly) return attribution.deleted != null;
      if (attribution.category != null) return true;
      if (attribution.deleted != null) return includeDeleted && !groupDeleted;
      return !eventHasLiveLabel;
    }

    for (var i = 0; i <= clock.difference(start).inDays; i++) {
      final date = clock.subtract(Duration(days: i));
      final dateKey = scheduleDateKeyOf(date);
      if (!dates.contains(dateKey)) continue;
      final daySlots = _slotsOnDate(dateKey);
      final ranges = <EventHistoryItem>[];

      var j = 0;
      while (j < daySlots.length) {
        if (!matches(daySlots[j])) {
          j++;
          continue;
        }
        final blockLabel = daySlots[j].label!;
        final blockCategoryId = daySlots[j].categoryId;
        final startIdx = j;
        while (j < daySlots.length &&
            matches(daySlots[j]) &&
            daySlots[j].label == blockLabel &&
            daySlots[j].categoryId == blockCategoryId) {
          j++;
        }
        final relation = index.resolve(blockLabel, blockCategoryId).deleted;
        ranges.add((
          range: '${_clockAt(startIdx)} - ${_clockAt(j)}',
          label: blockLabel,
          parentName:
              relation == null ? null : _parentNameFor(relation, categories),
          isParentEvent: relation?.isParentEvent ?? false,
        ));
      }

      if (ranges.isNotEmpty) {
        history['${date.month}月${date.day}日'] = ranges;
      }
    }
    return history;
  }

  DateTime _startForTab(int tabIndex, DateTime now, List<String> dates) {
    if (tabIndex == 0) {
      return DateTime(now.year, now.month, now.day);
    }
    if (tabIndex == 1) {
      return now.subtract(const Duration(days: 7));
    }
    if (tabIndex == 2) {
      // 近一月：取上个月的同一天；该日在当月不存在时取上个月最后一天，
      // 避免 DateTime 归一化把窗口错位（如 3/31 → 2 月只有 28/29 天）。
      final lastMonthLastDay = DateTime(now.year, now.month, 0);
      return now.day <= lastMonthLastDay.day
          ? DateTime(now.year, now.month - 1, now.day)
          : lastMonthLastDay;
    }
    return _earliestDay(now, dates);
  }

  /// 全部历史：从最早有数据的日期开始；没有数据时退化为今天。
  DateTime _earliestDay(DateTime now, List<String> dates) {
    if (dates.isEmpty) return now;
    final keys = [...dates]..sort();
    final parts = keys.first.split('-');
    final year = int.tryParse(parts[0]) ?? now.year;
    final month = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 1;
    final day = int.tryParse(parts.length > 2 ? parts[2] : '') ?? 1;
    return DateTime(year, month, day);
  }

  static String _clockAt(int index) =>
      '${(index ~/ 6).toString().padLeft(2, '0')}:${(index % 6 * 10).toString().padLeft(2, '0')}';

  static Set<String> _liveLabels(List<Category> categories) {
    final labels = <String>{};
    for (final category in categories) {
      labels.add(category.name);
      labels.addAll(category.subCategories);
      labels.addAll(category.hiddenSubCategories);
    }
    return labels;
  }

  static String _parentNameFor(
      DeletedEventRelation relation, List<Category> categories) {
    for (final category in categories) {
      if (category.id == relation.categoryId) return category.name;
    }
    return relation.parentName;
  }
}
