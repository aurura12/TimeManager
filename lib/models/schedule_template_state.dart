import 'schedule_template.dart';
import 'time_slot.dart';

/// 模板格与已记录槽位在相同索引上内容是否一致。
///
/// 没记录、标签不同、或模板指定了分类/颜色但槽位对不上，都算不一致。
bool templateEntryMatchesSlot(TimeSlot slot, TemplateSlot entry) {
  if (!slot.recorded || slot.label != entry.label) return false;
  if (entry.categoryId != null &&
      entry.categoryId!.isNotEmpty &&
      slot.categoryId != entry.categoryId) {
    return false;
  }
  if (entry.colorArgb == null) return true;
  return slot.color?.toARGB32() == entry.colorArgb;
}

/// 日程模板的纯状态：列表 + 脏标记 + 版本号，以及模板自身的增删改与冲突判定。
///
/// 不 import Flutter、不依赖 TimeProvider：
/// - 落盘时机、notify、日程就绪判定仍由调用方负责；
/// - 「模板套用到当天槽位」属于日程域，不在这里（与复制昨天共用同一套写入逻辑）。
class ScheduleTemplateState {
  final List<ScheduleTemplate> templates = <ScheduleTemplate>[];
  bool dirty = false;
  int revision = 0;

  void markChanged() {
    dirty = true;
    revision++;
  }

  ScheduleTemplate? byId(String id) {
    final index = templates.indexWhere((template) => template.id == id);
    return index == -1 ? null : templates[index];
  }

  /// 从当天已记录槽位生成模板；名称为空或没有有效槽位时返回 null。
  ///
  /// [now] 只用于测试注入；生产走当前时间。
  ScheduleTemplate? addFromEntries({
    required String name,
    required List<TemplateSlot> entries,
    DateTime? now,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || entries.isEmpty) return null;
    final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final template = ScheduleTemplate(
      id: stamp.toString(),
      name: trimmed,
      slots: entries,
      createdAt: stamp,
    );
    templates.add(template);
    return template;
  }

  /// 重命名；空名或找不到模板时返回 false。
  bool rename(String id, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return false;
    final index = templates.indexWhere((template) => template.id == id);
    if (index == -1) return false;
    templates[index] = templates[index].copyWith(name: trimmed);
    return true;
  }

  /// 删除；返回是否真的删掉了。调用方负责标脏与落盘。
  bool remove(String id) {
    final before = templates.length;
    templates.removeWhere((template) => template.id == id);
    return templates.length != before;
  }

  /// 撤销删除：同 id 已被重建时拒绝（返回 false 表示撤销已失效）。
  bool restore(ScheduleTemplate template) {
    if (templates.any((existing) => existing.id == template.id)) return false;
    templates.add(template);
    return true;
  }

  /// 模板与当天已记录格在相同索引上内容不一致时视为冲突。
  bool conflictsWithDay(ScheduleTemplate template, List<TimeSlot> daySlots) {
    for (final entry in template.slots) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      final slot = daySlots[entry.index];
      if (!slot.recorded) continue;
      if (!templateEntryMatchesSlot(slot, entry)) return true;
    }
    return false;
  }
}
