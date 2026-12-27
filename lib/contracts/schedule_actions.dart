import '../models/category.dart';
import '../models/time_slot_resize.dart';
import '../models/voice_schedule_draft.dart';

/// 时间块编辑的写入面。
///
/// 不继承 `Listenable`：写操作不该参与重建，否则一次拖拽会把所有订阅页刷一遍。
/// 由 TimeProvider 实现，main.dart 以 `Provider<ScheduleActions>` 注册。
abstract interface class ScheduleActions {
  void undo();

  void redo();

  void goToDate(DateTime date);

  void toggleSlot(int index);

  /// 清除从 index 到 end（含）的记录，默认只清除一个槽位。
  bool removeEventFromSlot(int index, {DateTime? date, int? end});

  void assignCategoryToSlots(
    Set<int> indices,
    Category category, {
    String? subLabel,
    DateTime? date,
  });

  bool resizeTimeBlock(TimeSlotResizeRequest request);

  VoiceScheduleApplyResult applyVoiceSchedule(
    VoiceScheduleDraft draft, {
    VoiceScheduleConflictMode mode = VoiceScheduleConflictMode.fillEmptyOnly,
  });

  String dateKeyFor(DateTime date);

  int editVersionOn(String dateKey);

  bool undoLastChangeOnDate(String dateKey, {int? expectedVersion});

  bool advanceToTodayIfNeeded({DateTime? now});

  void previousDay();

  void nextDay();
}
