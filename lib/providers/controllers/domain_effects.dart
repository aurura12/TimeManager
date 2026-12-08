import '../../models/category.dart';
import '../../models/deleted_event_relation.dart';
import '../../models/deleted_snapshots.dart';
import '../../models/schedule_template.dart';
import '../../models/target.dart';
import '../../models/time_slot.dart';

/// 域 controller 需要的跨域副作用与门禁。
///
/// 全部是闭包：controller 因此不认识 Provider，也没法顺手读到别的域状态。
class ScheduleDomainEffects {
  const ScheduleDomainEffects({
    required this.isAlive,
    required this.isInitialLoadFinished,
    required this.allowMutation,
    required this.mutationBlockedMessage,
    required this.markCategoriesChanged,
    required this.markCategoriesPending,
    required this.propagateCategoryRename,
    required this.removeTargetsForCategory,
    required this.restoreTargetsForCategory,
    required this.applySubCategoryMoveReferences,
    required this.markAllSlotsDirty,
    required this.invalidateTargetStats,
    required this.markTemplatesChanged,
    required this.currentDate,
    required this.currentSlots,
    required this.applySlotEntries,
    required this.markTargetsPending,
    required this.findCategoryById,
    required this.effectiveDeletedRelations,
    required this.isDeletedEventName,
    required this.slotMatchesTarget,
    required this.recordedSlotCategoryIds,
    required this.hasAmbiguousSlotHistory,
    required this.hasCategoryLabelHistory,
    required this.slotsOnDateKey,
    required this.saveNow,
    required this.reportError,
    required this.scheduleSave,
  });

  /// Provider 是否还没被 dispose。
  final bool Function() isAlive;

  /// 初始加载是否已结束；未结束时不广播，避免启动期刷新风暴。
  final bool Function() isInitialLoadFinished;

  /// 当前是否允许改日程数据（初始化中、身份切换、覆盖事务会拒绝）。
  final bool Function() allowMutation;

  /// 拒绝变更时给用户看的文案。
  final String? Function() mutationBlockedMessage;

  /// 分类域变脏：脏标记、结构版本号、统计缓存失效。
  final void Function() markCategoriesChanged;

  /// 分类需要推到 Gitee。
  final void Function() markCategoriesPending;

  /// 改名向槽位/目标/模板/撤销快照传播（跨域写，必须在状态层完成）。
  final void Function(String categoryId, Map<String, String> renames)
      propagateCategoryRename;

  /// 删除分类时级联删目标，返回撤销快照。
  final List<DeletedTargetSnapshot> Function(String categoryId, int nowMs)
      removeTargetsForCategory;

  /// 撤销删除分类时把级联删掉的目标原位放回。
  final bool Function(List<DeletedTargetSnapshot> removed, int nowMs)
      restoreTargetsForCategory;

  /// 子事件换父事件：改槽位与目标上的 categoryId，并标脏。
  final void Function(
    String fromCategoryId,
    String toCategoryId,
    String subName,
    int nowMs,
  ) applySubCategoryMoveReferences;

  /// 时间块全量标脏（分类结构变化后需要整份重写）。
  final void Function() markAllSlotsDirty;

  /// 目标统计缓存整体失效。
  final void Function() invalidateTargetStats;

  /// 模板域变脏（脏标记 + 版本号）。
  final void Function() markTemplatesChanged;

  /// 当前查看的日期。
  final DateTime Function() currentDate;

  /// 当前日期的槽位（未就绪时由状态层按既有三态返回）。
  final List<TimeSlot> Function() currentSlots;

  /// 把模板/昨天的条目落到当日槽位（跨域写，含撤销快照与日历同步）。
  final void Function(List<TemplateSlot> entries, ApplyTemplateMode mode)
      applySlotEntries;

  /// 目标需要推到 Gitee。
  final void Function() markTargetsPending;

  /// 只读：按 id 找分类。
  final Category? Function(String? id) findCategoryById;

  /// 只读：当前仍然生效的删除关系。
  final List<DeletedEventRelation> Function() effectiveDeletedRelations;

  /// 只读：事件名是否已被删除。
  final bool Function(String eventName) isDeletedEventName;

  /// 只读：时间块是否计入某个目标。
  final bool Function(TimeSlot slot, Target target) slotMatchesTarget;

  /// 只读：标签为某个值的已记录槽位分别归属哪个分类。
  final Iterable<String?> Function(String label) recordedSlotCategoryIds;

  /// 只读：是否存在归属不明的历史记录。
  final bool Function(String label, Set<String> knownCategoryIds)
      hasAmbiguousSlotHistory;

  /// 只读：某分类下是否已有同名历史记录（槽位 / 目标 / 模板）。
  final bool Function(String categoryId, String label) hasCategoryLabelHistory;

  /// 只读：按日期键取槽位，不生成新日期。
  final List<TimeSlot>? Function(String dateKey) slotsOnDateKey;

  /// 立即落盘并等待结果；失败时调用方负责回滚。
  final Future<bool> Function() saveNow;

  /// 上报可恢复错误（例如保存失败）。
  final void Function(String message, Object error, StackTrace stackTrace)
      reportError;

  /// 立即落盘（内部会串行化并合并等待中的编辑）。
  final void Function() scheduleSave;
}
