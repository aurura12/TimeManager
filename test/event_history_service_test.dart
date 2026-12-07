import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_labels.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/event_history_service.dart';

const _color = Color(0xFF2196F3);

Category _study() => Category(
      id: 'study',
      name: '学习',
      color: _color,
      subCategories: const [],
      updatedAt: 1,
    );

TimeSlot _slot(int index, String label, {String categoryId = 'study'}) =>
    TimeSlot(
      hour: index ~/ 6,
      minute10: index % 6,
      recorded: true,
      label: label,
      categoryId: categoryId,
      color: _color,
    );

List<TimeSlot> _day(Map<int, TimeSlot> recorded) => List.generate(
      144,
      (index) =>
          recorded[index] ?? TimeSlot(hour: index ~/ 6, minute10: index % 6),
    );

void main() {
  final days = <String, List<TimeSlot>>{
    '2026-11-01': _day({42: _slot(42, '学习')}),
    '2026-12-06': _day({
      42: _slot(42, '学习'),
      43: _slot(43, '学习'),
    }),
    '2026-12-08': _day({
      42: _slot(42, '临时事项', categoryId: ''),
    }),
  };

  EventHistoryService service() => EventHistoryService(
        slotsOnDate: (key) => days[key] ?? const <TimeSlot>[],
        dateKeys: () => days.keys,
        categories: () => [_study()],
        deletedRelations: () => const [],
        isDeletedEventName: (name) => name == deletedCategoryName,
      );

  test('按事件名收集连续块，区间端点用格子边界表示', () {
    final history = service().build('学习', 3, now: DateTime(2026, 12, 8, 12));

    expect(history.keys.toList(), ['12月6日', '11月1日']);
    expect(history['12月6日']!.single.range, '07:00 - 07:20');
    expect(history['12月6日']!.single.label, '学习');
  });

  test('近 7 天窗口不会包含更早的记录', () {
    final history = service().build('学习', 1, now: DateTime(2026, 12, 8, 12));

    expect(history.keys, ['12月6日']);
  });

  test('临时聚合项包含无归属的历史标签', () {
    final history = service()
        .build(temporaryCategoryName, 0, now: DateTime(2026, 12, 8, 12));

    expect(history.keys, ['12月8日']);
    expect(history['12月8日']!.single.label, '临时事项');
  });
}
