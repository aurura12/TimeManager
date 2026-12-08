import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;

import '../models/category.dart';
import '../models/deleted_event_relation.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import 'local_store.dart';
import 'local_store_writer.dart';
import 'schedule_day_store.dart';
import 'schedule_json_codec.dart';
import 'schedule_save_writer.dart';

/// 保存时的身份前缀：同一份偏好在不同身份下落在不同的键上。
typedef ScheduleDataKey = String Function(String baseKey);

/// 一次保存的上下文：写到哪个命名空间、增量槽位要读哪份旧 JSON。
class ScheduleSavePlanContext {
  const ScheduleSavePlanContext({required this.dataKey, required this.store});

  final ScheduleDataKey dataKey;
  final LocalStore store;
}

/// 分类域的保存输入：列表、删除墓碑、已删除事件关系、文档时间戳。
class CategorySaveInput {
  const CategorySaveInput({
    required this.dirty,
    required this.categories,
    required this.deletedCategories,
    required this.deletedRelations,
    required this.docUpdatedAt,
  });

  final bool dirty;
  final List<Category> categories;
  final Map<String, int> deletedCategories;
  final List<DeletedEventRelation> deletedRelations;
  final int docUpdatedAt;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async => [
          PreferenceWrite.stringList(
            dataKey('categories'),
            categories.map((category) => json.encode(category.toJson())).toList(),
          ),
          PreferenceWrite.string(
            dataKey('deleted_categories'),
            json.encode(deletedCategories),
          ),
          PreferenceWrite.stringList(
            dataKey('deleted_relations'),
            deletedRelations
                .map((relation) => json.encode(relation.toJson()))
                .toList(),
          ),
          PreferenceWrite.intValue(
            dataKey('categories_doc_updated_at'),
            docUpdatedAt,
          ),
        ];
  }
}

/// 目标域的保存输入：列表、删除墓碑、文档时间戳。
class TargetSaveInput {
  const TargetSaveInput({
    required this.dirty,
    required this.targets,
    required this.deletedTargets,
    required this.docUpdatedAt,
  });

  final bool dirty;
  final List<Target> targets;
  final Map<String, int> deletedTargets;
  final int docUpdatedAt;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async => [
          PreferenceWrite.stringList(
            dataKey('targets'),
            targets.map((target) => json.encode(target.toJson())).toList(),
          ),
          PreferenceWrite.string(
            dataKey('deleted_targets'),
            json.encode(deletedTargets),
          ),
          PreferenceWrite.intValue(
            dataKey('targets_doc_updated_at'),
            docUpdatedAt,
          ),
        ];
  }
}

/// 时间块域的保存输入：全量重写或按脏日期增量合并。
class SlotsSaveInput {
  const SlotsSaveInput({
    required this.allDirty,
    required this.dirtyDates,
    required this.days,
  });

  final bool allDirty;
  final Set<String> dirtyDates;
  final ScheduleDayStore days;

  bool get active => allDirty || dirtyDates.isNotEmpty;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!active) return null;
    final dataKey = context.dataKey;
    return () async {
      if (allDirty) {
        final slotsJson = <String, dynamic>{};
        days.forEach((dateKey, daySlots) {
          final recorded = ScheduleDayStore.encodeDay(daySlots);
          if (recorded.isNotEmpty) slotsJson[dateKey] = recorded;
        });
        final encoded = await compute(_encodeSlotsJson, slotsJson);
        return [PreferenceWrite.string(dataKey('daily_slots'), encoded)];
      }

      final changedDays = <String, List<Map<String, dynamic>>>{
        for (final dateKey in dirtyDates)
          dateKey: days[dateKey] == null
              ? <Map<String, dynamic>>[]
              : ScheduleDayStore.encodeDay(days[dateKey]!),
      };
      final encoded = await compute(
        encodeScheduleJsonPatch,
        ScheduleJsonPatch(
          existingJson: context.store.getString(dataKey('daily_slots')),
          changedDays: changedDays,
        ),
      );
      return [PreferenceWrite.string(dataKey('daily_slots'), encoded)];
    };
  }
}

