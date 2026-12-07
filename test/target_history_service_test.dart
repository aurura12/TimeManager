import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/target_history_service.dart';

Target _target() => Target(
      id: 'target-1',
      name: '学习',
      categoryId: 'study',
      type: TargetType.duration,
      color: const Color(0xFF2196F3),
      period: '每天',
      durationHours: 1,
    );

List<TimeSlot> _day(Set<int> matching, {int slots = 48}) => List.generate(
      slots,
      (index) => TimeSlot(
        hour: index ~/ 6,
        minute10: index % 6,
        recorded: matching.contains(index),
        label: matching.contains(index) ? '学习' : '其他',
        categoryId: 'study',
      ),
    );

void main() {
  final days = <String, List<TimeSlot>>{
    '2026-12-06': _day({42, 43, 45}),
    '2026-12-07': _day({}),
    '2026-12-08': _day({143}, slots: 144),
  };

  TargetHistoryService service() => TargetHistoryService(
        slotsOnDate: (key) => days[key] ?? const <TimeSlot>[],
        recordedDateKeys: () => days.keys,
        slotMatchesTarget: (slot, target) =>
            slot.recorded && slot.label == target.name,
      );

  test('连续命中块合并成时间段，按日期倒序返回', () {
    final history = service().build(_target());

    expect(history.keys.toList(), ['2026.12.08', '2026.12.06']);
    expect(history['2026.12.06'], ['07:00~07:20', '07:30~07:40']);
    // 23:50 的格子结束于次日 00:00，展示成 24:00
    expect(history['2026.12.08'], ['23:50~24:00']);
  });

  test('没有命中记录的日期不进入历史', () {
    final history = service().build(_target());
    expect(history.containsKey('2026.12.07'), isFalse);
  });

  test('目标不匹配任何槽位时返回空历史', () {
    final history = service().build(_target().copyWith(name: '运动'));
    expect(history, isEmpty);
  });
}
