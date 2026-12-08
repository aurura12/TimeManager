import 'category.dart';
import 'deleted_event_relation.dart';
import 'schedule_template.dart';
import 'target.dart';
import 'time_slot.dart';

/// 备份文件解析后的完整快照。
///
/// 只描述「备份里有什么」，不含任何落盘或同步语义；
/// 应用这份快照由调用方（如 ScheduleBackupService）负责。
class ParsedBackup {
  const ParsedBackup({
    required this.exportedAt,
    required this.rawCategoryCount,
    required this.categories,
    required this.deletedRelations,
    required this.targets,
    required this.dailySlots,
    required this.templates,
    required this.ignoredCalendarImports,
    required this.pendingGiteeDates,
    required this.pendingGoogleDates,
    required this.pendingGiteeOwners,
  });

  final String? exportedAt;
  final int rawCategoryCount;
  final List<Category> categories;
  final List<DeletedEventRelation> deletedRelations;
  final List<Target> targets;
  final Map<String, List<TimeSlot>> dailySlots;
  final List<ScheduleTemplate> templates;
  final Map<String, Set<String>> ignoredCalendarImports;
  final Set<String> pendingGiteeDates;
  final Set<String> pendingGoogleDates;

  /// 待同步日期的身份归属（备份里可能没有，按"未知"处理）。
  final Map<String, Set<String>> pendingGiteeOwners;
}
