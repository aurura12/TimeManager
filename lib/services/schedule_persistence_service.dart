import 'dart:async';
import 'dart:convert';

import '../models/category.dart';
import '../models/category_state.dart';
import '../models/deleted_event_relation.dart';
import '../models/diary_kind.dart';
import '../models/pending_sync_state.dart';
import '../models/schedule_template_state.dart';
import '../models/target_state.dart';
import '../models/time_slot.dart';
import 'app_identity_service.dart';
import 'category_document_merge.dart';
import 'category_id_remap.dart';
import 'category_reference_service.dart';
import 'local_store.dart';
import 'schedule_day_store.dart';
import 'schedule_loader.dart';
import 'schedule_overwrite_transaction.dart';
import 'schedule_save_coordinator.dart';
import 'schedule_save_plan.dart';
import 'schedule_save_tracker.dart';
import 'schedule_save_writer.dart';

/// 覆盖事务的整份候选快照。
///
/// 候选在保存和身份/修订校验都成功前对监听者不可见。
class ScheduleSaveSnapshot {
  const ScheduleSaveSnapshot({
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

enum ScheduleSaveMode { normal, remoteViewTransition }

/// 本地加载 / 保存需要的宿主端口。
///
/// 服务只通过这些回调读写门禁、身份、UI 与错误通道，不认识 TimeProvider。
class SchedulePersistenceEffects {
  const SchedulePersistenceEffects({
    required this.isDisposed,
    required this.isScheduleReady,
    required this.isPersistenceBlocked,
    required this.initializationFailed,
    required this.overwriteInProgress,
    required this.canContinueRemoteViewPersistence,
    required this.isDesktop,
    required this.nowMs,
    required this.dataKey,
    required this.usesMobileIdentityFlow,
    required this.isGoogleIdentityMode,
    required this.supportsGoogleCalendarSync,
    required this.scheduleUserKey,
    required this.store,
    required this.reportError,
    required this.logInfo,
    required this.invalidateStatisticsCache,
    required this.invalidateCategoryCaches,
    required this.markSlotsDirty,
    required this.markCategoriesChanged,
    required this.markTargetsDirty,
    required this.setGoogleCalendarSyncEnabled,
    required this.setScheduleUser,
    required this.refreshHomeWidget,
    required this.onScheduleCommitted,
    required this.clearLoadedIdentityData,
    required this.removeDeletedRelationsForLiveLabels,
  });

  final bool Function() isDisposed;
  final bool Function() isScheduleReady;
  final bool Function() isPersistenceBlocked;
  final bool Function() initializationFailed;
  final bool Function() overwriteInProgress;
  final bool Function(int epoch) canContinueRemoteViewPersistence;
  final bool Function() isDesktop;
  final int Function() nowMs;
  final String Function(String baseKey) dataKey;
  final bool Function() usesMobileIdentityFlow;
  final bool Function() isGoogleIdentityMode;
  final bool Function() supportsGoogleCalendarSync;
  final String Function() scheduleUserKey;
  final Future<LocalStore> Function() store;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final void Function(String message, {String source}) logInfo;
  final void Function({String? dateKey}) invalidateStatisticsCache;
  final void Function() invalidateCategoryCaches;
  final void Function(String dateKey) markSlotsDirty;
  final void Function() markCategoriesChanged;
  final void Function() markTargetsDirty;
  final void Function(bool enabled) setGoogleCalendarSyncEnabled;
  final void Function(DiaryKind kind) setScheduleUser;
  final Future<void> Function() refreshHomeWidget;
  final void Function() onScheduleCommitted;
  final void Function() clearLoadedIdentityData;
  final bool Function() removeDeletedRelationsForLiveLabels;
}

/// 本地数据加载与落盘。
///
/// 各域状态由宿主注入并与门面共享；防抖/串行化由 [ScheduleSaveCoordinator]
/// 负责，本服务只负责组装写入计划、整份快照写入与加载后的状态归一。
class SchedulePersistenceService {
  SchedulePersistenceService({
    required this.effects,
    required this.categories,
    required this.targets,
    required this.days,
    required this.templates,
    required this.deletedRelations,
    required this.ignoredCalendarImports,
    required this.pendingSync,
    required this.pendingGiteeOwners,
    required this.tracker,
    required this.saveCoordinator,
    required this.journal,
    required this.references,
  });

  final SchedulePersistenceEffects effects;
  final CategoryState categories;
  final TargetState targets;
  final ScheduleDayStore days;
  final ScheduleTemplateState templates;
  final List<DeletedEventRelation> deletedRelations;
  final Map<String, Set<String>> ignoredCalendarImports;
  final PendingSyncState pendingSync;
  final Map<String, Set<String>> pendingGiteeOwners;
  final ScheduleSaveTracker tracker;
  final ScheduleSaveCoordinator saveCoordinator;
  final ScheduleOverwriteTransaction journal;
  final CategoryReferenceService references;

  void scheduleDataSave() =>
      saveCoordinator.scheduleDataSave(saveData: save);

  Future<bool> saveForRemoteViewTransition(int epoch) => save(
        mode: ScheduleSaveMode.remoteViewTransition,
        remoteViewTransitionEpoch: epoch,
      );

  /// 只有本地存储真的不可写时才值得打扰用户：初始化失败、身份切换、覆盖事务
  /// 都会让保存返回 false，但那是既定状态，不是写盘失败。
  bool shouldReportLocalSaveFailure() =>
      !effects.isDisposed() &&
      effects.isScheduleReady() &&
      !effects.initializationFailed() &&
      !effects.isPersistenceBlocked() &&
      !effects.overwriteInProgress();

  Future<bool> save({
    ScheduleSaveSnapshot? snapshot,
    ScheduleSaveMode mode = ScheduleSaveMode.normal,
    int? remoteViewTransitionEpoch,
  }) async {
    if (categories.dirty || targets.dirty) {
      effects.invalidateStatisticsCache();
    }
    // 所有需要等待落盘的调用都绕过防抖，并一并保存尚在等待的普通编辑；
    // 防抖、串行化、覆盖欠账与失败横幅统一交给协调器。
    return saveCoordinator.save(
      ScheduleSaveRequest(
        hasSnapshot: snapshot != null,
        isRemoteViewTransition: mode == ScheduleSaveMode.remoteViewTransition,
        remoteViewTransitionEpoch: remoteViewTransitionEpoch,
      ),
      perform: (requestRevision) => _saveImpl(
        requestRevision,
        snapshot,
        mode: mode,
        remoteViewTransitionEpoch: remoteViewTransitionEpoch,
      ),
    );
  }

  Future<bool> _saveImpl(
    int requestRevision,
    ScheduleSaveSnapshot? snapshot, {
    required ScheduleSaveMode mode,
    int? remoteViewTransitionEpoch,
  }) async {
    bool canPersist() {
      if (mode == ScheduleSaveMode.remoteViewTransition) {
        return remoteViewTransitionEpoch != null &&
            effects.canContinueRemoteViewPersistence(remoteViewTransitionEpoch);
      }
      return !effects.isPersistenceBlocked();
    }

    if (!effects.isScheduleReady() || !canPersist()) return false;
    if (mode == ScheduleSaveMode.normal &&
        snapshot == null &&
        effects.overwriteInProgress()) {
      // 覆盖在 prepare 之后、真正写入之前开始：欠账留给事务结束时补。
      saveCoordinator.markDeferred();
      return false;
    }
    if (snapshot != null) {
      final saved = await _writeSnapshot(snapshot);
      if (saved) effects.onScheduleCommitted();
      return saved;
    }

    final prefs = await effects.store();
    if (!effects.isScheduleReady() || !canPersist()) return false;

    // 先拍下各域的脏标记：写入期间产生的新编辑要保留给下一次保存。
    final dirty = tracker.capture();

    final plan = ScheduleSavePlan(
      // 1. 分类（含删除墓碑与文档时间戳）
      categories: CategorySaveInput(
        dirty: dirty.categories,
        categories: categories.categories,
        deletedCategories: categories.deletedCategories,
        deletedRelations: deletedRelations,
        docUpdatedAt: categories.docUpdatedAt,
      ),
      // 2. 目标（含删除墓碑与文档时间戳）
      targets: TargetSaveInput(
        dirty: dirty.targets,
        targets: targets.targets,
        deletedTargets: targets.deletedTargets,
        docUpdatedAt: targets.docUpdatedAt,
      ),
      // 3. 时间块：全量或按脏日期增量，大 JSON 编码放后台 isolate
      slots: SlotsSaveInput(
        allDirty: dirty.allSlotsDirty,
        dirtyDates: dirty.slotDates,
        days: days,
      ),
      // 4. 日程模板
      templates: TemplateSaveInput(
        dirty: dirty.templates,
        templates: templates.templates,
      ),
      // 5. 已忽略的 Google 日历导入
      calendarImports: CalendarImportSaveInput(
        dirty: dirty.calendar,
        ignoredImports: ignoredCalendarImports,
      ),
      // 6. 待同步日期与身份归属
      syncQueue: SyncQueueSaveInput(
        dirty: dirty.sync,
        giteeDates: pendingSync.giteeDates,
        googleDates: pendingSync.googleDates,
        allDates: pendingSync.allDates,
        giteeOwners: pendingGiteeOwners,
      ),
      // 7. 分类展开状态（体积小，但只在变化时写）
      expandStates: ExpandStateSaveInput(
        dirty: dirty.expand,
        states: categories.expandStates,
      ),
    );

    final writer = ScheduleSaveWriter(store: prefs, canPersist: canPersist);
    final report = await writer.write(
      plan.toBatch(
        ScheduleSavePlanContext(dataKey: effects.dataKey, store: prefs),
      ),
    );
    if (!report.success) return false;

    tracker.applyReport(
      report,
      dirty,
      requestStillCurrent: saveCoordinator.isRequestCurrent(requestRevision),
    );

    final slotsChanged = report.completedSection(ScheduleSaveSection.slots);
    final expandChanged = report.completedSection(ScheduleSaveSection.expand);

    // 小组件只在 slots 或展开状态实际变化时刷新，
    // 避免每次保存（含无变化调用）都走平台通道
    if (slotsChanged || expandChanged) {
      await effects.refreshHomeWidget();
      if (!canPersist()) return false;
    }
    if (slotsChanged) effects.onScheduleCommitted();
    return true;
  }

  /// 覆盖写入走与增量保存同一条串行链；失败的候选不能部分保留，
  /// 由事务服务整组恢复旧快照。
  Future<bool> _writeSnapshot(ScheduleSaveSnapshot snapshot) async {
    if (!snapshot.isStillValid()) return false;
    final slotsJson = <String, dynamic>{};
    snapshot.dailySlots.forEach((dateKey, daySlots) {
      final recorded = ScheduleDayStore.encodeDay(daySlots);
      if (recorded.isNotEmpty) slotsJson[dateKey] = recorded;
    });
    final allPendingDates = {
      ...snapshot.giteePendingDates,
      ...snapshot.googlePendingDates,
    }.toList()
      ..sort();
    return journal.writeSnapshot(
      {
        effects.dataKey('daily_slots'): json.encode(slotsJson),
        effects.dataKey('pending_gitee_sync_dates'):
            snapshot.giteePendingDates.toList()..sort(),
        effects.dataKey('pending_google_sync_dates'):
            snapshot.googlePendingDates.toList()..sort(),
        effects.dataKey('pending_sync_dates'): allPendingDates,
      },
      isStillValid: snapshot.isStillValid,
    );
  }

  Future<void> load() async {
    final prefs = await effects.store();
    if (effects.isDisposed()) return;
    await journal.recover(prefs);
    if (effects.isDisposed()) return;
    effects.clearLoadedIdentityData();

    final loaded = ScheduleLoader(
      store: prefs,
      dataKey: effects.dataKey,
      desktop: effects.isDesktop(),
      nowMs: effects.nowMs(),
      onError: effects.reportError,
    ).load();

    // 1. 加载分类
    categories.categories = List<Category>.from(loaded.categories);
    if (loaded.categoriesNeedMigration) categories.dirty = true;
    categories.deletedCategories.addAll(loaded.deletedCategories);
    deletedRelations.addAll(loaded.deletedRelations);
    categories.docUpdatedAt = loaded.categoriesDocUpdatedAt;

    // 2. 加载目标同步元数据和目标
    targets.deletedTargets.addAll(loaded.deletedTargets);
    targets.docUpdatedAt = loaded.targetsDocUpdatedAt;
    if (loaded.targetsShouldReplace) {
      targets.targets
        ..clear()
        ..addAll(loaded.targets);
    }
    if (loaded.targetsNeedMigration) targets.dirty = true;
    if (targets.docUpdatedAt <= 0 && targets.targets.isNotEmpty) {
      targets.docUpdatedAt = targets.targets.fold<int>(
        0,
        (latest, target) =>
            target.updatedAt > latest ? target.updatedAt : latest,
      );
    }

    // 3. 加载时间块
    // 只有解析成功才替换，避免解析失败后留下半空状态，
    // 被下一次保存把未解析的日期从磁盘抹掉。
    final loadedDays = loaded.days;
    if (loadedDays != null) {
      days.replaceAll(loadedDays);
      // 历史空标签坏记录已还原为删除状态：标脏这些日期，让下一次保存
      // 落盘为 del:true 墓碑，而非继续保留 l:null。
      if (loaded.repairedDates.isNotEmpty) {
        for (final dateKey in loaded.repairedDates) {
          effects.markSlotsDirty(dateKey);
        }
        effects.logInfo(
          '加载日程时修复了历史空标签记录：${loaded.repairedDates.length} 天'
          '（${loaded.repairedDates.join(',')}）',
          source: 'schedule_sync',
        );
      }
    }

    // 4. 日程模板
    final loadedTemplates = loaded.templates;
    if (loadedTemplates != null) {
      templates.templates
        ..clear()
        ..addAll(loadedTemplates);
    }

    // 5. 已忽略的 Google 日历导入
    final ignored = loaded.ignoredImports;
    if (ignored != null) {
      ignoredCalendarImports
        ..clear()
        ..addAll(ignored);
    }

    // 6. 待同步日期与身份归属
    pendingSync.replace(
      giteeDates: loaded.giteePendingDates,
      googleDates: loaded.googlePendingDates,
    );
    pendingGiteeOwners
      ..clear()
      ..addAll(loaded.pendingOwners);
    effects.setGoogleCalendarSyncEnabled(
      !effects.supportsGoogleCalendarSync() ||
              (effects.usesMobileIdentityFlow() &&
                  !effects.isGoogleIdentityMode())
          ? false
          : (prefs.getBool(AppIdentityService.legacySyncKey) ?? true),
    );
    if (!effects.usesMobileIdentityFlow()) {
      effects.setScheduleUser(
        DiaryKindX.fromCode(prefs.getString(effects.scheduleUserKey())),
      );
    }

    // 7. 分类展开状态（key 为 Category ID）
    final expandStates = loaded.expandStates;
    if (expandStates != null) {
      categories.expandStates = expandStates;
    }

    final previousCategories = List<Category>.from(categories.categories);
    final normalizedCategories =
        normalizeCategoriesForStorage(previousCategories);
    categories.categories
      ..clear()
      ..addAll(normalizedCategories.categories);
    final categoryIdRemap = buildCategoryIdRemap(
      previousCategories,
      categories.categories,
    );
    final referencesChanged = references.remapCategoryReferences(
      categoryIdRemap,
      scheduleRemoteSync: false,
    );
    if (normalizedCategories.changed || referencesChanged) {
      categories.dirty = true;
    }
    if (categories.ensureTempCategory(nowMs: effects.nowMs())) {
      categories.dirty = true;
    }
    if (categories.partitionArchivedLast()) {
      categories.dirty = true;
    }
    effects.invalidateCategoryCaches();
    references.migrateCategoryIds();
    if (effects.removeDeletedRelationsForLiveLabels()) {
      categories.dirty = true;
    }
    // 身份切换（含失败回滚）与备份恢复都会整体换掉 days，而小组件的
    // prefs 是全局的：这里不重绘，小组件会继续显示上一个身份的一天。
    await effects.refreshHomeWidget();
  }

}
