import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/schedule_template_state.dart';
import 'package:time_manager/models/time_slot.dart';

TimeSlot _slot(
  int index, {
  String? label,
  String? categoryId,
  Color? color,
}) {
  return TimeSlot(
    hour: index ~/ 6,
    minute10: (index % 6) * 10,
    recorded: label != null,
    label: label,
    categoryId: categoryId,
    color: color,
  );
}

ScheduleTemplate _template({
  String id = 't1',
  String name = '工作日',
  List<TemplateSlot> slots = const [],
}) {
  return ScheduleTemplate(id: id, name: name, slots: slots, createdAt: 1);
}

void main() {
  group('ScheduleTemplateState 增删改', () {
    test('addFromEntries 拒绝空名与空槽位', () {
      final state = ScheduleTemplateState();
      expect(
        state.addFromEntries(name: '  ', entries: [
          TemplateSlot(index: 0, label: '写代码'),
        ]),
        isNull,
      );
      expect(state.addFromEntries(name: '工作日', entries: const []), isNull);
      expect(state.templates, isEmpty);
      expect(state.dirty, isFalse);
    });

    test('addFromEntries 用注入时间生成 id 与 createdAt', () {
      final state = ScheduleTemplateState();
      final template = state.addFromEntries(
        name: ' 工作日 ',
        entries: [TemplateSlot(index: 3, label: '写代码')],
        now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      expect(template, isNotNull);
      expect(template!.id, '1700000000000');
      expect(template.createdAt, 1700000000000);
      expect(template.name, '工作日');
      expect(state.templates.single.id, '1700000000000');
    });

    test('rename 去空格，空名与不存在的 id 返回 false', () {
      final state = ScheduleTemplateState();
      state.templates.add(_template());
      expect(state.rename('t1', '  休息  '), isTrue);
      expect(state.templates.single.name, '休息');
      expect(state.rename('t1', '   '), isFalse);
      expect(state.rename('nope', '休息'), isFalse);
    });

    test('remove 返回是否真的删掉，restore 拒绝同 id 重建后撤销', () {
      final state = ScheduleTemplateState();
      final template = _template();
      state.templates.add(template);
      expect(state.remove('nope'), isFalse);
      expect(state.remove('t1'), isTrue);
      expect(state.templates, isEmpty);
      expect(state.restore(template), isTrue);
      expect(state.templates.single.id, 't1');
      expect(state.restore(template), isFalse);
    });

    test('markChanged 同时置脏与递增版本号', () {
      final state = ScheduleTemplateState();
      state.markChanged();
      state.markChanged();
      expect(state.dirty, isTrue);
      expect(state.revision, 2);
    });
  });

  group('模板与当天槽位的冲突判定', () {
    test('同索引标签不同视为冲突', () {
      final state = ScheduleTemplateState();
      final template = _template(slots: [
        TemplateSlot(index: 0, label: '写代码'),
      ]);
      final day = [_slot(0, label: '开会')];
      expect(state.conflictsWithDay(template, day), isTrue);
    });

    test('标签相同且模板未限定分类/颜色时不算冲突', () {
      final state = ScheduleTemplateState();
      final template = _template(slots: [
        TemplateSlot(index: 0, label: '写代码'),
      ]);
      final day = [_slot(0, label: '写代码', categoryId: 'c9')];
      expect(state.conflictsWithDay(template, day), isFalse);
    });

    test('模板指定了分类或颜色，槽位对不上算冲突', () {
      final state = ScheduleTemplateState();
      final byCategory = _template(slots: [
        TemplateSlot(index: 0, label: '写代码', categoryId: 'c1'),
      ]);
      expect(
        state.conflictsWithDay(
          byCategory,
          [_slot(0, label: '写代码', categoryId: 'c2')],
        ),
        isTrue,
      );

      final byColor = _template(slots: [
        TemplateSlot(index: 0, label: '写代码', colorArgb: 0xFFFF0000),
      ]);
      expect(
        state.conflictsWithDay(
          byColor,
          [_slot(0, label: '写代码', color: const Color(0xFF00FF00))],
        ),
        isTrue,
      );
      expect(
        state.conflictsWithDay(
          byColor,
          [_slot(0, label: '写代码', color: const Color(0xFFFF0000))],
        ),
        isFalse,
      );
    });

    test('没记录的槽位与越界索引都跳过', () {
      final state = ScheduleTemplateState();
      final template = _template(slots: [
        TemplateSlot(index: 0, label: '写代码'),
        TemplateSlot(index: 99, label: '写代码'),
      ]);
      final day = [_slot(0)];
      expect(state.conflictsWithDay(template, day), isFalse);
    });
  });
}
