import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/models/time_slot_resize.dart';
import 'package:time_manager/services/schedule_editor.dart';

const _blue = Color(0xFF1565C0);

List<TimeSlot> _day() => ScheduleEditor.emptyDaySlots();

void _fill(
  List<TimeSlot> day,
  int start,
  int end, {
  String label = '工作',
  String categoryId = 'cat-work',
  Color color = _blue,
}) {
  for (var i = start; i <= end; i++) {
    day[i]
      ..recorded = true
      ..label = label
      ..categoryId = categoryId
      ..color = color
      ..modifiedAt = DateTime(2026, 1, 1, 9);
  }
}

void main() {
  group('toggle', () {
    test('空槽不可开关，不改状态', () {
      final editor = ScheduleEditor();
      final day = _day();

      expect(editor.isToggleable(day, 0), isFalse);
      expect(
        editor.toggle(day, 0, now: DateTime(2026, 1, 1)),
        ScheduleToggleOutcome.emptySlot,
      );
      expect(day[0].recorded, isFalse);
      expect(
        editor.toggle(day, 999, now: DateTime(2026, 1, 1)),
        ScheduleToggleOutcome.rejected,
      );
    });

    test('已记录槽关掉后写删除时间，撤销恢复原样', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 10, 11);
      final now = DateTime(2026, 2, 2, 10);

      editor.pushSnapshot('2026-02-02', day);
      expect(editor.toggle(day, 10, now: now), ScheduleToggleOutcome.changed);
      expect(day[10].recorded, isFalse);
      expect(day[10].deletedAt, now);

      final restored = editor.undo('2026-02-02', day);
      expect(restored, isNotNull);
      expect(restored![10].recorded, isTrue);
      expect(restored[10].label, '工作');
      expect(restored[10].deletedAt, isNull);
      // 撤销本身算一次新编辑，不能把旧时间戳带回来。
      expect(restored[10].modifiedAt, isNot(DateTime(2026, 1, 1, 9)));
    });

    test('再开回来清空删除时间', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 3, 3);
      day[3].recorded = false;
      day[3].deletedAt = DateTime(2026, 1, 5);

      final now = DateTime(2026, 2, 2, 11);
      expect(editor.toggle(day, 3, now: now), ScheduleToggleOutcome.changed);
      expect(day[3].recorded, isTrue);
      expect(day[3].deletedAt, isNull);
      expect(day[3].modifiedAt, now);
    });
  });

  group('撤销栈', () {
    test('撤销后重做回到编辑后的状态', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 0, 0);
      editor.pushSnapshot('2026-03-03', day);
      editor.toggle(day, 0, now: DateTime(2026, 3, 3));

      // 快照存的是编辑前：撤销回到「已记录」，重做回到「已取消」。
      final afterUndo = editor.undo('2026-03-03', day)!;
      expect(afterUndo[0].recorded, isTrue);
      final afterRedo = editor.redo('2026-03-03', afterUndo)!;
      expect(afterRedo[0].recorded, isFalse);
    });

    test('新编辑清空重做栈', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 0, 0);
      editor.pushSnapshot('2026-03-04', day);
      editor.toggle(day, 0, now: DateTime(2026, 3, 4));
      editor.undo('2026-03-04', day);

      expect(editor.canRedoFor('2026-03-04'), isTrue);
      editor.pushSnapshot('2026-03-04', day);
      expect(editor.canRedoFor('2026-03-04'), isFalse);
    });

    test('历史按日期隔离', () {
      final editor = ScheduleEditor();
      final day = _day();
      editor.pushSnapshot('2026-03-05', day);

      expect(editor.canUndoFor('2026-03-05'), isTrue);
      expect(editor.canUndoFor('2026-03-06'), isFalse);
    });

    test('单日栈上限裁掉最旧的一次', () {
      final editor = ScheduleEditor(maxStackSize: 2);
      final day = _day();

      editor.pushSnapshot('2026-03-07', day);
      day[0].label = 'A';
      editor.pushSnapshot('2026-03-07', day);
      day[0].label = 'B';
      editor.pushSnapshot('2026-03-07', day);

      final once = editor.undo('2026-03-07', day)!;
      expect(once[0].label, 'B');
      final twice = editor.undo('2026-03-07', once)!;
      expect(twice[0].label, 'A');
      expect(editor.canUndoFor('2026-03-07'), isFalse);
    });

    test('编辑版本每次改动递增，清空历史后归零', () {
      final editor = ScheduleEditor();
      final day = _day();
      expect(editor.editVersionOn('2026-03-08'), 0);

      editor.pushSnapshot('2026-03-08', day);
      expect(editor.editVersionOn('2026-03-08'), 1);
      editor.bumpEditVersion('2026-03-08');
      expect(editor.editVersionOn('2026-03-08'), 2);

      editor.clearHistory();
      expect(editor.editVersionOn('2026-03-08'), 0);
      expect(editor.lastEditedDateKey, isNull);
    });

    test('改名重写历史快照', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 0, 1);
      editor.pushSnapshot('2026-03-09', day);
      _fill(day, 0, 1, label: '旧名');

      editor.rewriteSnapshots((slot) {
        if (slot.categoryId == 'cat-work') slot.label = '新名';
      });
      final restored = editor.undo('2026-03-09', day)!;
      expect(restored[0].label, '新名');
    });
  });

  group('整日编辑', () {
    test('清空：自记录写墓碑，日历块不写', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 5, 5);
      day[6]
        ..recorded = true
        ..label = '会议'
        ..isFromCalendar = true
        ..calendarEventId = 'evt';
      final now = DateTime(2026, 4, 1, 8);

      editor.clearRecorded(day, now: now);

      expect(day[5].recorded, isFalse);
      expect(day[5].deletedAt, now);
      expect(day[6].recorded, isFalse);
      // 日历块不写墓碑，其显示由 Google pull + 忽略列表管理。
      expect(day[6].deletedAt, isNull);
      expect(day[6].isFromCalendar, isFalse);
    });

    test('写入分类会清掉日历来源', () {
      final editor = ScheduleEditor();
      final day = _day();
      day[7]
        ..recorded = true
        ..label = '会议'
        ..isFromCalendar = true
        ..calendarEventId = 'evt';
      final now = DateTime(2026, 4, 2, 9);

      editor.assign(day, {7, 8},
          label: '工作', categoryId: 'cat-work', color: _blue, now: now);

      for (final index in [7, 8]) {
        expect(day[index].recorded, isTrue);
        expect(day[index].label, '工作');
        expect(day[index].categoryId, 'cat-work');
        expect(day[index].color, _blue);
        expect(day[index].isFromCalendar, isFalse);
        expect(day[index].calendarEventId, isNull);
        expect(day[index].modifiedAt, now);
        expect(day[index].deletedAt, isNull);
      }
    });
  });

  group('拖拽缩放', () {
    TimeSlotResizeRequest request({
      required int anchorIndex,
      required TimeSlotResizeEdge edge,
      required int targetIndex,
      required int expectedStart,
      required int expectedEnd,
      String label = '工作',
      String? categoryId = 'cat-work',
      Color color = _blue,
    }) =>
        TimeSlotResizeRequest(
          date: DateTime(2026, 5, 1),
          anchorIndex: anchorIndex,
          edge: edge,
          targetIndex: targetIndex,
          expectedStart: expectedStart,
          expectedEnd: expectedEnd,
          expectedLabel: label,
          expectedCategoryId: categoryId,
          expectedColor: color,
        );

    test('把终点往前收：尾部落墓碑', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 10, 15);
      final req = request(
        anchorIndex: 15,
        edge: TimeSlotResizeEdge.end,
        targetIndex: 12,
        expectedStart: 10,
        expectedEnd: 15,
      );

      final plan = editor.planResize(day, req);
      expect(plan, isNotNull);
      expect(plan!.newStart, 10);
      expect(plan.newEnd, 12);

      final now = DateTime(2026, 5, 1, 9);
      editor.applyResize(day, req, plan, now: now);

      expect(day[12].recorded, isTrue);
      expect(day[13].recorded, isFalse);
      expect(day[13].deletedAt, now);
      expect(day[15].recorded, isFalse);
    });

    test('身份或范围对不上就拒绝', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 10, 15);

      expect(
        editor.planResize(
          day,
          request(
            anchorIndex: 15,
            edge: TimeSlotResizeEdge.end,
            targetIndex: 12,
            expectedStart: 10,
            expectedEnd: 15,
            label: '旧名',
          ),
        ),
        isNull,
      );
      expect(
        editor.planResize(
          day,
          request(
            anchorIndex: 15,
            edge: TimeSlotResizeEdge.end,
            targetIndex: 12,
            expectedStart: 9,
            expectedEnd: 15,
          ),
        ),
        isNull,
      );
    });

    test('范围没变就不算一次编辑', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 10, 15);
      expect(
        editor.planResize(
          day,
          request(
            anchorIndex: 15,
            edge: TimeSlotResizeEdge.end,
            targetIndex: 15,
            expectedStart: 10,
            expectedEnd: 15,
          ),
        ),
        isNull,
      );
    });

    test('日历块不能拖', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 10, 12);
      day[10].isFromCalendar = true;

      expect(
        editor.planResize(
          day,
          request(
            anchorIndex: 12,
            edge: TimeSlotResizeEdge.end,
            targetIndex: 14,
            expectedStart: 10,
            expectedEnd: 12,
          ),
        ),
        isNull,
      );
    });
  });

  group('模板填充', () {
    test('fillEmptyOnly 不覆盖已有记录', () {
      final editor = ScheduleEditor();
      final day = _day();
      _fill(day, 0, 0, label: '已有', categoryId: 'cat-old');

      editor.applyEntries(
        day,
        [
          TemplateSlot(index: 0, label: '模板0', categoryId: 'cat-t'),
          TemplateSlot(index: 1, label: '模板1', categoryId: 'cat-t'),
        ],
        ApplyTemplateMode.fillEmptyOnly,
        resolveCategoryId: (_) => 'resolved',
      );

      expect(day[0].label, '已有');
      expect(day[1].label, '模板1');
      expect(day[1].categoryId, 'cat-t');
      expect(day[1].recorded, isTrue);
    });

    test('缺 categoryId 时按名称解析，颜色按 ARGB 还原', () {
      final editor = ScheduleEditor();
      final day = _day();

      editor.applyEntries(
        day,
        [
          TemplateSlot(
            index: 2,
            label: '运动',
            colorArgb: 0xFF2E7D32,
          ),
        ],
        ApplyTemplateMode.replaceAll,
        resolveCategoryId: (label) => 'cat-$label',
      );

      expect(day[2].categoryId, 'cat-运动');
      expect(day[2].color, const Color(0xFF2E7D32));
    });

    test('越界条目忽略', () {
      final editor = ScheduleEditor();
      final day = _day();
      editor.applyEntries(
        day,
        [TemplateSlot(index: 999, label: '越界')],
        ApplyTemplateMode.replaceAll,
        resolveCategoryId: (_) => null,
      );
      expect(day.every((slot) => !slot.recorded), isTrue);
    });
  });
}
