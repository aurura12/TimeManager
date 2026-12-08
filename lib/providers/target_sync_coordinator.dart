import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import '../models/sync_center_state.dart';
import '../models/target_state.dart';
import '../services/app_log_service.dart';
import '../services/target_document_merge.dart';
import '../services/target_sync_dependencies.dart';

/// 目标 Gitee 同步需要的宿主端口。
///
/// 只保留目标这一半用到的门禁、状态上报与写回动作；分类侧的端口不在这里，
/// 两边不再共享一个 38 字段的巨型 Effects。
class TargetSyncEffects {
  const TargetSyncEffects({
    required this.isScheduleReady,
    required this.isScheduleIdentityReady,
    required this.isDisposed,
    required this.scheduleUserLoadFinished,
    required this.identityMutationInProgress,
    required this.overwriteJournalCleanupPending,
    required this.overwriteInProgress,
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
    required this.reportError,
    required this.saveData,
    required this.notify,
    required this.invalidateTargetStats,
    required this.markTargetsDirty,
  });

  final bool Function() isScheduleReady;
  final bool Function() isScheduleIdentityReady;
  final bool Function() isDisposed;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() identityMutationInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() overwriteInProgress;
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
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final void Function() saveData;
  final void Function() notify;
  final void Function() invalidateTargetStats;
  final void Function() markTargetsDirty;
}

/// 目标域的 Gitee 同步流程与待上传状态。
///
/// 状态容器由宿主注入并与门面共享；流程只依赖注入的依赖对象与本类的 Effects，
/// 可以脱离 TimeProvider 单测。
class TargetSyncCoordinator {
  TargetSyncCoordinator({
    required this.effects,
    required this.targets,
    required this.targetDependencies,
    required this.debounce,
    required this.log,
  });

  final TargetSyncEffects effects;
  final TargetState targets;
  final TargetSyncDependencies targetDependencies;
  final Duration debounce;
  final AppLogService log;

  Timer? targetsTimer;
  bool targetsSyncing = false;
  bool targetsPending = false;

  bool get hasPendingTargetsUpload =>
      targetsPending ||
      targetsTimer != null ||
      effects.statusPendingCount(SyncModule.targets) > 0;

  bool _canContinueTargetSync(String selectedUserCode) {
    return effects.isScheduleIdentityReady() &&
        !effects.isDisposed() &&
        !effects.overwriteJournalCleanupPending() &&
        !effects.overwriteInProgress() &&
        !effects.overwriteCleanupInProgress() &&
        !effects.identityMutationInProgress() &&
        !effects.remoteViewTransitionInProgress() &&
        !effects.remoteViewEnabled() &&
        effects.hasSelectedScheduleUser() &&
        effects.currentUserCode() == selectedUserCode;
  }

  void _scheduleTargetsRetry() {
    if (effects.isDisposed() || !targetsPending) return;
    targetsTimer?.cancel();
    targetsTimer = Timer(const Duration(milliseconds: 100), () {
      targetsTimer = null;
      unawaited(syncTargets());
    });
  }

  /// 标记目标已修改：使用现有 Gitee 防抖时间，避免连续编辑产生多个提交。
  void markTargetsPending() {
    if (!effects.isScheduleReady() ||
        !effects.scheduleUserLoadFinished() ||
        !effects.hasSelectedScheduleUser() ||
        effects.overwriteJournalCleanupPending() ||
        effects.overwriteInProgress() ||
        effects.overwriteCleanupInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return;
    }
    targetsPending = true;
    targets.userCode = effects.currentUserCode();
    effects.reportSyncPending(
      SyncModule.targets,
      uploadCount: 1,
      message: '有目标修改待上传',
      source: '目标页',
    );
    targetsTimer?.cancel();
    targetsTimer = Timer(debounce, () {
      targetsTimer = null;
      unawaited(syncTargets());
    });
  }

  /// 将本地目标与远端合并后推送。远端请求失败时保留 pending，绝不推送。
  Future<SyncOperationResult> syncTargets() async {
    final scope = effects.scheduleSyncScope();
    effects.reportSyncBegin(SyncModule.targets, scope: scope, source: '目标');
    final result = await _syncTargetsInternal();
    effects.reportSyncResult(
      SyncModule.targets,
      result,
      scope: scope,
      source: '目标',
    );
    return result;
  }

