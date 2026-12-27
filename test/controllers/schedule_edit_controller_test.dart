import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/time_slot_resize.dart';
import 'package:time_manager/models/voice_schedule_draft.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/providers/controllers/schedule_edit_controller.dart';
import 'package:time_manager/providers/controllers/schedule_edit_effects.dart';

ScheduleEditController _controller(
  ScheduleDomainState state, {
  bool loaded = true,
  bool ready = true,
  bool allow = true,
  bool remoteView = false,
  DateTime? now,
  List<String>? log,
  List<Category> categories = const [],
  bool googleCalendarSync = false,
}) =>
    ScheduleEditController(
      state: state,
      effects: ScheduleEditEffects(
        isInitialLoadFinished: () => loaded,
        isScheduleReady: () => ready,
        currentDate: () => now ?? DateTime(2026, 1, 2),
        allowMutation: () => allow,
        mutationBlockedMessage: () => allow ? null : '现在不能改',
        isRemoteViewEnabled: () => remoteView,
        reportScheduleStatus: (message) => log?.add('status:$message'),
        notify: () => log?.add('notify'),
        markSlotsDirty: (key) => log?.add('dirty:$key'),
        invalidateTargetDate: (key) => log?.add('target:$key'),
        markPendingSync: ([key]) => log?.add('pending:${key ?? 'now'}'),
        scheduleDataSave: () => log?.add('save'),
        scheduleCalendarSync: () => log?.add('calendar'),
        categories: () => categories,
        voiceFallbackColor: () => const Color(0xFF999999),
        dismissCalendarImport: (index, {date}) => log?.add('dismiss:$index'),
        isGoogleCalendarSyncEnabled: () => googleCalendarSync,
        pullGoogleCalendarForCurrentDate: () async =>
            log?.add('pull-calendar'),
        resolveCategoryIdForLabel: (label) => null,
      ),
    );

Category _category(String id, {String name = '专注'}) => Category(
      id: id,
      name: name,
      color: const Color(0xFF112233),
    );

/// 直接写入一格已记录槽位（绕过控制器，仅作夹具）。
void _record(ScheduleDomainState state, int index, String label,
    {String? categoryId}) {
  state.days.ensure('2026-01-02')[index]
    ..recorded = true
    ..label = label
    ..categoryId = categoryId
    ..modifiedAt = DateTime(2026, 1, 2, 9);
}

