import 'target.dart';

/// 目标列表的纯状态：列表、删除墓碑、文档时间戳、脏标记与归属身份。
///
/// 落盘、notify、待同步标记、统计缓存失效仍由 TimeProvider 负责；
/// 这里只维护「盖戳 + 清墓碑 + 插入/替换/删除」这组不变量，避免有人少写一步。
class TargetState {
  final List<Target> targets = <Target>[];

  /// 删除墓碑：id → 删除时间戳（毫秒）。合并时墓碑时间戳大于远端 updatedAt 才判删除。
  final Map<String, int> deletedTargets = <String, int>{};

  /// 目标文档最后修改时间（毫秒），用于合并顺序基准。
  int docUpdatedAt = 0;

  bool dirty = false;

  /// 修改发生时归属的身份（捕获当时的 scheduleUser.code，避免切身份后错写）。
  String userCode = '';

  Target? byId(String id) {
    for (final target in targets) {
      if (target.id == id) return target;
    }
    return null;
  }

  int indexOf(String id) => targets.indexWhere((target) => target.id == id);

  /// 新增目标：盖 updatedAt、清同 id 墓碑，再按 [index] 插入（null 追加到末尾）。
  Target insert(Target target, {int? index, required int nowMs}) {
    final stamped = target.copyWith(updatedAt: nowMs);
    deletedTargets.remove(stamped.id);
    if (index == null) {
      targets.add(stamped);
    } else {
      targets.insert(index.clamp(0, targets.length), stamped);
    }
    docUpdatedAt = nowMs;
    dirty = true;
    return stamped;
  }

  /// 替换同 id 目标并返回替换前的那份；找不到时返回 null 且不改任何状态。
  Target? replace(Target target, {required int nowMs}) {
    final index = indexOf(target.id);
    if (index == -1) return null;
    final previous = targets[index];
    targets[index] = target.copyWith(updatedAt: nowMs);
    deletedTargets.remove(target.id);
    docUpdatedAt = nowMs;
    dirty = true;
    return previous;
  }

  /// 删除并写墓碑；返回删除前的下标，找不到时返回 null。
  int? removeForDelete(Target target, {required int nowMs}) {
    final index = indexOf(target.id);
    if (index == -1) return null;
    targets.removeAt(index);
    deletedTargets[target.id] = nowMs;
    docUpdatedAt = nowMs;
    dirty = true;
    return index;
  }

  /// 拖动排序：只动顺序，不盖目标的 updatedAt（顺序不属于目标自身内容）。
  void reorder(int oldIndex, int newIndex, {required int nowMs}) {
    final item = targets.removeAt(oldIndex);
    targets.insert(newIndex, item);
    docUpdatedAt = nowMs;
    dirty = true;
  }
}
