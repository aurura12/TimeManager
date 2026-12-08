import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category_state.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/target_state.dart';
import 'package:time_manager/providers/category_sync_coordinator.dart';
import 'package:time_manager/providers/target_sync_coordinator.dart';
import 'package:time_manager/providers/controllers/category_controller.dart';
import 'package:time_manager/providers/controllers/domain_effects.dart';
import 'package:time_manager/providers/controllers/domain_state.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/category_document_merge.dart';
import 'package:time_manager/services/category_gitee_service.dart';
import 'package:time_manager/services/category_reference_service.dart';
import 'package:time_manager/services/category_sync_dependencies.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_editor.dart';
import 'package:time_manager/services/target_document_merge.dart';
import 'package:time_manager/services/target_gitee_service.dart';
import 'package:time_manager/services/target_sync_dependencies.dart';

const _color = Color(0xFF2196F3);

ScheduleDomainEffects _domainEffects() => ScheduleDomainEffects(
      isAlive: () => true,
      isInitialLoadFinished: () => true,
      allowMutation: () => true,
      mutationBlockedMessage: () => null,
      markCategoriesChanged: () {},
      markCategoriesPending: () {},
      propagateCategoryRename: (_, __) {},
      removeTargetsForCategory: (_, __) => const [],
      restoreTargetsForCategory: (_, __) => false,
      applySubCategoryMoveReferences: (_, __, ___, ____) {},
      markAllSlotsDirty: () {},
      invalidateTargetStats: () {},
      markTemplatesChanged: () {},
      currentDate: () => DateTime(2026, 1, 1),
      currentSlots: () => const [],
      applySlotEntries: (_, __) {},
      findCategoryById: (_) => null,
      effectiveDeletedRelations: () => const [],
      isDeletedEventName: (_) => false,
      slotMatchesTarget: (_, __) => false,
      recordedSlotCategoryIds: (_) => const [],
      hasAmbiguousSlotHistory: (_, __) => false,
      hasCategoryLabelHistory: (_, __) => false,
      slotsOnDateKey: (_) => null,
      markTargetsPending: () {},
      saveNow: () async => true,
      reportError: (_, __, ___) {},
      scheduleSave: () {},
    );

CategorySyncDependencies _categoryDeps({
  required Future<CategoryGiteePullResult> Function() pull,
  void Function(String content)? push,
}) =>
    CategorySyncDependencies(
      loadToken: () async => 'token',
      pullCategories: ({required token, required userCode}) => pull(),
      pushCategories: (
        {
          required token,
          required userCode,
          required content,
          required commitMessage,
          String? expectedSha,
          bool expectNotFound = false,
        }
      ) async {
        push?.call(content);
        return CategoryGiteePushResult.success(created: true);
      },
    );

TargetSyncDependencies _targetDeps({
  required Future<TargetGiteePullResult> Function() pull,
  void Function(String content)? push,
}) =>
    TargetSyncDependencies(
      loadToken: () async => 'token',
      pullTargets: ({required token, required userCode}) => pull(),
      pushTargets: (
        {
          required token,
          required userCode,
          required content,
          required commitMessage,
          String? expectedSha,
          bool expectNotFound = false,
        }
      ) async {
        push?.call(content);
        return TargetGiteePushResult.success(created: true);
      },
    );

