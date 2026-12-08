import '../../models/time_slot.dart';
import '../../services/schedule_day_store.dart';
import '../../utils/schedule_date_key.dart';
import 'domain_state.dart';
import 'schedule_edit_effects.dart';

/// 日程编辑域：槽位三态查询、编辑写入、撤销重做。
///
/// 不继承 ChangeNotifier：通知由 [ScheduleEditEffects.notify] 走门面原有的
/// 闸门，避免「controller 自通知 + 门面转发」造成双发。
class ScheduleEditController {
  ScheduleEditController({required this.state, required this.effects});

  final ScheduleDomainState state;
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

  List<TimeSlot> _generateInitialSlots() => ScheduleDayStore.emptyDay();
}
