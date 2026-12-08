import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import '../services/app_log_service.dart';
import '../services/schedule_check_planner.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_overwrite.dart';
import '../services/schedule_sync_dependencies.dart';
import '../services/schedule_sync_manifest_store.dart';
import '../utils/local_day_range.dart';

/// 前台轮询与跨日推进需要的宿主端口。
class ForegroundRefreshEffects {
  const ForegroundRefreshEffects({
    required this.isDisposed,
    required this.initializationFailed,
    required this.initialLoadFinished,
    required this.scheduleUserLoadFinished,
    required this.isAppForeground,
    required this.remoteViewEnabled,
    required this.remoteViewTransitionInProgress,
    required this.hasSelectedScheduleUser,
    required this.currentUserCode,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.overwriteJournalCleanupPending,
    required this.identityMutationInProgress,
    required this.hasScheduleSyncInFlight,
    required this.isAnyScheduleSyncBlocked,
    required this.allowScheduleNavigation,
    required this.usesDesktopScheduleView,
    required this.canContinueScheduleSync,
    required this.currentDate,
    required this.dateKeyOf,
    required this.normalizeDateKey,
    required this.scheduleDatesForView,
    required this.goToDate,
    required this.syncChecking,
    required this.setSyncChecking,
    required this.pullRevision,
    required this.bumpPullRevision,
    required this.pendingGiteeDates,
    required this.pendingGiteeOwners,
    required this.pendingGiteeKeys,
    required this.markScheduleGiteePendingWithoutScheduling,
    required this.flushPendingGiteeSync,
    required this.pullDay,
    required this.pullScheduleDate,
    required this.pullRemoteViewSchedules,
    required this.setSyncDirty,
    required this.saveData,
    required this.notify,
    required this.logInfo,
    required this.onScheduleCommitted,
    required this.autoRefreshInterval,
  });

  final bool Function() isDisposed;
  final bool Function() initializationFailed;
  final bool Function() initialLoadFinished;
  final bool Function() scheduleUserLoadFinished;
  final bool Function() isAppForeground;
  final bool Function() remoteViewEnabled;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() hasSelectedScheduleUser;
  final String Function() currentUserCode;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() identityMutationInProgress;
  final bool Function() hasScheduleSyncInFlight;
  final bool Function() isAnyScheduleSyncBlocked;
  final bool Function() allowScheduleNavigation;
  final bool Function() usesDesktopScheduleView;
  final bool Function(String userCode) canContinueScheduleSync;
  final DateTime Function() currentDate;
  final String Function(DateTime date) dateKeyOf;
  final String Function(String raw) normalizeDateKey;
  final List<DateTime> Function(DateTime date, {required bool desktop})
      scheduleDatesForView;
  final void Function(DateTime date) goToDate;
  final bool Function() syncChecking;
  final void Function(bool value) setSyncChecking;
  final int Function() pullRevision;
  final int Function() bumpPullRevision;
  final Set<String> Function() pendingGiteeDates;
  final Map<String, Set<String>> Function() pendingGiteeOwners;
  final Set<String> Function() pendingGiteeKeys;
  final void Function(String dateKey) markScheduleGiteePendingWithoutScheduling;
  final Future<void> Function() flushPendingGiteeSync;
  final Future<({bool success, bool changed, String? sha})> Function(
    String token,
    String dateKey, {
    required String userCode,
  }) pullDay;
  final Future<void> Function(
    DateTime date, {
    required int requestRevision,
    required bool showProgress,
  }) pullScheduleDate;
  final void Function({
    required int requestRevision,
    required bool showProgress,
  }) pullRemoteViewSchedules;
  final void Function() setSyncDirty;
  final Future<bool> Function() saveData;
  final void Function() notify;
  final void Function(String message, {String source}) logInfo;
  final void Function() onScheduleCommitted;
  final Duration? Function() autoRefreshInterval;
}

/// 前台日程轮询、跨日推进与切日后的补拉。
///
/// 定时器、在途 future 与跨日基线由本协调器持有；远端读写与同步队列通过
/// [ForegroundRefreshEffects] 注入，不认识 TimeProvider。
class ForegroundRefreshCoordinator {
  ForegroundRefreshCoordinator({
    required this.effects,
    required this.days,
    required this.dependencies,
    required this.log,
  }) : lastKnownToday = localDayOf(effects.currentDate());

  final ForegroundRefreshEffects effects;
  final ScheduleDayStore days;
  final ScheduleSyncDependencies dependencies;
  final AppLogService log;

  Timer? autoRefreshTimer;
  Future<bool>? autoRefreshInFlight;
  bool backgroundFlushOwed = false;
  DateTime lastKnownToday;

  bool get hasAutoRefreshTimer => autoRefreshTimer != null;

  void stopAutoRefreshTimer() {
    autoRefreshTimer?.cancel();
    autoRefreshTimer = null;
  }