({TargetSyncCoordinator targetSync, CategorySyncCoordinator categorySync, CategoryState categories, TargetState targets}) _fixture({
  CategorySyncDependencies? categoryDeps,
  TargetSyncDependencies? targetDeps,
}) {
  final categories = CategoryState();
  final targets = TargetState();
  final days = ScheduleDayStore();
  final domain = ScheduleDomainState();
  final references = CategoryReferenceService(
    days: days,
    editor: ScheduleEditor(),
    categories: categories,
    targets: targets,
    templates: domain.template,
    deletedRelations: domain.deletedRelations,
    effects: CategoryReferenceEffects(
      markSlotsDirty: (_) {},
      markAllSlotsDirty: () {},
      invalidateTargetDate: (_) {},
      invalidateTargetStats: () {},
      markCategoriesChanged: () {},
      markTargetsPending: () {},
      markPendingSync: (_) {},
      invalidateCategoryCaches: () {},
      labelToCategoryIdMap: () => const <String, String>{},
      save: () {},
    ),
  );
  final targetSync = TargetSyncCoordinator(
    effects: TargetSyncEffects(
      isScheduleReady: () => true,
      isScheduleIdentityReady: () => true,
      isDisposed: () => false,
      scheduleUserLoadFinished: () => true,
      identityMutationInProgress: () => false,
      overwriteJournalCleanupPending: () => false,
      overwriteInProgress: () => false,
      overwriteCleanupInProgress: () => false,
      remoteViewEnabled: () => false,
      remoteViewTransitionInProgress: () => false,
      hasSelectedScheduleUser: () => true,
      currentUserCode: () => 'j',
      scheduleSyncScope: () => 'j',
      statusPendingCount: (_) => 0,
      reportSyncPending: (_, {required uploadCount, message, source = 'test'}) {},
      reportSyncBegin: (_, {message, scope, source = 'test'}) {},
      reportSyncResult: (_, __, {scope, source = 'test'}) {},
      reportError: (_, __, [___]) {},
      saveData: () {},
      notify: () {},
      invalidateTargetStats: () {},
      markTargetsDirty: () {},
    ),
    targets: targets,
    targetDependencies:
        targetDeps ?? _targetDeps(pull: () async => TargetGiteePullResult.notFound()),
    debounce: const Duration(milliseconds: 10),
    log: AppLogService(),
  );
  final categorySync = CategorySyncCoordinator(
    effects: CategorySyncEffects(
      isScheduleReady: () => true,
      isScheduleIdentityReady: () => true,
      identityMutationInProgress: () => false,
      overwriteJournalCleanupPending: () => false,
      overwriteCleanupInProgress: () => false,
      remoteViewEnabled: () => false,
      remoteViewTransitionInProgress: () => false,
      hasSelectedScheduleUser: () => true,
      currentUserCode: () => 'j',
      scheduleSyncScope: () => 'j',
      statusPendingCount: (_) => 0,
      reportSyncPending: (_, {required uploadCount, message, source = 'test'}) {},
      reportSyncBegin: (_, {message, scope, source = 'test'}) {},
      reportSyncResult: (_, __, {scope, source = 'test'}) {},
      addScheduleStatus: (_) {},
      reportError: (_, __, [___]) {},
      saveData: () {},
      notify: () {},
      invalidateCategoryCaches: () {},
      ensureTempCategory: ({required nowMs}) => true,
      partitionArchivedLast: () => false,
      markCategoriesChanged: () {},
    ),
    categories: categories,
    categoryController: CategoryController(
      state: domain,
      effects: _domainEffects(),
    ),
    categoryReferences: references,
    categoryDependencies:
        categoryDeps ?? _categoryDeps(pull: () async => CategoryGiteePullResult.notFound()),
    categoryPullCooldown: const Duration(seconds: 30),
    log: AppLogService(),
  );
  return (
    targetSync: targetSync,
    categorySync: categorySync,
    categories: categories,
    targets: targets,
  );
}

void main() {
  test('远端和本地都为空时只确认一致，不创建空提交', () async {
    final pushed = <String>[];
    final f = _fixture(
      categoryDeps: _categoryDeps(
        pull: () async => CategoryGiteePullResult.notFound(),
        push: pushed.add,
      ),
    );
    f.categorySync.categoriesPending = true;

    final result = await f.categorySync.syncCategories();

    expect(result?.succeeded, isTrue);
    expect(pushed, isEmpty);
    expect(f.categorySync.categoriesPending, isFalse);
  });

  test('目标与远端业务内容一致时不重复推送', () async {
    final target = Target(
      id: 't1',
      name: '阅读',
      categoryId: 'c1',
      type: TargetType.duration,
      color: _color,
      period: '每天',
    );
    final remoteContent = encodeTargetDocument(
      TargetDocument(updatedAt: 1, targets: [target]),
      nowMs: 1,
    );
    final pushed = <String>[];
    final f = _fixture(
      targetDeps: _targetDeps(
        pull: () async => TargetGiteePullResult.success(remoteContent, 'sha'),
        push: pushed.add,
      ),
    );
    f.targetSync.targetsPending = true;

    final result = await f.targetSync.syncTargets();

    expect(result.succeeded, isTrue);
    expect(pushed, isEmpty);
    expect(f.targetSync.targetsPending, isFalse);
  });

  test('分类拉取遵守冷却，force 可强制刷新', () async {
    var pulls = 0;
    final content = encodeCategoryDocument(
      const CategoryDocument(updatedAt: 1),
      nowMs: 1,
    );
    final f = _fixture(
      categoryDeps: _categoryDeps(
        pull: () async {
          pulls++;
          return CategoryGiteePullResult.success(content, 'sha');
        },
      ),
    );

    expect(await f.categorySync.pullCategoriesResult(), isNotNull);
    expect(await f.categorySync.pullCategoriesResult(), isNull);
    expect(await f.categorySync.pullCategoriesResult(force: true), isNotNull);
    expect(pulls, 2);
  });
}