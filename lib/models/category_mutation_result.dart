enum CategoryMutationStatus { success, validationError, blocked, invalidIndex }

/// 分类新增/编辑的明确结果。
///
/// addCategory / updateCategory 继续保留 bool 返回值供旧调用方使用；新调用方
/// 应使用带 Result 后缀的方法，以区分输入错误、状态阻塞和非法索引。
class CategoryMutationResult {
  final CategoryMutationStatus status;
  final String? error;

  const CategoryMutationResult._(this.status, this.error);

  const CategoryMutationResult.success()
      : this._(CategoryMutationStatus.success, null);

  const CategoryMutationResult.validationError(String message)
      : this._(CategoryMutationStatus.validationError, message);

  const CategoryMutationResult.blocked(String message)
      : this._(CategoryMutationStatus.blocked, message);

  const CategoryMutationResult.invalidIndex(String message)
      : this._(CategoryMutationStatus.invalidIndex, message);

  bool get isSuccess => status == CategoryMutationStatus.success;
}
