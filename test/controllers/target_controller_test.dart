import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/providers/controllers/target_controller.dart';

Target _target(String id, {String name = '阅读'}) => Target(
      id: id,
      name: name,
      type: TargetType.duration,
      color: const Color(0xFF112233),
      period: '每天',
      durationHours: 1,
    );

ScheduleDomainEffects _effects(
  List<String> log, {
  bool allow = true,
  bool saveResult = true,
  void Function(String, Object, StackTrace)? report,
}) =>
    ScheduleDomainEffects(
      isAlive: () => true,
      isInitialLoadFinished: () => true,
      allowMutation: () => allow,
      mutationBlockedMessage: () => null,
      markCategoriesChanged: () {},
      markCategoriesPending: () {},
      propagateCategoryRename: (_, __) {},
      removeTargetsForCategory: (_, __) => const [],
      restoreTargetsForCategory: (_, __) => false,
      applySubCategoryMoveReferences: (_, __, ___, ____) {},
      markAllSlotsDirty: () {},
      invalidateTargetStats: () => log.add('stats'),
      markTemplatesChanged: () {},
      currentDate: () => DateTime(2026, 1, 1),
      currentSlots: () => const [],
      applySlotEntries: (_, __) {},
      findCategoryById: (_) => null,
      effectiveDeletedRelations: () => const [],
      isDeletedEventName: (_) => false,
      slotMatchesTarget: (_, __) => false,
      recordedSlotCategoryIds: (_) => const <String?>[],
      hasAmbiguousSlotHistory: (_, __) => false,
      hasCategoryLabelHistory: (_, __) => false,
      slotsOnDateKey: (_) => null,
      markTargetsPending: () => log.add('pending'),
      saveNow: () async {
        log.add('saveNow');
        return saveResult;
      },
      reportError: (message, error, stack) {
        log.add('error');
        report?.call(message, error, stack);
      },
      scheduleSave: () => log.add('save'),
    );

void main() {
  test('新增目标：写入、待同步、保存、统计失效，只通知一次', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(state: state, effects: _effects(log));
    var notified = 0;
    controller.addListener(() => notified++);

    controller.addTarget(_target('t1'));

    expect(controller.targets.single.id, 't1');
    expect(log, ['pending', 'save', 'stats']);
    expect(notified, 1);
  });

  test('保存成功时替换并标脏', () async {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(state: state, effects: _effects(log));
    controller.addTarget(_target('t1'));
    log.clear();

    final saved = await controller.updateTarget(
      _target('t1', name: '深读'),
    );

    expect(saved, isTrue);
    expect(controller.targets.single.name, '深读');
    expect(log, ['saveNow', 'pending', 'stats']);
  });

  test('保存失败时回滚目标、墓碑、文档时间与脏标记', () async {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(
      state: state,
      effects: _effects(log, saveResult: false),
    );
    controller.addTarget(_target('t1'));
    state.target.deletedTargets['t1'] = 9;
    state.target.docUpdatedAt = 100;
    state.target.dirty = true;
    log.clear();

    final saved = await controller.updateTarget(
      _target('t1', name: '深读'),
    );

    expect(saved, isFalse);
    expect(controller.targets.single.name, '阅读');
    expect(state.target.deletedTargets['t1'], 9);
    expect(state.target.docUpdatedAt, 100);
    expect(state.target.dirty, isTrue);
    expect(log, ['saveNow']);
  });

  test('保存抛异常时也回滚并上报', () async {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(
      state: state,
      effects: ScheduleDomainEffects(
        isAlive: () => true,
        isInitialLoadFinished: () => true,
        allowMutation: () => true,
        mutationBlockedMessage: () => null,
        markCategoriesChanged: () {},
        markCategoriesPending: () {},
        propagateCategoryRename: (_, __) {},
        removeTargetsForCategory: (_, __) => const [],
        restoreTargetsForCategory: (_, __) => false,
        applySubCategoryMoveReferences: (_, __, ___, ____) {},
        markAllSlotsDirty: () {},
        invalidateTargetStats: () {},
        markTemplatesChanged: () {},
        currentDate: () => DateTime(2026, 1, 1),
        currentSlots: () => const [],
        applySlotEntries: (_, __) {},
        markTargetsPending: () {},
        findCategoryById: (_) => null,
        effectiveDeletedRelations: () => const [],
        isDeletedEventName: (_) => false,
        slotMatchesTarget: (_, __) => false,
      recordedSlotCategoryIds: (_) => const <String?>[],
      hasAmbiguousSlotHistory: (_, __) => false,
      hasCategoryLabelHistory: (_, __) => false,
      slotsOnDateKey: (_) => null,
        saveNow: () async => throw StateError('disk'),
        reportError: (_, __, ___) => log.add('error'),
        scheduleSave: () {},
      ),
    );
    controller.addTarget(_target('t1'));
    log.clear();

    expect(await controller.updateTarget(_target('t1', name: '深读')), isFalse);
    expect(controller.targets.single.name, '阅读');
    expect(log, ['error']);
  });

  test('删除返回带位置的撤销快照并写墓碑', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(state: state, effects: _effects(log));
    controller.addTarget(_target('t1'));
    controller.addTarget(_target('t2'));
    log.clear();

    final snapshot = controller.deleteTarget(_target('t1'));

    expect(snapshot, isNotNull);
    expect(snapshot!.previousIndex, 0);
    expect(state.target.deletedTargets.containsKey('t1'), isTrue);
    expect(controller.targets.single.id, 't2');
    expect(log, ['pending', 'save', 'stats']);
  });

  test('撤销删除按原位置放回并清除墓碑', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(state: state, effects: _effects(log));
    controller.addTarget(_target('t1'));
    controller.addTarget(_target('t2'));
    final snapshot = controller.deleteTarget(_target('t1'))!;

    expect(
      controller.undoDeleteTarget(snapshot.target,
          previousIndex: snapshot.previousIndex),
      isTrue,
    );
    expect(controller.targets.map((t) => t.id), ['t1', 't2']);
    expect(state.target.deletedTargets.containsKey('t1'), isFalse);
  });

  test('同 id 已重建时撤销失效', () {
    final state = ScheduleDomainState();
    final controller =
        TargetController(state: state, effects: _effects(<String>[]));
    controller.addTarget(_target('t1'));

    expect(controller.undoDeleteTarget(_target('t1')), isFalse);
  });

  test('排序后待同步并保存', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TargetController(state: state, effects: _effects(log));
    controller.addTarget(_target('t1'));
    controller.addTarget(_target('t2'));
    log.clear();

    controller.reorderTargets(0, 1);

    expect(controller.targets.map((t) => t.id), ['t2', 't1']);
    expect(log, ['pending', 'save']);
  });

  test('门禁拒绝时不改数据', () {
    final state = ScheduleDomainState();
    final controller = TargetController(
      state: state,
      effects: _effects(<String>[], allow: false),
    );

    controller.addTarget(_target('t1'));
    expect(controller.targets, isEmpty);
    expect(controller.deleteTarget(_target('t1')), isNull);
  });
}
