import 'category.dart';
import 'category_labels.dart';
import '../theme/app_semantic_colors.dart';

/// 分类域状态：列表、删除墓碑、文档时间戳、脏标记、归属身份与展开态。
///
/// 只维护「归档靠后 / 临时入口存在 / 名称唯一 / 子事件不重复」这些局部不变量；
/// 落盘、notify、待同步标记、跨域改名传播仍由 TimeProvider 负责，
/// 因为那些动作会同时改时间块、目标和模板。
class CategoryState {
  /// 有序分类列表，归档项固定在末尾。
  List<Category> categories = <Category>[];

  /// 删除墓碑：id → 删除时间戳（毫秒）。合并时墓碑时间戳大于远端
  /// updatedAt 才判删除。
  final Map<String, int> deletedCategories = <String, int>{};

  /// 展开状态，key 是分类 ID（不是下标，拖动排序后仍然有效）。
  Map<String, bool> expandStates = <String, bool>{};

  /// 分类文档最后修改时间（毫秒），用于合并顺序基准。
  int docUpdatedAt = 0;

  bool dirty = false;

  /// 展开状态是否已变化，变化时才写盘。
  bool expandDirty = false;

  /// 修改发生时归属的身份，避免切身份后错写。
  String userCode = '';

  List<Category> get active =>
      categories.where((category) => !category.archived).toList();

  List<Category> get archived =>
      categories.where((category) => category.archived).toList();

  int get activeCount =>
      categories.where((category) => !category.archived).length;

  Category? byId(String id) {
    for (final category in categories) {
      if (category.id == id) return category;
    }
    return null;
  }

  int indexOfId(String id) => categories.indexWhere((c) => c.id == id);

  bool expandState(String categoryId) => expandStates[categoryId] ?? true;

  void setExpandState(String categoryId, bool expanded) {
    expandStates[categoryId] = expanded;
    expandDirty = true;
  }

  static Category normalize(Category category) =>
      trimCategoryForStorage(category);

  /// 主事件名与子事件名到分类 ID 的映射。
  ///
  /// 同名不同 ID 的标签视为歧义，直接丢弃——调用方还会再剔除与已删除
  /// 事件同名的标签，那部分依赖删除关系，不在本类职责内。
  Map<String, String> labelIndex() {
    final map = <String, String>{};
    final ambiguous = <String>{};
    void add(String label, String categoryId) {
      if (ambiguous.contains(label)) return;
      final previous = map[label];
      if (previous != null && previous != categoryId) {
        map.remove(label);
        ambiguous.add(label);
      } else {
        map[label] = categoryId;
      }
    }

    for (final category in categories) {
      add(category.name, category.id);
      for (final sub in [
        ...category.subCategories,
        ...category.hiddenSubCategories,
      ]) {
        add(sub, category.id);
      }
    }
    return map;
  }

  Map<String, Category> idIndex() {
    final map = <String, Category>{};
    for (final category in categories) {
      map[category.id] = category;
    }
    return map;
  }

  /// 返回分类输入的校验错误；返回 null 表示可以保存。
  ///
  /// 分类名是一级事件的显示键，必须在同一身份下唯一，否则按名称查找
  /// 分类时会出现歧义。编辑已有分类时，如果名称 key 没有改变，允许
  /// 历史重复分类先修改其它属性，避免存量数据进入「完全无法编辑」状态。
  String? validate(Category category, {int? editingIndex}) {
    final normalized = normalize(category);
    if (normalized.name.isEmpty) return '事件名称不能为空';
    if (_containsReservedLabel(normalized)) {
      return '“临时”和“已删除”为系统保留名称，不能用于真实事件';
    }

    final nameKey = categoryLabelKey(normalized.name);
    final existingCategory = editingIndex != null &&
            editingIndex >= 0 &&
            editingIndex < categories.length
        ? normalize(categories[editingIndex])
        : null;
    final nameUnchanged = existingCategory != null &&
        categoryLabelKey(existingCategory.name) == nameKey;
    if (!nameUnchanged) {
      for (var i = 0; i < categories.length; i++) {
        if (i == editingIndex) continue;
        if (categoryLabelKey(categories[i].name) == nameKey) {
          return '事件“${normalized.name}”已存在，请使用其他名称';
        }
      }
    }

    final childrenUnchanged = existingCategory != null &&
        _sameItems(existingCategory.subCategories, normalized.subCategories) &&
        _sameItems(
          existingCategory.hiddenSubCategories,
          normalized.hiddenSubCategories,
        );
    if (!childrenUnchanged) {
      final subKeys = <String>{};
      for (final subCategory in [
        ...normalized.subCategories,
        ...normalized.hiddenSubCategories,
      ]) {
        if (subCategory.isEmpty) return '子事件名称不能为空';
        if (!subKeys.add(categoryLabelKey(subCategory))) {
          return '子事件“$subCategory”重复，请保留一个';
        }
      }
    }
    return null;
  }

  /// 新增：盖 updatedAt、插到未归档区末尾（避免一创建就掉进归档区）。
  Category insert(Category normalized, {required int nowMs}) {
    final stored = normalized.updatedAt <= 0
        ? normalized.copyWith(updatedAt: nowMs)
        : normalized;
    final insertIndex =
        categories.indexWhere((category) => category.archived);
    categories.insert(
      insertIndex < 0 ? categories.length : insertIndex,
      stored,
    );
    return stored;
  }

  /// 替换同下标的分类并盖 updatedAt；下标非法时返回 false 且不改状态。
  bool replaceAt(int index, Category normalized, {required int nowMs}) {
    if (index < 0 || index >= categories.length) return false;
    categories[index] = normalized.copyWith(updatedAt: nowMs);
    return true;
  }

