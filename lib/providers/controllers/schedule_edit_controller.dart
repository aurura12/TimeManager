import 'dart:async';

import '../../models/category.dart';
import '../../models/category_labels.dart';
import '../../models/schedule_template.dart';
import '../../models/time_slot.dart';
import '../../models/time_slot_resize.dart';
import '../../models/voice_schedule_draft.dart';
import '../../services/voice_schedule_slot_planner.dart';
import '../../services/schedule_day_store.dart';
import '../../services/schedule_editor.dart';
import '../../utils/schedule_date_key.dart';
import 'domain_views.dart';
import 'schedule_edit_effects.dart';

/// 日程编辑域：槽位三态查询、编辑写入、撤销重做。
///
/// 不继承 ChangeNotifier：通知由 [ScheduleEditEffects.notify] 走门面原有的
/// 闸门，避免「controller 自通知 + 门面转发」造成双发。
class ScheduleEditController {
  ScheduleEditController({required this.state, required this.effects});

  final ScheduleStateView state;
  final ScheduleEditEffects effects;

  /// 当前日期的槽位。
  ///
  /// 三态：未加载结束 → 144 个空槽（每次新列表）；已加载但未就绪 → 空表；
  /// 就绪 → 存储里的活列表，UI 可以原地改字段。
  List<TimeSlot> get slots {
    if (!effects.isInitialLoadFinished()) return _generateInitialSlots();
    if (!effects.isScheduleReady()) return const <TimeSlot>[];
    return state.days.ensure(dateKeyFor(effects.currentDate()));
  }

  /// 指定日期的槽位；未就绪返回 null，且不会顺手生成空日。
  List<TimeSlot>? getSlotsForDate(String dateKey) {
    if (!effects.isScheduleReady()) return null;
    return state.days[dateKey];
  }

  /// 获取（必要时生成）指定日期的 144 槽位，供双列视图按日期渲染。
  /// 空槽不会被标记为 dirty，不会触发落盘。
  List<TimeSlot> slotsForDate(DateTime date) {
    if (!effects.isInitialLoadFinished()) return _generateInitialSlots();
    if (!effects.isScheduleReady()) return const <TimeSlot>[];
    return state.days.ensure(dateKeyFor(date));
  }

  /// 对外暴露的日期 key（与撤销栈 / 同步分片同一格式）。
  String dateKeyFor(DateTime date) => scheduleDateKeyOf(date);


