import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/utils/check_in_goal_order.dart';

void main() {
  test('两张卡互相拖都能换位', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b'], draggedId: 'a', targetId: 'b'),
      ['b', 'a'],
    );
    // 反向拖也是「占住目标位置」，两张卡互换，不会变成空操作。
    expect(
      moveCheckInGoalToSlot(const ['a', 'b'], draggedId: 'b', targetId: 'a'),
      ['b', 'a'],
    );
  });

  test('往后拖一格：拖动的卡占住目标原位，目标前移', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b', 'c'], draggedId: 'a', targetId: 'b'),
      ['b', 'a', 'c'],
    );
  });

  test('往后拖到最后一张卡能落到末尾', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b', 'c'], draggedId: 'a', targetId: 'c'),
      ['b', 'c', 'a'],
    );
  });

  test('往前拖一格：目标后移，其余顺序不变', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b', 'c'], draggedId: 'c', targetId: 'b'),
      ['a', 'c', 'b'],
    );
  });

  test('往前拖到第一张卡', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b', 'c'], draggedId: 'c', targetId: 'a'),
      ['c', 'a', 'b'],
    );
  });

  test('自己拖到自己、或 id 不在列表里时返回 null', () {
    expect(
      moveCheckInGoalToSlot(const ['a', 'b'], draggedId: 'a', targetId: 'a'),
      isNull,
    );
    expect(
      moveCheckInGoalToSlot(const ['a', 'b'], draggedId: 'x', targetId: 'b'),
      isNull,
    );
    expect(
      moveCheckInGoalToSlot(const ['a', 'b'], draggedId: 'a', targetId: 'x'),
      isNull,
    );
    expect(moveCheckInGoalToSlot(const [], draggedId: 'a', targetId: 'b'), isNull);
  });

  test('返回新列表，不改动入参', () {
    final ids = ['a', 'b', 'c'];
    final next = moveCheckInGoalToSlot(ids, draggedId: 'a', targetId: 'c');
    expect(ids, ['a', 'b', 'c']);
    expect(identical(next, ids), isFalse);
  });
}
