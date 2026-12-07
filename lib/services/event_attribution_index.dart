import '../models/category.dart';
import '../models/category_labels.dart';
import '../models/deleted_event_relation.dart';

typedef EventAttribution = ({
  Category? category,
  DeletedEventRelation? deleted,
});

/// 按父事件 ID 优先解析历史记录；只有旧数据缺少可识别的 ID 时才按名称兜底。
class EventAttributionIndex {
  EventAttributionIndex(
      List<Category> categories, List<DeletedEventRelation> relations) {
    for (final category in categories) {
      categoriesById[category.id] = category;
      if (category.name == temporaryCategoryName) continue;
      for (final label in {
        category.name,
        ...category.subCategories,
        ...category.hiddenSubCategories,
      }) {
        categoriesByLabel.putIfAbsent(label, () => []).add(category);
      }
    }
    for (final relation in relations) {
      deletedByIdentity[(relation.categoryId, relation.eventName)] = relation;
      deletedByLabel.putIfAbsent(relation.eventName, () => []).add(relation);
    }
  }

  final categoriesById = <String, Category>{};
  final categoriesByLabel = <String, List<Category>>{};
  final deletedByIdentity = <(String, String), DeletedEventRelation>{};
  final deletedByLabel = <String, List<DeletedEventRelation>>{};

  EventAttribution resolve(String label, String? categoryId) {
    const temporary = (category: null, deleted: null);
    if (label == temporaryCategoryName || label == deletedCategoryName) {
      return temporary;
    }
    final category = categoryId == null ? null : categoriesById[categoryId];
    if (category != null) {
      if (category.name == temporaryCategoryName) return temporary;
      if (category.name == label ||
          category.subCategories.contains(label) ||
          category.hiddenSubCategories.contains(label)) {
        return (category: category, deleted: null);
      }
      final deleted = deletedByIdentity[(category.id, label)];
      if (deleted != null) return (category: null, deleted: deleted);
      // 新设备没有本机删除关系时，匹配到稳定父 ID 但不再属于该父事件的
      // 旧标签，仍保留为已删除子事件；不需要把本机关系写入远端文档。
      return (
        category: null,
        deleted: DeletedEventRelation(
          categoryId: category.id,
          parentName: category.name,
          eventName: label,
          isParentEvent: false,
          deletedAt: category.updatedAt > 0 ? category.updatedAt : 1,
        ),
      );
    }
    if (categoryId != null && categoryId.isNotEmpty) {
      final deleted = deletedByIdentity[(categoryId, label)];
      if (deleted != null) return (category: null, deleted: deleted);
    }
    // 兼容没有可识别父 ID 的旧记录；有歧义时不猜测归属。
    final liveMatches = categoriesByLabel[label] ?? const <Category>[];
    final deletedMatches =
        deletedByLabel[label] ?? const <DeletedEventRelation>[];
    if (liveMatches.length == 1 && deletedMatches.isEmpty) {
      return (category: liveMatches.single, deleted: null);
    }
    if (liveMatches.isEmpty && deletedMatches.length == 1) {
      return (category: null, deleted: deletedMatches.single);
    }
    return temporary;
  }
}
