import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../contracts/template_actions.dart';
import '../../models/schedule_template.dart';
import '../../models/schedule_template_state.dart';
import '../../models/time_slot.dart';
import '../../services/schedule_day_store.dart';
import '../../utils/schedule_date_key.dart';
import 'domain_effects.dart';
import 'domain_views.dart';

/// 模板域：保存当日为模板、套用模板、复制昨天、改名删除与撤销。
///
/// 模板本身是纯本机数据；落到当日槽位、标脏、日历同步这些跨域动作都经
/// [ScheduleDomainEffects]，控制器不直接写别的域。
class TemplateController extends ChangeNotifier implements TemplateActions {
  TemplateController({required this.state, required this.effects});

  final TemplateStateView state;
  final ScheduleDomainEffects effects;

  List<ScheduleTemplate> get templates =>
      List.unmodifiable(state.template.templates);
  int get templatesRevision => state.template.revision;

  /// 从当日记录保存模板；无记录时返回 false。
  @override
  bool saveTemplateFromCurrentDay(String name) {
    if (!effects.allowMutation()) return false;

    // 「哪些槽位算已记录」属于日程域，取好后作为数据传进来；
    // 名称校验与空模板判定在状态类里。
    final template = state.template.addFromEntries(
      name: name,
      entries: _recordedSlotsFromDay(effects.currentSlots()),
    );
    if (template == null) return false;

    effects.markTemplatesChanged();
    effects.scheduleSave();
    _notify();
    return true;
  }

  /// 模板格与当日已记录格在相同索引上内容不一致时视为冲突。
  @override
  bool hasTemplateConflictWithCurrentDay(String id) {
    final template = state.template.byId(id);
    if (template == null) return false;
    return state.template.conflictsWithDay(template, effects.currentSlots());
  }

  @override
  void applyTemplate(String id, ApplyTemplateMode mode) {
    final template = state.template.byId(id);
    if (template == null || template.slots.isEmpty) return;

    effects.applySlotEntries(template.slots, mode);
  }

  /// 昨天是否有可复制的用户记录（不含日历导入）。
  @override
  bool get hasYesterdayToCopy {
    final daySlots = _yesterdaySlots;
    if (daySlots == null) return false;
    return daySlots.any((s) => s.recorded && !s.isFromCalendar);
  }

  /// 复制昨天安排是否与当天已有记录冲突。
  @override
  bool hasCopyYesterdayConflict() {
    final entries = _yesterdayCopyEntries();
    if (entries.isEmpty) return false;
    final daySlots = effects.currentSlots();
    for (final entry in entries) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      final slot = daySlots[entry.index];
      if (!slot.recorded) continue;
      if (!templateEntryMatchesSlot(slot, entry)) return true;
    }
    return false;
  }

  /// 将昨天安排复制到当前日；无可复制内容时返回 false。
  @override
  bool copyFromYesterday(
      {ApplyTemplateMode mode = ApplyTemplateMode.fillEmptyOnly}) {
    final entries = _yesterdayCopyEntries();
    if (entries.isEmpty) return false;
    effects.applySlotEntries(entries, mode);
    return true;
  }

  @override
  void renameTemplate(String id, String newName) {
    if (!effects.allowMutation()) return;
    if (!state.template.rename(id, newName)) return;
    effects.markTemplatesChanged();
    effects.scheduleSave();
    _notify();
  }

  @override
  void deleteTemplate(String id) {
    if (!effects.allowMutation()) return;
    // 找不到也算一次变更：标脏与落盘行为保持不变。
    state.template.remove(id);
    effects.markTemplatesChanged();
    effects.scheduleSave();
    _notify();
  }

  /// 恢复刚删除的模板（提示条撤销专用）。
  ///
  /// 模板是纯本机数据（不进远端文档布局），恢复只需放回列表。
  @override
  bool undoDeleteTemplate(ScheduleTemplate template) {
    if (!effects.allowMutation()) return false;
    if (!state.template.restore(template)) return false;
    effects.markTemplatesChanged();
    effects.scheduleSave();
    _notify();
    return true;
  }

  DateTime get _yesterdayDate =>
      effects.currentDate().subtract(const Duration(days: 1));

  List<TimeSlot>? get _yesterdaySlots =>
      effects.slotsOnDateKey(scheduleDateKeyOf(_yesterdayDate));

  List<TemplateSlot> _yesterdayCopyEntries() {
    final daySlots = _yesterdaySlots;
    if (daySlots == null) return [];
    return _recordedSlotsFromDay(daySlots, excludeCalendar: true);
  }

  List<TemplateSlot> _recordedSlotsFromDay(
    List<TimeSlot> slotList, {
    bool excludeCalendar = false,
  }) {
    return ScheduleDayStore.encodeDay(slotList, excludeCalendar: excludeCalendar)
        .map((m) => TemplateSlot(
              index: parseLooseInt(m['i']) ?? 0,
              label: m['l'] as String? ?? '',
              categoryId: m['cid'] as String?,
              colorArgb: parseLooseInt(m['c']),
            ))
        .where((s) => s.label.isNotEmpty)
        .toList();
  }

  void _notify() {
    if (!effects.isAlive() || !effects.isInitialLoadFinished()) return;
    super.notifyListeners();
  }
}
