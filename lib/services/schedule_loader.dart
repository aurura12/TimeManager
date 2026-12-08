import '../models/category.dart';
import '../models/deleted_event_relation.dart';
import '../models/pending_sync_state.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import 'local_store.dart';
import 'preference_decoder.dart';
import 'schedule_day_store.dart';

/// 一次本地加载的全部结果。
///
/// 可空字段表示「本次不替换」：解析失败时保留内存里的旧值，避免把读不懂的
/// 磁盘内容顺手清空。
class LoadedScheduleData {
  const LoadedScheduleData({
    required this.categories,
    required this.categoriesNeedMigration,
    required this.deletedCategories,
    required this.deletedRelations,
    required this.categoriesDocUpdatedAt,
    required this.targets,
    required this.targetsNeedMigration,
    required this.targetsShouldReplace,
    required this.deletedTargets,
    required this.targetsDocUpdatedAt,
    required this.days,
    required this.repairedDates,
    required this.templates,
    required this.ignoredImports,
    required this.giteePendingDates,
    required this.googlePendingDates,
    required this.pendingOwners,
    required this.expandStates,
  });

  final List<Category> categories;
  final bool categoriesNeedMigration;
  final Map<String, int> deletedCategories;
  final List<DeletedEventRelation> deletedRelations;
  final int categoriesDocUpdatedAt;

  final List<Target> targets;
  final bool targetsNeedMigration;

  /// false 表示目标全部解析失败，不能替换内存里的旧列表。
  final bool targetsShouldReplace;
  final Map<String, int> deletedTargets;
  final int targetsDocUpdatedAt;

  /// null 表示时间块顶层 JSON 解析失败，调用方保留现有日期。
  final Map<String, List<TimeSlot>>? days;

  /// 加载时修复过空标签的日期，需要标脏后落成删除墓碑。
  final Set<String> repairedDates;

  final List<ScheduleTemplate>? templates;
  final Map<String, Set<String>>? ignoredImports;
  final Set<String> giteePendingDates;
  final Set<String> googlePendingDates;
  final Map<String, Set<String>> pendingOwners;
  final Map<String, bool>? expandStates;
}

/// 把本地偏好解码成一份加载结果。
///
/// 只读取存储、调用 [PreferenceDecoder]，不接触 Provider；迁移与引用重映射
/// 仍留给状态层，因为那一步会改内存里的多个域。
class ScheduleLoader {
  const ScheduleLoader({
    required this.store,
    required this.dataKey,
    required this.desktop,
    required this.nowMs,
    required this.onError,
  });

  final LocalStore store;
  final String Function(String baseKey) dataKey;
  final bool desktop;
  final int nowMs;
  final PreferenceDecodeError onError;

  LoadedScheduleData load() {
    final categories = PreferenceDecoder.categories(
      store.getStringList(dataKey('categories')),
      nowMs: nowMs,
      onError: onError,
    );
    final targets = PreferenceDecoder.targets(
      store.getStringList(dataKey('targets')),
      nowMs: nowMs,
      onError: onError,
    );

    Map<String, List<TimeSlot>>? days;
    var repairedDates = const <String>{};
    final slotsJson = PreferenceDecoder.slots(
      store.getString(dataKey('daily_slots')),
      onError: onError,
    );
    if (slotsJson != null) {
      final decoded = ScheduleDayStore();
      repairedDates = decoded.loadDays(slotsJson, onError: onError);
      days = {
        for (final entry in decoded.entries) entry.key: entry.value,
      };
    }

    final legacyPending =
        (store.getStringList(dataKey('pending_sync_dates')) ?? [])
            .map(normalizeScheduleDateKey)
            .toSet();
    final legacyState = PendingSyncState.fromLegacy(
      legacyPending,
      desktop: desktop,
    );
    final giteePendingDates = (store.getStringList(
                  dataKey('pending_gitee_sync_dates'),
                ) ??
                legacyState.giteeDates)
            .map(normalizeScheduleDateKey)
            .toSet();
    final googlePendingDates = (store.getStringList(
                  dataKey('pending_google_sync_dates'),
                ) ??
                legacyState.googleDates)
            .map(normalizeScheduleDateKey)
            .toSet();
    return LoadedScheduleData(
      categories: categories.categories,
      categoriesNeedMigration: categories.needsMigration,
      deletedCategories: PreferenceDecoder.deletedTimestamps(
        store.getString(dataKey('deleted_categories')),
        label: '分类',
        onError: onError,
      ),
      deletedRelations: PreferenceDecoder.deletedRelations(
        store.getStringList(dataKey('deleted_relations')),
        onError: onError,
      ),
      categoriesDocUpdatedAt:
          store.getInt(dataKey('categories_doc_updated_at')) ?? 0,
      targets: targets.targets,
      targetsNeedMigration: targets.needsMigration,
      targetsShouldReplace: targets.shouldReplace,
      deletedTargets: PreferenceDecoder.deletedTimestamps(
        store.getString(dataKey('deleted_targets')),
        label: '目标',
        onError: onError,
      ),
      targetsDocUpdatedAt: store.getInt(dataKey('targets_doc_updated_at')) ?? 0,
      days: days,
      repairedDates: repairedDates,
      templates: PreferenceDecoder.templates(
        store.getString(dataKey('schedule_templates')),
        onError: onError,
      ),
      ignoredImports: PreferenceDecoder.ignoredCalendarImports(
        store.getString(dataKey('ignored_calendar_imports')),
        onError: onError,
      ),
      giteePendingDates: giteePendingDates,
      googlePendingDates: googlePendingDates,
      pendingOwners: PreferenceDecoder.pendingOwners(
        store.getString(dataKey('pending_gitee_sync_owners')),
        pendingDates: giteePendingDates,
      ),
      expandStates: PreferenceDecoder.categoryExpandStates(
        store.getString(dataKey('category_expand_states')),
        onError: onError,
      ),
    );
  }
}
