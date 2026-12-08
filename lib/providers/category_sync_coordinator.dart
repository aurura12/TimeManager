import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import '../models/category.dart';
import '../models/category_labels.dart';
import '../models/category_state.dart';
import '../models/sync_center_state.dart';
import '../services/app_log_service.dart';
import '../services/category_document_merge.dart';
import '../services/category_id_remap.dart';
import '../services/category_reference_service.dart';
import '../services/category_sync_dependencies.dart';
import 'controllers/category_controller.dart';

/// 分类 Gitee 同步需要的宿主端口。
///
/// 只保留分类这一半用到的门禁、状态上报与写回动作；目标侧的端口不在这里。
class CategorySyncEffects {
  const CategorySyncEffects({
    required this.isScheduleReady,
    required this.isScheduleIdentityReady,
    required this.identityMutationInProgress,
    required this.overwriteJournalCleanupPending,
    required this.overwriteCleanupInProgress,
    required this.remoteViewEnabled,
    required this.remoteViewTransitionInProgress,
    required this.hasSelectedScheduleUser,
    required this.currentUserCode,
    required this.scheduleSyncScope,
    required this.statusPendingCount,
    required this.reportSyncPending,
    required this.reportSyncBegin,
    required this.reportSyncResult,
    required this.addScheduleStatus,
    required this.reportError,
    required this.saveData,
    required this.notify,
    required this.invalidateCategoryCaches,
    required this.ensureTempCategory,
    required this.partitionArchivedLast,
    required this.markCategoriesChanged,
  });

  final bool Function() isScheduleReady;
  final bool Function() isScheduleIdentityReady;
  final bool Function() identityMutationInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() hasSelectedScheduleUser;
  final String Function() currentUserCode;
  final String Function() scheduleSyncScope;
  final int Function(SyncModule module) statusPendingCount;

  final void Function(
    SyncModule module, {
    required int uploadCount,
    String? message,
    String source,
  }) reportSyncPending;
  final void Function(
    SyncModule module, {
    String? message,
    String? scope,
    String source,
  }) reportSyncBegin;
  final void Function(
    SyncModule module,
    SyncOperationResult result, {
    String? scope,
    String source,
  }) reportSyncResult;
  final void Function(String message) addScheduleStatus;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final void Function() saveData;
  final void Function() notify;
  final void Function() invalidateCategoryCaches;
  final bool Function({required int nowMs}) ensureTempCategory;
  final bool Function() partitionArchivedLast;
  final void Function() markCategoriesChanged;
}

/// 分类域的 Gitee 同步流程与待上传状态。
class CategorySyncCoordinator {
  CategorySyncCoordinator({
    required this.effects,
    required this.categories,
    required this.categoryController,
    required this.categoryReferences,
    required this.categoryDependencies,
    required this.categoryPullCooldown,
    required this.log,
  });

  final CategorySyncEffects effects;
  final CategoryState categories;
  final CategoryController categoryController;
  final CategoryReferenceService categoryReferences;
  final CategorySyncDependencies categoryDependencies;
  final Duration categoryPullCooldown;
  final AppLogService log;

  Timer? categoriesTimer;
  bool categoriesSyncing = false;
  bool categoriesPending = false;
  DateTime? lastCategoryPullAt;
  String? lastCategoryPullUserCode;

  bool get hasPendingCategoriesUpload =>
      categoriesPending ||
      categoriesTimer != null ||
      effects.statusPendingCount(SyncModule.categories) > 0;

  /// 标记分类已修改：3 秒防抖后自动同步到 Gitee（远程视图下跳过）。
  void markCategoriesPending() {
    if (!effects.isScheduleReady() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewEnabled()) {
      return;
    }
    categoriesPending = true;
    // 捕获归属身份，避免随后切换身份导致同步到错误身份的文件
    categories.userCode = effects.currentUserCode();
    effects.reportSyncPending(
      SyncModule.categories,
      uploadCount: 1,
      message: '有分类修改待上传',
      source: '日程页',
    );
    categoriesTimer?.cancel();
    categoriesTimer = Timer(const Duration(seconds: 3), () {
      categoriesTimer = null;
      unawaited(syncCategories());
    });
  }

