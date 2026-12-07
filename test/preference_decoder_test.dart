import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/target.dart';
import 'package:time_manager/services/preference_decoder.dart';

void main() {
  final errors = <String>[];
  void onError(String message, Object error, StackTrace stackTrace) =>
      errors.add(message);

  setUp(errors.clear);

  Map<String, Object?> categoryJson({
    String id = 'c1',
    String name = '学习',
    int updatedAt = 1,
  }) =>
      {
        'id': id,
        'name': name,
        'color': 0xFF2196F3,
        'subCategories': <String>[],
        'hiddenSubCategories': <String>[],
        'updatedAt': updatedAt,
      };

  test('分类部分损坏时跳过坏条目并保留其余数据', () {
    final decoded = PreferenceDecoder.categories([
      jsonEncode(categoryJson(name: '学习')),
      '{broken',
    ], nowMs: 1000, onError: onError);

    expect(decoded.categories.single.name, '学习');
    expect(decoded.needsMigration, isFalse);
    expect(errors, hasLength(1));
  });

  test('分类全部损坏时回退为空列表并上报一条整体错误', () {
    final decoded = PreferenceDecoder.categories(
      ['{broken', 'null'],
      nowMs: 1000,
      onError: onError,
    );

    expect(decoded.categories, isEmpty);
    expect(errors.last, contains('全部解析失败'));
  });

  test('缺少时间戳的旧分类在内存里补齐并标记迁移', () {
    final decoded = PreferenceDecoder.categories([
      jsonEncode(categoryJson(updatedAt: 0)),
    ], nowMs: 123456, onError: onError);

    expect(decoded.categories.single.updatedAt, 123456);
    expect(decoded.needsMigration, isTrue);
  });

  test('目标全部损坏时不清空内存目标', () {
    final decoded = PreferenceDecoder.targets(
      ['{broken'],
      nowMs: 1000,
      onError: onError,
    );

    expect(decoded.shouldReplace, isFalse);
    expect(decoded.targets, isEmpty);
    expect(errors.last, contains('保留原有目标'));
  });

  test('目标列表为空时允许清空', () {
    final decoded = PreferenceDecoder.targets(
      <String>[],
      nowMs: 1000,
      onError: onError,
    );

    expect(decoded.shouldReplace, isTrue);
    expect(decoded.targets, isEmpty);
  });

  test('时间块顶层结构异常返回 null，交给调用方保留旧数据', () {
    expect(
      PreferenceDecoder.slots('[1,2,3]', onError: onError),
      isNull,
    );
    expect(
      PreferenceDecoder.slots('{broken', onError: onError),
      isNull,
    );
  });

  test('模板跳过坏条目，展开状态按 Map 解析', () {
    final templates = PreferenceDecoder.templates(
      jsonEncode([
        {'id': 't1', 'name': '模板', 'slots': <Object>[], 'createdAt': 1},
        'not-a-map',
      ]),
      onError: onError,
    );
    expect(templates, hasLength(1));
    expect(errors, isEmpty);

    final expand = PreferenceDecoder.categoryExpandStates(
      jsonEncode({'c1': true, 'c2': false}),
      onError: onError,
    );
    expect(expand, {'c1': true, 'c2': false});
  });

  test('待同步归属只保留仍在队列里的日期', () {
    final owners = PreferenceDecoder.pendingOwners(
      jsonEncode({
        '2026-12-08': ['j'],
        '2026-12-09': 'g',
        '2026-12-10': <String>[],
      }),
      pendingDates: {'2026-12-08', '2026-12-10'},
    );

    expect(owners, {
      '2026-12-08': {'j'}
    });
  });

  test('删除墓碑接受数字与数字字符串', () {
    final decoded = PreferenceDecoder.deletedTimestamps(
      jsonEncode({'a': 10, 'b': '20', 'c': 0}),
      label: '分类',
      onError: onError,
    );

    expect(decoded, {'a': 10, 'b': 20});
  });

  test('目标解析保留字段并标记迁移', () {
    final decoded = PreferenceDecoder.targets(
      [
        jsonEncode(Target(
          id: 't1',
          name: '阅读',
          type: TargetType.duration,
          color: const Color(0xFF2196F3),
          period: '每天',
          updatedAt: 0,
        ).toJson()),
      ],
      nowMs: 999,
      onError: onError,
    );

    expect(decoded.shouldReplace, isTrue);
    expect(decoded.targets.single.updatedAt, 999);
    expect(decoded.needsMigration, isTrue);
  });
}
