import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_mutation_result.dart';
import 'package:time_manager/providers/controllers/category_controller.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';

ScheduleDomainEffects _effects(
  List<String> log, {
  bool allow = true,
  bool loaded = true,
}) =>
    ScheduleDomainEffects(
      isAlive: () => true,
      isInitialLoadFinished: () => loaded,
      allowMutation: () => allow,
      mutationBlockedMessage: () => '现在不能改',
      markCategoriesChanged: () => log.add('changed'),
      markCategoriesPending: () => log.add('pending'),
      scheduleSave: () => log.add('save'),
    );

Category _category(String name, {List<String> subs = const []}) => Category(
      id: 'id-$name',
      name: name,
      color: const Color(0xFF112233),
      subCategories: subs,
    );

void main() {
  test('新增分类：写入状态、标脏、待同步、保存，只通知一次', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    var notified = 0;
    controller.addListener(() => notified++);

    final result = controller.addCategoryWithResult(_category('专注'));

    expect(result.isSuccess, isTrue);
    expect(controller.categories.single.name, '专注');
    expect(log, ['changed', 'pending', 'save']);
    expect(notified, 1);
  });

  test('校验失败时不动状态，也不落盘', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));

    final result = controller.addCategoryWithResult(_category('专注'));

    expect(result.status, CategoryMutationStatus.validationError);
    expect(controller.categories, hasLength(1));
    expect(log, ['changed', 'pending', 'save']);
  });

  test('变更门禁拒绝时返回 blocked 且不改数据', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = CategoryController(
      state: state,
      effects: _effects(log, allow: false),
    );

    final result = controller.addCategoryWithResult(_category('专注'));

    expect(result.status, CategoryMutationStatus.blocked);
    expect(result.error, '现在不能改');
    expect(controller.categories, isEmpty);
    expect(log, isEmpty);
  });

  test('隐藏与恢复子事件', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注', subs: ['阅读']));

    controller.hideSubCategory(0, '阅读');
    expect(controller.categories.single.subCategories, isEmpty);
    expect(controller.categories.single.hiddenSubCategories, ['阅读']);

    controller.restoreSubCategory(0, '阅读');
    expect(controller.categories.single.subCategories, ['阅读']);
  });

  test('展开状态变化会推进结构版本号并保存', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));
    final revision = controller.categoriesRevision;

    controller.setCategoryExpandState('id-专注', true);

    expect(controller.getCategoryExpandState('id-专注'), isTrue);
    expect(controller.categoriesRevision, revision + 1);
    expect(log.last, 'save');
  });

  test('排序只调整顺序并标脏', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('甲'));
    controller.addCategoryWithResult(_category('乙'));

    controller.reorderCategories(0, 1);

    expect(controller.categories.map((c) => c.name), ['乙', '甲']);
    expect(log.where((entry) => entry == 'changed'), hasLength(3));
  });

  test('归档后移出可见列表，保留名拒绝归档', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));
    controller.addCategoryWithResult(_category('乙'));

    expect(controller.setCategoryArchived('id-专注', true), isTrue);
    expect(controller.activeCategories.map((c) => c.name), ['乙']);
    expect(controller.archivedCategories.map((c) => c.name), ['专注']);

    // 保留名分类不会出现在正常新增流程里，直接放进状态验证归档拒绝。
    state.category.categories.add(_category('临时'));
    expect(controller.setCategoryArchived('id-临时', true), isFalse);
  });

  test('缓存失效后按新结构重建归属映射', () {
    final state = ScheduleDomainState();
    final controller = CategoryController(
      state: state,
      effects: _effects(<String>[]),
    );
    controller.addCategoryWithResult(_category('专注', subs: ['阅读']));

    expect(controller.resolveCategoryIdForLabel('阅读'), 'id-专注');
    controller.invalidateCaches();
    expect(controller.resolveCategoryIdForLabel('阅读'), 'id-专注');
  });

  test('未加载完成时不广播，但状态照常写入', () {
    final state = ScheduleDomainState();
    final controller = CategoryController(
      state: state,
      effects: _effects(<String>[], loaded: false),
    );
    var notified = 0;
    controller.addListener(() => notified++);

    controller.addCategoryWithResult(_category('专注'));

    expect(controller.categories, hasLength(1));
    expect(notified, 0);
  });
}
