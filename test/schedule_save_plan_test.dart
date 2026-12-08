import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/deleted_event_relation.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_save_plan.dart';
import 'package:time_manager/services/schedule_save_writer.dart';

import 'support/memory_local_store.dart';

String _key(String base) => 'u1:$base';

SlotsSaveInput _slots({
  required bool allDirty,
  Set<String> dirtyDates = const {},
  List<(String, TimeSlot)> recorded = const [],
}) {
  final days = ScheduleDayStore();
  for (final (dateKey, slot) in recorded) {
    days[dateKey] = [slot];
  }
  return SlotsSaveInput(
    allDirty: allDirty,
    dirtyDates: dirtyDates,
    days: days,
  );
}

TimeSlot _slot({String label = '工作', String? categoryId = 'c1'}) => TimeSlot(
      hour: 9,
      minute10: 0,
      recorded: true,
      label: label,
      categoryId: categoryId,
      modifiedAt: DateTime(2026, 1, 1, 9),
    );

Future<ScheduleSaveReport> _write(
  MemoryLocalStore store,
  ScheduleSavePlan plan,
) =>
    ScheduleSaveWriter(store: store, canPersist: () => true).write(
      plan.toBatch(
        ScheduleSavePlanContext(dataKey: _key, store: store),
      ),
    );

