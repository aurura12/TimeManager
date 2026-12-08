import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/providers/controllers/statistics_controller.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_read_view.dart';

ScheduleDomainEffects _effects({
  bool Function(TimeSlot, Target)? matchesTarget,
}) =>
    ScheduleDomainEffects(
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
      findCategoryById: (id) => null,
      effectiveDeletedRelations: () => const [],
      isDeletedEventName: (_) => false,
      slotMatchesTarget: matchesTarget ?? (_, __) => false,
      recordedSlotCategoryIds: (_) => const <String?>[],
      hasAmbiguousSlotHistory: (_, __) => false,
      hasCategoryLabelHistory: (_, __) => false,
      slotsOnDateKey: (_) => null,
      saveNow: () async => true,
      reportError: (_, __, ___) {},
      scheduleSave: () {},
    );

List<TimeSlot> _recordedDay(String label, {int count = 6}) {
  final slots = ScheduleDayStore.emptyDay();
  for (var i = 0; i < count; i++) {
    slots[i]
      ..recorded = true
      ..label = label;
  }
  return slots;
}

void main() {
  test('统计读取共享槽位，并按区间缓存', () {
    final state = ScheduleDomainState();
    final controller =
        StatisticsController(
          schedule: ScheduleDayStoreReadView(state.days),
          categories: () => state.category.categories,
          effects: _effects(),
        );
    state.days['2026-01-01'] = _recordedDay('工作');
    final start = DateTime(2026, 1, 1);
    final end = DateTime(2026, 1, 1);

    final first = controller.getStatistics(start, end);
    expect(first['工作'], closeTo(1.0, 0.001));

    // 写入后未失效时仍读缓存。
    state.days['2026-01-01'] = _recordedDay('工作', count: 12);
    expect(controller.getStatistics(start, end)['工作'], closeTo(1.0, 0.001));

    controller.invalidateStatistics(dateKey: '2026-01-01');
    expect(controller.getStatistics(start, end)['工作'], closeTo(2.0, 0.001));
  });

  test('可搜索事件包含分类、子分类与已记录标签且有序', () {
    final state = ScheduleDomainState();
    final controller =
        StatisticsController(
          schedule: ScheduleDayStoreReadView(state.days),
          categories: () => state.category.categories,
          effects: _effects(),
        );
    state.category.categories.add(
      Category(
        id: 'c1',
        name: '专注',
        color: const Color(0xFF112233),
        subCategories: const ['阅读'],
      ),
    );
    state.days['2026-01-01'] = _recordedDay('晨间');

    expect(
      controller.getSearchableLabels(),
      ['专注', '晨间', '阅读']..sort(),
    );
  });

  test('搜索按标签命中记录日期', () {
    final state = ScheduleDomainState();
    final controller =
        StatisticsController(
          schedule: ScheduleDayStoreReadView(state.days),
          categories: () => state.category.categories,
          effects: _effects(),
        );
    state.days['2026-01-01'] = _recordedDay('晨间');
    state.days['2026-01-02'] = _recordedDay('工作');

    final results = controller.searchRecords('晨间');

    expect(results, isNotEmpty);
    expect(results.first.date, DateTime(2026, 1, 1));
  });

  test('目标进度读取共享槽位并走匹配钩子', () {
    final state = ScheduleDomainState();
    final controller = StatisticsController(
      schedule: ScheduleDayStoreReadView(state.days),
      categories: () => state.category.categories,
      effects: _effects(matchesTarget: (slot, target) =>
          slot.recorded && slot.label == target.name),
    );
    state.days['2026-01-01'] = _recordedDay('阅读');
    final target = Target(
      id: 't1',
      name: '阅读',
      type: TargetType.duration,
      color: const Color(0xFF112233),
      period: '每天',
      durationHours: 1,
    );

    expect(
      controller.getTargetValueOnDate(target, DateTime(2026, 1, 1)),
      closeTo(1.0, 0.001),
    );
    expect(controller.getTargetPersistenceDays(target), isNonNegative);
  });

  test('统计缓存可快照与恢复', () {
    final state = ScheduleDomainState();
    final controller =
        StatisticsController(
          schedule: ScheduleDayStoreReadView(state.days),
          categories: () => state.category.categories,
          effects: _effects(),
        );
    state.days['2026-01-01'] = _recordedDay('工作');
    final start = DateTime(2026, 1, 1);
    final end = DateTime(2026, 1, 1);
    controller.getStatistics(start, end);
    final snapshot = controller.captureStatisticsCache();

    controller.invalidateStatistics();
    controller.restoreStatisticsCache(snapshot);

    expect(controller.getStatistics(start, end)['工作'], closeTo(1.0, 0.001));
  });

  test('失效目标日期不抛错且重算', () {
    final state = ScheduleDomainState();
    final controller = StatisticsController(
      schedule: ScheduleDayStoreReadView(state.days),
      categories: () => state.category.categories,
      effects: _effects(matchesTarget: (slot, target) =>
          slot.recorded && slot.label == target.name),
    );
    final target = Target(
      id: 't1',
      name: '阅读',
      type: TargetType.duration,
      color: const Color(0xFF112233),
      period: '每天',
      durationHours: 1,
    );
    final date = DateTime(2026, 1, 1);
    state.days['2026-01-01'] = _recordedDay('阅读');

    expect(controller.getTargetValueOnDate(target, date), closeTo(1.0, 0.001));
    state.days['2026-01-01'] = _recordedDay('阅读', count: 12);
    controller.invalidateTargetDate('2026-01-01');
    expect(controller.getTargetValueOnDate(target, date), closeTo(2.0, 0.001));
  });
}
