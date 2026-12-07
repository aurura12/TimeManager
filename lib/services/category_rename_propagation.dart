import '../models/schedule_template.dart';
import '../models/target.dart';

/// 一次分类改名在目标与模板上的传播结果。
class CategoryRenamePropagation {
  const CategoryRenamePropagation({
    required this.targetsChanged,
    required this.templatesChanged,
  });

  final bool targetsChanged;
  final bool templatesChanged;
}

/// 把分类改名同步到目标名称与模板条目的标签上。
///
/// 只处理属于 [categoryId] 且标签命中 [renames] 的项；目标名称变化时
/// updatedAt 加 1ms，表示「本机见过的版本」，避免覆盖远端更新的改名。
/// 槽位与撤销快照的改名分别在 ScheduleDayStore 与 ScheduleEditor 里完成。
CategoryRenamePropagation propagateCategoryRename({
  required String categoryId,
  required Map<String, String> renames,
  required List<Target> targets,
  required List<ScheduleTemplate> templates,
}) {
  var targetsChanged = false;
  for (var index = 0; index < targets.length; index++) {
    final target = targets[index];
    final newLabel = renames[target.name];
    if (target.categoryId == categoryId && newLabel != null) {
      targets[index] = target.copyWith(
        name: newLabel,
        updatedAt: target.updatedAt + 1,
      );
      targetsChanged = true;
    }
  }

  var templatesChanged = false;
  for (var index = 0; index < templates.length; index++) {
    final template = templates[index];
    var changed = false;
    final newSlots = template.slots.map((entry) {
      final newLabel = renames[entry.label];
      if (entry.categoryId == categoryId && newLabel != null) {
        changed = true;
        return TemplateSlot(
          index: entry.index,
          label: newLabel,
          categoryId: entry.categoryId,
          colorArgb: entry.colorArgb,
        );
      }
      return entry;
    }).toList();
    if (changed) {
      templates[index] = template.copyWith(slots: newSlots);
      templatesChanged = true;
    }
  }

  return CategoryRenamePropagation(
    targetsChanged: targetsChanged,
    templatesChanged: templatesChanged,
  );
}
