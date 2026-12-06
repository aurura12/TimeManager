import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' hide Category;
import '../models/time_slot.dart'; // 确保导入了模型
import '../models/time_slot_resize.dart';
import '../models/category.dart';
import 'dart:convert';
import '../services/google_calendar_service.dart';
import '../models/feishu_calendar_models.dart';
import '../services/feishu_calendar_log.dart';
import '../services/feishu_calendar_sync_service.dart';
import '../services/feishu_credentials_store.dart';
import '../services/feishu_oauth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import '../models/target.dart';
import '../models/target_progress.dart';
import '../services/target_progress_calculator.dart';
import '../models/schedule_template.dart';
import '../models/calendar_block.dart';
import '../models/search_result.dart';
import '../models/voice_schedule_draft.dart';
import '../models/pending_sync_state.dart';
import '../models/schedule_sync_progress.dart';
import '../models/sync_center_state.dart';
import '../models/deleted_event_relation.dart';
import '../services/home_widget_service.dart';
import '../utils/platform_features.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_gitee_service.dart';
import '../services/schedule_overwrite.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_manifest_store.dart';
import '../services/schedule_json_codec.dart';
import '../services/category_document_merge.dart';
import '../services/category_sync_dependencies.dart';
import '../services/target_document_merge.dart';
import '../services/target_sync_dependencies.dart';
import '../services/voice_schedule_slot_planner.dart';
import '../services/pending_google_day_sync.dart';
import '../services/calendar_slot_refresh.dart';
import '../services/app_log_service.dart';
import '../models/diary_kind.dart';
import '../models/google_calendar_user.dart';
import '../services/app_user_identity_store.dart';
import '../services/app_identity_service.dart';
import '../services/sync_status_coordinator.dart';
import 'target_stats_cache.dart';
import '../utils/schedule_view_dates.dart';
import '../utils/local_day_range.dart';
import '../utils/calendar_time_range.dart';
import '../utils/time_block_resize.dart';

import '../theme/app_semantic_colors.dart';

enum TimePointStatus { onTime, late, notDone }

typedef DailyStatistics = ({double hours, int count});
typedef _EventStatisticsKey = ({String label, String? categoryId});
typedef _EventAttribution = ({
  Category? category,
  DeletedEventRelation? deleted
});

/// 按父事件 ID 优先解析历史记录；只有旧数据缺少可识别的 ID 时才按名称兜底。
class _EventAttributionIndex {
  _EventAttributionIndex(
      List<Category> categories, List<DeletedEventRelation> relations) {
    for (final category in categories) {
      categoriesById[category.id] = category;
      if (category.name == TimeProvider.temporaryCategoryName) continue;
      for (final label in {
        category.name,
        ...category.subCategories,
        ...category.hiddenSubCategories,
      }) {
        categoriesByLabel.putIfAbsent(label, () => []).add(category);
      }
    }
    for (final relation in relations) {
      deletedByIdentity[(relation.categoryId, relation.eventName)] = relation;
      deletedByLabel.putIfAbsent(relation.eventName, () => []).add(relation);
    }
  }

  final categoriesById = <String, Category>{};
  final categoriesByLabel = <String, List<Category>>{};
  final deletedByIdentity = <(String, String), DeletedEventRelation>{};
  final deletedByLabel = <String, List<DeletedEventRelation>>{};

  _EventAttribution resolve(String label, String? categoryId) {
    const temporary = (category: null, deleted: null);
    if (label == TimeProvider.temporaryCategoryName ||
        label == TimeProvider.deletedCategoryName) {
      return temporary;
    }
    final category = categoryId == null ? null : categoriesById[categoryId];
    if (category != null) {
      if (category.name == TimeProvider.temporaryCategoryName) return temporary;
      if (category.name == label ||
          category.subCategories.contains(label) ||
          category.hiddenSubCategories.contains(label)) {
        return (category: category, deleted: null);
      }
      final deleted = deletedByIdentity[(category.id, label)];
      if (deleted != null) return (category: null, deleted: deleted);
      // 新设备没有本机删除关系时，匹配到稳定父 ID 但不再属于该父事件的
      // 旧标签，仍保留为已删除子事件；不需要把本机关系写入远端文档。
      return (
        category: null,
        deleted: DeletedEventRelation(
          categoryId: category.id,
          parentName: category.name,
          eventName: label,
          isParentEvent: false,
          deletedAt: category.updatedAt > 0 ? category.updatedAt : 1,
        ),
      );
    }
    if (categoryId != null && categoryId.isNotEmpty) {
      final deleted = deletedByIdentity[(categoryId, label)];
      if (deleted != null) return (category: null, deleted: deleted);
    }
    // 兼容没有可识别父 ID 的旧记录；有歧义时不猜测归属。
    final liveMatches = categoriesByLabel[label] ?? const <Category>[];
    final deletedMatches =
        deletedByLabel[label] ?? const <DeletedEventRelation>[];
    if (liveMatches.length == 1 && deletedMatches.isEmpty) {
      return (category: liveMatches.single, deleted: null);
    }
    if (liveMatches.isEmpty && deletedMatches.length == 1) {
      return (category: null, deleted: deletedMatches.single);
    }
    return temporary;
  }
}

class BackupPreview {
  final String? exportedAt;
  final int dayCount;
  final int targetCount;
  final int categoryCount;
  final int templateCount;

  const BackupPreview({
    this.exportedAt,
    required this.dayCount,
    required this.targetCount,
    required this.categoryCount,
    required this.templateCount,
  });
}

class _ScheduleCheckDateResult {
  const _ScheduleCheckDateResult({
    this.error,
    this.pendingKind,
    this.remoteAuthoritativeEntries,
    this.remoteSha,
  });

  final String? error;
  final String? pendingKind;
  final List<Map<String, dynamic>>? remoteAuthoritativeEntries;
  final String? remoteSha;

  bool get isSuccess => error == null && pendingKind == null;
}

class _ParsedBackup {
  const _ParsedBackup({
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

/// Import is a full replacement, so keep enough state to restore both memory
/// and the identity-scoped preferences if the final persistence step fails.
class _BackupImportSnapshot {
  _BackupImportSnapshot({
    required this.categories,
    required this.deletedRelations,
    required this.targets,
    required this.dailySlots,
    required this.templates,
    required this.ignoredCalendarImports,
    required this.pendingGiteeDates,
    required this.pendingGoogleDates,
    required this.pendingGiteeOwners,
    required this.categoriesDirty,
    required this.categoriesRevision,
    required this.targetsDirty,
    required this.targetsDocUpdatedAt,
    required this.targetsGiteePending,
    required this.templatesRevision,
    required this.slotsRevision,
    required this.slotsDirty,
    required this.allSlotsDirty,
    required this.templatesDirty,
    required this.calendarDirty,
    required this.syncDirty,
    required this.categoryExpandDirty,
    required this.statsCache,
    required this.statsCacheKey,
    required this.dailyStatsCache,
    required this.dailyStatsCacheKey,
    required this.occurrenceCache,
    required this.occurrenceCacheKey,
    required this.categoriesUserCode,
    required this.targetsUserCode,
    required this.hadCategoriesGiteeTimer,
    required this.hadTargetsGiteeTimer,
    required this.persistedPreferences,
  });

  final List<Category> categories;
  final List<DeletedEventRelation> deletedRelations;
  final List<Target> targets;
  final Map<String, List<TimeSlot>> dailySlots;
  final List<ScheduleTemplate> templates;
  final Map<String, Set<String>> ignoredCalendarImports;
  final Set<String> pendingGiteeDates;
  final Set<String> pendingGoogleDates;
  final Map<String, Set<String>> pendingGiteeOwners;
  final bool categoriesDirty;
  final int categoriesRevision;
  final bool targetsDirty;
  final int targetsDocUpdatedAt;
  final bool targetsGiteePending;
  final int templatesRevision;
  final int slotsRevision;
  final Set<String> slotsDirty;
  final bool allSlotsDirty;
  final bool templatesDirty;
  final bool calendarDirty;
  final bool syncDirty;
  final bool categoryExpandDirty;
  final Map<String, double>? statsCache;
  final String? statsCacheKey;
  final List<DailyStatistics>? dailyStatsCache;
  final String? dailyStatsCacheKey;
  final Map<String, int>? occurrenceCache;
  final String? occurrenceCacheKey;
  final String categoriesUserCode;
  final String targetsUserCode;
  final bool hadCategoriesGiteeTimer;
  final bool hadTargetsGiteeTimer;
  final Map<String, Object?> persistedPreferences;

  static Future<_BackupImportSnapshot> capture(TimeProvider provider) async {
    final prefs = await SharedPreferences.getInstance();
    final preferenceKeys = TimeProvider._identityScopedPreferenceBases
        .map(provider._identityDataKey)
        .toSet();
    final persistedPreferences = <String, Object?>{
      for (final key in preferenceKeys) key: prefs.get(key),
    };

    TimeSlot cloneSlot(TimeSlot slot) => TimeSlot(
          hour: slot.hour,
          minute10: slot.minute10,
          recorded: slot.recorded,
          label: slot.label,
          categoryId: slot.categoryId,
          color: slot.color,
          isFromCalendar: slot.isFromCalendar,
          calendarEventId: slot.calendarEventId,
          modifiedAt: slot.modifiedAt,
          deletedAt: slot.deletedAt,
        );

    final categories = provider._categories
        .map(
          (category) => category.copyWith(
            subCategories: List<String>.from(category.subCategories),
            hiddenSubCategories:
                List<String>.from(category.hiddenSubCategories),
          ),
        )
        .toList();
    final dailySlots = <String, List<TimeSlot>>{
      for (final entry in provider._dailySlots.entries)
        entry.key: entry.value.map(cloneSlot).toList(),
    };
    final templates = provider._templates
        .map(
          (template) => template.copyWith(
            slots: template.slots
                .map(
                  (slot) => TemplateSlot(
                    index: slot.index,
                    label: slot.label,
                    categoryId: slot.categoryId,
                    colorArgb: slot.colorArgb,
                  ),
                )
                .toList(),
          ),
        )
        .toList();

    return _BackupImportSnapshot(
      categories: categories,
      deletedRelations: List<DeletedEventRelation>.from(
        provider._deletedRelations,
      ),
      targets: List<Target>.from(provider._targets),
      dailySlots: dailySlots,
      templates: templates,
      ignoredCalendarImports: {
        for (final entry in provider._ignoredCalendarImports.entries)
          entry.key: Set<String>.from(entry.value),
      },
      pendingGiteeDates: Set<String>.from(provider.pendingGiteeSyncDates),
      pendingGoogleDates: Set<String>.from(provider.pendingGoogleSyncDates),
      pendingGiteeOwners: {
        for (final entry in provider._pendingGiteeOwnerByDate.entries)
          entry.key: Set<String>.from(entry.value),
      },
      categoriesDirty: provider._categoriesDirty,
      categoriesRevision: provider._categoriesRevision,
      targetsDirty: provider._targetsDirty,
      targetsDocUpdatedAt: provider._targetsDocUpdatedAt,
      targetsGiteePending: provider._targetsGiteePending,
      templatesRevision: provider._templatesRevision,
      slotsRevision: provider._slotsRevision,
      slotsDirty: Set<String>.from(provider._slotsDirty),
      allSlotsDirty: provider._allSlotsDirty,
      templatesDirty: provider._templatesDirty,
      calendarDirty: provider._calendarDirty,
      syncDirty: provider._syncDirty,
      categoryExpandDirty: provider._categoryExpandDirty,
      statsCache: provider._statsCache == null
          ? null
          : Map<String, double>.from(provider._statsCache!),
      statsCacheKey: provider._statsCacheKey,
      dailyStatsCache: provider._dailyStatsCache,
      dailyStatsCacheKey: provider._dailyStatsCacheKey,
      occurrenceCache: provider._occurrenceCache == null
          ? null
          : Map<String, int>.from(provider._occurrenceCache!),
      occurrenceCacheKey: provider._occurrenceCacheKey,
      categoriesUserCode: provider._categoriesUserCode,
      targetsUserCode: provider._targetsUserCode,
      hadCategoriesGiteeTimer: provider._categoriesGiteeTimer != null,
      hadTargetsGiteeTimer: provider._targetsGiteeTimer != null,
      persistedPreferences: persistedPreferences,
    );
  }

  Future<void> restore(TimeProvider provider) async {
    provider._categoriesGiteeTimer?.cancel();
    provider._categoriesGiteeTimer = null;
    provider._targetsGiteeTimer?.cancel();
    provider._targetsGiteeTimer = null;

    provider._categories = List<Category>.from(categories);
    provider._deletedRelations
      ..clear()
      ..addAll(deletedRelations);
    provider._targets
      ..clear()
      ..addAll(targets);
    provider._dailySlots
      ..clear()
      ..addAll(dailySlots);
    provider._templates
      ..clear()
      ..addAll(templates);
    provider._ignoredCalendarImports
      ..clear()
      ..addAll(ignoredCalendarImports);
    provider._pendingSyncState.replace(
      giteeDates: pendingGiteeDates,
      googleDates: pendingGoogleDates,
    );
    provider._pendingGiteeOwnerByDate
      ..clear()
      ..addAll({
        for (final entry in pendingGiteeOwners.entries)
          entry.key: Set<String>.from(entry.value),
      });
    provider._categoriesDirty = categoriesDirty;
    provider._categoriesRevision = categoriesRevision;
    provider._targetsDirty = targetsDirty;
    provider._targetsDocUpdatedAt = targetsDocUpdatedAt;
    provider._targetsGiteePending = targetsGiteePending;
    provider._templatesRevision = templatesRevision;
    provider._slotsRevision = slotsRevision;
    provider._slotsDirty
      ..clear()
      ..addAll(slotsDirty);
    provider._allSlotsDirty = allSlotsDirty;
    provider._templatesDirty = templatesDirty;
    provider._calendarDirty = calendarDirty;
    provider._syncDirty = syncDirty;
    provider._categoryExpandDirty = categoryExpandDirty;
    provider._statsCache =
        statsCache == null ? null : Map<String, double>.from(statsCache!);
    provider._statsCacheKey = statsCacheKey;
    // 分类归属缓存可能在导入期间被重建；回滚后必须按恢复的数据重算。
    provider._eventStatsCache = null;
    provider._eventStatsCacheKey = null;
    provider._dailyStatsCache = dailyStatsCache;
    provider._dailyStatsCacheKey = dailyStatsCacheKey;
    provider._occurrenceCache = occurrenceCache == null
        ? null
        : Map<String, int>.from(occurrenceCache!);
    provider._occurrenceCacheKey = occurrenceCacheKey;
    provider._categoriesUserCode = categoriesUserCode;
    provider._targetsUserCode = targetsUserCode;
    provider._invalidateLabelCategoryIdCache();

    if (hadCategoriesGiteeTimer) provider._markCategoriesGiteePending();
    if (hadTargetsGiteeTimer) provider._markTargetsGiteePending();

    final prefs = await SharedPreferences.getInstance();
    for (final entry in persistedPreferences.entries) {
      final value = entry.value;
      bool restored;
      if (value == null) {
        restored = await prefs.remove(entry.key);
      } else if (value is String) {
        restored = await prefs.setString(entry.key, value);
      } else if (value is bool) {
        restored = await prefs.setBool(entry.key, value);
      } else if (value is int) {
        restored = await prefs.setInt(entry.key, value);
      } else if (value is double) {
        restored = await prefs.setDouble(entry.key, value);
      } else if (value is List<String>) {
        restored = await prefs.setStringList(entry.key, value);
      } else {
        restored = false;
      }
      if (!restored) {
        provider._recordAppError(
          '备份导入回滚偏好设置失败（${entry.key}）',
          StateError('SharedPreferences rollback failed'),
          StackTrace.current,
        );
      }
    }
  }
}

/// 目标删除的撤销快照：目标本体 + 删除前在列表中的位置。
///
/// 目标顺序由用户手工拖动决定，撤销必须原位放回，不能追到末尾。
class DeletedTargetSnapshot {
  final Target target;
  final int previousIndex;

  const DeletedTargetSnapshot({
    required this.target,
    required this.previousIndex,
  });
}

/// 分类删除的撤销快照：保留分类本体、原位置、被级联删除的目标，以及
/// 删除前该分类已有的「已删除事件关系」，供提示条撤销时恢复
/// （见 [TimeProvider.undoDeleteCategory]）。
class DeletedCategorySnapshot {
  final Category category;
  final int previousIndex;
  final List<DeletedTargetSnapshot> cascadeDeletedTargets;

  /// 删除前就存在的删除关系（例如之前单独删过某个子事件）。删除分类时
  /// 会把这些关系覆盖成新的 deletedAt，撤销要把它们原样放回去，否则
  /// 统计口径会把那些早就删掉的子事件重新算成存活。
  final List<DeletedEventRelation> previousDeletedRelations;

  const DeletedCategorySnapshot({
    required this.category,
    required this.previousIndex,
    required this.cascadeDeletedTargets,
    required this.previousDeletedRelations,
  });
}

enum CategoryMutationStatus { success, validationError, blocked, invalidIndex }

/// 分类新增/编辑的明确结果。
///
/// `addCategory` / `updateCategory` 继续保留 bool 返回值供旧调用方使用；
/// 新调用方应使用带 Result 后缀的方法，以区分输入错误、状态阻塞和非法索引。
class CategoryMutationResult {
  final CategoryMutationStatus status;
  final String? error;

  const CategoryMutationResult._(this.status, this.error);

  const CategoryMutationResult.success()
      : this._(CategoryMutationStatus.success, null);

  const CategoryMutationResult.validationError(String message)
      : this._(CategoryMutationStatus.validationError, message);

  const CategoryMutationResult.blocked(String message)
      : this._(CategoryMutationStatus.blocked, message);

  const CategoryMutationResult.invalidIndex(String message)
      : this._(CategoryMutationStatus.invalidIndex, message);

  bool get isSuccess => status == CategoryMutationStatus.success;
}

typedef EventHistoryItem = ({
  String range,
  String label,
  String? parentName,
  bool isParentEvent,
});

/// An immutable full replacement used by the serialized save queue.
/// It keeps an overwrite candidate invisible to listeners until the save and
/// its final identity/revision guard both succeed.
class _ScheduleSaveSnapshot {
  const _ScheduleSaveSnapshot({
    required this.dailySlots,
    required this.giteePendingDates,
    required this.googlePendingDates,
    required this.isStillValid,
  });

  final Map<String, List<TimeSlot>> dailySlots;
  final Set<String> giteePendingDates;
  final Set<String> googlePendingDates;
  final bool Function() isStillValid;
}

enum _ScheduleSaveMode { normal, remoteViewTransition }

/// 远程视图（查看对方日程）的单日缓存条目。
///
/// [entries] 是校验过的远端槽位 entries（`parseScheduleContent(...).slots`），
/// 刻意只缓存远端原始条目、不缓存合并结果，避免把本地数据烘焙进「对方缓存」。
class _RemoteViewCacheEntry {
  const _RemoteViewCacheEntry({required this.entries, required this.fetchedAt});

  final List<Map<String, dynamic>> entries;
  final DateTime fetchedAt;
}

class _SchedulePreferencesSnapshot {
  const _SchedulePreferencesSnapshot(this.values);

  final Map<String, Object?> values;

  Map<String, dynamic> toJournalMap() => {
        for (final entry in values.entries)
          entry.key: {
            'present': entry.value != null,
            if (entry.value != null) 'value': entry.value,
          },
      };

  static _SchedulePreferencesSnapshot? fromJournalMap(dynamic raw) {
    try {
      if (raw is! Map) return null;
      final values = <String, Object?>{};
      for (final rawEntry in raw.entries) {
        final key = rawEntry.key;
        final entry = rawEntry.value;
        if (key is! String) return null;
        if (entry is! Map || entry['present'] is! bool) return null;
        final present = entry['present'] as bool;
        final value = entry['value'];
        if (present && value is! String && value is! List) return null;
        if (value is List && !value.every((item) => item is String)) {
          return null;
        }
        values[key] = present
            ? (value is List ? List<Object?>.from(value) : value)
            : null;
      }
      return _SchedulePreferencesSnapshot(values);
    } catch (_) {
      return null;
    }
  }
}

class _ScheduleOverwriteJournal {
  const _ScheduleOverwriteJournal({
    required this.phase,
    required this.before,
    required this.after,
  });

  static const prepared = 'prepared';
  static const committed = 'committed';

  final String phase;
  final _SchedulePreferencesSnapshot before;
  final _SchedulePreferencesSnapshot after;

  String encode() => jsonEncode({
        'version': 2,
        'phase': phase,
        'before': before.toJournalMap(),
        'after': after.toJournalMap(),
      });

  _ScheduleOverwriteJournal withPhase(String nextPhase) {
    return _ScheduleOverwriteJournal(
      phase: nextPhase,
      before: before,
      after: after,
    );
  }

  static _ScheduleOverwriteJournal? fromEncoded(String encoded) {
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return null;
      final phase = decoded['phase'];
      if (phase is String &&
          (phase == prepared || phase == committed) &&
          decoded.containsKey('before') &&
          decoded.containsKey('after')) {
        final before = _SchedulePreferencesSnapshot.fromJournalMap(
          decoded['before'],
        );
        final after = _SchedulePreferencesSnapshot.fromJournalMap(
          decoded['after'],
        );
        if (before == null || after == null) return null;
        return _ScheduleOverwriteJournal(
          phase: phase,
          before: before,
          after: after,
        );
      }

      // d240b77 wrote only the old values at the root. Treat such a log as a
      // prepared transaction so an upgrade still rolls back safely.
      final legacy = _SchedulePreferencesSnapshot.fromJournalMap(decoded);
      if (legacy == null) return null;
      return _ScheduleOverwriteJournal(
        phase: prepared,
        before: legacy,
        after: legacy,
      );
    } catch (_) {
      return null;
    }
  }
}

class TimeProvider with ChangeNotifier {
  static const int backupVersion = 2;

  /// Upper bounds for user-selected backup files and decoded collections.
  /// They are deliberately generous compared with normal exports while
  /// preventing malformed input from consuming unbounded memory/CPU.
  static const int maxBackupFileBytes = 16 * 1024 * 1024;
  static const int maxBackupStringLength = 4096;
  static const int maxBackupNestingDepth = 12;
  static const int maxBackupCollectionEntries = 100000;
  static const int maxBackupEntityCount = 10000;
  static const int maxBackupDays = 100000;
  static const int maxBackupSlotsPerDay = 144;
  static const int maxBackupTotalSlotEntries = 500000;
  static const Color calendarImportColor = AppSemanticColors.calendarImport;
  static const String _scheduleOverwriteJournalKey =
      'schedule_overwrite_transaction_journal';

  /// 临时事件保留名：首页"临时"按钮分类，也是父事件视图中无归属事件的聚合项名称
  static const String temporaryCategoryName = '临时';

  /// 已删除事件的聚合展示名，禁止作为真实分类或子事件名
  static const String deletedCategoryName = '已删除';

  static bool isReservedCategoryLabel(String label) {
    final normalized = label.trim();
    return normalized == temporaryCategoryName ||
        normalized == deletedCategoryName;
  }

  Timer? _debounceTimer;
  Timer? _localSaveTimer;
  final Duration _localSaveDebounce;
  Future<bool>? _ongoingSave;
  int _saveRequestRevision = 0;
  bool _isDisposed = false;

  DateTime _currentDate = DateTime.now();

  /// 上次确认过的“今天”。用于跨日时判断用户是否还停留在今天。
  /// 必须在构造函数第一时刻赋值：它是「跨日基线」，不能等第一次用到时
  /// 才从可能已经被用户改过的 [_currentDate] 推导。
  late DateTime _lastKnownToday;
  bool _isSyncing = false; // 添加同步锁标志，防止并发同步导致重复
  final Duration _scheduleGiteeDebounce;

  /// 前台日程自动刷新间隔。null 表示关闭（测试默认关闭，生产在 main.dart 显式开启）。
  final Duration? _scheduleAutoRefreshInterval;
  final Duration _googleCalendarDebounce;
  final Duration _feishuCalendarDebounce;
  final Duration _feishuRetryDelay;
  final FeishuCalendarSyncService _feishuSyncService;
  final bool? _identityModePlatformOverride;
  final bool? _googleCalendarSyncPlatformOverride;
  final bool? _googleCalendarSignedInOverride;
  final ScheduleSyncDependencies _scheduleSyncDependencies;
  final TargetSyncDependencies _targetSyncDependencies;
  final AppLogService _appLogService;
  final SyncStatusCoordinator? _statusCoordinator;
  final Future<bool> Function()? _saveDataOverride;

  /// 日程落盘后的提交回调（时间块提醒据此重排），不反向依赖提醒服务。
  final void Function()? _onScheduleCommitted;
  final void Function(String key)? _scheduleSnapshotWriteObserver;
  final void Function(String phase)? _scheduleSnapshotJournalPhaseObserver;
  final Future<bool> Function()? _scheduleSnapshotJournalRemoveOverride;
  String? _lastScheduleOverwriteFailure;
  String? get lastScheduleOverwriteFailure => _lastScheduleOverwriteFailure;
  bool _scheduleOverwriteJournalCleanupPending = false;
  // Cleanup is the one phase where the committed snapshot must not be
  // followed by an identity or revision change. Public mutations reject for
  // the whole overwrite transaction; journal removal remains cleanup-only.
  bool _scheduleOverwriteCleanupInProgress = false;
  bool _scheduleIdentityMutationInProgress = false;
  bool _deferredScheduleSaveRequested = false;
  int _googleSyncGeneration = 0;

  /// 由同步中心发起的模块同步由控制器统一上报结果；用集合记录具体模块，
  /// 避免一个模块的中心同步屏蔽另一个模块的页面/后台上报。
  final Set<SyncModule> _centerOwnedReportingModules = {};

  /// 日程/分类/目标当前同步身份对应的状态上下文。切换身份后新的同步会
  /// 写到新身份的状态键上，不会覆盖另一个身份的同步时间。
  String get _scheduleSyncScope =>
      _hasSelectedScheduleUser ? _scheduleUser.code : 'unbound';

  String get _googleSyncScope => AppIdentityService.googleUser?.id ?? 'none';

  int get _pendingScheduleUploadCount => <String>{
        ..._pendingScheduleGiteeDateKeys,
        ...pendingGiteeSyncDates,
      }.length;

  void _reportSyncBegin(
    SyncModule module, {
    String? message,
    String? scope,
    String source = 'App 内同步',
  }) {
    if (_centerOwnedReportingModules.contains(module)) return;
    _statusCoordinator?.begin(
      module,
      message: message,
      scope: scope,
      source: source,
    );
  }

  void _reportSyncResult(
    SyncModule module,
    SyncOperationResult result, {
    String? scope,
    String source = 'App 内同步',
  }) {
    if (_centerOwnedReportingModules.contains(module)) return;
    _statusCoordinator?.report(module, result, scope: scope, source: source);
  }

  /// 本地修改后立即标记待上传，让同步中心无需等待下一次同步。
  void _reportSyncPending(
    SyncModule module, {
    required int uploadCount,
    String? message,
    String source = 'App 内同步',
  }) {
    _statusCoordinator?.markPending(
      module,
      uploadCount: uploadCount,
      message: message,
      source: source,
      scope: _scheduleSyncScope,
    );
  }

  void _recordAppError(
    String message,
    Object error, [
    StackTrace? stackTrace,
  ]) {
    _appLogService.error(
      message,
      source: 'time_provider',
      error: error,
      stackTrace: stackTrace,
    );
  }

  bool get _isSchedulePersistenceBlocked =>
      !_isInitialLoadFinished ||
      _initializationFailed ||
      _isDisposed ||
      (_usesMobileIdentityFlow && _localIdentityCode == null) ||
      _scheduleOverwriteJournalCleanupPending ||
      _scheduleOverwriteCleanupInProgress ||
      _remoteViewTransitionInProgress ||
      _remoteViewEnabled;

  bool get _isScheduleReady =>
      _isInitialLoadFinished && !_initializationFailed && !_isDisposed;

  bool get _isScheduleIdentityReady =>
      _isScheduleReady && _scheduleUserLoadFinished;

  String? _scheduleMutationBlockedMessage() {
    if (!_isScheduleReady) return '日程尚未准备完成，请稍后重试';
    if (_scheduleIdentityMutationInProgress ||
        _scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return _scheduleOverwriteJournalCleanupPending
          ? '覆盖日程清理未完成，修改已忽略'
          : _remoteViewTransitionInProgress
              ? '远程视图切换进行中，修改已忽略'
              : _remoteViewEnabled
                  ? '远程视图只读，修改已忽略'
                  : '覆盖拉取进行中，修改已忽略';
    }
    if (_usesMobileIdentityFlow && !_hasSelectedScheduleUser) return '请先选择身份';
    return null;
  }

  /// 当前是否禁止编辑日程；null 表示可编辑。
  ///
  /// 只读判断给界面用（禁用入口 + 说明原因），不做副作用；
  /// 真正写入前仍由 [assignCategoryToSlots] 内部再校验一次。
  String? get scheduleEditBlockedReason => _scheduleMutationBlockedMessage();

  bool _allowScheduleMutation() {
    final message = _scheduleMutationBlockedMessage();
    if (message == null) return true;
    if (_isScheduleReady) _addScheduleSyncStatus(message);
    return false;
  }

  bool _allowScheduleIdentityMutation() {
    // The overwrite owns the selected namespace for its whole transaction.
    // Do not let an identity request mutate memory first and then race the
    // snapshot writes, publication, or journal cleanup.
    if (!_isScheduleIdentityReady || _scheduleIdentityMutationInProgress) {
      return false;
    }
    if (_scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _scheduleOverwriteJournalCleanupPending) {
      _addScheduleSyncStatus(
        _scheduleOverwriteJournalCleanupPending
            ? '覆盖日程清理未完成，身份切换已忽略'
            : '覆盖拉取进行中，身份切换已忽略',
      );
      return false;
    }
    if (_usesMobileIdentityFlow && !_hasSelectedScheduleUser) return true;
    return _allowScheduleMutation();
  }

  bool _canContinueScheduleSync(
    String selectedUserCode, {
    bool allowRemoteViewTransition = false,
  }) {
    return _isScheduleIdentityReady &&
        !_initializationFailed &&
        !_isDisposed &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_scheduleOverwriteInProgress &&
        !_scheduleIdentityMutationInProgress &&
        (allowRemoteViewTransition ||
            (!_remoteViewTransitionInProgress && !_remoteViewEnabled)) &&
        _hasSelectedScheduleUser &&
        _scheduleUser.code == selectedUserCode;
  }

  bool _allowScheduleNavigation() {
    return _isScheduleReady &&
        !_scheduleIdentityMutationInProgress &&
        !_scheduleOverwriteInProgress &&
        !_scheduleOverwriteCleanupInProgress &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_remoteViewTransitionInProgress;
  }

  bool get _hasScheduleSyncInFlight =>
      _scheduleGiteeSyncing ||
      _scheduleSyncChecking ||
      _allScheduleSyncing ||
      _allSchedulePulling ||
      _isSyncing ||
      _scheduleMergePullsInProgress > 0 ||
      _googleCalendarPullsInProgress > 0 ||
      _categoriesGiteeSyncing ||
      _targetsGiteeSyncing;

  /// 当前是否仍有日程/分类同步任务在执行。
  bool get hasScheduleSyncInFlight => _hasScheduleSyncInFlight;

  /// 仅表示日程 Gitee 及日程拉取自身是否正在执行，供同步中心展示日程卡片。
  /// 不包含分类、目标或 Google 日历，避免不同模块互相显示“同步中”。
  bool get hasScheduleModuleSyncInFlight =>
      _scheduleGiteeSyncing ||
      _scheduleSyncChecking ||
      _allScheduleSyncing ||
      _allSchedulePulling ||
      _scheduleMergePullsInProgress > 0;

  /// 仅表示 Google 日历自身是否正在执行，供同步中心展示 Google 卡片。
  bool get hasGoogleCalendarSyncInFlight =>
      _isSyncing || _googleCalendarPullsInProgress > 0;

  bool _canContinueRemoteViewPersistence(int epoch) {
    return _isScheduleReady &&
        _remoteViewTransitionInProgress &&
        _remoteViewTransitionEpoch == epoch &&
        !_scheduleOverwriteInProgress &&
        !_scheduleOverwriteCleanupInProgress &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_scheduleIdentityMutationInProgress;
  }

  /// 本地已改、尚未成功同步到日历的日期（dateKey 列表）
  bool _googleCalendarSyncEnabled = false;
  bool get _supportsGoogleCalendarSync =>
      _googleCalendarSyncPlatformOverride ?? !isDesktopPlatform;
  bool get _isGoogleCalendarSignedIn =>
      _googleCalendarSignedInOverride ?? GoogleCalendarService.isSignedIn;
  bool get googleCalendarSyncEnabled =>
      _supportsGoogleCalendarSync &&
      (!_usesMobileIdentityFlow ||
          (_identityMode == AppIdentityMode.google &&
              _hasSelectedScheduleUser &&
              _localIdentityCode != null)) &&
      _googleCalendarSyncEnabled;
  bool get isWindows => isDesktopPlatform;
  bool _hasSelectedScheduleUser = false;
  bool get hasSelectedScheduleUser => _hasSelectedScheduleUser;
  AppIdentityMode _identityMode = AppIdentityMode.manual;
  String? _localIdentityCode;
  String? _googleIdentityId;

  AppIdentityMode get identityMode => _identityMode;
  bool get isManualIdentityMode => _identityMode == AppIdentityMode.manual;
  bool get isGoogleIdentityMode => _identityMode == AppIdentityMode.google;
  bool get hasAppIdentity => AppIdentityService.hasIdentity;
  bool get _usesMobileIdentityFlow =>
      _identityModePlatformOverride ?? !isDesktopPlatform;

  /// 日程自动拉取使用的平台日期范围。
  ///
  /// 生产环境中与 Android / Windows 平台一一对应；复用身份流程开关还
  /// 允许测试在桌面宿主上模拟 Android 的单日拉取行为。
  bool get _usesDesktopScheduleView => !_usesMobileIdentityFlow;

  /// Android app-owned preferences are partitioned by logical person. Desktop
  /// keeps its established global preference names for backwards compatibility.
  String _identityDataKey(String baseKey) {
    if (!_usesMobileIdentityFlow) return baseKey;
    final code = _localIdentityCode;
    return code == null
        ? 'identity_unbound_$baseKey'
        : AppIdentityResolver.dataKey(
            DiaryKindX.fromCode(code),
            baseKey,
          );
  }

  /// 是否正在查看对方日程（合并了远端数据）
  bool _remoteViewEnabled = false;
  bool get isRemoteViewEnabled => _remoteViewEnabled;

  /// 时间块提醒的数据源是否可用：身份数据已加载，且没有处在「查看对方日程」。
  bool get isTimeBlockReminderSourceReady =>
      _isScheduleIdentityReady && !_remoteViewEnabled;
  final Map<String, String> _remoteViewBackup = {}; // dateKey → 本地 JSON 快照
  int _schedulePullRevision = 0;
  // Remote view has asynchronous save/pull phases. Claim this lock before
  // the first await so overwrite cannot pass its entry check while a toggle
  // is paused and later clear/restore the schedule behind the overwrite.
  bool _remoteViewTransitionInProgress = false;
  int _remoteViewTransitionEpoch = 0;
  // 远程视图内存缓存：viewedCode（'g'/'j'，即「对方」）→ dateKey → 远端条目。
  // 只存在内存，不落盘、不进同步与备份。缓存只用于「先秒显」——每次进入/切日
  // 都会对所有可见日期后台刷新一次最新，因此不做过期判定。
  final Map<String, Map<String, _RemoteViewCacheEntry>> _remoteViewCache = {};
  // 缓存最多保留的日期数，超出按 fetchedAt 淘汰最旧。
  final int _remoteViewCacheMaxDays;

  /// 当前日程用户身份，从本地持久化存储加载（与打卡一致）
  DiaryKind get scheduleUser => _scheduleUser;

  String get scheduleUserCode => scheduleUser.code;

  DiaryKind _scheduleUser = DiaryKind.g;
  static const String _scheduleUserKey = 'schedule_user_kind';

  Future<void> setScheduleUser(DiaryKind kind) async {
    if (_usesMobileIdentityFlow) {
      await _setMobileManualIdentity(kind);
      return;
    }
    if (!_allowScheduleIdentityMutation()) return;
    if (_scheduleUser == kind && _hasSelectedScheduleUser) return;
    final previousKind = _scheduleUser;
    final previousHasSelectedUser = _hasSelectedScheduleUser;
    SharedPreferences? prefs;
    String? previousStoredKind;
    var persistenceNeedsRestore = false;
    // 桌面版本地时间块与待同步队列不分身份：若切换前仍有本会话产生的
    // 自动同步定时器/待同步日期（旧身份下的编辑），先用旧身份把它们推送
    // 完，避免 3 秒后定时器在切换后把旧身份的修改写入新身份的文件。
    // 注意只处理"本会话产生的"待同步状态；从偏好加载的持久化待同步日期
    // 不在此处推送（避免身份切换窗口内出现意外网络 I/O），它们会留在共享
    // 待同步队列中，待用户回到对应身份或手动全量同步时再上传。
    if (isDesktopPlatform &&
        !_initializationFailed &&
        (_scheduleGiteeTimer != null ||
            _pendingScheduleGiteeDateKeys.isNotEmpty)) {
      try {
        await syncAllSchedulesToGitee();
      } catch (e, stackTrace) {
        debugPrint('切换日程身份前同步旧身份日程失败: $e');
        _recordAppError('切换日程身份前同步旧身份日程失败', e, stackTrace);
      }
    }
    _scheduleIdentityMutationInProgress = true;
    try {
      if ((_localSaveTimer != null || _ongoingSave != null) &&
          !await _saveData()) {
        return;
      }
      prefs = await SharedPreferences.getInstance();
      if (!_canContinueScheduleIdentityMutation()) return;
      previousStoredKind = prefs.getString(_scheduleUserKey);

      // Keep the in-memory identity and its SharedPreferences namespace
      // unchanged until the identity store has accepted the new kind.
      persistenceNeedsRestore = true;
      await AppUserIdentityStore.saveManualKind(kind);
      if (!_canContinueScheduleIdentityMutation()) return;
      if (!await prefs.setString(_scheduleUserKey, kind.code) ||
          !_canContinueScheduleIdentityMutation()) {
        return;
      }

      _scheduleUser = kind;
      _hasSelectedScheduleUser = true;
      AppIdentityService.adoptManualKind(kind);
      persistenceNeedsRestore = false;
      // 取消旧身份仍挂起的自动同步定时器，并清空其待同步日期/修订缓存，
      // 防止 3 秒后定时器或残留 pending 把旧身份的修改推送到新身份文件。
      _scheduleGiteeTimer?.cancel();
      _scheduleGiteeTimer = null;
      _pendingScheduleGiteeDateKeys.clear();
      _scheduleGiteeDateRevisions.clear();
      _schedulePullRevision++;
      // 桌面身份切换不走 _invalidateIdentityScopedOperations；必须清掉远程视图
      // 缓存，否则切到对方身份改完再切回会命中过期条目。
      _clearRemoteViewCache();
      notifyListeners();
      // 切换身份后拉取新身份当前日期的日程
      _pullOwnScheduleOnDateChange();
    } catch (e, stackTrace) {
      debugPrint('切换日程身份失败: $e');
      _recordAppError('切换日程身份失败', e, stackTrace);
    } finally {
      if (persistenceNeedsRestore) {
        _scheduleUser = previousKind;
        _hasSelectedScheduleUser = previousHasSelectedUser;
        if (prefs != null) {
          try {
            if (previousStoredKind == null) {
              await prefs.remove(_scheduleUserKey);
            } else {
              await prefs.setString(_scheduleUserKey, previousStoredKind);
            }
          } catch (e, stackTrace) {
            debugPrint('恢复日程身份偏好失败: $e');
            _recordAppError('恢复日程身份偏好失败', e, stackTrace);
          }
        }
        if (previousHasSelectedUser) {
          try {
            await AppUserIdentityStore.saveManualKind(previousKind);
          } catch (e, stackTrace) {
            debugPrint('恢复本地持久化的日程身份失败: $e');
            _recordAppError('恢复本地持久化的日程身份失败', e, stackTrace);
          }
        } else {
          try {
            await AppUserIdentityStore.clearManualKind();
          } catch (e, stackTrace) {
            debugPrint('清除未提交的日程身份失败: $e');
            _recordAppError('清除未提交的日程身份失败', e, stackTrace);
          }
        }
      }
      _scheduleIdentityMutationInProgress = false;
      if (!persistenceNeedsRestore && !_isDisposed) {
        _pullIdentityScopedRemoteData();
      }
    }
  }

  static const String _legacyIdentityDataMigratedKey =
      'identity_legacy_data_migrated_v1';
  static const List<String> _identityScopedPreferenceBases = [
    'categories',
    'deleted_categories',
    'deleted_relations',
    'categories_doc_updated_at',
    'targets',
    'deleted_targets',
    'targets_doc_updated_at',
    'daily_slots',
    'schedule_templates',
    'ignored_calendar_imports',
    'pending_gitee_sync_dates',
    'pending_gitee_sync_owners',
    'pending_google_sync_dates',
    'pending_sync_dates',
    'category_expand_states',
  ];

  Future<void> _setMobileManualIdentity(DiaryKind kind) async {
    if (!_allowScheduleIdentityMutation()) return;
    if (_identityMode == AppIdentityMode.manual &&
        _localIdentityCode == kind.code &&
        _hasSelectedScheduleUser) {
      return;
    }

    _scheduleIdentityMutationInProgress = true;
    final prefs = await SharedPreferences.getInstance();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(_scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = _identityMode;
    final previousIdentityCode = _localIdentityCode;
    final previousGoogleIdentityId = _googleIdentityId;
    final previousScheduleUser = _scheduleUser;
    final previousHasSelected = _hasSelectedScheduleUser;
    final previousGoogleSyncEnabled = _googleCalendarSyncEnabled;
    var persistenceChanged = false;
    var committed = false;
    try {
      if (_localIdentityCode != null && !await _saveData()) return;

      if (!await AppIdentityService.setManualKind(kind) ||
          !await AppIdentityService.setMode(AppIdentityMode.manual) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, false)) {
        persistenceChanged = true;
        throw StateError('无法保存手动身份设置');
      }
      persistenceChanged = true;

      _invalidateIdentityScopedOperations();
      _clearLoadedIdentityData();
      _identityMode = AppIdentityMode.manual;
      _localIdentityCode = kind.code;
      _googleIdentityId = null;
      _scheduleUser = kind;
      _hasSelectedScheduleUser = true;
      await _migrateLegacyDataToNamespace(prefs);
      await _loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!_isDisposed) notifyListeners();
    } catch (e, stackTrace) {
      debugPrint('切换 Android 手动身份失败: $e');
      _recordAppError('切换 Android 手动身份失败', e, stackTrace);
    } finally {
      if (!committed && persistenceChanged && !_isDisposed) {
        await _restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        _identityMode = previousMode;
        _localIdentityCode = previousIdentityCode;
        _googleIdentityId = previousGoogleIdentityId;
        _scheduleUser = previousScheduleUser;
        _hasSelectedScheduleUser = previousHasSelected;
        _googleCalendarSyncEnabled = previousGoogleSyncEnabled;
        _invalidateIdentityScopedOperations();
        _clearLoadedIdentityData();
        await _loadData();
        AppIdentityService.notifyChanged();
        if (!_isDisposed) notifyListeners();
      }
      _scheduleIdentityMutationInProgress = false;
      if (committed && !_isDisposed) {
        _pullIdentityScopedRemoteData();
      }
    }
  }

  Future<void> _restoreIdentityPersistence(
    SharedPreferences prefs, {
    required String? previousModeCode,
    required bool? previousSyncEnabled,
    required DiaryKind? previousManualKind,
    required String? previousScheduleUserCode,
  }) async {
    try {
      if (previousModeCode == null) {
        await prefs.remove(AppIdentityService.modeKey);
      } else {
        await prefs.setString(AppIdentityService.modeKey, previousModeCode);
      }
      if (previousSyncEnabled == null) {
        await prefs.remove(AppIdentityService.legacySyncKey);
      } else {
        await prefs.setBool(
          AppIdentityService.legacySyncKey,
          previousSyncEnabled,
        );
      }
      if (previousScheduleUserCode == null) {
        await prefs.remove(AppIdentityService.legacyScheduleUserKey);
      } else {
        await prefs.setString(
          AppIdentityService.legacyScheduleUserKey,
          previousScheduleUserCode,
        );
      }
      if (previousManualKind == null) {
        await AppUserIdentityStore.clearManualKind();
      } else {
        await AppUserIdentityStore.saveManualKind(previousManualKind);
        await prefs.setString(
          _scheduleUserKey,
          previousManualKind.code,
        );
      }
      await AppIdentityService.load();
    } catch (e, stackTrace) {
      debugPrint('恢复身份设置失败: $e');
      _recordAppError('恢复身份设置失败', e, stackTrace);
    }
  }

  void _invalidateIdentityScopedOperations() {
    _googleSyncGeneration++;
    _feishuSyncGeneration++;
    _feishuCalendarTimer?.cancel();
    _feishuCalendarTimer = null;
    _feishuRetryTimer?.cancel();
    _feishuRetryTimer = null;
    _pendingFeishuDateKeys.clear();
    _retryFeishuDateKeys.clear();
    _feishuInFlightDateKeys.clear();
    _feishuAutoSyncCache = null;
    _feishuAuthLost = false;
    _debounceTimer?.cancel();
    _localSaveTimer?.cancel();
    _localSaveTimer = null;
    _debounceTimer = null;
    _scheduleGiteeTimer?.cancel();
    _scheduleGiteeTimer = null;
    _categoriesGiteeTimer?.cancel();
    _categoriesGiteeTimer = null;
    _categoriesGiteePending = false;
    _lastCategoryPullAt = null;
    _lastCategoryPullUserCode = null;
    _targetsGiteeTimer?.cancel();
    _targetsGiteeTimer = null;
    _targetsUserCode = '';
    _targetsGiteePending = false;
    _schedulePullRevision++;
    // 身份切换期间不能让轮询继续跑：它可能在 _clearLoadedIdentityData() 之后
    // 把旧身份的数据重新合并回来。切换成功后由 _pullIdentityScopedRemoteData 重启。
    _stopScheduleAutoRefreshTimer();
    _pendingScheduleGiteeDateKeys.clear();
    _scheduleGiteeDateRevisions.clear();
    _undoStacks.clear();
    _redoStacks.clear();
    _editVersionByDate.clear();
    _lastEditedDateKey = null;
    _remoteViewBackup.clear();
    _clearRemoteViewCache();
    _remoteViewEnabled = false;
    _remoteViewTransitionInProgress = false;
    _remoteViewTransitionEpoch++;
  }

  void _clearLoadedIdentityData() {
    _categories.clear();
    _targets.clear();
    _dailySlots.clear();
    _templates.clear();
    _ignoredCalendarImports.clear();
    _deletedCategories.clear();
    _deletedRelations.clear();
    _deletedTargets.clear();
    _categoryExpandStates.clear();
    _pendingSyncState.replace();
    _pendingGiteeOwnerByDate.clear();
    _categoriesDocUpdatedAt = 0;
    _categoriesUserCode = '';
    _targetsDocUpdatedAt = 0;
    _targetsUserCode = '';
    _categoriesDirty = false;
    _targetsDirty = false;
    _templatesDirty = false;
    _slotsDirty.clear();
    _allSlotsDirty = false;
    _calendarDirty = false;
    _syncDirty = false;
    _categoryExpandDirty = false;
    _invalidateStatisticsCache();
    _labelCategoryIdCache = null;
    _categoryIdMapCache = null;
  }

  Future<void> _migrateLegacyDataToNamespace(SharedPreferences prefs) async {
    if (!_usesMobileIdentityFlow || _localIdentityCode == null) return;
    if (prefs.getBool(_legacyIdentityDataMigratedKey) == true) return;

    var hasLegacyData = false;
    for (final baseKey in _identityScopedPreferenceBases) {
      if (prefs.containsKey(baseKey)) {
        hasLegacyData = true;
        break;
      }
    }
    if (!hasLegacyData) return;

    var copiedAll = true;
    final kind = DiaryKindX.fromCode(_localIdentityCode);
    for (final baseKey in _identityScopedPreferenceBases) {
      final sourceKey = baseKey;
      final targetKey = AppIdentityResolver.dataKey(kind, baseKey);
      if (!prefs.containsKey(sourceKey) || prefs.containsKey(targetKey)) {
        continue;
      }
      final value = prefs.get(sourceKey);
      final copied = switch (value) {
        String value => await prefs.setString(targetKey, value),
        List<String> value => await prefs.setStringList(targetKey, value),
        int value => await prefs.setInt(targetKey, value),
        bool value => await prefs.setBool(targetKey, value),
        _ => false,
      };
      if (!copied) copiedAll = false;
    }
    if (copiedAll) {
      await prefs.setBool(_legacyIdentityDataMigratedKey, true);
    }
  }

  bool _canContinueScheduleIdentityMutation() {
    return _isScheduleIdentityReady &&
        _scheduleIdentityMutationInProgress &&
        !_scheduleOverwriteInProgress &&
        !_scheduleOverwriteCleanupInProgress &&
        !_scheduleOverwriteJournalCleanupPending;
  }

  void _pullIdentityScopedRemoteData() {
    if (_isDisposed || !_hasSelectedScheduleUser) return;
    unawaited(pullCategoriesFromGitee(force: true));
    unawaited(_pullTargetsFromGitee());
    // 身份切换会停掉自动刷新定时器，切成功后在这里恢复。
    _ensureScheduleAutoRefreshTimer();
  }

  Future<bool> setGoogleCalendarSyncEnabled(bool enabled) async {
    if (_usesMobileIdentityFlow) {
      return enabled
          ? _enableMobileGoogleIdentity()
          : _disableMobileGoogleIdentity();
    }
    if (!_allowScheduleMutation() || !_supportsGoogleCalendarSync) return false;
    if (_googleCalendarSyncEnabled == enabled) return true;
    _googleCalendarSyncEnabled = enabled;
    if (!enabled) {
      _googleSyncGeneration++;
      _debounceTimer?.cancel();
      _debounceTimer = null;
      if (!_syncStatusController.isClosed) {
        _addSyncStatus('Google 日历同步已关闭');
      }
    }
    final prefs = await SharedPreferences.getInstance();
    if (!_isScheduleReady || _scheduleOverwriteCleanupInProgress) return false;
    if (!await prefs.setBool(AppIdentityService.legacySyncKey, enabled) ||
        !_isScheduleReady ||
        _scheduleOverwriteCleanupInProgress) {
      _googleCalendarSyncEnabled = !enabled;
      return false;
    }
    notifyListeners();
    if (enabled && !_initializationFailed) {
      unawaited(_restoreGoogleInBackground());
    }
    return true;
  }

  Future<bool> _enableMobileGoogleIdentity() async {
    if (!_allowScheduleIdentityMutation() || !_supportsGoogleCalendarSync) {
      return false;
    }
    if (_identityMode == AppIdentityMode.google &&
        googleCalendarSyncEnabled &&
        _hasSelectedScheduleUser &&
        GoogleCalendarService.isSignedIn) {
      return true;
    }

    _scheduleIdentityMutationInProgress = true;
    final prefs = await SharedPreferences.getInstance();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(_scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = _identityMode;
    final previousIdentityCode = _localIdentityCode;
    final previousGoogleIdentityId = _googleIdentityId;
    final previousScheduleUser = _scheduleUser;
    final previousHasSelected = _hasSelectedScheduleUser;
    final previousGoogleSyncEnabled = _googleCalendarSyncEnabled;
    var persistenceChanged = false;
    var acceptedGoogleLogin = false;
    var committed = false;
    try {
      if (_localIdentityCode != null && !await _saveData()) return false;

      final account = await GoogleCalendarService.login(requireKnownUser: true);
      if (account == null) return false;
      final googleUser = GoogleCalendarUser.fromAccount(account);
      final resolved = AppIdentityResolver.google(googleUser);
      if (resolved == null) {
        await GoogleCalendarService.logout(clearManualIdentity: false);
        _addScheduleSyncStatus('该 Google 账号未绑定到乖乖或晶晶');
        return false;
      }
      acceptedGoogleLogin = true;

      if (!await AppIdentityService.setMode(AppIdentityMode.google) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, true)) {
        persistenceChanged = true;
        throw StateError('无法保存 Google 身份设置');
      }
      persistenceChanged = true;

      _invalidateIdentityScopedOperations();
      _clearLoadedIdentityData();
      _identityMode = AppIdentityMode.google;
      _localIdentityCode = resolved.person.code;
      _googleIdentityId = googleUser.id;
      _scheduleUser = resolved.person;
      _hasSelectedScheduleUser = true;
      await _migrateLegacyDataToNamespace(prefs);
      await _loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!_isDisposed) notifyListeners();
      return true;
    } catch (e, stackTrace) {
      debugPrint('开启 Google 身份失败: $e');
      _recordAppError('开启 Google 身份失败', e, stackTrace);
      return false;
    } finally {
      if (!committed && acceptedGoogleLogin && !_isDisposed) {
        await GoogleCalendarService.logout(clearManualIdentity: false);
      }
      if (!committed && persistenceChanged && !_isDisposed) {
        await _restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        _identityMode = previousMode;
        _localIdentityCode = previousIdentityCode;
        _googleIdentityId = previousGoogleIdentityId;
        _scheduleUser = previousScheduleUser;
        _hasSelectedScheduleUser = previousHasSelected;
        _googleCalendarSyncEnabled = previousGoogleSyncEnabled;
        _invalidateIdentityScopedOperations();
        _clearLoadedIdentityData();
        await _loadData();
        AppIdentityService.notifyChanged();
        if (!_isDisposed) notifyListeners();
      }
      _scheduleIdentityMutationInProgress = false;
      if (committed && !_isDisposed) {
        _pullIdentityScopedRemoteData();
      }
    }
  }

  Future<bool> _disableMobileGoogleIdentity() async {
    if (!_allowScheduleIdentityMutation() || !_supportsGoogleCalendarSync) {
      return false;
    }
    if (_identityMode == AppIdentityMode.manual && !googleCalendarSyncEnabled) {
      return true;
    }

    _scheduleIdentityMutationInProgress = true;
    final prefs = await SharedPreferences.getInstance();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(_scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = _identityMode;
    final previousIdentityCode = _localIdentityCode;
    final previousGoogleIdentityId = _googleIdentityId;
    final previousScheduleUser = _scheduleUser;
    final previousHasSelected = _hasSelectedScheduleUser;
    final previousGoogleSyncEnabled = _googleCalendarSyncEnabled;
    var persistenceChanged = false;
    var committed = false;
    try {
      if (_localIdentityCode != null && !await _saveData()) return false;

      if (!await AppIdentityService.setMode(AppIdentityMode.manual) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, false)) {
        persistenceChanged = true;
        throw StateError('无法保存手动身份设置');
      }
      persistenceChanged = true;

      final manualKind = AppIdentityService.manualKind;
      _invalidateIdentityScopedOperations();
      _clearLoadedIdentityData();
      _identityMode = AppIdentityMode.manual;
      _localIdentityCode = manualKind?.code;
      _googleIdentityId = null;
      _scheduleUser = manualKind ?? DiaryKind.g;
      _hasSelectedScheduleUser = manualKind != null;
      await _migrateLegacyDataToNamespace(prefs);
      await _loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!_isDisposed) notifyListeners();
      return true;
    } catch (e, stackTrace) {
      debugPrint('关闭 Google 身份失败: $e');
      _recordAppError('关闭 Google 身份失败', e, stackTrace);
      return false;
    } finally {
      if (!committed && persistenceChanged && !_isDisposed) {
        await _restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        _identityMode = previousMode;
        _localIdentityCode = previousIdentityCode;
        _googleIdentityId = previousGoogleIdentityId;
        _scheduleUser = previousScheduleUser;
        _hasSelectedScheduleUser = previousHasSelected;
        _googleCalendarSyncEnabled = previousGoogleSyncEnabled;
        _invalidateIdentityScopedOperations();
        _clearLoadedIdentityData();
        await _loadData();
        AppIdentityService.notifyChanged();
        if (!_isDisposed) notifyListeners();
      }
      _scheduleIdentityMutationInProgress = false;
      if (committed && !_isDisposed) {
        _pullIdentityScopedRemoteData();
      }
    }
  }

  final PendingSyncState _pendingSyncState = PendingSyncState();
  Set<String> get pendingGiteeSyncDates => _pendingSyncState.giteeDates;
  Set<String> get pendingGoogleSyncDates => _pendingSyncState.googleDates;
  Set<String> get pendingSyncDates => _pendingSyncState.visibleDates(
        googleEnabled: googleCalendarSyncEnabled,
      );
  bool get hasPendingSync => pendingSyncDates.isNotEmpty;
  bool get hasPendingSyncForCurrentDate =>
      pendingSyncDates.contains(_getDateKey(_currentDate));

  // 分类展开状态持久化（以 Category ID 为 key，避免拖动排序时错位）
  Map<String, bool> _categoryExpandStates = {};
  bool _categoryExpandDirty = false; // 展开状态是否已变化，变化时才写盘

  bool getCategoryExpandState(String categoryId) {
    return _categoryExpandStates[categoryId] ?? true; // 默认展开
  }

  void setCategoryExpandState(String categoryId, bool isExpanded) {
    if (!_allowScheduleMutation()) return;
    _categoryExpandStates[categoryId] = isExpanded;
    _categoryExpandDirty = true;
    _categoriesRevision++;
    notifyListeners();
    _saveData();
  }

  // 存储模型对象 Map
  final Map<String, List<TimeSlot>> _dailySlots = {};

  // 本地数据初始加载是否已结束（无论成败都会置位，供依赖数据就绪的特性使用）
  bool _isInitialLoadFinished = false;
  // 日程身份的持久化加载晚于本地槽位加载；在此完成前禁止任何依赖
  // 当前身份的同步或切换，但保留 UI 的临时槽位展示。
  bool _scheduleUserLoadFinished = false;
  final Completer<void> _initialLoadCompleter = Completer<void>();
  final Completer<void> _syncReadyCompleter = Completer<void>();
  bool get isInitialLoadFinished => _isInitialLoadFinished;
  bool get isSyncStateReady =>
      _isInitialLoadFinished &&
      _scheduleUserLoadFinished &&
      !_initializationFailed &&
      !_isDisposed &&
      !_scheduleIdentityMutationInProgress;

  /// 等待本地数据和当前身份都已加载完成，供同步中心读取 live 状态。
  Future<void> waitForSyncReady() => _syncReadyCompleter.future;

  bool _initializationFailed = false;
  String? _initializationFailureMessage;
  bool get hasInitializationFailure => _initializationFailed;
  String? get initializationFailureMessage => _initializationFailureMessage;

  /// 最近一次落盘是否失败（只在会有界面反馈的状态下置位，见
  /// [_shouldReportLocalSaveFailure]）。失败时脏标记仍然保留，下一次编辑会重试；
  /// 但用户如果就此退出，最后几次修改会丢，所以要主动提示。
  static const String _localSaveFailureText = '本地数据保存失败，最近的修改可能丢失';

  bool _localSaveFailed = false;
  String? _localSaveFailureMessage;
  bool get hasLocalSaveFailure => _localSaveFailed;
  String? get localSaveFailureMessage => _localSaveFailureMessage;

  /// 用户在 App 内删除的 Google 日历导入（按日期），不再自动拉回
  final Map<String, Set<String>> _ignoredCalendarImports = {};

  // 目标列表移至 Provider 管理
  final List<Target> _targets = [];
  List<Target> get targets => List.unmodifiable(_targets);

  /// 按稳定 ID 获取当前目标，供详情页等长生命周期页面实时解析。
  Target? targetById(String id) {
    for (final target in _targets) {
      if (target.id == id) return target;
    }
    return null;
  }

  // 分类列表移至 Provider 管理
  List<Category> _categories = [];
  List<Category> get categories => List.unmodifiable(_categories);

  /// 首页/选择器里可见的事件。归档项始终排在 [_categories] 末尾，
  /// 所以这里就是完整列表的前缀，拖拽下标可以直接复用。
  List<Category> get activeCategories =>
      List.unmodifiable(_categories.where((category) => !category.archived));

  /// 「已归档」页展示的事件；归档只隐藏入口，分类本身仍参与归属与统计。
  List<Category> get archivedCategories =>
      List.unmodifiable(_categories.where((category) => category.archived));

  final List<ScheduleTemplate> _templates = [];
  List<ScheduleTemplate> get templates => List.unmodifiable(_templates);
  final int _startHour = 7; // 默认从 7 点开始
  int get startHour => _startHour;

  // --- 增量保存脏标记 ---
  bool _categoriesDirty = false;
  int _categoriesRevision = 0;
  int get categoriesRevision => _categoriesRevision;
  bool _targetsDirty = false;
  int _templatesRevision = 0;
  int get templatesRevision => _templatesRevision;
  int _slotsRevision = 0;
  int get slotsRevision => _slotsRevision;
  final Set<String> _slotsDirty = {}; // 变化的日期 key
  bool _allSlotsDirty = false; // 全量脏标记（用于 _propagateLabelRename 等场景）
  bool _templatesDirty = false;
  bool _calendarDirty = false;
  bool _syncDirty = false;

  // --- 目标统计缓存 ---
  final TargetStatsCache _targetStatsCache = TargetStatsCache();
  TargetStatsCache get targetStatsCache => _targetStatsCache;

  // --- 统计缓存 ---
  String? _statsCacheKey;
  Map<String, double>? _statsCache;
  String? _eventStatsCacheKey;
  Map<_EventStatisticsKey, double>? _eventStatsCache;
  String? _dailyStatsCacheKey;
  List<DailyStatistics>? _dailyStatsCache;
  String? _occurrenceCacheKey;
  Map<String, int>? _occurrenceCache;

  // --- 标签到分类ID映射缓存 ---
  Map<String, String>? _labelCategoryIdCache;
  Map<String, Category>? _categoryIdMapCache;

  // 用于发送同步状态消息的 Stream
  final StreamController<String> _syncStatusController =
      StreamController<String>.broadcast();
  Stream<String> get syncStatusStream => _syncStatusController.stream;

  StreamSubscription<void>? _googleAuthSubscription;

  @override
  void dispose() {
    _isDisposed = true;
    _googleSyncGeneration++;
    _debounceTimer?.cancel();
    _localSaveTimer?.cancel();
    _scheduleGiteeTimer?.cancel();
    _scheduleAutoRefreshTimer?.cancel();
    _categoriesGiteeTimer?.cancel();
    _targetsGiteeTimer?.cancel();
    _scheduleSyncProgressClearTimer?.cancel();
    _feishuCalendarTimer?.cancel();
    _feishuRetryTimer?.cancel();
    _feishuSyncGeneration++;
    _googleAuthSubscription?.cancel();
    _syncStatusController.close();
    _scheduleGiteeSyncController?.close();
    _clearRemoteViewCache();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_isDisposed || !_isInitialLoadFinished) return;
    super.notifyListeners();
  }

  TimeProvider({
    Duration localSaveDebounce = const Duration(milliseconds: 250),
    Duration scheduleGiteeDebounce = const Duration(seconds: 3),
    Duration? scheduleAutoRefreshInterval,
    Duration googleCalendarDebounce = const Duration(seconds: 3),
    Duration feishuCalendarDebounce = const Duration(seconds: 3),
    Duration feishuRetryDelay = const Duration(seconds: 60),
    FeishuCalendarSyncService? feishuSyncService,
    bool? identityModePlatformOverride,
    bool? googleCalendarSyncPlatformOverride,
    bool? googleCalendarSignedInOverride,
    ScheduleSyncDependencies? scheduleSyncDependencies,
    CategorySyncDependencies? categorySyncDependencies,
    Duration categoryPullCooldown = _defaultCategoryPullCooldown,
    int remoteViewCacheMaxDays = 30,
    TargetSyncDependencies? targetSyncDependencies,
    AppLogService? appLogService,
    SyncStatusCoordinator? statusCoordinator,
    Future<bool> Function()? saveDataOverride,
    void Function(String key)? scheduleSnapshotWriteObserver,
    void Function(String phase)? scheduleSnapshotJournalPhaseObserver,
    Future<bool> Function()? scheduleSnapshotJournalRemoveOverride,
    void Function()? onScheduleCommitted,
  })  : _localSaveDebounce = localSaveDebounce,
        _scheduleGiteeDebounce = scheduleGiteeDebounce,
        _scheduleAutoRefreshInterval = scheduleAutoRefreshInterval,
        _googleCalendarDebounce = googleCalendarDebounce,
        _feishuCalendarDebounce = feishuCalendarDebounce,
        _feishuRetryDelay = feishuRetryDelay,
        _feishuSyncService =
            feishuSyncService ?? FeishuCalendarSyncService.instance,
        _identityModePlatformOverride = identityModePlatformOverride,
        _googleCalendarSyncPlatformOverride =
            googleCalendarSyncPlatformOverride,
        _googleCalendarSignedInOverride = googleCalendarSignedInOverride,
        _categoryPullCooldown = categoryPullCooldown,
        _remoteViewCacheMaxDays = remoteViewCacheMaxDays,
        _scheduleSyncDependencies =
            scheduleSyncDependencies ?? ScheduleSyncDependencies.production(),
        _categorySyncDependencies = categorySyncDependencies ??
            (scheduleSyncDependencies == null
                ? CategorySyncDependencies.production()
                : CategorySyncDependencies.disabled()),
        _targetSyncDependencies = targetSyncDependencies ??
            (scheduleSyncDependencies == null
                ? TargetSyncDependencies.production()
                : TargetSyncDependencies.disabled()),
        _appLogService = appLogService ?? AppLogService.instance,
        _statusCoordinator = statusCoordinator,
        _saveDataOverride = saveDataOverride,
        _scheduleSnapshotWriteObserver = scheduleSnapshotWriteObserver,
        _scheduleSnapshotJournalPhaseObserver =
            scheduleSnapshotJournalPhaseObserver,
        _scheduleSnapshotJournalRemoveOverride =
            scheduleSnapshotJournalRemoveOverride,
        _onScheduleCommitted = onScheduleCommitted {
    _lastKnownToday = localDayOf(_currentDate);
    if (_googleCalendarSyncPlatformOverride != null) {
      _googleCalendarSyncEnabled = _googleCalendarSyncPlatformOverride!;
    }
    _googleAuthSubscription =
        GoogleCalendarService.authStateChanges.listen((_) {
      unawaited(_handleGoogleAuthStateChanged());
    });
    _init();
  }

  Future<void> _handleGoogleAuthStateChanged() async {
    if (_isDisposed) return;
    await AppIdentityService.load();
    if (_isDisposed) return;
    AppIdentityService.notifyChanged();
    if (!_isInitialLoadFinished || _initializationFailed) return;

    if (_usesMobileIdentityFlow && _identityMode == AppIdentityMode.google) {
      await _syncMobileGoogleIdentityFromService();
      return;
    }

    final syncGeneration = _googleSyncGeneration;
    notifyListeners();
    unawaited(pullGoogleCalendarForDate(
      _currentDate,
      syncGeneration: syncGeneration,
    ));
  }

  Future<void> _syncMobileGoogleIdentityFromService() async {
    if (_isDisposed || _scheduleIdentityMutationInProgress) return;
    final user = AppIdentityService.googleUser;
    final kind = AppIdentityService.personKind;
    final previousIdentityCode = _localIdentityCode;
    _scheduleIdentityMutationInProgress = true;
    try {
      if (user == null || kind == null) {
        if (!_hasSelectedScheduleUser && previousIdentityCode == null) {
          notifyListeners();
          return;
        }
        if (previousIdentityCode != null && !await _saveData()) return;
        _invalidateIdentityScopedOperations();
        _clearLoadedIdentityData();
        _localIdentityCode = null;
        _googleIdentityId = null;
        _scheduleUser = DiaryKind.g;
        _hasSelectedScheduleUser = false;
        // 退出登录只清空内存数据、不走 _loadData，这里补一次刷新让小组件
        // 立刻回到空态，而不是留着上一个人的一天。
        await _refreshHomeWidget();
        notifyListeners();
        return;
      }

      if (_localIdentityCode == kind.code && _hasSelectedScheduleUser) {
        _googleIdentityId = user.id;
        notifyListeners();
        if (googleCalendarSyncEnabled) {
          final syncGeneration = _googleSyncGeneration;
          unawaited(pullGoogleCalendarForDate(
            _currentDate,
            syncGeneration: syncGeneration,
          ));
        }
        return;
      }

      if (previousIdentityCode != null && !await _saveData()) return;
      _invalidateIdentityScopedOperations();
      _clearLoadedIdentityData();
      _localIdentityCode = kind.code;
      _googleIdentityId = user.id;
      _scheduleUser = kind;
      _hasSelectedScheduleUser = true;
      final prefs = await SharedPreferences.getInstance();
      await _migrateLegacyDataToNamespace(prefs);
      await _loadData();
      AppIdentityService.notifyChanged();
      if (!_isDisposed) notifyListeners();
    } catch (e, stackTrace) {
      debugPrint('切换 Google 账号身份失败: $e');
      _recordAppError('切换 Google 账号身份失败', e, stackTrace);
    } finally {
      _scheduleIdentityMutationInProgress = false;
      if (_hasSelectedScheduleUser && !_isDisposed) {
        _pullIdentityScopedRemoteData();
      }
    }
  }

  void _markInitializationFailed(String message) {
    if (_isDisposed) return;
    final wasFailed = _initializationFailed;
    _initializationFailed = true;
    _initializationFailureMessage = message;
    _googleSyncGeneration++;
    _debounceTimer?.cancel();
    _scheduleGiteeTimer?.cancel();
    _scheduleAutoRefreshTimer?.cancel();
    _scheduleAutoRefreshTimer = null;
    _categoriesGiteeTimer?.cancel();
    _targetsGiteeTimer?.cancel();
    _debounceTimer = null;
    _scheduleGiteeTimer = null;
    _categoriesGiteeTimer = null;
    _targetsGiteeTimer = null;
    _addScheduleSyncStatus(message);
    if (!wasFailed) notifyListeners();
  }

  Future<void> _init() async {
    try {
      // Android must know the identity mode before reading any user-scoped data.
      // Desktop keeps its established load order because its data is global.
      if (_usesMobileIdentityFlow) {
        try {
          await _loadScheduleUserFromStore();
          final prefs = await SharedPreferences.getInstance();
          await _migrateLegacyDataToNamespace(prefs);
        } catch (e, stackTrace) {
          debugPrint('初始身份加载失败: $e');
          _recordAppError('初始身份加载失败', e, stackTrace);
        }
      }
      // 先加载本地数据并刷新 UI，避免等待 Google 静默登录阻塞首屏
      try {
        await _loadData();
      } catch (e, stackTrace) {
        debugPrint('初始数据加载失败: $e');
        _recordAppError('初始数据加载失败', e, stackTrace);
        if (!_isDisposed) {
          _markInitializationFailed('本地日程恢复失败，请检查本地数据后重试');
        }
      }
      // 无论加载成败都标记加载已结束，避免依赖此标志的特性（如那年今日弹窗）被静默跳过
      if (!_isDisposed) {
        _isInitialLoadFinished = true;
        notifyListeners();
      }
      if (!_initialLoadCompleter.isCompleted) {
        _initialLoadCompleter.complete();
      }
      if (_isDisposed || _initializationFailed) return;
      await _refreshHomeWidget();
      if (_isDisposed || _initializationFailed) return;
      // 从本地持久化存储直接加载用户身份（不联网，瞬间完成）
      if (!_usesMobileIdentityFlow) await _loadScheduleUserFromStore();
      if (_isDisposed || _initializationFailed) return;
      // 同步中心状态和本地 pending 队列必须先完成恢复，再启动后台拉取。
      // 否则拉取结果可能先写成“成功”，随后旧状态快照才加载出来，造成
      // 同步中心与真实待处理内容短暂甚至永久不一致。
      await _statusCoordinator?.initialize();
      if (_isDisposed || _initializationFailed) return;
      if (!_syncReadyCompleter.isCompleted) _syncReadyCompleter.complete();
      // 拉取当前身份的分类（事件/子事件）到本地（安卓与 Windows 都执行）
      unawaited(pullCategoriesFromGitee());
      // 拉取当前身份的目标，避免卸载重装后本地空目标覆盖远端数据
      unawaited(_pullTargetsFromGitee());
      // 各平台拉取当前日期自己的日程，补上另一平台推送的数据
      _pullOwnScheduleOnDateChange();
      // 开启前台自动刷新，让另一台设备（手机/电脑）的修改能自己浮现
      _ensureScheduleAutoRefreshTimer();
      // 启动时的飞书自检：先继承同一身份的授权（含自动同步开关），
      // 再补推上次没推成功的日期，最后给令牌续期。
      unawaited(_bootstrapFeishuCalendar());
      // 仅在用户明确选择 Google 模式后恢复会话；手动模式绝不触发 Google。
      if (_usesMobileIdentityFlow &&
          _identityMode == AppIdentityMode.google &&
          googleCalendarSyncEnabled) {
        unawaited(GoogleCalendarService.restoreSignIn(background: true));
      }
    } finally {
      if (!_syncReadyCompleter.isCompleted) _syncReadyCompleter.complete();
    }
  }

  Future<void> _loadScheduleUserFromStore() async {
    if (!_usesMobileIdentityFlow) {
      // Windows 的日程身份历史上由 TimeProvider 单独读取。先加载共享身份
      // 服务，再把同一份手动身份注入进程内，保证同步中心使用相同 scope。
      await AppIdentityService.load();
      var manualKind = await AppUserIdentityStore.loadManualKind();
      if (manualKind == null) {
        // 旧版本的桌面端只把身份存在 SharedPreferences（schedule_user_kind）。
        // 升级后安全存储里还没有记录时回退读取，避免用户丢失已选身份。
        final prefs = await SharedPreferences.getInstance();
        final legacy = prefs.getString(_scheduleUserKey);
        if (legacy != null && legacy.isNotEmpty) {
          manualKind = DiaryKindX.fromCode(legacy);
          unawaited(AppUserIdentityStore.saveManualKind(manualKind));
        }
      }
      if (_initializationFailed || _isDisposed) return;
      if (manualKind != null) {
        _scheduleUser = manualKind;
        _hasSelectedScheduleUser = true;
      }
      AppIdentityService.adoptManualKind(manualKind);
      _identityMode = AppIdentityMode.manual;
      _scheduleUserLoadFinished = true;
      notifyListeners();
      return;
    }
    await AppIdentityService.load();
    _identityMode = AppIdentityService.mode;
    if (_initializationFailed || _isDisposed) return;
    final kind = AppIdentityService.personKind;
    final googleUser = AppIdentityService.googleUser;
    _googleIdentityId = googleUser?.id;
    if (kind != null) {
      _scheduleUser = kind;
      _localIdentityCode = kind.code;
      _hasSelectedScheduleUser = true;
    } else {
      // 未选手动身份或 Google 账号无法映射时，保持未绑定，不能落到默认 g。
      _scheduleUser = DiaryKind.g;
      _localIdentityCode = null;
      _hasSelectedScheduleUser = false;
    }
    _scheduleUserLoadFinished = true;
    AppIdentityService.notifyChanged();
  }

  Future<void> _restoreGoogleInBackground() async {
    if (_isDisposed ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        (_usesMobileIdentityFlow && _identityMode != AppIdentityMode.google) ||
        _scheduleOverwriteJournalCleanupPending ||
        !googleCalendarSyncEnabled) {
      return;
    }
    final syncGeneration = _googleSyncGeneration;
    await GoogleCalendarService.restoreSignIn(background: true);
    if (_isDisposed ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending ||
        syncGeneration != _googleSyncGeneration ||
        !googleCalendarSyncEnabled) {
      return;
    }
    if (_isGoogleCalendarSignedIn) {
      notifyListeners();
      if (_isDisposed ||
          _initializationFailed ||
          syncGeneration != _googleSyncGeneration) {
        return;
      }
      await pullGoogleCalendarForCurrentDate();
    } else if (GoogleCalendarService.needsCalendarReconnect) {
      notifyListeners();
    }
  }

  DateTime get currentDate => _currentDate;

  final Map<String, List<List<TimeSlot>>> _undoStacks = {};
  final Map<String, List<List<TimeSlot>>> _redoStacks = {};

  /// 每个日期被编辑（含撤销 / 重做）的次数，供提示条撤销校验
  /// 「栈顶还是我删掉的那一次」，见 [undoLastChangeOnDate]。
  final Map<String, int> _editVersionByDate = {};
  final int _maxStackSize = 20; // 最大支持撤回 20 步

  List<TimeSlot> get slots {
    if (!_isInitialLoadFinished) return _generateInitialSlots();
    if (!_isScheduleReady) return const <TimeSlot>[];
    String dateKey = _getDateKey(_currentDate);
    return _dailySlots.putIfAbsent(dateKey, () => _generateInitialSlots());
  }

  /// 获取指定日期的时间块列表
  List<TimeSlot>? getSlotsForDate(String dateKey) {
    if (!_isScheduleReady) return null;
    return _dailySlots[dateKey];
  }

  /// 获取（必要时生成）指定日期的 144 槽位，供双列视图等按日期渲染使用。
  /// 空槽不会被标记为 dirty，不会触发落盘。
  List<TimeSlot> slotsForDate(DateTime date) {
    if (!_isInitialLoadFinished) return _generateInitialSlots();
    if (!_isScheduleReady) return const <TimeSlot>[];
    return _dailySlots.putIfAbsent(
        _getDateKey(date), () => _generateInitialSlots());
  }

  // 生成一天 144 个初始槽位对象
  List<TimeSlot> _generateInitialSlots() {
    return List.generate(144, (index) {
      int h = index ~/ 6;
      int m10 = index % 6;
      return TimeSlot(hour: h, minute10: m10, recorded: false);
    });
  }

  String _getDateKey(DateTime date) {
    return "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
  }

  /// 对外暴露的日期 key（与内部撤销栈 / 同步分片使用同一格式），
  /// 供 UI 在删除后构造按日期撤销的闭包。
  String dateKeyFor(DateTime date) => _getDateKey(date);

  /// 将日期 key 规范化为 yyyy-MM-dd 格式。
  /// 兼容旧版本不补零的存储格式（如 "2024-7-24" → "2024-07-24"），
  /// 避免升级后旧数据读取不到。
  static String _normalizeDateKey(String key) {
    final parts = key.split('-');
    if (parts.length == 3) {
      final year = parts[0];
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (month != null && day != null) {
        final normalized =
            '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
        if (normalized != key) return normalized;
      }
    }
    return key;
  }

  /// 安全解析 JSON 中的整数，避免 `as int` 对 null/非数字值崩溃
  static int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is double) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  void previousDay() {
    if (!_allowScheduleNavigation()) return;
    _currentDate = _currentDate.subtract(const Duration(days: 1));
    notifyListeners();
    _refreshHomeWidget();
    pullGoogleCalendarForCurrentDate();
    _pullOwnScheduleOnDateChange();
  }

  void nextDay() {
    if (!_allowScheduleNavigation()) return;
    _currentDate = _currentDate.add(const Duration(days: 1));
    notifyListeners();
    _refreshHomeWidget();
    pullGoogleCalendarForCurrentDate();
    _pullOwnScheduleOnDateChange();
  }

  void goToDate(DateTime date) {
    if (!_allowScheduleNavigation()) return;
    _currentDate = DateTime(date.year, date.month, date.day);
    notifyListeners();
    _refreshHomeWidget();
    pullGoogleCalendarForCurrentDate();
    _pullOwnScheduleOnDateChange();
  }

  /// 跨到新的一天后，把仍停留在“今天”的视图推进到新日期。
  ///
  /// 只在用户没有主动翻到历史日期时跟随：如果 [_currentDate] 已经不等于上次
  /// 确认的今天，说明用户正在看别的日期，不能把视图抢走。返回是否真的切换。
  ///
  /// 导航被身份切换 / 覆盖恢复挡住时返回 false 且不更新基线，下次检查会重试。
  bool advanceToTodayIfNeeded({DateTime? now}) {
    if (_isDisposed || _initializationFailed) return false;
    final today = localDayOf(now ?? DateTime.now());
    final previousToday = _lastKnownToday;
    if (isSameLocalDay(today, previousToday)) return false;
    if (!isSameLocalDay(_currentDate, previousToday)) {
      // 用户停留在历史日期：只推进基线，避免之后每一轮都重复判断。
      _lastKnownToday = today;
      return false;
    }
    if (!_allowScheduleNavigation()) return false;
    _lastKnownToday = today;
    goToDate(today);
    _onScheduleCommitted?.call();
    return true;
  }

  /// 各平台切日/初始化后的日程拉取：
  /// 远程视图开启时拉取对方可见日期；否则拉取当前日期"自己身份"的日程并合并（union）。
  /// Windows 拉取三列，Android 拉取当前选中日，失败静默，不打断用户操作。
  void _pullOwnScheduleOnDateChange() {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed) {
      return;
    }
    if (!_hasSelectedScheduleUser) return;
    final requestRevision = ++_schedulePullRevision;
    if (_remoteViewEnabled) {
      _pullRemoteViewSchedules(
        requestRevision: requestRevision,
        showProgress: false,
      );
    } else {
      for (final date in scheduleDatesForView(
        _currentDate,
        desktop: _usesDesktopScheduleView,
      )) {
        unawaited(pullScheduleFromGitee(
          date: date,
          requestRevision: requestRevision,
          showProgress: false,
        ));
      }
    }
  }

  /// 前台日程自动刷新定时器（桌面与手机共用；间隔为 null 时关闭）。
  /// 定时器只在 App 前台运行，切后台由 [onAppBackgrounded] 取消。
  void _ensureScheduleAutoRefreshTimer() {
    final interval = _scheduleAutoRefreshInterval;
    if (interval == null) return;
    if (!_isAppForeground) return;
    if (_isDisposed || _initializationFailed || !_isInitialLoadFinished) return;
    _scheduleAutoRefreshTimer ??= Timer.periodic(interval, (_) {
      unawaited(refreshSchedulesFromRemoteInBackground());
    });
  }

  void _stopScheduleAutoRefreshTimer() {
    _scheduleAutoRefreshTimer?.cancel();
    _scheduleAutoRefreshTimer = null;
  }

  /// 前台轮询定时器是否还活着。仅供测试观察生命周期，不要用于业务判断。
  @visibleForTesting
  bool get hasScheduleAutoRefreshTimer => _scheduleAutoRefreshTimer != null;

  /// 前台轮询 / 回到前台时的轻量日程刷新。
  ///
  /// 只检查当前视图可见日期（桌面 3 天 / 手机 1 天）：先做一次远端 SHA 列表
  /// 请求，仅当某天的远端 SHA、本地指纹或已知状态变化时才下载正文并合并。
  /// 远端与本地完全一致时不下载正文、不落盘、不通知 UI，因此每 60 秒轮询
  /// 也不产生可感知开销。返回是否有本地内容被更新。
  Future<bool> refreshSchedulesFromRemoteInBackground() {
    final future = _runScheduleBackgroundRefresh();
    _scheduleAutoRefreshInFlight = future;
    future.whenComplete(() {
      if (identical(_scheduleAutoRefreshInFlight, future)) {
        _scheduleAutoRefreshInFlight = null;
      }
    });
    return future;
  }

  Future<bool> _runScheduleBackgroundRefresh() async {
    if (!_isAppForeground) return false;
    if (!_isInitialLoadFinished || !_scheduleUserLoadFinished) return false;
    if (_initializationFailed || _isDisposed) return false;
    if (_remoteViewEnabled || _remoteViewTransitionInProgress) return false;
    if (!_hasSelectedScheduleUser) return false;
    if (_scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _scheduleIdentityMutationInProgress) {
      return false;
    }
    // 复用现有互斥标记避免并发；必须在设置标记之前判断，否则会把自己挡掉。
    if (_hasScheduleSyncInFlight) return false;

    final selectedUserCode = _scheduleUser.code;
    final visibleDates = scheduleDatesForView(
      _currentDate,
      desktop: _usesDesktopScheduleView,
    ).map(_getDateKey).toSet();
    if (visibleDates.isEmpty) return false;

    _scheduleSyncChecking = true;
    var localChanged = false;
    var remoteListReachable = false;
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        return false;
      }
      // 1) 一次廉价的远端文件列表（git tree），只取 SHA，不下载任何正文
      final listResult = await _scheduleSyncDependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!_canContinueScheduleSync(selectedUserCode) || !listResult.success) {
        return localChanged;
      }
      remoteListReachable = true;
      final freshRemoteDates = <String>{};
      final freshRemoteShaByDate = <String, String>{};
      for (final entry in listResult.pathShaMap.entries) {
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          entry.key,
          userCode: selectedUserCode,
        );
        if (dateKey == null || entry.value.trim().isEmpty) continue;
        freshRemoteDates.add(dateKey);
        freshRemoteShaByDate[dateKey] = entry.value;
      }

      // 只需要可见日期的本地指纹，不必序列化全部历史。
      final localEntriesByDate =
          _localScheduleEntriesByDate(onlyDates: visibleDates);
      final previousManifest =
          await ScheduleSyncManifestStore.load(selectedUserCode);
      if (!_canContinueScheduleSync(selectedUserCode)) return localChanged;

      // 2) 只挑出远端 SHA / 本地指纹 / 已知状态发生变化的可见日期。
      //    完全一致时这里为空，后面一次正文请求都不会发出。
      final datesToInspect = <String>[
        for (final dateKey in visibleDates.toList()..sort())
          if (_scheduleCheckNeedsInspection(
            dateKey: dateKey,
            previousManifest: previousManifest,
            remoteDates: freshRemoteDates,
            remoteShaByDate: freshRemoteShaByDate,
            localEntriesByDate: localEntriesByDate,
          ))
            dateKey,
      ];

      // 3) 逐日下载正文并双向合并。基线只记录"这一轮真的对过账"的日期：
      //    没检查过的日期保持原样，否则会把从未下载过的远端版本记成"已验证"，
      //    之后 SHA 与指纹都不再变化，变成永久漏同步。
      final remoteDates = <String>{...?previousManifest?.remoteDates};
      final remoteShaByDate = <String, String>{
        ...?previousManifest?.remoteShaByDate,
      };
      final localFingerprintByDate = <String, String>{
        ...?previousManifest?.localFingerprintByDate,
      };
      final pendingKinds = <String, String>{
        ...?previousManifest?.pendingKinds,
      };
      final reconciledDates = <String>[];
      var pendingEnqueued = false;

      for (final dateKey in datesToInspect) {
        // 切后台后不再继续下载后续日期（那一次"有意补推"由 onAppBackgrounded 负责）。
        if (!_isAppForeground || !_canContinueScheduleSync(selectedUserCode)) {
          break;
        }
        final freshSha = freshRemoteShaByDate[dateKey];
        if (freshSha == null) {
          // 远端没有这一天：不需要下载正文。
          // 区分两种情况：基线里原本存在过（说明是被别处删掉的）→ 入队待上传，
          // 让轮询把文件建回去；从未存在过（例如刚切到另一个身份、该身份下还
          // 没有这些文件）→ 什么都不做，避免把整份本地数据批量复制到对方命名空间。
          final vanished =
              previousManifest?.remoteDates.contains(dateKey) ?? false;
          remoteDates.remove(dateKey);
          remoteShaByDate.remove(dateKey);
          if (vanished) {
            pendingKinds[dateKey] = 'upload';
            // 进入真正的待同步队列：同步中心的待同步数与"重试"都读它。
            _markScheduleGiteePendingWithoutScheduling(dateKey);
            pendingEnqueued = true;
          } else {
            pendingKinds.remove(dateKey);
          }
          reconciledDates.add(dateKey);
          continue;
        }
        final outcome = await _pullScheduleDayFromGitee(
          token,
          dateKey,
          userCode: selectedUserCode,
        );
        if (!outcome.success) {
          // 正文没读到就绝不能记成"已对账"。留一个 error 标记让下一轮重试，
          // 否则网络失败/格式异常会让这一天再也同步不上。
          pendingKinds[dateKey] = 'error';
          continue;
        }
        remoteDates.add(dateKey);
        // 优先用正文实际对应的 SHA：列表里的 SHA 可能在下发期间已经被改过，
        // 写旧值会让下一轮白下载一次。
        remoteShaByDate[dateKey] = outcome.sha ?? freshSha;
        pendingKinds.remove(dateKey);
        reconciledDates.add(dateKey);
        // 远端只是换了提交、内容等价时不落盘也不通知。
        if (outcome.changed) localChanged = true;
      }

      // 只序列化本次真的对过账的日期（通常只有 1~3 天）
      final reconciledEntries =
          _localScheduleEntriesByDate(onlyDates: reconciledDates.toSet());
      for (final dateKey in reconciledDates) {
        localFingerprintByDate[dateKey] = scheduleEntriesFingerprint(
          reconciledEntries[dateKey] ?? const [],
        );
      }
      // 远端和本地都已不存在的日期不留在基线里（这里只比键，不序列化内容）
      final knownDates = <String>{
        ...remoteDates,
        ..._dailySlots.keys.map(_normalizeDateKey),
        ...datesToInspect,
      };
      pendingKinds.removeWhere((dateKey, _) => !knownDates.contains(dateKey));

      // 4) 先落盘本地数据，再提交基线：本地保存失败时基线不能声称"已对账"。
      //    待同步标记变了也要落盘 + 通知，否则同步中心的待同步数是旧的。
      if (localChanged || pendingEnqueued) {
        _syncDirty = true;
        final saved = await _saveData();
        if (!_canContinueScheduleSync(selectedUserCode) || !saved) {
          return localChanged;
        }
        notifyListeners();
        if (localChanged) {
          _appLogService.info(
            '后台刷新日程：已更新可见日期',
            source: 'schedule_sync',
          );
        }
      }

      final nextManifest = ScheduleSyncManifest(
        remoteDates: remoteDates,
        remoteShaByDate: remoteShaByDate,
        localFingerprintByDate: localFingerprintByDate,
        pendingKinds: pendingKinds,
      );
      if (previousManifest == null || nextManifest != previousManifest) {
        await ScheduleSyncManifestStore.save(selectedUserCode, nextManifest);
      }
      return localChanged;
    } catch (error) {
      // 轮询失败必须静默：走 _recordAppError 会让每 60 秒多一条错误日志。
      debugPrint('后台刷新日程失败: $error');
      return localChanged;
    } finally {
      _scheduleSyncChecking = false;
      // 收尾的补推/补拉要求仍在前台；唯一的例外是 onAppBackgrounded 那次
      // "有意补推"被本轮的同步锁挡掉了（_backgroundFlushOwed），此时允许在
      // 收尾补做一次，否则慢网络下这次补推会被永久丢掉。
      // 只有真的连上远端时才补推：断网时在这里重试会让每分钟都多一轮失败请求。
      if ((_isAppForeground || _backgroundFlushOwed) &&
          remoteListReachable &&
          !_isDisposed &&
          !_initializationFailed &&
          !_isAnyScheduleSyncBlocked) {
        // 待同步日期重启后只恢复到 _pendingSyncState（持久化），这里补回内存队列，
        // 让"推送失败后每轮自愈"在重启之后依然成立。桌面端这个队列跨身份共享，
        // 所以只补推"归属明确等于本次身份"的日期：归属未知（旧版本数据、备份
        // 导入、迁移残留）或属于其它身份的一律不自动推，避免写错命名空间。
        _pendingScheduleGiteeDateKeys.addAll(
          pendingGiteeSyncDates.where(
            (dateKey) =>
                _pendingGiteeOwnerByDate[dateKey]?.contains(selectedUserCode) ??
                false,
          ),
        );
        if (_pendingScheduleGiteeDateKeys.isNotEmpty) {
          // 这里必须 await：下面还要为新露出的日期启动拉取，
          // 推送与拉取并发会交错修改槽位并落盘。
          await _flushPendingScheduleGiteeSync();
        } else {
          _backgroundFlushOwed = false;
        }
      }
      // 轮询期间可见窗口变了（切换日期，或桌面三列整体滚动一天）：只补拉新露
      // 出来的日期——旧日期本轮刚处理过，重拉整个窗口会多出正文请求、落盘、
      // 通知与日志。后台不发请求。
      if (_isAppForeground && !_isDisposed && _hasSelectedScheduleUser) {
        final newVisibleDates = scheduleDatesForView(
          _currentDate,
          desktop: _usesDesktopScheduleView,
        ).where((date) => !visibleDates.contains(_getDateKey(date))).toList();
        if (newVisibleDates.isNotEmpty) {
          final requestRevision = ++_schedulePullRevision;
          for (final date in newVisibleDates) {
            unawaited(pullScheduleFromGitee(
              date: date,
              requestRevision: requestRevision,
              showProgress: false,
            ));
          }
        }
      }
    }
  }

  /// 远程视图下：对当前三列日期备份本地（仅首次访问的日期）并拉取对方数据。
  /// 远程视图期间切换日期时，由 [_pullOwnScheduleOnDateChange] 调用。
  void _pullRemoteViewSchedules({
    int? requestRevision,
    bool showProgress = true,
  }) {
    final otherCode = _scheduleUser.code == 'g' ? 'j' : 'g';
    final dates = _getRemoteViewDates();
    for (final d in dates) {
      final dateKey = _getDateKey(d);
      // 备份必须对所有可见日期无条件执行，否则关闭时无法还原本地数据。
      _backupAndClearDay(dateKey);
      _applyRemoteViewCacheEntryIfPresent(otherCode, dateKey);
    }
    _markAllSlotsDirty();
    notifyListeners();
    // 无论是否命中缓存，都对全部可见日期各刷新一次最新。
    for (final d in dates) {
      unawaited(pullScheduleFromGitee(
        userCode: otherCode,
        date: d,
        requestRevision: requestRevision,
        allowRemoteViewTransition: true,
        showProgress: showProgress,
      ));
    }
  }

  /// 备份一天的本地数据（仅首次，避免覆盖已备份的本地快照）并清空当天槽位。
  void _backupAndClearDay(String dateKey) {
    if (!_remoteViewBackup.containsKey(dateKey)) {
      final localSlots = _dailySlots[dateKey] ?? _generateInitialSlots();
      _remoteViewBackup[dateKey] =
          json.encode(_serializeRecordedSlots(localSlots));
    }
    _clearDaySlots(_dailySlots.putIfAbsent(dateKey, _generateInitialSlots));
  }

  void toggleSlot(int index) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) {
      return; // 恢复失败或远程视图只读，禁止编辑本地数据
    }
    final targetSlot = slots[index];
    if (!targetSlot.recorded &&
        (targetSlot.label == null || targetSlot.label!.isEmpty)) {
      // 空槽不能直接标记为"已记录"：没有内容却置 recorded 会在序列化时
      // 产出 l:null 空标签，必须先以"选择分类"等方式填入内容。
      _addScheduleSyncStatus('空时段不能直接记录，请先选择分类');
      return;
    }
    _saveSnapshot();
    List<TimeSlot> currentSlots = slots;
    currentSlots[index].recorded = !currentSlots[index].recorded;
    if (currentSlots[index].recorded) {
      currentSlots[index].modifiedAt = DateTime.now();
      currentSlots[index].deletedAt = null;
    } else {
      currentSlots[index].deletedAt = DateTime.now();
    }
    final dateKey = _getDateKey(_currentDate);
    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    _markPendingSync(dateKey);
    _scheduleDataSave();
    notifyListeners();
  }

  void clearAll() {
    if (!_allowScheduleMutation() || _remoteViewEnabled) return;
    _saveSnapshot();
    final dateKey = _getDateKey(_currentDate);
    final daySlots = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
    for (int i = 0; i < daySlots.length; i++) {
      if (daySlots[i].recorded) {
        // 自记录槽写墓碑，保证整日清空跨设备可传播；
        // 日历块不写墓碑（其显示由 Google pull + 忽略列表管理）
        _clearSlotAt(daySlots, i, markDeleted: !daySlots[i].isFromCalendar);
      }
    }
    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    _markPendingSync();
    _scheduleDataSave();
    notifyListeners();
    _scheduleCalendarSync();
  }

  static const int _maxUndoDayCount = 7;

  List<TimeSlot> _copySlots(List<TimeSlot> slots) => slots
      .map((s) => TimeSlot(
            hour: s.hour,
            minute10: s.minute10,
            recorded: s.recorded,
            label: s.label,
            categoryId: s.categoryId,
            color: s.color,
            isFromCalendar: s.isFromCalendar,
            calendarEventId: s.calendarEventId,
            modifiedAt: s.modifiedAt,
            deletedAt: s.deletedAt,
          ))
      .toList();

  String get _historyDateKey => _lastEditedDateKey ?? _getDateKey(_currentDate);
  bool get canUndo =>
      _scheduleMutationBlockedMessage() == null &&
      (_undoStacks[_historyDateKey]?.isNotEmpty ?? false);
  bool get canRedo =>
      _scheduleMutationBlockedMessage() == null &&
      (_redoStacks[_historyDateKey]?.isNotEmpty ?? false);

  /// 该日期自上次清空历史以来被编辑过多少次（含撤销 / 重做）。
  ///
  /// 提示条撤销靠它确认「栈顶仍然是我删掉的那一次编辑」：删除之后用户
  /// 又刷了一格或拖了边界，版本就会变，撤销应该拒绝而不是撤掉新编辑。
  int editVersionOn(String dateKey) => _editVersionByDate[dateKey] ?? 0;

  void _saveSnapshot([String? dateKey]) {
    final key = dateKey ?? _getDateKey(_currentDate);
    _lastEditedDateKey = key;
    // 新编辑开启新的历史分支，不再允许恢复旧分支。
    _redoStacks.clear();
    final stack = _undoStacks.remove(key) ?? [];
    _undoStacks[key] = stack;
    while (_undoStacks.length > _maxUndoDayCount) {
      _undoStacks.remove(_undoStacks.keys.first);
    }
    stack.add(_copySlots(_dailySlots.putIfAbsent(key, _generateInitialSlots)));
    if (stack.length > _maxStackSize) stack.removeAt(0);
    _bumpEditVersion(key);
  }

  void _bumpEditVersion(String dateKey) {
    _editVersionByDate[dateKey] = editVersionOn(dateKey) + 1;
    // 与撤销栈同步裁剪，避免长期使用后无限增长。
    if (_editVersionByDate.length > _maxUndoDayCount) {
      _editVersionByDate.removeWhere((key, _) => !_undoStacks.containsKey(key));
    }
  }

  /// 撤销指定日期的最近一次编辑（SnackBar 撤销按钮专用）。
  ///
  /// 与 [undo] 的区别：用户点提示条上的「撤销」时，当前编辑焦点可能
  /// 已经切到别的日期，这里显式定位到删除发生的那一天。返回 false
  /// 表示撤销已失效：该日期没有可撤销的编辑，或删除之后又发生了新的
  /// 编辑（[expectedVersion] 不匹配），此时不能把别人的编辑撤掉。
  bool undoLastChangeOnDate(String dateKey, {int? expectedVersion}) {
    if (!_allowScheduleMutation()) return false;
    if ((_undoStacks[dateKey]?.isEmpty ?? true)) return false;
    if (expectedVersion != null && editVersionOn(dateKey) != expectedVersion) {
      return false;
    }
    _lastEditedDateKey = dateKey;
    undo();
    return true;
  }

  void undo() {
    if (!_allowScheduleMutation() || !canUndo) return;
    final dateKey = _historyDateKey;
    final current = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
    _redoStacks.putIfAbsent(dateKey, () => []).add(_copySlots(current));
    _restoreHistory(dateKey, _undoStacks[dateKey]!.removeLast());
  }

  void redo() {
    if (!_allowScheduleMutation() || !canRedo) return;
    final dateKey = _historyDateKey;
    final current = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
    _undoStacks.putIfAbsent(dateKey, () => []).add(_copySlots(current));
    _restoreHistory(dateKey, _redoStacks[dateKey]!.removeLast());
  }

  void _restoreHistory(String dateKey, List<TimeSlot> snapshot) {
    final previous = _dailySlots[dateKey]!;
    final restored = _copySlots(snapshot);
    final now = DateTime.now();
    for (var index = 0; index < restored.length; index++) {
      final before = previous[index];
      final after = restored[index];
      if (before.recorded == after.recorded &&
          before.label == after.label &&
          before.categoryId == after.categoryId &&
          before.color == after.color &&
          before.isFromCalendar == after.isFromCalendar &&
          before.calendarEventId == after.calendarEventId) {
        // 未编辑的槽位保留现有同步版本。
        after.modifiedAt = before.modifiedAt;
        after.deletedAt = before.deletedAt;
        continue;
      }
      // 撤销 / 重做本身是一次新编辑，不能恢复旧版本时间戳。
      after.modifiedAt = now;
      after.deletedAt = after.recorded ? null : now;
    }
    _dailySlots[dateKey] = restored;
    _bumpEditVersion(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    _markSlotsDirty(dateKey);
    _markPendingSync(dateKey);
    _scheduleDataSave();
    notifyListeners();
    if (dateKey == _getDateKey(_currentDate)) _scheduleCalendarSync();
  }

  void assignCategoryToSlots(Set<int> indices, Category category,
      {String? subLabel, DateTime? date}) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) return;
    if (indices.isEmpty) return;

    // 未指定日期时维持原有行为（操作当前日期，走完整同步链路）
    final targetDate = date ?? _currentDate;
    final dateKey = _getDateKey(targetDate);
    final label = subLabel ?? category.name;
    if (label.trim() == deletedCategoryName) return;
    final daySlots = slotsForDate(targetDate);

    _saveSnapshot(dateKey);

    final now = DateTime.now();
    for (var index in indices) {
      daySlots[index].recorded = true;
      daySlots[index].label = label;
      daySlots[index].categoryId = category.id;
      daySlots[index].color = category.color;
      daySlots[index].isFromCalendar = false;
      daySlots[index].calendarEventId = null;
      daySlots[index].modifiedAt = now;
      daySlots[index].deletedAt = null;
    }
    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    // 编辑当前日期走完整同步链路；三列视图的其他日期也要同步到对应 Gitee 文件。
    if (date == null || dateKey == _getDateKey(_currentDate)) {
      _markPendingSync();
      _scheduleCalendarSync();
    } else {
      _markPendingSync(dateKey);
    }
    _scheduleDataSave();
    notifyListeners();
  }

  /// 把已记录时间块的起点或终点拖到新的槽位，从而拉长 / 缩短这个块。
  ///
  /// 与涂色一致，目标范围内已有的相邻记录会被直接覆盖；被裁掉的一端写
  /// 删除墓碑，避免远端旧条目按 `ts` 合并复活。一次调用只产生一条撤销快照。
  ///
  /// 提交前会重新定位块并核对事件身份：拖拽期间若被后台同步 / 撤销改写，
  /// 直接放弃写入而不是把别的块拉长。
  bool resizeTimeBlock(TimeSlotResizeRequest request) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) return false;
    if (request.expectedLabel.trim().isEmpty) return false;

    final dateKey = _getDateKey(request.date);
    final daySlots = slotsForDate(request.date);
    if (daySlots.length != kDaySlotCount) return false;

    final anchorIndex = request.anchorIndex;
    if (anchorIndex < 0 || anchorIndex >= daySlots.length) return false;
    final range = findTimeBlockRange(daySlots, anchorIndex);
    if (range == null) return false;

    final first = daySlots[range.start];
    if (first.isFromCalendar) return false;
    // UI 传回的范围和身份只用来校验，真正的位置以当前数据为准
    if (range.start != request.expectedStart ||
        range.end != request.expectedEnd ||
        first.label != request.expectedLabel ||
        first.categoryId != request.expectedCategoryId ||
        first.color != request.expectedColor) {
      return false;
    }

    final target = clampTimeBlockResizeTarget(
      edge: request.edge,
      originalStart: range.start,
      originalEnd: range.end,
      targetIndex: request.targetIndex,
      slotCount: daySlots.length,
    );
    final newStart =
        request.edge == TimeSlotResizeEdge.start ? target : range.start;
    final newEnd = request.edge == TimeSlotResizeEdge.end ? target : range.end;
    if (newStart == range.start && newEnd == range.end) return false;

    _saveSnapshot(dateKey);

    final now = DateTime.now();
    // 先给被裁掉的那一端写墓碑
    for (var index = range.start; index <= range.end; index++) {
      if (index < newStart || index > newEnd) {
        _clearSlotAt(daySlots, index, markDeleted: true);
      }
    }
    // 再按新范围写入（含被覆盖的相邻记录）
    for (var index = newStart; index <= newEnd; index++) {
      daySlots[index].recorded = true;
      daySlots[index].label = request.expectedLabel;
      daySlots[index].categoryId = request.expectedCategoryId;
      daySlots[index].color = request.expectedColor;
      daySlots[index].isFromCalendar = false;
      daySlots[index].calendarEventId = null;
      daySlots[index].modifiedAt = now;
      daySlots[index].deletedAt = null;
    }

    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    if (dateKey == _getDateKey(_currentDate)) {
      _markPendingSync();
      _scheduleCalendarSync();
    } else {
      _markPendingSync(dateKey);
    }
    _scheduleDataSave();
    notifyListeners();
    return true;
  }

  /// 应用语音解析出的日程草稿。
  ///
  /// 已匹配事件时沿用已有分类 ID；未匹配时只写入一次性标签，不把临时事件
  /// 添加到分类列表。真正的槽位写入仍复用 [assignCategoryToSlots]，因此会
  /// 进入同一套撤销、持久化和同步流程。
  VoiceScheduleApplyResult applyVoiceSchedule(
    VoiceScheduleDraft draft, {
    VoiceScheduleConflictMode mode = VoiceScheduleConflictMode.fillEmptyOnly,
  }) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) {
      return const VoiceScheduleApplyResult(
        appliedSlotCount: 0,
        conflictCount: 0,
      );
    }

    final targetDate = DateTime(
      draft.date.year,
      draft.date.month,
      draft.date.day,
    );
    final daySlots = slotsForDate(targetDate);
    final plan = VoiceScheduleSlotPlanner.plan(
      slots: daySlots,
      draft: draft,
      mode: mode,
    );
    if (plan.indicesToApply.isEmpty) {
      return VoiceScheduleApplyResult(
        appliedSlotCount: 0,
        conflictCount: plan.conflictCount,
      );
    }

    final matchedCategory = draft.categoryId == null
        ? null
        : _categories.cast<Category?>().firstWhere(
              (category) => category?.id == draft.categoryId,
              orElse: () => null,
            );
    final category = matchedCategory == null
        ? Category(
            name: draft.label,
            color: AppSemanticColors.neutral,
          )
        : Category(
            id: matchedCategory.id,
            name: draft.label,
            color: matchedCategory.color,
          );

    assignCategoryToSlots(
      plan.indicesToApply,
      category,
      date: targetDate,
    );
    return VoiceScheduleApplyResult(
      appliedSlotCount: plan.indicesToApply.length,
      conflictCount: plan.conflictCount,
    );
  }

  /// 是否已登录可同步的 Google 日历账号
  bool get canSyncToCalendar =>
      googleCalendarSyncEnabled && GoogleCalendarService.isSignedIn;

  /// 走防抖自动同步（待同步标记由调用方在 _saveData 前写入）
  void _scheduleCalendarSync() {
    synchronizeCalendar(delay: true);
  }

  // --- 飞书日历同步（单向：时间块 → 飞书） ---

  Timer? _feishuCalendarTimer;
  final Set<String> _pendingFeishuDateKeys = {};

  /// 上一轮推送失败（网络类，非授权失效）的日期，等 [_feishuRetryDelay] 后再推。
  /// 失败后必须保留：否则那条编辑在飞书上永久丢失，只能等下次再编辑那天。
  final Set<String> _retryFeishuDateKeys = {};
  Timer? _feishuRetryTimer;

  /// 正在推送的日期。它们已经不在待推集合里，落盘时必须并回来，否则这一轮
  /// flush 期间新排队的编辑会把它们的磁盘记录冲掉，进程被杀就永久丢失。
  final Set<String> _feishuInFlightDateKeys = {};
  bool _feishuSyncing = false;
  int _feishuSyncGeneration = 0;
  bool? _feishuAutoSyncCache;

  /// 授权失效（含令牌缺权限）后停推，直到重新授权 / 重启 / 切身份。
  /// 停推期间不能把待推日期写空，否则那些日期再也补不回来。
  bool _feishuAuthLost = false;

  /// 上一次记录过的“跳过推送”原因。手动批量同步占线时这个入口每 3 秒进一次，
  /// 只在原因变化时写日志，否则运行日志会被重复行淹没。
  String? _feishuSkipLogReason;

  /// 每个待推日期的入队原因。批量开始日志只汇总一次原因，避免分类改名等
  /// 批量操作把几百行“入队”日志塞进运行日志。
  final Map<String, String> _feishuEnqueueReasons = {};

  /// 落盘用的完整待推集合：在途 + 新排队 + 等待重试。
  Set<String> get _feishuPendingForDisk => {
        ..._feishuInFlightDateKeys,
        ..._pendingFeishuDateKeys,
        ..._retryFeishuDateKeys,
      };

  /// 自动同步开关；null 表示还没从本地读过。
  bool get feishuAutoSyncEnabled => _feishuAutoSyncCache ?? false;

  DiaryKind? get _feishuKind => _hasSelectedScheduleUser ? _scheduleUser : null;

  Future<void> setFeishuAutoSyncEnabled(bool enabled) async {
    final droppedPending = enabled ? 0 : _feishuPendingForDisk.length;
    _feishuAutoSyncCache = enabled;
    final kind = _feishuKind;
    if (kind != null) {
      await FeishuCredentialStore.saveAutoSync(kind, enabled);
      // 开关也写进同步仓库：另一台设备第一次打开时直接继承，不用再拨一次。
      unawaited(_publishFeishuAutoSync(kind, enabled));
    }
    if (enabled) {
      _feishuAuthLost = false;
      _scheduleFeishuFlush();
    } else {
      _feishuCalendarTimer?.cancel();
      _feishuCalendarTimer = null;
      _feishuRetryTimer?.cancel();
      _feishuRetryTimer = null;
      _pendingFeishuDateKeys.clear();
      _retryFeishuDateKeys.clear();
      _feishuInFlightDateKeys.clear();
      _feishuEnqueueReasons.clear();
      _feishuSyncGeneration++;
    }
    feishuLog(
      '飞书自动同步${enabled ? '已开启' : '已关闭'}'
      '（身份 ${kind?.code ?? '未选'}）'
      '${droppedPending > 0 ? '，丢弃 $droppedPending 天待推' : ''}',
    );
    notifyListeners();
  }

  Future<void> _publishFeishuAutoSync(DiaryKind kind, bool enabled) async {
    try {
      await FeishuOAuthService().publishAutoSync(kind, enabled);
    } catch (e, stackTrace) {
      // 只影响另一台设备能不能继承开关，本机照常同步。
      feishuLogWarning(
        '飞书自动同步开关没能写进同步仓库',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 设置页从同步仓库拉回授权后调用：本机缓存可能还是旧值（另一台设备
  /// 开着自动同步时本机刚继承过来），重新读一遍，变成开着就补上待推日期。
  Future<void> refreshFeishuAutoSyncFromStore() async {
    final kind = _feishuKind;
    if (kind == null || _isDisposed) return;
    final bool enabled;
    try {
      enabled = await FeishuCredentialStore.loadAutoSync(kind);
    } catch (_) {
      return;
    }
    if (_isDisposed || _feishuAutoSyncCache == enabled) return;
    _feishuAutoSyncCache = enabled;
    if (enabled) {
      _feishuAuthLost = false;
      await resumeFeishuSyncAfterAuth();
    }
    if (!_isDisposed) notifyListeners();
  }

  /// 重新授权成功后调用：解除停推，把磁盘上留着的待推日期重新排上。
  Future<void> resumeFeishuSyncAfterAuth() async {
    _feishuAuthLost = false;
    _feishuSkipLogReason = null;
    final kind = _feishuKind;
    if (kind == null) return;
    final stored = await FeishuCredentialStore.loadPendingDates(kind);
    if (stored.isNotEmpty) {
      _pendingFeishuDateKeys.addAll(stored);
      feishuLog('飞书授权恢复：重新排队 ${stored.length} 天待推');
    }
    if (_pendingFeishuDateKeys.isNotEmpty) _scheduleFeishuFlush();
  }

  /// 本地编辑后排队；真正推送在 [_feishuCalendarDebounce] 之后。
  void _markFeishuCalendarPending(String dateKey, {String reason = '本地编辑'}) {
    if (_isDisposed || _feishuKind == null) return;
    if (_feishuAutoSyncCache == false) return;
    final wasEmpty = _pendingFeishuDateKeys.isEmpty;
    _feishuEnqueueReasons[dateKey] = reason;
    final added = _pendingFeishuDateKeys.add(dateKey);
    if (added && wasEmpty) {
      feishuLog(
        '飞书待推入队 $dateKey（$reason），队列 ${_pendingFeishuDateKeys.length} 天',
      );
    }
    if (wasEmpty) {
      // 只在新一轮排队时落盘，避免连续拖拽时反复写偏好设置。
      // 写完整集合而不是这一个日期：否则会把正在推送的那批日期从磁盘上抹掉。
      final kind = _feishuKind;
      if (kind != null) {
        unawaited(
          FeishuCredentialStore.savePendingDates(kind, _feishuPendingForDisk),
        );
      }
    }
    _scheduleFeishuFlush();
  }

  /// 远端内容真的改动了本地时，把这一天重新排进飞书待推队列。
  ///
  /// 飞书是「全天镜像」：本地快照缺某条日程就会把它当孤儿删掉。另一台设备的
  /// 修改只能从同步仓库拉回来；拉回来不补推，飞书就会一直缺着（或一直留着
  /// 已删的日程）。每次远端落地都触发一次幂等重推，多设备才能最终收敛。
  void _markFeishuPendingAfterRemoteApply(String dateKey) {
    if (_remoteViewEnabled) return;
    _markFeishuCalendarPending(dateKey, reason: '远端合并');
  }

  void _scheduleFeishuFlush() {
    _feishuCalendarTimer?.cancel();
    _feishuCalendarTimer = Timer(_feishuCalendarDebounce, () {
      _feishuCalendarTimer = null;
      unawaited(_flushPendingFeishuSync());
    });
  }

  /// 把排队的日期推到飞书。同一时刻只跑一个；期间新来的编辑会再排一轮。
  Future<void> _flushPendingFeishuSync() async {
    try {
      await _flushPendingFeishuSyncUnsafe();
    } catch (e, stackTrace) {
      // 测试环境没有偏好设置/钥匙串插件，或网络层异常：不能让它冒成未捕获异常。
      _appLogService.warning(
        '飞书自动同步失败',
        source: 'feishu_calendar',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 跳过推送的原因只在变化时记一条：手动同步占线时这里每 3 秒会进来一次。
  void _logFeishuSkip(String reason) {
    if (_feishuSkipLogReason == reason) return;
    _feishuSkipLogReason = reason;
    feishuLog('飞书自动推送跳过：$reason');
  }

  Future<void> _flushPendingFeishuSyncUnsafe() async {
    if (_isDisposed || _feishuSyncing) return;
    if (_feishuAuthLost) {
      _logFeishuSkip('授权已失效，等待重新授权');
      return;
    }
    final kind = _feishuKind;
    if (kind == null || _pendingFeishuDateKeys.isEmpty) return;
    _feishuAutoSyncCache ??= await FeishuCredentialStore.loadAutoSync(kind);
    if (_feishuAutoSyncCache != true) {
      final dropped = _feishuPendingForDisk.length;
      _pendingFeishuDateKeys.clear();
      _retryFeishuDateKeys.clear();
      if (dropped > 0) {
        _logFeishuSkip('自动同步开关已关闭，丢弃 $dropped 天待推');
      }
      return;
    }
    if (await FeishuCredentialStore.loadTokens(kind) == null) {
      // 本机还没授权：同一身份的其它设备授权过就直接继承，不必先打开设置页。
      final tokenResult = await FeishuOAuthService().ensureAccessToken(kind);
      if (tokenResult.tokens == null) {
        _logFeishuSkip('拿不到飞书令牌：${tokenResult.error ?? '本机未授权'}');
        return;
      }
    }
    if (_isDisposed) return;
    if (_feishuSyncService.syncing) {
      // 手动全量同步正在进行，等它结束再推，避免两边同时建出重复日程。
      _logFeishuSkip('手动批量同步进行中，等它结束再推');
      _scheduleFeishuFlush();
      return;
    }

    _feishuSyncing = true;
    _feishuSkipLogReason = null;
    final startedAt = DateTime.now();
    final generation = _feishuSyncGeneration;
    final dates = _pendingFeishuDateKeys.toList()..sort();
    _pendingFeishuDateKeys.clear();
    _feishuInFlightDateKeys.addAll(dates);
    final failed = <String>[];
    var succeeded = 0;
    var skippedNoSlots = 0;
    final reasonCounts = <String, int>{};
    for (final key in dates) {
      final reason = _feishuEnqueueReasons.remove(key) ?? '离线补推';
      reasonCounts.update(reason, (value) => value + 1, ifAbsent: () => 1);
    }
    feishuLog(
      '飞书自动推送开始：${dates.length} 天（身份 ${kind.code}）'
      '，入队原因 ${reasonCounts.entries.map((e) => '${e.key} ${e.value}').join('、')}',
    );
    await FeishuCredentialStore.savePendingDates(
      kind,
      _feishuPendingForDisk,
    );
    try {
      for (final dateKey in dates) {
        if (_isDisposed || generation != _feishuSyncGeneration) break;
        final date = _parseFeishuDateKey(dateKey);
        final slots = _dailySlots[dateKey];
        if (date == null || slots == null) {
          skippedNoSlots++;
          continue;
        }
        final outcome = await _feishuSyncService.syncDay(
          kind: kind,
          date: date,
          slots: slots,
        );
        if (outcome.success) {
          succeeded++;
        } else {
          feishuLogWarning(
            '飞书自动同步失败：$dateKey · ${outcome.message ?? '未知原因'}',
          );
          if (outcome.needReauth) {
            _pauseFeishuQueueAfterAuthLoss();
            break;
          }
          // 网络类失败：不能把日期丢掉，否则那天的编辑在飞书上永久缺失。
          failed.add(dateKey);
        }
      }
    } finally {
      _feishuSyncing = false;
      _feishuInFlightDateKeys.clear();
      // 这一轮已经推完（或被打断），磁盘上留还没推的日期与等待重试的日期。
      // 授权失效时内存队列已清空，写盘会把待补推的日期抹掉，必须跳过。
      if (!_isDisposed && !_feishuAuthLost) {
        _retryFeishuDateKeys.addAll(failed);
        await FeishuCredentialStore.savePendingDates(
          kind,
          _feishuPendingForDisk,
        );
      }
    }
    if (!_feishuAuthLost) {
      feishuLog(
        '飞书自动推送结束：成功 $succeeded/${dates.length} 天'
        '${failed.isEmpty ? '' : '，失败 ${failed.length} 天'}'
        '${skippedNoSlots > 0 ? '，无数据跳过 $skippedNoSlots 天' : ''}'
        '，耗时 ${DateTime.now().difference(startedAt).inSeconds}s',
      );
    }
    if (!_feishuAuthLost && failed.isNotEmpty) {
      feishuLog(
        '飞书自动推送等待重试：${failed.length} 天'
        '（${_feishuRetryDelay.inSeconds}s 后）',
      );
      _scheduleFeishuRetry();
    }
    if (!_feishuAuthLost && _pendingFeishuDateKeys.isNotEmpty) {
      _scheduleFeishuFlush();
    }
  }

  /// 推送失败后延迟重投。
  ///
  /// 不用 3 秒防抖重试：网络持续不可用时每 3 秒打一次接口没有意义，还会
  /// 反复唤醒。固定间隔重试，期间新的编辑仍走正常的 3 秒队列。
  void _scheduleFeishuRetry() {
    if (_isDisposed) return;
    _feishuRetryTimer?.cancel();
    _feishuRetryTimer = Timer(_feishuRetryDelay, () {
      _feishuRetryTimer = null;
      if (_isDisposed || _feishuAuthLost) return;
      if (_retryFeishuDateKeys.isEmpty) return;
      _pendingFeishuDateKeys.addAll(_retryFeishuDateKeys);
      _retryFeishuDateKeys.clear();
      unawaited(_flushPendingFeishuSync());
    });
  }

  /// 启动时的飞书自检。
  ///
  /// 顺序很重要：先把同一身份在仓库里的授权（含自动同步开关）继承下来，
  /// 否则本机第一次运行时会因为「没有令牌 / 开关是关的」把待推日期丢掉。
  Future<void> _bootstrapFeishuCalendar() async {
    final kind = _feishuKind;
    if (kind == null) return;
    try {
      if (await FeishuCredentialStore.loadTokens(kind) == null) {
        final adopted = await FeishuOAuthService().syncFromRemote(kind);
        if (adopted) feishuLog('启动时从同步仓库继承了飞书授权');
      }
    } catch (e, stackTrace) {
      feishuLogWarning(
        '启动时继承飞书授权失败',
        error: e,
        stackTrace: stackTrace,
      );
    }
    await _restoreFeishuPendingDates();
    await _keepFeishuTokenAlive();
  }

  /// App 启动时补推上次没推成功的日期。
  Future<void> _restoreFeishuPendingDates() async {
    final kind = _feishuKind;
    if (kind == null) return;
    try {
      _feishuAutoSyncCache = await FeishuCredentialStore.loadAutoSync(kind);
      if (_feishuAutoSyncCache != true) return;
      final stored = await FeishuCredentialStore.loadPendingDates(kind);
      if (stored.isEmpty) return;
      _feishuAuthLost = false;
      _pendingFeishuDateKeys.addAll(stored);
      feishuLog('启动时恢复飞书待推：${stored.length} 天');
      _scheduleFeishuFlush();
    } catch (e, stackTrace) {
      feishuLogWarning(
        '读取飞书待同步日期失败',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 启动时检查一次飞书授权：access token 快过期就刷新，顺带续 30 天窗口。
  ///
  /// 不做网络请求以外的事；离线或插件不可用时静默跳过，下次启动再试。
  Future<void> _keepFeishuTokenAlive() async {
    final kind = _feishuKind;
    if (kind == null) return;
    try {
      if (await FeishuCredentialStore.loadTokens(kind) == null) return;
      final result = await FeishuOAuthService().ensureAccessToken(kind);
      // 只有真的需要重新授权才清队列；网络失败留给下次启动重试。
      if (result.tokens == null && result.needReauth) {
        _pauseFeishuQueueAfterAuthLoss();
      }
    } catch (e, stackTrace) {
      feishuLogWarning(
        '飞书授权续期失败（不影响其它同步）',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 授权失效（含令牌缺权限）时暂停推送。
  ///
  /// 只清内存队列，避免 3 秒重试空转；**磁盘上的待推日期必须保留**——
  /// 重新授权后还要靠它们补推，写空就永久丢失（权限类失败尤其常见）。
  /// 不动自动同步开关本身：重新授权后不用重启 App 就能继续同步，
  /// 期间新编辑会正常重新排队，只是推不上去。
  void _pauseFeishuQueueAfterAuthLoss() {
    final kept = _feishuPendingForDisk.length;
    _feishuAuthLost = true;
    _pendingFeishuDateKeys.clear();
    _retryFeishuDateKeys.clear();
    _feishuInFlightDateKeys.clear();
    _feishuEnqueueReasons.clear();
    feishuLog('飞书推送暂停：授权失效（$kept 天待推已保留在本地）');
    if (!_isDisposed) notifyListeners();
  }

  /// 手动补同步最近 [days] 天（含今天）。
  Future<FeishuSyncSummary?> syncFeishuRecentDays({int days = 7}) async {
    final kind = _feishuKind;
    if (kind == null) return null;
    final today = DateTime(
      _currentDate.year,
      _currentDate.month,
      _currentDate.day,
    );
    final slotsByDate = <String, List<TimeSlot>>{};
    for (var i = 0; i < days; i++) {
      final date = today.subtract(Duration(days: i));
      final key = _getDateKey(date);
      slotsByDate[key] = _dailySlots[key] ?? _generateInitialSlots();
    }
    return _feishuSyncService.syncDates(
      kind: kind,
      slotsByDate: slotsByDate,
    );
  }

  /// 手动补同步所有有记录的日期，以及以前同步过、后来被清空的日期。
  Future<FeishuSyncSummary?> syncFeishuAllRecordedDays() async {
    final kind = _feishuKind;
    if (kind == null) return null;
    final synced = (await FeishuCredentialStore.loadSyncedDates(kind)).toSet();
    final slotsByDate = <String, List<TimeSlot>>{};
    for (final key in <String>{..._dailySlots.keys, ...synced}) {
      final slots = _dailySlots[key];
      if (slots == null) {
        slotsByDate[key] = _generateInitialSlots();
      } else if (synced.contains(key) || slots.any((slot) => slot.recorded)) {
        slotsByDate[key] = slots;
      }
    }
    if (slotsByDate.isEmpty) return null;
    return _feishuSyncService.syncDates(
      kind: kind,
      slotsByDate: slotsByDate,
    );
  }

  static DateTime? _parseFeishuDateKey(String key) {
    final parts = key.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }

  // --- Gitee 日程同步 ---

  StreamController<String>? _scheduleGiteeSyncController;
  Stream<String> get scheduleGiteeSyncStream {
    _scheduleGiteeSyncController ??= StreamController<String>.broadcast();
    return _scheduleGiteeSyncController!.stream;
  }

  /// 安全地向 scheduleGiteeSyncController 发送状态消息
  void _addScheduleSyncStatus(String message) {
    if (_isDisposed) return;
    final c = _scheduleGiteeSyncController;
    if (c != null && !c.isClosed) c.add(message);
  }

  void _setScheduleSyncProgress({
    required String message,
    required int completed,
    required int total,
    bool isFinished = false,
    bool isError = false,
  }) {
    if (_isDisposed) return;
    _scheduleSyncProgressClearTimer?.cancel();
    _scheduleSyncProgressClearTimer = null;
    _scheduleSyncProgress = ScheduleSyncProgress(
      message: message,
      completed: completed,
      total: total,
      isFinished: isFinished,
      isError: isError,
    );
    notifyListeners();
    if (isFinished || isError) {
      _scheduleSyncProgressClearTimer = Timer(
        Duration(seconds: isError ? 5 : 3),
        () {
          _scheduleSyncProgressClearTimer = null;
          if (_isDisposed) return;
          _scheduleSyncProgress = null;
          notifyListeners();
        },
      );
    }
  }

  void _startScheduleSyncProgress(String message, {int total = 0}) {
    _setScheduleSyncProgress(message: message, completed: 0, total: total);
  }

  void _finishScheduleSyncProgress(
    String message, {
    required int completed,
    required int total,
  }) {
    _setScheduleSyncProgress(
      message: message,
      completed: completed,
      total: total,
      isFinished: true,
    );
  }

  void _failScheduleSyncProgress(
    String message, {
    int completed = 0,
    int total = 0,
  }) {
    _setScheduleSyncProgress(
      message: message,
      completed: completed,
      total: total,
      isError: true,
    );
  }

  void _addSyncStatus(String message) {
    if (_isDisposed || _syncStatusController.isClosed) return;
    _syncStatusController.add(message);
  }

  /// 目标"本身"发生变化（新增/改名/改类别/删除）时调用。
  ///
  /// 统计结果以 `目标id_日期` 为缓存键，目标结构一变，此前缓存的所有日期都
  /// 不再可靠，因此这里必须整体失效（只改某天的时间块走 invalidateDate 即可）。
  void _invalidateTargetStats() {
    _targetStatsCache.invalidate();
  }

  Timer? _scheduleGiteeTimer;
  Timer? _scheduleAutoRefreshTimer;
  Timer? _scheduleSyncProgressClearTimer;
  ScheduleSyncProgress? _scheduleSyncProgress;
  bool _scheduleGiteeSyncing = false;
  bool _scheduleSyncChecking = false;

  /// App 是否处于前台。切后台后禁止再创建任何轮询/重试定时器——
  /// 初始化或身份切换的异步流程可能在切后台之后才跑完，不能让它把定时器装回来。
  bool _isAppForeground = true;

  /// 正在执行的后台轮询。切后台时的"有意补推"要等它释放同步锁后再执行。
  Future<bool>? _scheduleAutoRefreshInFlight;

  /// 切后台时那次"有意补推"是否还没真正执行（被轮询的同步锁挡掉了）。
  /// 置位后允许轮询收尾在后台补做一次，避免慢网络下这次补推被永久丢掉。
  bool _backgroundFlushOwed = false;

  /// 每个待同步日期欠着哪些身份的推送。桌面端待同步队列跨身份共享（本地时间块
  /// 本身也不分身份），同一天可能在两个身份下都改了且都推送失败，所以归属必须
  /// 是**日期 → 身份集合**：只记一个身份会让后来的身份覆盖掉先前的待推送状态，
  /// 先前的身份就再也补不上了。
  /// 没有记录的日期（旧版本数据、备份导入、迁移残留）视为"归属未知"，
  /// 一律不自动补推（fail-closed）。
  final Map<String, Set<String>> _pendingGiteeOwnerByDate = {};
  Future<SyncOperationResult>? _scheduleCheckFuture;
  bool _scheduleOverwriteInProgress = false;
  int _scheduleMergePullsInProgress = 0;
  int _googleCalendarPullsInProgress = 0;
  final Set<String> _pendingScheduleGiteeDateKeys = {};
  final Map<String, int> _scheduleGiteeDateRevisions = {};
  String? _lastEditedDateKey;
  ScheduleSyncProgress? get scheduleSyncProgress => _scheduleSyncProgress;
  bool get hasPendingScheduleGiteeUpload =>
      _pendingScheduleGiteeDateKeys.isNotEmpty;

  bool get hasPendingTargetsGiteeUpload {
    if (_targetsGiteePending || _targetsGiteeTimer != null) return true;
    return (_statusCoordinator
                ?.stateFor(SyncModule.targets)
                .pendingUploadCount ??
            0) >
        0;
  }

  bool get hasPendingCategoriesGiteeUpload {
    if (_categoriesGiteePending || _categoriesGiteeTimer != null) return true;
    return (_statusCoordinator
                ?.stateFor(SyncModule.categories)
                .pendingUploadCount ??
            0) >
        0;
  }

  bool get _isAnyScheduleSyncBlocked =>
      _initializationFailed ||
      !_scheduleUserLoadFinished ||
      _scheduleIdentityMutationInProgress ||
      _scheduleOverwriteJournalCleanupPending ||
      _scheduleGiteeSyncing ||
      _allScheduleSyncing ||
      _allSchedulePulling ||
      _isSyncing ||
      _scheduleOverwriteInProgress ||
      _scheduleSyncChecking ||
      _remoteViewTransitionInProgress ||
      _remoteViewEnabled ||
      _scheduleMergePullsInProgress > 0 ||
      _googleCalendarPullsInProgress > 0 ||
      _categoriesGiteeSyncing ||
      _targetsGiteeSyncing;

  /// 标记当前日期需要同步到 Gitee（带 3 秒防抖）。
  /// [dateKey] 捕获目标日期，避免防抖期间切换日期推错日期。
  /// 多日期编辑时保留所有待同步日期，避免后一次编辑取消前一次编辑。
  void _markScheduleGiteePending([String? dateKey]) {
    if (!_isScheduleReady ||
        _scheduleOverwriteJournalCleanupPending ||
        _scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    final target = dateKey ?? _getDateKey(_currentDate);
    _pendingScheduleGiteeDateKeys.add(target);
    _scheduleGiteeDateRevisions[target] =
        (_scheduleGiteeDateRevisions[target] ?? 0) + 1;
    _reportSyncPending(
      SyncModule.schedule,
      uploadCount: _pendingScheduleUploadCount,
      message: '有日程修改待上传',
      source: '日程页',
    );
    _scheduleGiteeTimer?.cancel();
    _scheduleGiteeTimer = Timer(_scheduleGiteeDebounce, () {
      _scheduleGiteeTimer = null;
      unawaited(_flushPendingScheduleGiteeSync());
    });
  }

  void _retainScheduleGiteePending(String dateKey) {
    _pendingScheduleGiteeDateKeys.add(dateKey);
    _recordPendingGiteeOwner(dateKey);
    _pendingSyncState.markGitee(dateKey);
    _syncDirty = true;
  }

  /// 返回是否真的处理了队列：
  /// true = 已推送或本就无可推；false = 被同步锁/未就绪挡下，仍需重试。
  Future<bool> _flushPendingScheduleGiteeSync() async {
    if (!_isScheduleReady) return false;
    if (_scheduleOverwriteJournalCleanupPending) return false;
    if (_pendingScheduleGiteeDateKeys.isEmpty) return true;
    if (_isAnyScheduleSyncBlocked) {
      // 后台不重试：在后台反复排 100ms 定时器等于持续唤醒，
      // 挂起的修改留给轮询收尾或回到前台后的第一轮刷新补推。
      if (!_isAppForeground) return false;
      _scheduleGiteeTimer = Timer(const Duration(milliseconds: 100), () {
        _scheduleGiteeTimer = null;
        unawaited(_flushPendingScheduleGiteeSync());
      });
      return false;
    }

    // 真的要推了：切后台那次"欠账"可以销掉。
    _backgroundFlushOwed = false;
    final targets = List<String>.from(_pendingScheduleGiteeDateKeys);
    for (final target in targets) {
      await syncScheduleToGitee(dateKey: target);
    }
    return true;
  }

  /// 只读检查当前身份的日程是否与远端一致。
  ///
  /// 先读取远端文件列表的 SHA，再只拉取新增、变化或本地发生变化的日期。
  /// 检查不会调用 push 接口；远端优先的旧条目只会安全地写回本地，避免
  /// 同步中心打开时制造提交。
  Future<SyncOperationResult> checkScheduleSyncState() {
    final ongoing = _scheduleCheckFuture;
    if (ongoing != null) return ongoing;
    final future = _checkScheduleSyncState();
    _scheduleCheckFuture = future;
    future.then<void>(
      (_) {
        if (identical(_scheduleCheckFuture, future)) {
          _scheduleCheckFuture = null;
        }
      },
      onError: (Object _, StackTrace __) {
        if (identical(_scheduleCheckFuture, future)) {
          _scheduleCheckFuture = null;
        }
      },
    );
    return future;
  }

  Future<SyncOperationResult> _checkScheduleSyncState() async {
    if (!_isInitialLoadFinished || !_scheduleUserLoadFinished) {
      return const SyncOperationResult.offline('本地同步状态仍在准备，请稍后重试');
    }
    if (_initializationFailed) {
      return SyncOperationResult.offline(
        _initializationFailureMessage ?? '本地数据未准备好，暂时无法检查',
      );
    }
    if (_isDisposed) {
      return const SyncOperationResult.failed('同步服务已结束，请重新打开应用');
    }
    if (_remoteViewEnabled) {
      return const SyncOperationResult.skipped('远程视图下不检查本地同步状态');
    }
    if (!_hasSelectedScheduleUser) {
      return const SyncOperationResult.offline('请先在“我的”中选择身份后再检查');
    }
    if (_hasScheduleSyncInFlight) {
      return const SyncOperationResult.busy('已有日程同步任务正在进行，请稍后再试');
    }

    final selectedUserCode = _scheduleUser.code;
    _scheduleSyncChecking = true;
    notifyListeners();
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        return const SyncOperationResult.offline(
          '日程远端未连接，暂时无法检查',
        );
      }

      final listResult = await _scheduleSyncDependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!_canContinueScheduleSync(selectedUserCode)) {
        return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
      }
      if (!listResult.success) {
        return SyncOperationResult.failed(
          '日程状态检查失败：${listResult.error ?? '远端日程列表不可用'}',
          pendingUploadCount: _pendingScheduleUploadCount,
        );
      }

      final remoteDates = <String>{};
      final remoteShaByDate = <String, String>{};
      for (final entry in listResult.pathShaMap.entries) {
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          entry.key,
          userCode: selectedUserCode,
        );
        if (dateKey == null || entry.value.trim().isEmpty) continue;
        remoteDates.add(dateKey);
        remoteShaByDate[dateKey] = entry.value;
      }

      final localEntriesByDate = _localScheduleEntriesByDate();
      final previousManifest =
          await ScheduleSyncManifestStore.load(selectedUserCode);
      if (!_canContinueScheduleSync(selectedUserCode)) {
        return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
      }

      final allDates = <String>{
        ...remoteDates,
        ...localEntriesByDate.keys,
        ...pendingGiteeSyncDates,
        ..._pendingScheduleGiteeDateKeys,
        ...?previousManifest?.remoteDates,
        ...?previousManifest?.localFingerprintByDate.keys,
        ...?previousManifest?.pendingKinds.keys,
      };
      final sortedDates = allDates.toList()..sort();
      final datesToInspect = <String>{};
      for (final dateKey in sortedDates) {
        if (_scheduleCheckNeedsInspection(
          dateKey: dateKey,
          previousManifest: previousManifest,
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localEntriesByDate: localEntriesByDate,
        )) {
          datesToInspect.add(dateKey);
        }
      }

      final revisionsAtStart = <String, int>{
        for (final dateKey in datesToInspect)
          dateKey: _scheduleGiteeDateRevisions[dateKey] ?? 0,
      };
      final inspected = <String, _ScheduleCheckDateResult>{};
      final inspectList = datesToInspect.toList()..sort();
      // Contents API 自身也限制并发为 4；按批次读取，避免一次打开同步中心
      // 就创建大量请求，同时保留远端检查的并发效率。
      const batchSize = 4;
      for (var offset = 0; offset < inspectList.length; offset += batchSize) {
        if (!_canContinueScheduleSync(selectedUserCode)) {
          return const SyncOperationResult.skipped('日程身份已变化，检查已取消');
        }
        final batch = inspectList.skip(offset).take(batchSize);
        final results = await Future.wait(
          batch.map(
            (dateKey) => _checkScheduleDate(
              token: token,
              userCode: selectedUserCode,
              dateKey: dateKey,
              remoteDates: remoteDates,
              remoteShaByDate: remoteShaByDate,
              localEntries: localEntriesByDate[dateKey] ?? const [],
            ),
          ),
        );
        for (var index = 0; index < results.length; index++) {
          inspected[inspectList[offset + index]] = results[index];
        }
      }

      final pendingKinds = <String, String>{
        ...?previousManifest?.pendingKinds,
      };
      pendingKinds.removeWhere((dateKey, _) => !allDates.contains(dateKey));
      var localChanged = false;
      final failedDetails = <String>[];

      for (final dateKey in inspectList) {
        final result = inspected[dateKey];
        if (result == null) continue;
        pendingKinds.remove(dateKey);
        if (result.error != null) {
          pendingKinds[dateKey] = 'error';
          failedDetails.add('$dateKey：${result.error}');
          continue;
        }

        final revisionChanged = (_scheduleGiteeDateRevisions[dateKey] ?? 0) !=
            revisionsAtStart[dateKey];
        if (revisionChanged) {
          pendingKinds[dateKey] = 'upload';
          _markScheduleGiteePendingWithoutScheduling(dateKey);
          continue;
        }

        if (result.pendingKind != null) {
          pendingKinds[dateKey] = result.pendingKind!;
          _markScheduleGiteePendingWithoutScheduling(dateKey);
          continue;
        }

        if (result.remoteAuthoritativeEntries != null) {
          final daySlots =
              _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
          _applyScheduleEntriesToSlots(
            daySlots,
            result.remoteAuthoritativeEntries!,
          );
          _markSlotsDirty(dateKey);
          _targetStatsCache.invalidateDate(dateKey);
          _markFeishuPendingAfterRemoteApply(dateKey);
          localChanged = true;
        }
        _clearScheduleGiteePendingWithoutScheduling(
          dateKey,
          userCode: selectedUserCode,
        );
        if (result.remoteSha != null && remoteDates.contains(dateKey)) {
          remoteShaByDate[dateKey] = result.remoteSha!;
        }
      }

      // 检查过程中如果用户编辑了新日期，不能让本次检查覆盖它的缓存事实。
      // 这些日期会在下一次检查中继续作为增量目标。
      for (final dateKey in <String>{
        ...pendingGiteeSyncDates,
        ..._pendingScheduleGiteeDateKeys,
      }) {
        pendingKinds.putIfAbsent(dateKey, () => 'upload');
      }

      if (localChanged) _syncDirty = true;
      if (localChanged || _syncDirty) {
        final saved = await _saveData();
        if (!_canContinueScheduleSync(selectedUserCode) || !saved) {
          return const SyncOperationResult.failed('日程状态检查后的本地保存失败');
        }
        notifyListeners();
      }

      final finalLocalEntriesByDate = _localScheduleEntriesByDate();
      final finalDates = <String>{
        ...allDates,
        ...finalLocalEntriesByDate.keys,
        ...pendingKinds.keys,
      };
      final localFingerprintByDate = <String, String>{
        for (final dateKey in finalDates)
          dateKey: scheduleEntriesFingerprint(
            finalLocalEntriesByDate[dateKey] ?? const [],
          ),
      };
      final manifestSaved = await ScheduleSyncManifestStore.save(
        selectedUserCode,
        ScheduleSyncManifest(
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localFingerprintByDate: localFingerprintByDate,
          pendingKinds: pendingKinds,
        ),
      );
      if (!manifestSaved) {
        _appLogService.warning(
          '日程状态检查基线保存失败，下次将重新检查变化日期',
          source: 'schedule_sync',
        );
      }

      final pendingUploadCount =
          pendingKinds.values.where((kind) => kind == 'upload').length;
      if (failedDetails.isNotEmpty) {
        return SyncOperationResult.failed(
          '日程状态检查失败：${failedDetails.length} 天无法确认',
          pendingUploadCount: pendingUploadCount,
          details: failedDetails.take(10).toList(growable: false),
        );
      }
      if (pendingUploadCount > 0) {
        final pendingDates = pendingKinds.entries
            .where((entry) => entry.value == 'upload')
            .map((entry) => entry.key)
            .take(10)
            .toList(growable: false);
        return SyncOperationResult.pending(
          '发现 $pendingUploadCount 天本地日程待同步',
          pendingUploadCount: pendingUploadCount,
          details: pendingDates,
        );
      }
      return const SyncOperationResult.success(
        message: '已确认本地与远端日程一致',
      );
    } catch (error, stackTrace) {
      _recordAppError('日程状态检查失败', error, stackTrace);
      return SyncOperationResult.failed('日程状态检查失败：$error');
    } finally {
      _scheduleSyncChecking = false;
      notifyListeners();
    }
  }

  /// 序列化本地日程。传 [onlyDates] 时只处理这些日期——后台轮询只关心可见
  /// 日期与本次对账过的日期，没必要把全部历史日期都序列化一遍。
  Map<String, List<Map<String, dynamic>>> _localScheduleEntriesByDate({
    Set<String>? onlyDates,
  }) {
    final result = <String, List<Map<String, dynamic>>>{};
    for (final entry in _dailySlots.entries) {
      final dateKey = _normalizeDateKey(entry.key);
      if (onlyDates != null && !onlyDates.contains(dateKey)) continue;
      final serialized = _serializeRecordedSlots(entry.value);
      if (serialized.isNotEmpty) result[dateKey] = serialized;
    }
    return result;
  }

  bool _scheduleCheckNeedsInspection({
    required String dateKey,
    required ScheduleSyncManifest? previousManifest,
    required Set<String> remoteDates,
    required Map<String, String> remoteShaByDate,
    required Map<String, List<Map<String, dynamic>>> localEntriesByDate,
  }) {
    if (previousManifest == null) return true;
    if (previousManifest.pendingKinds[dateKey] == 'error') return true;

    final hadRemote = previousManifest.remoteDates.contains(dateKey);
    final hasRemote = remoteDates.contains(dateKey);
    if (hadRemote != hasRemote) return true;
    if (hasRemote &&
        previousManifest.remoteShaByDate[dateKey] != remoteShaByDate[dateKey]) {
      return true;
    }

    final currentFingerprint = scheduleEntriesFingerprint(
      localEntriesByDate[dateKey] ?? const [],
    );
    if (previousManifest.localFingerprintByDate[dateKey] !=
        currentFingerprint) {
      return true;
    }

    final wasKnown = previousManifest.remoteDates.contains(dateKey) ||
        previousManifest.localFingerprintByDate.containsKey(dateKey) ||
        previousManifest.pendingKinds.containsKey(dateKey);
    return !wasKnown;
  }

  Future<_ScheduleCheckDateResult> _checkScheduleDate({
    required String token,
    required String userCode,
    required String dateKey,
    required Set<String> remoteDates,
    required Map<String, String> remoteShaByDate,
    required List<Map<String, dynamic>> localEntries,
  }) async {
    List<Map<String, dynamic>> remoteEntries = const [];
    String? remoteSha;
    if (remoteDates.contains(dateKey)) {
      final pullResult = await _scheduleSyncDependencies.pullDay(
        token: token,
        dateKey: dateKey,
        userCode: userCode,
      );
      if (pullResult.notFound) {
        return const _ScheduleCheckDateResult(
          error: '远端文件在检查过程中消失，请重试',
        );
      }
      if (!pullResult.success || pullResult.content == null) {
        return _ScheduleCheckDateResult(
          error: pullResult.error ?? '远端日程读取失败',
        );
      }
      final parsed = parseScheduleContent(pullResult.content);
      if (!parsed.isValid) {
        return _ScheduleCheckDateResult(
          error: parsed.error ?? '远端日程格式异常',
        );
      }
      remoteEntries = parsed.slots;
      remoteSha = pullResult.sha ?? remoteShaByDate[dateKey];
    }

    final merged = mergeScheduleSlots(
      localEntries: localEntries,
      remoteEntries: remoteEntries,
    );
    if (scheduleSlotsEquivalent(merged, remoteEntries)) {
      return _ScheduleCheckDateResult(
        remoteAuthoritativeEntries:
            scheduleSlotsEquivalent(merged, localEntries) ? null : merged,
        remoteSha: remoteSha,
      );
    }
    return _ScheduleCheckDateResult(
      pendingKind: 'upload',
      remoteSha: remoteSha,
    );
  }

  void _markScheduleGiteePendingWithoutScheduling(String dateKey) {
    // 归属必须先记：这一天可能已经在共享队列里（属于别的身份），
    // 但当前身份同样欠着它——比如远端文件被删时也要能自动重建。
    _recordPendingGiteeOwner(dateKey);
    // 注意：PendingSyncState.giteeDates 是不可变视图，必须走 markGitee；
    // 直接 .add 会抛 UnsupportedError，让同步中心的状态检查整段失败。
    if (_pendingSyncState.giteeDates.contains(dateKey)) return;
    _pendingSyncState.markGitee(dateKey);
    _syncDirty = true;
  }

  /// 记下这个待同步日期属于哪个身份。
  ///
  /// 桌面端待同步队列跨身份共享：没有归属就无法判断能不能自动补推，切到另一个
  /// 身份后会把旧身份待推送的日期推进新身份的命名空间。
  void _recordPendingGiteeOwner(String dateKey) {
    if (!_hasSelectedScheduleUser) return;
    final owners =
        _pendingGiteeOwnerByDate.putIfAbsent(dateKey, () => <String>{});
    if (!owners.add(_scheduleUser.code)) return;
    _syncDirty = true;
  }

  /// 解除某个身份对某天的待推送归属。
  ///
  /// 返回 `removed`（是否真的解除过）与 `empty`（解除后是否已没有任何身份欠着
  /// 这一天）。只有 `empty` 时才能把该天从共享待同步队列里摘掉。
  ({bool removed, bool empty}) _releasePendingGiteeOwner(
    String dateKey,
    String userCode,
  ) {
    final owners = _pendingGiteeOwnerByDate[dateKey];
    if (owners == null) return (removed: false, empty: true);
    final removed = owners.remove(userCode);
    if (owners.isEmpty) _pendingGiteeOwnerByDate.remove(dateKey);
    return (removed: removed, empty: owners.isEmpty);
  }

  /// 清除某天在 [userCode] 身份下的待推送状态。
  /// 只有这一天不再欠任何身份时，才把它从共享待同步队列里摘掉。
  void _clearScheduleGiteePendingWithoutScheduling(
    String dateKey, {
    String? userCode,
  }) {
    final release = _releasePendingGiteeOwner(
      dateKey,
      userCode ?? _scheduleUser.code,
    );
    var changed =
        _pendingScheduleGiteeDateKeys.remove(dateKey) || release.removed;
    if (release.empty && _pendingSyncState.giteeDates.contains(dateKey)) {
      _pendingSyncState.clearGitee(dateKey);
      changed = true;
    }
    if (changed) _syncDirty = true;
  }

  /// 推送指定日期日程到 Gitee（每人独立文件）
  Future<void> syncScheduleToGitee({String? dateKey}) async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress) {
      return;
    }
    if (_remoteViewEnabled) {
      // 远程视图下本地是对方数据，禁止推送覆盖自己的文件
      _addScheduleSyncStatus('远程视图下不推送');
      return;
    }
    if (!_hasSelectedScheduleUser) {
      _addScheduleSyncStatus('请先选择身份');
      return;
    }
    if (_scheduleOverwriteInProgress || _remoteViewTransitionInProgress) return;
    final effectiveDateKey = dateKey ?? _getDateKey(_currentDate);
    final syncRevision = _scheduleGiteeDateRevisions[effectiveDateKey] ?? 0;
    final selectedUserCode = _scheduleUser.code;
    if (_isAnyScheduleSyncBlocked) {
      return;
    }
    _scheduleGiteeSyncing = true;
    _reportSyncBegin(
      SyncModule.schedule,
      message: '正在同步日程 $effectiveDateKey',
      scope: selectedUserCode,
      source: '日程页',
    );
    _startScheduleSyncProgress('正在同步日程 $effectiveDateKey', total: 1);
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        _addScheduleSyncStatus('未配置同步 Token');
        _addSyncStatus("未配置同步 Token");
        _failScheduleSyncProgress('同步失败：未配置同步 Token');
        _reportSyncResult(
          SyncModule.schedule,
          const SyncOperationResult.offline(
            '日程远端未连接，本地修改会保留',
            pendingUploadCount: 1,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
        return;
      }

      final slots = _dailySlots[effectiveDateKey] ??= _generateInitialSlots();

      _addScheduleSyncStatus('同步中...');
      _setScheduleSyncProgress(
        message: '正在同步日程 $effectiveDateKey',
        completed: 0,
        total: 1,
      );
      if (!_syncStatusController.isClosed) {
        _addSyncStatus("SYNCING");
      }
      final ok = await _pushScheduleDay(
        effectiveDateKey,
        slots,
        userCode: selectedUserCode,
        token: token,
        expectedRevision: syncRevision,
      );
      if (!_canContinueScheduleSync(selectedUserCode)) return;
      if (ok) {
        _addScheduleSyncStatus('已同步');
        _finishScheduleSyncProgress(
          '日程同步完成：$effectiveDateKey',
          completed: 1,
          total: 1,
        );
        if ((_scheduleGiteeDateRevisions[effectiveDateKey] ?? 0) ==
            syncRevision) {
          _pendingScheduleGiteeDateKeys.remove(effectiveDateKey);
          _clearPendingGiteeForDate(effectiveDateKey, selectedUserCode);
        }
        if (!_syncStatusController.isClosed) {
          _addSyncStatus("日程同步成功");
        }
        _reportSyncResult(
          SyncModule.schedule,
          SyncOperationResult.success(
            message: '日程同步完成：$effectiveDateKey',
            pendingUploadCount: _pendingScheduleUploadCount,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
        Future.delayed(const Duration(seconds: 3), () {
          _addScheduleSyncStatus('');
        });
      } else {
        _addScheduleSyncStatus('同步失败');
        _failScheduleSyncProgress(
          '日程同步失败：$effectiveDateKey',
          completed: 0,
          total: 1,
        );
        if (!_syncStatusController.isClosed) {
          _addSyncStatus("日程同步失败");
        }
        _reportSyncResult(
          SyncModule.schedule,
          SyncOperationResult.failed(
            '日程同步失败：$effectiveDateKey',
            pendingUploadCount: 1,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
      }
    } catch (e, stackTrace) {
      _addScheduleSyncStatus('同步失败: $e');
      _failScheduleSyncProgress('日程同步失败：$e', completed: 0, total: 1);
      _recordAppError('日程同步失败', e, stackTrace);
      if (!_syncStatusController.isClosed) {
        _addSyncStatus("日程同步失败: $e");
      }
      _reportSyncResult(
        SyncModule.schedule,
        SyncOperationResult.failed(
          '日程同步失败：$e',
          pendingUploadCount: 1,
        ),
        scope: selectedUserCode,
        source: '日程页',
      );
    } finally {
      if (_scheduleSyncProgress != null &&
          !_scheduleSyncProgress!.isFinished &&
          !_scheduleSyncProgress!.isError) {
        _failScheduleSyncProgress('日程同步已取消', completed: 0, total: 1);
      }
      _scheduleGiteeSyncing = false;
      if (!_syncStatusController.isClosed) {
        _addSyncStatus("IDLE");
      }
    }
  }

  /// 推送单个日期日程到 Gitee：先拉取远端 → 槽位级"后写覆盖"合并 → 推送。
  /// 合并结果与远端槽位内容一致时不推送（避免只刷新同步就产生无意义的
  /// `updated_at` 提交），但仍会把远端的新内容写回本地。
  /// 推送成功后把合并结果写回本地，保证本地与远端一致。
  Future<bool> _pushScheduleDay(
    String dateKey,
    List<TimeSlot> slots, {
    String? userCode,
    String? token,
    int? expectedRevision,
  }) async {
    return _pushScheduleDayForUser(
      dateKey,
      slots,
      userCode: userCode ?? _scheduleUser.code,
      token: token,
      expectedRevision: expectedRevision,
    );
  }

  Future<bool> _pushScheduleDayForUser(
    String dateKey,
    List<TimeSlot> slots, {
    required String userCode,
    String? token,

    /// 调用方在推送开始前记录的编辑版本号；用于判断推送期间用户是否又改了
    /// 这一天（决定能不能把本地指纹写进同步基线）。
    int? expectedRevision,
  }) async {
    if (!_canContinueScheduleSync(userCode)) return false;
    final resolvedToken = token ?? await _scheduleSyncDependencies.loadToken();
    if (!_canContinueScheduleSync(userCode) ||
        resolvedToken == null ||
        resolvedToken.isEmpty) {
      return false;
    }

    final localEntries = _serializeRecordedSlots(slots);

    final userLabel = userCode == DiaryKind.g.code ? '乖乖' : '晶晶';

    // 1) 拉取远端
    final pullDay = _scheduleSyncDependencies.pullDay;
    final pullResult = await pullDay(
      token: resolvedToken,
      dateKey: dateKey,
      userCode: userCode,
    );
    if (!_canContinueScheduleSync(userCode)) return false;
    if (!pullResult.success && !pullResult.notFound) {
      // 远端读不到（网络/限流/权限）时不能当成"远端为空"继续推送，
      // 否则会用本地内容覆盖远端的更新。
      _addScheduleSyncStatus('远端日程读取失败（$dateKey），已中止同步');
      _appLogService.warning(
        '日程推送中止：$dateKey 远端读取失败：${pullResult.error ?? '未知错误'}',
        source: 'schedule_sync',
      );
      return false;
    }
    final remoteContent = pullResult.success ? pullResult.content : null;
    // 把这次读取到的版本交给写入端做乐观并发校验：从读到写之间若远端被
    // 别的设备改过，服务端会拒绝写入，而不是静默覆盖掉对方的更新。
    final expectedSha = pullResult.success ? pullResult.sha : null;
    final remoteWasNotFound = pullResult.notFound;

    // 2) 合并（后写覆盖：同槽 ts 大者胜，仅一侧有则保留）
    final remote = parseScheduleContent(remoteContent);
    if (!remote.isValid) {
      // 远端含有非法记录（如 l:null 空标签）：拒绝本次推送，
      // 不应用、不合并、不上传，保留待同步状态，避免把坏数据继续传播。
      _addScheduleSyncStatus('远端日程数据异常（$dateKey）：${remote.error}，已中止同步');
      _appLogService.warning(
        '日程推送中止：$dateKey 远端数据异常：${remote.error}',
        source: 'schedule_sync',
      );
      return false;
    }
    final merged = scheduleEntriesForPush(
      localEntries: localEntries,
      remoteEntries: remote.slots,
    );
    final mergedError = scheduleDayEntriesError(merged);
    if (mergedError != null) {
      // 兜底：合并结果含非法记录则绝不上传。
      _addScheduleSyncStatus('合并结果数据异常（$dateKey）：$mergedError，已中止同步');
      _appLogService.warning(
        '日程推送中止：$dateKey 合并结果异常：$mergedError',
        source: 'schedule_sync',
      );
      return false;
    }

    // 3) 内容判定：合并结果与远端槽位内容一致时，这次同步不会改变远端内容
    //    （例如只重跑了一次同步或失败重试）。此时不上传、不产生新提交、保留
    //    远端原有的 updated_at，只在本地缺少远端新内容时把内容写回本地。
    if (scheduleSlotsEquivalent(merged, remote.slots)) {
      final latestLocal = _serializeRecordedSlots(slots);
      final finalEntries = mergeScheduleSlots(
        localEntries: latestLocal,
        remoteEntries: merged,
      );
      if (!scheduleSlotsEquivalent(finalEntries, latestLocal)) {
        // 远端有本地缺失的新内容：仍同步回本地。
        _applyScheduleEntriesToSlots(slots, finalEntries);
        _markSlotsDirty(dateKey);
        _targetStatsCache.invalidateDate(dateKey);
        final saved = await _saveData();
        if (!_canContinueScheduleSync(userCode) || !saved) return false;
        notifyListeners();
        _appLogService.info(
          '日程已同步到本地（远端内容较新，无需上传）：$dateKey',
          source: 'schedule_sync',
        );
      } else {
        _appLogService.info(
          '日程推送跳过：$dateKey 槽位内容与远端一致',
          source: 'schedule_sync',
        );
      }
      // 这次没有上传，但已经把远端版本读全了：记进基线，
      // 免得下一次后台轮询又把它当成"远端变了"重新下载。
      await _recordScheduleBaselineForDate(
        userCode: userCode,
        dateKey: dateKey,
        remoteSha: expectedSha,
        slots: slots,
        expectedRevision: expectedRevision,
      );
      return true;
    }

    // 4) 生成差异描述（对比远端原内容与合并结果）
    final commitMessage = _buildScheduleDiffMessage(
      userLabel,
      dateKey,
      remoteContent,
      merged,
    );

    // 5) 推送合并结果（新格式包装）
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final content = json.encode({
      'updated_at': nowMs,
      'slots': merged,
    });

    final pushDay =
        _scheduleSyncDependencies.pushDay ?? ScheduleGiteeService.pushSchedule;
    final result = await pushDay(
      token: resolvedToken,
      dateKey: dateKey,
      userCode: userCode,
      content: content,
      commitMessage: commitMessage,
      expectedSha: expectedSha,
      expectNotFound: remoteWasNotFound,
    );
    if (!_canContinueScheduleSync(userCode)) return false;
    if (!result.success) {
      // 现在推送可能因为"读到写之间远端被改过"而被服务端拒绝。这类失败必须
      // 留痕：待同步标记不会被清除，下一轮会重新拉取合并后再推。
      _appLogService.warning(
        '日程推送失败：$dateKey ${result.error ?? '未知错误'}',
        source: 'schedule_sync',
      );
      return false;
    }

    // 6) 将合并结果写回本地（含远端更新的槽位），保证本地 == 远端。
    //    注意：拉取远端期间用户可能已继续编辑本地，写回前用最新本地
    //    状态再做一次"后写覆盖"合并，避免把同步期间的新修改覆盖回旧数据。
    final latestLocal = _serializeRecordedSlots(slots);
    final finalEntries = mergeScheduleSlots(
      localEntries: latestLocal,
      remoteEntries: merged,
    );
    _applyScheduleEntriesToSlots(slots, finalEntries);
    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    final saved = await _saveData();
    if (!_canContinueScheduleSync(userCode) || !saved) return false;
    notifyListeners();
    // 回写新 SHA：否则下一次后台轮询会因为"远端 SHA 变了"把刚推上去的这一天
    // 重新下载一遍。
    await _recordScheduleBaselineForDate(
      userCode: userCode,
      dateKey: dateKey,
      remoteSha: result.sha,
      slots: slots,
      expectedRevision: expectedRevision,
    );
    return true;
  }

  /// 覆盖拉取成功后按"本地 == 远端"的事实重建同步基线。
  ///
  /// 不重建的话，旧基线的 SHA / 本地指纹必然对不上，下一轮轮询会把当前可见
  /// 日期重新下载一遍（多一次正文请求 + 落盘 + UI 通知）。
  Future<void> _rebuildScheduleBaselineAfterOverwrite({
    required String userCode,
    required Map<String, String> pathShaMap,
  }) async {
    try {
      final remoteDates = <String>{};
      final remoteShaByDate = <String, String>{};
      pathShaMap.forEach((path, sha) {
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          path,
          userCode: userCode,
        );
        if (dateKey == null || sha.trim().isEmpty) return;
        remoteDates.add(dateKey);
        remoteShaByDate[dateKey] = sha;
      });
      final localEntriesByDate = _localScheduleEntriesByDate();
      await ScheduleSyncManifestStore.save(
        userCode,
        ScheduleSyncManifest(
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localFingerprintByDate: <String, String>{
            for (final dateKey in remoteDates)
              dateKey: scheduleEntriesFingerprint(
                localEntriesByDate[dateKey] ?? const [],
              ),
          },
          pendingKinds: const <String, String>{},
        ),
      );
    } catch (error) {
      debugPrint('覆盖拉取后重建同步基线失败: $error');
    }
  }

  /// 把一天的远端 SHA 与本地指纹写回 [ScheduleSyncManifest]，其余日期原样保留。
  ///
  /// 只在推送/合并成功后调用，用来让后台轮询立刻知道"这一天已经和远端对齐"。
  /// [remoteSha] 为 null（服务端没回传，或远端文件不存在）时移除该天记录，
  /// 下一次轮询会重新确认一次，行为与没有基线时一致。
  ///
  /// [expectedRevision] 是调用方在推送开始前记下的编辑版本号。若推送期间用户
  /// 又改了这一天，就**不**更新本地指纹、也不清 `pendingKinds`——否则基线会把
  /// "尚未推送的新编辑"当成已对齐。远端 SHA 本身仍是事实，照常记录。
  Future<void> _recordScheduleBaselineForDate({
    required String userCode,
    required String dateKey,
    required String? remoteSha,
    required List<TimeSlot> slots,
    int? expectedRevision,
  }) async {
    try {
      final existing = await ScheduleSyncManifestStore.load(userCode);
      // 版本判断与本地指纹取样必须放在读盘之后、且中间不能再有 await：
      // 读盘期间用户可能刚好编辑了这一天，"版本未变"的旧结论就过期了。
      final revisionUnchanged = expectedRevision == null ||
          (_scheduleGiteeDateRevisions[dateKey] ?? 0) == expectedRevision;
      final localFingerprint = revisionUnchanged
          ? scheduleEntriesFingerprint(_serializeRecordedSlots(slots))
          : null;
      final hasRemote = remoteSha != null && remoteSha.isNotEmpty;
      final remoteDates = <String>{...?existing?.remoteDates};
      final remoteShaByDate = <String, String>{...?existing?.remoteShaByDate};
      if (hasRemote) {
        remoteDates.add(dateKey);
        remoteShaByDate[dateKey] = remoteSha;
      } else {
        remoteDates.remove(dateKey);
        remoteShaByDate.remove(dateKey);
      }
      final localFingerprintByDate = <String, String>{
        ...?existing?.localFingerprintByDate,
      };
      final pendingKinds = <String, String>{...?existing?.pendingKinds};
      if (localFingerprint != null) {
        localFingerprintByDate[dateKey] = localFingerprint;
        pendingKinds.remove(dateKey);
      }
      await ScheduleSyncManifestStore.save(
        userCode,
        ScheduleSyncManifest(
          remoteDates: remoteDates,
          remoteShaByDate: remoteShaByDate,
          localFingerprintByDate: localFingerprintByDate,
          pendingKinds: pendingKinds,
        ),
      );
    } catch (error) {
      // 基线只是加速用的缓存：写失败不影响同步正确性，下次轮询会补上。
      debugPrint('日程同步基线回写失败: $error');
    }
  }

  /// 将合并后的槽位 entries 应用到本地 slots（ts → modifiedAt）
  void _applyScheduleEntriesToSlots(
      List<TimeSlot> slots, List<Map<String, dynamic>> entries) {
    for (final s in slots) {
      s.recorded = false;
      s.label = null;
      s.categoryId = null;
      s.color = null;
      s.isFromCalendar = false;
      s.calendarEventId = null;
      s.modifiedAt = null;
      s.deletedAt = null;
    }
    for (final e in entries) {
      final idx = _parseInt(e['i']);
      if (idx == null || idx < 0 || idx >= slots.length) continue;
      if (e['del'] == true) {
        // 删除墓碑：槽位保持清空，仅记录删除时间
        slots[idx].isFromCalendar = e['fc'] == true;
        final delTs = _parseInt(e['ts']);
        if (delTs != null && delTs > 0) {
          slots[idx].deletedAt = DateTime.fromMillisecondsSinceEpoch(delTs);
        }
        continue;
      }
      final label = e['l']?.toString();
      if (label == null || label.isEmpty) {
        // 深度防御：无标签的 live 条目按删除意图处理，绝不允许落入内存成为
        // "已记录但无内容"的槽位（避免后续再次导出 l:null 传播）。
        final ts = _parseInt(e['ts']);
        final delMs =
            (ts != null && ts > 0) ? ts : DateTime.now().millisecondsSinceEpoch;
        slots[idx].deletedAt = DateTime.fromMillisecondsSinceEpoch(delMs);
        if (e['fc'] == true) slots[idx].isFromCalendar = true;
        continue;
      }
      slots[idx].recorded = true;
      slots[idx].label = label;
      slots[idx].categoryId = e['cid']?.toString();
      final colorVal = _parseInt(e['c']);
      if (colorVal != null) {
        slots[idx].color = AppSemanticColors.opaque(Color(colorVal));
      }
      if (e['fc'] == true) slots[idx].isFromCalendar = true;
      if (e['eid'] != null) slots[idx].calendarEventId = e['eid']?.toString();
      final ts = _parseInt(e['ts']);
      if (ts != null && ts > 0) {
        slots[idx].modifiedAt = DateTime.fromMillisecondsSinceEpoch(ts);
      }
    }
  }

  bool _allScheduleSyncing = false;
  bool _allSchedulePulling = false;

  // --- 分类（事件/子事件）跨端同步 ---
  Timer? _categoriesGiteeTimer;
  bool _categoriesGiteeSyncing = false;
  bool _categoriesGiteePending = false;
  static const Duration _defaultCategoryPullCooldown = Duration(seconds: 30);
  final Duration _categoryPullCooldown;
  final CategorySyncDependencies _categorySyncDependencies;
  DateTime? _lastCategoryPullAt;
  String? _lastCategoryPullUserCode;

  // --- 目标跨端同步 ---
  Timer? _targetsGiteeTimer;
  bool _targetsGiteeSyncing = false;
  bool _targetsGiteePending = false;

  /// 分类删除墓碑：id → 删除时间戳（毫秒）
  final Map<String, int> _deletedCategories = {};

  /// 已删除事件的本地父子关系快照；不参与远端分类文档同步。
  final List<DeletedEventRelation> _deletedRelations = [];

  /// 分类文档最后修改时间（毫秒），用于合并顺序基准与首次同步判断
  int _categoriesDocUpdatedAt = 0;

  /// 分类修改发生时归属的身份（捕获当前 scheduleUser.code，避免切身份后错写）
  String _categoriesUserCode = '';

  /// 目标删除墓碑：id → 删除时间戳（毫秒）
  final Map<String, int> _deletedTargets = {};

  /// 目标文档最后修改时间，用于合并顺序基准
  int _targetsDocUpdatedAt = 0;

  /// 目标修改发生时归属的身份
  String _targetsUserCode = '';

  /// 全量同步所有日期的日程到 Gitee
  Future<SyncOperationResult?> syncAllSchedulesToGitee() async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress) {
      return null;
    }
    if (_remoteViewEnabled) {
      _addScheduleSyncStatus('远程视图下不推送');
      return const SyncOperationResult.skipped('远程视图下不推送');
    }
    if (!_hasSelectedScheduleUser) {
      _addScheduleSyncStatus('请先选择身份');
      return const SyncOperationResult.skipped('尚未选择日程身份');
    }
    if (_scheduleOverwriteInProgress || hasScheduleModuleSyncInFlight) {
      return const SyncOperationResult.busy('已有日程同步任务正在进行，请稍后再试');
    }
    _allScheduleSyncing = true;
    final selectedUserCode = _scheduleUser.code;
    _appLogService.info(
      '全量日程同步开始（身份 $selectedUserCode）',
      source: 'schedule_sync',
    );
    _startScheduleSyncProgress('正在准备同步所有日程');
    _reportSyncBegin(
      SyncModule.schedule,
      message: '正在同步全部日程',
      scope: selectedUserCode,
      source: '日程页',
    );
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('日程同步已取消');
      _reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      return result;
    }

    // 取消可能正在等待的当日自动同步
    _scheduleGiteeTimer?.cancel();
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(selectedUserCode)) {
        return cancellationResult();
      }
      if (token == null || token.isEmpty) {
        _addScheduleSyncStatus('未配置同步 Token');
        _failScheduleSyncProgress('同步失败：未配置同步 Token');
        _reportSyncResult(
          SyncModule.schedule,
          const SyncOperationResult.offline(
            '日程远端未连接，本地修改会保留',
            pendingUploadCount: 1,
          ),
          scope: selectedUserCode,
          source: '日程页',
        );
        return const SyncOperationResult.offline(
          '日程远端未连接，本地修改会保留',
          pendingUploadCount: 1,
        );
      }

      // 收集所有有记录的日期
      final dateKeys = <String>{};
      for (final entry in _dailySlots.entries) {
        if (entry.value.any((s) => s.recorded)) {
          dateKeys.add(entry.key);
        }
      }
      dateKeys.addAll(pendingGiteeSyncDates);
      dateKeys.addAll(_pendingScheduleGiteeDateKeys);

      if (dateKeys.isEmpty) {
        _addScheduleSyncStatus('无日程');
        _finishScheduleSyncProgress('无日程', completed: 0, total: 0);
        _reportSyncResult(
          SyncModule.schedule,
          const SyncOperationResult.success(message: '暂无日程需要同步'),
          scope: selectedUserCode,
          source: '日程页',
        );
        return const SyncOperationResult.success(message: '暂无日程需要同步');
      }

      final sortedDateKeys = dateKeys.toList()..sort();
      final total = sortedDateKeys.length;
      var done = 0;
      final failedDateKeys = <String>[];
      _setScheduleSyncProgress(
        message: '准备同步日程 0/$total',
        completed: 0,
        total: total,
      );
      for (final dateKey in sortedDateKeys) {
        if (!_canContinueScheduleSync(selectedUserCode)) {
          return cancellationResult();
        }
        final syncRevision = _scheduleGiteeDateRevisions[dateKey] ?? 0;
        final slots = _dailySlots[dateKey] ?? _generateInitialSlots();
        _addScheduleSyncStatus('同步中 ${done + 1}/$total...');
        _setScheduleSyncProgress(
          message: '正在同步日程 ${done + 1}/$total',
          completed: done,
          total: total,
        );
        final ok = await _pushScheduleDay(
          dateKey,
          slots,
          userCode: selectedUserCode,
          token: token,
          expectedRevision: syncRevision,
        );
        if (!_canContinueScheduleSync(selectedUserCode)) {
          return cancellationResult();
        }
        if (ok) {
          done++;
          _setScheduleSyncProgress(
            message: '已同步日程 $done/$total',
            completed: done,
            total: total,
          );
          if ((_scheduleGiteeDateRevisions[dateKey] ?? 0) == syncRevision) {
            _clearScheduleGiteePendingWithoutScheduling(
              dateKey,
              userCode: selectedUserCode,
            );
          }
        } else {
          failedDateKeys.add(dateKey);
          _retainScheduleGiteePending(dateKey);
        }
      }

      _syncDirty = true;
      final saved = await _saveData();
      if (!_canContinueScheduleSync(selectedUserCode)) {
        return cancellationResult();
      }
      if (!saved) {
        const message = '日程同步状态保存失败，请稍后重试';
        _addScheduleSyncStatus(message);
        _failScheduleSyncProgress(
          message,
          completed: done,
          total: total,
        );
        final result = SyncOperationResult.failed(
          message,
          pendingUploadCount: _pendingScheduleUploadCount,
        );
        _reportSyncResult(
          SyncModule.schedule,
          result,
          scope: selectedUserCode,
          source: '日程页',
        );
        return result;
      }
      notifyListeners();

      final hasFailures = failedDateKeys.isNotEmpty;
      final message = hasFailures
          ? '日程同步完成 $done/$total，${failedDateKeys.length} 天失败'
          : '全部同步完成 ($total 天)';
      if (!hasFailures) {
        _addScheduleSyncStatus('全部同步完成 ($total 天)');
        _finishScheduleSyncProgress(
          '全部同步完成 ($total 天)',
          completed: done,
          total: total,
        );
      } else {
        _addScheduleSyncStatus(message);
        _failScheduleSyncProgress(
          message,
          completed: done,
          total: total,
        );
      }
      _appLogService.info(
        '全量日程同步完成：$done/$total 天',
        source: 'schedule_sync',
      );
      final result = hasFailures
          ? SyncOperationResult.failed(
              message,
              pendingUploadCount: _pendingScheduleUploadCount,
            )
          : SyncOperationResult.success(
              message: message,
              pendingUploadCount: _pendingScheduleUploadCount,
            );
      _reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      Future.delayed(const Duration(seconds: 3), () {
        _addScheduleSyncStatus('');
      });
      return result;
    } catch (e, stackTrace) {
      _addScheduleSyncStatus('全量同步失败: $e');
      _failScheduleSyncProgress('全量同步失败：$e');
      _recordAppError('全量日程同步失败', e, stackTrace);
      final result = SyncOperationResult.failed(
        '日程同步失败：$e',
        pendingUploadCount: 1,
      );
      _reportSyncResult(
        SyncModule.schedule,
        result,
        scope: selectedUserCode,
        source: '日程页',
      );
      return result;
    } finally {
      if (_scheduleSyncProgress != null &&
          !_scheduleSyncProgress!.isFinished &&
          !_scheduleSyncProgress!.isError) {
        _failScheduleSyncProgress('全量同步已取消');
      }
      _allScheduleSyncing = false;
    }
  }

  /// 从 Gitee 拉取当前用户所有日期的日程，逐日双向合并后统一落盘。
  Future<void> pullAllSchedulesFromGitee() async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress) {
      return;
    }
    if (_remoteViewEnabled) {
      _addScheduleSyncStatus('远程视图下不拉取');
      return;
    }
    if (!_hasSelectedScheduleUser) {
      _addScheduleSyncStatus('请先选择身份');
      return;
    }
    if (_scheduleOverwriteInProgress || hasScheduleModuleSyncInFlight) {
      return;
    }
    _allSchedulePulling = true;
    final selectedUserCode = _scheduleUser.code;
    _appLogService.info(
      '全量日程拉取开始（身份 $selectedUserCode）',
      source: 'schedule_sync',
    );
    _startScheduleSyncProgress('正在准备拉取所有日程');
    // 取消等待中的当日自动推送，避免与全量拉取并发
    _scheduleGiteeTimer?.cancel();
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        _addScheduleSyncStatus('未配置同步 Token');
        _appLogService.warning('全量日程拉取未开始：未配置同步 Token',
            source: 'schedule_sync');
        _failScheduleSyncProgress('全量拉取失败：未配置同步 Token');
        return;
      }

      // 1) 列出远端当前用户所有日程文件
      _setScheduleSyncProgress(
        message: '正在读取远端日程列表',
        completed: 0,
        total: 0,
      );
      final listResult = await _scheduleSyncDependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!_canContinueScheduleSync(selectedUserCode) || !listResult.success) {
        final message = listResult.error ?? '读取远端日程列表失败';
        _addScheduleSyncStatus(message);
        _appLogService.warning('全量日程拉取失败：$message', source: 'schedule_sync');
        _failScheduleSyncProgress('全量拉取失败：$message');
        return;
      }

      // 2) 从 path 提取 dateKey 并规范化（兼容旧格式），去重排序
      final dateKeys = <String>[];
      for (final path in listResult.pathShaMap.keys) {
        final fileName = path.split('/').last;
        if (!fileName.endsWith('.json')) continue;
        final raw = fileName.substring(0, fileName.length - '.json'.length);
        final normalized = _normalizeDateKey(raw);
        if (!dateKeys.contains(normalized)) dateKeys.add(normalized);
      }
      dateKeys.sort();
      _appLogService.info(
        '远端日程列表读取完成：共 ${dateKeys.length} 天',
        source: 'schedule_sync',
      );

      if (dateKeys.isEmpty) {
        _addScheduleSyncStatus('远端无日程');
        _finishScheduleSyncProgress('远端无日程', completed: 0, total: 0);
        Future.delayed(const Duration(seconds: 3), () {
          _addScheduleSyncStatus('');
        });
        return;
      }

      // 3) 逐日拉取并双向合并（单日失败不中断整体）
      final total = dateKeys.length;
      var done = 0;
      var changedDays = 0;
      _setScheduleSyncProgress(
        message: '准备拉取日程 0/$total',
        completed: 0,
        total: total,
      );
      for (final dateKey in dateKeys) {
        if (!_canContinueScheduleSync(selectedUserCode)) return;
        final current = done + 1;
        _addScheduleSyncStatus('拉取中 $current/$total...');
        _setScheduleSyncProgress(
          message: '正在拉取日程 $current/$total',
          completed: done,
          total: total,
        );
        final outcome = await _pullScheduleDayFromGitee(
          token,
          dateKey,
          userCode: selectedUserCode,
        );
        if (!_canContinueScheduleSync(selectedUserCode)) return;
        if (outcome.success) {
          done++;
          if (outcome.changed) changedDays++;
          _setScheduleSyncProgress(
            message: '已拉取日程 $done/$total',
            completed: done,
            total: total,
          );
        }
      }

      // 4) 全部完成后统一落盘 + 通知（避免逐日保存）；内容没变就完全不动磁盘
      if (changedDays > 0) {
        final saved = await _saveData();
        if (!_canContinueScheduleSync(selectedUserCode) || !saved) return;
        notifyListeners();
      }

      if (done == total) {
        _addScheduleSyncStatus('全部拉取完成 ($total 天)');
        _finishScheduleSyncProgress(
          '全部拉取完成 ($total 天)',
          completed: done,
          total: total,
        );
      } else if (done > 0) {
        _addScheduleSyncStatus('拉取完成 $done/$total');
        _finishScheduleSyncProgress(
          '拉取完成 $done/$total',
          completed: done,
          total: total,
        );
      } else {
        _addScheduleSyncStatus('拉取失败');
        _failScheduleSyncProgress('全量拉取失败', completed: done, total: total);
      }
      _appLogService.info(
        '全量日程拉取完成：$done/$total 天',
        source: 'schedule_sync',
      );
      Future.delayed(const Duration(seconds: 3), () {
        _addScheduleSyncStatus('');
      });
    } catch (e, stackTrace) {
      _addScheduleSyncStatus('全量拉取失败: $e');
      _failScheduleSyncProgress('全量拉取失败：$e');
      _recordAppError('全量日程拉取失败', e, stackTrace);
    } finally {
      if (_scheduleSyncProgress != null &&
          !_scheduleSyncProgress!.isFinished &&
          !_scheduleSyncProgress!.isError) {
        _failScheduleSyncProgress('全量拉取已取消');
      }
      _allSchedulePulling = false;
    }
  }

  Future<bool> overwriteAllSchedulesFromGitee() async {
    if (_isDisposed) return false;
    _lastScheduleOverwriteFailure = null;
    if (!_isInitialLoadFinished) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：本地日程仍在加载');
    }
    if (!_scheduleUserLoadFinished) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：日程身份仍在加载');
    }
    if (_initializationFailed) {
      return _rejectScheduleOverwrite(
        _initializationFailureMessage ?? '覆盖拉取未开始：本地日程恢复失败',
      );
    }
    if (_scheduleOverwriteJournalCleanupPending) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：上一次提交清理尚未完成');
    }
    if (_remoteViewEnabled) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：当前正在查看对方日程');
    }
    if (_remoteViewTransitionInProgress) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：远程视图切换进行中');
    }
    if (!_hasSelectedScheduleUser) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：请先选择身份');
    }
    if (_scheduleIdentityMutationInProgress) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：身份切换进行中');
    }
    if (_scheduleOverwriteInProgress ||
        _scheduleGiteeSyncing ||
        _scheduleSyncChecking ||
        _allScheduleSyncing ||
        _allSchedulePulling ||
        _isSyncing ||
        _scheduleMergePullsInProgress > 0 ||
        _googleCalendarPullsInProgress > 0) {
      return _rejectScheduleOverwrite('覆盖拉取未开始：已有日程同步任务');
    }

    final selectedUserCode = _scheduleUser.code;
    _scheduleOverwriteInProgress = true;
    if (_localSaveTimer != null) {
      _localSaveTimer!.cancel();
      _localSaveTimer = null;
      // 覆盖成功后时间块已落盘；失败时仍须保存覆盖前尚未落盘的编辑。
      _deferredScheduleSaveRequested = true;
    }
    _appLogService.info(
      '覆盖拉取开始（身份 $selectedUserCode）',
      source: 'schedule_sync',
    );
    _startScheduleSyncProgress('覆盖拉取：准备读取远端文件');
    _googleSyncGeneration++;
    _scheduleGiteeTimer?.cancel();
    _scheduleGiteeTimer = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final startSlotsRevision = _slotsRevision;

    bool overwriteIsStillValid() =>
        _isScheduleIdentityReady &&
        !_initializationFailed &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_scheduleIdentityMutationInProgress &&
        !_remoteViewTransitionInProgress &&
        _hasSelectedScheduleUser &&
        _scheduleUser.code == selectedUserCode;
    var succeeded = false;

    try {
      _addScheduleSyncStatus('覆盖拉取中...');
      final token = await _scheduleSyncDependencies.loadToken();
      if (!overwriteIsStillValid() || token == null || token.isEmpty) {
        _lastScheduleOverwriteFailure = '覆盖拉取未开始或失败，请稍后重试';
        _appLogService.warning('覆盖拉取失败：未配置同步 Token', source: 'schedule_sync');
        _failScheduleSyncProgress('覆盖拉取失败：未配置同步 Token');
        return false;
      }

      _setScheduleSyncProgress(
        message: '覆盖拉取：正在读取远端文件列表',
        completed: 0,
        total: 0,
      );
      final listResult = await _scheduleSyncDependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!overwriteIsStillValid() || !listResult.success) {
        final message = listResult.error ?? '读取远端日程列表失败';
        _appLogService.warning('覆盖拉取失败：$message', source: 'schedule_sync');
        _failScheduleSyncProgress('覆盖拉取失败：$message');
        return false;
      }

      final canonicalPaths = listResult.pathShaMap.keys.where((path) {
        return ScheduleOverwriteSnapshot.isCanonicalSchedulePath(
          path,
          userCode: selectedUserCode,
        );
      }).toList()
        ..sort();

      _appLogService.info(
        '覆盖拉取远端文件列表完成：${canonicalPaths.length} 个文件',
        source: 'schedule_sync',
      );
      _setScheduleSyncProgress(
        message: '覆盖拉取：准备拉取 ${canonicalPaths.length} 天日程',
        completed: 0,
        total: canonicalPaths.length,
      );

      final contentsByPath = <String, String>{};
      for (var index = 0; index < canonicalPaths.length; index++) {
        final path = canonicalPaths[index];
        final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
          path,
          userCode: selectedUserCode,
        );
        if (dateKey == null) continue;
        if (!overwriteIsStillValid()) return false;
        _setScheduleSyncProgress(
          message: '覆盖拉取：正在拉取日程 ${index + 1}/${canonicalPaths.length}',
          completed: index,
          total: canonicalPaths.length,
        );
        final pullResult = await _scheduleSyncDependencies.pullDay(
          token: token,
          dateKey: dateKey,
          userCode: selectedUserCode,
        );
        if (!overwriteIsStillValid() ||
            !pullResult.success ||
            pullResult.content == null ||
            pullResult.content!.trim().isEmpty ||
            pullResult.sha == null ||
            pullResult.sha != listResult.pathShaMap[path]) {
          final reason = pullResult.error ??
              (pullResult.sha != listResult.pathShaMap[path]
                  ? '远端文件版本发生变化'
                  : '远端文件内容无效');
          _appLogService.warning(
            '覆盖拉取失败：$dateKey，$reason',
            source: 'schedule_sync',
          );
          _failScheduleSyncProgress(
            '覆盖拉取失败：第 ${index + 1}/${canonicalPaths.length} 天，$reason',
            completed: index,
            total: canonicalPaths.length,
          );
          return false;
        }
        contentsByPath[path] = pullResult.content!;
        _appLogService.info(
          '覆盖拉取远端日程成功：$dateKey（${index + 1}/${canonicalPaths.length}）',
          source: 'schedule_sync',
        );
        _setScheduleSyncProgress(
          message: '覆盖拉取：已拉取日程 ${index + 1}/${canonicalPaths.length}',
          completed: index + 1,
          total: canonicalPaths.length,
        );
      }

      _setScheduleSyncProgress(
        message: '覆盖拉取：正在校验远端日程快照',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      final snapshot = ScheduleOverwriteSnapshot.fromRemoteFiles(
        userCode: selectedUserCode,
        contentsByPath: contentsByPath,
      );
      if (!snapshot.isValid) {
        _appLogService.warning('覆盖拉取失败：远端日程快照校验失败', source: 'schedule_sync');
        _failScheduleSyncProgress(
          '覆盖拉取失败：远端日程快照校验失败',
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }

      if (!overwriteIsStillValid() || _slotsRevision != startSlotsRevision) {
        return false;
      }

      final nextDailySlots = <String, List<TimeSlot>>{};
      for (final entry in snapshot.entriesByDate.entries) {
        final daySlots = _generateInitialSlots();
        _applyScheduleEntriesToSlots(daySlots, entry.value);
        nextDailySlots[entry.key] = daySlots;
      }

      _setScheduleSyncProgress(
        message: '覆盖拉取：正在保存到本地',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      // 持久化先于内存提交。SharedPreferences 的 set* 会返回 false，
      // 因此这里失败时尚未碰触 slots、撤销栈或待同步状态。
      final persisted = await _saveData(
        snapshot: _ScheduleSaveSnapshot(
          dailySlots: nextDailySlots,
          giteePendingDates: const {},
          googlePendingDates: const {},
          isStillValid: () =>
              overwriteIsStillValid() && _slotsRevision == startSlotsRevision,
        ),
      );
      // _saveData may have waited behind an earlier save.  The state that
      // made this snapshot valid must therefore be checked again after its
      // final asynchronous write and before changing provider memory.
      if (!persisted ||
          !overwriteIsStillValid() ||
          _slotsRevision != startSlotsRevision) {
        if (persisted) await _rollbackCommittedScheduleOverwrite();
        _failScheduleSyncProgress(
          '覆盖拉取失败：本地保存未完成',
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }

      // The committed journal is still present.  Give the final identity /
      // revision guard one last observable phase before publishing memory and
      // allowing cleanup.  A test can inject a real identity or edit here;
      // production has no await between this guard and memory publication.
      try {
        _scheduleSnapshotJournalPhaseObserver?.call('before_remove');
      } catch (e, stackTrace) {
        debugPrint('覆盖快照提交阶段失败: $e');
        _recordAppError('覆盖快照提交阶段失败', e, stackTrace);
        await _rollbackCommittedScheduleOverwrite();
        return false;
      }
      if (!overwriteIsStillValid() || _slotsRevision != startSlotsRevision) {
        await _rollbackCommittedScheduleOverwrite();
        return false;
      }

      // Cleanup is part of the overwrite transaction.  Set its lock before
      // publishing memory so synchronous listeners cannot start a mutation
      // between the commit and journal removal.
      _scheduleOverwriteCleanupInProgress = true;
      _dailySlots
        ..clear()
        ..addAll(nextDailySlots);
      _undoStacks.clear();
      _redoStacks.clear();
      _editVersionByDate.clear();
      _pendingSyncState.replace();
      _pendingGiteeOwnerByDate.clear();
      _pendingScheduleGiteeDateKeys.clear();
      _scheduleGiteeDateRevisions.clear();
      _lastEditedDateKey = null;
      // 快照已一次性持久化；状态保持为干净，避免后续保存覆写它。
      _allSlotsDirty = false;
      _slotsDirty.clear();
      _slotsRevision++;
      _syncDirty = false;
      _targetStatsCache.invalidate();
      _invalidateStatisticsCache();
      notifyListeners();
      // 覆盖后本地 == 远端，重建同步基线，免得下一轮轮询又把这些天重新下载一遍。
      await _rebuildScheduleBaselineAfterOverwrite(
        userCode: selectedUserCode,
        pathShaMap: listResult.pathShaMap,
      );
      if (_isDisposed) return false;
      // Removal is cleanup only. If the platform reports a failed/ambiguous
      // remove, _finalize... deliberately retains the committed journal; the
      // next startup will verify the new snapshot and retry cleanup instead of
      // rolling it back.
      final committedSlotsRevision = _slotsRevision;
      bool finalized;
      try {
        finalized = await _finalizeScheduleOverwriteJournal(
          isStillValid: () =>
              overwriteIsStillValid() &&
              _slotsRevision == committedSlotsRevision,
        );
      } finally {
        _scheduleOverwriteCleanupInProgress = false;
      }
      if (_isDisposed) return false;
      if (!finalized) {
        _lastScheduleOverwriteFailure = _scheduleOverwriteJournalCleanupPending
            ? '覆盖拉取已写入，但提交日志清理未完成，请稍后重试'
            : '覆盖拉取提交后状态发生变化，请重新确认';
        _failScheduleSyncProgress(
          _lastScheduleOverwriteFailure!,
          completed: canonicalPaths.length,
          total: canonicalPaths.length,
        );
        return false;
      }
      succeeded = true;
      _addScheduleSyncStatus('覆盖拉取完成');
      _appLogService.info(
        '覆盖拉取完成：${canonicalPaths.length}/${canonicalPaths.length} 天',
        source: 'schedule_sync',
      );
      _finishScheduleSyncProgress(
        '覆盖拉取完成',
        completed: canonicalPaths.length,
        total: canonicalPaths.length,
      );
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖拉取失败: $e');
      _failScheduleSyncProgress('覆盖拉取失败：$e');
      _recordAppError('覆盖拉取失败', e, stackTrace);
      _lastScheduleOverwriteFailure = '覆盖拉取未开始或失败，请稍后重试';
      return false;
    } finally {
      if (_scheduleOverwriteInProgress) {
        _scheduleOverwriteInProgress = false;
        _scheduleOverwriteCleanupInProgress = false;
        final shouldFlush = _deferredScheduleSaveRequested;
        _deferredScheduleSaveRequested = false;
        if (!_isDisposed && shouldFlush && !_initializationFailed) {
          unawaited(_saveData());
        }
      }
      if (!_isDisposed && !succeeded) {
        _lastScheduleOverwriteFailure ??= '覆盖拉取未开始或失败，请稍后重试';
        if (_scheduleSyncProgress == null ||
            (!_scheduleSyncProgress!.isFinished &&
                !_scheduleSyncProgress!.isError)) {
          _failScheduleSyncProgress(_lastScheduleOverwriteFailure!);
        }
        _addScheduleSyncStatus('覆盖拉取失败');
      }
      if (!_isDisposed) _addScheduleSyncStatus('');
    }
  }

  Future<bool> _rejectScheduleOverwrite(String message) async {
    if (_isDisposed) return false;
    _lastScheduleOverwriteFailure = message;
    _appLogService.warning(message, source: 'schedule_sync');
    _addScheduleSyncStatus(message);
    _addSyncStatus(message);
    final current = _scheduleSyncProgress;
    if (current == null || current.isFinished || current.isError) {
      _failScheduleSyncProgress(message);
    }
    _addScheduleSyncStatus('');
    return false;
  }

  /// 拉取单日日程并与本地双向合并，返回是否成功。
  /// 拉取单日正文并双向合并。
  ///
  /// 返回 `success`（这一轮是否成功对账，失败时调用方不能记基线）、
  /// `changed`（本地内容是否真的被改动，未改动时调用方不需要落盘与通知）
  /// 与 `sha`（**正文实际对应的**远端版本，调用方应优先用它写基线——
  /// 列表里的 SHA 可能已经过期）。
  Future<({bool success, bool changed, String? sha})> _pullScheduleDayFromGitee(
    String token,
    String dateKey, {
    required String userCode,
  }) async {
    if (!_canContinueScheduleSync(userCode)) {
      return (success: false, changed: false, sha: null);
    }
    final result = await _scheduleSyncDependencies.pullDay(
      token: token,
      dateKey: dateKey,
      userCode: userCode,
    );
    if (!_canContinueScheduleSync(userCode)) {
      return (success: false, changed: false, sha: null);
    }
    if (result.notFound || !result.success || result.content == null) {
      _appLogService.warning(
        result.notFound
            ? '日程拉取无数据：$dateKey'
            : '日程拉取失败：$dateKey${result.error == null ? '' : '，${result.error}'}',
        source: 'schedule_sync',
      );
      return (
        success: false,
        changed: false,
        sha: null
      ); // notFound/error 计入失败数
    }

    final remote = parseScheduleContent(result.content);
    if (!remote.isValid) {
      // 远端含非法记录（如 l:null 空标签）：拒绝应用到本地，单日失败不中断整体。
      _appLogService.warning(
        '日程拉取拒绝：$dateKey 远端数据异常：${remote.error}',
        source: 'schedule_sync',
      );
      return (success: false, changed: false, sha: null);
    }
    final daySlots = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
    final localEntries = _serializeRecordedSlots(daySlots);
    // 双向合并：union + 同槽 ts 大者胜，与推送 mergeScheduleSlots 完全对称
    final merged = mergeScheduleSlots(
      localEntries: localEntries,
      remoteEntries: remote.slots,
    );
    // 远端只是重新提交了等价内容时合并结果与本地完全相同：不标脏、不落盘、
    // 不通知，也不写日志，避免每轮轮询都产生一次无意义的写入与 UI 噪音。
    final changed = !scheduleSlotsEquivalent(merged, localEntries);
    _applyScheduleEntriesToSlots(daySlots, merged);
    if (!changed) {
      return (success: true, changed: false, sha: result.sha);
    }
    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    _markFeishuPendingAfterRemoteApply(dateKey);
    _appLogService.info(
      '日程拉取成功：$dateKey（远端 ${remote.slots.length} 条，合并后 ${merged.length} 条）',
      source: 'schedule_sync',
    );
    return (success: true, changed: true, sha: result.sha);
  }

  // --- 目标跨端同步 ---

  bool _canContinueTargetSync(String selectedUserCode) {
    return _isScheduleIdentityReady &&
        !_initializationFailed &&
        !_isDisposed &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_scheduleOverwriteInProgress &&
        !_scheduleOverwriteCleanupInProgress &&
        !_scheduleIdentityMutationInProgress &&
        !_remoteViewTransitionInProgress &&
        !_remoteViewEnabled &&
        _hasSelectedScheduleUser &&
        _scheduleUser.code == selectedUserCode;
  }

  void _scheduleTargetsRetry() {
    if (_isDisposed || !_targetsGiteePending) return;
    _targetsGiteeTimer?.cancel();
    _targetsGiteeTimer = Timer(const Duration(milliseconds: 100), () {
      _targetsGiteeTimer = null;
      unawaited(_syncTargetsToGitee());
    });
  }

  /// 标记目标已修改：使用现有 Gitee 防抖时间，避免连续编辑产生多个提交。
  void _markTargetsGiteePending() {
    if (!_isScheduleReady ||
        !_scheduleUserLoadFinished ||
        !_hasSelectedScheduleUser ||
        _scheduleOverwriteJournalCleanupPending ||
        _scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    _targetsGiteePending = true;
    _targetsUserCode = _scheduleUser.code;
    _reportSyncPending(
      SyncModule.targets,
      uploadCount: 1,
      message: '有目标修改待上传',
      source: '目标页',
    );
    _targetsGiteeTimer?.cancel();
    _targetsGiteeTimer = Timer(_scheduleGiteeDebounce, () {
      _targetsGiteeTimer = null;
      unawaited(_syncTargetsToGitee());
    });
  }

  /// 将本地目标与远端合并后推送。远端请求失败时保留 pending，绝不推送。
  ///
  /// 返回结果给同步中心，避免后台同步虽然记录了失败日志，但手动同步
  /// 被错误地展示成“已完成”或只有“未完成”的模糊状态。
  Future<SyncOperationResult> _syncTargetsToGitee() async {
    final scope = _scheduleSyncScope;
    _reportSyncBegin(SyncModule.targets, scope: scope, source: '目标');
    final result = await _syncTargetsToGiteeInternal();
    _reportSyncResult(SyncModule.targets, result, scope: scope, source: '目标');
    return result;
  }

  Future<SyncOperationResult> _syncTargetsToGiteeInternal() async {
    if (!_isScheduleIdentityReady ||
        _scheduleOverwriteJournalCleanupPending ||
        _scheduleOverwriteInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !_hasSelectedScheduleUser ||
        !_targetsGiteePending) {
      return const SyncOperationResult.offline('目标同步尚未准备好');
    }
    if (_targetsGiteeSyncing) {
      _scheduleTargetsRetry();
      return const SyncOperationResult.busy('已有目标同步任务正在进行，请稍后再试');
    }

    _targetsGiteeSyncing = true;
    final userCode =
        _targetsUserCode.isEmpty ? _scheduleUser.code : _targetsUserCode;
    try {
      final token = await _targetSyncDependencies.loadToken();
      if (!_canContinueTargetSync(userCode) || token == null || token.isEmpty) {
        _appLogService.warning(
          '目标同步未开始：未配置同步 Token',
          source: 'target_sync',
        );
        return const SyncOperationResult.offline(
          '目标远端未连接，本地目标会保留',
          pendingUploadCount: 1,
        );
      }

      final pullResult = await _targetSyncDependencies.pullTargets(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueTargetSync(userCode)) {
        return const SyncOperationResult.offline('身份已切换，已取消本次目标同步');
      }
      if (!pullResult.success && !pullResult.notFound) {
        _appLogService.warning(
          '目标同步失败：${pullResult.error ?? '远端目标不可用'}',
          source: 'target_sync',
        );
        return SyncOperationResult.failed(
          '目标同步失败：${pullResult.error ?? '远端目标不可用'}',
          pendingUploadCount: 1,
        );
      }

      final remoteDoc = pullResult.notFound
          ? const TargetDocument()
          : parseTargetDocument(pullResult.content);
      if (!remoteDoc.isValid) {
        _appLogService.warning(
          '目标同步失败：远端目标格式无效',
          source: 'target_sync',
        );
        return const SyncOperationResult.failed(
          '目标同步失败：远端目标格式无效',
          pendingUploadCount: 1,
        );
      }

      final localDoc = TargetDocument(
        updatedAt: _targetsDocUpdatedAt,
        targets: List.from(_targets),
        deletedTargets: Map.from(_deletedTargets),
      );
      final merged = mergeTargetDocuments(
        local: localDoc,
        remote: remoteDoc,
      );
      if (targetDocumentsEquivalent(merged, remoteDoc)) {
        // 合并结果与远端业务内容一致时，只确认本地状态并清除待上传标记；
        // 不要因为 updated_at 每次重算而再次创建空提交。
        if (!targetDocumentsEquivalent(localDoc, merged)) {
          _applyMergedTargets(merged);
        }
        _targetsGiteePending = false;
        return const SyncOperationResult.success(message: '目标已确认与远端一致');
      }
      final pushResult = await _targetSyncDependencies.pushTargets(
        token: token,
        userCode: userCode,
        content: encodeTargetDocument(
          merged,
          nowMs: DateTime.now().millisecondsSinceEpoch,
        ),
        commitMessage: 'targets($userCode): sync',
        // 用上面那次拉取拿到的版本做乐观并发校验，避免覆盖并发更新。
        expectedSha: pullResult.success ? pullResult.sha : null,
        expectNotFound: pullResult.notFound,
      );
      if (!_canContinueTargetSync(userCode)) {
        return const SyncOperationResult.offline('身份已切换，已取消本次目标同步');
      }
      if (!pushResult.success) {
        _appLogService.warning(
          '目标同步失败：${pushResult.error ?? '推送失败'}',
          source: 'target_sync',
        );
        return SyncOperationResult.failed(
          '目标同步失败：${pushResult.error ?? '推送失败'}',
          pendingUploadCount: 1,
        );
      }

      _applyMergedTargets(merged);
      _targetsGiteePending = false;
      _appLogService.info(
        '目标同步成功：$userCode（${merged.targets.length} 个）',
        source: 'target_sync',
      );
      return const SyncOperationResult.success(message: '目标同步完成');
    } catch (e, stackTrace) {
      debugPrint('目标同步失败: $e');
      _recordAppError('目标同步失败', e, stackTrace);
      return SyncOperationResult.failed(
        '目标同步失败，请稍后重试',
        pendingUploadCount: _targetsGiteePending ? 1 : 0,
      );
    } finally {
      _targetsGiteeSyncing = false;
    }
  }

  /// 从 Gitee 拉取当前身份目标并与本地合并，不在此阶段推送。
  Future<SyncOperationResult> _pullTargetsFromGitee() async {
    final scope = _scheduleSyncScope;
    _reportSyncBegin(SyncModule.targets, scope: scope, source: '目标');
    final result = await _pullTargetsFromGiteeInternal();
    _reportSyncResult(SyncModule.targets, result, scope: scope, source: '目标');
    return result;
  }

  Future<SyncOperationResult> _pullTargetsFromGiteeInternal() async {
    if (!_isScheduleIdentityReady ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !_hasSelectedScheduleUser) {
      return const SyncOperationResult.offline('目标同步尚未准备好');
    }
    // 身份切换可能发生在旧身份的拉取尚未结束时。不要丢掉新身份的拉取请求，
    // 等当前请求释放锁后重新按当前身份执行。
    if (_targetsGiteeSyncing) {
      Future<void>.delayed(const Duration(milliseconds: 100), () {
        if (!_isDisposed) unawaited(_pullTargetsFromGitee());
      });
      return const SyncOperationResult.busy('已有目标同步任务正在进行，请稍后再试');
    }

    final hadPending = hasPendingTargetsGiteeUpload;
    _targetsGiteeSyncing = true;
    final userCode = _scheduleUser.code;
    try {
      final token = await _targetSyncDependencies.loadToken();
      if (!_canContinueTargetSync(userCode) || token == null || token.isEmpty) {
        _appLogService.warning(
          '目标拉取未开始：未配置同步 Token',
          source: 'target_sync',
        );
        return const SyncOperationResult.offline('目标远端未连接，本地目标会保留');
      }

      final pullResult = await _targetSyncDependencies.pullTargets(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueTargetSync(userCode)) {
        return const SyncOperationResult.offline('身份已切换，已取消本次目标同步');
      }
      if (pullResult.notFound) {
        _appLogService.warning(
          '目标拉取无数据：$userCode',
          source: 'target_sync',
        );
        // 升级到支持目标同步的版本后，若本地已有目标而远端文件尚未创建，
        // 允许后续同步把本地目标作为首份文档上传；空本地数据不主动建空文件。
        if (hadPending || _targets.isNotEmpty || _deletedTargets.isNotEmpty) {
          if (hadPending) {
            _targetsGiteePending = true;
            _targetsUserCode = userCode;
          } else {
            _markTargetsGiteePending();
          }
          return const SyncOperationResult.pending(
            '远端暂无目标文件，已保留本地目标待上传',
            pendingUploadCount: 1,
          );
        }
        return const SyncOperationResult.success(message: '暂无目标需要同步');
      }
      if (!pullResult.success || pullResult.content == null) {
        _appLogService.warning(
          '目标拉取失败：${pullResult.error ?? '远端目标不可用'}',
          source: 'target_sync',
        );
        return SyncOperationResult.failed(
          '目标同步失败：${pullResult.error ?? '远端目标不可用'}',
          pendingUploadCount: hadPending || _targetsGiteePending ? 1 : 0,
        );
      }

      final remoteDoc = parseTargetDocument(pullResult.content);
      if (!remoteDoc.isValid) {
        _appLogService.warning(
          '目标拉取失败：远端目标格式无效',
          source: 'target_sync',
        );
        return const SyncOperationResult.failed('目标同步失败：远端目标格式无效');
      }
      final localDoc = TargetDocument(
        updatedAt: _targetsDocUpdatedAt,
        targets: List.from(_targets),
        deletedTargets: Map.from(_deletedTargets),
      );
      final merged = mergeTargetDocuments(
        local: localDoc,
        remote: remoteDoc,
      );
      _applyMergedTargets(merged);
      if (hadPending || _targetsGiteePending) {
        // 启动恢复时 pending 可能只存在同步状态中心，不能因为本次只做
        // 了拉取就把它误判为已完成；后续同步中心仍需执行上传。
        _targetsGiteePending = true;
        _targetsUserCode = userCode;
      }
      _appLogService.info(
        '目标拉取成功：$userCode（远端 ${remoteDoc.targets.length} 个，合并后 ${merged.targets.length} 个）',
        source: 'target_sync',
      );
      return hadPending || _targetsGiteePending
          ? const SyncOperationResult.pending(
              '目标已拉取，本地修改仍待上传',
              pendingUploadCount: 1,
            )
          : const SyncOperationResult.success(message: '目标同步完成');
    } catch (e, stackTrace) {
      debugPrint('目标拉取失败: $e');
      _recordAppError('目标拉取失败', e, stackTrace);
      return SyncOperationResult.failed(
        '目标同步失败，请稍后重试',
        pendingUploadCount: hadPending || _targetsGiteePending ? 1 : 0,
      );
    } finally {
      _targetsGiteeSyncing = false;
    }
  }

  void _applyMergedTargets(TargetDocument merged) {
    if (!_isScheduleIdentityReady ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    _targets
      ..clear()
      ..addAll(merged.targets);
    _deletedTargets
      ..clear()
      ..addAll(merged.deletedTargets);
    _targetsDocUpdatedAt = merged.updatedAt;
    _targetsDirty = true;
    _saveData();
    _invalidateTargetStats();
    notifyListeners();
  }

  // --- 分类（事件/子事件）跨端同步 ---

  /// 标记分类已修改：3 秒防抖后自动同步到 Gitee（远程视图下跳过）。
  void _markCategoriesGiteePending() {
    if (!_isScheduleReady ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewEnabled) {
      return;
    }
    _categoriesGiteePending = true;
    // 捕获归属身份，避免随后切换身份导致同步到错误身份的文件
    _categoriesUserCode = _scheduleUser.code;
    _reportSyncPending(
      SyncModule.categories,
      uploadCount: 1,
      message: '有分类修改待上传',
      source: '日程页',
    );
    _categoriesGiteeTimer?.cancel();
    _categoriesGiteeTimer = Timer(const Duration(seconds: 3), () {
      _categoriesGiteeTimer = null;
      unawaited(_syncCategoriesToGitee());
    });
  }

  /// 将本地分类同步到 Gitee：拉远端 → 合并 → 推送合并结果 → 写回本地。
  Future<SyncOperationResult?> _syncCategoriesToGitee() async {
    if (!_isScheduleReady || _scheduleOverwriteJournalCleanupPending) {
      return null;
    }
    if (_remoteViewEnabled) return null;
    if (!_hasSelectedScheduleUser) return null;
    if (_categoriesGiteeSyncing) {
      return const SyncOperationResult.busy('已有分类同步任务正在进行，请稍后再试');
    }
    _categoriesGiteeSyncing = true;
    final userCode =
        _categoriesUserCode.isEmpty ? _scheduleUser.code : _categoriesUserCode;
    _reportSyncBegin(
      SyncModule.categories,
      scope: userCode,
      source: '日程页',
    );
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('分类同步已取消');
      _reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      return result;
    }

    try {
      final token = await _categorySyncDependencies.loadToken();
      if (!_isScheduleReady ||
          _scheduleOverwriteJournalCleanupPending ||
          !_hasSelectedScheduleUser ||
          _scheduleUser.code != userCode) {
        return cancellationResult();
      }
      if (token == null || token.isEmpty) {
        _reportSyncResult(
          SyncModule.categories,
          const SyncOperationResult.offline(
            '分类远端未连接，本地修改会保留',
            pendingUploadCount: 1,
          ),
          scope: userCode,
          source: '日程页',
        );
        return const SyncOperationResult.offline(
          '分类远端未连接，本地修改会保留',
          pendingUploadCount: 1,
        );
      }

      final pullResult = await _categorySyncDependencies.pullCategories(
        token: token,
        userCode: userCode,
      );
      if (!_isScheduleReady ||
          _scheduleOverwriteJournalCleanupPending ||
          !_hasSelectedScheduleUser ||
          _scheduleUser.code != userCode) {
        return cancellationResult();
      }
      final localDoc = CategoryDocument(
        updatedAt: _categoriesDocUpdatedAt,
        categories: _syncableCategories(_categories),
        deletedCategories: Map.from(_deletedCategories),
      );
      final CategoryDocument remoteDoc;
      if (pullResult.success && pullResult.content != null) {
        if (!isCategoryDocumentPayload(pullResult.content)) {
          _appLogService.warning(
            '分类同步中止：远端分类文件格式无效',
            source: 'schedule_sync',
          );
          _addScheduleSyncStatus('分类同步中止：远端数据格式无效');
          final result = const SyncOperationResult.failed(
            '分类同步失败：远端分类文件格式无效',
            pendingUploadCount: 1,
          );
          _reportSyncResult(
            SyncModule.categories,
            result,
            scope: userCode,
            source: '日程页',
          );
          return result;
        }
        remoteDoc = parseCategoryDocument(pullResult.content);
      } else if (pullResult.notFound) {
        remoteDoc = const CategoryDocument();
      } else {
        // 拉取失败（网络/限流/权限）时绝不能继续推送，否则会用本地内容
        // 覆盖掉远端可能存在的更新。
        _appLogService.warning(
          '分类同步中止：${pullResult.error ?? '远端分类不可读'}',
          source: 'schedule_sync',
        );
        _addScheduleSyncStatus('分类同步中止：远端读取失败');
        final result = SyncOperationResult.failed(
          '分类同步失败：${pullResult.error ?? '远端分类不可读'}',
          pendingUploadCount: 1,
        );
        _reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }
      final merged = mergeCategoryDocuments(local: localDoc, remote: remoteDoc);
      final localCategoryNormalization =
          normalizeCategoriesForStorage(localDoc.categories);
      final remoteCategoryNormalization =
          normalizeCategoriesForStorage(remoteDoc.categories);
      final localIdRemap = _categoryIdRemapForCanonicalCategories(
        localDoc.categories,
        merged.categories,
      );
      final crossDocumentNameConflict = _hasCategoryNameConflict(
        localDoc.categories,
        remoteCategoryNormalization.categories,
      );
      final repairNeeded = localCategoryNormalization.changed ||
          remoteCategoryNormalization.changed ||
          localIdRemap.isNotEmpty ||
          crossDocumentNameConflict;

      // 本地没有可同步的分类与墓碑（新设备 / 只剩本机「临时」占位）时，
      // 只采纳远端结果、绝不推送，避免把远端真实分类覆盖成空。
      final nothingLocalToPush =
          localDoc.categories.isEmpty && localDoc.deletedCategories.isEmpty;
      if (nothingLocalToPush ||
          (categoryDocumentsEquivalent(merged, remoteDoc) && !repairNeeded)) {
        // 规范化后的业务内容已经等于远端时，重复重试无需再次 PUT。
        // 若本地只是旧副本，则仍应用合并结果。
        final applied = _applyMergedCategories(
          merged,
          scheduleRemoteRepair: false,
        );
        if (!applied) {
          final result = const SyncOperationResult.failed(
            '分类同步状态已变化，本地结果未应用',
            pendingUploadCount: 1,
          );
          _reportSyncResult(
            SyncModule.categories,
            result,
            scope: userCode,
            source: '日程页',
          );
          return result;
        }
        _categoriesGiteePending = false;
        final result = const SyncOperationResult.success(message: '分类已确认与远端一致');
        _reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      // 防御：远端旧文档里可能残留本机「临时」占位，推送前统一剥离。
      final pushDocument = CategoryDocument(
        updatedAt: merged.updatedAt,
        categories: _syncableCategories(merged.categories),
        deletedCategories: merged.deletedCategories,
      );
      final pushResult = await _categorySyncDependencies.pushCategories(
        token: token,
        userCode: userCode,
        content: encodeCategoryDocument(pushDocument, nowMs: nowMs),
        commitMessage: 'categories($userCode): sync',
        // 用上面那次拉取拿到的版本做乐观并发校验，避免覆盖并发更新。
        expectedSha: pullResult.success ? pullResult.sha : null,
        expectNotFound: pullResult.notFound,
      );
      if (!pushResult.success) {
        _appLogService.warning(
          '分类同步失败：${pushResult.error ?? '推送失败'}',
          source: 'schedule_sync',
        );
        _addScheduleSyncStatus('分类推送失败：${pushResult.error ?? '未知错误'}');
        final result = SyncOperationResult.failed(
          '分类同步失败：${pushResult.error ?? '推送失败'}',
          pendingUploadCount: 1,
        );
        _reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }
      if (!_isScheduleReady ||
          _scheduleOverwriteJournalCleanupPending ||
          !_hasSelectedScheduleUser ||
          _scheduleUser.code != userCode) {
        return cancellationResult();
      }

      final applied = _applyMergedCategories(
        merged,
        scheduleRemoteRepair: false,
      );
      if (!applied) {
        _addScheduleSyncStatus('分类同步状态已变化，本地结果未应用');
        final result = const SyncOperationResult.failed(
          '分类同步状态已变化，本地结果未应用',
          pendingUploadCount: 1,
        );
        _reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }
      _categoriesGiteePending = false;
      _addScheduleSyncStatus('分类已同步');
      final result = const SyncOperationResult.success(message: '分类同步完成');
      _reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      Future.delayed(const Duration(seconds: 3), () {
        _addScheduleSyncStatus('');
      });
      return result;
    } catch (e, stackTrace) {
      debugPrint('分类同步失败: $e');
      _recordAppError('分类同步失败', e, stackTrace);
      _addScheduleSyncStatus('分类同步失败: $e');
      final result = SyncOperationResult.failed(
        '分类同步失败：$e',
        pendingUploadCount: 1,
      );
      _reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      return result;
    } finally {
      _categoriesGiteeSyncing = false;
    }
  }

  bool _canContinueCategoryPull(String userCode) {
    return _isScheduleIdentityReady &&
        !_scheduleIdentityMutationInProgress &&
        !_scheduleOverwriteJournalCleanupPending &&
        !_remoteViewEnabled &&
        !_remoteViewTransitionInProgress &&
        _hasSelectedScheduleUser &&
        _scheduleUser.code == userCode;
  }

  /// 从 Gitee 拉取当前身份的分类并合并到本地（只拉不推）。
  ///
  /// 普通后台恢复使用冷却时间，手动同步和身份切换可以强制刷新。
  Future<bool> pullCategoriesFromGitee({bool force = false}) async {
    final result = await _pullCategoriesFromGiteeResult(force: force);
    // null 表示这次没有真正发起远端请求（未就绪、冷却中或已有任务），
    // 不应该把它记成一次成功或失败。
    if (result == null) return false;
    _reportSyncResult(
      SyncModule.categories,
      result,
      scope: _scheduleSyncScope,
      source: '日程页',
    );
    return result.succeeded;
  }

  Future<SyncOperationResult?> _pullCategoriesFromGiteeResult({
    bool force = false,
  }) async {
    if (!_isScheduleIdentityReady ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewEnabled ||
        _remoteViewTransitionInProgress ||
        !_hasSelectedScheduleUser) {
      return null;
    }

    final userCode = _scheduleUser.code;
    final now = DateTime.now();
    if (!force &&
        _lastCategoryPullAt != null &&
        _lastCategoryPullUserCode == userCode &&
        now.difference(_lastCategoryPullAt!) < _categoryPullCooldown) {
      return null;
    }
    if (_categoriesGiteeSyncing) return null;

    final hadPending = hasPendingCategoriesGiteeUpload;
    _categoriesGiteeSyncing = true;
    try {
      final token = await _categorySyncDependencies.loadToken();
      if (!_canContinueCategoryPull(userCode) ||
          token == null ||
          token.isEmpty) {
        return const SyncOperationResult.offline(
          '分类远端未连接，本地修改会保留',
          pendingUploadCount: 1,
        );
      }

      // 记录请求时间而不是成功时间，避免网络失败时连续恢复前台造成重试风暴。
      _lastCategoryPullAt = DateTime.now();
      _lastCategoryPullUserCode = userCode;
      final pullResult = await _categorySyncDependencies.pullCategories(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueCategoryPull(userCode)) return null;
      if (!pullResult.success || pullResult.content == null) {
        _appLogService.warning(
          pullResult.notFound
              ? '分类拉取无数据：$userCode'
              : '分类拉取失败：${pullResult.error ?? '远端数据不可用'}',
          source: 'schedule_sync',
        );
        return SyncOperationResult.failed(
          '分类同步失败：${pullResult.error ?? '远端数据不可用'}',
          pendingUploadCount: 1,
        );
      }

      final localCategories = _syncableCategories(_categories);
      final localCategoryNormalization =
          normalizeCategoriesForStorage(localCategories);
      final localDoc = CategoryDocument(
        updatedAt: _categoriesDocUpdatedAt,
        categories: localCategories,
        deletedCategories: Map.from(_deletedCategories),
      );
      final remoteDoc = parseCategoryDocument(pullResult.content);
      final remoteCategoryNormalization =
          normalizeCategoriesForStorage(remoteDoc.categories);
      final merged = mergeCategoryDocuments(local: localDoc, remote: remoteDoc);
      final localIdRemap = _categoryIdRemapForCanonicalCategories(
        localCategories,
        merged.categories,
      );
      final crossDocumentNameConflict = _hasCategoryNameConflict(
        localCategories,
        remoteCategoryNormalization.categories,
      );
      final repairNeeded = localCategoryNormalization.changed ||
          remoteCategoryNormalization.changed ||
          localIdRemap.isNotEmpty ||
          crossDocumentNameConflict;
      final applied = _applyMergedCategories(
        merged,
        scheduleRemoteRepair: repairNeeded,
      );
      if (!applied) {
        _appLogService.warning(
          '分类拉取结果未应用：$userCode（同步状态已变化）',
          source: 'schedule_sync',
        );
        return const SyncOperationResult.failed(
          '分类同步状态已变化，本地结果未应用',
          pendingUploadCount: 1,
        );
      }
      _appLogService.info(
        '分类拉取成功：$userCode（远端 ${remoteDoc.categories.length} 个，合并后 ${merged.categories.length} 个）',
        source: 'schedule_sync',
      );
      if (hadPending || _categoriesGiteePending) {
        // 启动恢复时 pending 可能只存在同步状态中心；本次拉取没有完成
        // 上传，不能让同步中心把本地修改误显示成已完成。
        _categoriesGiteePending = true;
        _categoriesUserCode = userCode;
      }
      if (repairNeeded) {
        return const SyncOperationResult.success(
          message: '分类已拉取，修复内容待上传',
          pendingUploadCount: 1,
        );
      }
      if (hadPending || _categoriesGiteePending) {
        return const SyncOperationResult.pending(
          '分类已拉取，本地修改仍待上传',
          pendingUploadCount: 1,
        );
      }
      return const SyncOperationResult.success(message: '分类同步完成');
    } catch (e, stackTrace) {
      debugPrint('分类拉取失败: $e');
      _recordAppError('分类拉取失败', e, stackTrace);
      return SyncOperationResult.failed('分类同步失败：$e');
    } finally {
      _categoriesGiteeSyncing = false;
    }
  }

  /// 将合并结果写回本地分类状态并持久化。
  bool _applyMergedCategories(
    CategoryDocument merged, {
    bool scheduleRemoteRepair = false,
  }) {
    if (!_isScheduleReady ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return false;
    }
    final previousCategories = List<Category>.from(_categories);
    final normalized = normalizeCategoriesForStorage(merged.categories);
    final idRemap = _categoryIdRemapForCanonicalCategories(
      previousCategories,
      normalized.categories,
    );
    _remapCategoryReferences(idRemap);
    final nextById = {
      for (final category in normalized.categories) category.id: category,
    };
    for (final previous in previousCategories) {
      if (previous.name == temporaryCategoryName ||
          idRemap.containsKey(previous.id)) {
        continue;
      }
      final next = nextById[previous.id];
      if (next == null && !merged.deletedCategories.containsKey(previous.id)) {
        continue;
      }
      final deletedAt =
          next?.updatedAt ?? merged.deletedCategories[previous.id];
      final timestamp = deletedAt != null && deletedAt > 0
          ? deletedAt
          : DateTime.now().millisecondsSinceEpoch;
      if (next == null) {
        _upsertDeletedRelation(
          categoryId: previous.id,
          parentName: previous.name,
          eventName: previous.name,
          isParentEvent: true,
          deletedAt: timestamp,
        );
      }
      final survivingChildren = <String>{
        ...?next?.subCategories,
        ...?next?.hiddenSubCategories,
      };
      for (final child in {
        ...previous.subCategories,
        ...previous.hiddenSubCategories,
      }.difference(survivingChildren)) {
        _upsertDeletedRelation(
          categoryId: previous.id,
          parentName: next?.name ?? previous.name,
          eventName: child,
          isParentEvent: false,
          deletedAt: timestamp,
        );
      }
    }
    _categories = List<Category>.from(normalized.categories);
    // 合并结果来自远端文档、不含本机「临时」占位，这里补回本机入口。
    _ensureTempCategory();
    _partitionArchivedLast();
    _deletedCategories
      ..clear()
      ..addAll(merged.deletedCategories);
    _invalidateLabelCategoryIdCache();
    _removeDeletedRelationsForLiveLabels();
    _categoriesDocUpdatedAt = merged.updatedAt;
    _markCategoriesChanged();
    if (scheduleRemoteRepair) _markCategoriesGiteePending();
    _saveData();
    notifyListeners();
    return true;
  }

  /// 从 Gitee 拉取指定用户日程并合并到指定日期。
  /// [date] 为 null 时拉取当前选中日期。
  /// [showProgress] 为 false 时用于后台日期切换拉取，不显示底部进度条。
  Future<bool> pullScheduleFromGitee({
    String? userCode,
    DateTime? date,
    int? requestRevision,
    bool allowRemoteViewTransition = false,
    bool showProgress = true,
  }) async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        // 后台轮询正在读写槽位/落盘时不能并发进入，否则会重复请求、
        // 交错保存、重复通知。轮询结束后会补一次切日拉取。
        _scheduleSyncChecking ||
        ((_remoteViewTransitionInProgress || _remoteViewEnabled) &&
            !allowRemoteViewTransition)) {
      return false;
    }
    if (_scheduleOverwriteInProgress) return false;
    if (!_hasSelectedScheduleUser) {
      _addScheduleSyncStatus('请先选择身份');
      return false;
    }
    final dateKey = _getDateKey(date ?? _currentDate);
    final code = userCode ?? _scheduleUser.code;
    final selectedUserCode = _scheduleUser.code;
    _scheduleMergePullsInProgress++;
    _appLogService.info(
      '日程拉取开始：$dateKey（身份 $code）',
      source: 'schedule_sync',
    );
    if (showProgress) {
      _startScheduleSyncProgress('正在拉取日程 $dateKey', total: 1);
    }
    try {
      final token = await _scheduleSyncDependencies.loadToken();
      if (!_canContinueScheduleSync(
            selectedUserCode,
            allowRemoteViewTransition: allowRemoteViewTransition,
          ) ||
          _scheduleOverwriteInProgress ||
          token == null ||
          token.isEmpty) {
        _addScheduleSyncStatus('未配置同步 Token');
        _appLogService.warning('日程拉取未开始：未配置同步 Token', source: 'schedule_sync');
        if (showProgress) {
          _failScheduleSyncProgress('拉取失败：未配置同步 Token');
        }
        return false;
      }
      _addScheduleSyncStatus('拉取中...');
      if (showProgress) {
        _setScheduleSyncProgress(
          message: '正在拉取日程 $dateKey',
          completed: 0,
          total: 1,
        );
      }
      final result = await _scheduleSyncDependencies.pullDay(
        token: token,
        dateKey: dateKey,
        userCode: code,
      );
      if (!_canContinueScheduleSync(
            selectedUserCode,
            allowRemoteViewTransition: allowRemoteViewTransition,
          ) ||
          _scheduleOverwriteInProgress) {
        return false;
      }
      if (result.notFound) {
        _addScheduleSyncStatus('远端无数据');
        _appLogService.warning('日程拉取无数据：$dateKey', source: 'schedule_sync');
        if (showProgress) {
          _finishScheduleSyncProgress(
            '远端无数据：$dateKey',
            completed: 1,
            total: 1,
          );
        }
        Future.delayed(const Duration(seconds: 3), () {
          _addScheduleSyncStatus('');
        });
        if (allowRemoteViewTransition &&
            (requestRevision == null ||
                requestRevision == _schedulePullRevision)) {
          // 远端这天没有文件：缓存空条目，避免下次切换重复拉空日期。
          _storeRemoteViewCacheEntry(code, dateKey, const []);
        }
        return false;
      }
      if (!result.success || result.content == null) {
        final message = result.error ?? '拉取失败';
        _addScheduleSyncStatus(message);
        _appLogService.warning('日程拉取失败：$dateKey，$message',
            source: 'schedule_sync');
        if (showProgress) {
          _failScheduleSyncProgress(
            '拉取失败：$message',
            completed: 0,
            total: 1,
          );
        }
        return false;
      }
      if (requestRevision != null && requestRevision != _schedulePullRevision) {
        return false;
      }

      if (_initializationFailed || _scheduleOverwriteJournalCleanupPending) {
        return false;
      }
      final remote = parseScheduleContent(result.content);
      if (!remote.isValid) {
        // 远端含非法记录（如 l:null 空标签）：拒绝合并/应用，本地保持原状。
        final message = '远端日程数据异常（$dateKey）：${remote.error}';
        _addScheduleSyncStatus(message);
        _appLogService.warning(
          '日程拉取拒绝：$dateKey 远端数据异常：${remote.error}',
          source: 'schedule_sync',
        );
        if (showProgress) {
          _failScheduleSyncProgress(
            '拉取失败：$message',
            completed: 0,
            total: 1,
          );
        }
        return false;
      }
      final daySlots = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
      final localEntries = _serializeRecordedSlots(daySlots);
      final merged = mergeScheduleSlots(
        localEntries: localEntries,
        remoteEntries: remote.slots,
      );
      final localChanged = !scheduleSlotsEquivalent(merged, localEntries);
      _applyScheduleEntriesToSlots(daySlots, merged);
      _markAllSlotsDirty();
      if (!_remoteViewEnabled) {
        final saved = await _saveData();
        if (!_canContinueScheduleSync(
              selectedUserCode,
              allowRemoteViewTransition: allowRemoteViewTransition,
            ) ||
            !saved) {
          return false;
        }
      }
      if (!_canContinueScheduleSync(
        selectedUserCode,
        allowRemoteViewTransition: allowRemoteViewTransition,
      )) {
        return false;
      }
      if (allowRemoteViewTransition) {
        // 只缓存校验过的远端原始条目（不是 merged），供远程视图下次切换秒显。
        _storeRemoteViewCacheEntry(code, dateKey, remote.slots);
      }
      if (localChanged &&
          !allowRemoteViewTransition &&
          code == selectedUserCode) {
        // 远端（另一台设备）真的改动了这一天：补推一次飞书，避免镜像长期落后。
        _markFeishuPendingAfterRemoteApply(dateKey);
      }
      notifyListeners();
      _addScheduleSyncStatus('已同步');
      _appLogService.info(
        '日程拉取成功：$dateKey（远端 ${remote.slots.length} 条，合并后 ${merged.length} 条）',
        source: 'schedule_sync',
      );
      if (showProgress) {
        _finishScheduleSyncProgress(
          '日程拉取完成：$dateKey',
          completed: 1,
          total: 1,
        );
      }
      Future.delayed(const Duration(seconds: 3), () {
        _addScheduleSyncStatus('');
      });
      return true;
    } catch (e, stackTrace) {
      _addScheduleSyncStatus('拉取失败: $e');
      if (showProgress) {
        _failScheduleSyncProgress(
          '拉取失败：$e',
          completed: 0,
          total: 1,
        );
      }
      _recordAppError('日程拉取失败', e, stackTrace);
      return false;
    } finally {
      if (showProgress &&
          _scheduleSyncProgress != null &&
          !_scheduleSyncProgress!.isFinished &&
          !_scheduleSyncProgress!.isError) {
        _failScheduleSyncProgress('日程拉取已取消', completed: 0, total: 1);
      }
      _scheduleMergePullsInProgress--;
    }
  }

  /// 切换查看对方日程。打开时显示纯远端数据；关闭时恢复本地数据。
  /// Windows 三列视图下覆盖选中日及前后各一天，安卓仅覆盖选中日。
  Future<void> toggleRemoteScheduleView() async {
    if (!_canStartRemoteViewTransition()) {
      return;
    }
    final selectedUserCode = _scheduleUser.code;
    final transitionEpoch = ++_remoteViewTransitionEpoch;
    _remoteViewTransitionInProgress = true;
    bool transitionIsStillValid() =>
        !_isDisposed &&
        _remoteViewTransitionInProgress &&
        _remoteViewTransitionEpoch == transitionEpoch &&
        _hasSelectedScheduleUser &&
        _scheduleUser.code == selectedUserCode &&
        !_scheduleOverwriteInProgress &&
        !_scheduleOverwriteCleanupInProgress &&
        !_scheduleOverwriteJournalCleanupPending;

    try {
      final requestRevision = ++_schedulePullRevision;
      if (_remoteViewEnabled) {
        // 关闭：按备份过的日期逐一恢复本地数据
        final backupKeys = _remoteViewBackup.keys.toList();
        final remoteSlotsBeforeRestore = <String, List<TimeSlot>>{};
        final remoteSlotKeys = <String>{};
        for (final dk in backupKeys) {
          final existing = _dailySlots[dk];
          if (existing == null) continue;
          remoteSlotKeys.add(dk);
          remoteSlotsBeforeRestore[dk] = _cloneSlots(existing);
        }
        for (final dk in backupKeys) {
          final slots = _dailySlots[dk] ?? _generateInitialSlots();
          final backup = parseScheduleContent(_remoteViewBackup[dk]);
          _clearDaySlots(slots, clearModifiedAt: true);
          for (final map in backup.slots) {
            final idx = _parseInt(map['i']);
            if (idx == null) continue;
            if (idx >= 0 && idx < slots.length) {
              if (map['del'] == true) {
                // 删除墓碑：恢复为删除状态，避免被当成"空 label 的已记录槽"
                slots[idx].isFromCalendar = map['fc'] == true;
                final delTs = _parseInt(map['ts']);
                if (delTs != null && delTs > 0) {
                  slots[idx].deletedAt =
                      DateTime.fromMillisecondsSinceEpoch(delTs);
                }
                continue;
              }
              final label = map['l']?.toString();
              if (label == null || label.isEmpty) {
                // 与其它加载路径一致：无标签 live 条目按删除意图还原，
                // 不落入"已记录但无内容"状态。
                final delTs = _parseInt(map['ts']);
                slots[idx].deletedAt = DateTime.fromMillisecondsSinceEpoch(
                  (delTs != null && delTs > 0)
                      ? delTs
                      : DateTime.now().millisecondsSinceEpoch,
                );
                if (map['fc'] == true) slots[idx].isFromCalendar = true;
                continue;
              }
              slots[idx].recorded = true;
              slots[idx].label = label;
              slots[idx].categoryId = map['cid']?.toString();
              if (map['c'] != null) {
                final colorVal = _parseInt(map['c']);
                if (colorVal != null) {
                  slots[idx].color = AppSemanticColors.opaque(Color(colorVal));
                }
              }
              if (map['fc'] == true) slots[idx].isFromCalendar = true;
              if (map['eid'] != null) {
                slots[idx].calendarEventId = map['eid']?.toString();
              }
              final ts = _parseInt(map['ts']);
              if (ts != null && ts > 0) {
                slots[idx].modifiedAt = DateTime.fromMillisecondsSinceEpoch(ts);
              }
            }
          }
        }
        if (backupKeys.isNotEmpty) {
          _markAllSlotsDirty();
          final saved = await _saveDataForRemoteViewTransition(transitionEpoch);
          if (!transitionIsStillValid() || !saved) {
            _restoreRemoteViewSlots(
              backupKeys,
              remoteSlotsBeforeRestore,
              remoteSlotKeys,
            );
            if (!_isDisposed) notifyListeners();
            return;
          }
        }
        if (!transitionIsStillValid()) return;
        _remoteViewBackup.clear();
        _remoteViewEnabled = false;
      } else {
        // 打开：备份本地，清空日期，拉取纯远端数据
        // 注意顺序很重要：先取消待处理同步 → 保存当前数据 → 再切换视图

        // 1) 取消待处理的自动同步定时器，防止 3 秒后将对方数据推送到当前用户文件
        _scheduleGiteeTimer?.cancel();
        _scheduleGiteeTimer = null;
        _debounceTimer?.cancel();
        _debounceTimer = null;

        // 2) 先持久化当前用户的最新编辑，确保不丢失
        final saved = await _saveDataForRemoteViewTransition(transitionEpoch);
        if (!transitionIsStillValid() ||
            !saved ||
            _initializationFailed ||
            _scheduleOverwriteJournalCleanupPending) {
          return;
        }

        // 3) 备份并清空（Windows 三天 / 安卓一天）
        final dates = _getRemoteViewDates();
        for (final d in dates) {
          _backupAndClearDay(_getDateKey(d));
        }
        _markAllSlotsDirty();
        if (!transitionIsStillValid()) return;

        // 5) 提前标记远程视图状态，这样 pullScheduleFromGitee 内部的
        //    `if (!_remoteViewEnabled) _saveData()` 不会错误地保存到本地缓存
        _remoteViewEnabled = true;

        // 6) 拉取对方的文件（独立文件，无需过滤）；Windows 逐日拉取三天。
        //    先在同步段内套用缓存（若有）并立刻通知，使网格秒显；随后无论是否
        //    命中缓存，都对全部可见日期各拉一次最新。
        final otherCode = _scheduleUser.code == 'g' ? 'j' : 'g';
        var appliedFromCache = false;
        for (final d in dates) {
          if (_applyRemoteViewCacheEntryIfPresent(otherCode, _getDateKey(d))) {
            appliedFromCache = true;
          }
        }
        if (appliedFromCache) notifyListeners();

        for (final d in dates) {
          if (!transitionIsStillValid() ||
              _initializationFailed ||
              _scheduleOverwriteJournalCleanupPending) {
            return;
          }
          await pullScheduleFromGitee(
            userCode: otherCode,
            date: d,
            requestRevision: requestRevision,
            allowRemoteViewTransition: true,
          );
          if (!transitionIsStillValid() ||
              _initializationFailed ||
              _scheduleOverwriteJournalCleanupPending) {
            return;
          }
        }
        // 拉取后不保存到本地持久化——由提前设置的 _remoteViewEnabled 保证
      }
      if (transitionIsStillValid()) notifyListeners();
    } finally {
      if (_remoteViewTransitionEpoch == transitionEpoch) {
        _remoteViewTransitionInProgress = false;
      }
    }
  }

  bool _canStartRemoteViewTransition() {
    if (!_isScheduleIdentityReady ||
        _remoteViewTransitionInProgress ||
        _scheduleOverwriteInProgress ||
        _scheduleOverwriteCleanupInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _scheduleIdentityMutationInProgress) {
      return false;
    }
    if (!_hasSelectedScheduleUser) {
      _addScheduleSyncStatus('请先选择身份');
      return false;
    }
    if (_hasScheduleSyncInFlight) {
      _addScheduleSyncStatus('已有日程同步任务，远程视图切换已忽略');
      return false;
    }
    return true;
  }

  List<TimeSlot> _cloneSlots(List<TimeSlot> source) {
    return source
        .map(
          (slot) => TimeSlot(
            hour: slot.hour,
            minute10: slot.minute10,
            recorded: slot.recorded,
            label: slot.label,
            categoryId: slot.categoryId,
            color: slot.color,
            isFromCalendar: slot.isFromCalendar,
            calendarEventId: slot.calendarEventId,
            modifiedAt: slot.modifiedAt,
            deletedAt: slot.deletedAt,
          ),
        )
        .toList();
  }

  void _restoreRemoteViewSlots(
    List<String> backupKeys,
    Map<String, List<TimeSlot>> snapshots,
    Set<String> existingKeys,
  ) {
    for (final dk in backupKeys) {
      final snapshot = snapshots[dk];
      if (snapshot != null) {
        _dailySlots[dk] = _cloneSlots(snapshot);
      } else if (!existingKeys.contains(dk)) {
        _dailySlots.remove(dk);
      }
    }
    // The local restore has not been persisted. Keep the next close attempt
    // responsible for writing it, while the remote view remains read-only.
    _allSlotsDirty = true;
    _invalidateStatisticsCache();
  }

  /// 远程视图覆盖的日期：Windows 三列（选中日 ±1 天），安卓仅选中日。
  List<DateTime> _getRemoteViewDates() {
    return scheduleDatesForView(
      _currentDate,
      desktop: _usesDesktopScheduleView,
    );
  }

  // --- 远程视图缓存（查看对方日程）---
  //
  // 缓存只负责「先秒显」：进入/切日时若有缓存就先套用出内容，随后对全部可见
  // 日期各拉一次最新，因此不做新鲜度过期判定。按「对方身份码」分片，只存校验
  // 过的远端 entries。

  /// 命中缓存则套用并返回 true；无缓存返回 false。
  bool _applyRemoteViewCacheEntryIfPresent(String code, String dateKey) {
    final entry = _remoteViewCache[code]?[dateKey];
    if (entry == null) return false;
    final daySlots = _dailySlots.putIfAbsent(dateKey, _generateInitialSlots);
    final merged = mergeScheduleSlots(
      localEntries: _serializeRecordedSlots(daySlots),
      remoteEntries: entry.entries,
    );
    _applyScheduleEntriesToSlots(daySlots, merged);
    return true;
  }

  /// 写入缓存。只缓存「对方」（code 不等于当前身份）；深拷贝条目；超上限淘汰最旧。
  void _storeRemoteViewCacheEntry(
    String code,
    String dateKey,
    List<Map<String, dynamic>> entries,
  ) {
    if (_hasSelectedScheduleUser && code == _scheduleUser.code) return;
    final byDate = _remoteViewCache.putIfAbsent(code, () => {});
    byDate[dateKey] = _RemoteViewCacheEntry(
      entries: entries.map((e) => Map<String, dynamic>.from(e)).toList(),
      fetchedAt: DateTime.now(),
    );
    if (_remoteViewCacheMaxDays > 0 &&
        byDate.length > _remoteViewCacheMaxDays) {
      String? oldestKey;
      DateTime? oldestAt;
      byDate.forEach((key, value) {
        if (oldestAt == null || value.fetchedAt.isBefore(oldestAt!)) {
          oldestAt = value.fetchedAt;
          oldestKey = key;
        }
      });
      if (oldestKey != null) byDate.remove(oldestKey);
    }
  }

  void _clearRemoteViewCache() => _remoteViewCache.clear();

  /// 仅供测试断言缓存条目数（读全部身份分片）。
  @visibleForTesting
  int get remoteViewCacheEntryCount =>
      _remoteViewCache.values.fold(0, (sum, byDate) => sum + byDate.length);

  /// 清空一天的槽位数据（远程视图备份/恢复用）
  void _clearDaySlots(List<TimeSlot> slots, {bool clearModifiedAt = false}) {
    for (final s in slots) {
      s.recorded = false;
      s.label = null;
      s.categoryId = null;
      s.color = null;
      s.isFromCalendar = false;
      s.calendarEventId = null;
      s.deletedAt = null;
      if (clearModifiedAt) s.modifiedAt = null;
    }
  }

  /// 本地与云端日历不一致时标记（与是否已登录无关）
  void _markPendingSync([String? dateKey]) {
    if (!_isScheduleReady ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    final key = dateKey ?? _getDateKey(_currentDate);
    _recordPendingGiteeOwner(key);
    _pendingSyncState.markGitee(key);
    if (_supportsGoogleCalendarSync) {
      _pendingSyncState.markGoogle(key);
    }
    _syncDirty = true;
    _markScheduleGiteePending(key);
    _markFeishuCalendarPending(key);
  }

  /// 清除某天在 [userCode]（默认当前身份）下的待推送状态。
  ///
  /// 仍有其它身份欠着这一天时，它必须留在共享待同步队列里，否则那个身份的
  /// 修改就再也补不上了。
  void _clearPendingGiteeForDate([String? dateKey, String? userCode]) {
    if (!_isScheduleReady ||
        _scheduleOverwriteCleanupInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    final key = dateKey ?? _getDateKey(_currentDate);
    final release = _releasePendingGiteeOwner(
      key,
      userCode ?? _scheduleUser.code,
    );
    var changed = release.removed;
    if (release.empty && _pendingSyncState.giteeDates.contains(key)) {
      _pendingSyncState.clearGitee(key);
      changed = true;
    }
    if (!changed) return;
    _syncDirty = true;
    notifyListeners();
    _saveData();
  }

  bool _hasLocalScheduleStateForGoogleSync(String dateKey) {
    return _dailySlots[dateKey]?.any(
          (slot) =>
              !slot.isFromCalendar && (slot.recorded || slot.deletedAt != null),
        ) ??
        false;
  }

  /// 应用切到后台：取消防抖计时、立即把本地数据与待同步标记写入磁盘
  Future<void> onAppBackgrounded() async {
    // 停轮询必须放在守卫之前：切后台时若正处于远程视图或提交清理中，
    // 下面的提前返回会让定时器继续唤醒，等于没有后台停止。
    // 同时置前台标志，阻止切后台之后才跑完的初始化/身份切换把定时器装回来。
    _isAppForeground = false;
    _stopScheduleAutoRefreshTimer();
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _scheduleGiteeTimer?.cancel();
    _scheduleGiteeTimer = null;
    // 本地保存先完成，不能让网络等待延长普通编辑的防抖窗口。
    await _saveData();
    // 这次补推是有意的，必须真的执行：先等正在跑的轮询释放同步锁（最多 5 秒）。
    // 超时或仍被占用就记成"欠一次后台补推"，由轮询收尾补做，不会丢。
    _backgroundFlushOwed = true;
    final inFlight = _scheduleAutoRefreshInFlight;
    if (inFlight != null) {
      await inFlight.timeout(const Duration(seconds: 5),
          onTimeout: () => false);
    }
    if (await _flushPendingScheduleGiteeSync()) {
      _backgroundFlushOwed = false;
    }
    if (_initializationFailed || _scheduleOverwriteJournalCleanupPending) {
      return;
    }
    await _saveData();
  }

  /// 应用回到前台：先起自动刷新定时器并立即检查一次日程，再在冷却时间外刷新分类。
  /// 日程必须排在分类之前——[_hasScheduleSyncInFlight] 含分类同步标志，
  /// 顺序反过来会让日程刷新被自己的守卫挡掉。
  Future<void> onAppResumed() async {
    // 先把前台标志置回来，否则下面的刷新会被自己的前台守卫挡掉。
    _isAppForeground = true;
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed) {
      return;
    }
    // 后台过夜后回到前台：仍停留在“今天”的话直接推进到新的一天，
    // 后面的日程刷新才会落在正确的可见日期上。
    final advancedToToday = advanceToTodayIfNeeded();
    _ensureScheduleAutoRefreshTimer();
    // 同一天回前台不会经过 goToDate，这里补一次刷新，让小组件的 now 线与
    // 「当前」跟上；跨日的刷新已由 goToDate 内部完成。身份切换进行中不刷，
    // 等 _loadData 收尾后再写，避免先落一份旧身份的数据。
    if (!advancedToToday && !_scheduleIdentityMutationInProgress) {
      await _refreshHomeWidget();
    }
    await refreshSchedulesFromRemoteInBackground();
    if (_isDisposed || _initializationFailed) return;
    await pullCategoriesFromGitee();
    // 切后台时被取消的飞书推送、以及上一轮失败待重试的日期，回前台补一次。
    // 放在日程拉取之后：这样补推用的是刚合并过的本地数据。
    if (!_isDisposed && !_feishuAuthLost) {
      _feishuRetryTimer?.cancel();
      _feishuRetryTimer = null;
      _pendingFeishuDateKeys.addAll(_retryFeishuDateKeys);
      _retryFeishuDateKeys.clear();
      if (_pendingFeishuDateKeys.isNotEmpty) _scheduleFeishuFlush();
    }
  }

  /// 统一同步：始终同步到 Gitee，若开启 Google 日历同步则同时同步 Google。
  ///
  /// 同步中心使用这个按模块的包装入口。底层同步实现仍由本 Provider
  /// 持有，因而能复用已有锁、pending 日期和远端合并逻辑。
  Future<SyncOperationResult> syncModuleForCenter(SyncModule module) async {
    // 由同步中心发起的同步，结果由控制器统一上报；这里的内部入口不再
    // 重复上报，否则同一次失败会被记两次。
    _centerOwnedReportingModules.add(module);
    try {
      return await _syncModuleForCenterInternal(module);
    } finally {
      _centerOwnedReportingModules.remove(module);
    }
  }

  Future<SyncOperationResult> _syncModuleForCenterInternal(
    SyncModule module,
  ) async {
    if (!_isInitialLoadFinished || !_scheduleUserLoadFinished) {
      return const SyncOperationResult.offline('本地同步状态仍在准备，请稍后重试');
    }
    if (_initializationFailed) {
      return SyncOperationResult.offline(
        _initializationFailureMessage ?? '本地数据未准备好，暂时无法同步',
      );
    }
    if (_isDisposed) {
      return const SyncOperationResult.failed('同步服务已结束，请重新打开应用');
    }
    if (module == SyncModule.googleCalendar && !googleCalendarSyncEnabled) {
      return const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (module == SyncModule.googleCalendar && !_isGoogleCalendarSignedIn) {
      return const SyncOperationResult.offline('Google 日历尚未连接，联网并重新连接后再试');
    }
    if (module == SyncModule.schedule && _remoteViewEnabled) {
      return const SyncOperationResult.skipped('远程视图下不推送');
    }
    if (!_hasSelectedScheduleUser) {
      return const SyncOperationResult.offline('请先在“我的”中选择身份后再同步');
    }
    if (_hasScheduleSyncInFlight) {
      return const SyncOperationResult.busy('已有同步任务正在进行，请稍后再试');
    }

    try {
      switch (module) {
        case SyncModule.schedule:
          _scheduleGiteeTimer?.cancel();
          _scheduleGiteeTimer = null;
          return await syncAllSchedulesToGitee() ??
              const SyncOperationResult.skipped('日程同步未执行，请稍后重试');
        case SyncModule.categories:
          _categoriesGiteeTimer?.cancel();
          _categoriesGiteeTimer = null;
          if (hasPendingCategoriesGiteeUpload) {
            return await _syncCategoriesToGitee() ??
                const SyncOperationResult.skipped('分类同步未执行，请稍后重试');
          }
          final result = await _pullCategoriesFromGiteeResult(force: true);
          if (result == null) {
            return const SyncOperationResult.skipped('分类同步未执行，请稍后重试');
          }
          if (result.succeeded && hasPendingCategoriesGiteeUpload) {
            return const SyncOperationResult.pending(
              '分类已拉取，但仍有修复内容待上传',
              pendingUploadCount: 1,
            );
          }
          return result;
        case SyncModule.targets:
          final hadPending = hasPendingTargetsGiteeUpload;
          _targetsGiteeTimer?.cancel();
          _targetsGiteeTimer = null;
          if (hadPending) {
            // 目标待上传标记此前只存在内存中。若应用在防抖或失败后重启，
            // 真实待处理事实来自状态中心；把它恢复为本次写入队列，确保
            // “全部重试”不会只拉取而不上传。
            _targetsGiteePending = true;
            _targetsUserCode = _scheduleUser.code;
            return await _syncTargetsToGitee();
          }
          return await _pullTargetsFromGitee();
        case SyncModule.diary:
        case SyncModule.wakeUp:
        case SyncModule.travel:
        case SyncModule.checkIn:
          return const SyncOperationResult.failed('该模块由同步中心服务处理');
        case SyncModule.googleCalendar:
          if (pendingGoogleSyncDates.isNotEmpty) {
            return await synchronizeAllPendingCalendars() ??
                const SyncOperationResult.skipped(
                  'Google 日历同步未执行，请稍后重试',
                );
          } else {
            return await synchronizeCalendar() ??
                const SyncOperationResult.skipped(
                  'Google 日历同步未执行，请稍后重试',
                );
          }
      }
    } catch (e, stackTrace) {
      _recordAppError('同步中心${module.label}同步失败', e, stackTrace);
      return SyncOperationResult.failed('同步失败：$e');
    }
  }

  Future<void> syncAll() async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    await pullCategoriesFromGitee(force: true);
    if (_isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return;
    }
    if (isDesktopPlatform) {
      _scheduleGiteeTimer?.cancel();
      _scheduleGiteeTimer = null;
      await syncAllSchedulesToGitee();
      return;
    }
    // 保持当天优先，随后处理其他待同步日期。
    _scheduleGiteeTimer?.cancel();
    _scheduleGiteeTimer = null;
    final currentKey = _getDateKey(_currentDate);
    final giteeDates = PendingSyncState.orderDates(
      {...pendingGiteeSyncDates, currentKey},
      priorityDate: currentKey,
    );
    for (final dateKey in giteeDates) {
      if (_initializationFailed ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled) {
        return;
      }
      await syncScheduleToGitee(dateKey: dateKey);
    }

    // 若开启了 Google 日历同步则同步所有 Google 待同步日期。
    if (googleCalendarSyncEnabled) {
      await synchronizeAllPendingCalendars();
    }
  }

  // 合并后的同步方法
  // delay: true 表示自动同步（带防抖），false 表示手动同步（立即执行）
  Future<SyncOperationResult?> synchronizeCalendar({bool delay = false}) async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !googleCalendarSyncEnabled) {
      if (!delay) {
        _addSyncStatus('Google 日历同步已关闭');
        _statusCoordinator?.reportDisabled(
          SyncModule.googleCalendar,
          'Google 日历同步已关闭',
        );
      }
      return delay
          ? null
          : const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (_scheduleOverwriteInProgress) {
      return delay
          ? null
          : const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }
    final syncGeneration = _googleSyncGeneration;
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();

    Future<SyncOperationResult> executeSync() async {
      if (_isDisposed ||
          _initializationFailed ||
          _scheduleIdentityMutationInProgress ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled ||
          syncGeneration != _googleSyncGeneration ||
          _isSyncing ||
          _scheduleOverwriteInProgress) {
        return const SyncOperationResult.skipped('Google 日历同步已取消');
      }

      if (!_isGoogleCalendarSignedIn) {
        final result = SyncOperationResult.offline(
          GoogleCalendarService.needsCalendarReconnect
              ? '日历未连接，请在设置中重新连接'
              : '未登录 Google 账号，无法同步',
          pendingUploadCount: pendingGoogleSyncDates.length,
        );
        _reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) {
          final msg = GoogleCalendarService.needsCalendarReconnect
              ? '日历未连接，请在设置中重新连接'
              : '未登录 Google 账号，无法同步';
          _addSyncStatus(msg);
        }
        return result;
      }

      final currentKey = _getDateKey(_currentDate);
      final hadPending = pendingGoogleSyncDates.contains(currentKey);
      final hadLocalState = _hasLocalScheduleStateForGoogleSync(currentKey);
      _isSyncing = true;
      _reportSyncBegin(
        SyncModule.googleCalendar,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      SyncOperationResult cancellationResult() {
        const result = SyncOperationResult.skipped('Google 日历同步已取消');
        _reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        return result;
      }

      try {
        _addSyncStatus("开始同步");
        if (delay) await Future.delayed(const Duration(milliseconds: 500));
        if (_isDisposed ||
            _initializationFailed ||
            _scheduleIdentityMutationInProgress ||
            _scheduleOverwriteJournalCleanupPending ||
            _remoteViewTransitionInProgress ||
            _remoteViewEnabled ||
            syncGeneration != _googleSyncGeneration ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }

        if (!_syncStatusController.isClosed) {
          _addSyncStatus("SYNCING");
        }

        bool pullOk = await pullGoogleCalendarForDate(
          _currentDate,
          notify: false,
          syncGeneration: syncGeneration,
        );
        // The pull itself is asynchronous.  An overwrite can begin after the
        // debounce check above, so guard immediately before the upload API.
        if (_isDisposed ||
            _initializationFailed ||
            _scheduleIdentityMutationInProgress ||
            _scheduleOverwriteJournalCleanupPending ||
            _remoteViewTransitionInProgress ||
            _remoteViewEnabled ||
            syncGeneration != _googleSyncGeneration ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }
        if (!pullOk) {
          if (hadPending || hadLocalState) {
            _pendingSyncState.markGoogle(currentKey);
            _syncDirty = true;
          }
          var result = SyncOperationResult.failed(
            'Google 日历拉取失败，请稍后重试',
            pendingUploadCount: pendingGoogleSyncDates.length,
          );
          if (!await _saveData()) {
            result = SyncOperationResult.failed(
              'Google 日历同步状态保存失败，请稍后重试',
              pendingUploadCount: pendingGoogleSyncDates.length,
            );
          }
          _reportSyncResult(
            SyncModule.googleCalendar,
            result,
            scope: _googleSyncScope,
            source: 'Google 日历',
          );
          if (!delay) _addSyncStatus('从 Google 日历拉取失败');
          return result;
        }
        final pushGoogleDay = _scheduleSyncDependencies.pushGoogleDay ??
            GoogleCalendarService.syncSlotsToGoogle;
        final success = await pushGoogleDay(slots, _currentDate);

        if (_isDisposed ||
            _initializationFailed ||
            _scheduleOverwriteJournalCleanupPending ||
            _remoteViewTransitionInProgress ||
            _remoteViewEnabled ||
            syncGeneration != _googleSyncGeneration ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }

        final completeSuccess = success && pullOk;
        if (completeSuccess) {
          if (pendingGoogleSyncDates.contains(currentKey)) {
            _pendingSyncState.clearGoogle(currentKey);
            _syncDirty = true;
          }
        } else if (hadPending || hadLocalState) {
          // 即使本次是首次尝试，也要把已有本地状态或显式 pending 的日期
          // 留下来，确保同步中心下一次重试仍然有确定的目标。
          _pendingSyncState.markGoogle(currentKey);
          _syncDirty = true;
        }

        var result = completeSuccess
            ? SyncOperationResult.success(
                message: 'Google 日历同步完成',
                pendingUploadCount: pendingGoogleSyncDates.length,
              )
            : SyncOperationResult.failed(
                success ? 'Google 日历拉取失败，请稍后重试' : 'Google 日历同步失败，请稍后重试',
                pendingUploadCount: pendingGoogleSyncDates.length,
              );
        if (!await _saveData()) {
          if (hadPending || hadLocalState) {
            _pendingSyncState.markGoogle(currentKey);
            _syncDirty = true;
          }
          result = SyncOperationResult.failed(
            'Google 日历同步状态保存失败，请稍后重试',
            pendingUploadCount: pendingGoogleSyncDates.length,
          );
        }

        _reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) {
          _addSyncStatus(
            result.succeeded
                ? '同步成功'
                : (pullOk ? '同步失败，请稍后重试' : '从 Google 日历拉取失败'),
          );
        }

        // 延迟重置状态
        Future.delayed(const Duration(seconds: 3), () {
          if (!_syncStatusController.isClosed) {
            _addSyncStatus("IDLE");
          }
        });
        return result;
      } catch (e, stackTrace) {
        if (hadPending || hadLocalState) {
          _pendingSyncState.markGoogle(currentKey);
          _syncDirty = true;
        }
        _recordAppError('Google 日历同步失败', e, stackTrace);
        final result = SyncOperationResult.failed(
          'Google 日历同步失败：$e',
          pendingUploadCount: pendingGoogleSyncDates.length,
        );
        _reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        if (!delay) _addSyncStatus('同步失败，请稍后重试');
        return result;
      } finally {
        _isSyncing = false;
      }
    }

    if (delay) {
      _debounceTimer = Timer(_googleCalendarDebounce, () {
        unawaited(executeSync().then<void>((_) {}));
      });
    } else {
      return await executeSync();
    }
    return null;
  }

  /// 手动同步所有待同步日期（用于个人中心“待同步”按钮）
  Future<SyncOperationResult?> synchronizeAllPendingCalendars() async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !googleCalendarSyncEnabled) {
      _addSyncStatus('Google 日历同步已关闭');
      return googleCalendarSyncEnabled
          ? const SyncOperationResult.skipped('Google 日历同步未执行')
          : const SyncOperationResult.disabled('Google 日历同步已关闭');
    }
    if (_scheduleOverwriteInProgress) {
      return const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();

    // 可能与自动同步并发：等待当前同步完成，避免手动点击被无声忽略
    var waitedMs = 0;
    while (_isSyncing && waitedMs < 10000) {
      await Future.delayed(const Duration(milliseconds: 200));
      waitedMs += 200;
    }
    if (_isDisposed ||
        _initializationFailed ||
        _scheduleIdentityMutationInProgress ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        _isSyncing ||
        _scheduleOverwriteInProgress) {
      _addSyncStatus("同步进行中，请稍后重试");
      return const SyncOperationResult.busy('已有日历同步任务正在进行，请稍后再试');
    }

    if (!_isGoogleCalendarSignedIn) {
      _addSyncStatus("未登录 Google 账号，无法同步");
      final result = SyncOperationResult.offline(
        '未登录 Google 账号，无法同步',
        pendingUploadCount: pendingGoogleSyncDates.length,
      );
      _reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return result;
    }

    final pendingKeys = PendingSyncState.orderDates(
      {...pendingGoogleSyncDates, _getDateKey(_currentDate)},
      priorityDate: _getDateKey(_currentDate),
    );

    _isSyncing = true;
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('Google 日历同步已取消');
      _reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return result;
    }

    try {
      _addSyncStatus("SYNCING");

      var allSuccess = true;
      final failedDates = <String>[];
      for (final rawKey in pendingKeys) {
        if (_isDisposed ||
            _initializationFailed ||
            _scheduleIdentityMutationInProgress ||
            _scheduleOverwriteJournalCleanupPending ||
            _remoteViewTransitionInProgress ||
            _remoteViewEnabled ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }
        final dateKey = rawKey.trim();
        final parts = dateKey.split('-');
        if (parts.length != 3) continue;

        final year = int.tryParse(parts[0]);
        final month = int.tryParse(parts[1]);
        final day = int.tryParse(parts[2]);
        if (year == null || month == null || day == null) {
          // 异常 key 直接清掉，避免状态永远卡在“待同步”
          _pendingSyncState.clearGoogle(rawKey);
          _syncDirty = true;
          allSuccess = false;
          failedDates.add(rawKey);
          continue;
        }

        final date = DateTime(year, month, day);
        final explicitlyPending = pendingGoogleSyncDates.contains(dateKey);
        final hadLocalState = _hasLocalScheduleStateForGoogleSync(dateKey);
        if (_isDisposed ||
            _initializationFailed ||
            _scheduleIdentityMutationInProgress ||
            _scheduleOverwriteJournalCleanupPending ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }
        final result = await synchronizePendingGoogleDay(
          dailySlots: _dailySlots,
          dateKey: dateKey,
          explicitlyPending: explicitlyPending,
          createSlots: _generateInitialSlots,
          pull: () => pullGoogleCalendarForDate(date, notify: false),
          canContinue: () =>
              _isInitialLoadFinished &&
              !_isDisposed &&
              !_initializationFailed &&
              !_scheduleIdentityMutationInProgress &&
              !_scheduleOverwriteJournalCleanupPending &&
              !_remoteViewTransitionInProgress &&
              !_remoteViewEnabled &&
              !_scheduleOverwriteInProgress,
          push: (slotsForDay) {
            if (_isDisposed ||
                _initializationFailed ||
                _scheduleIdentityMutationInProgress ||
                _scheduleOverwriteJournalCleanupPending ||
                _remoteViewTransitionInProgress ||
                _remoteViewEnabled ||
                _scheduleOverwriteInProgress) {
              return Future.value(false);
            }
            final pushGoogleDay = _scheduleSyncDependencies.pushGoogleDay ??
                GoogleCalendarService.syncSlotsToGoogle;
            return pushGoogleDay(slotsForDay, date);
          },
        );

        if (_isDisposed ||
            _initializationFailed ||
            _scheduleIdentityMutationInProgress ||
            _scheduleOverwriteJournalCleanupPending ||
            _remoteViewTransitionInProgress ||
            _remoteViewEnabled ||
            _scheduleOverwriteInProgress) {
          return cancellationResult();
        }

        final completeSuccess =
            result.pullSucceeded && result.pushSucceeded == true;
        if (completeSuccess) {
          _pendingSyncState.clearGoogle(dateKey);
          _syncDirty = true;
        } else if (result.pushSucceeded == false || !result.pullSucceeded) {
          allSuccess = false;
          failedDates.add(dateKey);
          if (explicitlyPending || hadLocalState) {
            _pendingSyncState.markGoogle(dateKey);
            _syncDirty = true;
          }
        }
      }

      if (_isDisposed ||
          _initializationFailed ||
          _scheduleIdentityMutationInProgress ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled) {
        return cancellationResult();
      }
      final saved = await _saveData();
      if (_isDisposed ||
          _initializationFailed ||
          _scheduleIdentityMutationInProgress ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled ||
          !saved) {
        final result = SyncOperationResult.failed(
          'Google 日历同步状态保存失败，请稍后重试',
          pendingUploadCount: pendingGoogleSyncDates.length,
        );
        _reportSyncResult(
          SyncModule.googleCalendar,
          result,
          scope: _googleSyncScope,
          source: 'Google 日历',
        );
        return result;
      }
      notifyListeners();
      final isComplete = pendingGoogleSyncDates.isEmpty && allSuccess;
      final operationResult = isComplete
          ? const SyncOperationResult.success(message: 'Google 日历同步完成')
          : SyncOperationResult.failed(
              failedDates.isEmpty
                  ? 'Google 日历同步未完成，请稍后重试'
                  : 'Google 日历有 ${failedDates.length} 天同步失败，请稍后重试',
              pendingUploadCount: pendingGoogleSyncDates.length,
            );
      if (isComplete) {
        _addSyncStatus("同步成功");
      } else {
        _addSyncStatus("部分同步失败（剩余${pendingGoogleSyncDates.length}天）");
      }
      _reportSyncResult(
        SyncModule.googleCalendar,
        operationResult,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      return operationResult;
    } catch (e, stackTrace) {
      _recordAppError('Google 日历批量同步失败', e, stackTrace);
      final result = SyncOperationResult.failed(
        'Google 日历同步失败：$e',
        pendingUploadCount: pendingGoogleSyncDates.length,
      );
      _reportSyncResult(
        SyncModule.googleCalendar,
        result,
        scope: _googleSyncScope,
        source: 'Google 日历',
      );
      _addSyncStatus('同步失败，请稍后重试');
      return result;
    } finally {
      _isSyncing = false;
      Future.delayed(const Duration(seconds: 3), () {
        if (!_syncStatusController.isClosed) {
          _addSyncStatus("IDLE");
        }
      });
    }
  }

  // 移除指定时间块的事件
  /// 返回是否真的清掉了一格：只读 / 被阻塞 / 空格位都返回 false，
  /// 供 UI 判断要不要给删除反馈。
  bool removeEventFromSlot(int index, {DateTime? date}) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) return false;
    final targetDate = date ?? _currentDate;
    final dateKey = _getDateKey(targetDate);
    final daySlots = slotsForDate(targetDate);
    if (index < 0 || index >= daySlots.length) return false;
    if (!daySlots[index].recorded) return false;
    final wasFromCalendar = daySlots[index].isFromCalendar;
    _saveSnapshot(dateKey);
    if (wasFromCalendar) {
      _dismissCalendarImportAt(index, date: targetDate);
    } else {
      _clearSlotAt(daySlots, index, markDeleted: true);
      _markSlotsDirty(dateKey);
      _targetStatsCache.invalidateDate(dateKey);
      // 编辑当前日期走完整同步链路；三列视图的其他日期也要同步到对应 Gitee 文件。
      if (date == null || dateKey == _getDateKey(_currentDate)) {
        _markPendingSync();
        _scheduleCalendarSync();
      } else {
        _markPendingSync(dateKey);
      }
      _scheduleDataSave();
      notifyListeners();
    }
    return true;
  }

  void _clearSlotAt(List<TimeSlot> daySlots, int index,
      {bool markDeleted = false}) {
    final wasFromCalendar = daySlots[index].isFromCalendar;
    daySlots[index].recorded = false;
    daySlots[index].label = null;
    daySlots[index].categoryId = null;
    daySlots[index].color = null;
    // Google 导入的墓碑保留来源，合并时只能清理 Google 副本。
    daySlots[index].isFromCalendar = markDeleted && wasFromCalendar;
    daySlots[index].calendarEventId = null;
    if (markDeleted) {
      daySlots[index].deletedAt = DateTime.now();
    } else {
      daySlots[index].deletedAt = null;
    }
  }

  Future<void> _dismissCalendarImportAt(int index, {DateTime? date}) async {
    if (!_isScheduleReady || _scheduleOverwriteCleanupInProgress) return;
    final targetDate = date ?? _currentDate;
    final dateKey = _getDateKey(targetDate);
    final daySlots = slotsForDate(targetDate);

    final label = daySlots[index].label ?? '';
    int start = index;
    while (start > 0 &&
        daySlots[start - 1].isFromCalendar &&
        daySlots[start - 1].label == label) {
      start--;
    }
    int end = index + 1;
    while (end < daySlots.length &&
        daySlots[end].isFromCalendar &&
        daySlots[end].label == label) {
      end++;
    }

    final rangeStart = _slotIndexToDateTime(start, targetDate);
    final rangeEnd = _slotIndexToDateTime(end, targetDate);
    final eventId = daySlots[index].calendarEventId;
    for (int i = 0; i < daySlots.length; i++) {
      final sameEvent = eventId != null &&
          eventId.isNotEmpty &&
          daySlots[i].calendarEventId == eventId;
      final inRange = i >= start &&
          i < end &&
          daySlots[i].isFromCalendar &&
          daySlots[i].label == label;
      if (sameEvent || inRange) {
        _clearSlotAt(daySlots, i, markDeleted: true);
      }
    }

    _markSlotsDirty(dateKey); // 标记当前日期为脏
    _calendarDirty = true; // 忽略列表也变了
    _targetStatsCache.invalidateDate(dateKey); // 失效该日期的缓存
    if (!_isDisposed) {
      notifyListeners();
    }

    // Publish the tombstone immediately so callers see a synchronous local
    // deletion.  The network deletion and any ignore marker are persisted in
    // the continuation below.
    final initialSave = _saveData();
    var resolvedEventId = eventId;
    if (resolvedEventId == null || resolvedEventId.isEmpty) {
      resolvedEventId = await _resolveGoogleEventId(
        label,
        rangeStart,
        rangeEnd,
        targetDate,
      );
    }
    if (_isDisposed ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending) {
      return;
    }

    var needsSecondSave = false;
    if (resolvedEventId != null && resolvedEventId.isNotEmpty) {
      final deleted = await GoogleCalendarService.deleteExternalEvent(
        resolvedEventId,
      );
      if (_isDisposed ||
          _initializationFailed ||
          _scheduleOverwriteJournalCleanupPending) {
        return;
      }
      if (!deleted) {
        _ignoredCalendarImports
            .putIfAbsent(dateKey, () => {})
            .add(resolvedEventId);
        needsSecondSave = true;
        if (!_syncStatusController.isClosed) {
          _addSyncStatus("删除 Google 日历事件失败");
        }
      }
    } else {
      _ignoredCalendarImports.putIfAbsent(dateKey, () => {}).add(
            _calendarBlockFingerprint(label, rangeStart, rangeEnd),
          );
      needsSecondSave = true;
    }

    final saved = await initialSave;
    if (!saved ||
        _isDisposed ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending) {
      return;
    }
    if (needsSecondSave) {
      final ignoredSaved = await _saveData();
      if (!ignoredSaved || _isDisposed) return;
      notifyListeners();
    }
  }

  Future<String?> _resolveGoogleEventId(String title, DateTime rangeStart,
      DateTime rangeEnd, DateTime targetDate) async {
    if (!_isScheduleReady || _scheduleOverwriteCleanupInProgress) return null;
    final blocks = await GoogleCalendarService.fetchExternalEvents(targetDate);
    if (blocks == null ||
        _isDisposed ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending) {
      return null;
    }

    for (final block in blocks) {
      if (block.title != title) continue;
      if (block.eventId == null || block.eventId!.isEmpty) continue;
      if (block.start.isAtSameMomentAs(rangeStart) &&
          block.end.isAtSameMomentAs(rangeEnd)) {
        return block.eventId;
      }
      if (!block.end.isAfter(rangeStart) || !block.start.isBefore(rangeEnd)) {
        continue;
      }
      return block.eventId;
    }
    return null;
  }

  String _calendarBlockFingerprint(String title, DateTime start, DateTime end) {
    return 'fp:$title|${start.millisecondsSinceEpoch}|${end.millisecondsSinceEpoch}';
  }

  bool _isCalendarBlockIgnored(String dateKey, CalendarBlock block) {
    final ignored = _ignoredCalendarImports[dateKey];
    if (ignored == null || ignored.isEmpty) return false;
    if (block.eventId != null &&
        block.eventId!.isNotEmpty &&
        ignored.contains(block.eventId)) {
      return true;
    }
    return ignored.contains(_calendarBlockFingerprint(
      block.title,
      block.start,
      block.end,
    ));
  }

  DateTime _slotIndexToDateTime(int index, [DateTime? date]) {
    final d = date ?? _currentDate;
    return DateTime(d.year, d.month, d.day, index ~/ 6, (index % 6) * 10);
  }

  /// 将 slot 索引转换为 HH:mm 格式时间字符串。
  String _slotIndexToTimeString(int index) {
    final h = index ~/ 6;
    final m = (index % 6) * 10;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  /// 将按索引排序的条目分组为连续时间段（同标签相邻 slot 合并为一个事件）。
  /// 返回 [{label, startIndex, endIndex}]，endIndex 为该段最后一个 slot 的 index + 1。
  List<({String label, int start, int end})> _groupConsecutiveSlots(
      List<Map<String, dynamic>> entries) {
    if (entries.isEmpty) return [];
    final sorted = List<Map<String, dynamic>>.from(entries)
      ..sort(
          (a, b) => (_parseInt(a['i']) ?? 0).compareTo(_parseInt(b['i']) ?? 0));
    final result = <({String label, int start, int end})>[];
    var start = _parseInt(sorted.first['i']) ?? 0;
    var prevLabel = sorted.first['l']?.toString() ?? '';
    var prevIndex = start;
    for (int i = 1; i < sorted.length; i++) {
      final curIndex = _parseInt(sorted[i]['i']) ?? 0;
      final curLabel = sorted[i]['l']?.toString() ?? '';
      if (curLabel != prevLabel || curIndex != prevIndex + 1) {
        result.add((label: prevLabel, start: start, end: prevIndex + 1));
        start = curIndex;
        prevLabel = curLabel;
      }
      prevIndex = curIndex;
    }
    result.add((label: prevLabel, start: start, end: prevIndex + 1));
    return result;
  }

  /// 生成日程差异描述的 commit message。
  /// 对比旧数据（Gitee 上的内容）与新数据，返回格式化的变更摘要。
  String _buildScheduleDiffMessage(
    String userLabel,
    String dateKey,
    String? oldContent,
    List<Map<String, dynamic>> newEntries,
  ) {
    // 解析旧数据（兼容新对象格式与旧裸数组格式）
    final Map<int, Map<String, dynamic>> oldByIndex = {};
    if (oldContent != null && oldContent.isNotEmpty) {
      final old = parseScheduleContent(oldContent);
      for (final map in old.slots) {
        final idx = _parseInt(map['i']);
        if (idx == null) continue;
        oldByIndex[idx] = map;
      }
    }

    // 按 index 索引新数据
    final Map<int, Map<String, dynamic>> newByIndex = {};
    for (final entry in newEntries) {
      final idx = _parseInt(entry['i']);
      if (idx == null) continue;
      newByIndex[idx] = entry;
    }

    // 对比分类
    final added = <({String label, int start, int end})>[];
    final deleted = <({String label, int start, int end})>[];
    final modified = <({String label, int start, int end, String oldLabel})>[];

    // 分别提取新增、删除、修改的条目
    final addedEntries = <Map<String, dynamic>>[];
    final deletedEntries = <Map<String, dynamic>>[];
    final modifiedEntries = <Map<String, dynamic>>[];
    final modifiedOldLabels = <int, String>{};

    for (final idx in newByIndex.keys) {
      final newEntry = newByIndex[idx]!;
      if (newEntry['del'] == true) {
        // 墓碑：旧数据有此槽则视为"删除"，旧数据无则忽略（纯清理）
        if (oldByIndex.containsKey(idx)) {
          deletedEntries.add(oldByIndex[idx]!);
        }
        continue;
      }
      if (!oldByIndex.containsKey(idx)) {
        addedEntries.add(newEntry);
      } else {
        final oldLabel = oldByIndex[idx]!['l']?.toString() ?? '';
        final newLabel = newEntry['l']?.toString() ?? '';
        if (oldLabel != newLabel) {
          modifiedEntries.add(newEntry);
          modifiedOldLabels[idx] = oldLabel;
        }
      }
    }
    for (final idx in oldByIndex.keys) {
      if (!newByIndex.containsKey(idx)) {
        deletedEntries.add(oldByIndex[idx]!);
      }
    }

    // 分组
    for (final group in _groupConsecutiveSlots(addedEntries)) {
      added.add(group);
    }
    for (final group in _groupConsecutiveSlots(deletedEntries)) {
      deleted.add(group);
    }
    // 修改的条目需要单独处理：提取时带上旧标签
    if (modifiedEntries.isNotEmpty) {
      final modifiedSorted = List<Map<String, dynamic>>.from(modifiedEntries)
        ..sort((a, b) =>
            (_parseInt(a['i']) ?? 0).compareTo(_parseInt(b['i']) ?? 0));
      var start = _parseInt(modifiedSorted.first['i']) ?? 0;
      var prevOldLabel = modifiedOldLabels[start] ?? '';
      var prevNewLabel = modifiedSorted.first['l']?.toString() ?? '';
      var prevIndex = start;
      for (int i = 1; i < modifiedSorted.length; i++) {
        final curIndex = _parseInt(modifiedSorted[i]['i']) ?? 0;
        final curNewLabel = modifiedSorted[i]['l']?.toString() ?? '';
        final curOldLabel = modifiedOldLabels[curIndex] ?? '';
        // 如果新旧标签对不一致，不能合并
        if (curNewLabel != prevNewLabel ||
            curOldLabel != prevOldLabel ||
            curIndex != prevIndex + 1) {
          modified.add((
            label: prevNewLabel,
            start: start,
            end: prevIndex + 1,
            oldLabel: prevOldLabel
          ));
          start = curIndex;
          prevNewLabel = curNewLabel;
          prevOldLabel = curOldLabel;
        }
        prevIndex = curIndex;
      }
      modified.add((
        label: prevNewLabel,
        start: start,
        end: prevIndex + 1,
        oldLabel: prevOldLabel
      ));
    }

    // 格式化事件描述
    String formatEvent(({String label, int start, int end}) ev) {
      final timeStr = ev.start == ev.end - 1
          ? _slotIndexToTimeString(ev.start)
          : '${_slotIndexToTimeString(ev.start)}-${_slotIndexToTimeString(ev.end)}';
      return '$timeStr ${ev.label}';
    }

    String formatModified(
        ({String label, int start, int end, String oldLabel}) ev) {
      final timeStr = ev.start == ev.end - 1
          ? _slotIndexToTimeString(ev.start)
          : '${_slotIndexToTimeString(ev.start)}-${_slotIndexToTimeString(ev.end)}';
      return '$timeStr ${ev.oldLabel} → ${ev.label}';
    }

    final parts = <String>[];
    const maxDisplay = 3;

    if (added.isNotEmpty) {
      final items = added.take(maxDisplay).map(formatEvent).join(', ');
      final suffix = added.length > maxDisplay ? ' 等${added.length}条' : '';
      parts.add('新增: $items$suffix');
    }
    if (deleted.isNotEmpty) {
      final items = deleted.take(maxDisplay).map(formatEvent).join(', ');
      final suffix = deleted.length > maxDisplay ? ' 等${deleted.length}条' : '';
      parts.add('删除: $items$suffix');
    }
    if (modified.isNotEmpty) {
      final items = modified.take(maxDisplay).map(formatModified).join(', ');
      final suffix =
          modified.length > maxDisplay ? ' 等${modified.length}条' : '';
      parts.add('修改: $items$suffix');
    }

    if (parts.isEmpty) {
      // 无变化：列出当前所有日程（墓碑不参与展示）
      final allEvents = _groupConsecutiveSlots(
          newEntries.where((e) => e['del'] != true).toList());
      final lines = allEvents.take(5).map(formatEvent).toList();
      final suffix = allEvents.length > 5 ? ' 等${allEvents.length}条' : '';
      return '日程($userLabel): $dateKey\n${lines.join('\n')}$suffix';
    }

    return '日程($userLabel): $dateKey\n${parts.join('\n')}';
  }

  // --- Google 日历下拉 ---

  Future<void> pullGoogleCalendarForCurrentDate() async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !googleCalendarSyncEnabled) {
      return;
    }
    await pullGoogleCalendarForDate(_currentDate);
  }

  /// 从 Google 拉取外部会议并合并到指定日期；未登录 Google 时返回 false
  Future<bool> pullGoogleCalendarForDate(DateTime date,
      {bool notify = true, int? syncGeneration}) async {
    if (!_isInitialLoadFinished ||
        !_scheduleUserLoadFinished ||
        _initializationFailed ||
        _isDisposed ||
        _scheduleOverwriteJournalCleanupPending ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled ||
        !googleCalendarSyncEnabled) {
      return false;
    }
    if (syncGeneration != null && syncGeneration != _googleSyncGeneration) {
      return false;
    }
    if (!_isGoogleCalendarSignedIn) return false;
    if (_scheduleIdentityMutationInProgress ||
        _scheduleOverwriteInProgress ||
        _remoteViewTransitionInProgress ||
        _remoteViewEnabled) {
      return false;
    }

    _googleCalendarPullsInProgress++;
    try {
      final pullGoogleDay = _scheduleSyncDependencies.pullGoogleDay ??
          GoogleCalendarService.fetchExternalEvents;
      final blocks = await pullGoogleDay(date);
      if (blocks == null ||
          _isDisposed ||
          _initializationFailed ||
          _scheduleIdentityMutationInProgress ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled ||
          (syncGeneration != null && syncGeneration != _googleSyncGeneration) ||
          _scheduleOverwriteInProgress) {
        return false;
      }
      final dateKey = _getDateKey(date);
      _mergeCalendarBlocks(dateKey, blocks, date);
      _markSlotsDirty(dateKey);
      _targetStatsCache.invalidateDate(dateKey); // 失效该日期的缓存
      final saved = await _saveData();
      if (_isDisposed ||
          _initializationFailed ||
          _scheduleIdentityMutationInProgress ||
          _scheduleOverwriteJournalCleanupPending ||
          _remoteViewTransitionInProgress ||
          _remoteViewEnabled ||
          (syncGeneration != null && syncGeneration != _googleSyncGeneration) ||
          _scheduleOverwriteInProgress ||
          !saved) {
        return false;
      }
      if (notify) notifyListeners();
      return true;
    } finally {
      _googleCalendarPullsInProgress--;
    }
  }

  void _mergeCalendarBlocks(
      String dateKey, List<CalendarBlock> blocks, DateTime day) {
    final daySlots =
        _dailySlots.putIfAbsent(dateKey, () => _generateInitialSlots());

    for (int i = 0; i < daySlots.length; i++) {
      if (shouldClearCalendarSlotForRefresh(daySlots[i])) {
        _clearSlotAt(daySlots, i);
      }
    }

    for (final block in blocks) {
      if (_isCalendarBlockIgnored(dateKey, block)) continue;

      final indices = _timeRangeToSlotIndices(block.start, block.end, day);
      for (final index in indices) {
        if (index < 0 || index >= daySlots.length) continue;
        if (daySlots[index].recorded) continue;
        daySlots[index].recorded = true;
        daySlots[index].label = block.title;
        daySlots[index].color = calendarImportColor;
        daySlots[index].isFromCalendar = true;
        daySlots[index].calendarEventId = block.eventId;
        daySlots[index].deletedAt = null; // 日历块重新拉入，清除可能残留的墓碑
      }
    }
  }

  List<int> _timeRangeToSlotIndices(
      DateTime start, DateTime end, DateTime day) {
    return calendarTimeRangeToSlotIndices(start, end, day);
  }

  // --- 日程模板 ---

  List<Map<String, dynamic>> _serializeRecordedSlots(List<TimeSlot> slotList,
      {bool excludeCalendar = false}) {
    final recorded = <Map<String, dynamic>>[];
    for (int i = 0; i < slotList.length; i++) {
      final slot = slotList[i];
      if (slot.deletedAt != null) {
        // 删除墓碑：本地已删、远端仍可能有旧数据的槽位，需随同步传播删除
        final entry = <String, dynamic>{
          'i': i,
          'del': true,
          'ts': slot.deletedAt!.millisecondsSinceEpoch,
        };
        if (slot.isFromCalendar) entry['fc'] = true;
        recorded.add(entry);
        continue;
      }
      if (!slot.recorded) continue;
      if (excludeCalendar && slot.isFromCalendar) continue;
      final label = slot.label;
      if (label == null || label.isEmpty) {
        // 防御：无内容的"已记录"槽绝不能作为 live entry 写出（避免 l:null
        // 空标签再次传播）。按删除意图写墓碑，时间取该槽最近修改时间；
        // 序列化保持无副作用，不就地改动内存中的槽位状态。
        final tomb = <String, dynamic>{
          'i': i,
          'del': true,
          'ts': slot.modifiedAt?.millisecondsSinceEpoch ??
              DateTime.now().millisecondsSinceEpoch,
        };
        if (slot.isFromCalendar) tomb['fc'] = true;
        recorded.add(tomb);
        continue;
      }
      final entry = <String, dynamic>{
        'i': i,
        'l': label,
        'c': slot.color?.toARGB32(),
      };
      if (slot.modifiedAt != null) {
        entry['ts'] = slot.modifiedAt!.millisecondsSinceEpoch;
      }
      if (slot.categoryId != null && slot.categoryId!.isNotEmpty) {
        entry['cid'] = slot.categoryId;
      }
      if (slot.isFromCalendar) {
        entry['fc'] = true;
      }
      if (slot.calendarEventId != null) {
        entry['eid'] = slot.calendarEventId;
      }
      recorded.add(entry);
    }
    return recorded;
  }

  List<TemplateSlot> _recordedSlotsFromDay(List<TimeSlot> slotList,
      {bool excludeCalendar = false}) {
    return _serializeRecordedSlots(slotList, excludeCalendar: excludeCalendar)
        .map((m) => TemplateSlot(
              index: _parseInt(m['i']) ?? 0,
              label: m['l'] as String? ?? '',
              categoryId: m['cid'] as String?,
              colorArgb: _parseInt(m['c']),
            ))
        .where((s) => s.label.isNotEmpty)
        .toList();
  }

  /// 从当日记录保存模板；无记录时返回 false
  bool saveTemplateFromCurrentDay(String name) {
    if (!_allowScheduleMutation()) return false;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;

    final entries = _recordedSlotsFromDay(slots);
    if (entries.isEmpty) return false;

    _templates.add(ScheduleTemplate(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: trimmed,
      slots: entries,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    ));
    _markTemplatesChanged(); // 标记模板为脏
    _saveData();
    notifyListeners();
    return true;
  }

  /// 模板格与当日已记录格在相同索引上内容不一致时视为冲突
  bool hasTemplateConflictWithCurrentDay(String id) {
    final index = _templates.indexWhere((t) => t.id == id);
    if (index == -1) return false;
    final template = _templates[index];
    final daySlots = slots;

    for (final entry in template.slots) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      final slot = daySlots[entry.index];
      if (!slot.recorded) continue;
      if (!_slotMatchesTemplateEntry(slot, entry)) return true;
    }
    return false;
  }

  bool _slotMatchesTemplateEntry(TimeSlot slot, TemplateSlot entry) {
    if (!slot.recorded || slot.label != entry.label) return false;
    if (entry.categoryId != null &&
        entry.categoryId!.isNotEmpty &&
        slot.categoryId != entry.categoryId) {
      return false;
    }
    if (entry.colorArgb == null) return true;
    return slot.color?.toARGB32() == entry.colorArgb;
  }

  void applyTemplate(String id, ApplyTemplateMode mode) {
    final index = _templates.indexWhere((t) => t.id == id);
    if (index == -1) return;
    final template = _templates[index];
    if (template.slots.isEmpty) return;

    _applySlotEntries(template.slots, mode);
  }

  DateTime get _yesterdayDate => _currentDate.subtract(const Duration(days: 1));

  List<TimeSlot>? get _yesterdaySlots {
    final key = _getDateKey(_yesterdayDate);
    return _dailySlots[key];
  }

  /// 昨天是否有可复制的用户记录（不含日历导入）
  bool get hasYesterdayToCopy {
    final daySlots = _yesterdaySlots;
    if (daySlots == null) return false;
    return daySlots.any((s) => s.recorded && !s.isFromCalendar);
  }

  List<TemplateSlot> _yesterdayCopyEntries() {
    final daySlots = _yesterdaySlots;
    if (daySlots == null) return [];
    return _recordedSlotsFromDay(daySlots, excludeCalendar: true);
  }

  /// 复制昨天安排是否与当天已有记录冲突
  bool hasCopyYesterdayConflict() {
    final entries = _yesterdayCopyEntries();
    if (entries.isEmpty) return false;
    final daySlots = slots;
    for (final entry in entries) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      final slot = daySlots[entry.index];
      if (!slot.recorded) continue;
      if (!_slotMatchesTemplateEntry(slot, entry)) return true;
    }
    return false;
  }

  /// 将昨天安排复制到当前日；无可复制内容时返回 false
  bool copyFromYesterday(
      {ApplyTemplateMode mode = ApplyTemplateMode.fillEmptyOnly}) {
    final entries = _yesterdayCopyEntries();
    if (entries.isEmpty) return false;
    _applySlotEntries(entries, mode);
    return true;
  }

  void _applySlotEntries(List<TemplateSlot> entries, ApplyTemplateMode mode) {
    if (!_allowScheduleMutation() || _remoteViewEnabled) return;
    _saveSnapshot();

    final dateKey = _getDateKey(_currentDate);
    if (mode == ApplyTemplateMode.replaceAll) {
      _dailySlots[dateKey] = _generateInitialSlots();
      // 恢复日历导入事件（replaceAll 清空了全部 slot，需要重新拉取日历数据）
      if (googleCalendarSyncEnabled) {
        unawaited(pullGoogleCalendarForCurrentDate());
      }
    }

    final daySlots = slots;
    for (final entry in entries) {
      if (entry.index < 0 || entry.index >= daySlots.length) continue;
      if (mode == ApplyTemplateMode.fillEmptyOnly &&
          daySlots[entry.index].recorded) {
        continue;
      }
      daySlots[entry.index].recorded = true;
      daySlots[entry.index].label = entry.label;
      daySlots[entry.index].categoryId =
          entry.categoryId ?? resolveCategoryIdForLabel(entry.label);
      daySlots[entry.index].isFromCalendar = false;
      daySlots[entry.index].calendarEventId = null;
      if (entry.colorArgb != null) {
        daySlots[entry.index].color =
            AppSemanticColors.opaque(Color(entry.colorArgb!));
      }
    }

    _markSlotsDirty(dateKey);
    _targetStatsCache.invalidateDate(dateKey);
    _markPendingSync();
    _scheduleDataSave();
    notifyListeners();
    _scheduleCalendarSync();
  }

  void renameTemplate(String id, String newName) {
    if (!_allowScheduleMutation()) return;
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final index = _templates.indexWhere((t) => t.id == id);
    if (index == -1) return;
    _templates[index] = _templates[index].copyWith(name: trimmed);
    _markTemplatesChanged(); // 标记模板为脏
    _saveData();
    notifyListeners();
  }

  void deleteTemplate(String id) {
    if (!_allowScheduleMutation()) return;
    _templates.removeWhere((t) => t.id == id);
    _markTemplatesChanged(); // 标记模板为脏
    _saveData();
    notifyListeners();
  }

  /// 恢复刚删除的模板（提示条撤销专用）。
  ///
  /// 模板是纯本机数据（不进远端文档布局），恢复只需放回列表。
  /// 同 id 已被用户重建时拒绝，返回 false 表示撤销已失效。
  bool undoDeleteTemplate(ScheduleTemplate template) {
    if (!_allowScheduleMutation()) return false;
    if (_templates.any((t) => t.id == template.id)) return false;
    _templates.add(template);
    _markTemplatesChanged();
    _saveData();
    notifyListeners();
    return true;
  }

  // --- 分类管理方法 (从 HomeScreen 移入) ---

  /// 返回分类输入的校验错误；返回 null 表示可以保存。
  ///
  /// 分类名是一级事件的显示键，必须在同一身份下唯一，否则按名称查找
  /// 分类时会出现歧义。编辑已有分类时，如果名称 key 没有改变，允许
  /// 历史重复分类先修改其它属性，避免存量数据进入“完全无法编辑”状态。
  String? categoryValidationError(
    Category category, {
    int? editingIndex,
  }) {
    final normalized = _normalizeCategoryForStorage(category);
    if (normalized.name.isEmpty) return '事件名称不能为空';
    if (_containsReservedCategoryLabel(normalized)) {
      return '“临时”和“已删除”为系统保留名称，不能用于真实事件';
    }

    final nameKey = _categoryLabelKey(normalized.name);
    final existingCategory = editingIndex != null &&
            editingIndex >= 0 &&
            editingIndex < _categories.length
        ? _normalizeCategoryForStorage(_categories[editingIndex])
        : null;
    final nameUnchanged = existingCategory != null &&
        _categoryLabelKey(existingCategory.name) == nameKey;
    if (!nameUnchanged) {
      for (var i = 0; i < _categories.length; i++) {
        if (i == editingIndex) continue;
        if (_categoryLabelKey(_categories[i].name) == nameKey) {
          return '事件“${normalized.name}”已存在，请使用其他名称';
        }
      }
    }

    final childrenUnchanged = existingCategory != null &&
        _stringListEquals(
          existingCategory.subCategories,
          normalized.subCategories,
        ) &&
        _stringListEquals(
          existingCategory.hiddenSubCategories,
          normalized.hiddenSubCategories,
        );
    if (!childrenUnchanged) {
      final subKeys = <String>{};
      for (final subCategory in [
        ...normalized.subCategories,
        ...normalized.hiddenSubCategories,
      ]) {
        if (subCategory.isEmpty) return '子事件名称不能为空';
        if (!subKeys.add(_categoryLabelKey(subCategory))) {
          return '子事件“$subCategory”重复，请保留一个';
        }
      }
    }
    return null;
  }

  /// 返回分类新增的明确结果。
  CategoryMutationResult addCategoryWithResult(Category category) {
    if (!_allowScheduleMutation()) {
      return CategoryMutationResult.blocked(
        _scheduleMutationBlockedMessage() ?? '事件暂时无法修改，请稍后重试',
      );
    }
    final normalized = _normalizeCategoryForStorage(category);
    final validationError = categoryValidationError(normalized);
    if (validationError != null) {
      return CategoryMutationResult.validationError(validationError);
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stored = normalized.updatedAt <= 0
        ? normalized.copyWith(updatedAt: nowMs)
        : normalized;
    // 归档项固定在列表末尾，新事件插到未归档区末尾，避免一创建就掉进归档区。
    final insertIndex = _categories.indexWhere((category) => category.archived);
    _categories.insert(
      insertIndex < 0 ? _categories.length : insertIndex,
      stored,
    );
    _removeDeletedRelationsForEvent(normalized.name,
        categoryId: normalized.id, isParentEvent: true);
    for (final sub in {
      ...normalized.subCategories,
      ...normalized.hiddenSubCategories,
    }) {
      _removeDeletedRelationsForEvent(sub,
          categoryId: normalized.id, isParentEvent: false);
    }
    _markCategoriesChanged();
    _markCategoriesGiteePending();
    _invalidateLabelCategoryIdCache(); // 清除缓存
    _saveData();
    notifyListeners();
    return const CategoryMutationResult.success();
  }

  /// 兼容旧调用方；新代码请使用 [addCategoryWithResult]。
  bool addCategory(Category category) =>
      addCategoryWithResult(category).isSuccess;

  /// 返回分类编辑的明确结果。
  CategoryMutationResult updateCategoryWithResult(
    int index,
    Category newCategory, {
    Map<String, String> subCategoryRenames = const {},
    Category? expectedCategory,
  }) {
    if (!_allowScheduleMutation()) {
      return CategoryMutationResult.blocked(
        _scheduleMutationBlockedMessage() ?? '事件暂时无法修改，请稍后重试',
      );
    }
    if (index < 0 || index >= _categories.length) {
      return const CategoryMutationResult.invalidIndex('事件不存在');
    }

    final oldCategory = _categories[index];
    if (expectedCategory != null &&
        (oldCategory.id != expectedCategory.id ||
            oldCategory.updatedAt != expectedCategory.updatedAt ||
            oldCategory.name != expectedCategory.name ||
            oldCategory.color != expectedCategory.color ||
            oldCategory.archived != expectedCategory.archived ||
            !_stringListEquals(
                oldCategory.subCategories, expectedCategory.subCategories) ||
            !_stringListEquals(oldCategory.hiddenSubCategories,
                expectedCategory.hiddenSubCategories))) {
      return const CategoryMutationResult.blocked('事件已在别处修改，请重新打开后再编辑');
    }
    if (newCategory.id.isNotEmpty && newCategory.id != oldCategory.id) {
      return const CategoryMutationResult.invalidIndex('事件已发生变化，请重新打开后再编辑');
    }
    // 归档状态只由 setCategoryArchived 修改；编辑对话框构造的新对象默认
    // 未归档，这里沿用旧值，避免保存名称/子事件时把归档事件悄悄恢复。
    final updated = newCategory.copyWith(
      id: newCategory.id.isEmpty ? oldCategory.id : newCategory.id,
      archived: oldCategory.archived,
    );
    final categoryId = oldCategory.id;
    final normalized = _normalizeCategoryForStorage(updated);
    final validationError = categoryValidationError(
      normalized,
      editingIndex: index,
    );
    if (validationError != null) {
      return CategoryMutationResult.validationError(validationError);
    }

    final oldActiveSubs = <String>{
      ...oldCategory.subCategories,
      ...oldCategory.hiddenSubCategories,
    };
    final newActiveSubs = <String>{
      ...normalized.subCategories,
      ...normalized.hiddenSubCategories,
    };
    final explicitRenames = <String, String>{};
    final renamedDestinations = <String>{};
    for (final entry in subCategoryRenames.entries) {
      final oldName = entry.key.trim();
      final newName = entry.value.trim();
      if (!oldActiveSubs.contains(oldName) ||
          !newActiveSubs.contains(newName) ||
          !renamedDestinations.add(newName)) {
        return const CategoryMutationResult.validationError(
            '子事件已发生变化，请重新打开后再编辑');
      }
      if (oldName != newName) explicitRenames[oldName] = newName;
    }

    for (final entry in explicitRenames.entries) {
      if (entry.key == oldCategory.name || entry.value == normalized.name) {
        return const CategoryMutationResult.validationError(
            '子事件名称与父事件相同，无法安全区分历史记录');
      }
      final knownCategoryIds = {
        for (final category in _categories) category.id,
        for (final relation in _deletedRelations) relation.categoryId,
      };
      // 日历导入块有独立来源标记，不属于分类历史，也不会被改名传播。
      final ambiguousHistory = _dailySlots.values.any((slots) => slots.any(
            (slot) =>
                slot.recorded &&
                !slot.isFromCalendar &&
                slot.label == entry.key &&
                (slot.categoryId == null ||
                    slot.categoryId!.isEmpty ||
                    !knownCategoryIds.contains(slot.categoryId)),
          ));
      if (ambiguousHistory) {
        return CategoryMutationResult.validationError(
            '存在无法确定所属父事件的“${entry.key}”同名历史记录，无法确认它是否属于“${oldCategory.name}”。为避免误改其他事件的历史，本次改名未保存，请先核对这些记录后再试');
      }
      // 若目标名称由另一个原子事件占用，只有它也明确改名时才能安全交换。
      // 否则历史记录、目标和模板将无法区分两者，不能静默合并。
      if (!explicitRenames.containsKey(entry.value)) {
        final occupied = oldActiveSubs.contains(entry.value) ||
            _deletedRelations.any((relation) =>
                relation.categoryId == categoryId &&
                relation.eventName == entry.value) ||
            _dailySlots.values.any((slots) => slots.any((slot) =>
                slot.categoryId == categoryId && slot.label == entry.value)) ||
            _targets.any((target) =>
                target.categoryId == categoryId &&
                target.name == entry.value) ||
            _templates.any((template) => template.slots.any((slot) =>
                slot.categoryId == categoryId && slot.label == entry.value));
        if (occupied) {
          return CategoryMutationResult.validationError(
              '“${entry.value}”已有其他事件的历史数据，请使用其他名称');
        }
      }
    }

    final labelRenames = <String, String>{...explicitRenames};
    if (oldCategory.name != normalized.name) {
      labelRenames[oldCategory.name] = normalized.name;
      _renameDeletedRelationsParent(
        categoryId,
        oldCategory.name,
        normalized.name,
      );
      _removeDeletedRelationsForEvent(normalized.name,
          categoryId: categoryId, isParentEvent: true);
    }
    _propagateLabelRenames(categoryId, labelRenames);
    for (final sub in oldActiveSubs.difference(newActiveSubs)) {
      if (!explicitRenames.containsKey(sub)) {
        _upsertDeletedRelation(
          categoryId: categoryId,
          parentName: normalized.name,
          eventName: sub,
          isParentEvent: false,
        );
      }
    }
    for (final sub in newActiveSubs) {
      _removeDeletedRelationsForEvent(sub,
          categoryId: categoryId, isParentEvent: false);
    }

    _categories[index] =
        normalized.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch);
    _markCategoriesChanged();
    _markCategoriesGiteePending();
    _invalidateLabelCategoryIdCache(); // 清除缓存
    _saveData();
    notifyListeners();
    return const CategoryMutationResult.success();
  }

  /// 兼容旧调用方；新代码请使用 [updateCategoryWithResult]。
  bool updateCategory(int index, Category newCategory) =>
      updateCategoryWithResult(index, newCategory).isSuccess;

  void hideSubCategory(int catIndex, String subCategory) {
    if (!_allowScheduleMutation()) return;
    if (catIndex < 0 || catIndex >= _categories.length) return;
    final cat = _categories[catIndex];
    final newSubs = List<String>.from(cat.subCategories)..remove(subCategory);
    final newHidden = List<String>.from(cat.hiddenSubCategories)
      ..add(subCategory);
    _categories[catIndex] = cat.copyWith(
      subCategories: newSubs,
      hiddenSubCategories: newHidden,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _removeDeletedRelationsForEvent(subCategory,
        categoryId: cat.id, isParentEvent: false);
    _markCategoriesChanged(); // 标记分类为脏
    _markCategoriesGiteePending();
    _saveData();
    notifyListeners();
  }

  void restoreSubCategory(int catIndex, String subCategory) {
    if (!_allowScheduleMutation()) return;
    if (catIndex < 0 || catIndex >= _categories.length) return;
    final cat = _categories[catIndex];
    final newHidden = List<String>.from(cat.hiddenSubCategories)
      ..remove(subCategory);
    final newSubs = List<String>.from(cat.subCategories)..add(subCategory);
    _categories[catIndex] = cat.copyWith(
      subCategories: newSubs,
      hiddenSubCategories: newHidden,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _removeDeletedRelationsForEvent(subCategory,
        categoryId: cat.id, isParentEvent: false);
    _markCategoriesChanged(); // 标记分类为脏
    _markCategoriesGiteePending();
    _saveData();
    notifyListeners();
  }

  /// 时间块是否计入目标进度（categoryId + label 双重匹配，兼容旧数据）
  bool slotMatchesTarget(TimeSlot slot, Target target) {
    if (!slot.recorded || slot.label == null) return false;
    if (target.categoryId.isNotEmpty &&
        slot.categoryId != null &&
        slot.categoryId!.isNotEmpty) {
      // categoryId 必须匹配
      if (slot.categoryId != target.categoryId) return false;

      // 查找目标对应的分类（使用缓存的 Map，O(1) 查找）
      final category = _categoryIdMap()[target.categoryId];

      // 如果目标名称等于分类名称（父分类目标），匹配该分类下所有子分类
      if (category != null && category.name == target.name) {
        return true;
      }

      // 否则匹配特定的子分类名称
      return slot.label == target.name;
    }
    // 兼容旧数据：仅匹配 label
    return slot.label == target.name;
  }

  /// 根据显示名称解析所属分类 ID（主分类名或子分类名）
  String? resolveCategoryIdForLabel(String label) {
    return _labelToCategoryIdMap()[label];
  }

  Map<String, String> _labelToCategoryIdMap() {
    if (_labelCategoryIdCache != null) return _labelCategoryIdCache!;

    final map = <String, String>{};
    final ambiguous = <String>{};
    void add(String label, String categoryId) {
      if (ambiguous.contains(label)) return;
      final previous = map[label];
      if (previous != null && previous != categoryId) {
        map.remove(label);
        ambiguous.add(label);
      } else {
        map[label] = categoryId;
      }
    }

    for (final cat in _categories) {
      add(cat.name, cat.id);
      for (final sub in [...cat.subCategories, ...cat.hiddenSubCategories]) {
        add(sub, cat.id);
      }
    }
    // 缺少父 ID 的旧记录可能属于已删除的同名事件，不能擅自归给存活分类。
    for (final relation in _effectiveDeletedRelations()) {
      if (map.containsKey(relation.eventName)) {
        map.remove(relation.eventName);
        ambiguous.add(relation.eventName);
      }
    }
    _labelCategoryIdCache = map;
    return map;
  }

  void _invalidateLabelCategoryIdCache() {
    _labelCategoryIdCache = null;
    _categoryIdMapCache = null;
  }

  Map<String, Category> _categoryIdMap() {
    if (_categoryIdMapCache != null) return _categoryIdMapCache!;
    final map = <String, Category>{};
    for (final cat in _categories) {
      map[cat.id] = cat;
    }
    _categoryIdMapCache = map;
    return map;
  }

  void _propagateLabelRenames(String categoryId, Map<String, String> renames) {
    if (renames.isEmpty) return;
    _dailySlots.forEach((dateKey, daySlots) {
      var changed = false;
      for (final slot in daySlots) {
        final newLabel = renames[slot.label];
        if (slot.categoryId == categoryId && newLabel != null) {
          slot.label = newLabel;
          // 批量改名基于本机见过的版本；未拉取到的远端新编辑仍应胜出。
          final previous = slot.modifiedAt?.millisecondsSinceEpoch ?? 0;
          slot.modifiedAt = DateTime.fromMillisecondsSinceEpoch(previous + 1);
          changed = true;
        }
      }
      if (changed) {
        _bumpEditVersion(dateKey);
        _markSlotsDirty(dateKey);
        _targetStatsCache.invalidateDate(dateKey);
        _markPendingSync(dateKey);
      }
    });

    var targetsChanged = false;
    for (int i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      final newLabel = renames[target.name];
      if (target.categoryId == categoryId && newLabel != null) {
        _targets[i] = target.copyWith(
          name: newLabel,
          updatedAt: target.updatedAt + 1,
        );
        targetsChanged = true;
      }
    }

    for (int i = 0; i < _templates.length; i++) {
      final template = _templates[i];
      var changed = false;
      final newSlots = template.slots.map((entry) {
        final newLabel = renames[entry.label];
        if (entry.categoryId == categoryId && newLabel != null) {
          changed = true;
          return TemplateSlot(
            index: entry.index,
            label: newLabel,
            categoryId: entry.categoryId,
            colorArgb: entry.colorArgb,
          );
        }
        return entry;
      }).toList();
      if (changed) {
        _templates[i] = template.copyWith(slots: newSlots);
      }
    }

    // 日程撤销快照也要用新名称，避免撤销旧编辑时把旧名称带回来。
    for (final stacks in [_undoStacks, _redoStacks]) {
      for (final snapshots in stacks.values) {
        for (final snapshot in snapshots) {
          for (final slot in snapshot) {
            final newLabel = renames[slot.label];
            if (slot.categoryId == categoryId && newLabel != null) {
              slot.label = newLabel;
            }
          }
        }
      }
    }
    if (targetsChanged) {
      _targetsDocUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      _targetsDirty = true;
      _markTargetsGiteePending();
    }
    _markTemplatesChanged();
    _targetStatsCache.invalidate();
    _invalidateLabelCategoryIdCache();
  }

  void _migrateToCategoryIds({bool persist = true}) {
    var categoriesChanged = false;
    _categories = _categories.map((cat) {
      if (cat.id.isEmpty) {
        categoriesChanged = true;
        return cat.copyWith(
            id: DateTime.now().microsecondsSinceEpoch.toString());
      }
      return cat;
    }).toList();

    // 先让分类获得新 ID，再构建映射表
    if (categoriesChanged) _invalidateLabelCategoryIdCache();
    final labelMap = _labelToCategoryIdMap();

    var slotsChanged = false;
    _dailySlots.forEach((_, daySlots) {
      for (final slot in daySlots) {
        if (slot.recorded &&
            (slot.categoryId == null || slot.categoryId!.isEmpty) &&
            slot.label != null) {
          final cid = labelMap[slot.label!];
          if (cid != null) {
            slot.categoryId = cid;
            slotsChanged = true;
          }
        }
      }
    });

    var targetsChanged = false;
    final targetUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    for (int i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      if (target.categoryId.isEmpty) {
        final cid = labelMap[target.name];
        if (cid != null) {
          _targets[i] = target.copyWith(
            categoryId: cid,
            updatedAt: targetUpdatedAt,
          );
          targetsChanged = true;
        }
      }
    }

    if (categoriesChanged || slotsChanged || targetsChanged) {
      if (categoriesChanged) _markCategoriesChanged();
      if (slotsChanged) _markAllSlotsDirty();
      if (targetsChanged) {
        _targetsDocUpdatedAt = targetUpdatedAt;
        _targetsDirty = true;
        _markTargetsGiteePending();
      }
      if (persist) _saveData();
    }
  }

  void _markCategoriesChanged() {
    _categoriesDirty = true;
    _categoriesRevision++;
    _invalidateStatisticsCache();
  }

  void _upsertDeletedRelation({
    required String categoryId,
    required String parentName,
    required String eventName,
    required bool isParentEvent,
    int? deletedAt,
  }) {
    if (categoryId.isEmpty || parentName.isEmpty || eventName.isEmpty) {
      return;
    }
    final relation = DeletedEventRelation(
      categoryId: categoryId,
      parentName: parentName,
      eventName: eventName,
      isParentEvent: isParentEvent,
      deletedAt: deletedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
    final index = _deletedRelations.indexWhere(
      (existing) =>
          existing.categoryId == categoryId &&
          existing.eventName == eventName &&
          existing.isParentEvent == isParentEvent,
    );
    if (index == -1) {
      _deletedRelations.add(relation);
    } else {
      _deletedRelations[index] = relation;
    }
  }

  bool _removeDeletedRelationsForEvent(String eventName,
      {required String categoryId, required bool isParentEvent}) {
    final before = _deletedRelations.length;
    _deletedRelations.removeWhere((relation) =>
        relation.categoryId == categoryId &&
        relation.eventName == eventName &&
        relation.isParentEvent == isParentEvent);
    return before != _deletedRelations.length;
  }

  bool _relationIsLive(DeletedEventRelation relation) {
    final category = _categoryIdMap()[relation.categoryId];
    if (category == null) return false;
    if (relation.isParentEvent) return category.name == relation.eventName;
    return category.subCategories.contains(relation.eventName) ||
        category.hiddenSubCategories.contains(relation.eventName);
  }

  bool _removeDeletedRelationsForLiveLabels() {
    final before = _deletedRelations.length;
    _deletedRelations.removeWhere(_relationIsLive);
    return before != _deletedRelations.length;
  }

  void _renameDeletedRelationsParent(
      String categoryId, String oldName, String newName) {
    for (var i = 0; i < _deletedRelations.length; i++) {
      final relation = _deletedRelations[i];
      if (relation.categoryId != categoryId) continue;
      _deletedRelations[i] = relation.copyWith(
        parentName: newName,
        eventName: relation.isParentEvent && relation.eventName == oldName
            ? newName
            : relation.eventName,
      );
    }
  }

  Set<String> _liveCategoryLabels() {
    final labels = <String>{};
    for (final category in _categories) {
      labels.add(category.name);
      labels.addAll(category.subCategories);
      labels.addAll(category.hiddenSubCategories);
    }
    return labels;
  }

  /// 已删除事件关系（只本地持久化 + 进备份，不写远端分类文档）。
  @visibleForTesting
  List<DeletedEventRelation> get deletedEventRelations =>
      List.unmodifiable(_deletedRelations);

  List<DeletedEventRelation> _effectiveDeletedRelations() {
    return _deletedRelations
        .where((relation) => !_relationIsLive(relation))
        .toList(growable: false);
  }

  Set<String> _effectiveDeletedLabels() {
    return _effectiveDeletedRelations()
        .map((relation) => relation.eventName)
        .toSet();
  }

  String _deletedRelationParentName(DeletedEventRelation relation) {
    for (final category in _categories) {
      if (category.id == relation.categoryId) return category.name;
    }
    return relation.parentName;
  }

  bool isDeletedEventName(String eventName) {
    if (eventName == deletedCategoryName) return true;
    if (_liveCategoryLabels().contains(eventName)) return false;
    if (_effectiveDeletedLabels().contains(eventName)) return true;
    final index = _eventAttributionIndex();
    return _dailySlots.values.any((slots) => slots.any((slot) =>
        slot.recorded &&
        slot.label == eventName &&
        index.resolve(eventName, slot.categoryId).deleted != null));
  }

  bool _containsReservedCategoryLabel(Category category) {
    final labels = <String>{
      category.name,
      ...category.subCategories,
      ...category.hiddenSubCategories,
    };
    return labels.any(isReservedCategoryLabel);
  }

  static String _categoryLabelKey(String value) => categoryLabelKey(value);

  Category _normalizeCategoryForStorage(Category category) {
    return trimCategoryForStorage(category);
  }

  static bool _stringListEquals(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  String _resolveCategoryId(
    String categoryId,
    Map<String, String> remap,
  ) {
    var current = categoryId;
    final visited = <String>{};
    while (visited.add(current) && remap.containsKey(current)) {
      current = remap[current]!;
    }
    return current;
  }

  String? _remappedCategoryId(
    String? categoryId,
    Map<String, String> remap,
  ) {
    if (categoryId == null || categoryId.isEmpty) return categoryId;
    final resolved = _resolveCategoryId(categoryId, remap);
    // 防止格式错误的历史数据产生空目标，误把有效引用抹掉。分类规范化器
    // 也会阻止这种情况，但这里的兜底可以保护所有引用迁移调用点。
    return resolved.isEmpty ? categoryId : resolved;
  }

  Map<String, String> _categoryIdRemapForCanonicalCategories(
    Iterable<Category> previous,
    Iterable<Category> canonical,
  ) {
    final winnerByName = <String, String>{};
    for (final category in canonical) {
      final key = _categoryLabelKey(category.name);
      if (key.isNotEmpty) winnerByName[key] = category.id;
    }

    final remap = <String, String>{};
    for (final category in previous) {
      if (category.id.isEmpty) continue;
      final winnerId = winnerByName[_categoryLabelKey(category.name)];
      if (winnerId != null && winnerId.isNotEmpty && winnerId != category.id) {
        remap[category.id] = winnerId;
      }
    }
    return remap.map(
      (id, target) => MapEntry(id, _resolveCategoryId(target, remap)),
    )..removeWhere((id, target) => id == target);
  }

  bool _hasCategoryNameConflict(
    Iterable<Category> left,
    Iterable<Category> right,
  ) {
    final idsByName = <String, Set<String>>{};
    void collect(Iterable<Category> categories) {
      for (final category in categories) {
        final key = _categoryLabelKey(category.name);
        if (key.isEmpty) continue;
        idsByName.putIfAbsent(key, () => <String>{}).add(category.id);
      }
    }

    collect(left);
    collect(right);
    return idsByName.values.any((ids) => ids.length > 1);
  }

  bool _remapCategoryIdsInSlots(
    Map<String, List<TimeSlot>> dailySlots,
    Map<String, String> remap,
  ) {
    var changed = false;
    for (final daySlots in dailySlots.values) {
      for (final slot in daySlots) {
        final mapped = _remappedCategoryId(slot.categoryId, remap);
        if (mapped != slot.categoryId) {
          slot.categoryId = mapped;
          changed = true;
        }
      }
    }
    return changed;
  }

  bool _remapCategoryIdsInTargets(
    List<Target> targets,
    Map<String, String> remap,
  ) {
    var changed = false;
    for (var i = 0; i < targets.length; i++) {
      final target = targets[i];
      final mapped = _remappedCategoryId(target.categoryId, remap);
      if (mapped != target.categoryId && mapped != null) {
        targets[i] = target.copyWith(categoryId: mapped);
        changed = true;
      }
    }
    return changed;
  }

  bool _remapCategoryIdsInTemplates(
    List<ScheduleTemplate> templates,
    Map<String, String> remap,
  ) {
    var changed = false;
    for (var i = 0; i < templates.length; i++) {
      final template = templates[i];
      var templateChanged = false;
      final slots = template.slots.map((slot) {
        final mapped = _remappedCategoryId(slot.categoryId, remap);
        if (mapped == slot.categoryId) return slot;
        templateChanged = true;
        return TemplateSlot(
          index: slot.index,
          label: slot.label,
          categoryId: mapped,
          colorArgb: slot.colorArgb,
        );
      }).toList();
      if (templateChanged) {
        templates[i] = template.copyWith(slots: slots);
        changed = true;
      }
    }
    return changed;
  }

  bool _remapCategoryIdsInDeletedRelations(
    List<DeletedEventRelation> relations,
    Map<String, String> remap,
  ) {
    var changed = false;
    for (var i = 0; i < relations.length; i++) {
      final relation = relations[i];
      final mapped = _remappedCategoryId(relation.categoryId, remap);
      if (mapped != relation.categoryId && mapped != null) {
        relations[i] = relation.copyWith(categoryId: mapped);
        changed = true;
      }
    }
    return changed;
  }

  bool _remapCategoryExpandStates(Map<String, String> remap) {
    final next = Map<String, bool>.from(_categoryExpandStates);
    var changed = false;
    for (final entry in remap.entries) {
      final value = _categoryExpandStates[entry.key];
      if (value == null) continue;
      if (!next.containsKey(entry.value)) next[entry.value] = value;
      if (next.remove(entry.key) != null) changed = true;
    }
    if (changed) {
      _categoryExpandStates = next;
      _categoryExpandDirty = true;
    }
    return changed;
  }

  bool _remapCategoryReferences(
    Map<String, String> remap, {
    bool scheduleRemoteSync = true,
  }) {
    if (remap.isEmpty) return false;
    final slotsChanged = _remapCategoryIdsInSlots(_dailySlots, remap);
    final targetsChanged = _remapCategoryIdsInTargets(_targets, remap);
    final templatesChanged = _remapCategoryIdsInTemplates(_templates, remap);
    final relationsChanged =
        _remapCategoryIdsInDeletedRelations(_deletedRelations, remap);
    final expandStatesChanged = _remapCategoryExpandStates(remap);

    if (slotsChanged) _markAllSlotsDirty();
    if (targetsChanged) {
      _targetsDocUpdatedAt = DateTime.now().millisecondsSinceEpoch;
      _targetsDirty = true;
      if (scheduleRemoteSync) _markTargetsGiteePending();
    }
    if (templatesChanged) _markTemplatesChanged();
    if (relationsChanged) _categoriesDirty = true;
    if (expandStatesChanged) _categoryExpandDirty = true;
    if (slotsChanged || targetsChanged) {
      // 分类归属变化会改变"某目标在某天的完成量"，统计缓存必须整表失效。
      _targetStatsCache.invalidate();
    }
    if (slotsChanged ||
        targetsChanged ||
        templatesChanged ||
        relationsChanged) {
      _invalidateLabelCategoryIdCache();
    }
    return slotsChanged ||
        targetsChanged ||
        templatesChanged ||
        relationsChanged ||
        expandStatesChanged;
  }

  void _markTemplatesChanged() {
    _templatesDirty = true;
    _templatesRevision++;
  }

  void _markSlotsDirty(String dateKey) {
    _slotsDirty.add(dateKey);
    _slotsRevision++;
    _invalidateStatisticsCache(dateKey: dateKey);
  }

  void _markAllSlotsDirty() {
    _allSlotsDirty = true;
    _slotsRevision++;
    _invalidateStatisticsCache();
  }

  // --- 数据持久化逻辑 ---

  void _invalidateStatisticsCache({String? dateKey}) {
    bool intersects(String? cacheKey) {
      if (dateKey == null || cacheKey == null) return true;
      final rangeKey = cacheKey.startsWith('_occ_')
          ? cacheKey.substring('_occ_'.length)
          : cacheKey;
      final bounds = rangeKey.split('_');
      if (bounds.length != 2) return true;
      final start = bounds.first.split('T').first;
      final end = bounds.last.split('T').first;
      final day = _normalizeDateKey(dateKey);
      return day.compareTo(start) >= 0 && day.compareTo(end) <= 0;
    }

    // 缓存跟随内存编辑立即失效，不等待防抖保存；范围外的编辑保留缓存。
    if (intersects(_statsCacheKey)) {
      _statsCache = null;
      _statsCacheKey = null;
    }
    if (intersects(_eventStatsCacheKey)) {
      _eventStatsCache = null;
      _eventStatsCacheKey = null;
    }
    if (intersects(_dailyStatsCacheKey)) {
      _dailyStatsCache = null;
      _dailyStatsCacheKey = null;
    }
    if (intersects(_occurrenceCacheKey)) {
      _occurrenceCache = null;
      _occurrenceCacheKey = null;
    }
  }

  void _scheduleDataSave() {
    if (!_isScheduleReady || _isSchedulePersistenceBlocked) return;
    if (_scheduleOverwriteInProgress) {
      _deferredScheduleSaveRequested = true;
      return;
    }
    // 防抖期间也产生了新保存意图：旧保存不能清掉新增日期的同步队列等脏标记。
    _saveRequestRevision++;
    _localSaveTimer?.cancel();
    if (!_isAppForeground || _localSaveDebounce == Duration.zero) {
      _localSaveTimer = null;
      unawaited(_saveData());
      return;
    }
    _localSaveTimer = Timer(_localSaveDebounce, () {
      _localSaveTimer = null;
      unawaited(_saveData());
    });
  }

  Future<bool> _saveDataForRemoteViewTransition(int epoch) {
    return _saveData(
      mode: _ScheduleSaveMode.remoteViewTransition,
      remoteViewTransitionEpoch: epoch,
    );
  }

  /// 只有本地存储真的不可写时才值得打扰用户：初始化失败、身份切换、覆盖事务
  /// 都会让保存返回 false，但那是既定状态，不是写盘失败。
  bool _shouldReportLocalSaveFailure() =>
      !_isDisposed &&
      _isScheduleReady &&
      !_initializationFailed &&
      !_isSchedulePersistenceBlocked &&
      !_scheduleOverwriteInProgress;

  void _markLocalSaveFailed(String message) {
    if (_isDisposed) return;
    final wasFailed = _localSaveFailed;
    _localSaveFailed = true;
    _localSaveFailureMessage = message;
    if (!wasFailed) notifyListeners();
  }

  void _clearLocalSaveFailure() {
    if (_isDisposed || !_localSaveFailed) return;
    _localSaveFailed = false;
    _localSaveFailureMessage = null;
    notifyListeners();
  }

  /// 「重试保存」入口：立刻把还欠着的改动再写一次。
  ///
  /// 失败时脏标记保留，成功后会广播并让横幅消失。
  Future<bool> retryLocalSave() => _saveData();

  Future<bool> _saveData({
    _ScheduleSaveSnapshot? snapshot,
    _ScheduleSaveMode mode = _ScheduleSaveMode.normal,
    int? remoteViewTransitionEpoch,
  }) async {
    // 所有需要等待落盘的调用都绕过防抖，并一并保存尚在等待的普通编辑。
    _localSaveTimer?.cancel();
    _localSaveTimer = null;
    if (_categoriesDirty || _targetsDirty) _invalidateStatisticsCache();
    bool canPersist() {
      if (mode == _ScheduleSaveMode.remoteViewTransition) {
        return remoteViewTransitionEpoch != null &&
            _canContinueRemoteViewPersistence(remoteViewTransitionEpoch);
      }
      return !_isSchedulePersistenceBlocked;
    }

    if (!_isScheduleReady) return false;
    if (mode == _ScheduleSaveMode.normal &&
        snapshot == null &&
        _scheduleOverwriteInProgress) {
      _deferredScheduleSaveRequested = true;
      return false;
    }
    if (!canPersist()) return false;
    if (mode == _ScheduleSaveMode.normal &&
        snapshot == null &&
        !await _prepareSchedulePersistence()) {
      return false;
    }
    if (!canPersist()) return false;
    if (_saveDataOverride != null) {
      final saved = await _saveDataOverride!();
      if (saved) {
        _clearLocalSaveFailure();
      } else if (_shouldReportLocalSaveFailure()) {
        _markLocalSaveFailed(_localSaveFailureText);
      }
      return saved && canPersist();
    }
    final previous = _ongoingSave;
    final requestRevision = ++_saveRequestRevision;
    // 串行化保存：等待上一个保存完成后再启动本次，
    // 避免并发读写导致整包写回时互相覆盖丢数据。
    final save = (previous ?? Future<bool>.value(true))
        .catchError((_) => false) // 上一个保存失败不阻断本次
        .then(
          (_) => _saveDataImpl(
            requestRevision,
            snapshot,
            mode: mode,
            remoteViewTransitionEpoch: remoteViewTransitionEpoch,
          ),
        );
    _ongoingSave = save;
    try {
      final saved = await save;
      if (saved) {
        _clearLocalSaveFailure();
      } else if (_shouldReportLocalSaveFailure()) {
        _markLocalSaveFailed(_localSaveFailureText);
      }
      return saved;
    } catch (e, stackTrace) {
      _recordAppError('本地数据保存失败', e, stackTrace);
      if (_shouldReportLocalSaveFailure()) {
        _markLocalSaveFailed(_localSaveFailureText);
      }
      return false;
    } finally {
      if (_ongoingSave == save) _ongoingSave = null;
    }
  }

  Future<bool> _saveDataImpl(
    int requestRevision,
    _ScheduleSaveSnapshot? snapshot, {
    required _ScheduleSaveMode mode,
    int? remoteViewTransitionEpoch,
  }) async {
    bool canPersist() {
      if (mode == _ScheduleSaveMode.remoteViewTransition) {
        return remoteViewTransitionEpoch != null &&
            _canContinueRemoteViewPersistence(remoteViewTransitionEpoch);
      }
      return !_isSchedulePersistenceBlocked;
    }

    if (!_isScheduleReady || !canPersist()) return false;
    if (mode == _ScheduleSaveMode.normal &&
        snapshot == null &&
        _scheduleOverwriteInProgress) {
      _deferredScheduleSaveRequested = true;
      return false;
    }
    if (snapshot != null) {
      final saved = await _saveScheduleSnapshot(snapshot);
      if (saved) _onScheduleCommitted?.call();
      return saved;
    }

    final prefs = await SharedPreferences.getInstance();
    if (!_isScheduleReady || !canPersist()) return false;

    // 1. 保存分类（仅在变化时）
    final categoriesDirtyAtStart = _categoriesDirty;
    if (categoriesDirtyAtStart) {
      List<String> catList =
          _categories.map((c) => json.encode(c.toJson())).toList();
      if (!canPersist() ||
          !await prefs.setStringList(_identityDataKey('categories'), catList) ||
          !canPersist()) {
        return false;
      }
      // 分类删除墓碑（id → 删除时间戳）与文档时间戳随分类一并持久化
      if (!canPersist() ||
          !await prefs.setString(_identityDataKey('deleted_categories'),
              json.encode(_deletedCategories)) ||
          !canPersist()) {
        return false;
      }
      final deletedRelationList = _deletedRelations
          .map((relation) => json.encode(relation.toJson()))
          .toList();
      if (!canPersist() ||
          !await prefs.setStringList(
              _identityDataKey('deleted_relations'), deletedRelationList) ||
          !canPersist()) {
        return false;
      }
      if (!canPersist() ||
          !await prefs.setInt(_identityDataKey('categories_doc_updated_at'),
              _categoriesDocUpdatedAt) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _categoriesDirty = false;
      }
    }

    // 2. 保存目标（仅在变化时）
    final targetsDirtyAtStart = _targetsDirty;
    if (targetsDirtyAtStart) {
      List<String> targetList =
          _targets.map((t) => json.encode(t.toJson())).toList();
      if (!canPersist() ||
          !await prefs.setStringList(_identityDataKey('targets'), targetList) ||
          !canPersist()) {
        return false;
      }
      if (!canPersist() ||
          !await prefs.setString(
            _identityDataKey('deleted_targets'),
            json.encode(_deletedTargets),
          ) ||
          !canPersist()) {
        return false;
      }
      if (!canPersist() ||
          !await prefs.setInt(
            _identityDataKey('targets_doc_updated_at'),
            _targetsDocUpdatedAt,
          ) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _targetsDirty = false;
      }
    }

    // 3. 保存时间块（仅保存变化的日期）
    bool slotsChanged = false;
    final allSlotsDirtyAtStart = _allSlotsDirty;
    final dirtyDatesAtStart = Set<String>.from(_slotsDirty);
    final slotsRevisionAtStart = _slotsRevision;
    if (allSlotsDirtyAtStart) {
      // 全量保存所有时间块
      Map<String, dynamic> slotsJson = {};
      _dailySlots.forEach((dateKey, daySlots) {
        final recordedSlots = _serializeRecordedSlots(daySlots);
        if (recordedSlots.isNotEmpty) {
          slotsJson[dateKey] = recordedSlots;
        }
      });
      // 大 JSON 编码移入后台 isolate，避免主线程阻塞
      final encoded = await compute(_encodeSlotsJson, slotsJson);
      if (!canPersist()) return false;
      if (!canPersist() ||
          !await prefs.setString(_identityDataKey('daily_slots'), encoded) ||
          !canPersist()) {
        return false;
      }
      slotsChanged = true;
      if (_saveRequestRevision == requestRevision &&
          _slotsRevision == slotsRevisionAtStart) {
        _allSlotsDirty = false;
        _slotsDirty.clear();
      }
    } else if (dirtyDatesAtStart.isNotEmpty) {
      // 增量保存：先对本次请求的脏日期做快照，成功后再清理，
      // 保存期间产生的新修改会保留给下一次保存。
      final changedDays = <String, List<Map<String, dynamic>>>{
        for (final dateKey in dirtyDatesAtStart)
          dateKey: _dailySlots[dateKey] == null
              ? <Map<String, dynamic>>[]
              : _serializeRecordedSlots(_dailySlots[dateKey]!),
      };
      final encoded = await compute(
        encodeScheduleJsonPatch,
        ScheduleJsonPatch(
          existingJson: prefs.getString(_identityDataKey('daily_slots')),
          changedDays: changedDays,
        ),
      );
      if (!canPersist() ||
          !await prefs.setString(_identityDataKey('daily_slots'), encoded) ||
          !canPersist()) {
        return false;
      }
      slotsChanged = true;
      if (_saveRequestRevision == requestRevision &&
          _slotsRevision == slotsRevisionAtStart) {
        _slotsDirty.removeAll(dirtyDatesAtStart);
      }
    }

    // 4. 日程模板（仅在变化时）
    final templatesDirtyAtStart = _templatesDirty;
    if (templatesDirtyAtStart) {
      if (!canPersist() ||
          !await prefs.setString(
            _identityDataKey('schedule_templates'),
            json.encode(_templates.map((t) => t.toJson()).toList()),
          ) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _templatesDirty = false;
      }
    }

    // 5. 已忽略的 Google 日历导入（仅在变化时）
    final calendarDirtyAtStart = _calendarDirty;
    if (calendarDirtyAtStart) {
      final ignoredJson = <String, dynamic>{};
      _ignoredCalendarImports.forEach((dateKey, ids) {
        if (ids.isNotEmpty) ignoredJson[dateKey] = ids.toList();
      });
      if (!canPersist() ||
          !await prefs.setString(_identityDataKey('ignored_calendar_imports'),
              json.encode(ignoredJson)) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _calendarDirty = false;
      }
    }

    // 6. 待同步日期（仅在变化时）
    final syncDirtyAtStart = _syncDirty;
    if (syncDirtyAtStart) {
      final allPendingDates = _pendingSyncState.allDates.toList()..sort();
      final giteePendingDates = pendingGiteeSyncDates.toList()..sort();
      final googlePendingDates = pendingGoogleSyncDates.toList()..sort();
      if (!canPersist() ||
          !await prefs.setStringList(
              _identityDataKey('pending_gitee_sync_dates'),
              giteePendingDates) ||
          !canPersist()) {
        return false;
      }
      if (!canPersist() ||
          !await prefs.setStringList(
              _identityDataKey('pending_google_sync_dates'),
              googlePendingDates) ||
          !canPersist()) {
        return false;
      }
      if (!canPersist() ||
          !await prefs.setStringList(
              _identityDataKey('pending_sync_dates'), allPendingDates) ||
          !canPersist()) {
        return false;
      }
      // 每个待同步日期的身份归属（桌面端队列跨身份共享，重启后要靠它判断能否自动补推）
      if (!canPersist() ||
          !await prefs.setString(
              _identityDataKey('pending_gitee_sync_owners'),
              json.encode(_pendingGiteeOwnerByDate.map(
                (dateKey, codes) => MapEntry(dateKey, codes.toList()..sort()),
              ))) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _syncDirty = false;
      }
    }

    // 7. 分类展开状态（仅变化时写，体积小）
    final expandChanged = _categoryExpandDirty;
    if (expandChanged) {
      if (!canPersist() ||
          !await prefs.setString(_identityDataKey('category_expand_states'),
              json.encode(_categoryExpandStates)) ||
          !canPersist()) {
        return false;
      }
      if (_saveRequestRevision == requestRevision) {
        _categoryExpandDirty = false;
      }
    }

    // 小组件只在 slots 或展开状态实际变化时刷新，
    // 避免每次保存（含无变化调用）都走平台通道
    if (slotsChanged || expandChanged) {
      await _refreshHomeWidget();
      if (!canPersist()) return false;
    }
    if (slotsChanged) _onScheduleCommitted?.call();
    return true;
  }

  /// A committed overwrite journal is a pending cleanup transaction.  Normal
  /// saves must not overwrite its `after` snapshot: doing so would make the
  /// next startup unable to tell whether the committed data is recoverable.
  /// Retry cleanup first, and leave the whole save untouched if it is still
  /// ambiguous.
  Future<bool> _prepareSchedulePersistence() async {
    if (!_scheduleOverwriteJournalCleanupPending) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_isDisposed || _initializationFailed) return false;
      final encoded = prefs.getString(_scheduleOverwriteJournalKey);
      if (encoded == null) {
        _scheduleOverwriteJournalCleanupPending = false;
        return true;
      }
      final journal = _ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != _ScheduleOverwriteJournal.committed ||
          !_schedulePreferencesMatch(prefs, journal.after)) {
        _markInitializationFailed('覆盖日程提交日志与本地数据不一致');
        return false;
      }
      if (!await _removeScheduleOverwriteJournal(prefs)) {
        _addScheduleSyncStatus('覆盖日程清理未完成，已暂停本地保存');
        return false;
      }
      if (_isDisposed || _initializationFailed) return false;
      _scheduleOverwriteJournalCleanupPending = false;
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖日程提交日志重试清理失败: $e');
      _recordAppError('覆盖日程提交日志重试清理失败', e, stackTrace);
      _addScheduleSyncStatus('覆盖日程清理未完成，已暂停本地保存');
      return false;
    }
  }

  /// Persist an overwrite candidate through the same [_ongoingSave] chain as
  /// normal saves. Every await is guarded so an edit or identity switch that
  /// occurs while this request waits cannot advance the candidate further.
  ///
  /// These four keys describe one schedule snapshot. Unlike ordinary dirty
  /// saves, a partial overwrite cannot be retained: on any failed write or
  /// validity check, restore and verify the complete old snapshot.
  Future<bool> _saveScheduleSnapshot(_ScheduleSaveSnapshot snapshot) async {
    if (!snapshot.isStillValid()) return false;
    final prefs = await SharedPreferences.getInstance();
    if (!snapshot.isStillValid()) return false;

    final slotsJson = <String, dynamic>{};
    snapshot.dailySlots.forEach((dateKey, daySlots) {
      final recorded = _serializeRecordedSlots(daySlots);
      if (recorded.isNotEmpty) slotsJson[dateKey] = recorded;
    });
    final allPendingDates = {
      ...snapshot.giteePendingDates,
      ...snapshot.googlePendingDates,
    }.toList()
      ..sort();
    final giteeDates = snapshot.giteePendingDates.toList()..sort();
    final googleDates = snapshot.googlePendingDates.toList()..sort();

    final replacement = <String, Object?>{
      _identityDataKey('daily_slots'): json.encode(slotsJson),
      _identityDataKey('pending_gitee_sync_dates'): giteeDates,
      _identityDataKey('pending_google_sync_dates'): googleDates,
      _identityDataKey('pending_sync_dates'): allPendingDates,
    };
    final previous = _captureSchedulePreferences(prefs, replacement.keys);
    final replacementSnapshot = _SchedulePreferencesSnapshot(replacement);
    final preparedJournal = _ScheduleOverwriteJournal(
      phase: _ScheduleOverwriteJournal.prepared,
      before: previous,
      after: replacementSnapshot,
    );
    var journalWritten = false;
    Future<void> rollbackOrBlock(_ScheduleOverwriteJournal journal) async {
      if (_isDisposed) return;
      if (!await _rollbackScheduleOverwriteJournal(prefs, journal)) {
        _markInitializationFailed('覆盖日程回滚无法确认本地数据，请重启应用恢复');
      }
    }

    try {
      // The journal write itself can have an ambiguous platform outcome. Mark
      // the attempt before awaiting so a thrown/false result is compensated.
      journalWritten = true;
      if (!await _writeScheduleOverwriteJournal(prefs, preparedJournal)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }
      for (final entry in replacement.entries) {
        if (!snapshot.isStillValid()) {
          await rollbackOrBlock(preparedJournal);
          return false;
        }
        // A platform exception can occur after its persistent side effect, so
        // mark the attempt before awaiting and compensate on every failure.
        if (!await _writeSchedulePreference(prefs, entry.key, entry.value) ||
            !snapshot.isStillValid()) {
          await rollbackOrBlock(preparedJournal);
          return false;
        }
      }
      if (!snapshot.isStillValid() ||
          !_schedulePreferencesMatch(prefs, replacementSnapshot)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }

      // The committed marker is written before the in-memory replacement.
      // A process death after this point must keep the new disk snapshot,
      // rather than let startup restore the old one.
      final committedJournal = preparedJournal.withPhase(
        _ScheduleOverwriteJournal.committed,
      );
      if (!await _writeScheduleOverwriteJournal(prefs, committedJournal)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }
      _scheduleSnapshotJournalPhaseObserver?.call(
        _ScheduleOverwriteJournal.committed,
      );
      if (!snapshot.isStillValid()) {
        await rollbackOrBlock(committedJournal);
        return false;
      }

      // Keep the committed journal until the caller has published the same
      // replacement into memory.  Cleanup is deliberately a separate phase.
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照写入失败: $e');
      _recordAppError('覆盖快照写入失败', e, stackTrace);
    }

    if (journalWritten) {
      final journal = _ScheduleOverwriteJournal.fromEncoded(
        prefs.getString(_scheduleOverwriteJournalKey) ?? '',
      );
      if (journal != null) {
        await rollbackOrBlock(journal);
      }
    }
    return false;
  }

  Future<bool> _writeScheduleOverwriteJournal(
    SharedPreferences prefs,
    _ScheduleOverwriteJournal journal,
  ) async {
    final encoded = journal.encode();
    final written = await prefs.setString(
      _scheduleOverwriteJournalKey,
      encoded,
    );
    if (_isDisposed) return false;
    return written && prefs.getString(_scheduleOverwriteJournalKey) == encoded;
  }

  bool _schedulePreferencesMatch(
    SharedPreferences prefs,
    _SchedulePreferencesSnapshot snapshot,
  ) {
    return snapshot.values.entries.every(
      (entry) => _schedulePreferenceValuesEqual(
        prefs.get(entry.key),
        entry.value,
      ),
    );
  }

  Future<bool> _rollbackScheduleOverwriteJournal(
    SharedPreferences prefs,
    _ScheduleOverwriteJournal journal,
  ) async {
    final prepared = journal.phase == _ScheduleOverwriteJournal.prepared
        ? journal
        : journal.withPhase(_ScheduleOverwriteJournal.prepared);
    try {
      if (journal.phase == _ScheduleOverwriteJournal.committed &&
          !_schedulePreferencesMatch(prefs, journal.after)) {
        debugPrint('覆盖快照回滚前发现磁盘已不是 committed 快照，保留恢复日志');
        return false;
      }
      // Never restore old values while a committed marker is visible.  If the
      // process stops during compensation, startup must know to restore old.
      if (!await _writeScheduleOverwriteJournal(prefs, prepared)) {
        return false;
      }
      if (!await _restoreSchedulePreferences(prefs, prepared.before)) {
        debugPrint('覆盖快照回滚失败，保留恢复日志');
        return false;
      }
      if (!_schedulePreferencesMatch(prefs, prepared.before)) {
        debugPrint('覆盖快照回滚后磁盘校验失败，保留恢复日志');
        return false;
      }
      final removed = await prefs.remove(_scheduleOverwriteJournalKey);
      if (!removed || prefs.containsKey(_scheduleOverwriteJournalKey)) {
        debugPrint('覆盖快照恢复后无法清理恢复日志');
        return false;
      }
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照回滚失败: $e');
      _recordAppError('覆盖快照回滚失败', e, stackTrace);
      return false;
    }
  }

  Future<bool> _rollbackCommittedScheduleOverwrite() async {
    if (_isDisposed) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_isDisposed) return false;
      final encoded = prefs.getString(_scheduleOverwriteJournalKey);
      if (encoded == null) return false;
      final journal = _ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != _ScheduleOverwriteJournal.committed ||
          !_schedulePreferencesMatch(prefs, journal.after)) {
        return false;
      }
      final rolledBack =
          await _rollbackScheduleOverwriteJournal(prefs, journal);
      if (_isDisposed) return false;
      if (!rolledBack) {
        _markInitializationFailed('覆盖日程回滚无法确认本地数据，请重启应用恢复');
      }
      return rolledBack;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交后回滚失败: $e');
      _recordAppError('覆盖快照提交后回滚失败', e, stackTrace);
      return false;
    }
  }

  Future<bool> _finalizeScheduleOverwriteJournal({
    bool Function()? isStillValid,
  }) async {
    if (_isDisposed) return false;
    SharedPreferences? prefs;
    _ScheduleOverwriteJournal? journal;
    try {
      prefs = await SharedPreferences.getInstance();
      if (_isDisposed) return false;
      if (_initializationFailed) {
        _scheduleOverwriteJournalCleanupPending = true;
        return false;
      }
      final encoded = prefs.getString(_scheduleOverwriteJournalKey);
      if (encoded == null) return true;
      journal = _ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != _ScheduleOverwriteJournal.committed ||
          !_schedulePreferencesMatch(prefs, journal.after)) {
        debugPrint('覆盖快照提交日志无法验证，保留日志供启动恢复');
        _markInitializationFailed('覆盖日程提交日志与本地数据不一致');
        return false;
      }
      if (isStillValid != null && !isStillValid()) {
        _scheduleOverwriteJournalCleanupPending = true;
        return false;
      }
      final removed = await _removeScheduleOverwriteJournal(prefs);
      if (_isDisposed) return false;
      if (!removed) {
        _scheduleOverwriteJournalCleanupPending = true;
        if (!await _retainCommittedScheduleOverwriteJournal(prefs, journal)) {
          _markInitializationFailed('覆盖日程提交日志无法保留，请重启应用恢复');
        }
        debugPrint('覆盖快照提交后无法清理日志，保留 committed 日志');
        return false;
      }
      // A mutation request may have been rejected while the real remove was
      // awaiting.  The key is already gone, so do not recreate the journal;
      // report failure while leaving the committed snapshot owned by the
      // original identity and recoverable on restart.
      if (isStillValid != null && !isStillValid()) {
        _scheduleOverwriteJournalCleanupPending = false;
        return false;
      }
      // The new schedule is already committed in memory and on disk.  Once
      // the remove has been confirmed, cleanup is complete even if the user
      // edits or switches identity while the platform await was in flight.
      // Never recreate a journal after a successful remove: doing so could
      // fail after the key has been deleted and leave an unrecoverable state.
      _scheduleOverwriteJournalCleanupPending = false;
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交后清理日志失败，保留 committed 日志: $e');
      _recordAppError('覆盖快照提交后清理日志失败，保留 committed 日志', e, stackTrace);
      if (_isDisposed) return false;
      _scheduleOverwriteJournalCleanupPending = true;
      if (prefs != null && journal != null) {
        if (!await _retainCommittedScheduleOverwriteJournal(prefs, journal)) {
          _markInitializationFailed('覆盖日程提交日志无法保留，请重启应用恢复');
        }
      }
      return false;
    }
  }

  Future<bool> _retainCommittedScheduleOverwriteJournal(
    SharedPreferences prefs,
    _ScheduleOverwriteJournal journal,
  ) async {
    try {
      return await _writeScheduleOverwriteJournal(prefs, journal);
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交日志保留失败: $e');
      _recordAppError('覆盖快照提交日志保留失败', e, stackTrace);
      return false;
    }
  }

  Future<bool> _removeScheduleOverwriteJournal(SharedPreferences prefs) async {
    final removed = _scheduleSnapshotJournalRemoveOverride == null
        ? await prefs.remove(_scheduleOverwriteJournalKey)
        : await _scheduleSnapshotJournalRemoveOverride!();
    return removed && !prefs.containsKey(_scheduleOverwriteJournalKey);
  }

  _SchedulePreferencesSnapshot _captureSchedulePreferences(
    SharedPreferences prefs,
    Iterable<String> keys,
  ) {
    final values = <String, Object?>{};
    for (final key in keys) {
      final value = prefs.get(key);
      values[key] = value is List ? List<Object?>.from(value) : value;
    }
    return _SchedulePreferencesSnapshot(values);
  }

  Future<bool> _writeSchedulePreference(
    SharedPreferences prefs,
    String key,
    Object? value,
  ) async {
    final written = switch (value) {
      String value => await prefs.setString(key, value),
      List<Object?> value =>
        await prefs.setStringList(key, value.cast<String>()),
      _ => false,
    };
    if (_isDisposed) return false;
    if (written) _scheduleSnapshotWriteObserver?.call(key);
    return written && _schedulePreferenceValuesEqual(prefs.get(key), value);
  }

  Future<bool> _restoreSchedulePreferences(
    SharedPreferences prefs,
    _SchedulePreferencesSnapshot snapshot,
  ) async {
    var restored = true;
    for (final entry in snapshot.values.entries) {
      if (_isDisposed) return false;
      try {
        final didRestore = entry.value == null
            ? await prefs.remove(entry.key)
            : await _writeSchedulePreference(prefs, entry.key, entry.value);
        if (_isDisposed) return false;
        if (!didRestore ||
            !_schedulePreferenceValuesEqual(
                prefs.get(entry.key), entry.value)) {
          restored = false;
        }
      } catch (e, stackTrace) {
        debugPrint('恢复覆盖快照 ${entry.key} 失败: $e');
        _recordAppError('恢复覆盖快照失败（${entry.key}）', e, stackTrace);
        restored = false;
      }
    }
    return restored;
  }

  bool _schedulePreferenceValuesEqual(Object? left, Object? right) {
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (left[index] != right[index]) return false;
      }
      return true;
    }
    return left == right;
  }

  Future<void> _recoverScheduleOverwriteJournal(SharedPreferences prefs) async {
    if (_isDisposed) return;
    final encoded = prefs.getString(_scheduleOverwriteJournalKey);
    if (encoded == null) return;
    final journal = _ScheduleOverwriteJournal.fromEncoded(encoded);
    if (journal == null) {
      throw StateError('覆盖日程恢复日志格式无效');
    }

    if (journal.phase == _ScheduleOverwriteJournal.committed) {
      // A committed journal is the source of truth after a crash between
      // memory publication and cleanup.  Never roll it back to old values.
      if (!_schedulePreferencesMatch(prefs, journal.after)) {
        throw StateError('覆盖日程已提交日志与磁盘快照不一致');
      }
    } else if (!await _restoreSchedulePreferences(prefs, journal.before)) {
      throw StateError('覆盖日程恢复日志无法恢复');
    }
    if (_isDisposed) return;
    if (!await prefs.remove(_scheduleOverwriteJournalKey) ||
        prefs.containsKey(_scheduleOverwriteJournalKey)) {
      throw StateError('覆盖日程恢复日志无法清理');
    }
  }

  Future<void> _refreshHomeWidget() async {
    // 桌面小组件仅 Android 支持，桌面端与 iOS 都无实现，直接跳过避免报错。
    // 注意 iOS 不是桌面端，必须按 Android 判定，不能用 isDesktopPlatform。
    if (!supportsHomeWidget || !_isScheduleReady) return;
    try {
      await HomeWidgetService.updateFromDay(
        slots: slots,
        date: _currentDate,
        pendingSync: hasPendingSyncForCurrentDate,
      );
      if (!_isScheduleReady) return;
    } catch (e, stackTrace) {
      debugPrint('更新桌面小组件失败: $e');
      _recordAppError('更新桌面小组件失败', e, stackTrace);
    }
  }

  Map<String, dynamic> toBackupMap() {
    final slotsJson = <String, dynamic>{};
    _dailySlots.forEach((dateKey, daySlots) {
      final recorded = _serializeRecordedSlots(daySlots);
      if (recorded.isNotEmpty) {
        slotsJson[dateKey] = recorded;
      }
    });

    final ignoredJson = <String, dynamic>{};
    _ignoredCalendarImports.forEach((dateKey, ids) {
      if (ids.isNotEmpty) {
        ignoredJson[dateKey] = ids.toList();
      }
    });

    return {
      'version': backupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'categories': _categories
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
          _deletedRelations.map((relation) => relation.toJson()).toList(),
      'targets': _targets.map((t) => t.toJson()).toList(),
      'dailySlots': slotsJson,
      'scheduleTemplates': _templates.map((t) => t.toJson()).toList(),
      'ignoredCalendarImports': ignoredJson,
      'pendingSyncDates': _pendingSyncState.allDates.toList(),
      'pendingGiteeSyncDates': pendingGiteeSyncDates.toList(),
      'pendingGoogleSyncDates': pendingGoogleSyncDates.toList(),
      // 待同步日期的身份归属：不带出去的话，恢复备份后这些日期会变成
      // "归属未知"，后台自动补推会永久跳过它们。
      'pendingGiteeSyncOwners': {
        for (final entry in _pendingGiteeOwnerByDate.entries)
          entry.key: entry.value.toList()..sort(),
      },
    };
  }

  String exportBackupJson() {
    return const JsonEncoder.withIndent('  ').convert(toBackupMap());
  }

  BackupPreview? previewBackupJson(String jsonStr) {
    try {
      final backup = _parseBackupRoot(jsonStr);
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

  Future<void> importBackupJson(String jsonStr) async {
    if (!_initialLoadCompleter.isCompleted) {
      await _initialLoadCompleter.future;
    }
    final parsed = _parseBackupRoot(jsonStr);
    if (!_allowScheduleMutation()) {
      // 初始化失败或 provider 已销毁时，保持其它公开编辑 API 的 no-op 语义；
      // 初始化错误已经通过全局错误状态暴露，不能再让后台调用抛出未处理异常。
      if (_initializationFailed || _isDisposed) return;
      throw StateError(
        _scheduleMutationBlockedMessage() ?? '当前状态不允许导入备份',
      );
    }
    if ((_localSaveTimer != null || _ongoingSave != null) &&
        !await _saveData()) {
      throw StateError('导入前保存本地编辑失败，已保留原有数据');
    }
    final snapshot = await _BackupImportSnapshot.capture(this);
    try {
      _applyParsedBackup(parsed);
      // Legacy backups can contain empty category IDs.  Run the existing
      // migration against the temporary replacement without starting a second
      // asynchronous save; the import save below is the single commit point.
      _migrateToCategoryIds(persist: false);

      // 导入是全量操作，设置所有脏标记
      _markCategoriesChanged();
      _markCategoriesGiteePending();
      _targetsDirty = true;
      _markAllSlotsDirty();
      _markTemplatesChanged();
      _calendarDirty = true;
      _syncDirty = true;
      _targetStatsCache.invalidate();
      final saved = await _saveData();
      if (!saved) {
        throw StateError('备份导入保存失败，已保留原有数据');
      }
      // 备份替换的是整份数据，旧历史不能在导入后复活上一份时间块。
      _undoStacks.clear();
      _redoStacks.clear();
      _editVersionByDate.clear();
      _lastEditedDateKey = null;
      if (!_isDisposed) notifyListeners();
    } catch (_) {
      await snapshot.restore(this);
      if (!_isDisposed) notifyListeners();
      rethrow;
    }
  }

  _ParsedBackup _parseBackupRoot(String jsonStr) {
    final byteLength = utf8.encode(jsonStr).length;
    if (byteLength > maxBackupFileBytes) {
      throw FormatException(
        '备份文件过大（${(byteLength / (1024 * 1024)).toStringAsFixed(1)} MB），'
        '上限为 ${maxBackupFileBytes ~/ (1024 * 1024)} MB',
      );
    }

    dynamic decoded;
    try {
      decoded = json.decode(jsonStr);
    } on FormatException {
      throw const FormatException('备份文件不是有效的 JSON');
    }
    _validateBackupTree(decoded, '根节点', 0);
    final data = _backupMap(decoded, '根节点');

    final version = data['version'];
    if (version != null) {
      if (!_isBackupWholeNumber(version)) {
        _invalidBackup('.version', '必须是整数');
      }
      final versionNumber = _backupInt(version);
      if (versionNumber == null) _invalidBackup('.version', '格式无效');
      if (versionNumber > backupVersion) {
        throw FormatException('备份版本过新（v$versionNumber），请先升级 App');
      }
    }
    final exportedAt = data['exportedAt'];
    if (exportedAt != null && exportedAt is! String) {
      _invalidBackup('.exportedAt', '必须是字符串');
    }

    final rawCategories = _backupList(data, 'categories', '.categories');
    final rawDailySlots = _backupMap(data['dailySlots'], '.dailySlots');
    _checkBackupCount(
        rawCategories.length, maxBackupEntityCount, '.categories');
    _checkBackupCount(rawDailySlots.length, maxBackupDays, '.dailySlots');

    final parsedCategories = <Category>[];
    for (var i = 0; i < rawCategories.length; i++) {
      final path = '.categories[$i]';
      final map = _backupMap(rawCategories[i], path);
      _validateCategoryMap(map, path);
      try {
        parsedCategories.add(Category.fromJson(map));
      } catch (_) {
        _invalidBackup(path, '内容无效');
      }
    }
    final rawParsedCategories = List<Category>.from(parsedCategories);
    final normalizedCategories =
        normalizeCategoriesForStorage(rawParsedCategories);
    final canonicalCategories = List<Category>.from(
      normalizedCategories.categories,
    );
    if (!canonicalCategories.any(
      (category) =>
          _categoryLabelKey(category.name) ==
          _categoryLabelKey(temporaryCategoryName),
    )) {
      canonicalCategories.add(Category(
        name: temporaryCategoryName,
        color: AppSemanticColors.neutral,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    }
    final categoryIdRemap = _categoryIdRemapForCanonicalCategories(
      rawParsedCategories,
      canonicalCategories,
    );

    final rawDeletedRelations =
        _backupList(data, 'deletedRelations', '.deletedRelations');
    _checkBackupCount(
      rawDeletedRelations.length,
      maxBackupEntityCount,
      '.deletedRelations',
    );
    final parsedDeletedRelations = <DeletedEventRelation>[];
    for (var i = 0; i < rawDeletedRelations.length; i++) {
      final path = '.deletedRelations[$i]';
      final map = _backupMap(rawDeletedRelations[i], path);
      _validateDeletedRelationMap(map, path);
      try {
        parsedDeletedRelations.add(DeletedEventRelation.fromJson(map));
      } catch (_) {
        _invalidBackup(path, '内容无效');
      }
    }

    final rawTargets = _backupList(data, 'targets', '.targets');
    _checkBackupCount(rawTargets.length, maxBackupEntityCount, '.targets');
    final parsedTargets = <Target>[];
    for (var i = 0; i < rawTargets.length; i++) {
      final path = '.targets[$i]';
      final map = _backupMap(rawTargets[i], path);
      _validateTargetMap(map, path);
      try {
        parsedTargets.add(Target.fromJson(map));
      } catch (_) {
        _invalidBackup(path, '内容无效');
      }
    }

    _validateDailySlots(rawDailySlots, '.dailySlots');
    final parsedDailySlots = <String, List<TimeSlot>>{};
    _loadDailySlotsFromJson(
      rawDailySlots,
      destination: parsedDailySlots,
      strict: true,
    );

    final rawTemplates =
        _backupList(data, 'scheduleTemplates', '.scheduleTemplates');
    _checkBackupCount(
      rawTemplates.length,
      maxBackupEntityCount,
      '.scheduleTemplates',
    );
    final parsedTemplates = <ScheduleTemplate>[];
    for (var i = 0; i < rawTemplates.length; i++) {
      final path = '.scheduleTemplates[$i]';
      final map = _backupMap(rawTemplates[i], path);
      _validateTemplateMap(map, path);
      try {
        parsedTemplates.add(ScheduleTemplate.fromJson(map));
      } catch (_) {
        _invalidBackup(path, '内容无效');
      }
    }

    final parsedIgnored = <String, Set<String>>{};
    final rawIgnored = data['ignoredCalendarImports'];
    if (rawIgnored != null) {
      final ignored = _backupMap(rawIgnored, '.ignoredCalendarImports');
      _checkBackupCount(
        ignored.length,
        maxBackupDays,
        '.ignoredCalendarImports',
      );
      for (final entry in ignored.entries) {
        final path = '.ignoredCalendarImports.${entry.key}';
        final dateKey = _validateBackupDateKey(entry.key, path);
        if (entry.value is! List) _invalidBackup(path, '必须是字符串数组');
        final ids = entry.value as List;
        _checkBackupCount(ids.length, maxBackupCollectionEntries, path);
        final parsedIds = <String>{};
        for (var i = 0; i < ids.length; i++) {
          if (ids[i] is! String) {
            _invalidBackup('$path[$i]', '必须是字符串');
          }
          parsedIds.add(ids[i] as String);
        }
        parsedIgnored.putIfAbsent(dateKey, () => <String>{}).addAll(parsedIds);
      }
    }

    final parsedPending = _parseBackupDateList(
      data,
      'pendingSyncDates',
      '.pendingSyncDates',
    );
    final parsedGiteePending = _parseBackupDateList(
      data,
      'pendingGiteeSyncDates',
      '.pendingGiteeSyncDates',
    );
    final parsedGooglePending = _parseBackupDateList(
      data,
      'pendingGoogleSyncDates',
      '.pendingGoogleSyncDates',
    );

    _remapCategoryIdsInSlots(parsedDailySlots, categoryIdRemap);
    _remapCategoryIdsInTargets(parsedTargets, categoryIdRemap);
    _remapCategoryIdsInTemplates(parsedTemplates, categoryIdRemap);
    _remapCategoryIdsInDeletedRelations(
      parsedDeletedRelations,
      categoryIdRemap,
    );
    final hasSplitPendingState = data['pendingGiteeSyncDates'] is List ||
        data['pendingGoogleSyncDates'] is List;
    final legacyPendingState = PendingSyncState.fromLegacy(
      parsedPending,
      desktop: isDesktopPlatform,
    );

    return _ParsedBackup(
      exportedAt: exportedAt as String?,
      rawCategoryCount: rawCategories.length,
      categories: canonicalCategories,
      deletedRelations: parsedDeletedRelations,
      targets: parsedTargets,
      dailySlots: parsedDailySlots,
      templates: parsedTemplates,
      ignoredCalendarImports: parsedIgnored,
      pendingGiteeOwners: _parseBackupGiteeOwners(data),
      pendingGiteeDates: hasSplitPendingState
          ? parsedGiteePending
          : legacyPendingState.giteeDates,
      pendingGoogleDates: hasSplitPendingState
          ? parsedGooglePending
          : legacyPendingState.googleDates,
    );
  }

  void _applyParsedBackup(_ParsedBackup backup) {
    _categories = List<Category>.from(backup.categories);
    _partitionArchivedLast();
    _invalidateLabelCategoryIdCache();
    _deletedRelations
      ..clear()
      ..addAll(backup.deletedRelations);
    _targets
      ..clear()
      ..addAll(backup.targets);
    _dailySlots
      ..clear()
      ..addAll(backup.dailySlots);
    _templates
      ..clear()
      ..addAll(backup.templates);
    _ignoredCalendarImports
      ..clear()
      ..addAll(backup.ignoredCalendarImports);
    _pendingSyncState.replace(
      giteeDates: backup.pendingGiteeDates,
      googleDates: backup.pendingGoogleDates,
    );
    // 恢复备份里的身份归属，只认仍在待同步队列里的日期。
    // 旧备份没有这个字段时为空 → 按"未知"处理，不参与自动补推（fail-closed）。
    _pendingGiteeOwnerByDate
      ..clear()
      ..addEntries(
        backup.pendingGiteeOwners.entries.where(
          (entry) => _pendingSyncState.giteeDates.contains(entry.key),
        ),
      );
  }

  List<dynamic> _backupList(
    Map<String, dynamic> data,
    String key,
    String path,
  ) {
    final value = data[key];
    if (value == null) return const <dynamic>[];
    if (value is! List) _invalidBackup(path, '必须是数组');
    return value;
  }

  Map<String, dynamic> _backupMap(dynamic value, String path) {
    if (value is! Map) _invalidBackup(path, '必须是对象');
    return Map<String, dynamic>.from(value);
  }

  Never _invalidBackup(String path, String message) {
    throw FormatException('备份文件$path$message');
  }

  void _checkBackupCount(int count, int max, String path) {
    if (count > max) _invalidBackup(path, '数量超过限制（最多 $max 项）');
  }

  void _validateBackupTree(dynamic value, String path, int depth) {
    if (depth > maxBackupNestingDepth) {
      _invalidBackup(path, '嵌套层级超过限制');
    }
    if (value is String) {
      if (value.length > maxBackupStringLength) {
        _invalidBackup(path, '字符串长度超过限制');
      }
      return;
    }
    if (value is List) {
      _checkBackupCount(value.length, maxBackupCollectionEntries, path);
      for (var i = 0; i < value.length; i++) {
        _validateBackupTree(value[i], '$path[$i]', depth + 1);
      }
      return;
    }
    if (value is Map) {
      _checkBackupCount(value.length, maxBackupCollectionEntries, path);
      for (final entry in value.entries) {
        if (entry.key is! String) _invalidBackup(path, '对象键必须是字符串');
        _validateBackupTree(
          entry.value,
          '$path.${entry.key}',
          depth + 1,
        );
      }
    }
  }

  bool _isBackupNumber(dynamic value) {
    if (value is num) return value.toDouble().isFinite;
    if (value is String) {
      final parsed = num.tryParse(value.trim());
      return parsed != null && parsed.toDouble().isFinite;
    }
    return false;
  }

  bool _isBackupWholeNumber(dynamic value) {
    if (value is int) return true;
    if (value is num) {
      return value.toDouble().isFinite && value == value.toInt();
    }
    if (value is String) return int.tryParse(value.trim()) != null;
    return false;
  }

  int? _backupInt(dynamic value) {
    if (!_isBackupNumber(value)) return null;
    if (value is num) return value.toInt();
    return num.tryParse((value as String).trim())?.toInt();
  }

  void _validateOptionalString(
    Map<String, dynamic> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return;
    if (map[key] is! String) _invalidBackup('$path.$key', '必须是字符串');
  }

  void _validateOptionalNumber(
    Map<String, dynamic> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return;
    if (!_isBackupNumber(map[key])) _invalidBackup('$path.$key', '必须是数字');
  }

  void _validateOptionalBool(
    Map<String, dynamic> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return;
    if (map[key] is! bool) _invalidBackup('$path.$key', '必须是布尔值');
  }

  void _validateOptionalStringList(
    Map<String, dynamic> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return;
    final value = map[key];
    if (value is! List) _invalidBackup('$path.$key', '必须是字符串数组');
    _checkBackupCount(value.length, maxBackupCollectionEntries, '$path.$key');
    for (var i = 0; i < value.length; i++) {
      if (value[i] is! String) {
        _invalidBackup('$path.$key[$i]', '必须是字符串');
      }
    }
  }

  void _validateCategoryMap(Map<String, dynamic> map, String path) {
    _validateOptionalString(map, 'id', path);
    _validateOptionalString(map, 'name', path);
    _validateOptionalNumber(map, 'color', path);
    _validateOptionalStringList(map, 'subCategories', path);
    _validateOptionalStringList(map, 'hiddenSubCategories', path);
    _validateOptionalBool(map, 'archived', path);
    _validateOptionalNumber(map, 'updatedAt', path);
  }

  void _validateDeletedRelationMap(Map<String, dynamic> map, String path) {
    for (final key in ['categoryId', 'parentName', 'eventName']) {
      if (map[key] is! String) _invalidBackup('$path.$key', '必须是字符串');
    }
    if (map['isParentEvent'] is! bool) {
      _invalidBackup('$path.isParentEvent', '必须是布尔值');
    }
    if (!_isBackupNumber(map['deletedAt'])) {
      _invalidBackup('$path.deletedAt', '必须是数字');
    }
  }

  void _validateTargetMap(Map<String, dynamic> map, String path) {
    for (final key in [
      'id',
      'name',
      'categoryId',
      'period',
      'compareType',
      'targetTime',
      'startTime',
      'endTime',
    ]) {
      _validateOptionalString(map, key, path);
    }
    for (final key in [
      'type',
      'color',
      'durationHours',
      'frequencyCount',
      'updatedAt',
    ]) {
      _validateOptionalNumber(map, key, path);
    }
  }

  void _validateTemplateMap(Map<String, dynamic> map, String path) {
    _validateOptionalString(map, 'id', path);
    _validateOptionalString(map, 'name', path);
    _validateOptionalNumber(map, 'createdAt', path);
    if (!map.containsKey('slots') || map['slots'] == null) return;
    final rawSlots = map['slots'];
    if (rawSlots is! List) _invalidBackup('$path.slots', '必须是数组');
    _checkBackupCount(rawSlots.length, maxBackupSlotsPerDay, '$path.slots');
    for (var i = 0; i < rawSlots.length; i++) {
      final slotPath = '$path.slots[$i]';
      final slot = _backupMap(rawSlots[i], slotPath);
      _validateOptionalNumber(slot, 'i', slotPath);
      _validateOptionalString(slot, 'l', slotPath);
      _validateOptionalString(slot, 'cid', slotPath);
      _validateOptionalNumber(slot, 'c', slotPath);
    }
  }

  void _validateDailySlots(
    Map<String, dynamic> slotsJson,
    String path,
  ) {
    var totalEntries = 0;
    for (final entry in slotsJson.entries) {
      final dayPath = '$path.${entry.key}';
      _validateBackupDateKey(entry.key, dayPath);
      final rawSlots = entry.value;
      if (rawSlots is! List) _invalidBackup(dayPath, '必须是数组，不能按空数组导入');
      _checkBackupCount(
        rawSlots.length,
        maxBackupSlotsPerDay,
        dayPath,
      );
      totalEntries += rawSlots.length;
      if (totalEntries > maxBackupTotalSlotEntries) {
        _invalidBackup(path, '时间块总数量超过限制');
      }
      final indexes = <int>{};
      for (var i = 0; i < rawSlots.length; i++) {
        final slotPath = '$dayPath[$i]';
        final slot = _backupMap(rawSlots[i], slotPath);
        if (!slot.containsKey('i') || !_isBackupWholeNumber(slot['i'])) {
          _invalidBackup('$slotPath.i', '必须是整数');
        }
        final index = _backupInt(slot['i']);
        if (index == null || index < 0 || index >= 144) {
          _invalidBackup('$slotPath.i', '必须在 0 到 143 之间');
        }
        if (!indexes.add(index)) {
          _invalidBackup('$slotPath.i', '同一天内不能重复');
        }
        _validateOptionalString(slot, 'l', slotPath);
        _validateOptionalString(slot, 'cid', slotPath);
        _validateOptionalString(slot, 'eid', slotPath);
        _validateOptionalNumber(slot, 'c', slotPath);
        _validateOptionalNumber(slot, 'ts', slotPath);
        _validateOptionalBool(slot, 'fc', slotPath);
        _validateOptionalBool(slot, 'del', slotPath);
      }
    }
  }

  String _validateBackupDateKey(dynamic value, String path) {
    if (value is! String) _invalidBackup(path, '日期键必须是字符串');
    final parts = value.split('-');
    if (parts.length != 3) _invalidBackup(path, '日期格式无效');
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) {
      _invalidBackup(path, '日期格式无效');
    }
    if (year < 1 || year > 9999 || month < 1 || month > 12) {
      _invalidBackup(path, '日期范围无效');
    }
    final date = DateTime(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      _invalidBackup(path, '日期范围无效');
    }
    return _normalizeDateKey(value);
  }

  Set<String> _parseBackupDateList(
    Map<String, dynamic> data,
    String key,
    String path,
  ) {
    final raw = _backupList(data, key, path);
    _checkBackupCount(raw.length, maxBackupCollectionEntries, path);
    final result = <String>{};
    for (var i = 0; i < raw.length; i++) {
      result.add(_validateBackupDateKey(raw[i], '$path[$i]'));
    }
    return result;
  }

  /// 解析备份里的待同步身份归属。
  ///
  /// 旧备份没有这个字段 → 返回空，那些日期恢复后按"归属未知"处理（不参与
  /// 后台自动补推，只能手动全量同步）——fail-closed 是有意的，不能猜身份。
  Map<String, Set<String>> _parseBackupGiteeOwners(Map<String, dynamic> data) {
    const path = '.pendingGiteeSyncOwners';
    final raw = data['pendingGiteeSyncOwners'];
    if (raw == null) return <String, Set<String>>{};
    if (raw is! Map) _invalidBackup(path, '必须是对象');
    _checkBackupCount(raw.length, maxBackupCollectionEntries, path);
    final result = <String, Set<String>>{};
    raw.forEach((key, value) {
      final dateKey = _validateBackupDateKey(key, path);
      final codes = value is List ? value : <Object?>[value];
      final owners = <String>{};
      for (final code in codes) {
        if (code is! String || code.trim().isEmpty) {
          _invalidBackup('$path.$dateKey', '身份标识必须是非空字符串');
        }
        owners.add(code);
      }
      if (owners.isNotEmpty) result[dateKey] = owners;
    });
    return result;
  }

  /// 「临时」是首页的快捷入口分类，**只在本机存在**：不进入同步文档，
  /// 避免新设备把本地默认/临时分类推到远端覆盖真实数据。
  bool _isTemporaryCategory(Category category) =>
      _categoryLabelKey(category.name) ==
      _categoryLabelKey(temporaryCategoryName);

  /// 旧版 App 新装时会一次性写入默认分类——`学习[阅读,编程]` / `工作[会议,文档]` /
  /// `运动`——它们的 `updatedAt` 完全相同（同一次 `nowMs` 生成）。这批分类不是
  /// 用户数据，参与同步会把远端同名的真实分类（及其子事件）覆盖掉，必须按空处理。
  ///
  /// 判定刻意收紧到「同一个 `updatedAt` 下同时出现种子版的『学习』与『工作』」，
  /// 以免把用户自建的 `学习[阅读,编程]` 误判为种子；命中后连同同刻的「运动」一起剔除。
  Set<String> _legacySeedCategoryIds() {
    const seedSubCategories = <String, List<String>>{
      '学习': ['阅读', '编程'],
      '工作': ['会议', '文档'],
      '运动': <String>[],
    };
    final byUpdatedAt = <int, List<Category>>{};
    for (final category in _categories) {
      final expected = seedSubCategories[_categoryLabelKey(category.name)];
      if (expected == null) continue;
      if (category.hiddenSubCategories.isNotEmpty) continue;
      if (!listEquals(category.subCategories, expected)) continue;
      byUpdatedAt
          .putIfAbsent(category.updatedAt, () => <Category>[])
          .add(category);
    }
    final ids = <String>{};
    for (final group in byUpdatedAt.values) {
      final names =
          group.map((category) => _categoryLabelKey(category.name)).toSet();
      if (names.contains('学习') && names.contains('工作')) {
        ids.addAll(group.map((category) => category.id));
      }
    }
    return ids;
  }

  /// 可同步的分类：剔除「临时」（仅本机入口）与历史默认种子（被污染设备需被远端治愈）。
  /// 所有同步边界——合并、冲突判定、推送编码——都必须用它，而不是直接用 `_categories`。
  List<Category> _syncableCategories(Iterable<Category> categories) {
    final seedIds = _legacySeedCategoryIds();
    return categories
        .where((category) =>
            !_isTemporaryCategory(category) && !seedIds.contains(category.id))
        .toList();
  }

  /// 把归档分类稳定地挪到 [_categories] 末尾。
  ///
  /// 首页只渲染未归档前缀，拖拽/删除用的下标就是完整列表下标；
  /// 远端文档允许归档项夹在中间，所以每次载入或合并后都要规整一次。
  bool _partitionArchivedLast() {
    if (_categories.length < 2) return false;
    if (!_categories.any((category) => category.archived)) return false;
    final next = <Category>[
      ..._categories.where((category) => !category.archived),
      ..._categories.where((category) => category.archived),
    ];
    var changed = false;
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], _categories[i])) {
        changed = true;
        break;
      }
    }
    if (changed) {
      _categories
        ..clear()
        ..addAll(next);
    }
    return changed;
  }

  bool _ensureTempCategory() {
    if (_categories.any(
      (c) =>
          _categoryLabelKey(c.name) == _categoryLabelKey(temporaryCategoryName),
    )) {
      return false;
    }
    _categories.add(Category(
      name: temporaryCategoryName,
      color: AppSemanticColors.neutral,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    return true;
  }

  /// 解析并载入每日时间块 JSON。
  ///
  /// 返回发生"坏数据迁移"的日期集合：把历史上被旧版 APK 写成空标签
  /// live 条目（`l:null`/空串）的记录还原为删除状态，保证再次导出为
  /// `del:true` 墓碑。调用方按需根据返回值决定是否把这些日期标脏重写。
  Set<String> _loadDailySlotsFromJson(
    Map<String, dynamic> slotsJson, {
    Map<String, List<TimeSlot>>? destination,
    bool strict = false,
  }) {
    final migratedDates = <String>{};
    final target = destination ?? _dailySlots;
    // 逐天解析：单天数据损坏只跳过该天，不影响其余日期。否则一次异常会让
    // 其后的所有日期都无法载入内存，下一次保存即把它们从磁盘抹掉。
    for (final entry in slotsJson.entries) {
      final rawKey = entry.key;
      final value = entry.value;
      try {
        final dateKey = _normalizeDateKey(rawKey);
        // 若同一日期同时存在旧格式和新格式 key，合并两份数据（不丢失任一槽位）
        final existing = target[dateKey];
        final daySlots = existing ?? _generateInitialSlots();
        for (final item in value is List ? value : const <dynamic>[]) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final idx = _parseInt(map['i']);
          if (idx == null) continue;
          if (idx >= 0 && idx < daySlots.length) {
            if (map['del'] == true) {
              // 删除墓碑：槽位保持清空，仅恢复删除时间
              daySlots[idx].isFromCalendar = map['fc'] == true;
              final delTs = _parseInt(map['ts']);
              if (delTs != null && delTs > 0) {
                daySlots[idx].deletedAt =
                    DateTime.fromMillisecondsSinceEpoch(delTs);
              }
              continue;
            }
            final label = map['l']?.toString();
            if (label == null || label.isEmpty) {
              // 历史坏数据迁移：无标签的 live 条目本质是"删除意图"（旧版 APK
              // 无法识别 del:true 墓碑、将其误写成空标签存活条目所致）。
              // 还原为删除状态（删除时间取原 ts，缺失时取当前时间），
              // 使后续导出产出 del:true 墓碑而非继续传播 l:null。
              daySlots[idx].recorded = false;
              daySlots[idx].categoryId = null;
              daySlots[idx].color = null;
              daySlots[idx].calendarEventId = null;
              if (map['fc'] == true) daySlots[idx].isFromCalendar = true;
              final ts = _parseInt(map['ts']);
              final delMs = (ts != null && ts > 0)
                  ? ts
                  : DateTime.now().millisecondsSinceEpoch;
              daySlots[idx].deletedAt =
                  DateTime.fromMillisecondsSinceEpoch(delMs);
              migratedDates.add(dateKey);
              continue;
            }
            daySlots[idx].recorded = true;
            daySlots[idx].label = label;
            daySlots[idx].categoryId = map['cid']?.toString();
            if (map['c'] != null) {
              final colorVal = _parseInt(map['c']);
              if (colorVal != null) {
                daySlots[idx].color = AppSemanticColors.opaque(Color(colorVal));
              }
            }
            if (map['fc'] == true) {
              daySlots[idx].isFromCalendar = true;
            }
            if (map['eid'] != null) {
              daySlots[idx].calendarEventId = map['eid']?.toString();
            }
            final modifiedTs = _parseInt(map['ts']);
            if (modifiedTs != null && modifiedTs > 0) {
              daySlots[idx].modifiedAt =
                  DateTime.fromMillisecondsSinceEpoch(modifiedTs);
            }
          }
        }
        target[dateKey] = daySlots;
      } catch (e, stackTrace) {
        if (strict) {
          if (e is FormatException) rethrow;
          throw FormatException('备份文件$rawKey时间块内容无效');
        }
        _recordAppError('加载时间块数据出错（$rawKey）', e, stackTrace);
      }
    }
    return migratedDates;
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    if (_isDisposed) return;
    await _recoverScheduleOverwriteJournal(prefs);
    if (_isDisposed) return;
    _clearLoadedIdentityData();

    // 1. 加载分类
    List<String>? catList = prefs.getStringList(_identityDataKey('categories'));
    if (catList != null && catList.isNotEmpty) {
      final parsedCategories = <Category>[];
      var needMigration = false;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final str in catList) {
        try {
          final map = json.decode(str) as Map<String, dynamic>;
          var cat = Category.fromJson(map);
          // 旧数据没有时间戳：统一迁移为当前时间，避免首次同步两端同为 0 覆盖
          if (cat.updatedAt <= 0) {
            cat = cat.copyWith(updatedAt: nowMs);
            needMigration = true;
          }
          parsedCategories.add(cat);
        } catch (e, stackTrace) {
          debugPrint("加载分类数据出错: $e");
          _recordAppError('加载分类数据出错', e, stackTrace);
        }
      }
      if (parsedCategories.isEmpty) {
        // 全部条目都无法解析：回退为空列表，避免注入默认分类被同步推到远端。
        // 原始字符串仍留在磁盘上，必要时可人工恢复。
        _categories = <Category>[];
        _recordAppError(
          '分类数据全部解析失败，已回退为空列表（共 ${catList.length} 条）',
          StateError('categories 全部解析失败'),
          StackTrace.current,
        );
      } else {
        _categories = parsedCategories;
        if (needMigration) _categoriesDirty = true;
      }
    } else {
      // 新装 / 无本地分类：保持为空，交给远端拉取或用户自行创建。
      // 不再注入默认分类——它们会参与合并并覆盖远端同名分类。
      _categories = <Category>[];
    }

    // 分类删除墓碑（id → 删除时间戳）与文档时间戳
    final deletedStr = prefs.getString(_identityDataKey('deleted_categories'));
    if (deletedStr != null) {
      try {
        final decoded = json.decode(deletedStr);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final ts = (v is num) ? v.toInt() : int.tryParse(v.toString());
            if (k is String && ts != null && ts > 0) {
              _deletedCategories[k] = ts;
            }
          });
        }
      } catch (e, stackTrace) {
        _recordAppError('加载分类删除记录出错', e, stackTrace);
      }
    }

    final deletedRelationList =
        prefs.getStringList(_identityDataKey('deleted_relations'));
    if (deletedRelationList != null) {
      for (final encoded in deletedRelationList) {
        try {
          final decoded = json.decode(encoded);
          if (decoded is Map) {
            _deletedRelations.add(
              DeletedEventRelation.fromJson(
                Map<String, dynamic>.from(decoded),
              ),
            );
          }
        } catch (e, stackTrace) {
          debugPrint('加载已删除事件关系出错: $e');
          _recordAppError('加载已删除事件关系出错', e, stackTrace);
        }
      }
    }
    _categoriesDocUpdatedAt =
        prefs.getInt(_identityDataKey('categories_doc_updated_at')) ?? 0;

    // 2. 加载目标同步元数据和目标
    final deletedTargetsStr =
        prefs.getString(_identityDataKey('deleted_targets'));
    if (deletedTargetsStr != null) {
      try {
        final decoded = json.decode(deletedTargetsStr);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final timestamp =
                value is num ? value.toInt() : int.tryParse(value.toString());
            if (key is String && timestamp != null && timestamp > 0) {
              _deletedTargets[key] = timestamp;
            }
          });
        }
      } catch (e, stackTrace) {
        _recordAppError('加载目标删除记录出错', e, stackTrace);
      }
    }
    _targetsDocUpdatedAt =
        prefs.getInt(_identityDataKey('targets_doc_updated_at')) ?? 0;

    List<String>? targetList = prefs.getStringList(_identityDataKey('targets'));
    var targetNeedsMigration = false;
    final targetMigrationTimestamp = DateTime.now().millisecondsSinceEpoch;
    if (targetList != null) {
      final parsedTargets = <Target>[];
      for (final str in targetList) {
        try {
          var target = Target.fromJson(json.decode(str));
          if (target.updatedAt <= 0) {
            target = target.copyWith(updatedAt: targetMigrationTimestamp);
            targetNeedsMigration = true;
          }
          parsedTargets.add(target);
        } catch (e, stackTrace) {
          debugPrint("加载目标数据出错: $e");
          _recordAppError('加载目标数据出错', e, stackTrace);
        }
      }
      if (parsedTargets.isNotEmpty || targetList.isEmpty) {
        _targets
          ..clear()
          ..addAll(parsedTargets);
      } else {
        // 全部条目都无法解析：保留内存中已加载的目标，绝不清空。
        _recordAppError(
          '目标数据全部解析失败，已保留原有目标（共 ${targetList.length} 条）',
          StateError('targets 全部解析失败'),
          StackTrace.current,
        );
      }
    }
    if (_targetsDocUpdatedAt <= 0 && _targets.isNotEmpty) {
      _targetsDocUpdatedAt = _targets.fold<int>(
        0,
        (latest, target) =>
            target.updatedAt > latest ? target.updatedAt : latest,
      );
    }
    if (targetNeedsMigration) _targetsDirty = true;

    // 3. 加载时间块
    String? slotsStr = prefs.getString(_identityDataKey('daily_slots'));
    if (slotsStr != null) {
      Map<String, dynamic>? slotsJson;
      try {
        final decoded = json.decode(slotsStr);
        if (decoded is Map) {
          slotsJson = Map<String, dynamic>.from(decoded);
        } else {
          _recordAppError(
            '加载时间块数据出错：顶层结构不是 Map（${decoded.runtimeType}）',
            StateError('daily_slots 顶层结构异常'),
            StackTrace.current,
          );
        }
      } catch (e, stackTrace) {
        debugPrint("加载时间块数据出错: $e");
        _recordAppError('加载时间块数据出错', e, stackTrace);
      }
      // 只有解析成功才清空并写入，避免解析失败后留下半空状态，
      // 被下一次保存把未解析的日期从磁盘抹掉。
      if (slotsJson != null) {
        _dailySlots.clear();
        final migratedDates = _loadDailySlotsFromJson(slotsJson);
        // 历史空标签坏记录已还原为删除状态：标脏这些日期，让下一次保存
        // 落盘为 del:true 墓碑，而非继续保留 l:null。
        if (migratedDates.isNotEmpty) {
          for (final dk in migratedDates) {
            _markSlotsDirty(dk);
          }
          _appLogService.info(
            '加载日程时修复了历史空标签记录：${migratedDates.length} 天（${migratedDates.join(',')}）',
            source: 'schedule_sync',
          );
        }
      }
    }

    // 4. 日程模板
    final templatesStr =
        prefs.getString(_identityDataKey('schedule_templates'));
    if (templatesStr != null) {
      try {
        final decoded = json.decode(templatesStr);
        if (decoded is List) {
          // 先整体解析到临时列表，全部处理完再替换 _templates：
          // 避免解析中途抛异常时 _templates 已被清空、旧模板全部丢失。
          final templates = <ScheduleTemplate>[];
          for (final entry in decoded) {
            if (entry is! Map) continue;
            try {
              templates.add(
                ScheduleTemplate.fromJson(Map<String, dynamic>.from(entry)),
              );
            } catch (e, stackTrace) {
              debugPrint("加载模板数据出错（已跳过单条）: $e");
              _recordAppError('加载模板数据出错', e, stackTrace);
            }
          }
          _templates
            ..clear()
            ..addAll(templates);
        }
      } catch (e, stackTrace) {
        debugPrint("加载模板数据出错: $e");
        _recordAppError('加载模板数据出错', e, stackTrace);
      }
    }

    // 5. 已忽略的 Google 日历导入
    final ignoredStr =
        prefs.getString(_identityDataKey('ignored_calendar_imports'));
    if (ignoredStr != null) {
      try {
        final ignoredJson = json.decode(ignoredStr) as Map<String, dynamic>;
        _ignoredCalendarImports.clear();
        ignoredJson.forEach((dateKey, value) {
          final normalizedKey = _normalizeDateKey(dateKey);
          final existing = _ignoredCalendarImports[normalizedKey];
          final set = existing ?? <String>{};
          set.addAll((value as List<dynamic>).cast<String>());
          _ignoredCalendarImports[normalizedKey] = set;
        });
      } catch (e, stackTrace) {
        debugPrint("加载忽略日历列表出错: $e");
        _recordAppError('加载忽略日历列表出错', e, stackTrace);
      }
    }

    // 6. 待同步日期
    final legacyPending =
        (prefs.getStringList(_identityDataKey('pending_sync_dates')) ?? [])
            .map(_normalizeDateKey)
            .toSet();
    final storedGiteePending = prefs.getStringList(
      _identityDataKey('pending_gitee_sync_dates'),
    );
    final storedGooglePending =
        prefs.getStringList(_identityDataKey('pending_google_sync_dates'));
    final legacyState = PendingSyncState.fromLegacy(
      legacyPending,
      desktop: isDesktopPlatform,
    );
    _pendingSyncState.replace(
      giteeDates:
          (storedGiteePending ?? legacyState.giteeDates).map(_normalizeDateKey),
      googleDates: (storedGooglePending ?? legacyState.googleDates)
          .map(_normalizeDateKey),
    );
    _pendingGiteeOwnerByDate.clear();
    final storedGiteeOwners =
        prefs.getString(_identityDataKey('pending_gitee_sync_owners'));
    if (storedGiteeOwners != null && storedGiteeOwners.trim().isNotEmpty) {
      try {
        final decoded = json.decode(storedGiteeOwners);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final dateKey = _normalizeDateKey(key.toString());
            // 只认仍在待同步队列里的日期；解析不出来的按"归属未知"处理。
            if (!_pendingSyncState.giteeDates.contains(dateKey)) return;
            // 兼容两种编码：单个字符串，或身份集合。
            final codes = value is List
                ? value.map((item) => item?.toString() ?? '')
                : <String>[if (value != null) value.toString()];
            final owners = codes.where((code) => code.isNotEmpty).toSet();
            if (owners.isEmpty) return;
            _pendingGiteeOwnerByDate[dateKey] = owners;
          });
        }
      } catch (e) {
        debugPrint('待同步队列身份归属解析失败（按未知处理）: $e');
      }
    }
    _googleCalendarSyncEnabled = !_supportsGoogleCalendarSync ||
            (_usesMobileIdentityFlow && _identityMode != AppIdentityMode.google)
        ? false
        : (prefs.getBool(AppIdentityService.legacySyncKey) ?? true);
    if (!_usesMobileIdentityFlow) {
      _scheduleUser = DiaryKindX.fromCode(prefs.getString(_scheduleUserKey));
    }

    // 7. 分类展开状态（key 为 Category ID）
    final expandStr =
        prefs.getString(_identityDataKey('category_expand_states'));
    if (expandStr != null) {
      try {
        final expandJson = json.decode(expandStr) as Map<String, dynamic>;
        _categoryExpandStates = expandJson.map(
          (key, value) => MapEntry(key, value as bool),
        );
      } catch (e, stackTrace) {
        debugPrint("加载分类展开状态出错: $e");
        _recordAppError('加载分类展开状态出错', e, stackTrace);
      }
    }

    final previousCategories = List<Category>.from(_categories);
    final normalizedCategories =
        normalizeCategoriesForStorage(previousCategories);
    _categories
      ..clear()
      ..addAll(normalizedCategories.categories);
    final categoryIdRemap = _categoryIdRemapForCanonicalCategories(
      previousCategories,
      _categories,
    );
    final referencesChanged = _remapCategoryReferences(
      categoryIdRemap,
      scheduleRemoteSync: false,
    );
    if (normalizedCategories.changed || referencesChanged) {
      _categoriesDirty = true;
    }
    if (_ensureTempCategory()) {
      _categoriesDirty = true;
    }
    if (_partitionArchivedLast()) {
      _categoriesDirty = true;
    }
    _invalidateLabelCategoryIdCache();
    _migrateToCategoryIds();
    if (_removeDeletedRelationsForLiveLabels()) {
      _categoriesDirty = true;
    }
    // 身份切换（含失败回滚）与备份恢复都会整体换掉 _dailySlots，而小组件的
    // prefs 是全局的：这里不重绘，小组件会继续显示上一个身份的一天。
    await _refreshHomeWidget();
  }

  /// 移动子分类到另一个分类
  void moveSubCategory(
      String fromCategoryId, String toCategoryId, String subName) {
    if (!_allowScheduleMutation()) return;
    // 1. 更新分类结构
    final fromIndex = _categories.indexWhere((c) => c.id == fromCategoryId);
    final toIndex = _categories.indexWhere((c) => c.id == toCategoryId);
    if (fromIndex == -1 || toIndex == -1) return;

    final fromCat = _categories[fromIndex];
    final toCat = _categories[toIndex];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _categories[fromIndex] = fromCat.copyWith(
      subCategories: fromCat.subCategories.where((s) => s != subName).toList(),
      updatedAt: nowMs,
    );
    _categories[toIndex] = toCat.copyWith(
      subCategories: [...toCat.subCategories, subName],
      updatedAt: nowMs,
    );
    _removeDeletedRelationsForEvent(subName,
        categoryId: toCategoryId, isParentEvent: false);

    // 2. 更新所有相关时间块的 categoryId
    _dailySlots.forEach((_, daySlots) {
      for (final slot in daySlots) {
        if (slot.categoryId == fromCategoryId && slot.label == subName) {
          slot.categoryId = toCategoryId;
        }
      }
    });

    // 3. 更新目标的 categoryId（如果关联了这个子分类）
    var targetsChanged = false;
    for (int i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      if (target.categoryId == fromCategoryId && target.name == subName) {
        _targets[i] = target.copyWith(
          categoryId: toCategoryId,
          updatedAt: nowMs,
        );
        targetsChanged = true;
      }
    }

    // 4. 通知 UI 刷新
    _markCategoriesChanged();
    _markCategoriesGiteePending();
    if (targetsChanged) {
      _targetsDocUpdatedAt = nowMs;
      _targetsDirty = true;
      _markTargetsGiteePending();
    }
    _markAllSlotsDirty();
    _invalidateLabelCategoryIdCache();
    _targetStatsCache.invalidate();
    _saveData();
    notifyListeners();
  }

  void reorderCategories(int oldIndex, int newIndex) {
    if (!_allowScheduleMutation()) return;
    // 只允许在未归档前缀内换位；归档区固定排在末尾，不参与排序。
    final activeCount =
        _categories.where((category) => !category.archived).length;
    if (oldIndex < 0 || oldIndex >= activeCount) return;
    final target = newIndex.clamp(0, activeCount - 1);
    final Category item = _categories.removeAt(oldIndex);
    _categories.insert(target, item);

    // 排序不改变分类自身时间戳，但需更新文档时间戳以传播顺序
    _categoriesDocUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    _markCategoriesChanged(); // 标记分类为脏
    _markCategoriesGiteePending();
    notifyListeners();
    _saveData();
  }

  /// 归档/恢复一个父事件。
  ///
  /// 归档只改分类标记：子事件跟随父事件一起从首页收起，但分类仍留在
  /// [_categories] 里参与归属解析和统计，所以历史记录不会落进「临时」。
  /// 不写删除墓碑、不删删除关系、不联动打卡目标。
  bool setCategoryArchived(String categoryId, bool archived) {
    if (!_allowScheduleMutation()) return false;
    final index =
        _categories.indexWhere((category) => category.id == categoryId);
    if (index < 0) return false;
    final category = _categories[index];
    if (isReservedCategoryLabel(category.name)) return false;
    if (category.archived == archived) return true;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final updated = category.copyWith(archived: archived, updatedAt: nowMs);
    _categories.removeAt(index);
    if (archived) {
      _categories.add(updated);
    } else {
      final firstArchived =
          _categories.indexWhere((category) => category.archived);
      _categories.insert(
        firstArchived < 0 ? _categories.length : firstArchived,
        updated,
      );
    }

    _markCategoriesChanged();
    _markCategoriesGiteePending();
    _invalidateLabelCategoryIdCache();
    _saveData();
    notifyListeners();
    return true;
  }

  /// 删除分类并返回撤销快照：被阻塞、索引无效或保留分类时返回 null，
  /// 供 UI 判断要不要给删除反馈，并在提示条撤销时恢复。
  DeletedCategorySnapshot? deleteCategory(int index) {
    if (!_allowScheduleMutation()) return null;
    if (index < 0 || index >= _categories.length) return null;
    final category = _categories[index];
    if (isReservedCategoryLabel(category.name)) {
      return null;
    }
    final categoryId = category.id;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 删除分类会把这些关系覆盖成新的 deletedAt，先记下原样，撤销时放回。
    final previousDeletedRelations = _deletedRelations
        .where((relation) => relation.categoryId == categoryId)
        .toList();

    _upsertDeletedRelation(
      categoryId: categoryId,
      parentName: category.name,
      eventName: category.name,
      isParentEvent: true,
      deletedAt: nowMs,
    );
    for (final sub in {
      ...category.subCategories,
      ...category.hiddenSubCategories,
    }) {
      _upsertDeletedRelation(
        categoryId: categoryId,
        parentName: category.name,
        eventName: sub,
        isParentEvent: false,
        deletedAt: nowMs,
      );
    }

    // 写入带时间戳的删除墓碑，防止另一端已同步的分支复活
    _deletedCategories[categoryId] = nowMs;
    _categories.removeAt(index);
    _markCategoriesChanged();
    _markCategoriesGiteePending();
    _invalidateLabelCategoryIdCache();

    // 保留历史槽位的 categoryId 作为删除关系匹配依据；分类本身已从
    // _categories 移除，findCategoryById 仍会返回 null，不影响现有显示。

    // Remove targets referencing this category and keep tombstones so another
    // device cannot resurrect the cascade-deleted targets.
    final removedTargets = <DeletedTargetSnapshot>[];
    for (var i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      if (target.categoryId != categoryId) continue;
      removedTargets
          .add(DeletedTargetSnapshot(target: target, previousIndex: i));
      _deletedTargets[target.id] = nowMs;
    }
    _targets.removeWhere((target) => target.categoryId == categoryId);
    if (removedTargets.isNotEmpty) {
      _targetsDocUpdatedAt = nowMs;
      _targetsDirty = true;
      _markTargetsGiteePending();
    }

    notifyListeners();
    _saveData();
    _invalidateTargetStats();
    return DeletedCategorySnapshot(
      category: category,
      previousIndex: index,
      cascadeDeletedTargets: removedTargets,
      previousDeletedRelations: previousDeletedRelations,
    );
  }

  /// 恢复刚删除的分类及其级联删除的目标（提示条撤销专用）。
  ///
  /// 恢复思路与目标撤销一致：分类与目标以「updatedAt 提到当前时间」放回，
  /// 与远端文档合并时胜过旧墓碑（墓碑时间戳严格大于 updatedAt 才判删除）。
  /// 同 id 分类已被重建时拒绝，返回 false 表示撤销已失效。
  bool undoDeleteCategory(DeletedCategorySnapshot snapshot) {
    if (!_allowScheduleMutation()) return false;
    final category = snapshot.category;
    if (_categories.any((c) => c.id == category.id)) return false;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    _deletedCategories.remove(category.id);
    for (final deleted in snapshot.cascadeDeletedTargets) {
      final target = deleted.target;
      // 用户可能已经重建了同 id 目标，跳过即可，不覆盖新数据。
      if (_targets.any((t) => t.id == target.id)) continue;
      _deletedTargets.remove(target.id);
      // 按删除前的位置放回；快照按原顺序遍历，逐个插入即可还原相对顺序。
      final index = deleted.previousIndex.clamp(0, _targets.length);
      _targets.insert(index, target.copyWith(updatedAt: nowMs));
    }
    if (snapshot.cascadeDeletedTargets.isNotEmpty) {
      _targetsDocUpdatedAt = nowMs;
      _targetsDirty = true;
      _markTargetsGiteePending();
    }

    // 清掉删除时写入的 DeletedEventRelation，再把删除前就存在的关系放回：
    // 统计口径回到「存活分类」，而之前单独删过的子事件仍然是删除状态。
    _deletedRelations
        .removeWhere((relation) => relation.categoryId == category.id);
    _deletedRelations.addAll(snapshot.previousDeletedRelations);

    final index = snapshot.previousIndex.clamp(0, _categories.length);
    _categories.insert(index, category.copyWith(updatedAt: nowMs));
    _markCategoriesChanged();
    _markCategoriesGiteePending();
    _invalidateLabelCategoryIdCache();
    _saveData();
    notifyListeners();
    _invalidateTargetStats();
    return true;
  }

  void addTarget(Target target, {int? index}) {
    if (!_allowScheduleMutation()) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stampedTarget = target.copyWith(updatedAt: nowMs);
    _deletedTargets.remove(stampedTarget.id);
    if (index == null) {
      _targets.add(stampedTarget);
    } else {
      _targets.insert(index.clamp(0, _targets.length), stampedTarget);
    }
    _targetsDocUpdatedAt = nowMs;
    _targetsDirty = true;
    _markTargetsGiteePending();
    _saveData();
    notifyListeners();
    _invalidateTargetStats(); // 目标统计缓存整体失效
  }

  /// 更新目标并等待本地保存完成。
  ///
  /// 保存失败时回滚内存中的目标，调用方可以据此决定是否关闭编辑页。
  Future<bool> updateTarget(Target newTarget) async {
    if (!_allowScheduleMutation()) return false;
    final index = _targets.indexWhere((t) => t.id == newTarget.id);
    if (index == -1) return false;

    final previousTarget = _targets[index];
    final hadDeletedTombstone = _deletedTargets.containsKey(newTarget.id);
    final previousDeletedAt = _deletedTargets[newTarget.id];
    final previousDocumentUpdatedAt = _targetsDocUpdatedAt;
    final previousTargetsDirty = _targetsDirty;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    _targets[index] = newTarget.copyWith(updatedAt: nowMs);
    _deletedTargets.remove(newTarget.id);
    _targetsDocUpdatedAt = nowMs;
    _targetsDirty = true;

    bool saved;
    try {
      saved = await _saveData();
    } catch (e, stackTrace) {
      _recordAppError('目标更新保存失败', e, stackTrace);
      saved = false;
    }
    if (!saved) {
      _targets[index] = previousTarget;
      if (hadDeletedTombstone) {
        _deletedTargets[newTarget.id] = previousDeletedAt!;
      } else {
        _deletedTargets.remove(newTarget.id);
      }
      _targetsDocUpdatedAt = previousDocumentUpdatedAt;
      _targetsDirty = previousTargetsDirty;
      return false;
    }

    _markTargetsGiteePending();
    notifyListeners();
    _invalidateTargetStats(); // 目标统计缓存整体失效
    return true;
  }

  /// 删除目标并返回撤销快照（含删除前的位置）：被阻塞或找不到时返回
  /// null，供 UI 判断要不要给删除反馈，并在提示条撤销时原位恢复。
  DeletedTargetSnapshot? deleteTarget(Target target) {
    if (!_allowScheduleMutation()) return null;
    final index = _targets.indexWhere((item) => item.id == target.id);
    if (index == -1) return null;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _targets.removeAt(index);
    _deletedTargets[target.id] = nowMs;
    _targetsDocUpdatedAt = nowMs;
    _targetsDirty = true;
    _markTargetsGiteePending();
    _saveData();
    notifyListeners();
    _invalidateTargetStats(); // 目标统计缓存整体失效
    return DeletedTargetSnapshot(target: target, previousIndex: index);
  }

  /// 恢复刚删除的目标（提示条撤销专用）。
  ///
  /// 复用 [addTarget]：它已内置「移除墓碑 + updatedAt 提到当前时间」，
  /// 恢复后的目标在与远端文档合并时能胜过旧墓碑
  /// （墓碑时间戳严格大于 updatedAt 才判删除，见 target_document_merge）。
  /// 有 [previousIndex] 时按删除前的位置放回，目标顺序由用户手工拖出来，
  /// 撤消失败回到末尾等于打乱用户的排序。
  /// 同 id 已存在时拒绝，返回 false 表示撤销已失效。
  bool undoDeleteTarget(Target target, {int? previousIndex}) {
    if (!_allowScheduleMutation()) return false;
    if (_targets.any((t) => t.id == target.id)) return false;
    addTarget(target, index: previousIndex);
    return true;
  }

  void reorderTargets(int oldIndex, int newIndex) {
    if (!_allowScheduleMutation()) return;
    final Target item = _targets.removeAt(oldIndex);
    _targets.insert(newIndex, item);
    _targetsDocUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    _targetsDirty = true; // 标记目标为脏
    _markTargetsGiteePending();
    _saveData();
    notifyListeners();
  }

  /// 时长以小时计，次数按连续的匹配时间块计；缓存随日期编辑失效。
  double getTargetValueOnDate(Target target, DateTime date) {
    final key = _getDateKey(date);
    final cached = _targetStatsCache.getCachedCount(target.id, key);
    if (cached != null) return cached;
    final slots = _dailySlots[key] ?? const <TimeSlot>[];
    var value = 0.0;
    var inBlock = false;
    for (final slot in slots) {
      final matches = slotMatchesTarget(slot, target);
      if (target.type == TargetType.frequency) {
        if (matches && !inBlock) value++;
        inBlock = matches;
      } else if (matches) {
        value += 10;
      }
    }
    if (target.type != TargetType.frequency) value /= 60;
    _targetStatsCache.cacheCount(target.id, key, value);
    return value;
  }

  int? getTargetFirstMinute(Target target, DateTime date) {
    final slots = _dailySlots[_getDateKey(date)] ?? const <TimeSlot>[];
    final start =
        target.startTime.isNotEmpty ? _parseTime(target.startTime) : 0;
    final end = target.endTime.isNotEmpty ? _parseTime(target.endTime) : 1440;
    int? first;
    for (final slot in slots) {
      final minute = slot.hour * 60 + slot.minute10 * 10;
      if (slotMatchesTarget(slot, target) &&
          minute >= start &&
          minute < end &&
          (first == null || minute < first)) {
        first = minute;
      }
    }
    return first;
  }

  /// 时间点使用有效区间内的首次记录，兼容旧版少于/超过条件。
  TimePointStatus getTimePointStatus(Target target, DateTime date) {
    final key = _getDateKey(date);
    final cached = _targetStatsCache.getCachedTimePointStatus(target.id, key);
    if (cached != null) return cached;
    final first = getTargetFirstMinute(target, date);
    var status = TimePointStatus.notDone;
    if (first != null) {
      final goal = _parseTime(target.targetTime);
      final before =
          target.compareType.contains('前') || target.compareType.contains('少');
      final matches = before ? first <= goal : first >= goal;
      status = matches ? TimePointStatus.onTime : TimePointStatus.late;
    }
    _targetStatsCache.cacheTimePointStatus(target.id, key, status);
    return status;
  }

  TargetProgress _targetProgressForPeriod(
    Target target,
    TargetPeriodRange period,
    DateTime now,
  ) {
    if (target.type == TargetType.timePoint) {
      final first = getTargetFirstMinute(target, period.start);
      return TargetProgressCalculator.evaluate(
        target: target,
        period: period,
        now: now,
        value:
            getTimePointStatus(target, period.start) == TimePointStatus.onTime
                ? 1
                : 0,
        hasRecords: first != null,
        firstMinute: first,
      );
    }
    var value = 0.0;
    if (period.isValid) {
      for (var date = period.start;
          date.isBefore(period.end);
          date = TargetProgressCalculator.nextDay(date)) {
        value += getTargetValueOnDate(target, date);
      }
    }
    return TargetProgressCalculator.evaluate(
      target: target,
      period: period,
      now: now,
      value: value,
      hasRecords: value > 0,
    );
  }

  /// 卡片与日期明细共用完整周期的进度。
  TargetProgress getTargetProgress(Target target,
      {DateTime? date, DateTime? now}) {
    final clock = now ?? DateTime.now();
    return _targetProgressForPeriod(
      target,
      TargetProgressCalculator.periodFor(target, date ?? clock),
      clock,
    );
  }

  /// 多日目标的日期格只显示当天记录；每日目标才显示当天的达标状态。
  TargetProgress getTargetDayProgress(Target target, DateTime date,
      {DateTime? now}) {
    final clock = now ?? DateTime.now();
    final period = TargetProgressCalculator.periodFor(target, date);
    if (period.isDaily || target.type == TargetType.timePoint) {
      if (!period.contains(TargetProgressCalculator.day(date))) {
        return TargetProgress(
            target: target,
            period: period,
            value: 0,
            goal: target.type == TargetType.duration
                ? target.durationHours
                : target.frequencyCount.toDouble(),
            hasRecords: false,
            status: TargetProgressStatus.outsidePeriod);
      }
      return _targetProgressForPeriod(target, period, clock);
    }
    final inside = period.contains(TargetProgressCalculator.day(date));
    final value = inside ? getTargetValueOnDate(target, date) : 0.0;
    return TargetProgress(
      target: target,
      period: period,
      value: value,
      goal: target.type == TargetType.duration
          ? target.durationHours
          : target.frequencyCount.toDouble(),
      hasRecords: value > 0,
      recordOnly: true,
      status: !period.isValid
          ? TargetProgressStatus.invalid
          : !inside
              ? TargetProgressStatus.outsidePeriod
              : value > 0
                  ? TargetProgressStatus.inProgress
                  : TargetProgressStatus.notRecorded,
    );
  }

  /// 已记录周期中的达标率；等于/少于目标只统计已经结束的周期。
  double getTargetAchievementRate(Target target, DateTime start, DateTime end,
      {DateTime? now}) {
    final clock = now ?? DateTime.now();
    var recorded = 0;
    var achieved = 0;
    for (final period
        in TargetProgressCalculator.periodsInRange(target, start, end)) {
      // 历史图按周期结束日归属月份，避免同一周/年被重复计入多个柱。
      final last =
          DateTime(period.end.year, period.end.month, period.end.day - 1);
      if (last.isBefore(start) ||
          !last.isBefore(end) ||
          period.start.isAfter(clock)) {
        continue;
      }
      if (target.type != TargetType.timePoint &&
          (target.compareType == '少于' || target.compareType == '等于') &&
          !period.isFinishedAt(clock)) {
        continue;
      }
      final progress = _targetProgressForPeriod(target, period, clock);
      if (!progress.hasRecords) continue;
      recorded++;
      if (progress.isAchieved) achieved++;
    }
    return recorded > 0 ? achieved / recorded : 0;
  }

  int getTargetPersistenceDays(Target target) {
    var count = 0;
    for (final key in _dailySlots.keys) {
      final date = _parseDateKey(key);
      if (date == null) continue;
      final progress = getTargetDayProgress(target, date);
      if (progress.recordOnly ? progress.hasRecords : progress.isAchieved) {
        count++;
      }
    }
    return count;
  }

  // 获取目标的历史记录，合并连续时间块
  Map<String, List<String>> getTargetHistory(Target target) {
    Map<String, List<String>> history = {};

    // 1. 找出所有包含该目标记录的日期
    List<String> validDates = _dailySlots.keys.where((dateKey) {
      return _dailySlots[dateKey]!.any((s) => slotMatchesTarget(s, target));
    }).toList();

    // 2. 按日期倒序排列 (最新的在前面)
    validDates.sort((a, b) {
      DateTime? dA = _parseDateKey(a);
      DateTime? dB = _parseDateKey(b);
      if (dA == null || dB == null) return 0;
      return dB.compareTo(dA);
    });

    // 3. 生成时间段字符串
    for (String dateKey in validDates) {
      List<TimeSlot>? daySlots = _dailySlots[dateKey];
      if (daySlots == null) continue;

      List<String> ranges = [];
      int? startIdx;
      int? endIdx;

      for (int i = 0; i < daySlots.length; i++) {
        bool isTarget = slotMatchesTarget(daySlots[i], target);
        if (isTarget) {
          startIdx ??= i;
          endIdx = i;
        } else {
          if (startIdx != null) {
            ranges.add(_formatRange(startIdx, endIdx!));
            startIdx = null;
            endIdx = null;
          }
        }
      }
      // 处理一天结束时的最后一段
      if (startIdx != null) {
        ranges.add(_formatRange(startIdx, endIdx!));
      }

      if (ranges.isNotEmpty) {
        DateTime? date = _parseDateKey(dateKey);
        if (date != null) {
          String formattedDate =
              "${date.year}.${date.month.toString().padLeft(2, '0')}.${date.day.toString().padLeft(2, '0')}";
          history[formattedDate] = ranges;
        }
      }
    }
    return history;
  }

  DateTime? _parseDateKey(String dateKey) {
    try {
      final parts = dateKey.split('-');
      if (parts.length != 3) return null;
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (year == null || month == null || day == null) return null;
      return DateTime(year, month, day);
    } catch (_) {
      return null;
    }
  }

  String _formatRange(int startIdx, int endIdx) {
    int startH = startIdx ~/ 6;
    int startM = (startIdx % 6) * 10;
    // endIdx 是闭区间，结束时间是 endIdx + 1 个格子的开始时间
    int endTotalIdx = endIdx + 1;
    int endH = endTotalIdx ~/ 6;
    int endM = (endTotalIdx % 6) * 10;

    String startStr =
        "${startH.toString().padLeft(2, '0')}:${startM.toString().padLeft(2, '0')}";
    String endStr =
        "${endH.toString().padLeft(2, '0')}:${endM.toString().padLeft(2, '0')}";
    // 特殊处理 24:00
    if (endH == 24 && endM == 0) endStr = "24:00";

    return "$startStr~$endStr";
  }

  int _parseTime(String time) {
    if (time.isEmpty) return 0;
    try {
      final parts = time.split(':');
      return int.parse(parts[0]) * 60 + int.parse(parts[1]);
    } catch (_) {
      return 0;
    }
  }

  // 兼容旧调用方，所有端的数值与状态统一走相同周期解析。
  double calculateTargetProgress(Target target) =>
      getTargetProgress(target).value;

  // 日期统计忽略时分秒，并按自然日推进，避免跨日不足 24 小时或夏令时漏天。
  Iterable<String> _statisticsDateKeys(DateTime start, DateTime end) sync* {
    var date = DateTime(start.year, start.month, start.day);
    final lastDay = DateTime(end.year, end.month, end.day);
    while (!date.isAfter(lastDay)) {
      yield _getDateKey(date);
      date = DateTime(date.year, date.month, date.day + 1);
    }
  }

  void _addDayStatistics(String dateKey, Map<String, double> stats) {
    for (final slot in _dailySlots[dateKey] ?? const <TimeSlot>[]) {
      if (slot.recorded && slot.label != null) {
        // 每个格子代表 1/6 小时 (10 分钟)。
        stats[slot.label!] = (stats[slot.label!] ?? 0) + (1 / 6);
      }
    }
  }

  /// 按日期升序返回每日总时长与不同事件数，供趋势图复用独立缓存。
  List<DailyStatistics> getDailyStatistics(DateTime start, DateTime end) {
    final cacheKey = '${_getDateKey(start)}_${_getDateKey(end)}';
    if (_dailyStatsCacheKey == cacheKey && _dailyStatsCache != null) {
      return _dailyStatsCache!;
    }
    final daily = <DailyStatistics>[];
    for (final key in _statisticsDateKeys(start, end)) {
      final stats = <String, double>{};
      _addDayStatistics(key, stats);
      daily.add((
        hours: stats.values.fold(0.0, (sum, hours) => sum + hours),
        count: stats.length,
      ));
    }
    _dailyStatsCacheKey = cacheKey;
    return _dailyStatsCache = List<DailyStatistics>.unmodifiable(daily);
  }

  /// 最早有「已记录且带事件名」槽位的自然日；没有任何记录时返回 null。
  ///
  /// 「总览」统计用它做区间起点，避免把某个年份写死成全部历史。
  /// 口径与 [_addDayStatistics] 一致：删除墓碑（recorded=false）和空白天不算。
  DateTime? get earliestRecordedDay => earliestRecordedDayOf(_dailySlots);

  @visibleForTesting
  static DateTime? earliestRecordedDayOf(
    Map<String, List<TimeSlot>> dailySlots,
  ) {
    DateTime? earliest;
    for (final entry in dailySlots.entries) {
      var hasRecord = false;
      for (final slot in entry.value) {
        if (slot.recorded && slot.label != null) {
          hasRecord = true;
          break;
        }
      }
      if (!hasRecord) continue;
      final day = _dayFromDateKey(entry.key);
      if (day == null) continue;
      if (earliest == null || day.isBefore(earliest)) earliest = day;
    }
    return earliest;
  }

  /// 解析 yyyy-M-d / yyyy-MM-dd 形式的日期键，坏键返回 null。
  static DateTime? _dayFromDateKey(String key) {
    final parts = _normalizeDateKey(key).split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }

  Map<String, double> getStatistics(DateTime start, DateTime end) {
    final cacheKey = '${_getDateKey(start)}_${_getDateKey(end)}';
    if (_statsCacheKey == cacheKey && _statsCache != null) {
      // 返回不可变包装，防止调用方修改污染缓存
      return Map.unmodifiable(_statsCache!);
    }

    Map<String, double> stats = {};

    for (final key in _statisticsDateKeys(start, end)) {
      _addDayStatistics(key, stats);
    }

    _statsCacheKey = cacheKey;
    _statsCache = stats;
    return Map.unmodifiable(stats);
  }

  _EventAttributionIndex _eventAttributionIndex() =>
      _EventAttributionIndex(_categories, _effectiveDeletedRelations());

  Map<_EventStatisticsKey, double> _eventStatisticsForDays(
      Iterable<String> dateKeys) {
    final stats = <_EventStatisticsKey, double>{};
    for (final dateKey in dateKeys) {
      for (final slot in _dailySlots[dateKey] ?? const <TimeSlot>[]) {
        if (!slot.recorded || slot.label == null) continue;
        final key = (label: slot.label!, categoryId: slot.categoryId);
        stats[key] = (stats[key] ?? 0) + 1 / 6;
      }
    }
    return stats;
  }

  Map<_EventStatisticsKey, double> _eventStatistics(
      DateTime start, DateTime end) {
    final key = '${_getDateKey(start)}_${_getDateKey(end)}';
    if (_eventStatsCacheKey == key && _eventStatsCache != null) {
      return _eventStatsCache!;
    }
    _eventStatsCacheKey = key;
    return _eventStatsCache =
        _eventStatisticsForDays(_statisticsDateKeys(start, end));
  }

  /// 获取按父事件汇总的统计（每个父事件包含自己的时间 + 所有子事件的时间）。
  /// [includeDeleted] 为 false 时完全排除已删除事件。
  Map<String, double> getParentStatistics(DateTime start, DateTime end,
      {bool includeDeleted = true}) {
    final stats = <String, double>{};
    final index = _eventAttributionIndex();
    for (final entry in _eventStatistics(start, end).entries) {
      final attribution = index.resolve(entry.key.label, entry.key.categoryId);
      if (!includeDeleted && attribution.deleted != null) continue;
      final name = attribution.category?.name ??
          (attribution.deleted == null
              ? temporaryCategoryName
              : deletedCategoryName);
      stats[name] = (stats[name] ?? 0) + entry.value;
    }
    return stats;
  }

  /// 收集日期范围内不属于任何分类（父事件/子事件/隐藏子事件）的历史标签，
  /// 即统计视图中应归入"临时"聚合项的临时事件名。
  ///
  /// 不传日期范围时保留全部历史的行为，供临时事件详情使用。
  Set<String> getTemporaryLabels([DateTime? start, DateTime? end]) {
    final index = _eventAttributionIndex();
    final stats = start == null || end == null
        ? _eventStatisticsForDays(_dailySlots.keys)
        : _eventStatistics(start, end);
    final temps = <String>{};
    for (final key in stats.keys) {
      final attribution = index.resolve(key.label, key.categoryId);
      if (attribution.category == null && attribution.deleted == null) {
        temps.add(key.label);
      }
    }
    return temps;
  }

  /// 获取“全部事件”统计：当前有归属的事件保持独立，无归属历史标签合并为“临时”。
  /// [groupDeleted] 为 true 时将有效已删除事件合并为“已删除”。
  /// [includeDeleted] 为 false 时完全排除已删除事件。
  Map<String, double> getStatisticsWithTemporaryGrouped(
      DateTime start, DateTime end,
      {bool groupDeleted = true, bool includeDeleted = true}) {
    final stats = <String, double>{};
    final index = _eventAttributionIndex();
    for (final entry in _eventStatistics(start, end).entries) {
      final attribution = index.resolve(entry.key.label, entry.key.categoryId);
      if (!includeDeleted && attribution.deleted != null) continue;
      final name = attribution.deleted != null && groupDeleted
          ? deletedCategoryName
          : attribution.category == null && attribution.deleted == null
              ? temporaryCategoryName
              : entry.key.label;
      stats[name] = (stats[name] ?? 0) + entry.value;
    }
    return stats;
  }

  /// 统计每个事件在日期范围内出现的连续块次数（用于词云权重）
  Map<String, int> getEventOccurrenceCounts(DateTime start, DateTime end) {
    final cacheKey = '_occ_${_getDateKey(start)}_${_getDateKey(end)}';
    if (_occurrenceCacheKey == cacheKey && _occurrenceCache != null) {
      // 返回不可变包装，防止调用方修改污染缓存
      return Map.unmodifiable(_occurrenceCache!);
    }

    final counts = <String, int>{};

    for (final key in _statisticsDateKeys(start, end)) {
      final daySlots = _dailySlots[key];
      if (daySlots == null || daySlots.isEmpty) continue;

      var j = 0;
      while (j < daySlots.length) {
        final slot = daySlots[j];
        if (!(slot.recorded && slot.label != null && slot.label!.isNotEmpty)) {
          j++;
          continue;
        }

        final label = slot.label!;
        counts[label] = (counts[label] ?? 0) + 1;

        // 跳过同一连续块
        j++;
        while (j < daySlots.length &&
            daySlots[j].recorded &&
            daySlots[j].label == label) {
          j++;
        }
      }
    }

    _occurrenceCacheKey = cacheKey;
    _occurrenceCache = counts;
    return Map.unmodifiable(counts);
  }

  Map<String, List<EventHistoryItem>> getEventHistory(
      String eventName, int tabIndex,
      {bool groupDeleted = true, bool includeDeleted = true}) {
    final history = <String, List<EventHistoryItem>>{};

    // 确定起始日期
    DateTime now = DateTime.now();
    DateTime start;
    if (tabIndex == 0) {
      start = DateTime(now.year, now.month, now.day);
    } else if (tabIndex == 1) {
      start = now.subtract(const Duration(days: 7));
    } else if (tabIndex == 2) {
      // 近一月：取上个月的同一天；若该日在上个月不存在（如 3/31 → 2 月
      // 只有 28/29 天），则取上个月最后一天，避免 DateTime 归一化把窗口错位
      final lastMonthLastDay = DateTime(now.year, now.month, 0); // 上个月最后一天
      start = now.day <= lastMonthLastDay.day
          ? DateTime(now.year, now.month - 1, now.day)
          : lastMonthLastDay;
    } else {
      // 全部历史：从最早有数据的日期开始
      if (_dailySlots.isEmpty) {
        start = now;
      } else {
        final keys = _dailySlots.keys.toList()..sort();
        final first = keys.first.split('-');
        final y = int.tryParse(first[0]) ?? now.year;
        final m = int.tryParse(first.length > 1 ? first[1] : '') ?? 1;
        final d = int.tryParse(first.length > 2 ? first[2] : '') ?? 1;
        start = DateTime(y, m, d);
      }
    }

    final index = _eventAttributionIndex();
    final deletedOnly = isDeletedEventName(eventName);
    final eventHasLiveLabel = _liveCategoryLabels().contains(eventName);
    Category? parentCategory;
    for (final category in _categories) {
      if (category.name == eventName &&
          category.name != temporaryCategoryName) {
        parentCategory = category;
        break;
      }
    }
    bool matches(TimeSlot slot) {
      final label = slot.label;
      if (!slot.recorded || label == null) return false;
      final attribution = index.resolve(label, slot.categoryId);
      if (eventName == temporaryCategoryName) {
        return attribution.category == null && attribution.deleted == null;
      }
      if (eventName == deletedCategoryName) {
        return attribution.deleted != null;
      }
      if (parentCategory != null) {
        return attribution.category?.id == parentCategory.id;
      }
      if (label != eventName) return false;
      if (deletedOnly) return attribution.deleted != null;
      if (attribution.category != null) return true;
      if (attribution.deleted != null) return includeDeleted && !groupDeleted;
      return !eventHasLiveLabel;
    }

    // 遍历日期
    for (int i = 0; i <= now.difference(start).inDays; i++) {
      DateTime date = now.subtract(Duration(days: i));
      String dateKey = _getDateKey(date);

      if (_dailySlots.containsKey(dateKey)) {
        List<TimeSlot> daySlots = _dailySlots[dateKey]!;
        final ranges = <EventHistoryItem>[];

        int j = 0;
        while (j < daySlots.length) {
          if (matches(daySlots[j])) {
            final blockLabel = daySlots[j].label!;
            final blockCategoryId = daySlots[j].categoryId;
            int startIdx = j;
            while (j < daySlots.length &&
                matches(daySlots[j]) &&
                daySlots[j].label == blockLabel &&
                daySlots[j].categoryId == blockCategoryId) {
              j++;
            }
            // 转换索引为时间字符串，例如 "08:00 - 08:30"
            String startT =
                "${(startIdx ~/ 6).toString().padLeft(2, '0')}:${(startIdx % 6 * 10).toString().padLeft(2, '0')}";
            String endT =
                "${(j ~/ 6).toString().padLeft(2, '0')}:${(j % 6 * 10).toString().padLeft(2, '0')}";
            final relation = index.resolve(blockLabel, blockCategoryId).deleted;
            ranges.add((
              range: "$startT - $endT",
              label: blockLabel,
              parentName: relation == null
                  ? null
                  : _deletedRelationParentName(relation),
              isParentEvent: relation?.isParentEvent ?? false,
            ));
          } else {
            j++;
          }
        }

        if (ranges.isNotEmpty) {
          history["${date.month}月${date.day}日"] = ranges;
        }
      }
    }
    return history;
  }

  Category? findCategoryById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final cat in _categories) {
      if (cat.id == id) return cat;
    }
    return null;
  }

  /// 可搜索的事件名称：分类、子分类及历史记录中出现过的 label
  List<String> getSearchableLabels() {
    final labels = <String>{};
    for (final cat in _categories) {
      labels.add(cat.name);
      labels.addAll(cat.subCategories);
    }
    for (final daySlots in _dailySlots.values) {
      for (final slot in daySlots) {
        if (slot.recorded && slot.label != null && slot.label!.isNotEmpty) {
          labels.add(slot.label!);
        }
      }
    }
    final list = labels.toList()..sort();
    return list;
  }

  bool _slotMatchesSearchQuery(TimeSlot slot, String queryLower) {
    if (!slot.recorded || slot.label == null) return false;
    if (slot.label!.toLowerCase().contains(queryLower)) return true;
    final cat = findCategoryById(slot.categoryId);
    if (cat != null && cat.name.toLowerCase().contains(queryLower)) {
      return true;
    }
    return false;
  }

  /// 按关键词搜索历史记录，结果按日期倒序
  List<SearchRecordGroup> searchRecords(
    String query, {
    DateTime? startDate,
    DateTime? endDate,
  }) {
    final queryLower = query.trim().toLowerCase();
    if (queryLower.isEmpty) return [];

    final now = DateTime.now();
    final endDay = endDate != null
        ? DateTime(endDate.year, endDate.month, endDate.day)
        : DateTime(now.year, now.month, now.day);
    final startDay = startDate != null
        ? DateTime(startDate.year, startDate.month, startDate.day)
        : DateTime(2020);

    final startKey = _getDateKey(startDay);
    final endKey = _getDateKey(endDay);

    // 只遍历范围内有记录的日期，避免对每一天（含大量空日期）逐日扫描
    final keys = _dailySlots.keys
        .where((k) => k.compareTo(startKey) >= 0 && k.compareTo(endKey) <= 0)
        .toList()
      ..sort((a, b) => b.compareTo(a)); // 按日期倒序

    final groups = <SearchRecordGroup>[];
    for (final dateKey in keys) {
      final daySlots = _dailySlots[dateKey];
      if (daySlots == null) continue;
      final entries = <SearchRecordEntry>[];
      int i = 0;
      while (i < daySlots.length) {
        if (!_slotMatchesSearchQuery(daySlots[i], queryLower)) {
          i++;
          continue;
        }
        final label = daySlots[i].label!;
        final color = daySlots[i].color;
        final startIdx = i;
        // 连续块内 label 相同且首槽已匹配，无需对每个槽位重复匹配查询
        while (i < daySlots.length &&
            daySlots[i].recorded &&
            daySlots[i].label == label) {
          i++;
        }
        entries.add(SearchRecordEntry(
          label: label,
          timeRange: _formatRange(startIdx, i - 1),
          color: color,
          durationMinutes: (i - startIdx) * 10,
        ));
      }
      if (entries.isNotEmpty) {
        groups.add(SearchRecordGroup(
          date: DateTime.parse(dateKey),
          entries: entries,
        ));
      }
    }
    return groups;
  }
}

/// 在后台 isolate 中执行全量时间块 JSON 编码（compute 回调必须是顶层函数）
String _encodeSlotsJson(Map<String, dynamic> slotsJson) =>
    json.encode(slotsJson);