/// 日程模板域的保存输入。
class TemplateSaveInput {
  const TemplateSaveInput({required this.dirty, required this.templates});

  final bool dirty;
  final List<ScheduleTemplate> templates;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async => [
          PreferenceWrite.string(
            dataKey('schedule_templates'),
            json.encode(templates.map((template) => template.toJson()).toList()),
          ),
        ];
  }
}

/// 已忽略 Google 日历导入的保存输入。
class CalendarImportSaveInput {
  const CalendarImportSaveInput({
    required this.dirty,
    required this.ignoredImports,
  });

  final bool dirty;
  final Map<String, Set<String>> ignoredImports;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async {
      final payload = <String, dynamic>{};
      ignoredImports.forEach((dateKey, ids) {
        if (ids.isNotEmpty) payload[dateKey] = ids.toList();
      });
      return [
        PreferenceWrite.string(
          dataKey('ignored_calendar_imports'),
          json.encode(payload),
        ),
      ];
    };
  }
}

/// 待同步队列的保存输入：Gitee / Google 日期、合并队列、每日身份归属。
class SyncQueueSaveInput {
  const SyncQueueSaveInput({
    required this.dirty,
    required this.giteeDates,
    required this.googleDates,
    required this.allDates,
    required this.giteeOwners,
  });

  final bool dirty;
  final Set<String> giteeDates;
  final Set<String> googleDates;
  final Set<String> allDates;
  final Map<String, Set<String>> giteeOwners;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async => [
          PreferenceWrite.stringList(
            dataKey('pending_gitee_sync_dates'),
            giteeDates.toList()..sort(),
          ),
          PreferenceWrite.stringList(
            dataKey('pending_google_sync_dates'),
            googleDates.toList()..sort(),
          ),
          PreferenceWrite.stringList(
            dataKey('pending_sync_dates'),
            allDates.toList()..sort(),
          ),
          // 桌面端队列跨身份共享，重启后要靠它判断能否自动补推。
          PreferenceWrite.string(
            dataKey('pending_gitee_sync_owners'),
            json.encode(giteeOwners.map(
              (dateKey, codes) => MapEntry(dateKey, codes.toList()..sort()),
            )),
          ),
        ];
  }
}

/// 分类展开状态的保存输入（体积小，但只在变化时写）。
class ExpandStateSaveInput {
  const ExpandStateSaveInput({required this.dirty, required this.states});

  final bool dirty;
  final Map<String, bool> states;

  ScheduleSaveSectionBuilder? section(ScheduleSavePlanContext context) {
    if (!dirty) return null;
    final dataKey = context.dataKey;
    return () async => [
          PreferenceWrite.string(
            dataKey('category_expand_states'),
            json.encode(states),
          ),
        ];
  }
}

/// 一次日程保存的完整描述。
///
/// 状态层只负责「现在有什么」和「哪些域脏了」，写到哪个键、用什么格式、
/// 增量槽位怎么合并都收在这里，保存路径因此可以脱离 Provider 单独测试。
class ScheduleSavePlan {
  const ScheduleSavePlan({
    this.categories,
    this.targets,
    this.slots,
    this.templates,
    this.calendarImports,
    this.syncQueue,
    this.expandStates,
  });

  final CategorySaveInput? categories;
  final TargetSaveInput? targets;
  final SlotsSaveInput? slots;
  final TemplateSaveInput? templates;
  final CalendarImportSaveInput? calendarImports;
  final SyncQueueSaveInput? syncQueue;
  final ExpandStateSaveInput? expandStates;

  ScheduleSaveBatch toBatch(ScheduleSavePlanContext context) => ScheduleSaveBatch(
        categories: categories?.section(context),
        targets: targets?.section(context),
        slots: slots?.section(context),
        templates: templates?.section(context),
        calendar: calendarImports?.section(context),
        sync: syncQueue?.section(context),
        expand: expandStates?.section(context),
      );
}

/// 在后台 isolate 中执行全量时间块 JSON 编码（compute 回调必须是顶层函数）。
String _encodeSlotsJson(Map<String, dynamic> slotsJson) => json.encode(slotsJson);
