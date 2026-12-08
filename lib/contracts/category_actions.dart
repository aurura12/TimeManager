import '../models/category.dart';
import '../models/category_mutation_result.dart';
import '../models/deleted_snapshots.dart';

/// 分类增删改与排序的写入面。
///
/// 读分类树的组件走 [CategorySidebarView]，需要写操作时才拿这个接口。
abstract interface class CategoryActions {
  CategoryMutationResult addCategoryWithResult(Category category);

  CategoryMutationResult updateCategoryWithResult(
    int index,
    Category newCategory, {
    Map<String, String> subCategoryRenames = const {},
    Category? expectedCategory,
  });

  DeletedCategorySnapshot? deleteCategory(int index);

  bool undoDeleteCategory(DeletedCategorySnapshot snapshot);

  bool setCategoryArchived(String categoryId, bool archived);

  void moveSubCategory(
    String fromCategoryId,
    String toCategoryId,
    String subName,
  );

  void reorderCategories(int oldIndex, int newIndex);

  void setCategoryExpandState(String categoryId, bool isExpanded);

  String? resolveCategoryIdForLabel(String label);
}
