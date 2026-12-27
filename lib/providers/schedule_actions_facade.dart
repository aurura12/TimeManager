import '../contracts/schedule_actions.dart';
import '../models/category.dart';
import '../models/time_slot_resize.dart';
import '../models/voice_schedule_draft.dart';
import 'controllers/schedule_edit_controller.dart';

/// 日程写入面：编辑动作全部落到 [ScheduleEditController]。
///
/// 日期切换不是编辑，改的是门面当前视图并牵动日历拉取、小组件刷新与
/// 自动刷新定时器，所以由门面提供；这里只按契约把它们组合起来，让
/// TimeProvider 不必再自己 implements 这个接口。
class ScheduleActionsFacade implements ScheduleActions {
  ScheduleActionsFacade({
    required this.edit,
    required void Function() previousDay,
    required void Function() nextDay,
    required void Function(DateTime date) goToDate,
    required bool Function({DateTime? now}) advanceToTodayIfNeeded,
  })  : _previousDay = previousDay,
        _nextDay = nextDay,
        _goToDate = goToDate,
        _advanceToToday = advanceToTodayIfNeeded;

  final ScheduleEditController edit;
  final void Function() _previousDay;
  final void Function() _nextDay;
  final void Function(DateTime date) _goToDate;
  final bool Function({DateTime? now}) _advanceToToday;

  @override
  void previousDay() => _previousDay();

  @override
  void nextDay() => _nextDay();

  @override
  void goToDate(DateTime date) => _goToDate(date);

  @override
  bool advanceToTodayIfNeeded({DateTime? now}) => _advanceToToday(now: now);

  @override
  void undo() => edit.undo();

  @override
  void redo() => edit.redo();

  @override
  void toggleSlot(int index) => edit.toggleSlot(index);

  @override
  bool removeEventFromSlot(int index, {DateTime? date, int? end}) =>
      edit.removeEventFromSlot(index, date: date, end: end);

  @override
  void assignCategoryToSlots(Set<int> indices, Category category,
          {String? subLabel, DateTime? date}) =>
      edit.assignCategoryToSlots(indices, category,
          subLabel: subLabel, date: date);

  @override
  bool resizeTimeBlock(TimeSlotResizeRequest request) =>
      edit.resizeTimeBlock(request);

  @override
  VoiceScheduleApplyResult applyVoiceSchedule(
    VoiceScheduleDraft draft, {
    VoiceScheduleConflictMode mode = VoiceScheduleConflictMode.fillEmptyOnly,
  }) =>
      edit.applyVoiceSchedule(draft, mode: mode);

  @override
  String dateKeyFor(DateTime date) => edit.dateKeyFor(date);

  @override
  int editVersionOn(String dateKey) => edit.editVersionOn(dateKey);

  @override
  bool undoLastChangeOnDate(String dateKey, {int? expectedVersion}) =>
      edit.undoLastChangeOnDate(dateKey, expectedVersion: expectedVersion);
}
