import '../models/deleted_snapshots.dart';
import '../models/target.dart';

/// 目标增删改与排序的写入面；读进度走 [TargetStatsQuery]。
abstract interface class TargetActions {
  void addTarget(Target target, {int? index});

  Future<bool> updateTarget(Target newTarget);

  DeletedTargetSnapshot? deleteTarget(Target target);

  bool undoDeleteTarget(Target target, {int? previousIndex});

  void reorderTargets(int oldIndex, int newIndex);
}
