import '../models/time_slot.dart';
import 'schedule_day_store.dart';

/// 日程数据的只读视图：只暴露查询，不暴露任何写入口。
///
/// 统计、搜索这类跨域投影拿它取数，就不会因为共享同一个 [ScheduleDayStore]
/// 而顺手改到别人的数据。
abstract interface class ScheduleReadView {
  List<TimeSlot>? slotsForDateKey(String dateKey);

  Iterable<String> get recordedDateKeys;

  Iterable<List<TimeSlot>> get dayLists;

  DateTime? earliestRecordedDay();
}

/// 把 [ScheduleDayStore] 适配成只读视图；宿主持有可变实例，读者只看到查询。
class ScheduleDayStoreReadView implements ScheduleReadView {
  ScheduleDayStoreReadView(this._days);

  final ScheduleDayStore _days;

  @override
  List<TimeSlot>? slotsForDateKey(String dateKey) => _days[dateKey];

  @override
  Iterable<String> get recordedDateKeys => _days.dateKeys;

  @override
  Iterable<List<TimeSlot>> get dayLists => _days.days;

  @override
  DateTime? earliestRecordedDay() => _days.earliestRecordedDay();
}
