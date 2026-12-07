import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/deleted_event_relation.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/category_id_remap.dart';

Category _category(String id, String name) => Category(
      id: id,
      name: name,
      color: const Color(0xFF2196F3),
      updatedAt: 1,
    );

Target _target(String categoryId) => Target(
      id: 't1',
      name: '目标',
      categoryId: categoryId,
      type: TargetType.duration,
      color: const Color(0xFF2196F3),
      period: '每天',
      durationHours: 1,
    );

void main() {
  test('同名分类建立旧 ID → 规范化 ID 映射', () {
    final remap = buildCategoryIdRemap(
      [_category('old', '学习')],
      [_category('new', '学习')],
    );

    expect(remap, {'old': 'new'});
  });

  test('ID 链式解析且遇到环不会死循环', () {
    expect(resolveCategoryId('a', {'a': 'b', 'b': 'c'}), 'c');
    expect(resolveCategoryId('a', {'a': 'b', 'b': 'a'}), 'a');
  });

  test('空 ID 保持空，未知 ID 保持原值', () {
    expect(remappedCategoryId('', {'a': 'b'}), '');
    expect(remappedCategoryId(null, {'a': 'b'}), isNull);
    expect(remappedCategoryId('unknown', {'a': 'b'}), 'unknown');
  });

  test('时间块原地改写分类 ID', () {
    final slots = {
      '2026-12-08': [
        TimeSlot(hour: 7, minute10: 0, categoryId: 'old'),
        TimeSlot(hour: 8, minute10: 0, categoryId: 'keep'),
      ],
    };

    final changed = remapCategoryIdsInSlots(slots, {'old': 'new'});

    expect(changed, isTrue);
    expect(slots['2026-12-08']![0].categoryId, 'new');
    expect(slots['2026-12-08']![1].categoryId, 'keep');
  });

  test('目标与删除墓碑替换为副本，不修改原对象', () {
    final target = _target('old');
    final targets = [target];
    expect(remapCategoryIdsInTargets(targets, {'old': 'new'}), isTrue);
    expect(targets.single.categoryId, 'new');
    expect(target.categoryId, 'old');

    final relation = DeletedEventRelation(
      categoryId: 'old',
      parentName: '学习',
      eventName: '阅读',
      isParentEvent: false,
      deletedAt: 1,
    );
    final relations = [relation];
    expect(
      remapCategoryIdsInDeletedRelations(relations, {'old': 'new'}),
      isTrue,
    );
    expect(relations.single.categoryId, 'new');
    expect(relation.categoryId, 'old');
  });

  test('模板只在命中时替换槽位并保留其他字段', () {
    final template = ScheduleTemplate(
      id: 'tpl',
      name: '工作日',
      createdAt: 1,
      slots: [
        TemplateSlot(index: 42, label: '学习', categoryId: 'old', colorArgb: 1),
        TemplateSlot(index: 43, label: '休息', categoryId: 'keep'),
      ],
    );
    final templates = [template];

    expect(remapCategoryIdsInTemplates(templates, {'old': 'new'}), isTrue);
    expect(templates.single.slots[0].categoryId, 'new');
    expect(templates.single.slots[0].colorArgb, 1);
    expect(templates.single.slots[1].categoryId, 'keep');
    expect(templates.single.name, '工作日');
  });

  test('没有命中时不改动数据', () {
    final slots = {
      '2026-12-08': [TimeSlot(hour: 7, minute10: 0, categoryId: 'keep')],
    };
    expect(remapCategoryIdsInSlots(slots, {'old': 'new'}), isFalse);
    expect(
        remapCategoryIdsInTargets([_target('keep')], {'old': 'new'}), isFalse);
  });
}
