import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../models/category.dart';
import '../../models/category_state.dart';
import '../../models/category_labels.dart';
import '../../models/category_mutation_result.dart';
import '../../models/deleted_event_relation.dart';
import '../../models/deleted_snapshots.dart';
import '../../services/event_attribution_index.dart';
import 'domain_effects.dart';
import 'domain_state.dart';

/// 分类域：列表、增删改、展开态、归属解析与删除关系。
///
/// 只读写 [ScheduleDomainState] 里的分类状态；跨域副作用（标脏、待同步、
/// 落盘、改名传播）全部经 [ScheduleDomainEffects]，不直接碰别的域。
class CategoryController extends ChangeNotifier {
  CategoryController({required this.state, required this.effects});

  final ScheduleDomainState state;
  final ScheduleDomainEffects effects;

  List<Category> get categories => List.unmodifiable(state.category.categories);
  List<Category> get activeCategories =>
      List.unmodifiable(state.category.active);
  List<Category> get archivedCategories =>
      List.unmodifiable(state.category.archived);
  int get categoriesRevision => state.categoriesRevision;

  /// 返回分类输入的校验错误；null 表示可以保存。
  String? categoryValidationError(Category category, {int? editingIndex}) =>
      state.category.validate(category, editingIndex: editingIndex);

