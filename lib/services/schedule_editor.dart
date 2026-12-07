import 'package:material_ui/material_ui.dart';

import '../models/schedule_template.dart';
import '../models/time_slot.dart';
import '../models/time_slot_resize.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/time_block_resize.dart';

/// 一次槽位开关操作的结果。
///
/// 空槽不能直接标记为「已记录」：没有内容却置 recorded 会在序列化时
/// 产出 l:null 的空标签，必须先以「选择分类」等方式填入内容。
enum ScheduleToggleOutcome {
  /// 状态已改变，调用方需要落盘 / 标脏 / 通知。
  changed,

  /// 槽位为空，拒绝操作，调用方负责提示。
  emptySlot,

  /// 参数或数据不成立，静默放弃。
  rejected,
}

/// 一次拖拽缩放算出的新旧范围（索引均含端点）。
class TimeBlockResizePlan {
  const TimeBlockResizePlan({
    required this.oldStart,
    required this.oldEnd,
    required this.newStart,
    required this.newEnd,
  });

  final int oldStart;
  final int oldEnd;
  final int newStart;
  final int newEnd;
}

/// 时间块的编辑与撤销历史。
///
/// 这里只做「给定一天的 144 个槽位，把它改成什么样」以及撤销 / 重做栈的
/// 维护，不碰持久化、同步标记、提示条和 UI 通知——那些属于 TimeProvider 的
/// 职责。槽位列表仍由调用方持有，本类只就地修改或返回替换后的新列表，
/// 因此可以脱离状态层单独测试。
class ScheduleEditor {
  ScheduleEditor({
    this.maxStackSize = 20,
    this.maxUndoDayCount = 7,
  });

  /// 单日最多可撤销的步数。
  final int maxStackSize;

  /// 最多保留多少天的撤销历史。
  final int maxUndoDayCount;

  final Map<String, List<List<TimeSlot>>> _undoStacks = {};
  final Map<String, List<List<TimeSlot>>> _redoStacks = {};
  final Map<String, int> _editVersionByDate = {};
  String? _lastEditedDateKey;

  /// 最近一次被编辑的日期（撤销 / 重做按它定位，而不是当前视图日期）。
  String? get lastEditedDateKey => _lastEditedDateKey;

  /// 生成一天 144 个空白槽位。
  static List<TimeSlot> emptyDaySlots() {
    return List.generate(kDaySlotCount, (index) {
      final hour = index ~/ 6;
      final minute10 = index % 6;
      return TimeSlot(hour: hour, minute10: minute10, recorded: false);
    });
  }

  List<TimeSlot> copySlots(List<TimeSlot> slots) => slots
      .map((s) => TimeSlot(
            hour: s.hour,
            minute10: s.minute10,
            recorded: s.recorded,
            label: s.label,
            categoryId: s.categoryId,
            color: s.color,
            isFromCalendar: s.isFromCalendar,
            calendarEventId: s.calendarEventId,
            modifiedAt: s.modifiedAt,
            deletedAt: s.deletedAt,
          ))
      .toList();

  /// 该日期自上次清空历史以来被编辑过多少次（含撤销 / 重做）。
  ///
  /// 提示条撤销靠它确认「栈顶仍然是我删掉的那一次编辑」：删除之后用户
  /// 又刷了一格或拖了边界，版本就会变，撤销应该拒绝而不是撤掉新编辑。
  int editVersionOn(String dateKey) => _editVersionByDate[dateKey] ?? 0;

  bool canUndoFor(String dateKey) => _undoStacks[dateKey]?.isNotEmpty ?? false;

  bool canRedoFor(String dateKey) => _redoStacks[dateKey]?.isNotEmpty ?? false;

  /// 把后续撤销定位到 [dateKey]（提示条撤销用）。
  void markLastEdited(String dateKey) => _lastEditedDateKey = dateKey;

  /// 身份切换、远端覆盖、备份恢复后，历史必须整体作废。
  void clearHistory() {
    _undoStacks.clear();
    _redoStacks.clear();
    _editVersionByDate.clear();
    _lastEditedDateKey = null;
  }

  /// 在任何写操作之前记录一次撤销快照。
  ///
  /// 新编辑会开启新的历史分支，因此同时清空重做栈。
  void pushSnapshot(String dateKey, List<TimeSlot> daySlots) {
    _lastEditedDateKey = dateKey;
    _redoStacks.clear();
    final stack = _undoStacks.remove(dateKey) ?? <List<TimeSlot>>[];
    _undoStacks[dateKey] = stack;
    while (_undoStacks.length > maxUndoDayCount) {
      _undoStacks.remove(_undoStacks.keys.first);
    }
    stack.add(copySlots(daySlots));
    if (stack.length > maxStackSize) stack.removeAt(0);
    bumpEditVersion(dateKey);
  }