  /// 切换一格记录状态。
  void toggleSlot(int index) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) {
      return; // 恢复失败或远程视图只读，禁止编辑本地数据
    }
    final dateKey = dateKeyFor(effects.currentDate());
    final daySlots = slots;
    if (!state.editor.isToggleable(daySlots, index)) {
      effects.reportScheduleStatus('空时段不能直接记录，请先选择分类');
      return;
    }
    saveSnapshotFor(dateKey);
    final outcome = state.editor.toggle(
      daySlots,
      index,
      now: DateTime.now(),
    );
    if (outcome != ScheduleToggleOutcome.changed) return;
    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    effects.markPendingSync(dateKey);
    effects.scheduleDataSave();
    effects.notify();
  }

  void clearAll() {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) return;
    final dateKey = dateKeyFor(effects.currentDate());
    final daySlots = state.days.ensure(dateKey);
    saveSnapshotFor(dateKey);
    // 自记录槽写墓碑，保证整日清空跨设备可传播；
    // 日历块不写墓碑（其显示由 Google pull + 忽略列表管理）
    state.editor.clearRecorded(daySlots, now: DateTime.now());
    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    effects.markPendingSync();
    effects.scheduleDataSave();
    effects.notify();
    effects.scheduleCalendarSync();
  }

  /// 一次清除一个可见格（可能包含多个槽位），只产生一条撤销记录。
  ///
  /// 返回是否真的清掉了一格：只读 / 被阻塞 / 空格位都返回 false，
  /// 供 UI 判断要不要给删除反馈。日历导入块不写墓碑，改为登记忽略项。
  bool removeEventFromSlot(int index, {DateTime? date, int? end}) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) return false;
    final targetDate = date ?? effects.currentDate();
    final dateKey = dateKeyFor(targetDate);
    final daySlots = slotsForDate(targetDate);
    final last = end ?? index;
    if (index < 0 || last < index || last >= daySlots.length) return false;
    var removed = false;
    var localChanged = false;
    for (var i = index; i <= last; i++) {
      if (!daySlots[i].recorded) continue;
      if (!removed) saveSnapshotFor(dateKey);
      removed = true;
      if (daySlots[i].isFromCalendar) {
        // 导入事件的处理会同步清掉同一事件的其余槽位。
        effects.dismissCalendarImport(i, date: targetDate);
      } else {
        state.editor.clearSlotAt(daySlots, i, markDeleted: true);
        localChanged = true;
      }
    }
    if (localChanged) {
      effects.markSlotsDirty(dateKey);
      effects.invalidateTargetDate(dateKey);
      // 编辑当前日期走完整同步链路；三列视图的其他日期也要同步到对应 Gitee 文件。
      if (date == null || dateKey == dateKeyFor(effects.currentDate())) {
        effects.markPendingSync();
        effects.scheduleCalendarSync();
      } else {
        effects.markPendingSync(dateKey);
      }
      effects.scheduleDataSave();
      effects.notify();
    }
    return removed;
  }

  /// 把模板条目落到当前日期的槽位。
  ///
  /// 全量覆盖会清空当天全部槽位，因此要顺带清掉撤销快照之外的状态：
  /// 重新生成空白日、并在开启日历时重新拉取导入事件。
  void applySlotEntries(List<TemplateSlot> entries, ApplyTemplateMode mode) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) return;
    saveSnapshotFor();

    final dateKey = dateKeyFor(effects.currentDate());
    if (mode == ApplyTemplateMode.replaceAll) {
      state.days[dateKey] = _generateInitialSlots();
      // 恢复日历导入事件（replaceAll 清空了全部 slot，需要重新拉取日历数据）
      if (effects.isGoogleCalendarSyncEnabled()) {
        unawaited(effects.pullGoogleCalendarForCurrentDate());
      }
    }

    state.editor.applyEntries(
      slots,
      entries,
      mode,
      resolveCategoryId: effects.resolveCategoryIdForLabel,
    );

    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    effects.markPendingSync();
    effects.scheduleDataSave();
    effects.notify();
    effects.scheduleCalendarSync();
  }

  void saveSnapshotFor([String? dateKey]) {
    final key = dateKey ?? dateKeyFor(effects.currentDate());
    state.editor.pushSnapshot(
      key,
      state.days.ensure(key),
    );
  }

  void assignCategoryToSlots(Set<int> indices, Category category,
      {String? subLabel, DateTime? date}) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) return;
    if (indices.isEmpty) return;

    // 未指定日期时维持原有行为（操作当前日期，走完整同步链路）
    final targetDate = date ?? effects.currentDate();
    final dateKey = dateKeyFor(targetDate);
    final label = subLabel ?? category.name;
    if (label.trim() == deletedCategoryName) return;
    final daySlots = slotsForDate(targetDate);

    saveSnapshotFor(dateKey);

    state.editor.assign(
      daySlots,
      indices,
      label: label,
      categoryId: category.id,
      color: category.color,
      now: DateTime.now(),
    );
    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    // 编辑当前日期走完整同步链路；三列视图的其他日期也要同步到对应 Gitee 文件。
    if (date == null || dateKey == dateKeyFor(effects.currentDate())) {
      effects.markPendingSync();
      effects.scheduleCalendarSync();
    } else {
      effects.markPendingSync(dateKey);
    }
    effects.scheduleDataSave();
    effects.notify();
  }

  /// 把已记录时间块的起点或终点拖到新的槽位，从而拉长 / 缩短这个块。
  ///
  /// 与涂色一致，目标范围内已有的相邻记录会被直接覆盖；被裁掉的一端写
  /// 删除墓碑，避免远端旧条目按 `ts` 合并复活。一次调用只产生一条撤销快照。
  ///
  /// 提交前会重新定位块并核对事件身份：拖拽期间若被后台同步 / 撤销改写，
  /// 直接放弃写入而不是把别的块拉长。
  bool resizeTimeBlock(TimeSlotResizeRequest request) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) return false;
    final dateKey = dateKeyFor(request.date);
    final daySlots = slotsForDate(request.date);
    // 先校验再存快照：无效拖拽不该产生历史记录。
    final plan = state.editor.planResize(daySlots, request);
    if (plan == null) return false;

    saveSnapshotFor(dateKey);
    state.editor.applyResize(daySlots, request, plan, now: DateTime.now());

    effects.markSlotsDirty(dateKey);
    effects.invalidateTargetDate(dateKey);
    if (dateKey == dateKeyFor(effects.currentDate())) {
      effects.markPendingSync();
      effects.scheduleCalendarSync();
    } else {
      effects.markPendingSync(dateKey);
    }
    effects.scheduleDataSave();
    effects.notify();
    return true;
  }

  /// 应用语音解析出的日程草稿。
  ///
  /// 已匹配事件时沿用已有分类 ID；未匹配时只写入一次性标签，不把临时事件
  /// 添加到分类列表。真正的槽位写入仍复用 [assignCategoryToSlots]，因此会
  /// 进入同一套撤销、持久化和同步流程。
  VoiceScheduleApplyResult applyVoiceSchedule(
    VoiceScheduleDraft draft, {
    VoiceScheduleConflictMode mode = VoiceScheduleConflictMode.fillEmptyOnly,
  }) {
    if (!effects.allowMutation() || effects.isRemoteViewEnabled()) {
      return const VoiceScheduleApplyResult(
        appliedSlotCount: 0,
        conflictCount: 0,
      );
    }

    final targetDate = DateTime(
      draft.date.year,
      draft.date.month,
      draft.date.day,
    );
    final daySlots = slotsForDate(targetDate);
    final plan = VoiceScheduleSlotPlanner.plan(
      slots: daySlots,
      draft: draft,
      mode: mode,
    );
    if (plan.indicesToApply.isEmpty) {
      return VoiceScheduleApplyResult(
        appliedSlotCount: 0,
        conflictCount: plan.conflictCount,
      );
    }

    final matchedCategory = draft.categoryId == null
        ? null
        : effects.categories().cast<Category?>().firstWhere(
              (category) => category?.id == draft.categoryId,
              orElse: () => null,
            );
    final category = matchedCategory == null
        ? Category(
            name: draft.label,
            color: effects.voiceFallbackColor(),
          )
        : Category(
            id: matchedCategory.id,
            name: draft.label,
            color: matchedCategory.color,
          );

    assignCategoryToSlots(
      plan.indicesToApply,
      category,
      date: targetDate,
    );
    return VoiceScheduleApplyResult(
      appliedSlotCount: plan.indicesToApply.length,
      conflictCount: plan.conflictCount,
    );
  }


  String get _historyDateKey =>
      state.editor.lastEditedDateKey ?? dateKeyFor(effects.currentDate());

  bool get canUndo =>
      effects.mutationBlockedMessage() == null &&
      state.editor.canUndoFor(_historyDateKey);

  bool get canRedo =>
      effects.mutationBlockedMessage() == null &&
      state.editor.canRedoFor(_historyDateKey);

  /// 该日期自上次清空历史以来被编辑过多少次（含撤销 / 重做）。
  ///
  /// 提示条撤销靠它确认「栈顶仍然是我删掉的那一次编辑」：删除之后用户
  /// 又刷了一格或拖了边界，版本就会变，撤销应该拒绝而不是撤掉新编辑。
  int editVersionOn(String dateKey) => state.editor.editVersionOn(dateKey);

  /// 撤销指定日期的最近一次编辑（SnackBar 撤销按钮专用）。
  ///
  /// 与 [undo] 的区别：用户点提示条上的「撤销」时，当前编辑焦点可能
  /// 已经切到别的日期，这里显式定位到删除发生的那一天。返回 false
  /// 表示撤销已失效：该日期没有可撤销的编辑，或删除之后又发生了新的
  /// 编辑（[expectedVersion] 不匹配），此时不能把别人的编辑撤掉。
  bool undoLastChangeOnDate(String dateKey, {int? expectedVersion}) {
    if (!effects.allowMutation()) return false;
    if (!state.editor.canUndoFor(dateKey)) return false;
    if (expectedVersion != null && editVersionOn(dateKey) != expectedVersion) {
      return false;
    }
    state.editor.markLastEdited(dateKey);
    undo();
    return true;
  }

  void undo() {
    if (!effects.allowMutation() || !canUndo) return;
    final dateKey = _historyDateKey;
    final current = state.days.ensure(dateKey);
    final restored = state.editor.undo(dateKey, current);
    if (restored == null) return;
    _applyRestoredSlots(dateKey, restored);
  }

  void redo() {
    if (!effects.allowMutation() || !canRedo) return;
    final dateKey = _historyDateKey;
    final current = state.days.ensure(dateKey);
    final restored = state.editor.redo(dateKey, current);
    if (restored == null) return;
    _applyRestoredSlots(dateKey, restored);
  }

  /// 把撤销 / 重做算出的槽位表换回存储并走完整生效链路。
  void _applyRestoredSlots(String dateKey, List<TimeSlot> restored) {
    state.days[dateKey] = restored;
    effects.invalidateTargetDate(dateKey);
    effects.markSlotsDirty(dateKey);
    effects.markPendingSync(dateKey);
    effects.scheduleDataSave();
    effects.notify();
    if (dateKey == dateKeyFor(effects.currentDate())) {
      effects.scheduleCalendarSync();
    }
  }

  List<TimeSlot> _generateInitialSlots() => ScheduleDayStore.emptyDay();
}
