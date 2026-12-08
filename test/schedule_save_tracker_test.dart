import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/category_state.dart';
import 'package:time_manager/models/schedule_template_state.dart';
import 'package:time_manager/models/target_state.dart';
import 'package:time_manager/services/schedule_save_tracker.dart';
import 'package:time_manager/services/schedule_save_writer.dart';

ScheduleSaveTracker _tracker() => ScheduleSaveTracker(
      categories: CategoryState(),
      targets: TargetState(),
      templates: ScheduleTemplateState(),
    );

ScheduleSaveReport _report(Set<ScheduleSaveSection> completed) =>
    ScheduleSaveReport(completed: completed, aborted: false);

void main() {
  test('拍快照时复制脏日期，写入期间新增的日期不算已写', () {
    final tracker = _tracker()..slotDates.addAll({'a', 'b'});
    final snapshot = tracker.capture();
    tracker.slotDates.add('c');

    expect(snapshot.slotDates, {'a', 'b'});
    expect(tracker.slotDates, {'a', 'b', 'c'});
  });

  test('只清报告里完整落盘的域', () {
    final tracker = _tracker()
      ..categoriesDirty = true
      ..targetsDirty = true
      ..templatesDirty = true
      ..calendarDirty = true
      ..syncDirty = true
      ..expandDirty = true;
    final snapshot = tracker.capture();

    tracker.applyReport(
      _report({ScheduleSaveSection.categories, ScheduleSaveSection.sync}),
      snapshot,
      requestStillCurrent: true,
    );

    expect(tracker.categoriesDirty, isFalse);
    expect(tracker.syncDirty, isFalse);
    expect(tracker.targetsDirty, isTrue);
    expect(tracker.templatesDirty, isTrue);
    expect(tracker.calendarDirty, isTrue);
    expect(tracker.expandDirty, isTrue);
  });

  test('请求已被更新的保存取代时一个标记都不清', () {
    final tracker = _tracker()
      ..categoriesDirty = true
      ..calendarDirty = true;
    final snapshot = tracker.capture();

    tracker.applyReport(
      _report({
        ScheduleSaveSection.categories,
        ScheduleSaveSection.calendar,
      }),
      snapshot,
      requestStillCurrent: false,
    );

    expect(tracker.categoriesDirty, isTrue);
    expect(tracker.calendarDirty, isTrue);
  });

  test('全量脏写完后清空日期集合与全量标记', () {
    final tracker = _tracker()
      ..allSlotsDirty = true
      ..slotDates.addAll({'a', 'b'});
    final snapshot = tracker.capture();
    tracker.slotDates.add('c');

    tracker.applyReport(
      _report({ScheduleSaveSection.slots}),
      snapshot,
      requestStillCurrent: true,
    );

    expect(tracker.allSlotsDirty, isFalse);
    expect(tracker.slotDates, isEmpty);
  });

  test('增量写入只移除本次写过的日期，期间新增的日期保留', () {
    final tracker = _tracker()..slotDates.addAll({'a', 'b'});
    final snapshot = tracker.capture();
    tracker.slotDates.add('c');

    tracker.applyReport(
      _report({ScheduleSaveSection.slots}),
      snapshot,
      requestStillCurrent: true,
    );

    expect(tracker.slotDates, {'c'});
  });

  test('写入期间版本号变了就不清时间块标记', () {
    final tracker = _tracker()
      ..allSlotsDirty = true
      ..slotsRevision = 3;
    final snapshot = tracker.capture();
    tracker.slotsRevision = 4;

    tracker.applyReport(
      _report({ScheduleSaveSection.slots}),
      snapshot,
      requestStillCurrent: true,
    );

    expect(tracker.allSlotsDirty, isTrue);
  });
}
