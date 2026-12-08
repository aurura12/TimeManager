import '../models/category_state.dart';
import '../models/deleted_event_relation.dart';
import '../models/deleted_snapshots.dart';
import '../models/schedule_template_state.dart';
import '../models/target_state.dart';
import 'category_id_remap.dart';
import 'category_rename_propagation.dart';
import 'schedule_day_store.dart';
import 'schedule_editor.dart';

/// 分类变化时产生的跨域副作用端口。
///
/// 全部是闭包：服务因此不认识 TimeProvider，也无法顺手读到别的域状态。
/// 由宿主在构造服务时接线，漏接会在 domain 操作上直接暴露，而不是编译失败。
class CategoryReferenceEffects {
  const CategoryReferenceEffects({
    required this.markSlotsDirty,
    required this.markAllSlotsDirty,
    required this.invalidateTargetDate,
    required this.invalidateTargetStats,
    required this.markCategoriesChanged,
    required this.markTargetsPending,
    required this.markPendingSync,
    required this.invalidateCategoryCaches,
    required this.labelToCategoryIdMap,
    required this.save,
  });

  /// 指定日期的槽位变脏并推进版本号。
  final void Function(String dateKey) markSlotsDirty;

  /// 全部槽位变脏并推进版本号。
  final void Function() markAllSlotsDirty;

  /// 目标统计按日失效。
  final void Function(String dateKey) invalidateTargetDate;

  /// 目标统计整体失效。
  final void Function() invalidateTargetStats;

  /// 分类结构变化：脏标记 + 结构版本号 + 统计失效。
  final void Function() markCategoriesChanged;

  /// 目标需要推到 Gitee（时间戳与脏标记由本服务先写好）。
  final void Function() markTargetsPending;

  /// 指定日期需要同步到远端。
  final void Function(String dateKey) markPendingSync;

  /// 分类标签/ID 索引缓存失效。
  final void Function() invalidateCategoryCaches;

  /// 只读：分类标签到 ID 的映射（含删除关系剔除）。
  final Map<String, String> Function() labelToCategoryIdMap;

  /// 立即请求一次落盘。
  final void Function() save;
}

/// 分类引用维护：改名、删除、子事件迁移与 ID 迁移时，把其它域的引用一起改掉。
///
/// 只读写显式注入的状态对象与 [CategoryReferenceEffects]，不依赖 Provider、UI 或
/// 其它 controller。放在服务层是为了让这段最容易写漏一步的逻辑可以脱离门面单测。
class CategoryReferenceService {
  CategoryReferenceService({
    required this.days,
    required this.editor,
    required this.categories,
    required this.targets,
    required this.templates,
    required this.deletedRelations,
    required this.effects,
  });

  final ScheduleDayStore days;
  final ScheduleEditor editor;
  final CategoryState categories;
  final TargetState targets;
  final ScheduleTemplateState templates;
  final List<DeletedEventRelation> deletedRelations;
  final CategoryReferenceEffects effects;

  /// 分类/子事件改名后，同步槽位、撤销快照、目标、模板与统计缓存。
  void propagateLabelRenames(String categoryId, Map<String, String> renames) {
    if (renames.isEmpty) return;
    for (final dateKey in days.renameCategoryLabels(categoryId, renames)) {
      editor.bumpEditVersion(dateKey);
      effects.markSlotsDirty(dateKey);
      effects.invalidateTargetDate(dateKey);
      effects.markPendingSync(dateKey);
    }

    final propagation = propagateCategoryRename(
      categoryId: categoryId,
      renames: renames,
      targets: targets.targets,
      templates: templates.templates,
    );

    // 撤销快照也要用新名称，避免撤销旧编辑时把旧名称带回来。
    editor.rewriteSnapshots((slot) {
      final newLabel = renames[slot.label];
      if (slot.categoryId == categoryId && newLabel != null) {
        slot.label = newLabel;
      }
    });
    if (propagation.targetsChanged) {
      targets.docUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      targets.dirty = true;
      effects.markTargetsPending();
    }
    templates.markChanged();
    effects.invalidateTargetStats();
    effects.invalidateCategoryCaches();
  }

  /// 删除分类时级联删掉归属该分类的目标，返回撤销用的原位快照。
  List<DeletedTargetSnapshot> removeTargetsForCategory(
    String categoryId,
    int nowMs,
  ) {
    final removedTargets = <DeletedTargetSnapshot>[];
    for (var i = 0; i < targets.targets.length; i++) {
      final target = targets.targets[i];
      if (target.categoryId != categoryId) continue;
      removedTargets
          .add(DeletedTargetSnapshot(target: target, previousIndex: i));
      targets.deletedTargets[target.id] = nowMs;
    }
    targets.targets.removeWhere((target) => target.categoryId == categoryId);
    if (removedTargets.isNotEmpty) {
      targets.docUpdatedAt = nowMs;
      targets.dirty = true;
      effects.markTargetsPending();
    }
    return removedTargets;
  }

