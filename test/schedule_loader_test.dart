import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/services/schedule_loader.dart';

import 'support/memory_local_store.dart';

String _key(String base) => 'g:$base';

ScheduleLoader _loader(MemoryLocalStore store) => ScheduleLoader(
      store: store,
      dataKey: _key,
      desktop: true,
      nowMs: 1000,
      onError: (_, __, ___) {},
    );

void main() {
  test('读取全部域并带上身份前缀', () {
    final store = MemoryLocalStore({
      'g:categories': [
        json.encode(
          Category(id: 'c1', name: '专注', color: const Color(0xFF112233))
              .toJson(),
        ),
      ],
      'g:deleted_categories': json.encode({'old': 5}),
      'g:targets': [
        json.encode(
          Target(
            id: 't1',
            name: '阅读',
            type: TargetType.duration,
            color: const Color(0xFF445566),
            period: '每天',
          ).toJson(),
        ),
      ],
      'g:daily_slots': json.encode({
        '2026-01-01': [
          {'i': 0, 'l': '工作'},
        ],
      }),
      'g:schedule_templates': json.encode([
        ScheduleTemplate(id: 's1', name: '模板', slots: const [], createdAt: 3)
            .toJson(),
      ]),
      'g:ignored_calendar_imports': json.encode({
        '2026-01-02': ['e1'],
      }),
      'g:pending_gitee_sync_dates': ['2026-01-02'],
      'g:pending_google_sync_dates': ['2026-01-03'],
      'g:pending_gitee_sync_owners': json.encode({
        '2026-01-02': ['g'],
      }),
      'g:category_expand_states': json.encode({'c1': true}),
    });

    final data = _loader(store).load();

    expect(data.categories.single.name, '专注');
    expect(data.deletedCategories, {'old': 5});
    expect(data.targets.single.name, '阅读');
    expect(data.targetsShouldReplace, isTrue);
    final recorded = data.days?['2026-01-01']
        ?.firstWhere((slot) => slot.recorded);
    expect(recorded?.label, '工作');
    expect(data.templates?.single.name, '模板');
    expect(data.ignoredImports, {
      '2026-01-02': {'e1'},
    });
    expect(data.giteePendingDates, {'2026-01-02'});
    expect(data.googlePendingDates, {'2026-01-03'});
    expect(data.pendingOwners, {
      '2026-01-02': {'g'},
    });
    expect(data.expandStates, {'c1': true});
  });

  test('时间块顶层 JSON 损坏时返回 null，表示不能替换现有日期', () {
    final store = MemoryLocalStore({'g:daily_slots': '{oops'});
    final data = _loader(store).load();

    expect(data.days, isNull);
  });

  test('目标全部解析失败时保留原列表', () {
    final store = MemoryLocalStore({
      'g:targets': ['{bad', 'also-bad'],
    });
    final data = _loader(store).load();

    expect(data.targetsShouldReplace, isFalse);
  });

  test('旧版单队列按桌面端拆成 Gitee 与 Google 两组日期', () {
    final store = MemoryLocalStore({
      'g:pending_sync_dates': ['2026-01-02', '2026-01-03'],
    });
    final data = _loader(store).load();

    // 桌面端只有 Gitee 队列，旧单队列不会摊到 Google 上。
    expect(data.giteePendingDates, {'2026-01-02', '2026-01-03'});
    expect(data.googlePendingDates, isEmpty);
  });

  test('没有旧数据时各域给空值而不是抛错', () {
    final data = _loader(MemoryLocalStore()).load();

    expect(data.categories, isEmpty);
    expect(data.targets, isEmpty);
    expect(data.days, isNull);
    expect(data.giteePendingDates, isEmpty);
    expect(data.pendingOwners, isEmpty);
  });
}