  /// 子事件收进「已隐藏」；下标非法时返回 false。
  bool hideSub(int index, String subCategory, {required int nowMs}) {
    if (index < 0 || index >= categories.length) return false;
    final category = categories[index];
    categories[index] = category.copyWith(
      subCategories: List<String>.from(category.subCategories)
        ..remove(subCategory),
      hiddenSubCategories: List<String>.from(category.hiddenSubCategories)
        ..add(subCategory),
      updatedAt: nowMs,
    );
    return true;
  }

  /// 子事件从「已隐藏」放回；下标非法时返回 false。
  bool restoreSub(int index, String subCategory, {required int nowMs}) {
    if (index < 0 || index >= categories.length) return false;
    final category = categories[index];
    categories[index] = category.copyWith(
      subCategories: List<String>.from(category.subCategories)
        ..add(subCategory),
      hiddenSubCategories: List<String>.from(category.hiddenSubCategories)
        ..remove(subCategory),
      updatedAt: nowMs,
    );
    return true;
  }

  /// 归档/取消归档同下标的分类，把归档项稳定地放到末尾。
  ///
  /// 下标非法时返回 false；不处理墓碑、删除关系、同步与落盘。
  bool setArchivedAt(int index, bool archived, {required int nowMs}) {
    if (index < 0 || index >= categories.length) return false;
    final category = categories[index];
    if (category.archived == archived) return true;
    final updated = category.copyWith(archived: archived, updatedAt: nowMs);
    categories.removeAt(index);
    if (archived) {
      categories.add(updated);
    } else {
      final firstArchived =
          categories.indexWhere((item) => item.archived);
      categories.insert(
        firstArchived < 0 ? categories.length : firstArchived,
        updated,
      );
    }
    return true;
  }

  /// 只在未归档前缀内换位；返回是否发生了移动。
  bool reorder(int oldIndex, int newIndex, {required int nowMs}) {
    final total = activeCount;
    if (oldIndex < 0 || oldIndex >= total) return false;
    final target = newIndex.clamp(0, total - 1);
    final item = categories.removeAt(oldIndex);
    categories.insert(target, item);
    docUpdatedAt = nowMs;
    return true;
  }

  /// 把归档分类稳定地挪到末尾；有变化返回 true。
  bool partitionArchivedLast() {
    if (categories.length < 2) return false;
    if (!categories.any((category) => category.archived)) return false;
    final next = <Category>[
      ...categories.where((category) => !category.archived),
      ...categories.where((category) => category.archived),
    ];
    var changed = false;
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], categories[i])) {
        changed = true;
        break;
      }
    }
    if (changed) {
      categories
        ..clear()
        ..addAll(next);
    }
    return changed;
  }

  /// 确保本机的「临时」入口存在；新增了返回 true。
  bool ensureTempCategory({required int nowMs}) {
    if (categories.any(isTemporary)) return false;
    categories.add(Category(
      name: temporaryCategoryName,
      color: AppSemanticColors.neutral,
      updatedAt: nowMs,
    ));
    return true;
  }

  bool isTemporary(Category category) =>
      categoryLabelKey(category.name) ==
      categoryLabelKey(temporaryCategoryName);

  /// 旧版 App 新装时一次性写入的默认分类 ID。
  ///
  /// 这批分类不是用户数据，参与同步会把远端同名的真实分类覆盖掉，必须按空处理。
  /// 判定收紧到「同一个 updatedAt 下同时出现种子版的『学习』与『工作』」，
  /// 以免把用户自建的「学习/阅读/编程」误判为种子。
  Set<String> legacySeedCategoryIds() {
    const seedSubCategories = <String, List<String>>{
      '学习': ['阅读', '编程'],
      '工作': ['会议', '文档'],
      '运动': <String>[],
    };
    final byUpdatedAt = <int, List<Category>>{};
    for (final category in categories) {
      final expected = seedSubCategories[categoryLabelKey(category.name)];
      if (expected == null) continue;
      if (category.hiddenSubCategories.isNotEmpty) continue;
      if (!_sameItems(category.subCategories, expected)) continue;
      byUpdatedAt
          .putIfAbsent(category.updatedAt, () => <Category>[])
          .add(category);
    }
    final ids = <String>{};
    for (final group in byUpdatedAt.values) {
      final names =
          group.map((category) => categoryLabelKey(category.name)).toSet();
      if (names.contains('学习') && names.contains('工作')) {
        ids.addAll(group.map((category) => category.id));
      }
    }
    return ids;
  }

  /// 可同步的分类：剔除「临时」（仅本机入口）与历史默认种子。
  List<Category> syncable(Iterable<Category> source) {
    final seedIds = legacySeedCategoryIds();
    return source
        .where((category) =>
            !isTemporary(category) && !seedIds.contains(category.id))
        .toList();
  }

  /// 两份分类里出现同名但不同 ID 时返回 true（合并会无法区分）。
  static bool hasNameConflict(
    Iterable<Category> left,
    Iterable<Category> right,
  ) {
    final idsByName = <String, Set<String>>{};
    void collect(Iterable<Category> source) {
      for (final category in source) {
        final key = categoryLabelKey(category.name);
        if (key.isEmpty) continue;
        idsByName.putIfAbsent(key, () => <String>{}).add(category.id);
      }
    }

    collect(left);
    collect(right);
    return idsByName.values.any((ids) => ids.length > 1);
  }

  static bool _containsReservedLabel(Category category) {
    final labels = <String>{
      category.name,
      ...category.subCategories,
      ...category.hiddenSubCategories,
    };
    return labels.any(isReservedCategoryLabel);
  }

  static bool _sameItems(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }
}