void main() {
  group('三态查询', () {
    test('未加载结束时返回 144 个空槽，且不写存储', () {
      final state = ScheduleDomainState();
      final controller = _controller(state, loaded: false);

      final slots = controller.slots;

      expect(slots, hasLength(144));
      expect(slots.every((slot) => !slot.recorded), isTrue);
      expect(state.days.dateKeys, isEmpty);
    });

    test('未加载结束时每次返回新列表，避免多处共享同一份空槽', () {
      final state = ScheduleDomainState();
      final controller = _controller(state, loaded: false);

      expect(identical(controller.slots, controller.slots), isFalse);
      expect(
        identical(
            controller.slotsForDate(DateTime(2026, 1, 1)), controller.slots),
        isFalse,
      );
    });

    test('已加载但未就绪时返回空表，不生成日期', () {
      final state = ScheduleDomainState();
      final controller = _controller(state, ready: false);

      expect(controller.slots, isEmpty);
      expect(controller.slotsForDate(DateTime(2026, 1, 2)), isEmpty);
      expect(controller.getSlotsForDate('2026-01-02'), isNull);
      expect(state.days.dateKeys, isEmpty);
    });

    test('就绪后返回存储里的活列表，可原地修改', () {
      final state = ScheduleDomainState();
      final controller = _controller(state);

      final slots = controller.slots;
      slots[3]
        ..recorded = true
        ..label = '阅读';

      expect(identical(controller.slots, slots), isTrue);
      expect(state.days['2026-01-02'], same(slots));
      expect(state.days['2026-01-02']![3].label, '阅读');
    });

    test('getSlotsForDate 只读已有日期，不会顺手生成空日', () {
      final state = ScheduleDomainState();
      final controller = _controller(state);
      controller.slotsForDate(DateTime(2026, 1, 5));

      expect(controller.getSlotsForDate('2026-01-05'), isNotNull);
      expect(controller.getSlotsForDate('2026-01-06'), isNull);
      expect(state.days.containsKey('2026-01-06'), isFalse);
    });

    test('slotsForDate 按本地日期生成槽位', () {
      final state = ScheduleDomainState();
      final controller = _controller(state, now: DateTime(2026, 1, 2, 23, 30));

      final slots = controller.slotsForDate(DateTime(2025, 12, 31, 8));

      expect(state.days['2025-12-31'], same(slots));
      expect(controller.dateKeyFor(DateTime(2025, 12, 31, 8)), '2025-12-31');
    });
  });

  group('写入链路', () {
    test('toggleSlot 依次标脏、失效统计、待同步、保存、通知各一次，不推日历', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');

      controller.toggleSlot(5);

      expect(log, [
        'dirty:2026-01-02',
        'target:2026-01-02',
        'pending:2026-01-02',
        'save',
        'notify',
      ]);
      expect(state.days['2026-01-02']![5].recorded, isFalse);
      expect(state.editor.canUndoFor('2026-01-02'), isTrue);
    });

    test('空格位不能直接记录：只播报，不产生任何副作用', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);

      controller.toggleSlot(0);

      expect(log.single, startsWith('status:'));
      // 查询本身会 ensure 当日空槽（原有语义），但不能压快照或写入记录。
      expect(state.days['2026-01-02']!.every((slot) => !slot.recorded), isTrue);
      expect(state.editor.canUndoFor('2026-01-02'), isFalse);
    });

    test('门禁拒绝与远程视图下编辑静默退出', () {
      final blocked = ScheduleDomainState();
      final blockedLog = <String>[];
      _record(blocked, 5, '工作');
      _controller(blocked, log: blockedLog, allow: false).toggleSlot(5);
      expect(blockedLog, isEmpty);
      expect(blocked.days['2026-01-02']![5].recorded, isTrue);

      final remote = ScheduleDomainState();
      final remoteLog = <String>[];
      _record(remote, 5, '工作');
      _controller(remote, log: remoteLog, remoteView: true).toggleSlot(5);
      expect(remoteLog, isEmpty);
      expect(remote.days['2026-01-02']![5].recorded, isTrue);
    });

    test('clearAll 先通知再推日历，且可撤销', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 3, '工作');

      controller.clearAll();

      expect(log.take(5), ['dirty:2026-01-02', 'target:2026-01-02', 'pending:now', 'save', 'notify']);
      expect(log.last, 'calendar');
      expect(state.days['2026-01-02']![3].recorded, isFalse);
      expect(state.editor.canUndoFor('2026-01-02'), isTrue);
    });

    test('assign 当前日走完整同步链路，其他日只标该日待同步', () {
      final state = ScheduleDomainState();
      final currentLog = <String>[];
      final current = _controller(state, log: currentLog);

      current.assignCategoryToSlots({1, 2}, _category('c1'));
      expect(currentLog, [
        'dirty:2026-01-02',
        'target:2026-01-02',
        'pending:now',
        'calendar',
        'save',
        'notify',
      ]);

      final otherLog = <String>[];
      final other = _controller(state, log: otherLog);
      other.assignCategoryToSlots({0}, _category('c1'),
          date: DateTime(2026, 1, 1));
      expect(otherLog, [
        'dirty:2026-01-01',
        'target:2026-01-01',
        'pending:2026-01-01',
        'save',
        'notify',
      ]);
    });

    test('assign 空集合与「临时」标签静默退出', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);

      controller.assignCategoryToSlots(const {}, _category('c1'));
      controller.assignCategoryToSlots({0}, _category('c1', name: '已删除'));

      expect(log, isEmpty);
      expect(state.days.dateKeys, isEmpty);
    });

    test('resize 无效请求不压快照、不推进版本', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      final request = TimeSlotResizeRequest(
        date: DateTime(2026, 1, 2),
        anchorIndex: 0,
        edge: TimeSlotResizeEdge.end,
        targetIndex: 5,
        expectedStart: 0,
        expectedEnd: 0,
        expectedLabel: '',
        expectedCategoryId: null,
        expectedColor: const Color(0xFF112233),
      );

      expect(controller.resizeTimeBlock(request), isFalse);
      expect(log, isEmpty);
      expect(state.editor.editVersionOn('2026-01-02'), 0);
    });

    test('resize 成功只压一次快照，当前日才推日历', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      controller.assignCategoryToSlots({0, 1, 2}, _category('c1'));
      log.clear();

      final request = TimeSlotResizeRequest(
        date: DateTime(2026, 1, 2),
        anchorIndex: 2,
        edge: TimeSlotResizeEdge.end,
        targetIndex: 4,
        expectedStart: 0,
        expectedEnd: 2,
        expectedLabel: '专注',
        expectedCategoryId: 'c1',
        expectedColor: const Color(0xFF112233),
      );

      expect(controller.resizeTimeBlock(request), isTrue);
      expect(log, [
        'dirty:2026-01-02',
        'target:2026-01-02',
        'pending:now',
        'calendar',
        'save',
        'notify',
      ]);
      expect(state.days['2026-01-02']![4].recorded, isTrue);
      expect(state.editor.editVersionOn('2026-01-02'), 2);
    });

    test('语音未匹配分类时只写一次性标签，不新增分类', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);

      final result = controller.applyVoiceSchedule(
        VoiceScheduleDraft(
          date: DateTime(2026, 1, 2),
          startIndex: 0,
          endIndexExclusive: 6,
          label: '阅读',
          categoryId: null,
          transcript: '早上读一小时书',
          eventKind: VoiceScheduleEventKind.temporary,
        ),
      );

      expect(result.appliedSlotCount, 6);
      expect(state.category.categories, isEmpty);
      expect(state.days['2026-01-02']![0].label, '阅读');
      // 兜底分类只存在于槽位上，不进分类列表。
      expect(state.category.categories.map((c) => c.id), isEmpty);
    });

    test('语音命中已有分类时沿用分类 id', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(
        state,
        log: log,
        categories: [_category('c1')],
      );

      controller.applyVoiceSchedule(
        VoiceScheduleDraft(
          date: DateTime(2026, 1, 2),
          startIndex: 0,
          endIndexExclusive: 3,
          label: '阅读',
          categoryId: 'c1',
          transcript: '读书',
          eventKind: VoiceScheduleEventKind.existing,
        ),
      );

      expect(state.days['2026-01-02']![0].categoryId, 'c1');
      expect(state.days['2026-01-02']![0].label, '阅读');
    });


  group('撤销与重做', () {
    test('undo 走失效统计、标脏、待同步、保存、通知，且可重做', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');
      controller.toggleSlot(5);
      log.clear();

      controller.undo();

      expect(log, [
        'target:2026-01-02',
        'dirty:2026-01-02',
        'pending:2026-01-02',
        'save',
        'notify',
        'calendar',
      ]);
      expect(state.days['2026-01-02']![5].recorded, isTrue);
      expect(controller.canRedo, isTrue);

      log.clear();
      controller.redo();
      expect(log.where((entry) => entry == 'notify'), hasLength(1));
      expect(state.days['2026-01-02']![5].recorded, isFalse);
    });

    test('跨日期撤销定位到最近编辑的那一天', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');
      controller.assignCategoryToSlots({0}, _category('c1'),
          date: DateTime(2026, 1, 1));
      log.clear();

      controller.undo();

      expect(log.first, 'target:2026-01-01');
      expect(state.days['2026-01-01']![0].recorded, isFalse);
      // 当前日不受影响。
      expect(state.days['2026-01-02']?[5].recorded, isTrue);
    });

    test('撤销当前日时才推日历', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');
      controller.toggleSlot(5);
      log.clear();

      controller.undo();
      expect(log.last, 'calendar');

      log.clear();
      controller.assignCategoryToSlots({0}, _category('c1'),
          date: DateTime(2026, 1, 1));
      controller.undo();
      expect(log.contains('calendar'), isFalse);
    });

    test('expectedVersion 过期时拒绝撤销', () {
      final state = ScheduleDomainState();
      final controller = _controller(state);
      _record(state, 5, '工作');
      controller.toggleSlot(5);

      expect(
        controller.undoLastChangeOnDate('2026-01-02', expectedVersion: 99),
        isFalse,
      );
      expect(state.days['2026-01-02']![5].recorded, isFalse);

      expect(
        controller.undoLastChangeOnDate('2026-01-02', expectedVersion: 1),
        isTrue,
      );
      expect(state.days['2026-01-02']![5].recorded, isTrue);
    });

    test('canUndo/canRedo 实时读取门禁，不缓存', () {
      final state = ScheduleDomainState();
      var blocked = false;
      final controller = ScheduleEditController(
        state: state,
        effects: ScheduleEditEffects(
          isInitialLoadFinished: () => true,
          isScheduleReady: () => true,
          currentDate: () => DateTime(2026, 1, 2),
          allowMutation: () => !blocked,
          mutationBlockedMessage: () => blocked ? '现在不能改' : null,
          isRemoteViewEnabled: () => false,
          reportScheduleStatus: (_) {},
          notify: () {},
          markSlotsDirty: (_) {},
          invalidateTargetDate: (_) {},
          markPendingSync: ([_]) {},
          scheduleDataSave: () {},
          scheduleCalendarSync: () {},
          categories: () => const [],
          voiceFallbackColor: () => const Color(0xFF999999),
          dismissCalendarImport: (_, {date}) {},
          isGoogleCalendarSyncEnabled: () => false,
          pullGoogleCalendarForCurrentDate: () async {},
          resolveCategoryIdForLabel: (_) => null,
        ),
      );
      _record(state, 5, '工作');
      controller.toggleSlot(5);
      expect(controller.canUndo, isTrue);

      blocked = true;
      expect(controller.canUndo, isFalse);
      expect(controller.canRedo, isFalse);
    });

    test('新编辑清空重做栈', () {
      final state = ScheduleDomainState();
      final controller = _controller(state);
      _record(state, 5, '工作');
      _record(state, 6, '工作');
      controller.toggleSlot(5);
      controller.undo();
      expect(controller.canRedo, isTrue);

      controller.toggleSlot(6);

      expect(controller.canRedo, isFalse);
    });
  });
    test('每类写入各只通知一次', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');

      controller.toggleSlot(5);
      controller.clearAll();
      controller.assignCategoryToSlots({0}, _category('c1'));

      expect(log.where((entry) => entry == 'notify'), hasLength(3));
    });
  });

  group('删除与模板落格', () {
    test('整格清除跳过空槽，只保存一次并可整格撤销', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      for (final index in [31, 35, 36]) {
        _record(state, index, '睡觉');
      }
      expect(controller.removeEventFromSlot(30, end: 35), isTrue);
      final slots = state.days['2026-01-02']!;
      expect(slots[31].recorded, isFalse);
      expect(slots[35].recorded, isFalse);
      expect(slots[36].recorded, isTrue);
      expect(log.where((e) => e == 'save'), hasLength(1));
      expect(controller.removeEventFromSlot(30, end: 35), isFalse);
      controller.undo();
      expect(state.days['2026-01-02']![31].label, '睡觉');
      expect(state.days['2026-01-02']![35].label, '睡觉');
    });

    test('删除自记录事件：清槽、标脏、当前日走完整同步链', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      _record(state, 5, '工作');

      expect(controller.removeEventFromSlot(5), isTrue);

      expect(state.days['2026-01-02']![5].recorded, isFalse);
      expect(log, contains('dirty:2026-01-02'));
      expect(log, contains('target:2026-01-02'));
      expect(log, contains('pending:now'));
      expect(log, contains('calendar'));
      expect(log, contains('save'));
      expect(log, contains('notify'));
    });

    test('删除日历导入事件：只登记忽略，不写本地墓碑', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);
      state.days.ensure('2026-01-02')[5]
        ..recorded = true
        ..label = '会议'
        ..isFromCalendar = true;

      expect(controller.removeEventFromSlot(5), isTrue);

      expect(log, contains('dismiss:5'));
      expect(log, isNot(contains('dirty:2026-01-02')));
      expect(state.days['2026-01-02']![5].recorded, isTrue);
    });

    test('空格位与越界索引都不产生副作用', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);

      expect(controller.removeEventFromSlot(5), isFalse);
      expect(controller.removeEventFromSlot(-1), isFalse);
      expect(controller.removeEventFromSlot(999), isFalse);
      expect(log, isEmpty);
    });

    test('全量覆盖模板会重置当天并重新拉取日历', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log, googleCalendarSync: true);
      _record(state, 5, '工作');

      controller.applySlotEntries(const [], ApplyTemplateMode.replaceAll);

      final day = state.days['2026-01-02']!;
      expect(day, hasLength(144));
      expect(day.every((slot) => !slot.recorded), isTrue);
      expect(log, contains('pull-calendar'));
      expect(log, contains('pending:now'));
      expect(log, contains('calendar'));
    });

    test('关闭日历时全量覆盖不触发拉取', () {
      final state = ScheduleDomainState();
      final log = <String>[];
      final controller = _controller(state, log: log);

      controller.applySlotEntries(const [], ApplyTemplateMode.replaceAll);

      expect(log, isNot(contains('pull-calendar')));
    });
  });
}
