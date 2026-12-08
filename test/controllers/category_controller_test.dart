import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_mutation_result.dart';
import 'package:time_manager/models/deleted_snapshots.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/providers/controllers/category_controller.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/services/category_history_lookup.dart';

ScheduleDomainEffects _effects(
  List<String> log, {
  bool allow = true,
  bool loaded = true,
  void Function(String categoryId, Map<String, String> renames)? propagate,
  List<DeletedTargetSnapshot> Function(String categoryId, int nowMs)? removeTargets,
  void Function(String fromId, String toId, String subName, int nowMs)? moveReferences,
  CategoryHistoryLookup? history,
}) =>
    ScheduleDomainEffects(
      isAlive: () => true,
      isInitialLoadFinished: () => loaded,
      allowMutation: () => allow,
      mutationBlockedMessage: () => '现在不能改',
      markCategoriesChanged: () => log.add('changed'),
      markCategoriesPending: () => log.add('pending'),
      propagateCategoryRename: (categoryId, renames) {
        log.add('propagate');
        propagate?.call(categoryId, renames);
      },
      removeTargetsForCategory: (categoryId, nowMs) {
        log.add('removeTargets');
        return removeTargets?.call(categoryId, nowMs) ??
            const <DeletedTargetSnapshot>[];
      },
      restoreTargetsForCategory: (removed, nowMs) {
        log.add('restoreTargets');
        return removed.isNotEmpty;
      },
      applySubCategoryMoveReferences: (fromId, toId, subName, nowMs) {
        log.add('moveReferences');
        moveReferences?.call(fromId, toId, subName, nowMs);
      },
      markAllSlotsDirty: () => log.add('markAllSlotsDirty'),
      invalidateTargetStats: () => log.add('invalidateTargetStats'),
      markTemplatesChanged: () {},
      currentDate: () => DateTime(2026, 1, 1),
      currentSlots: () => <TimeSlot>[],
      applySlotEntries: (_, __) {},
      findCategoryById: (_) => null,
      effectiveDeletedRelations: () => const [],
      isDeletedEventName: (_) => false,
      slotMatchesTarget: (_, __) => false,
      recordedSlotCategoryIds: (label) =>
          history?.recordedSlotCategoryIds(label) ?? const <String?>[],
      hasAmbiguousSlotHistory: (label, ids) =>
          history?.hasAmbiguousSlotHistory(label, ids) ?? false,
      hasCategoryLabelHistory: (id, label) =>
          history?.hasCategoryLabelHistory(id, label) ?? false,
      slotsOnDateKey: (_) => null,
      markTargetsPending: () {},
      saveNow: () async => true,
      reportError: (_, __, ___) {},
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

  test('编辑改名把重命名映射交给跨域钩子，控制器自己不写槽位', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    Map<String, String>? propagated;
    final controller = CategoryController(
      state: state,
      effects: _effects(
        log,
        propagate: (_, renames) => propagated = renames,
        history: ScheduleCategoryHistoryLookup(
          days: state.days,
          targets: state.target,
          templates: state.template,
        ),
      ),
    );
    controller.addCategoryWithResult(_category('专注', subs: ['阅读']));
    final slot = state.days.ensure('2026-01-01')[0]
      ..recorded = true
      ..label = '阅读'
      ..categoryId = 'id-专注';

    final result = controller.updateCategoryWithResult(
      0,
      _category('专注', subs: ['精读']),
      subCategoryRenames: {'阅读': '精读'},
    );

    expect(result.isSuccess, isTrue, reason: result.error);
    expect(propagated, {'阅读': '精读'});
    expect(log.sublist(3), ['propagate', 'changed', 'pending', 'save']);
    // 槽位改写属于跨域副作用，假实现不执行时原值必须保持。
    expect(slot.label, '阅读');
    expect(controller.categories.single.subCategories, ['精读']);
  });

  test('子事件改成父事件同名时拒绝保存', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注', subs: ['阅读']));

    final result = controller.updateCategoryWithResult(
      0,
      _category('专注', subs: ['专注精读']),
      subCategoryRenames: {'阅读': '专注精读'},
    );

    expect(result.isSuccess, isTrue);
    final conflict = controller.updateCategoryWithResult(
      0,
      _category('专注', subs: ['专注']),
      subCategoryRenames: {'专注精读': '专注'},
    );
    expect(conflict.status, CategoryMutationStatus.validationError);
  });

  test('编辑时沿用旧归档状态，不因对话框默认值被恢复', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));
    controller.setCategoryArchived('id-专注', true);

    final result = controller.updateCategoryWithResult(
      0,
      controller.categories.single.copyWith(name: '专注阅读'),
    );

    expect(result.isSuccess, isTrue);
    expect(controller.categories.single.archived, isTrue);
    expect(controller.categories.single.name, '专注阅读');
  });

  test('expectedCategory 过期时拒绝覆盖', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));
    final stale = controller.categories.single;

    controller.updateCategoryWithResult(0, stale.copyWith(name: '专注A'));
    final result = controller.updateCategoryWithResult(
      0,
      stale.copyWith(name: '专注B'),
      expectedCategory: stale,
    );

    expect(result.status, CategoryMutationStatus.blocked);
    expect(controller.categories.single.name, '专注A');
  });
  test('删除分类写墓碑、级联目标交给跨域钩子', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final removed = DeletedTargetSnapshot(
      target: Target(
        id: 't1',
        name: '阅读',
        categoryId: 'id-专注',
        type: TargetType.duration,
        color: const Color(0xFF112233),
        period: '每天',
      ),
      previousIndex: 0,
    );
    final controller = CategoryController(
      state: state,
      effects: _effects(
        log,
        removeTargets: (categoryId, nowMs) => [removed],
      ),
    );
    controller.addCategoryWithResult(_category('专注', subs: ['阅读']));
    log.clear();

    final snapshot = controller.deleteCategory(0);

    expect(snapshot, isNotNull);
    expect(snapshot!.category.name, '专注');
    expect(snapshot.cascadeDeletedTargets.single.target.id, 't1');
    expect(controller.categories, isEmpty);
    expect(state.category.deletedCategories.containsKey('id-专注'), isTrue);
    expect(
      state.deletedRelations.map((r) => r.eventName),
      containsAll(['专注', '阅读']),
    );
    expect(log, contains('removeTargets'));
    expect(log.last, 'invalidateTargetStats');
  });

  test('撤销删除恢复分类、目标与删除关系', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final target = Target(
      id: 't1',
      name: '阅读',
      categoryId: 'id-专注',
      type: TargetType.duration,
      color: const Color(0xFF112233),
      period: '每天',
    );
    final controller = CategoryController(
      state: state,
      effects: _effects(
        log,
        removeTargets: (_, __) => [
          DeletedTargetSnapshot(target: target, previousIndex: 0),
        ],
      ),
    );
    controller.addCategoryWithResult(_category('专注'));
    final snapshot = controller.deleteCategory(0)!;

    expect(controller.undoDeleteCategory(snapshot), isTrue);

    expect(controller.categories.single.name, '专注');
    expect(state.category.deletedCategories, isEmpty);
    expect(log, contains('restoreTargets'));
  });

  test('同一分类已被重建时撤销失效', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller =
        CategoryController(state: state, effects: _effects(log));
    controller.addCategoryWithResult(_category('专注'));
    final snapshot = controller.deleteCategory(0)!;
    controller.addCategoryWithResult(_category('专注'));

    expect(controller.undoDeleteCategory(snapshot), isFalse);
  });

  test('移动子事件只改分类结构，槽位与目标改写交给钩子', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    (String, String, String)? moved;
    final controller = CategoryController(
      state: state,
      effects: _effects(
        log,
        moveReferences: (fromId, toId, subName, nowMs) =>
            moved = (fromId, toId, subName),
      ),
    );
    controller.addCategoryWithResult(_category('甲', subs: ['阅读']));
    controller.addCategoryWithResult(_category('乙'));

    controller.moveSubCategory('id-甲', 'id-乙', '阅读');

    expect(controller.findCategoryById('id-甲')!.subCategories, isEmpty);
    expect(controller.findCategoryById('id-乙')!.subCategories, ['阅读']);
    expect(moved, ('id-甲', 'id-乙', '阅读'));
    expect(log, contains('moveReferences'));
    expect(log, contains('markAllSlotsDirty'));
  });

  test('保留分类不允许删除', () {
    final state = ScheduleDomainState();
    final controller = CategoryController(
      state: state,
      effects: _effects(<String>[]),
    );
    state.category.categories.add(_category('临时'));

    expect(controller.deleteCategory(0), isNull);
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
