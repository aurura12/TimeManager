import 'dart:convert';

import '../contracts/backup_actions.dart';
import '../models/backup_models.dart';
import '../models/category.dart';
import '../models/category_state.dart';
import '../models/deleted_event_relation.dart';
import '../models/parsed_backup.dart';
import '../models/pending_sync_state.dart';
import '../models/schedule_template_state.dart';
import '../models/target_state.dart';
import '../models/target_validation.dart';
import 'backup_codec.dart';
import 'schedule_day_store.dart';

/// 备份导出/导入需要的宿主回调。
///
/// 快照以不透明对象传递：服务只负责在出错时把它交还回滚，不关心里面存了什么。
class ScheduleBackupCallbacks {
  const ScheduleBackupCallbacks({
    required this.parse,
    required this.partitionArchivedLast,
    required this.invalidateCategoryCaches,
    required this.migrateCategoryIds,
    required this.markCategoriesChanged,
    required this.markCategoriesPending,
    required this.markTargetsDirty,
    required this.markAllSlotsDirty,
    required this.markTemplatesChanged,
    required this.markCalendarDirty,
    required this.markSyncDirty,
    required this.invalidateTargetStats,
    required this.clearSlotHistory,
    required this.save,
    required this.notify,
    required this.isDisposed,
    required this.waitForInitialLoad,
    required this.isMutationAllowed,
    required this.hasInitializationFailed,
    required this.mutationBlockedMessage,
    required this.hasPendingSaveWork,
    required this.captureSnapshot,
    required this.restoreSnapshot,
  });

  final ParsedBackup Function(String json) parse;
  final bool Function() partitionArchivedLast;
  final void Function() invalidateCategoryCaches;
  final void Function() migrateCategoryIds;
  final void Function() markCategoriesChanged;
  final void Function() markCategoriesPending;
  final void Function() markTargetsDirty;
  final void Function() markAllSlotsDirty;
  final void Function() markTemplatesChanged;
  final void Function() markCalendarDirty;
  final void Function() markSyncDirty;
  final void Function() invalidateTargetStats;
  final void Function() clearSlotHistory;
  final Future<bool> Function() save;
  final void Function() notify;
  final bool Function() isDisposed;
  final Future<void> Function() waitForInitialLoad;
  final bool Function() isMutationAllowed;
  final bool Function() hasInitializationFailed;
  final String? Function() mutationBlockedMessage;
  final bool Function() hasPendingSaveWork;
  final Future<Object> Function() captureSnapshot;
  final Future<void> Function(Object snapshot) restoreSnapshot;
}

/// 备份的导出、预览、解析与全量替换。
///
/// 直接读写注入的状态对象，通过回调请求宿主做标脏、落盘、通知和回滚；
/// 不认识 TimeProvider，也不触碰身份、同步队列之外的编排。
class ScheduleBackupService implements BackupActions {
  ScheduleBackupService({
    required this.days,
    required this.categories,
    required this.targets,
    required this.templates,
    required this.deletedRelations,
    required this.ignoredCalendarImports,
    required this.pending,
    required this.pendingGiteeOwners,
    required this.callbacks,
  });

  final ScheduleDayStore days;
  final CategoryState categories;
  final TargetState targets;
  final ScheduleTemplateState templates;
  final List<DeletedEventRelation> deletedRelations;
  final Map<String, Set<String>> ignoredCalendarImports;
  final PendingSyncState pending;
  final Map<String, Set<String>> pendingGiteeOwners;
  final ScheduleBackupCallbacks callbacks;

  Map<String, dynamic> buildBackupMap() {
    final slotsJson = <String, dynamic>{};
    days.forEach((dateKey, daySlots) {
      final recorded = ScheduleDayStore.encodeDay(daySlots);
      if (recorded.isNotEmpty) {
        slotsJson[dateKey] = recorded;
      }
    });

    final ignoredJson = <String, dynamic>{};
    ignoredCalendarImports.forEach((dateKey, ids) {
      if (ids.isNotEmpty) {
        ignoredJson[dateKey] = ids.toList();
      }
    });

    return {
      'version': backupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'categories': categories.categories
          .map((c) => {
                'id': c.id,
                'name': c.name,
                'color': c.color.toARGB32(),
                'subCategories': c.subCategories,
                'hiddenSubCategories': c.hiddenSubCategories,
                'updatedAt': c.updatedAt,
              })
          .toList(),
      'deletedRelations':
          deletedRelations.map((relation) => relation.toJson()).toList(),
      'targets': targets.targets.map((t) => t.toJson()).toList(),
      'dailySlots': slotsJson,
      'scheduleTemplates': templates.templates.map((t) => t.toJson()).toList(),
      'ignoredCalendarImports': ignoredJson,
      'pendingSyncDates': pending.allDates.toList(),
      'pendingGiteeSyncDates': pending.giteeDates.toList(),
      'pendingGoogleSyncDates': pending.googleDates.toList(),
      // 待同步日期的身份归属：不带出去的话，恢复备份后这些日期会变成
      // "归属未知"，后台自动补推会永久跳过它们。
      'pendingGiteeSyncOwners': {
        for (final entry in pendingGiteeOwners.entries)
          entry.key: entry.value.toList()..sort(),
      },
    };
  }

