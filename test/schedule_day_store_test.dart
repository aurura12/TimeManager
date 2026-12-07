import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/schedule_day_store.dart';

TimeSlot _slot(
  List<TimeSlot> day,
  int index, {
  String label = '工作',
  String? categoryId = 'cat-work',
  Color color = const Color(0xFF1565C0),
  DateTime? modifiedAt,
}) {
  final slot = day[index]
    ..recorded = true
    ..label = label
    ..categoryId = categoryId
    ..color = color;
  if (modifiedAt != null) slot.modifiedAt = modifiedAt;
  return slot;
}

void main() {
  group('emptyDay', () {
    test('144 个槽位，索引换算为小时/十分钟', () {
      final day = ScheduleDayStore.emptyDay();
      expect(day.length, 144);
      expect(day.first.hour, 0);
      expect(day.first.minute10, 0);
      expect(day[7].hour, 1);
      expect(day[7].minute10, 1);
      expect(day.last.hour, 23);
      expect(day.last.minute10, 5);
      expect(day.every((slot) => !slot.recorded), isTrue);
    });
  });

  group('容器', () {
    test('ensure 只生成一次，重复取回同一实例', () {
      final store = ScheduleDayStore();
      final first = store.ensure('2026-01-02');
      final second = store.ensure('2026-01-02');
      expect(identical(first, second), isTrue);
      expect(store.length, 1);
      expect(store.containsKey('2026-01-02'), isTrue);
      expect(store['2026-01-03'], isNull);
    });

    test('replaceAll 整体换表，remove/clear 生效', () {
      final store = ScheduleDayStore()
        ..ensure('2026-01-01')
        ..ensure('2026-01-02');

      store.replaceAll({'2026-02-01': ScheduleDayStore.emptyDay()});
      expect(store.dateKeys, ['2026-02-01']);

      store.remove('2026-02-01');
      expect(store.isEmpty, isTrue);

      store.ensure('2026-03-01');
      store.clear();
      expect(store.isEmpty, isTrue);
    });
  });

  group('encodeDay', () {
    test('记录槽带标签、颜色、分类、修改时间', () {
      final day = ScheduleDayStore.emptyDay();
      final ts = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      _slot(day, 5, modifiedAt: ts);

      final entries = ScheduleDayStore.encodeDay(day);
      expect(entries, hasLength(1));
      expect(entries.single['i'], 5);
      expect(entries.single['l'], '工作');
      expect(entries.single['cid'], 'cat-work');
      expect(entries.single['c'], const Color(0xFF1565C0).toARGB32());
      expect(entries.single['ts'], 1700000000000);
    });

    test('删除墓碑写 del，日历来源带 fc', () {
      final day = ScheduleDayStore.emptyDay();
      final slot = _slot(day, 3)..isFromCalendar = true;
      slot.deletedAt = DateTime.fromMillisecondsSinceEpoch(1700000001000);

      final entry = ScheduleDayStore.encodeDay(day).single;
      expect(entry['del'], isTrue);
      expect(entry['fc'], isTrue);
      expect(entry['ts'], 1700000001000);
      expect(entry.containsKey('l'), isFalse);
    });

    test('空标签的已记录槽按删除意图写墓碑，不改内存状态', () {
      final day = ScheduleDayStore.emptyDay();
      final slot = day[9]
        ..recorded = true
        ..label = ''
        ..modifiedAt = DateTime.fromMillisecondsSinceEpoch(1700000002000);

      final entry = ScheduleDayStore.encodeDay(day).single;
      expect(entry['del'], isTrue);
      expect(entry['ts'], 1700000002000);
      expect(slot.recorded, isTrue);
      expect(slot.deletedAt, isNull);
    });

    test('未记录槽不输出，excludeCalendar 跳过日历块', () {
      final day = ScheduleDayStore.emptyDay();
      _slot(day, 1);
      _slot(day, 2).isFromCalendar = true;
      expect(ScheduleDayStore.encodeDay(day), hasLength(2));
      expect(
        ScheduleDayStore.encodeDay(day, excludeCalendar: true),
        hasLength(1),
      );
    });
  });

  group('loadDays', () {
    test('解析 live 条目与墓碑', () {
      final store = ScheduleDayStore();
      final migrated = store.loadDays({
        '2026-04-01': [
          {
            'i': 0,
            'l': '阅读',
            'cid': 'cat-read',
            'c': 0xFF2E7D32,
            'ts': 1700000000000,
            'fc': true,
            'eid': 'evt-1',
          },
          {'i': 1, 'del': true, 'ts': 1700000005000},
        ],
      });

      expect(migrated, isEmpty);
      final day = store['2026-04-01']!;
      expect(day[0].recorded, isTrue);
      expect(day[0].label, '阅读');
      expect(day[0].categoryId, 'cat-read');
      expect(day[0].color, const Color(0xFF2E7D32));
      expect(day[0].isFromCalendar, isTrue);
      expect(day[0].calendarEventId, 'evt-1');
      expect(day[0].modifiedAt?.millisecondsSinceEpoch, 1700000000000);
      expect(day[1].recorded, isFalse);
      expect(day[1].deletedAt?.millisecondsSinceEpoch, 1700000005000);
    });

    test('空标签 live 条目迁移为删除并回报日期', () {
      final store = ScheduleDayStore();
      final migrated = store.loadDays({
        '2026-04-02': [
          {'i': 2, 'l': '', 'ts': 1700000009000},
        ],
      });

      expect(migrated, {'2026-04-02'});
      final slot = store['2026-04-02']![2];
      expect(slot.recorded, isFalse);
      expect(slot.label, isNull);
      expect(slot.deletedAt?.millisecondsSinceEpoch, 1700000009000);
    });

    test('旧格式与补零格式的同一日期会合并，不丢槽位', () {
      final store = ScheduleDayStore();
      store.loadDays({
        '2026-7-24': [
          {'i': 1, 'l': '旧键'},
        ],
        '2026-07-24': [
          {'i': 2, 'l': '新键'},
        ],
      });

      final day = store['2026-07-24']!;
      expect(day[1].label, '旧键');
      expect(day[2].label, '新键');
    });

    test('越界索引与坏值被忽略，不影响其它日期', () {
      final store = ScheduleDayStore();
      store.loadDays({
        '2026-04-03': [
          {'i': 999, 'l': '越界'},
          {'i': 'abc', 'l': '坏索引'},
        ],
        '2026-04-04': [
          {'i': 0, 'l': '正常'},
        ],
      });

      expect(
        store['2026-04-03']!.every((slot) => !slot.recorded),
        isTrue,
      );
      expect(store['2026-04-04']![0].label, '正常');
    });

    test('decodeInto 写入调用方给的 map（备份导入用）', () {
      final target = <String, List<TimeSlot>>{};
      ScheduleDayStore.decodeInto(target, {
        '2026-05-01': [
          {'i': 0, 'l': '备份'},
        ],
      });
      expect(target['2026-05-01']![0].label, '备份');
    });

    test('编码后再解析能还原记录状态', () {
      final source = ScheduleDayStore.emptyDay();
      _slot(source, 4, label: '运动', categoryId: 'cat-sport');
      final encoded = ScheduleDayStore.encodeDay(source);

      final store = ScheduleDayStore();
      store.loadDays({'2026-06-01': encoded});

      final restored = store['2026-06-01']![4];
      expect(restored.recorded, isTrue);
      expect(restored.label, '运动');
      expect(restored.categoryId, 'cat-sport');
      expect(store['2026-06-01']!.length, 144);
    });
  });

  group('encodedDays', () {
    test('只输出有内容的日期，空日期不出现', () {
      final store = ScheduleDayStore();
      _slot(store.ensure('2026-01-01'), 0);
      store.ensure('2026-01-02'); // 全空

      final encoded = store.encodedDays();
      expect(encoded.keys, ['2026-01-01']);
      expect(encoded['2026-01-01']!.single['l'], '工作');
    });

    test('onlyDates 过滤，旧格式键会被规范化', () {
      final store = ScheduleDayStore();
      _slot(store.ensure('2026-7-24'), 1);
      _slot(store.ensure('2026-07-25'), 1);

      final onlyOne = store.encodedDays(onlyDates: {'2026-07-24'});
      expect(onlyOne.keys, ['2026-07-24']);
      expect(onlyOne['2026-07-24']!.single['i'], 1);
    });
  });

  group('分类引用与统计', () {
    test('remapCategoryIds 只改匹配的引用并返回是否变更', () {
      final store = ScheduleDayStore();
      final day = store.ensure('2026-07-01');
      _slot(day, 0, categoryId: 'old');
      _slot(day, 1, categoryId: 'keep');

      final changed = store.remapCategoryIds(
        (id) => id == 'old' ? 'new' : id,
      );

      expect(changed, isTrue);
      expect(day[0].categoryId, 'new');
      expect(day[1].categoryId, 'keep');
      expect(
        store.remapCategoryIds((id) => id),
        isFalse,
        reason: '没有实际改动时不应报告变更',
      );
    });

    test('earliestRecordedDay 只算有内容且非墓碑的日期', () {
      final store = ScheduleDayStore();
      final empty = store.ensure('2026-01-01');
      empty[0].recorded = true; // 无标签不算
      final early = store.ensure('2026-03-05');
      _slot(early, 10);
      final late = store.ensure('2026-04-01');
      _slot(late, 10);
      final tombOnly = store.ensure('2026-02-01');
      tombOnly[3]
        ..recorded = false
        ..deletedAt = DateTime.fromMillisecondsSinceEpoch(1700000000000);

      expect(store.earliestRecordedDay(), DateTime(2026, 3, 5));
      expect(ScheduleDayStore.earliestRecordedDayIn({}), isNull);
    });
  });

  group('applyEntries / clearDay', () {
    test('整体替换：旧内容被清掉，条目字段全部还原', () {
      final day = ScheduleDayStore.emptyDay();
      _slot(day, 0, label: '旧');
      _slot(day, 1, label: '旧2');

      ScheduleDayStore.applyEntries(day, [
        {
          'i': 5,
          'l': '新',
          'cid': 'cat-new',
          'c': 0xFF1565C0,
          'ts': 1700000000000,
          'fc': true,
          'eid': 'evt-9',
        },
      ]);

      expect(day[0].recorded, isFalse);
      expect(day[1].recorded, isFalse);
      expect(day[5].recorded, isTrue);
      expect(day[5].label, '新');
      expect(day[5].categoryId, 'cat-new');
      expect(day[5].color, const Color(0xFF1565C0));
      expect(day[5].isFromCalendar, isTrue);
      expect(day[5].calendarEventId, 'evt-9');
      expect(day[5].modifiedAt?.millisecondsSinceEpoch, 1700000000000);
    });

    test('墓碑条目与空标签条目都落成删除状态', () {
      final day = ScheduleDayStore.emptyDay();
      ScheduleDayStore.applyEntries(day, [
        {'i': 0, 'del': true, 'ts': 1700000001000, 'fc': true},
        {'i': 1, 'l': '', 'ts': 1700000002000},
      ]);

      expect(day[0].recorded, isFalse);
      expect(day[0].deletedAt?.millisecondsSinceEpoch, 1700000001000);
      expect(day[0].isFromCalendar, isTrue);
      expect(day[1].recorded, isFalse);
      expect(day[1].deletedAt?.millisecondsSinceEpoch, 1700000002000);
      expect(day[1].label, isNull);
    });

    test('越界索引被忽略', () {
      final day = ScheduleDayStore.emptyDay();
      ScheduleDayStore.applyEntries(day, [
        {'i': 999, 'l': '越界'},
        {'i': -1, 'l': '负数'},
      ]);
      expect(day.every((slot) => !slot.recorded), isTrue);
    });

    test('clearDay 默认保留修改时间，指定时一并清掉', () {
      final day = ScheduleDayStore.emptyDay();
      _slot(day, 3, modifiedAt: DateTime.fromMillisecondsSinceEpoch(1700));
      ScheduleDayStore.clearDay(day);
      expect(day[3].recorded, isFalse);
      expect(day[3].modifiedAt?.millisecondsSinceEpoch, 1700);

      _slot(day, 3, modifiedAt: DateTime.fromMillisecondsSinceEpoch(1700));
      ScheduleDayStore.clearDay(day, clearModifiedAt: true);
      expect(day[3].modifiedAt, isNull);
    });
  });

  group('renameCategoryLabels', () {
    test('只改命中分类与标签的槽位，时间戳 +1ms', () {
      final store = ScheduleDayStore();
      final day = store.ensure('2026-10-01');
      _slot(day, 0, label: '旧名', categoryId: 'cat-1');
      _slot(day, 1, label: '别的', categoryId: 'cat-1');
      _slot(day, 2, label: '旧名', categoryId: 'cat-2');
      day[0].modifiedAt = DateTime.fromMillisecondsSinceEpoch(1000);

      final changed = store.renameCategoryLabels('cat-1', {'旧名': '新名'});

      expect(changed, {'2026-10-01'});
      expect(day[0].label, '新名');
      expect(day[0].modifiedAt?.millisecondsSinceEpoch, 1001);
      expect(day[1].label, '别的');
      expect(day[2].label, '旧名');
    });

    test('没有命中时不回报日期，空映射直接返回空集', () {
      final store = ScheduleDayStore();
      final day = store.ensure('2026-10-02');
      _slot(day, 0, label: '保持', categoryId: 'cat-1');

      expect(store.renameCategoryLabels('cat-9', {'保持': '新'}), isEmpty);
      expect(store.renameCategoryLabels('cat-1', const {}), isEmpty);
      expect(day[0].label, '保持');
    });
  });
}
