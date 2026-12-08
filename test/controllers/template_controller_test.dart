import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/schedule_template.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/providers/controllers/template_controller.dart';
import 'package:time_manager/services/schedule_day_store.dart';

List<TimeSlot> _day() => ScheduleDayStore.emptyDay();

List<TimeSlot> _withSlot(String label, {int index = 0, bool calendar = false}) {
  final slots = _day();
  slots[index]
    ..recorded = true
    ..label = label
    ..isFromCalendar = calendar;
  return slots;
}

ScheduleDomainEffects _effects(
  List<String> log, {
  required List<TimeSlot> Function() currentSlots,
  DateTime? currentDate,
  void Function(List<TemplateSlot> entries, ApplyTemplateMode mode)?
      applyEntries,
  ScheduleDayStore? days,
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
      markTemplatesChanged: () => log.add('templates'),
      currentDate: () => currentDate ?? DateTime(2026, 1, 2),
      currentSlots: currentSlots,
      applySlotEntries: (entries, mode) {
        log.add('apply:${entries.length}:${mode.name}');
        applyEntries?.call(entries, mode);
      },
      findCategoryById: (_) => null,
      effectiveDeletedRelations: () => const [],
      isDeletedEventName: (_) => false,
      slotMatchesTarget: (_, __) => false,
      recordedSlotCategoryIds: (_) => const <String?>[],
      hasAmbiguousSlotHistory: (_, __) => false,
      hasCategoryLabelHistory: (_, __) => false,
      slotsOnDateKey: (key) => days?[key],
      markTargetsPending: () {},
      saveNow: () async => true,
      reportError: (_, __, ___) {},
      scheduleSave: () => log.add('save'),
    );

void main() {
  test('保存当日为模板：写入模板、标脏、保存，只通知一次', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TemplateController(
      state: state,
      effects: _effects(log, currentSlots: () => _withSlot('阅读')),
    );
    var notified = 0;
    controller.addListener(() => notified++);

    final saved = controller.saveTemplateFromCurrentDay('早读');

    expect(saved, isTrue);
    expect(controller.templates.single.name, '早读');
    expect(controller.templates.single.slots.single.label, '阅读');
    expect(log, ['templates', 'save']);
    expect(notified, 1);
  });

  test('当日没有记录时不创建模板', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TemplateController(
      state: state,
      effects: _effects(log, currentSlots: _day),
    );

    expect(controller.saveTemplateFromCurrentDay('空模板'), isFalse);
    expect(controller.templates, isEmpty);
    expect(log, isEmpty);
  });

  test('套用模板把条目交给跨域钩子，自己不写槽位', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final slots = _day();
    final controller = TemplateController(
      state: state,
      effects: _effects(
        log,
        currentSlots: () => slots,
      ),
    );
    state.template.addFromEntries(
      name: '早读',
      entries: [TemplateSlot(index: 3, label: '阅读')],
    );
    final id = controller.templates.single.id;

    controller.applyTemplate(id, ApplyTemplateMode.fillEmptyOnly);

    expect(log.single, 'apply:1:fillEmptyOnly');
    expect(slots[3].recorded, isFalse);
  });

  test('复制昨天只带非日历记录，并报告冲突', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final today = DateTime(2026, 1, 2);
    final yesterday = _withSlot('阅读');
    yesterday[1]
      ..recorded = true
      ..label = '会议'
      ..isFromCalendar = true;
    state.days['2026-01-01'] = yesterday;
    final current = _day();
    final controller = TemplateController(
      state: state,
      effects: _effects(
        log,
        currentDate: today,
        currentSlots: () => current,
        days: state.days,
      ),
    );

    expect(controller.hasYesterdayToCopy, isTrue);
    expect(controller.copyFromYesterday(), isTrue);
    expect(log.single, 'apply:1:fillEmptyOnly');

    current[0]
      ..recorded = true
      ..label = '别的安排';
    expect(controller.hasCopyYesterdayConflict(), isTrue);
  });

  test('昨天只有日历导入时没有可复制内容', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    state.days['2026-01-01'] = _withSlot('会议', calendar: true);
    final controller = TemplateController(
      state: state,
      effects: _effects(log, currentSlots: _day, days: state.days),
    );

    expect(controller.hasYesterdayToCopy, isFalse);
    expect(controller.copyFromYesterday(), isFalse);
    expect(log, isEmpty);
  });

  test('改名与删除模板会标脏并保存', () {
    final state = ScheduleDomainState();
    final log = <String>[];
    final controller = TemplateController(
      state: state,
      effects: _effects(log, currentSlots: _day),
    );
    state.template.addFromEntries(
      name: '早读',
      entries: [TemplateSlot(index: 0, label: '阅读')],
    );
    final id = controller.templates.single.id;
    log.clear();

    controller.renameTemplate(id, '晨读');
    expect(controller.templates.single.name, '晨读');

    final snapshot = controller.templates.single;
    controller.deleteTemplate(id);
    expect(controller.templates, isEmpty);

    expect(controller.undoDeleteTemplate(snapshot), isTrue);
    expect(controller.templates.single.name, '晨读');
    expect(log.where((e) => e == 'templates'), hasLength(3));
  });

  test('同 id 模板已被重建时撤销失效', () {
    final state = ScheduleDomainState();
    final controller = TemplateController(
      state: state,
      effects: _effects(<String>[], currentSlots: _day),
    );
    final template = state.template.addFromEntries(
      name: '早读',
      entries: [TemplateSlot(index: 0, label: '阅读')],
    )!;

    expect(controller.undoDeleteTemplate(template), isFalse);
  });
}
