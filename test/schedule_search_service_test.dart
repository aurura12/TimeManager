import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/schedule_search_service.dart';

const _color = Color(0xFF2196F3);

Category _category(String id, String name) => Category(
      id: id,
      name: name,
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

/// 一天固定 144 个格子；只覆盖需要记录的槽位，其余保持空白。
List<TimeSlot> _day(Map<int, TimeSlot> recorded) => List.generate(
      144,
      (index) =>
          recorded[index] ?? TimeSlot(hour: index ~/ 6, minute10: index % 6),
    );

void main() {
  final days = <String, List<TimeSlot>>{
    '2026-12-06': _day({
      42: _slot(42, '学习'),
      43: _slot(43, '学习'),
      44: _slot(44, '休息', categoryId: 'rest'),
      45: _slot(45, '学习'),
    }),
    '2026-12-07': _day({
      42: _slot(42, '阅读'),
    }),
    '2026-12-08': _day({
      42: _slot(42, '学习'),
    }),
  };

  ScheduleSearchService service() => ScheduleSearchService(
        slotsOnDate: (key) => days[key] ?? const <TimeSlot>[],
        recordedDateKeys: () => days.keys,
        findCategoryById: (id) =>
            id == 'study' ? _category('study', '学习') : null,
      );

  test('事件名命中时合并连续块，按日期倒序', () {
    final groups = service().searchRecords(
      '学习',
      now: DateTime(2026, 12, 8, 12),
    );

    // 12-07 的「阅读」也属于「学习」分类，同样命中
    expect(groups.map((g) => g.date.day).toList(), [8, 7, 6]);
    expect(
      groups.last.entries.map((e) => e.timeRange).toList(),
      ['07:00~07:20', '07:30~07:40'],
    );
    expect(groups.last.entries.first.durationMinutes, 20);
  });

  test('分类名命中时也能搜到该分类下的记录', () {
    final groups = service().searchRecords(
      '学习',
      startDate: DateTime(2026, 12, 7),
      endDate: DateTime(2026, 12, 7),
      now: DateTime(2026, 12, 8, 12),
    );

    // 12-07 只有「阅读」，但它属于「学习」分类
    expect(groups, hasLength(1));
    expect(groups.single.entries.single.label, '阅读');
  });

  test('空关键词返回空结果，范围外日期被排除', () {
    expect(service().searchRecords('   '), isEmpty);
    expect(
      service().searchRecords(
        '学习',
        startDate: DateTime(2026, 12, 8),
        endDate: DateTime(2026, 12, 8),
        now: DateTime(2026, 12, 8, 12),
      ),
      hasLength(1),
    );
  });
}