  /// 前台日程自动刷新定时器（桌面与手机共用；间隔为 null 时关闭）。
  /// 定时器只在 App 前台运行，切后台由宿主取消。
  void ensureAutoRefreshTimer() {
    final interval = effects.autoRefreshInterval();
    if (interval == null) return;
    if (!effects.isAppForeground()) return;
    if (effects.isDisposed() ||
        effects.initializationFailed() ||
        !effects.initialLoadFinished()) {
      return;
    }
    autoRefreshTimer ??= Timer.periodic(interval, (_) {
      unawaited(refreshSchedulesFromRemote());
    });
  }

  /// 前台轮询 / 回到前台时的轻量日程刷新。
  ///
  /// 只检查当前视图可见日期（桌面 3 天 / 手机 1 天）：先做一次远端 SHA 列表
  /// 请求，仅当某天的远端 SHA、本地指纹或已知状态变化时才下载正文并合并。
  /// 远端与本地完全一致时不下载正文、不落盘、不通知 UI，因此每 60 秒轮询
  /// 也不产生可感知开销。返回是否有本地内容被更新。
  Future<bool> refreshSchedulesFromRemote() {
    final future = _runBackgroundRefresh();
    autoRefreshInFlight = future;
    future.whenComplete(() {
      if (identical(autoRefreshInFlight, future)) autoRefreshInFlight = null;
    });
    return future;
  }

  /// 只在用户没有主动翻到历史日期时跟随；返回是否真的切换。
  ///
  /// 导航被身份切换 / 覆盖恢复挡住时返回 false 且不更新基线，下次检查会重试。
  bool advanceToTodayIfNeeded({DateTime? now}) {
    if (effects.isDisposed() || effects.initializationFailed()) return false;
    final today = localDayOf(now ?? DateTime.now());
    final previousToday = lastKnownToday;
    if (isSameLocalDay(today, previousToday)) return false;
    if (!isSameLocalDay(effects.currentDate(), previousToday)) {
      // 用户停留在历史日期：只推进基线，避免之后每一轮都重复判断。
      lastKnownToday = today;
      return false;
    }
    if (!effects.allowScheduleNavigation()) return false;
    lastKnownToday = today;
    effects.goToDate(today);
    effects.onScheduleCommitted();
    return true;
  }

