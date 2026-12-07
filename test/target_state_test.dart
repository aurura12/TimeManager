import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/target_state.dart';

Target _target(String id, {String name = '写代码', int updatedAt = 0}) {
  return Target(
    id: id,
    name: name,
    type: TargetType.duration,
    color: const Color(0xFF3366FF),
    period: 'day',
    updatedAt: updatedAt,
  );
}

void main() {
  group('TargetState 列表不变量', () {
    test('insert 盖 updatedAt、清墓碑、按 index 插入', () {
      final state = TargetState();
      state.targets.add(_target('a'));
      state.deletedTargets['b'] = 1;

      final inserted = state.insert(_target('b'), index: 0, nowMs: 100);

      expect(inserted.updatedAt, 100);
      expect(state.targets.map((t) => t.id).toList(), ['b', 'a']);
      expect(state.deletedTargets.containsKey('b'), isFalse);
      expect(state.docUpdatedAt, 100);
      expect(state.dirty, isTrue);
    });

    test('insert 不传 index 时追加到末尾，越界 index 会收敛', () {
      final state = TargetState();
      state.insert(_target('a'), nowMs: 1);
      state.insert(_target('b'), nowMs: 2);
      state.insert(_target('c'), index: 99, nowMs: 3);
      expect(state.targets.map((t) => t.id).toList(), ['a', 'b', 'c']);
    });

    test('replace 返回替换前的目标并盖新时间戳，找不到时不动状态', () {
      final state = TargetState();
      state.insert(_target('a', name: '旧', updatedAt: 5), nowMs: 5);
      state.deletedTargets['a'] = 1;

      final previous = state.replace(_target('a', name: '新'), nowMs: 200);

      expect(previous, isNotNull);
      expect(previous!.name, '旧');
      expect(previous.updatedAt, 5);
      expect(state.targets.single.name, '新');
      expect(state.targets.single.updatedAt, 200);
      expect(state.deletedTargets.containsKey('a'), isFalse);
      expect(state.docUpdatedAt, 200);

      final beforeDocAt = state.docUpdatedAt;
      final beforeDirty = state.dirty;
      expect(state.replace(_target('missing'), nowMs: 300), isNull);
      expect(state.docUpdatedAt, beforeDocAt);
      expect(state.dirty, beforeDirty);
      expect(state.targets.length, 1);
    });

    test('removeForDelete 返回原下标并写墓碑，找不到时返回 null', () {
      final state = TargetState();
      state.insert(_target('a'), nowMs: 1);
      state.insert(_target('b'), nowMs: 2);

      final index = state.removeForDelete(_target('a'), nowMs: 50);

      expect(index, 0);
      expect(state.targets.map((t) => t.id).toList(), ['b']);
      expect(state.deletedTargets['a'], 50);
      expect(state.docUpdatedAt, 50);

      expect(state.removeForDelete(_target('nope'), nowMs: 60), isNull);
      expect(state.docUpdatedAt, 50);
    });

    test('reorder 只换顺序，不盖目标自身 updatedAt', () {
      final state = TargetState();
      state.insert(_target('a', updatedAt: 1), nowMs: 1);
      state.insert(_target('b', updatedAt: 2), nowMs: 2);
      state.insert(_target('c', updatedAt: 3), nowMs: 3);

      state.reorder(2, 0, nowMs: 400);

      expect(state.targets.map((t) => t.id).toList(), ['c', 'a', 'b']);
      expect(state.targets.first.updatedAt, 3);
      expect(state.docUpdatedAt, 400);
      expect(state.dirty, isTrue);
    });

    test('byId 与 indexOf 一致', () {
      final state = TargetState();
      state.insert(_target('a'), nowMs: 1);
      state.insert(_target('b'), nowMs: 2);
      expect(state.byId('b')?.id, 'b');
      expect(state.indexOf('b'), 1);
      expect(state.byId('nope'), isNull);
      expect(state.indexOf('nope'), -1);
    });
  });
}
