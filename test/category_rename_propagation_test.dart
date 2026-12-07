import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/services/category_rename_propagation.dart';

Target _target({
  String id = 't1',
  String name = '旧名',
  String categoryId = 'cat-1',
  int updatedAt = 100,
}) {
  return Target(
    id: id,
    name: name,
    categoryId: categoryId,
    type: TargetType.duration,
    color: Colors.blue,
    period: 'weekly',
    updatedAt: updatedAt,
  );
}

ScheduleTemplate _template(List<TemplateSlot> slots) => ScheduleTemplate(
      id: 'tpl',
      name: '模板',
      slots: slots,
      createdAt: 1,
    );

void main() {
  test('目标名称跟随改名，updatedAt 加 1', () {
    final targets = [_target(), _target(id: 't2', name: '别的')];

    final result = propagateCategoryRename(
      categoryId: 'cat-1',
      renames: {'旧名': '新名'},
      targets: targets,
      templates: const [],
    );

    expect(result.targetsChanged, isTrue);
    expect(targets[0].name, '新名');
    expect(targets[0].updatedAt, 101);
    expect(targets[1].name, '别的');
  });

  test('只改属于该分类的目标', () {
    final targets = [_target(categoryId: 'cat-2')];

    final result = propagateCategoryRename(
      categoryId: 'cat-1',
      renames: {'旧名': '新名'},
      targets: targets,
      templates: const [],
    );

    expect(result.targetsChanged, isFalse);
    expect(targets.single.name, '旧名');
  });

  test('模板条目按分类与标签命中改写，其余条目保持原对象', () {
    final keep = TemplateSlot(index: 0, label: '别的', categoryId: 'cat-1');
    final templates = [
      _template([
        TemplateSlot(index: 1, label: '旧名', categoryId: 'cat-1', colorArgb: 9),
        keep,
      ]),
    ];

    final result = propagateCategoryRename(
      categoryId: 'cat-1',
      renames: {'旧名': '新名'},
      targets: const [],
      templates: templates,
    );

    expect(result.templatesChanged, isTrue);
    expect(templates.single.slots[0].label, '新名');
    expect(templates.single.slots[0].colorArgb, 9);
    expect(identical(templates.single.slots[1], keep), isTrue);
  });

  test('没有命中时两份结果都是 false', () {
    final result = propagateCategoryRename(
      categoryId: 'cat-1',
      renames: const {},
      targets: [_target()],
      templates: [
        _template([TemplateSlot(index: 0, label: '旧名', categoryId: 'cat-1')])
      ],
    );

    expect(result.targetsChanged, isFalse);
    expect(result.templatesChanged, isFalse);
  });
}