void main() {
  test('脏域逐块写入，键带身份前缀', () async {
    final store = MemoryLocalStore();
    final report = await _write(
      store,
      ScheduleSavePlan(
        categories: CategorySaveInput(
          dirty: true,
          categories: [
            Category(id: 'c1', name: '专注', color: const Color(0xFF112233)),
          ],
          deletedCategories: {'old': 7},
          deletedRelations: [
            DeletedEventRelation(
              categoryId: 'c1',
              parentName: '专注',
              eventName: '旧事件',
              isParentEvent: false,
              deletedAt: 9,
            ),
          ],
          docUpdatedAt: 100,
        ),
        targets: TargetSaveInput(
          dirty: true,
          targets: [
            Target(
              id: 't1',
              name: '阅读',
              categoryId: 'c1',
              type: TargetType.duration,
              color: const Color(0xFF445566),
              period: '每天',
              durationHours: 1,
            ),
          ],
          deletedTargets: {'gone': 3},
          docUpdatedAt: 200,
        ),
        slots: _slots(
          allDirty: true,
          recorded: [('2026-01-01', _slot())],
        ),
        templates: TemplateSaveInput(
          dirty: true,
          templates: [
            ScheduleTemplate(
              id: 's1',
              name: '模板',
              slots: const [],
              createdAt: 5,
            ),
          ],
        ),
        calendarImports: CalendarImportSaveInput(
          dirty: true,
          ignoredImports: {
            '2026-01-01': {'a', 'b'},
            '2026-01-02': {},
          },
        ),
        syncQueue: SyncQueueSaveInput(
          dirty: true,
          giteeDates: {'2026-01-02', '2026-01-01'},
          googleDates: {'2026-01-03'},
          allDates: {'2026-01-03', '2026-01-01'},
          giteeOwners: {
            '2026-01-01': {'g', 'j'},
          },
        ),
        expandStates: ExpandStateSaveInput(
          dirty: true,
          states: {'c1': true},
        ),
      ),
    );

    expect(report.success, isTrue);
    expect(report.completed, ScheduleSaveSection.values.toSet());

    final categories = (store.getStringList('u1:categories') ?? [])
        .map((value) => json.decode(value) as Map<String, dynamic>)
        .toList();
    expect(categories.single['name'], '专注');
    expect(json.decode(store.getString('u1:deleted_categories')!), {'old': 7});
    expect(store.getStringList('u1:deleted_relations'), hasLength(1));
    expect(store.getInt('u1:categories_doc_updated_at'), 100);

    expect(store.getStringList('u1:targets'), hasLength(1));
    expect(json.decode(store.getString('u1:deleted_targets')!), {'gone': 3});
    expect(store.getInt('u1:targets_doc_updated_at'), 200);

    expect(json.decode(store.getString('u1:daily_slots')!), {
      '2026-01-01': [
        {
          'i': 0,
          'l': '工作',
          'c': null,
          'ts': DateTime(2026, 1, 1, 9).millisecondsSinceEpoch,
          'cid': 'c1',
        },
      ],
    });
    expect(json.decode(store.getString('u1:schedule_templates')!), hasLength(1));

    // 空的忽略日期不落盘。
    expect(json.decode(store.getString('u1:ignored_calendar_imports')!), {
      '2026-01-01': ['a', 'b'],
    });

    expect(store.getStringList('u1:pending_gitee_sync_dates'),
        ['2026-01-01', '2026-01-02']);
    expect(store.getStringList('u1:pending_google_sync_dates'), ['2026-01-03']);
    expect(store.getStringList('u1:pending_sync_dates'),
        ['2026-01-01', '2026-01-03']);
    expect(json.decode(store.getString('u1:pending_gitee_sync_owners')!), {
      '2026-01-01': ['g', 'j'],
    });

    expect(json.decode(store.getString('u1:category_expand_states')!), {
      'c1': true,
    });
  });

  test('没有变化的域不产生写入', () async {
    final store = MemoryLocalStore();
    final report = await _write(
      store,
      ScheduleSavePlan(
        categories: CategorySaveInput(
          dirty: false,
          categories: [
            Category(id: 'c1', name: '专注', color: const Color(0xFF112233)),
          ],
          deletedCategories: const {},
          deletedRelations: const [],
          docUpdatedAt: 0,
        ),
        slots: _slots(allDirty: false),
      ),
    );

    expect(report.success, isTrue);
    expect(report.completed, isEmpty);
    expect(store.snapshot, isEmpty);
  });

  test('增量槽位只改脏日期，其余日期保留，清空的日期被删除', () async {
    final store = MemoryLocalStore({
      'u1:daily_slots': json.encode({
        '2026-01-01': [
          {'i': 0, 'l': '旧'},
        ],
        '2026-01-02': [
          {'i': 1, 'l': '保留'},
        ],
        '2026-01-03': [
          {'i': 2, 'l': '要删掉'},
        ],
      }),
    });

    final report = await _write(
      store,
      ScheduleSavePlan(
        slots: _slots(
          allDirty: false,
          dirtyDates: {'2026-01-01', '2026-01-03'},
          recorded: [('2026-01-01', _slot(label: '新'))],
        ),
      ),
    );

    expect(report.success, isTrue);
    expect(
      report.completed,
      {ScheduleSaveSection.slots},
    );
    final decoded = json.decode(store.getString('u1:daily_slots')!)
        as Map<String, dynamic>;
    expect(decoded.keys, unorderedEquals(['2026-01-01', '2026-01-02']));
    expect((decoded['2026-01-01'] as List).single['l'], '新');
    expect((decoded['2026-01-02'] as List).single['l'], '保留');
  });

  test('全量槽位不写出空日期', () async {
    final store = MemoryLocalStore();
    final report = await _write(
      store,
      ScheduleSavePlan(
        slots: _slots(
          allDirty: true,
          recorded: [
            ('2026-01-01', _slot()),
            ('2026-01-02', TimeSlot(hour: 1, minute10: 1)),
          ],
        ),
      ),
    );

    expect(report.success, isTrue);
    final decoded = json.decode(store.getString('u1:daily_slots')!)
        as Map<String, dynamic>;
    expect(decoded.keys, ['2026-01-01']);
  });

  test('写入失败时报告中断，后续域不再写', () async {
    final store = _FailOnTargetsStore();
    final report = await _write(
      store,
      ScheduleSavePlan(
        categories: CategorySaveInput(
          dirty: true,
          categories: [
            Category(id: 'c1', name: '专注', color: const Color(0xFF112233)),
          ],
          deletedCategories: const {},
          deletedRelations: const [],
          docUpdatedAt: 1,
        ),
        targets: TargetSaveInput(
          dirty: true,
          targets: [
            Target(
              id: 't1',
              name: '阅读',
              type: TargetType.duration,
              color: const Color(0xFF445566),
              period: '每天',
              durationHours: 1,
            ),
          ],
          deletedTargets: const {},
          docUpdatedAt: 2,
        ),
        slots: _slots(allDirty: true, recorded: [('2026-01-01', _slot())]),
      ),
    );

    expect(report.success, isFalse);
    expect(report.completed, {ScheduleSaveSection.categories});
    expect(store.containsKey('u1:daily_slots'), isFalse);
  });
}

class _FailOnTargetsStore extends MemoryLocalStore {
  @override
  Future<bool> setStringList(String key, List<String> value) async {
    if (key == 'u1:targets') return false;
    return super.setStringList(key, value);
  }
}
