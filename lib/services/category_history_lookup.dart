import '../models/schedule_template_state.dart';
import '../models/target_state.dart';
import 'schedule_day_store.dart';

/// 分类编辑时的跨域只读查询端口。
///
/// 分类改名/删除前要确认历史记录是否会歧义，这些记录分散在槽位、目标和模板里。
/// 查询集中在这里，CategoryController 就不必直接持有其它域的可变状态。
abstract interface class CategoryHistoryLookup {
  /// 所有标签为 [label] 的已记录槽位所属的分类 id（含 null / 空串）。
  Iterable<String?> recordedSlotCategoryIds(String label);

  /// 是否存在归属不明的 [label] 记录：未归属、或归属不在 [knownCategoryIds] 内。
  bool hasAmbiguousSlotHistory(String label, Set<String> knownCategoryIds);

  /// 某个分类下是否有 [label] 的历史记录（槽位 / 目标 / 模板）。
  bool hasCategoryLabelHistory(String categoryId, String label);
}

/// 基于各域状态的只读实现；宿主构造时传入，controller 只看到接口。
class ScheduleCategoryHistoryLookup implements CategoryHistoryLookup {
  ScheduleCategoryHistoryLookup({
    required this.days,
    required this.targets,
    required this.templates,
  });

  final ScheduleDayStore days;
  final TargetState targets;
  final ScheduleTemplateState templates;

  @override
  Iterable<String?> recordedSlotCategoryIds(String label) => days.days
      .expand((daySlots) => daySlots)
      .where((slot) => slot.recorded && slot.label == label)
      .map((slot) => slot.categoryId);

  @override
  bool hasAmbiguousSlotHistory(String label, Set<String> knownCategoryIds) =>
      days.days.any((daySlots) => daySlots.any((slot) =>
          slot.recorded &&
          !slot.isFromCalendar &&
          slot.label == label &&
          (slot.categoryId == null ||
              slot.categoryId!.isEmpty ||
              !knownCategoryIds.contains(slot.categoryId))));

  @override
  bool hasCategoryLabelHistory(String categoryId, String label) {
    final inSlots = days.days.any((daySlots) =>
        daySlots.any((slot) =>
            slot.categoryId == categoryId && slot.label == label));
    if (inSlots) return true;
    if (targets.targets
        .any((target) => target.categoryId == categoryId && target.name == label)) {
      return true;
    }
    return templates.templates.any((template) => template.slots
        .any((slot) => slot.categoryId == categoryId && slot.label == label));
  }
}