  Future<SyncOperationResult> _syncTargetsInternal() async {
    if (!effects.isScheduleIdentityReady() ||
        effects.overwriteJournalCleanupPending() ||
        effects.overwriteInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.hasSelectedScheduleUser() ||
        !targetsPending) {
      return const SyncOperationResult.offline('目标同步尚未准备好');
    }
    if (targetsSyncing) {
      _scheduleTargetsRetry();
      return const SyncOperationResult.busy('已有目标同步任务正在进行，请稍后再试');
    }

    targetsSyncing = true;
    final userCode =
        targets.userCode.isEmpty ? effects.currentUserCode() : targets.userCode;
    try {
      final token = await targetDependencies.loadToken();
      if (!_canContinueTargetSync(userCode) || token == null || token.isEmpty) {
        log.warning(
          '目标同步未开始：未配置同步 Token',
          source: 'target_sync',
        );
        return const SyncOperationResult.offline(
          '目标远端未连接，本地目标会保留',
          pendingUploadCount: 1,
        );
      }

      final pullResult = await targetDependencies.pullTargets(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueTargetSync(userCode)) {
        return const SyncOperationResult.offline('身份已切换，已取消本次目标同步');
      }
      if (!pullResult.success && !pullResult.notFound) {
        log.warning(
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
        log.warning(
          '目标同步失败：远端目标格式无效',
          source: 'target_sync',
        );
        return const SyncOperationResult.failed(
          '目标同步失败：远端目标格式无效',
          pendingUploadCount: 1,
        );
      }

      final localDoc = TargetDocument(
        updatedAt: targets.docUpdatedAt,
        targets: List.from(targets.targets),
        deletedTargets: Map.from(targets.deletedTargets),
      );
      final merged = mergeTargetDocuments(local: localDoc, remote: remoteDoc);
      if (targetDocumentsEquivalent(merged, remoteDoc)) {
        // 合并结果与远端业务内容一致时，只确认本地状态并清除待上传标记；
        // 不要因为 updated_at 每次重算而再次创建空提交。
        if (!targetDocumentsEquivalent(localDoc, merged)) {
          _applyMergedTargets(merged);
        }
        targetsPending = false;
        return const SyncOperationResult.success(message: '目标已确认与远端一致');
      }
      final pushResult = await targetDependencies.pushTargets(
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
        log.warning(
          '目标同步失败：${pushResult.error ?? '推送失败'}',
          source: 'target_sync',
        );
        return SyncOperationResult.failed(
          '目标同步失败：${pushResult.error ?? '推送失败'}',
          pendingUploadCount: 1,
        );
      }

      _applyMergedTargets(merged);
      targetsPending = false;
      log.info(
        '目标同步成功：$userCode（${merged.targets.length} 个）',
        source: 'target_sync',
      );
      return const SyncOperationResult.success(message: '目标同步完成');
    } catch (e, stackTrace) {
      debugPrint('目标同步失败: $e');
      effects.reportError('目标同步失败', e, stackTrace);
      return SyncOperationResult.failed(
        '目标同步失败，请稍后重试',
        pendingUploadCount: targetsPending ? 1 : 0,
      );
    } finally {
      targetsSyncing = false;
    }
  }

  /// 从 Gitee 拉取当前身份目标并与本地合并，不在此阶段推送。
  Future<SyncOperationResult> pullTargets() async {
    final scope = effects.scheduleSyncScope();
    effects.reportSyncBegin(SyncModule.targets, scope: scope, source: '目标');
    final result = await _pullTargetsInternal();
    effects.reportSyncResult(
      SyncModule.targets,
      result,
      scope: scope,
      source: '目标',
    );
    return result;
  }

  Future<SyncOperationResult> _pullTargetsInternal() async {
    if (!effects.isScheduleIdentityReady() ||
        effects.overwriteJournalCleanupPending() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled() ||
        !effects.hasSelectedScheduleUser()) {
      return const SyncOperationResult.offline('目标同步尚未准备好');
    }
    // 身份切换可能发生在旧身份的拉取尚未结束时。不要丢掉新身份的拉取请求，
    // 等当前请求释放锁后重新按当前身份执行。
    if (targetsSyncing) {
      Future<void>.delayed(const Duration(milliseconds: 100), () {
        if (!effects.isDisposed()) unawaited(pullTargets());
      });
      return const SyncOperationResult.busy('已有目标同步任务正在进行，请稍后再试');
    }

    final hadPending = hasPendingTargetsUpload;
    targetsSyncing = true;
    final userCode = effects.currentUserCode();
    try {
      final token = await targetDependencies.loadToken();
      if (!_canContinueTargetSync(userCode) || token == null || token.isEmpty) {
        log.warning(
          '目标拉取未开始：未配置同步 Token',
          source: 'target_sync',
        );
        return const SyncOperationResult.offline('目标远端未连接，本地目标会保留');
      }

      final pullResult = await targetDependencies.pullTargets(
        token: token,
        userCode: userCode,
      );
      if (!_canContinueTargetSync(userCode)) {
        return const SyncOperationResult.offline('身份已切换，已取消本次目标同步');
      }
      if (pullResult.notFound) {
        log.warning('目标拉取无数据：$userCode', source: 'target_sync');
        // 升级到支持目标同步的版本后，若本地已有目标而远端文件尚未创建，
        // 允许后续同步把本地目标作为首份文档上传；空本地数据不主动建空文件。
        if (hadPending ||
            targets.targets.isNotEmpty ||
            targets.deletedTargets.isNotEmpty) {
          if (hadPending) {
            targetsPending = true;
            targets.userCode = userCode;
          } else {
            markTargetsPending();
          }
          return const SyncOperationResult.pending(
            '远端暂无目标文件，已保留本地目标待上传',
            pendingUploadCount: 1,
          );
        }
        return const SyncOperationResult.success(message: '暂无目标需要同步');
      }
      if (!pullResult.success || pullResult.content == null) {
        log.warning(
          '目标拉取失败：${pullResult.error ?? '远端目标不可用'}',
          source: 'target_sync',
        );
        return SyncOperationResult.failed(
          '目标同步失败：${pullResult.error ?? '远端目标不可用'}',
          pendingUploadCount: hadPending || targetsPending ? 1 : 0,
        );
      }

      final remoteDoc = parseTargetDocument(pullResult.content);
      if (!remoteDoc.isValid) {
        log.warning(
          '目标拉取失败：远端目标格式无效',
          source: 'target_sync',
        );
        return const SyncOperationResult.failed('目标同步失败：远端目标格式无效');
      }
      final localDoc = TargetDocument(
        updatedAt: targets.docUpdatedAt,
        targets: List.from(targets.targets),
        deletedTargets: Map.from(targets.deletedTargets),
      );
      final merged = mergeTargetDocuments(local: localDoc, remote: remoteDoc);
      _applyMergedTargets(merged);
      if (hadPending || targetsPending) {
        // 启动恢复时 pending 可能只存在同步状态中心，不能因为本次只做
        // 了拉取就把它误判为已完成；后续同步中心仍需执行上传。
        targetsPending = true;
        targets.userCode = userCode;
      }
      log.info(
        '目标拉取成功：$userCode（远端 ${remoteDoc.targets.length} 个，合并后 ${merged.targets.length} 个）',
        source: 'target_sync',
      );
      return hadPending || targetsPending
          ? const SyncOperationResult.pending(
              '目标已拉取，本地修改仍待上传',
              pendingUploadCount: 1,
            )
          : const SyncOperationResult.success(message: '目标同步完成');
    } catch (e, stackTrace) {
      debugPrint('目标拉取失败: $e');
      effects.reportError('目标拉取失败', e, stackTrace);
      return SyncOperationResult.failed(
        '目标同步失败，请稍后重试',
        pendingUploadCount: hadPending || targetsPending ? 1 : 0,
      );
    } finally {
      targetsSyncing = false;
    }
  }

  void _applyMergedTargets(TargetDocument merged) {
    if (!effects.isScheduleIdentityReady() ||
        effects.overwriteCleanupInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return;
    }
    targets.targets
      ..clear()
      ..addAll(merged.targets);
    targets.deletedTargets
      ..clear()
      ..addAll(merged.deletedTargets);
    targets.docUpdatedAt = merged.updatedAt;
    effects.markTargetsDirty();
    effects.saveData();
    effects.invalidateTargetStats();
    effects.notify();
  }
}