  /// 各平台切日/初始化后的日程拉取：
  /// 远程视图开启时拉取对方可见日期；否则拉取当前日期"自己身份"的日程并合并（union）。
  /// Windows 拉取三列，Android 拉取当前选中日，失败静默，不打断用户操作。
  void pullOwnScheduleOnDateChange() {
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished() ||
        effects.initializationFailed()) {
      return;
    }
    if (!effects.hasSelectedScheduleUser()) return;
    final requestRevision = effects.bumpPullRevision();
    if (effects.remoteViewEnabled()) {
      effects.pullRemoteViewSchedules(
        requestRevision: requestRevision,
        showProgress: false,
      );
    } else {
      for (final date in _visibleDates()) {
        unawaited(effects.pullScheduleDate(
          date,
          requestRevision: requestRevision,
          showProgress: false,
        ));
      }
    }
  }

  List<DateTime> _visibleDates() => effects.scheduleDatesForView(
        effects.currentDate(),
        desktop: effects.usesDesktopScheduleView(),
      );

  Future<bool> _runBackgroundRefresh() async {
    if (!effects.isAppForeground()) return false;
    if (!effects.initialLoadFinished() ||
        !effects.scheduleUserLoadFinished()) {
      return false;
    }
    if (effects.initializationFailed() || effects.isDisposed()) return false;
    if (effects.remoteViewEnabled() ||
        effects.remoteViewTransitionInProgress()) {
      return false;
    }
    if (!effects.hasSelectedScheduleUser()) return false;
    if (effects.overwriteInProgress() ||
        effects.overwriteCleanupInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.identityMutationInProgress()) {
      return false;
    }
    // 复用现有互斥标记避免并发；必须在设置标记之前判断，否则会把自己挡掉。
    if (effects.hasScheduleSyncInFlight()) return false;

    final selectedUserCode = effects.currentUserCode();
    final visibleDates =
        _visibleDates().map(effects.dateKeyOf).toSet();
    if (visibleDates.isEmpty) return false;

    effects.setSyncChecking(true);
    var localChanged = false;
    var remoteListReachable = false;
    try {
      final token = await dependencies.loadToken();
      if (!effects.canContinueScheduleSync(selectedUserCode) ||
          token == null ||
          token.isEmpty) {
        return false;
      }
      // 1) 一次廉价的远端文件列表（git tree），只取 SHA，不下载任何正文
      final listResult = await dependencies.listPaths(
        token: token,
        userCode: selectedUserCode,
      );
      if (!effects.canContinueScheduleSync(selectedUserCode) ||
          !listResult.success) {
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
      final localEntriesByDate = days.encodedDays(onlyDates: visibleDates);
      final previousManifest =
          await ScheduleSyncManifestStore.load(selectedUserCode);
      if (!effects.canContinueScheduleSync(selectedUserCode)) {
        return localChanged;
      }

      // 2) 只挑出远端 SHA / 本地指纹 / 已知状态发生变化的可见日期。
      //    完全一致时这里为空，后面一次正文请求都不会发出。
      final datesToInspect = <String>[
        for (final dateKey in visibleDates.toList()..sort())
          if (scheduleCheckNeedsInspection(
            dateKey: dateKey,
            previousManifest: previousManifest,
            remoteDates: freshRemoteDates,
            remoteShaByDate: freshRemoteShaByDate,
            localEntriesByDate: localEntriesByDate,
          ))
            dateKey,
      ];

      // 3) 逐日下载正文并双向合并。基线只记录"这一轮真的对过账"的日期。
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
        // 切后台后不再继续下载后续日期（那一次"有意补推"由宿主负责）。
        if (!effects.isAppForeground() ||
            !effects.canContinueScheduleSync(selectedUserCode)) {
          break;
        }
        final freshSha = freshRemoteShaByDate[dateKey];
        if (freshSha == null) {
          // 远端没有这一天：基线里原本存在过才入队待上传，避免把新身份的
          // 本地数据批量复制到对方命名空间。
          final vanished =
              previousManifest?.remoteDates.contains(dateKey) ?? false;
          remoteDates.remove(dateKey);
          remoteShaByDate.remove(dateKey);
          if (vanished) {
            pendingKinds[dateKey] = 'upload';
            effects.markScheduleGiteePendingWithoutScheduling(dateKey);
            pendingEnqueued = true;
          } else {
            pendingKinds.remove(dateKey);
          }
          reconciledDates.add(dateKey);
          continue;
        }
        final outcome = await effects.pullDay(
          token,
          dateKey,
          userCode: selectedUserCode,
        );
        if (!outcome.success) {
          // 正文没读到就绝不能记成"已对账"，留一个 error 标记让下一轮重试。
          pendingKinds[dateKey] = 'error';
          continue;
        }
        remoteDates.add(dateKey);
        // 优先用正文实际对应的 SHA，避免下一轮白下载一次。
        remoteShaByDate[dateKey] = outcome.sha ?? freshSha;
        pendingKinds.remove(dateKey);
        reconciledDates.add(dateKey);
        if (outcome.changed) localChanged = true;
      }

      // 只序列化本次真的对过账的日期（通常只有 1~3 天）
      final reconciledEntries =
          days.encodedDays(onlyDates: reconciledDates.toSet());
      for (final dateKey in reconciledDates) {
        localFingerprintByDate[dateKey] = scheduleEntriesFingerprint(
          reconciledEntries[dateKey] ?? const [],
        );
      }
      final knownDates = <String>{
        ...remoteDates,
        ...days.dateKeys.map(effects.normalizeDateKey),
        ...datesToInspect,
      };
      pendingKinds.removeWhere((dateKey, _) => !knownDates.contains(dateKey));

      // 4) 先落盘本地数据，再提交基线：本地保存失败时基线不能声称"已对账"。
      if (localChanged || pendingEnqueued) {
        effects.setSyncDirty();
        final saved = await effects.saveData();
        if (!effects.canContinueScheduleSync(selectedUserCode) || !saved) {
          return localChanged;
        }
        effects.notify();
        if (localChanged) {
          log.info('后台刷新日程：已更新可见日期', source: 'schedule_sync');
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
      // 轮询失败必须静默：走全局错误通道会让每 60 秒多一条错误日志。
      debugPrint('后台刷新日程失败: $error');
      return localChanged;
    } finally {
      effects.setSyncChecking(false);
      // 收尾的补推/补拉要求仍在前台；唯一例外是切后台那次"有意补推"被同步锁
      // 挡掉（backgroundFlushOwed），慢网络下不能永久丢掉。只有真的连上远端
      // 时才补推，断网重试会让每分钟都多一轮失败请求。
      if ((effects.isAppForeground() || backgroundFlushOwed) &&
          remoteListReachable &&
          !effects.isDisposed() &&
          !effects.initializationFailed() &&
          !effects.isAnyScheduleSyncBlocked()) {
        // 待同步日期重启后只恢复到持久化状态，这里补回内存队列；桌面端这个
        // 队列跨身份共享，只补推归属明确等于本次身份的日期。
        effects.pendingGiteeKeys().addAll(
              effects.pendingGiteeDates().where(
                    (dateKey) => effects
                        .pendingGiteeOwners()[dateKey]
                        ?.contains(selectedUserCode) ??
                    false,
                  ),
            );
        if (effects.pendingGiteeKeys().isNotEmpty) {
          // 必须 await：推送与拉取并发会交错修改槽位并落盘。
          await effects.flushPendingGiteeSync();
        } else {
          backgroundFlushOwed = false;
        }
      }
      // 轮询期间可见窗口变了：只补拉新露出来的日期，后台不发请求。
      if (effects.isAppForeground() &&
          !effects.isDisposed() &&
          effects.hasSelectedScheduleUser()) {
        final newVisibleDates = _visibleDates()
            .where((date) => !visibleDates.contains(effects.dateKeyOf(date)))
            .toList();
        if (newVisibleDates.isNotEmpty) {
          final requestRevision = effects.bumpPullRevision();
          for (final date in newVisibleDates) {
            unawaited(effects.pullScheduleDate(
              date,
              requestRevision: requestRevision,
              showProgress: false,
            ));
          }
        }
      }
    }
  }
}
