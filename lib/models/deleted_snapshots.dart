import 'category.dart';
import 'deleted_event_relation.dart';
import 'target.dart';

/// 目标删除的撤销快照：目标本体 + 删除前在列表中的位置。
///
/// 目标顺序由用户手工拖动决定，撤销必须原位放回，不能追到末尾。
class DeletedTargetSnapshot {
  final Target target;
  final int previousIndex;

  const DeletedTargetSnapshot({
    required this.target,
    required this.previousIndex,
  });
}

/// 分类删除的撤销快照：保留分类本体、原位置、被级联删除的目标，以及
/// 删除前该分类已有的「已删除事件关系」，供提示条撤销时恢复。
class DeletedCategorySnapshot {
  final Category category;
  final int previousIndex;
  final List<DeletedTargetSnapshot> cascadeDeletedTargets;

  /// 删除前就存在的删除关系（例如之前单独删过某个子事件）。删除分类时
  /// 会把这些关系覆盖成新的 deletedAt，撤销要把它们原样放回去，否则
  /// 统计口径会把那些早就删掉的子事件重新算成存活。
  final List<DeletedEventRelation> previousDeletedRelations;

  const DeletedCategorySnapshot({
    required this.category,
    required this.previousIndex,
    required this.cascadeDeletedTargets,
    required this.previousDeletedRelations,
  });
}
