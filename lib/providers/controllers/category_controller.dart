import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../models/category.dart';
import '../../models/category_state.dart';
import '../../models/category_labels.dart';
import '../../models/category_mutation_result.dart';
import '../../models/deleted_event_relation.dart';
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

  void _notify() {
    if (!effects.isAlive() || !effects.isInitialLoadFinished()) return;
    super.notifyListeners();
  }
}
