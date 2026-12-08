import 'dart:convert';
import 'dart:ui' show Color;

import '../models/backup_models.dart';
import '../models/category.dart';
import '../models/category_labels.dart';
import '../models/deleted_event_relation.dart';
import '../models/parsed_backup.dart';
import '../models/pending_sync_state.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import '../models/time_slot.dart';
import 'backup_codec.dart';
import 'category_document_merge.dart';
import 'category_id_remap.dart';
import 'schedule_day_store.dart';

/// 备份文件解码：格式校验、分类归一化、ID 重映射、旧版待同步队列拆分。
///
/// 纯函数——只读字符串与显式传入的平台/时间/兜底色，不接触 Provider 或任何
/// 内存状态。主题色与时间由调用方传入，服务层不依赖 UI 层，也便于确定性测试。
class BackupParser {
  const BackupParser._();

  static ParsedBackup parse(
    String jsonStr, {
    required bool desktop,
    required int nowMs,
    required Color fallbackColor,
  }) {
    final byteLength = utf8.encode(jsonStr).length;
    if (byteLength > backupMaxFileBytes) {
      throw FormatException(
        '备份文件过大（${(byteLength / (1024 * 1024)).toStringAsFixed(1)} MB），'
        '上限为 ${backupMaxFileBytes ~/ (1024 * 1024)} MB',
      );
    }

    dynamic decoded;
    try {
      decoded = json.decode(jsonStr);
    } on FormatException {
      throw const FormatException('备份文件不是有效的 JSON');
    }
    validateBackupTree(decoded, '根节点', 0);
    final data = backupMap(decoded, '根节点');

    final version = data['version'];
    if (version != null) {
      if (!isBackupWholeNumber(version)) {
        invalidBackup('.version', '必须是整数');
      }
      final versionNumber = backupInt(version);
      if (versionNumber == null) invalidBackup('.version', '格式无效');
      if (versionNumber > backupVersion) {
        throw FormatException('备份版本过新（v$versionNumber），请先升级 App');
      }
    }
    final exportedAt = data['exportedAt'];
    if (exportedAt != null && exportedAt is! String) {
      invalidBackup('.exportedAt', '必须是字符串');
    }

    final rawCategories = backupList(data, 'categories', '.categories');
    final rawDailySlots = backupMap(data['dailySlots'], '.dailySlots');
    checkBackupCount(rawCategories.length, maxBackupEntityCount, '.categories');
    checkBackupCount(rawDailySlots.length, maxBackupDays, '.dailySlots');

    final parsedCategories = <Category>[];
    for (var i = 0; i < rawCategories.length; i++) {
      final path = '.categories[$i]';
      final map = backupMap(rawCategories[i], path);
      validateCategoryMap(map, path);
      try {
        parsedCategories.add(Category.fromJson(map));
      } catch (_) {
        invalidBackup(path, '内容无效');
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
          categoryLabelKey(category.name) ==
          categoryLabelKey(temporaryCategoryName),
    )) {
      canonicalCategories.add(Category(
        name: temporaryCategoryName,
        color: fallbackColor,
        updatedAt: nowMs,
      ));
    }
    final categoryIdRemap = buildCategoryIdRemap(
      rawParsedCategories,
      canonicalCategories,
    );

    final rawDeletedRelations =
        backupList(data, 'deletedRelations', '.deletedRelations');
    checkBackupCount(
      rawDeletedRelations.length,
      maxBackupEntityCount,
      '.deletedRelations',
    );
    final parsedDeletedRelations = <DeletedEventRelation>[];
    for (var i = 0; i < rawDeletedRelations.length; i++) {
      final path = '.deletedRelations[$i]';
      final map = backupMap(rawDeletedRelations[i], path);
      validateDeletedRelationMap(map, path);
      try {
        parsedDeletedRelations.add(DeletedEventRelation.fromJson(map));
      } catch (_) {
        invalidBackup(path, '内容无效');
      }
    }

    final rawTargets = backupList(data, 'targets', '.targets');
    checkBackupCount(rawTargets.length, maxBackupEntityCount, '.targets');
    final parsedTargets = <Target>[];
    for (var i = 0; i < rawTargets.length; i++) {
      final path = '.targets[$i]';
      final map = backupMap(rawTargets[i], path);
      validateTargetMap(map, path);
      try {
        parsedTargets.add(Target.fromJson(map));
      } catch (_) {
        invalidBackup(path, '内容无效');
      }
    }

    validateDailySlots(rawDailySlots, '.dailySlots');
    final parsedDailySlots = <String, List<TimeSlot>>{};
    ScheduleDayStore.decodeInto(
      parsedDailySlots,
      rawDailySlots,
      strict: true,
    );

    final rawTemplates =
        backupList(data, 'scheduleTemplates', '.scheduleTemplates');
    checkBackupCount(
      rawTemplates.length,
      maxBackupEntityCount,
      '.scheduleTemplates',
    );
    final parsedTemplates = <ScheduleTemplate>[];
    for (var i = 0; i < rawTemplates.length; i++) {
      final path = '.scheduleTemplates[$i]';
      final map = backupMap(rawTemplates[i], path);
      validateTemplateMap(map, path);
      try {
        parsedTemplates.add(ScheduleTemplate.fromJson(map));
      } catch (_) {
        invalidBackup(path, '内容无效');
      }
    }

    final parsedIgnored = <String, Set<String>>{};
    final rawIgnored = data['ignoredCalendarImports'];
    if (rawIgnored != null) {
      final ignored = backupMap(rawIgnored, '.ignoredCalendarImports');
      checkBackupCount(
        ignored.length,
        maxBackupDays,
        '.ignoredCalendarImports',
      );
      for (final entry in ignored.entries) {
        final path = '.ignoredCalendarImports.${entry.key}';
        final dateKey = validateBackupDateKey(entry.key, path);
        if (entry.value is! List) invalidBackup(path, '必须是字符串数组');
        final ids = entry.value as List;
        checkBackupCount(ids.length, maxBackupCollectionEntries, path);
        final parsedIds = <String>{};
        for (var i = 0; i < ids.length; i++) {
          if (ids[i] is! String) {
            invalidBackup('$path[$i]', '必须是字符串');
          }
          parsedIds.add(ids[i] as String);
        }
        parsedIgnored.putIfAbsent(dateKey, () => <String>{}).addAll(parsedIds);
      }
    }

    final parsedPending = parseBackupDateList(
      data,
      'pendingSyncDates',
      '.pendingSyncDates',
    );
    final parsedGiteePending = parseBackupDateList(
      data,
      'pendingGiteeSyncDates',
      '.pendingGiteeSyncDates',
    );
    final parsedGooglePending = parseBackupDateList(
      data,
      'pendingGoogleSyncDates',
      '.pendingGoogleSyncDates',
    );

    remapCategoryIdsInSlots(parsedDailySlots, categoryIdRemap);
    remapCategoryIdsInTargets(parsedTargets, categoryIdRemap);
    remapCategoryIdsInTemplates(parsedTemplates, categoryIdRemap);
    remapCategoryIdsInDeletedRelations(
      parsedDeletedRelations,
      categoryIdRemap,
    );
    final hasSplitPendingState = data['pendingGiteeSyncDates'] is List ||
        data['pendingGoogleSyncDates'] is List;
    final legacyPendingState = PendingSyncState.fromLegacy(
      parsedPending,
      desktop: desktop,
    );

    return ParsedBackup(
      exportedAt: exportedAt as String?,
      rawCategoryCount: rawCategories.length,
      categories: canonicalCategories,
      deletedRelations: parsedDeletedRelations,
      targets: parsedTargets,
      dailySlots: parsedDailySlots,
      templates: parsedTemplates,
      ignoredCalendarImports: parsedIgnored,
      pendingGiteeOwners: parseBackupGiteeOwners(data),
      pendingGiteeDates: hasSplitPendingState
          ? parsedGiteePending
          : legacyPendingState.giteeDates,
      pendingGoogleDates: hasSplitPendingState
          ? parsedGooglePending
          : legacyPendingState.googleDates,
    );
  }
}