  void bumpEditVersion(String dateKey) {
    _editVersionByDate[dateKey] = editVersionOn(dateKey) + 1;
    // 与撤销栈同步裁剪，避免长期使用后无限增长。
    if (_editVersionByDate.length > maxUndoDayCount) {
      _editVersionByDate.removeWhere((key, _) => !_undoStacks.containsKey(key));
    }
  }

  /// 撤销该日期最近一次编辑，返回替换后的槽位列表；没有可撤销内容时返回 null。
  List<TimeSlot>? undo(String dateKey, List<TimeSlot> currentSlots) {
    final stack = _undoStacks[dateKey];
    if (stack == null || stack.isEmpty) return null;
    _redoStacks.putIfAbsent(dateKey, () => <List<TimeSlot>>[])
        .add(copySlots(currentSlots));
    return _restore(dateKey, stack.removeLast(), currentSlots);
  }

  /// 重做该日期最近一次被撤销的编辑；没有可重做内容时返回 null。
  List<TimeSlot>? redo(String dateKey, List<TimeSlot> currentSlots) {
    final stack = _redoStacks[dateKey];
    if (stack == null || stack.isEmpty) return null;
    _undoStacks.putIfAbsent(dateKey, () => <List<TimeSlot>>[])
        .add(copySlots(currentSlots));
    return _restore(dateKey, stack.removeLast(), currentSlots);
  }

  List<TimeSlot> _restore(
      String dateKey, List<TimeSlot> snapshot, List<TimeSlot> previous) {
    final restored = copySlots(snapshot);
    final now = DateTime.now();
    for (var index = 0; index < restored.length; index++) {
      final before = previous[index];
      final after = restored[index];
      if (before.recorded == after.recorded &&
          before.label == after.label &&
          before.categoryId == after.categoryId &&
          before.color == after.color &&
          before.isFromCalendar == after.isFromCalendar &&
          before.calendarEventId == after.calendarEventId) {
        // 未编辑的槽位保留现有同步版本。
        after.modifiedAt = before.modifiedAt;
        after.deletedAt = before.deletedAt;
        continue;
      }
      // 撤销 / 重做本身是一次新编辑，不能恢复旧版本时间戳。
      after.modifiedAt = now;
      after.deletedAt = after.recorded ? null : now;
    }
    bumpEditVersion(dateKey);
    return restored;
  }

  /// 该槽位是否可被开关：要么已记录，要么已有内容。
  ///
  /// 空槽不能直接置 recorded——没有内容却置 recorded 会在序列化时产出
  /// l:null 空标签，必须先以「选择分类」等方式填入内容。
  bool isToggleable(List<TimeSlot> daySlots, int index) {
    if (index < 0 || index >= daySlots.length) return false;
    final slot = daySlots[index];
    return slot.recorded || (slot.label != null && slot.label!.isNotEmpty);
  }

  /// 开关一个槽位的 recorded 状态。
  ScheduleToggleOutcome toggle(
    List<TimeSlot> daySlots,
    int index, {
    required DateTime now,
  }) {
    if (index < 0 || index >= daySlots.length) {
      return ScheduleToggleOutcome.rejected;
    }
    final slot = daySlots[index];
    if (!slot.recorded && (slot.label == null || slot.label!.isEmpty)) {
      return ScheduleToggleOutcome.emptySlot;
    }
    slot.recorded = !slot.recorded;
    if (slot.recorded) {
      slot.modifiedAt = now;
      slot.deletedAt = null;
    } else {
      slot.deletedAt = now;
    }
    return ScheduleToggleOutcome.changed;
  }

  /// 清空一天内所有已记录槽位（日历导入的块不写墓碑，其显示由忽略列表管理）。
  void clearRecorded(List<TimeSlot> daySlots, {required DateTime now}) {
    for (var index = 0; index < daySlots.length; index++) {
      if (daySlots[index].recorded) {
        clearSlotAt(
          daySlots,
          index,
          markDeleted: !daySlots[index].isFromCalendar,
          now: now,
        );
      }
    }
  }

  /// 把分类写到指定槽位。
  void assign(
    List<TimeSlot> daySlots,
    Iterable<int> indices, {
    required String label,
    required String categoryId,
    required Color color,
    required DateTime now,
  }) {
    for (final index in indices) {
      if (index < 0 || index >= daySlots.length) continue;
      final slot = daySlots[index];
      slot.recorded = true;
      slot.label = label;
      slot.categoryId = categoryId;
      slot.color = color;
      slot.isFromCalendar = false;
      slot.calendarEventId = null;
      slot.modifiedAt = now;
      slot.deletedAt = null;
    }
  }

