import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/providers/controllers/schedule_edit_controller.dart';
import 'package:time_manager/providers/controllers/schedule_edit_effects.dart';

ScheduleEditController _controller(
  ScheduleDomainState state, {
  bool loaded = true,
  bool ready = true,
  DateTime? now,
}) =>
    ScheduleEditController(
      state: state,
      effects: ScheduleEditEffects(
        isInitialLoadFinished: () => loaded,
        isScheduleReady: () => ready,
        currentDate: () => now ?? DateTime(2026, 1, 2),
      ),
    );

void main() {
  test('未加载结束时返回 144 个空槽，且不写存储', () {
    final state = ScheduleDomainState();
    final controller = _controller(state, loaded: false);

    final slots = controller.slots;

    expect(slots, hasLength(144));
    expect(slots.every((slot) => !slot.recorded), isTrue);
    expect(state.days.dateKeys, isEmpty);
  });

  test('未加载结束时每次返回新列表，避免多处共享同一份空槽', () {
    final state = ScheduleDomainState();
    final controller = _controller(state, loaded: false);

    expect(identical(controller.slots, controller.slots), isFalse);
    expect(
      identical(controller.slotsForDate(DateTime(2026, 1, 1)),
          controller.slots),
      isFalse,
    );
  });

  test('已加载但未就绪时返回空表，不生成日期', () {
    final state = ScheduleDomainState();
    final controller = _controller(state, ready: false);

    expect(controller.slots, isEmpty);
    expect(controller.slotsForDate(DateTime(2026, 1, 2)), isEmpty);
    expect(controller.getSlotsForDate('2026-01-02'), isNull);
    expect(state.days.dateKeys, isEmpty);
  });

  test('就绪后返回存储里的活列表，可原地修改', () {
    final state = ScheduleDomainState();
    final controller = _controller(state);

    final slots = controller.slots;
    slots[3]
      ..recorded = true
      ..label = '阅读';

    expect(identical(controller.slots, slots), isTrue);
    expect(state.days['2026-01-02'], same(slots));
    expect(state.days['2026-01-02']![3].label, '阅读');
  });

  test('getSlotsForDate 只读已有日期，不会顺手生成空日', () {
    final state = ScheduleDomainState();
    final controller = _controller(state);
    controller.slotsForDate(DateTime(2026, 1, 5));

    expect(controller.getSlotsForDate('2026-01-05'), isNotNull);
    expect(controller.getSlotsForDate('2026-01-06'), isNull);
    expect(state.days.containsKey('2026-01-06'), isFalse);
  });

  test('slotsForDate 按时区本地日期生成槽位', () {
    final state = ScheduleDomainState();
    final controller = _controller(state, now: DateTime(2026, 1, 2, 23, 30));

    final slots = controller.slotsForDate(DateTime(2025, 12, 31, 8));

    expect(state.days['2025-12-31'], same(slots));
    expect(controller.dateKeyFor(DateTime(2025, 12, 31, 8)), '2025-12-31');
  });
}
