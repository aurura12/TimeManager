import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_labels.dart';
import 'package:time_manager/models/category_state.dart';

Category _category(
  String name, {
  List<String> subs = const [],
  List<String> hidden = const [],
  bool archived = false,
  int updatedAt = 0,
}) {
  return Category(
    name: name,
    color: Colors.grey,
    subCategories: subs,
    hiddenSubCategories: hidden,
    archived: archived,
    updatedAt: updatedAt,
  );
}

void main() {
  test('新增插到未归档区末尾，并给 0 时间戳补当前时间', () {
    final state = CategoryState();
    state.categories.addAll([
      _category('运动', updatedAt: 1),
      _category('旧事件', archived: true, updatedAt: 1),
    ]);

    final stored = state.insert(_category('学习'), nowMs: 99);

    expect(state.categories.map((c) => c.name).toList(), ['运动', '学习', '旧事件']);
    expect(stored.updatedAt, 99);
  });

  test('已有 updatedAt 的新增不会被改写', () {
    final state = CategoryState();
    final stored = state.insert(_category('学习', updatedAt: 42), nowMs: 99);
    expect(stored.updatedAt, 42);
  });

  test('名称冲突、保留名、空名都会被拒绝', () {
    final state = CategoryState();
    state.categories.add(_category('学习'));

    expect(state.validate(_category('  学习 ')), contains('已存在'));
    expect(state.validate(_category('  ')), '事件名称不能为空');
    expect(state.validate(_category(temporaryCategoryName)), contains('保留'));
    expect(state.validate(_category('工作')), isNull);
  });

  test('编辑同名分类时跳过自身，不报重复', () {
    final state = CategoryState();
    state.categories.add(_category('学习'));
    expect(state.validate(_category('学习'), editingIndex: 0), isNull);
  });

  test('子事件重复或为空时被拒绝', () {
    final state = CategoryState();
    expect(state.validate(_category('学习', subs: ['阅读', '阅读'])), contains('重复'));
    expect(state.validate(_category('学习', subs: [''])), '子事件名称不能为空');
  });

  test('隐藏与恢复子事件只改对应列表', () {
    final state = CategoryState();
    state.categories.add(_category('学习', subs: ['阅读', '编程']));

    state.hideSub(0, '阅读', nowMs: 10);
    expect(state.categories[0].subCategories, ['编程']);
    expect(state.categories[0].hiddenSubCategories, ['阅读']);

    state.restoreSub(0, '阅读', nowMs: 11);
    expect(state.categories[0].subCategories, ['编程', '阅读']);
    expect(state.categories[0].hiddenSubCategories, isEmpty);
  });

  test('归档项移到末尾，取消归档后回到归档区之前', () {
    final state = CategoryState();
    state.categories.addAll([_category('学习'), _category('工作'), _category('运动')]);

    state.setArchivedAt(0, true, nowMs: 5);
    expect(state.categories.map((c) => c.name).toList(), ['工作', '运动', '学习']);
    expect(state.categories.last.archived, isTrue);

    state.setArchivedAt(2, false, nowMs: 6);
    expect(state.categories.map((c) => c.name).toList(), ['工作', '运动', '学习']);
    expect(state.categories.last.archived, isFalse);
  });

  test('排序只动未归档前缀，越界不改状态', () {
    final state = CategoryState();
    state.categories.addAll([
      _category('学习'),
      _category('工作'),
      _category('旧', archived: true),
    ]);

    expect(state.reorder(0, 1, nowMs: 7), isTrue);
    expect(state.categories.map((c) => c.name).toList(), ['工作', '学习', '旧']);
    expect(state.reorder(3, 0, nowMs: 8), isFalse);
  });

  test('labelIndex 遇到同名不同分类时丢弃该标签', () {
    final state = CategoryState();
    state.categories.addAll([
      _category('学习', subs: ['阅读']),
      _category('工作', subs: ['阅读']),
    ]);

    final index = state.labelIndex();
    expect(index['学习'], isNotNull);
    expect(index['阅读'], isNull);
  });

  test('同步视图剔除临时入口与旧版种子分类', () {
    final state = CategoryState();
    final seed1 = _category('学习', subs: ['阅读', '编程'], updatedAt: 1);
    final seed2 = _category('工作', subs: ['会议', '文档'], updatedAt: 1);
    final temp = _category(temporaryCategoryName, updatedAt: 2);
    final real = _category('健身', updatedAt: 3);
    state.categories.addAll([seed1, seed2, temp, real]);

    final syncable = state.syncable(state.categories);
    expect(syncable.map((c) => c.name).toList(), ['健身']);
  });

  test('ensureTempCategory 幂等', () {
    final state = CategoryState();
    expect(state.ensureTempCategory(nowMs: 1), isTrue);
    expect(state.ensureTempCategory(nowMs: 2), isFalse);
    expect(state.categories.single.name, temporaryCategoryName);
  });
}
