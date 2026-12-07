import '../models/category.dart';
import '../models/deleted_event_relation.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import '../models/time_slot.dart';

/// 分类 ID 迁移的唯一入口：规范化分类后，把时间块、目标、模板与删除墓碑
/// 上的旧 ID 链式解析到新 ID。
///
/// 这里只做纯数据变换，不读写 Provider 状态；保存、标脏和同步标记由调用方
/// 根据返回的 changed / remap 决定。

/// 链式解析 ID；遇到环时停在已访问的节点，避免死循环。
String resolveCategoryId(String categoryId, Map<String, String> remap) {
  var current = categoryId;
  final visited = <String>{};
  while (visited.add(current) && remap.containsKey(current)) {
    current = remap[current]!;
  }
  return current;
}

/// 与 [resolveCategoryId] 相同，但保留 null / 空串；解析结果为空时回退原值，
/// 防止格式错误的历史数据把有效引用抹掉。
String? remappedCategoryId(
  String? categoryId,
  Map<String, String> remap,
) {
  if (categoryId == null || categoryId.isEmpty) return categoryId;
  final resolved = resolveCategoryId(categoryId, remap);
  return resolved.isEmpty ? categoryId : resolved;
}

/// 按分类名建立「旧 ID → 规范化后的 ID」映射；同名分类以 canonical 里的
/// 最后一个为准，并链式压平，保证一次迁移就能得到最终 ID。
Map<String, String> buildCategoryIdRemap(
  Iterable<Category> previous,
  Iterable<Category> canonical,
) {
  final winnerByName = <String, String>{};
  for (final category in canonical) {
    final key = categoryLabelKey(category.name);
    if (key.isNotEmpty) winnerByName[key] = category.id;
  }

  final remap = <String, String>{};
  for (final category in previous) {
    if (category.id.isEmpty) continue;
    final winnerId = winnerByName[categoryLabelKey(category.name)];
    if (winnerId != null && winnerId.isNotEmpty && winnerId != category.id) {
      remap[category.id] = winnerId;
    }
  }
  return remap.map(
    (id, target) => MapEntry(id, resolveCategoryId(target, remap)),
  )..removeWhere((id, target) => id == target);
}

bool remapCategoryIdsInSlots(
  Map<String, List<TimeSlot>> dailySlots,
  Map<String, String> remap,
) {
  var changed = false;
  for (final daySlots in dailySlots.values) {
    for (final slot in daySlots) {
      final mapped = remappedCategoryId(slot.categoryId, remap);
      if (mapped != slot.categoryId) {
        slot.categoryId = mapped;
        changed = true;
      }
    }
  }
  return changed;
}

bool remapCategoryIdsInTargets(
  List<Target> targets,
  Map<String, String> remap,
) {
  var changed = false;
  for (var i = 0; i < targets.length; i++) {
    final target = targets[i];
    final mapped = remappedCategoryId(target.categoryId, remap);
    if (mapped != target.categoryId && mapped != null) {
      targets[i] = target.copyWith(categoryId: mapped);
      changed = true;
    }
  }
  return changed;
}

bool remapCategoryIdsInTemplates(
  List<ScheduleTemplate> templates,
  Map<String, String> remap,
) {
  var changed = false;
  for (var i = 0; i < templates.length; i++) {
    final template = templates[i];
    var templateChanged = false;
    final slots = template.slots.map((slot) {
      final mapped = remappedCategoryId(slot.categoryId, remap);
      if (mapped == slot.categoryId) return slot;
      templateChanged = true;
      return TemplateSlot(
        index: slot.index,
        label: slot.label,
        categoryId: mapped,
        colorArgb: slot.colorArgb,
      );
    }).toList();
    if (templateChanged) {
      templates[i] = template.copyWith(slots: slots);
      changed = true;
    }
  }
  return changed;
}

bool remapCategoryIdsInDeletedRelations(
  List<DeletedEventRelation> relations,
  Map<String, String> remap,
) {
  var changed = false;
  for (var i = 0; i < relations.length; i++) {
    final relation = relations[i];
    final mapped = remappedCategoryId(relation.categoryId, remap);
    if (mapped != relation.categoryId && mapped != null) {
      relations[i] = relation.copyWith(categoryId: mapped);
      changed = true;
    }
  }
  return changed;
}
