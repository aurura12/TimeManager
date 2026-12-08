import '../models/category_state.dart';
import '../models/schedule_template_state.dart';
import '../models/target_state.dart';
import 'schedule_save_writer.dart';

/// 保存开始时各域脏标记的拍平副本。
///
/// 写入是异步的，期间可能又产生新编辑；清理时只认这份快照，才不会把新编辑
/// 的脏标记一并抹掉。
class ScheduleSaveDirtySnapshot {
  const ScheduleSaveDirtySnapshot({
    required this.categories,
    required this.targets,
    required this.templates,
    required this.calendar,
    required this.sync,
    required this.expand,
    required this.allSlotsDirty,
    required this.slotDates,
    required this.slotsRevision,
  });

  final bool categories;
  final bool targets;
  final bool templates;
  final bool calendar;
  final bool sync;
  final bool expand;
  final bool allSlotsDirty;
  final Set<String> slotDates;
  final int slotsRevision;
}

/// 保存脏标记的唯一记账处：拍快照、按写入报告清标记。
///
/// 分类 / 目标 / 模板的脏标记归各自的状态类；时间块、日历导入、同步队列
/// 的标记原本散在 Provider 字段里，现在由这里统一持有。
class ScheduleSaveTracker {
  ScheduleSaveTracker({
    required CategoryState categories,
    required TargetState targets,
    required ScheduleTemplateState templates,
  })  : _categories = categories,
        _targets = targets,
        _templates = templates;

  final CategoryState _categories;
  final TargetState _targets;
  final ScheduleTemplateState _templates;

  /// 变化的日期 key。
  final Set<String> slotDates = {};

  /// 全量脏（分类改名传播等场景）。
  bool allSlotsDirty = false;
  bool calendarDirty = false;
  bool syncDirty = false;
  int slotsRevision = 0;

  bool get categoriesDirty => _categories.dirty;
  set categoriesDirty(bool value) => _categories.dirty = value;

  bool get targetsDirty => _targets.dirty;
  set targetsDirty(bool value) => _targets.dirty = value;

  bool get templatesDirty => _templates.dirty;
  set templatesDirty(bool value) => _templates.dirty = value;

  bool get expandDirty => _categories.expandDirty;
  set expandDirty(bool value) => _categories.expandDirty = value;

  ScheduleSaveDirtySnapshot capture() => ScheduleSaveDirtySnapshot(
        categories: categoriesDirty,
        targets: targetsDirty,
        templates: templatesDirty,
        calendar: calendarDirty,
        sync: syncDirty,
        expand: expandDirty,
        allSlotsDirty: allSlotsDirty,
        slotDates: Set<String>.from(slotDates),
        slotsRevision: slotsRevision,
      );

  /// 把写入报告应用回脏标记。
  ///
  /// [requestStillCurrent] 为 false 表示这次保存已经被更新的请求取代，所有
  /// 标记都必须保留；时间块还要求版本号没变，否则写入期间的新编辑会丢。
  void applyReport(
    ScheduleSaveReport report,
    ScheduleSaveDirtySnapshot snapshot, {
    required bool requestStillCurrent,
  }) {
    if (!requestStillCurrent) return;
    if (report.completedSection(ScheduleSaveSection.categories)) {
      categoriesDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.targets)) {
      targetsDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.templates)) {
      templatesDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.calendar)) {
      calendarDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.sync)) {
      syncDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.expand)) {
      expandDirty = false;
    }
    if (report.completedSection(ScheduleSaveSection.slots) &&
        slotsRevision == snapshot.slotsRevision) {
      if (snapshot.allSlotsDirty) {
        allSlotsDirty = false;
        slotDates.clear();
      } else {
        slotDates.removeAll(snapshot.slotDates);
      }
    }
  }
}
