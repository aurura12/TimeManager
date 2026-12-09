import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../contracts/target_actions.dart';
import '../../models/deleted_snapshots.dart';
import '../../models/target.dart';
import 'domain_effects.dart';
import 'domain_views.dart';

/// 目标域：列表读取与增删改、排序、删除撤销。
///
/// 统计读数（进度/历史/打卡状态）不在这一域，后续由 StatisticsController
/// 承担；这里只管目标文档本身。
class TargetController extends ChangeNotifier implements TargetActions {
  TargetController({required this.state, required this.effects});

  final TargetStateView state;
  final ScheduleDomainEffects effects;

  List<Target> get targets => List.unmodifiable(state.target.targets);

  Target? targetById(String id) => state.target.byId(id);

  @override
  void addTarget(Target target, {int? index}) {
    if (!effects.allowMutation()) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    state.target.insert(target, index: index, nowMs: nowMs);
    effects.markTargetsPending();
    effects.scheduleSave();
    _notify();
    effects.invalidateTargetStats();
  }

  /// 更新目标并等待本地保存完成。
  ///
  /// 保存失败时回滚内存中的目标，调用方可以据此决定是否关闭编辑页。
  @override
  Future<bool> updateTarget(Target newTarget) async {
    if (!effects.allowMutation()) return false;
    final index = state.target.indexOf(newTarget.id);
    if (index == -1) return false;

    final hadDeletedTombstone =
        state.target.deletedTargets.containsKey(newTarget.id);
    final previousDeletedAt = state.target.deletedTargets[newTarget.id];
    final previousDocumentUpdatedAt = state.target.docUpdatedAt;
    final previousTargetsDirty = state.target.dirty;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    final previousTarget = state.target.replace(newTarget, nowMs: nowMs)!;

    bool saved;
    try {
      saved = await effects.saveNow();
    } catch (e, stackTrace) {
      effects.reportError('目标更新保存失败', e, stackTrace);
      saved = false;
    }
    if (!saved) {
      state.target.targets[index] = previousTarget;
      if (hadDeletedTombstone) {
        state.target.deletedTargets[newTarget.id] = previousDeletedAt!;
      } else {
        state.target.deletedTargets.remove(newTarget.id);
      }
      state.target.docUpdatedAt = previousDocumentUpdatedAt;
      state.target.dirty = previousTargetsDirty;
      return false;
    }

    effects.markTargetsPending();
    _notify();
    effects.invalidateTargetStats();
    return true;
  }

  /// 删除目标并返回撤销快照（含删除前的位置）。
  @override
  DeletedTargetSnapshot? deleteTarget(Target target) {
    if (!effects.allowMutation()) return null;
    final index = state.target.removeForDelete(
      target,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (index == null) return null;
    effects.markTargetsPending();
    effects.scheduleSave();
    _notify();
    effects.invalidateTargetStats();
    return DeletedTargetSnapshot(target: target, previousIndex: index);
  }

  /// 恢复刚删除的目标（提示条撤销专用）。
  ///
  /// 复用 [addTarget]：它已内置「移除墓碑 + updatedAt 提到当前时间」，
  /// 恢复后的目标在与远端文档合并时能胜过旧墓碑。
  @override
  bool undoDeleteTarget(Target target, {int? previousIndex}) {
    if (!effects.allowMutation()) return false;
    if (state.target.targets.any((t) => t.id == target.id)) return false;
    addTarget(target, index: previousIndex);
    return true;
  }

  @override
  void reorderTargets(int oldIndex, int newIndex) {
    if (!effects.allowMutation()) return;
    state.target.reorder(
      oldIndex,
      newIndex,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    effects.markTargetsPending();
    effects.scheduleSave();
    _notify();
  }

  void _notify() {
    if (!effects.isAlive() || !effects.isInitialLoadFinished()) return;
    super.notifyListeners();
  }
}