  bool _canContinueCategoryPull(String userCode) {
    return effects.isScheduleIdentityReady() &&
        !effects.identityMutationInProgress() &&
        !effects.overwriteJournalCleanupPending() &&
        !effects.remoteViewEnabled() &&
        !effects.remoteViewTransitionInProgress() &&
        effects.hasSelectedScheduleUser() &&
        effects.currentUserCode() == userCode;
  }

  /// 将本地分类同步到 Gitee：拉远端 → 合并 → 推送合并结果 → 写回本地。
  Future<SyncOperationResult?> syncCategories() async {
    if (!effects.isScheduleReady() ||
        effects.overwriteJournalCleanupPending()) {
      return null;
    }
    if (effects.remoteViewEnabled()) return null;
    if (!effects.hasSelectedScheduleUser()) return null;
    if (categoriesSyncing) {
      return const SyncOperationResult.busy('已有分类同步任务正在进行，请稍后再试');
    }
    categoriesSyncing = true;
    final userCode = categories.userCode.isEmpty
        ? effects.currentUserCode()
        : categories.userCode;
    effects.reportSyncBegin(
      SyncModule.categories,
      scope: userCode,
      source: '日程页',
    );
    SyncOperationResult cancellationResult() {
      const result = SyncOperationResult.skipped('分类同步已取消');
      effects.reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      return result;
    }

    try {
      final token = await categoryDependencies.loadToken();
      if (!effects.isScheduleReady() ||
          effects.overwriteJournalCleanupPending() ||
          !effects.hasSelectedScheduleUser() ||
          effects.currentUserCode() != userCode) {
        return cancellationResult();
      }
      if (token == null || token.isEmpty) {
        effects.reportSyncResult(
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

      final pullResult = await categoryDependencies.pullCategories(
        token: token,
        userCode: userCode,
      );
      if (!effects.isScheduleReady() ||
          effects.overwriteJournalCleanupPending() ||
          !effects.hasSelectedScheduleUser() ||
          effects.currentUserCode() != userCode) {
        return cancellationResult();
      }
      final localDoc = CategoryDocument(
        updatedAt: categories.docUpdatedAt,
        categories: categories.syncable(categories.categories),
        deletedCategories: Map.from(categories.deletedCategories),
      );
      final CategoryDocument remoteDoc;
      if (pullResult.success && pullResult.content != null) {
        if (!isCategoryDocumentPayload(pullResult.content)) {
          log.warning(
            '分类同步中止：远端分类文件格式无效',
            source: 'schedule_sync',
          );
          effects.addScheduleStatus('分类同步中止：远端数据格式无效');
          final result = const SyncOperationResult.failed(
            '分类同步失败：远端分类文件格式无效',
            pendingUploadCount: 1,
          );
          effects.reportSyncResult(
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
        log.warning(
          '分类同步中止：${pullResult.error ?? '远端分类不可读'}',
          source: 'schedule_sync',
        );
        effects.addScheduleStatus('分类同步中止：远端读取失败');
        final result = SyncOperationResult.failed(
          '分类同步失败：${pullResult.error ?? '远端分类不可读'}',
          pendingUploadCount: 1,
        );
        effects.reportSyncResult(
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
      final localIdRemap = buildCategoryIdRemap(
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
          effects.reportSyncResult(
            SyncModule.categories,
            result,
            scope: userCode,
            source: '日程页',
          );
          return result;
        }
        categoriesPending = false;
        final result = const SyncOperationResult.success(message: '分类已确认与远端一致');
        effects.reportSyncResult(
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
        categories: categories.syncable(merged.categories),
        deletedCategories: merged.deletedCategories,
      );
      final pushResult = await categoryDependencies.pushCategories(
        token: token,
        userCode: userCode,
        content: encodeCategoryDocument(pushDocument, nowMs: nowMs),
        commitMessage: 'categories($userCode): sync',
        // 用上面那次拉取拿到的版本做乐观并发校验，避免覆盖并发更新。
        expectedSha: pullResult.success ? pullResult.sha : null,
        expectNotFound: pullResult.notFound,
      );
      if (!pushResult.success) {
        log.warning(
          '分类同步失败：${pushResult.error ?? '推送失败'}',
          source: 'schedule_sync',
        );
        effects.addScheduleStatus('分类推送失败：${pushResult.error ?? '未知错误'}');
        final result = SyncOperationResult.failed(
          '分类同步失败：${pushResult.error ?? '推送失败'}',
          pendingUploadCount: 1,
        );
        effects.reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }
      if (!effects.isScheduleReady() ||
          effects.overwriteJournalCleanupPending() ||
          !effects.hasSelectedScheduleUser() ||
          effects.currentUserCode() != userCode) {
        return cancellationResult();
      }

      final applied = _applyMergedCategories(
        merged,
        scheduleRemoteRepair: false,
      );
      if (!applied) {
        effects.addScheduleStatus('分类同步状态已变化，本地结果未应用');
        final result = const SyncOperationResult.failed(
          '分类同步状态已变化，本地结果未应用',
          pendingUploadCount: 1,
        );
        effects.reportSyncResult(
          SyncModule.categories,
          result,
          scope: userCode,
          source: '日程页',
        );
        return result;
      }
      categoriesPending = false;
      effects.addScheduleStatus('分类已同步');
      final result = const SyncOperationResult.success(message: '分类同步完成');
      effects.reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      Future.delayed(const Duration(seconds: 3), () {
        effects.addScheduleStatus('');
      });
      return result;
    } catch (e, stackTrace) {
      debugPrint('分类同步失败: $e');
      effects.reportError('分类同步失败', e, stackTrace);
      effects.addScheduleStatus('分类同步失败: $e');
      final result = SyncOperationResult.failed(
        '分类同步失败：$e',
        pendingUploadCount: 1,
      );
      effects.reportSyncResult(
        SyncModule.categories,
        result,
        scope: userCode,
        source: '日程页',
      );
      return result;
    } finally {
      categoriesSyncing = false;
    }
  }

  /// 从 Gitee 拉取当前身份的分类并合并到本地（只拉不推）。
  ///
  /// 普通后台恢复使用冷却时间，手动同步和身份切换可以强制刷新。
  /// null 表示这次没有真正发起远端请求（未就绪、冷却中或已有任务）。
  Future<SyncOperationResult?> pullCategoriesResult({bool force = false}) async {
    if (!effects.isScheduleIdentityReady() ||
        effects.identityMutationInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewEnabled() ||
        effects.remoteViewTransitionInProgress() ||
        !effects.hasSelectedScheduleUser()) {
      return null;
    }

    final userCode = effects.currentUserCode();
    final now = DateTime.now();
    if (!force &&
        lastCategoryPullAt != null &&
        lastCategoryPullUserCode == userCode &&
        now.difference(lastCategoryPullAt!) < categoryPullCooldown) {
      return null;
    }
    if (categoriesSyncing) return null;

    final hadPending = hasPendingCategoriesUpload;
    categoriesSyncing = true;
    try {
      final token = await categoryDependencies.loadToken();
      if (!_canContinueCategoryPull(userCode) ||
          token == null ||
          token.isEmpty) {
        return const SyncOperationResult.offline(
          '分类远端未连接，本地修改会保留',
          pendingUploadCount: 1,
        );
      }

      // 记录请求时间而不是成功时间，避免网络失败时连续恢复前台造成重试风暴。
      lastCategoryPullAt = DateTime.now();
      lastCategoryPullUserCode = userCode;
      final pullResult = await categoryDependencies.pullCategories(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueCategoryPull(userCode)) return null;
      if (!pullResult.success || pullResult.content == null) {
        log.warning(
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

      final localCategories = categories.syncable(categories.categories);
      final localCategoryNormalization =
          normalizeCategoriesForStorage(localCategories);
      final localDoc = CategoryDocument(
        updatedAt: categories.docUpdatedAt,
        categories: localCategories,
        deletedCategories: Map.from(categories.deletedCategories),
      );
      final remoteDoc = parseCategoryDocument(pullResult.content);
      final remoteCategoryNormalization =
          normalizeCategoriesForStorage(remoteDoc.categories);
      final merged = mergeCategoryDocuments(local: localDoc, remote: remoteDoc);
      final localIdRemap = buildCategoryIdRemap(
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
        log.warning(
          '分类拉取结果未应用：$userCode（同步状态已变化）',
          source: 'schedule_sync',
        );
        return const SyncOperationResult.failed(
          '分类同步状态已变化，本地结果未应用',
          pendingUploadCount: 1,
        );
      }
      log.info(
        '分类拉取成功：$userCode（远端 ${remoteDoc.categories.length} 个，合并后 ${merged.categories.length} 个）',
        source: 'schedule_sync',
      );
      if (hadPending || categoriesPending) {
        // 启动恢复时 pending 可能只存在同步状态中心；本次拉取没有完成
        // 上传，不能让同步中心把本地修改误显示成已完成。
        categoriesPending = true;
        categories.userCode = userCode;
      }
      if (repairNeeded) {
        return const SyncOperationResult.success(
          message: '分类已拉取，修复内容待上传',
          pendingUploadCount: 1,
        );
      }
      if (hadPending || categoriesPending) {
        return const SyncOperationResult.pending(
          '分类已拉取，本地修改仍待上传',
          pendingUploadCount: 1,
        );
      }
      return const SyncOperationResult.success(message: '分类同步完成');
    } catch (e, stackTrace) {
      debugPrint('分类拉取失败: $e');
      effects.reportError('分类拉取失败', e, stackTrace);
      return SyncOperationResult.failed('分类同步失败：$e');
    } finally {
      categoriesSyncing = false;
    }
  }

  Future<bool> pullCategories({bool force = false}) async {
    final result = await pullCategoriesResult(force: force);
    // null 表示这次没有真正发起远端请求（未就绪、冷却中或已有任务），
    // 不应该把它记成一次成功或失败。
    if (result == null) return false;
    effects.reportSyncResult(
      SyncModule.categories,
      result,
      scope: effects.scheduleSyncScope(),
      source: '日程页',
    );
    return result.succeeded;
  }

  bool _hasCategoryNameConflict(
    Iterable<Category> left,
    Iterable<Category> right,
  ) =>
      CategoryState.hasNameConflict(left, right);

  /// 将合并结果写回本地分类状态并持久化。
  bool _applyMergedCategories(
    CategoryDocument merged, {
    bool scheduleRemoteRepair = false,
  }) {
    if (!effects.isScheduleReady() ||
        effects.overwriteCleanupInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return false;
    }
    final previousCategories = List<Category>.from(categories.categories);
    final normalized = normalizeCategoriesForStorage(merged.categories);
    final idRemap = buildCategoryIdRemap(
      previousCategories,
      normalized.categories,
    );
    categoryReferences.remapCategoryReferences(idRemap);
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
        categoryController.upsertDeletedRelation(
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
      for (final child in <String>{
        ...previous.subCategories,
        ...previous.hiddenSubCategories,
      }.difference(survivingChildren)) {
        categoryController.upsertDeletedRelation(
          categoryId: previous.id,
          parentName: next?.name ?? previous.name,
          eventName: child,
          isParentEvent: false,
          deletedAt: timestamp,
        );
      }
    }
    categories.categories = List<Category>.from(normalized.categories);
    // 合并结果来自远端文档、不含本机「临时」占位，这里补回本机入口。
    effects.ensureTempCategory(nowMs: DateTime.now().millisecondsSinceEpoch);
    effects.partitionArchivedLast();
    categories.deletedCategories
      ..clear()
      ..addAll(merged.deletedCategories);
    effects.invalidateCategoryCaches();
    categoryController.removeDeletedRelationsForLiveLabels();
    categories.docUpdatedAt = merged.updatedAt;
    effects.markCategoriesChanged();
    if (scheduleRemoteRepair) markCategoriesPending();
    effects.saveData();
    effects.notify();
    return true;
  }
}