  /// 撤销删除分类时把级联删掉的目标原位放回。
  bool restoreTargetsForCategory(
    List<DeletedTargetSnapshot> removedTargets,
    int nowMs,
  ) {
    for (final deleted in removedTargets) {
      final target = deleted.target;
      // 用户可能已经重建了同 id 目标，跳过即可，不覆盖新数据。
      if (targets.targets.any((t) => t.id == target.id)) continue;
      targets.deletedTargets.remove(target.id);
      final index = deleted.previousIndex.clamp(0, targets.targets.length);
      targets.targets.insert(
        index,
        target.copyWith(updatedAt: nowMs),
      );
    }
    if (removedTargets.isNotEmpty) {
      targets.docUpdatedAt = nowMs;
      targets.dirty = true;
      effects.markTargetsPending();
    }
    return removedTargets.isNotEmpty;
  }

  /// 子事件换父事件：改槽位与目标上的 categoryId，并标脏。
  void applySubCategoryMoveReferences(
    String fromCategoryId,
    String toCategoryId,
    String subName,
    int nowMs,
  ) {
    days.forEach((_, daySlots) {
      for (final slot in daySlots) {
        if (slot.categoryId == fromCategoryId && slot.label == subName) {
          slot.categoryId = toCategoryId;
        }
      }
    });

    var targetsChanged = false;
    for (var i = 0; i < targets.targets.length; i++) {
      final target = targets.targets[i];
      if (target.categoryId == fromCategoryId && target.name == subName) {
        targets.targets[i] = target.copyWith(
          categoryId: toCategoryId,
          updatedAt: nowMs,
        );
        targetsChanged = true;
      }
    }
    if (targetsChanged) {
      targets.docUpdatedAt = nowMs;
      targets.dirty = true;
      effects.markTargetsPending();
    }
  }

  /// 旧数据里没有分类 ID 时，按标签补回 ID。
  void migrateCategoryIds({bool persist = true}) {
    var categoriesChanged = false;
    categories.categories = categories.categories.map((cat) {
      if (cat.id.isEmpty) {
        categoriesChanged = true;
        return cat.copyWith(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
        );
      }
      return cat;
    }).toList();

    // 先让分类获得新 ID，再构建映射表。
    if (categoriesChanged) effects.invalidateCategoryCaches();
    final labelMap = effects.labelToCategoryIdMap();

    var slotsChanged = false;
    days.forEach((_, daySlots) {
      for (final slot in daySlots) {
        if (slot.recorded &&
            (slot.categoryId == null || slot.categoryId!.isEmpty) &&
            slot.label != null) {
          final cid = labelMap[slot.label!];
          if (cid != null) {
            slot.categoryId = cid;
            slotsChanged = true;
          }
        }
      }
    });

    var targetsChanged = false;
    final targetUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < targets.targets.length; i++) {
      final target = targets.targets[i];
      if (target.categoryId.isEmpty) {
        final cid = labelMap[target.name];
        if (cid != null) {
          targets.targets[i] = target.copyWith(
            categoryId: cid,
            updatedAt: targetUpdatedAt,
          );
          targetsChanged = true;
        }
      }
    }

    if (categoriesChanged || slotsChanged || targetsChanged) {
      if (categoriesChanged) effects.markCategoriesChanged();
      if (slotsChanged) effects.markAllSlotsDirty();
      if (targetsChanged) {
        targets.docUpdatedAt = targetUpdatedAt;
        targets.dirty = true;
        effects.markTargetsPending();
      }
      if (persist) effects.save();
    }
  }

  bool _remapCategoryExpandStates(Map<String, String> remap) {
    final next = Map<String, bool>.from(categories.expandStates);
    var changed = false;
    for (final entry in remap.entries) {
      final value = categories.expandStates[entry.key];
      if (value == null) continue;
      if (!next.containsKey(entry.value)) next[entry.value] = value;
      if (next.remove(entry.key) != null) changed = true;
    }
    if (changed) {
      categories.expandStates = next;
      categories.expandDirty = true;
    }
    return changed;
  }

  /// 合并后把旧分类 ID 链式解析到新 ID，并标脏所有受影响的域。
  bool remapCategoryReferences(
    Map<String, String> remap, {
    bool scheduleRemoteSync = true,
  }) {
    if (remap.isEmpty) return false;

    final slotsChanged =
        days.remapCategoryIds((id) => remappedCategoryId(id, remap));
    final targetsChanged = remapCategoryIdsInTargets(targets.targets, remap);
    final templatesChanged =
        remapCategoryIdsInTemplates(templates.templates, remap);
    final relationsChanged =
        remapCategoryIdsInDeletedRelations(deletedRelations, remap);
    final expandStatesChanged = _remapCategoryExpandStates(remap);

    if (slotsChanged) effects.markAllSlotsDirty();
    if (targetsChanged) {
      targets.docUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      targets.dirty = true;
      if (scheduleRemoteSync) effects.markTargetsPending();
    }
    if (templatesChanged) templates.markChanged();
    if (relationsChanged) categories.dirty = true;
    if (expandStatesChanged) categories.expandDirty = true;
    if (slotsChanged || targetsChanged) effects.invalidateTargetStats();
    if (slotsChanged || targetsChanged || templatesChanged || relationsChanged) {
      effects.invalidateCategoryCaches();
    }
    return slotsChanged ||
        targetsChanged ||
        templatesChanged ||
        relationsChanged ||
        expandStatesChanged;
  }
}
