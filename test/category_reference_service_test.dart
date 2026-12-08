import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_state.dart';
import 'package:time_manager/models/deleted_event_relation.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/schedule_template_state.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/target_state.dart';
import 'package:time_manager/services/category_reference_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_editor.dart';

const _color = Color(0xFF2196F3);

CategoryReferenceService _service({
  required ScheduleDayStore days,
  required CategoryState categories,
  required TargetState targets,
  required ScheduleTemplateState templates,
  required List<DeletedEventRelation> relations,
  required List<String> events,
  Map<String, String> Function()? labelMap,
}) =>
    CategoryReferenceService(
      days: days,
      editor: ScheduleEditor(),
      categories: categories,
      targets: targets,
      templates: templates,
      deletedRelations: relations,
      effects: CategoryReferenceEffects(
        markSlotsDirty: (key) => events.add('slotsDirty:$key'),
        markAllSlotsDirty: () => events.add('allSlotsDirty'),
        invalidateTargetDate: (key) => events.add('targetDate:$key'),
        invalidateTargetStats: () => events.add('targetStats'),
        markCategoriesChanged: () => events.add('categoriesChanged'),
        markTargetsPending: () => events.add('targetsPending'),
        markPendingSync: (key) => events.add('sync:$key'),
        invalidateCategoryCaches: () => events.add('caches'),
        labelToCategoryIdMap: labelMap ?? () => const <String, String>{},
        save: () => events.add('save'),
      ),
    );

Target _target(String id, String name, String categoryId) => Target(
      id: id,
      name: name,
      categoryId: categoryId,
      type: TargetType.duration,
      color: _color,
      period: '每天',
    );

void main() {
  test('改名传播：槽位、目标、模板同步改，并通知受影响的日期', () {
    final days = ScheduleDayStore();
    final slots = days.ensure('2026-01-01');
    slots[0]
      ..recorded = true
      ..label = '旧'
      ..categoryId = 'c1';
    final categories = CategoryState();
    final targets = TargetState();
    targets.targets.add(_target('t1', '旧', 'c1'));
    final templates = ScheduleTemplateState();
    templates.templates.add(ScheduleTemplate(
      id: 'p1',
      name: '模板',
      createdAt: 1,
      slots: [
        TemplateSlot(index: 0, label: '旧', categoryId: 'c1'),
      ],
    ));
    final events = <String>[];
    final service = _service(
      days: days,
      categories: categories,
      targets: targets,
      templates: templates,
      relations: <DeletedEventRelation>[],
      events: events,
    );

    service.propagateLabelRenames('c1', const {'旧': '新'});

    expect(slots[0].label, '新');
    expect(targets.targets.single.name, '新');
    expect(templates.templates.single.slots.single.label, '新');
    expect(events, contains('slotsDirty:2026-01-01'));
    expect(events, contains('targetDate:2026-01-01'));
    expect(events, contains('sync:2026-01-01'));
    expect(events, contains('targetsPending'));
    expect(events, contains('targetStats'));
  });

  test('删除分类：级联删目标写墓碑，撤销后原位恢复', () {
    final days = ScheduleDayStore();
    final targets = TargetState();
    targets.targets
      ..add(_target('t1', '阅读', 'c1'))
      ..add(_target('t2', '其他', 'c2'));
    final events = <String>[];
    final service = _service(
      days: days,
      categories: CategoryState(),
      targets: targets,
      templates: ScheduleTemplateState(),
      relations: <DeletedEventRelation>[],
      events: events,
    );

    final removed = service.removeTargetsForCategory('c1', 1000);

    expect(removed.single.previousIndex, 0);
    expect(targets.targets.map((t) => t.id), ['t2']);
    expect(targets.deletedTargets['t1'], 1000);
    expect(events, contains('targetsPending'));

    expect(service.restoreTargetsForCategory(removed, 2000), isTrue);
    expect(targets.targets.map((t) => t.id), ['t1', 't2']);
    expect(targets.targets.first.updatedAt, 2000);
    expect(targets.deletedTargets.containsKey('t1'), isFalse);
  });

  test('ID 重映射：槽位/目标/模板/删除关系/展开态一起改，可关闭远端标记', () {
    final days = ScheduleDayStore();
    final slot = days.ensure('2026-01-01')[0]
      ..recorded = true
      ..label = 'X'
      ..categoryId = 'old';
    final targets = TargetState();
    targets.targets.add(_target('t1', 'X', 'old'));
    final templates = ScheduleTemplateState();
    templates.templates.add(ScheduleTemplate(
      id: 'p1',
      name: '模板',
      createdAt: 1,
      slots: [
        TemplateSlot(index: 0, label: 'X', categoryId: 'old'),
      ],
    ));
    final List<DeletedEventRelation> relations = [
      DeletedEventRelation(
        categoryId: 'old',
        parentName: '父',
        eventName: 'X',
        isParentEvent: false,
        deletedAt: 0,
      ),
    ];
    final categories = CategoryState()
      ..expandStates['old'] = true;
    final events = <String>[];
    final service = _service(
      days: days,
      categories: categories,
      targets: targets,
      templates: templates,
      relations: relations,
      events: events,
    );

    final changed = service.remapCategoryReferences(
      const {'old': 'new'},
      scheduleRemoteSync: false,
    );

    expect(changed, isTrue);
    expect(slot.categoryId, 'new');
    expect(targets.targets.single.categoryId, 'new');
    expect(templates.templates.single.slots.single.categoryId, 'new');
    expect(relations.single.categoryId, 'new');
    expect(categories.expandStates, {'new': true});
    expect(categories.dirty, isTrue);
    expect(events, contains('allSlotsDirty'));
    expect(events, contains('caches'));
    expect(events, isNot(contains('targetsPending')));
  });

  test('旧数据补分类 ID：按标签回填，persist=false 时不触发落盘', () {
    final days = ScheduleDayStore();
    final slot = days.ensure('2026-01-01')[0]
      ..recorded = true
      ..label = '工作';
    final categories = CategoryState();
    categories.categories.add(Category(name: '工作', id: '', color: _color));
    final targets = TargetState();
    targets.targets.add(_target('t1', '工作', ''));
    final events = <String>[];
    final service = _service(
      days: days,
      categories: categories,
      targets: targets,
      templates: ScheduleTemplateState(),
      relations: <DeletedEventRelation>[],
      events: events,
      labelMap: () => const {'工作': 'w1'},
    );

    service.migrateCategoryIds(persist: false);

    expect(categories.categories.single.id, isNotEmpty);
    expect(slot.categoryId, 'w1');
    expect(targets.targets.single.categoryId, 'w1');
    expect(events, contains('categoriesChanged'));
    expect(events, contains('allSlotsDirty'));
    expect(events, contains('targetsPending'));
    expect(events, isNot(contains('save')));
  });
}