  CategoryMutationResult addCategoryWithResult(Category category) {
    if (!effects.allowMutation()) {
      return CategoryMutationResult.blocked(
        effects.mutationBlockedMessage() ?? '事件暂时无法修改，请稍后重试',
      );
    }
    final normalized = CategoryState.normalize(category);
    final validationError = categoryValidationError(normalized);
    if (validationError != null) {
      return CategoryMutationResult.validationError(validationError);
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // 归档项固定在列表末尾，新事件插到未归档区末尾，避免一创建就掉进归档区。
    state.category.insert(normalized, nowMs: nowMs);
    removeDeletedRelationsForEvent(normalized.name,
        categoryId: normalized.id, isParentEvent: true);
    for (final sub in {
      ...normalized.subCategories,
      ...normalized.hiddenSubCategories,
    }) {
      removeDeletedRelationsForEvent(sub,
          categoryId: normalized.id, isParentEvent: false);
    }
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    invalidateCaches();
    effects.scheduleSave();
    _notify();
    return const CategoryMutationResult.success();
  }

  /// 兼容旧调用方；新代码请使用 [addCategoryWithResult]。
  bool addCategory(Category category) =>
      addCategoryWithResult(category).isSuccess;

  void hideSubCategory(int catIndex, String subCategory) {
    if (!effects.allowMutation()) return;
    if (catIndex < 0 || catIndex >= state.category.categories.length) return;
    final cat = state.category.categories[catIndex];
    state.category.hideSub(
      catIndex,
      subCategory,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    removeDeletedRelationsForEvent(subCategory,
        categoryId: cat.id, isParentEvent: false);
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    effects.scheduleSave();
    _notify();
  }

  void restoreSubCategory(int catIndex, String subCategory) {
    if (!effects.allowMutation()) return;
    if (catIndex < 0 || catIndex >= state.category.categories.length) return;
    final cat = state.category.categories[catIndex];
    state.category.restoreSub(
      catIndex,
      subCategory,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    removeDeletedRelationsForEvent(subCategory,
        categoryId: cat.id, isParentEvent: false);
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    effects.scheduleSave();
    _notify();
  }

  void reorderCategories(int oldIndex, int newIndex) {
    if (!effects.allowMutation()) return;
    // 只允许在未归档前缀内换位；归档区固定排在末尾，不参与排序。
    final moved = state.category.reorder(
      oldIndex,
      newIndex,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (!moved) return;
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    _notify();
    effects.scheduleSave();
  }

  /// 归档/恢复一个父事件；不写删除墓碑、不联动目标。
  bool setCategoryArchived(String categoryId, bool archived) {
    if (!effects.allowMutation()) return false;
    final index =
        state.category.categories.indexWhere((c) => c.id == categoryId);
    if (index < 0) return false;
    final category = state.category.categories[index];
    if (isReservedCategoryLabel(category.name)) return false;
    if (category.archived == archived) return true;

    state.category.setArchivedAt(
      index,
      archived,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    invalidateCaches();
    effects.scheduleSave();
    _notify();
    return true;
  }

  bool getCategoryExpandState(String categoryId) =>
      state.category.expandState(categoryId);

  void setCategoryExpandState(String categoryId, bool isExpanded) {
    if (!effects.allowMutation()) return;
    state.category.setExpandState(categoryId, isExpanded);
    state.categoriesRevision++;
    _notify();
    effects.scheduleSave();
  }

  Category? findCategoryById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final cat in state.category.categories) {
      if (cat.id == id) return cat;
    }
    return null;
  }

  /// 根据显示名称解析所属分类 ID（主分类名或子分类名）。
  String? resolveCategoryIdForLabel(String label) =>
      labelToCategoryIdMap()[label];

  Map<String, String> labelToCategoryIdMap() {
    final cached = state.labelCategoryIdCache;
    if (cached != null) return cached;

    final map = state.category.labelIndex();
    // 缺少父 ID 的旧记录可能属于已删除的同名事件，不能擅自归给存活分类。
    for (final relation in effectiveDeletedRelations()) {
      map.remove(relation.eventName);
    }
    state.labelCategoryIdCache = map;
    return map;
  }

  Map<String, Category> categoryIdMap() {
    final cached = state.categoryIdMapCache;
    if (cached != null) return cached;
    final map = state.category.idIndex();
    state.categoryIdMapCache = map;
    return map;
  }

  void invalidateCaches() {
    state.labelCategoryIdCache = null;
    state.categoryIdMapCache = null;
  }

  // --- 删除关系（本地持久化 + 备份，不写远端分类文档） ---

  List<DeletedEventRelation> get deletedEventRelations =>
      List.unmodifiable(state.deletedRelations);

  List<DeletedEventRelation> effectiveDeletedRelations() {
    return state.deletedRelations
        .where((relation) => !relationIsLive(relation))
        .toList(growable: false);
  }

  Set<String> effectiveDeletedLabels() => effectiveDeletedRelations()
      .map((relation) => relation.eventName)
      .toSet();

  bool isDeletedEventName(String eventName) {
    if (eventName == deletedCategoryName) return true;
    if (_liveCategoryLabels().contains(eventName)) return false;
    if (effectiveDeletedLabels().contains(eventName)) return true;
    final index = EventAttributionIndex(
      state.category.categories,
      effectiveDeletedRelations(),
    );
    return state.days.days.any((slots) => slots.any((slot) =>
        slot.recorded &&
        slot.label == eventName &&
        index.resolve(eventName, slot.categoryId).deleted != null));
  }

  bool removeDeletedRelationsForEvent(
    String eventName, {
    required String categoryId,
    required bool isParentEvent,
  }) {
    final before = state.deletedRelations.length;
    state.deletedRelations.removeWhere((relation) =>
        relation.categoryId == categoryId &&
        relation.eventName == eventName &&
        relation.isParentEvent == isParentEvent);
    return before != state.deletedRelations.length;
  }

  void upsertDeletedRelation({
    required String categoryId,
    required String parentName,
    required String eventName,
    required bool isParentEvent,
    int? deletedAt,
  }) {
    if (categoryId.isEmpty || parentName.isEmpty || eventName.isEmpty) {
      return;
    }
    final relation = DeletedEventRelation(
      categoryId: categoryId,
      parentName: parentName,
      eventName: eventName,
      isParentEvent: isParentEvent,
      deletedAt: deletedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
    final index = state.deletedRelations.indexWhere(
      (existing) =>
          existing.categoryId == categoryId &&
          existing.eventName == eventName &&
          existing.isParentEvent == isParentEvent,
    );
    if (index == -1) {
      state.deletedRelations.add(relation);
    } else {
      state.deletedRelations[index] = relation;
    }
  }

  void renameDeletedRelationsParent(
    String categoryId,
    String oldName,
    String newName,
  ) {
    for (var i = 0; i < state.deletedRelations.length; i++) {
      final relation = state.deletedRelations[i];
      if (relation.categoryId != categoryId) continue;
      state.deletedRelations[i] = relation.copyWith(
        parentName: newName,
        eventName: relation.isParentEvent && relation.eventName == oldName
            ? newName
            : relation.eventName,
      );
    }
  }

  /// 分类结构变化后清掉仍存活事件的删除关系。
  bool removeDeletedRelationsForLiveLabels() {
    final before = state.deletedRelations.length;
    state.deletedRelations.removeWhere(relationIsLive);
    return before != state.deletedRelations.length;
  }

  bool relationIsLive(DeletedEventRelation relation) {
    final category = categoryIdMap()[relation.categoryId];
    if (category == null) return false;
    if (relation.isParentEvent) return category.name == relation.eventName;
    return category.subCategories.contains(relation.eventName) ||
        category.hiddenSubCategories.contains(relation.eventName);
  }

  Set<String> _liveCategoryLabels() {
    final labels = <String>{};
    for (final category in state.category.categories) {
      labels.add(category.name);
      labels.addAll(category.subCategories);
      labels.addAll(category.hiddenSubCategories);
    }
    return labels;
  }

  /// 返回分类编辑的明确结果。
  CategoryMutationResult updateCategoryWithResult(
    int index,
    Category newCategory, {
    Map<String, String> subCategoryRenames = const {},
    Category? expectedCategory,
  }) {
    if (!effects.allowMutation()) {
      return CategoryMutationResult.blocked(
        effects.mutationBlockedMessage() ?? '事件暂时无法修改，请稍后重试',
      );
    }
    if (index < 0 || index >= state.category.categories.length) {
      return const CategoryMutationResult.invalidIndex('事件不存在');
    }

    final oldCategory = state.category.categories[index];
    if (expectedCategory != null &&
        (oldCategory.id != expectedCategory.id ||
            oldCategory.updatedAt != expectedCategory.updatedAt ||
            oldCategory.name != expectedCategory.name ||
            oldCategory.color != expectedCategory.color ||
            oldCategory.archived != expectedCategory.archived ||
            !_stringListEquals(
                oldCategory.subCategories, expectedCategory.subCategories) ||
            !_stringListEquals(oldCategory.hiddenSubCategories,
                expectedCategory.hiddenSubCategories))) {
      return const CategoryMutationResult.blocked('事件已在别处修改，请重新打开后再编辑');
    }
    if (newCategory.id.isNotEmpty && newCategory.id != oldCategory.id) {
      return const CategoryMutationResult.invalidIndex('事件已发生变化，请重新打开后再编辑');
    }
    // 归档状态只由 setCategoryArchived 修改；编辑对话框构造的新对象默认
    // 未归档，这里沿用旧值，避免保存名称/子事件时把归档事件悄悄恢复。
    final updated = newCategory.copyWith(
      id: newCategory.id.isEmpty ? oldCategory.id : newCategory.id,
      archived: oldCategory.archived,
    );
    final categoryId = oldCategory.id;
    final normalized = CategoryState.normalize(updated);
    final validationError = categoryValidationError(
      normalized,
      editingIndex: index,
    );
    if (validationError != null) {
      return CategoryMutationResult.validationError(validationError);
    }

    final oldActiveSubs = <String>{
      ...oldCategory.subCategories,
      ...oldCategory.hiddenSubCategories,
    };
    final newActiveSubs = <String>{
      ...normalized.subCategories,
      ...normalized.hiddenSubCategories,
    };
    final explicitRenames = <String, String>{};
    final renamedDestinations = <String>{};
    for (final entry in subCategoryRenames.entries) {
      final oldName = entry.key.trim();
      final newName = entry.value.trim();
      if (!oldActiveSubs.contains(oldName) ||
          !newActiveSubs.contains(newName) ||
          !renamedDestinations.add(newName)) {
        return const CategoryMutationResult.validationError(
            '子事件已发生变化，请重新打开后再编辑');
      }
      if (oldName != newName) explicitRenames[oldName] = newName;
    }

    for (final entry in explicitRenames.entries) {
      if (entry.key == oldCategory.name || entry.value == normalized.name) {
        return const CategoryMutationResult.validationError(
            '子事件名称与父事件相同，无法安全区分历史记录');
      }
      final knownCategoryIds = {
        for (final category in state.category.categories) category.id,
        for (final relation in state.deletedRelations) relation.categoryId,
      };
      // 日历导入块有独立来源标记，不属于分类历史，也不会被改名传播。
      final ambiguousHistory = state.days.days.any((slots) => slots.any(
            (slot) =>
                slot.recorded &&
                !slot.isFromCalendar &&
                slot.label == entry.key &&
                (slot.categoryId == null ||
                    slot.categoryId!.isEmpty ||
                    !knownCategoryIds.contains(slot.categoryId)),
          ));
      if (ambiguousHistory) {
        return CategoryMutationResult.validationError(
            '存在无法确定所属父事件的“${entry.key}”同名历史记录，无法确认它是否属于“${oldCategory.name}”。为避免误改其他事件的历史，本次改名未保存，请先核对这些记录后再试');
      }
      // 若目标名称由另一个原子事件占用，只有它也明确改名时才能安全交换。
      // 否则历史记录、目标和模板将无法区分两者，不能静默合并。
      if (!explicitRenames.containsKey(entry.value)) {
        final occupied = oldActiveSubs.contains(entry.value) ||
            state.deletedRelations.any((relation) =>
                relation.categoryId == categoryId &&
                relation.eventName == entry.value) ||
            state.days.days.any((slots) => slots.any((slot) =>
                slot.categoryId == categoryId && slot.label == entry.value)) ||
            state.target.targets.any((target) =>
                target.categoryId == categoryId &&
                target.name == entry.value) ||
            state.template.templates.any((template) => template.slots.any(
                (slot) =>
                    slot.categoryId == categoryId &&
                    slot.label == entry.value));
        if (occupied) {
          return CategoryMutationResult.validationError(
              '“${entry.value}”已有其他事件的历史数据，请使用其他名称');
        }
      }
    }

    final labelRenames = <String, String>{...explicitRenames};
    if (oldCategory.name != normalized.name) {
      labelRenames[oldCategory.name] = normalized.name;
      renameDeletedRelationsParent(
        categoryId,
        oldCategory.name,
        normalized.name,
      );
      removeDeletedRelationsForEvent(normalized.name,
          categoryId: categoryId, isParentEvent: true);
    }
    effects.propagateCategoryRename(categoryId, labelRenames);
    for (final sub in oldActiveSubs.difference(newActiveSubs)) {
      if (!explicitRenames.containsKey(sub)) {
        upsertDeletedRelation(
          categoryId: categoryId,
          parentName: normalized.name,
          eventName: sub,
          isParentEvent: false,
        );
      }
    }
    for (final sub in newActiveSubs) {
      removeDeletedRelationsForEvent(sub,
          categoryId: categoryId, isParentEvent: false);
    }

    state.category.replaceAt(
      index,
      normalized,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    invalidateCaches();
    effects.scheduleSave();
    _notify();
    return const CategoryMutationResult.success();
  }

  /// 兼容旧调用方；新代码请使用 [updateCategoryWithResult]。
  bool updateCategory(int index, Category newCategory) =>
      updateCategoryWithResult(index, newCategory).isSuccess;

  /// 删除分类并返回撤销快照：被阻塞、索引无效或保留分类时返回 null。
  DeletedCategorySnapshot? deleteCategory(int index) {
    if (!effects.allowMutation()) return null;
    if (index < 0 || index >= state.category.categories.length) return null;
    final category = state.category.categories[index];
    if (isReservedCategoryLabel(category.name)) return null;
    final categoryId = category.id;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 删除分类会把这些关系覆盖成新的 deletedAt，先记下原样，撤销时放回。
    final previousDeletedRelations = state.deletedRelations
        .where((relation) => relation.categoryId == categoryId)
        .toList();

    upsertDeletedRelation(
      categoryId: categoryId,
      parentName: category.name,
      eventName: category.name,
      isParentEvent: true,
      deletedAt: nowMs,
    );
    for (final sub in {
      ...category.subCategories,
      ...category.hiddenSubCategories,
    }) {
      upsertDeletedRelation(
        categoryId: categoryId,
        parentName: category.name,
        eventName: sub,
        isParentEvent: false,
        deletedAt: nowMs,
      );
    }

    // 写入带时间戳的删除墓碑，防止另一端已同步的分支复活。
    state.category.deletedCategories[categoryId] = nowMs;
    state.category.categories.removeAt(index);
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    invalidateCaches();

    // 保留历史槽位的 categoryId 作为删除关系匹配依据；分类本体已移除。
    final removedTargets =
        effects.removeTargetsForCategory(categoryId, nowMs);

    _notify();
    effects.scheduleSave();
    effects.invalidateTargetStats();
    return DeletedCategorySnapshot(
      category: category,
      previousIndex: index,
      cascadeDeletedTargets: removedTargets,
      previousDeletedRelations: previousDeletedRelations,
    );
  }

  /// 恢复刚删除的分类及其级联删除的目标（提示条撤销专用）。
  ///
  /// 同 id 分类已被重建时拒绝，返回 false 表示撤销已失效。
  bool undoDeleteCategory(DeletedCategorySnapshot snapshot) {
    if (!effects.allowMutation()) return false;
    final category = snapshot.category;
    if (state.category.categories.any((c) => c.id == category.id)) {
      return false;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    state.category.deletedCategories.remove(category.id);
    effects.restoreTargetsForCategory(snapshot.cascadeDeletedTargets, nowMs);

    // 清掉删除时写入的 DeletedEventRelation，再把删除前就存在的关系放回：
    // 统计口径回到「存活分类」，而之前单独删过的子事件仍然是删除状态。
    state.deletedRelations
        .removeWhere((relation) => relation.categoryId == category.id);
    state.deletedRelations.addAll(snapshot.previousDeletedRelations);

    final index =
        snapshot.previousIndex.clamp(0, state.category.categories.length);
    state.category.categories
        .insert(index, category.copyWith(updatedAt: nowMs));
    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    invalidateCaches();
    effects.scheduleSave();
    _notify();
    effects.invalidateTargetStats();
    return true;
  }

  /// 把子事件从一个父事件移到另一个父事件。
  void moveSubCategory(
    String fromCategoryId,
    String toCategoryId,
    String subName,
  ) {
    if (!effects.allowMutation()) return;
    final categories = state.category.categories;
    final fromIndex = categories.indexWhere((c) => c.id == fromCategoryId);
    final toIndex = categories.indexWhere((c) => c.id == toCategoryId);
    if (fromIndex == -1 || toIndex == -1) return;

    final fromCat = categories[fromIndex];
    final toCat = categories[toIndex];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    categories[fromIndex] = fromCat.copyWith(
      subCategories: fromCat.subCategories.where((s) => s != subName).toList(),
      updatedAt: nowMs,
    );
    categories[toIndex] = toCat.copyWith(
      subCategories: [...toCat.subCategories, subName],
      updatedAt: nowMs,
    );
    removeDeletedRelationsForEvent(subName,
        categoryId: toCategoryId, isParentEvent: false);

    effects.applySubCategoryMoveReferences(
      fromCategoryId,
      toCategoryId,
      subName,
      nowMs,
    );

    effects.markCategoriesChanged();
    effects.markCategoriesPending();
    effects.markAllSlotsDirty();
    invalidateCaches();
    effects.invalidateTargetStats();
    effects.scheduleSave();
    _notify();
  }

  static bool _stringListEquals(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  void _notify() {
    if (!effects.isAlive() || !effects.isInitialLoadFinished()) return;
    super.notifyListeners();
  }
}
