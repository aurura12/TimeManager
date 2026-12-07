import 'package:material_ui/material_ui.dart';

import '../models/calendar_block.dart';
import '../models/time_slot.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/calendar_time_range.dart';
import 'calendar_slot_refresh.dart';

/// 日历导入块的统一着色。
const Color calendarImportColor = AppSemanticColors.calendarImport;

/// 把远端日历块合并进当天的槽位（就地修改 [slots]）。
///
/// 只做纯合并：清掉上一轮的日历副本、跳过被忽略的事件、按时间范围写入标签。
/// 是否该拉取、拉完是否落盘、要不要通知界面，都由 TimeProvider 决定。
///
/// [isIgnored] 用来判断某个块是否被用户忽略过；忽略记录按日期存在 Provider 里，
/// 所以这里收一个判定函数，而不是自己去读状态。
void mergeCalendarBlocksIntoDay({
  required List<TimeSlot> slots,
  required List<CalendarBlock> blocks,
  required DateTime day,
  required bool Function(CalendarBlock block) isIgnored,
}) {
  for (var i = 0; i < slots.length; i++) {
    if (shouldClearCalendarSlotForRefresh(slots[i])) {
      _clearCalendarSlot(slots[i]);
    }
  }

  for (final block in blocks) {
    if (isIgnored(block)) continue;

    final indices = calendarTimeRangeToSlotIndices(block.start, block.end, day);
    for (final index in indices) {
      if (index < 0 || index >= slots.length) continue;
      final slot = slots[index];
      if (slot.recorded) continue;
      slot.recorded = true;
      slot.label = block.title;
      slot.color = calendarImportColor;
      slot.isFromCalendar = true;
      slot.calendarEventId = block.eventId;
      slot.deletedAt = null; // 日历块重新拉入，清除可能残留的墓碑
    }
  }
}

/// 清理单个槽位上的日历副本（等价于 Provider 里 `_clearSlotAt` 的非墓碑分支）。
void _clearCalendarSlot(TimeSlot slot) {
  slot.recorded = false;
  slot.label = null;
  slot.categoryId = null;
  slot.color = null;
  slot.isFromCalendar = false;
  slot.calendarEventId = null;
  slot.deletedAt = null;
}
