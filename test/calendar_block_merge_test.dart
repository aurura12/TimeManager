import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/calendar_block.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/calendar_block_merge.dart';

TimeSlot _slot(int hour, int minute10, {bool recorded = false}) => TimeSlot(
      hour: hour,
      minute10: minute10,
      recorded: recorded,
    );

void main() {
  final day = DateTime(2026, 12, 7);

  test('把日历块写进空槽位，标记来源与事件 id', () {
    final slots = List.generate(144, (i) => _slot(i ~/ 6, i % 6));
    mergeCalendarBlocksIntoDay(
      slots: slots,
      blocks: [
        CalendarBlock(
          title: '周会',
          start: DateTime(2026, 12, 7, 9),
          end: DateTime(2026, 12, 7, 10),
          eventId: 'evt-1',
        ),
      ],
      day: day,
      isIgnored: (_) => false,
    );

    final merged = slots.where((s) => s.recorded).toList();
    expect(merged, hasLength(6)); // 9:00-10:00 共 6 个 10 分钟槽
    expect(merged.every((s) => s.label == '周会'), isTrue);
    expect(merged.every((s) => s.isFromCalendar), isTrue);
    expect(merged.every((s) => s.calendarEventId == 'evt-1'), isTrue);
    expect(merged.every((s) => s.color == calendarImportColor), isTrue);
  });

  test('上一轮的日历副本被清掉，用户自己记的时间保留', () {
    final slots = List.generate(144, (i) => _slot(i ~/ 6, i % 6));
    slots[10]
      ..recorded = true
      ..label = '旧会议'
      ..isFromCalendar = true;
    slots[11]
      ..recorded = true
      ..label = '写代码';

    mergeCalendarBlocksIntoDay(
      slots: slots,
      blocks: const [],
      day: day,
      isIgnored: (_) => false,
    );

    expect(slots[10].recorded, isFalse);
    expect(slots[10].label, isNull);
    expect(slots[10].isFromCalendar, isFalse);
    expect(slots[11].recorded, isTrue);
    expect(slots[11].label, '写代码');
  });

  test('被忽略的块不会写入', () {
    final slots = List.generate(144, (i) => _slot(i ~/ 6, i % 6));
    mergeCalendarBlocksIntoDay(
      slots: slots,
      blocks: [
        CalendarBlock(
          title: '已忽略',
          start: DateTime(2026, 12, 7, 9),
          end: DateTime(2026, 12, 7, 10),
          eventId: 'evt-ignored',
        ),
      ],
      day: day,
      isIgnored: (block) => block.eventId == 'evt-ignored',
    );

    expect(slots.any((s) => s.recorded), isFalse);
  });

  test('已经记录过的槽位不被日历块覆盖', () {
    final slots = List.generate(144, (i) => _slot(i ~/ 6, i % 6));
    slots[54]
      ..recorded = true
      ..label = '我自己的安排';

    mergeCalendarBlocksIntoDay(
      slots: slots,
      blocks: [
        CalendarBlock(
          title: '会议',
          start: DateTime(2026, 12, 7, 9),
          end: DateTime(2026, 12, 7, 10),
        ),
      ],
      day: day,
      isIgnored: (_) => false,
    );

    // 9:00 对应 index 54，已被占用，标签保持不变
    expect(slots[54].label, '我自己的安排');
    // 同段其余槽位正常写入
    expect(slots[55].label, '会议');
  });
}