  /// 校验一次拖拽并算出新的块范围；数据在此期间被改写时返回 null。
  ///
  /// 与 [applyResize] 分开是因为调用方必须在这两步之间插入撤销快照：
  /// 无效拖拽不该产生历史，有效拖拽必须先存旧状态再改数据。
  ///
  /// 提交前会重新定位块并核对事件身份：拖拽期间若被后台同步 / 撤销改写，
  /// 直接放弃写入而不是把别的块拉长。
  TimeBlockResizePlan? planResize(
    List<TimeSlot> daySlots,
    TimeSlotResizeRequest request,
  ) {
    if (request.expectedLabel.trim().isEmpty) return null;
    if (daySlots.length != kDaySlotCount) return null;

    final anchorIndex = request.anchorIndex;
    if (anchorIndex < 0 || anchorIndex >= daySlots.length) return null;
    final range = findTimeBlockRange(daySlots, anchorIndex);
    if (range == null) return null;

    final first = daySlots[range.start];
    if (first.isFromCalendar) return null;
    // UI 传回的范围和身份只用来校验，真正的位置以当前数据为准
    if (range.start != request.expectedStart ||
        range.end != request.expectedEnd ||
        first.label != request.expectedLabel ||
        first.categoryId != request.expectedCategoryId ||
        first.color != request.expectedColor) {
      return null;
    }

    final target = clampTimeBlockResizeTarget(
      edge: request.edge,
      originalStart: range.start,
      originalEnd: range.end,
      targetIndex: request.targetIndex,
      slotCount: daySlots.length,
    );
    final newStart =
        request.edge == TimeSlotResizeEdge.start ? target : range.start;
    final newEnd = request.edge == TimeSlotResizeEdge.end ? target : range.end;
    if (newStart == range.start && newEnd == range.end) return null;

    return TimeBlockResizePlan(
      oldStart: range.start,
      oldEnd: range.end,
      newStart: newStart,
      newEnd: newEnd,
    );
  }

  /// 应用 [planResize] 的结果。
  ///
  /// 目标范围内已有的相邻记录会被直接覆盖；被裁掉的一端写删除墓碑，避免远端
  /// 旧条目按 ts 合并复活。
  void applyResize(
    List<TimeSlot> daySlots,
    TimeSlotResizeRequest request,
    TimeBlockResizePlan plan, {
    required DateTime now,
  }) {
    // 先给被裁掉的那一端写墓碑
    for (var index = plan.oldStart; index <= plan.oldEnd; index++) {
      if (index < plan.newStart || index > plan.newEnd) {
        clearSlotAt(daySlots, index, markDeleted: true, now: now);
      }
    }
    // 再按新范围写入（含被覆盖的相邻记录）
    for (var index = plan.newStart; index <= plan.newEnd; index++) {
      final slot = daySlots[index];
      slot.recorded = true;
      slot.label = request.expectedLabel;
      slot.categoryId = request.expectedCategoryId;
      slot.color = request.expectedColor;
      slot.isFromCalendar = false;
      slot.calendarEventId = null;
      slot.modifiedAt = now;
      slot.deletedAt = null;
    }
  }

  /// 清空单个槽位。[markDeleted] 为 true 时写墓碑，跨设备可传播。
  ///
  /// Google 导入的墓碑保留来源，合并时只能清理 Google 副本。
  void clearSlotAt(
    List<TimeSlot> daySlots,
    int index, {
    required bool markDeleted,
    DateTime? now,
  }) {
    final slot = daySlots[index];
    final wasFromCalendar = slot.isFromCalendar;
    slot.recorded = false;
    slot.label = null;
    slot.categoryId = null;
    slot.color = null;
    slot.isFromCalendar = markDeleted && wasFromCalendar;
    slot.calendarEventId = null;
    slot.deletedAt = markDeleted ? (now ?? DateTime.now()) : null;
  }

  /// 把模板（或昨天）的条目写进当天槽位。
  ///
  /// 只负责填充；[ApplyTemplateMode.replaceAll] 需要的「先换一张空表」由调用方
  /// 完成，因为槽位表的容器归属调用方。
  void applyEntries(
    List<TimeSlot> daySlots,
    List<TemplateSlot> entries,
    ApplyTemplateMode mode, {
    required String? Function(String label) resolveCategoryId,
  }) {
    for (final entry in entries) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      final slot = daySlots[entry.index];
      if (mode == ApplyTemplateMode.fillEmptyOnly && slot.recorded) continue;
      slot.recorded = true;
      slot.label = entry.label;
      slot.categoryId = entry.categoryId ?? resolveCategoryId(entry.label);
      slot.isFromCalendar = false;
      slot.calendarEventId = null;
      if (entry.colorArgb != null) {
        slot.color = AppSemanticColors.opaque(Color(entry.colorArgb!));
      }
    }
  }

  /// 分类改名后同步改写历史快照，避免撤销旧编辑时把旧名称带回来。
  void rewriteSnapshots(void Function(TimeSlot slot) rewrite) {
    for (final stacks in [_undoStacks, _redoStacks]) {
      for (final snapshots in stacks.values) {
        for (final snapshot in snapshots) {
          for (final slot in snapshot) {
            rewrite(slot);
          }
        }
      }
    }
  }
}