  @override
  String exportBackupJson() =>
      const JsonEncoder.withIndent('  ').convert(buildBackupMap());

  @override
  BackupPreview? previewBackupJson(String jsonStr) {
    try {
      final backup = callbacks.parse(jsonStr);
      return BackupPreview(
        exportedAt: backup.exportedAt,
        dayCount: backup.dailySlots.length,
        targetCount: backup.targets.length,
        categoryCount: backup.rawCategoryCount,
        templateCount: backup.templates.length,
      );
    } catch (_) {
      return null;
    }
  }

  /// 全量替换内存状态；不触发标脏、落盘或通知，由导入流程统一处理。
  void applyParsedBackup(ParsedBackup backup) {
    categories.categories = List<Category>.from(backup.categories);
    callbacks.partitionArchivedLast();
    callbacks.invalidateCategoryCaches();
    deletedRelations
      ..clear()
      ..addAll(backup.deletedRelations);
    targets.targets
      ..clear()
      ..addAll(TargetValidation.normalizeAll(backup.targets));
    days.replaceAll(backup.dailySlots);
    templates.templates
      ..clear()
      ..addAll(backup.templates);
    ignoredCalendarImports
      ..clear()
      ..addAll(backup.ignoredCalendarImports);
    pending.replace(
      giteeDates: backup.pendingGiteeDates,
      googleDates: backup.pendingGoogleDates,
    );
    // 恢复备份里的身份归属，只认仍在待同步队列里的日期。
    // 旧备份没有这个字段时为空 → 按"未知"处理，不参与自动补推（fail-closed）。
    pendingGiteeOwners
      ..clear()
      ..addEntries(
        backup.pendingGiteeOwners.entries.where(
          (entry) => pending.giteeDates.contains(entry.key),
        ),
      );
  }

  @override
  Future<void> importBackupJson(String jsonStr) async {
    await callbacks.waitForInitialLoad();
    final parsed = callbacks.parse(jsonStr);
    if (!callbacks.isMutationAllowed()) {
      // 初始化失败或宿主已销毁时保持公开编辑 API 的 no-op 语义；
      // 初始化错误已经通过全局错误状态暴露，不能再让后台调用抛出未处理异常。
      if (callbacks.hasInitializationFailed() || callbacks.isDisposed()) return;
      throw StateError(
        callbacks.mutationBlockedMessage() ?? '当前状态不允许导入备份',
      );
    }
    if (callbacks.hasPendingSaveWork() && !(await callbacks.save())) {
      throw StateError('导入前保存本地编辑失败，已保留原有数据');
    }
    final snapshot = await callbacks.captureSnapshot();
    try {
      applyParsedBackup(parsed);
      // Legacy backups can contain empty category IDs. Run the existing
      // migration against the temporary replacement without starting a second
      // asynchronous save; the import save below is the single commit point.
      callbacks.migrateCategoryIds();

      // 导入是全量操作，设置所有脏标记。
      callbacks.markCategoriesChanged();
      callbacks.markCategoriesPending();
      callbacks.markTargetsDirty();
      callbacks.markAllSlotsDirty();
      callbacks.markTemplatesChanged();
      callbacks.markCalendarDirty();
      callbacks.markSyncDirty();
      callbacks.invalidateTargetStats();
      if (!(await callbacks.save())) {
        throw StateError('备份导入保存失败，已保留原有数据');
      }
      // 备份替换的是整份数据，旧历史不能在导入后复活上一份时间块。
      callbacks.clearSlotHistory();
      if (!callbacks.isDisposed()) callbacks.notify();
    } catch (_) {
      await callbacks.restoreSnapshot(snapshot);
      if (!callbacks.isDisposed()) callbacks.notify();
      rethrow;
    }
  }
}
