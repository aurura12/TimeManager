import '../models/sync_center_state.dart';

/// 待推送队列需要的宿主端口：门禁、身份、持久化标记与状态上报。
class PushQueueEffects {
  const PushQueueEffects({
    required this.isScheduleReady,
    required this.overwriteJournalCleanupPending,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.remoteViewTransitionInProgress,
    required this.remoteViewEnabled,
    required this.hasSelectedScheduleUser,
    required this.currentDateKey,
    required this.scheduleUserCode,
    required this.pendingGiteeDates,
    required this.markGiteePending,
    required this.clearGiteePending,
    required this.setSyncDirty,
    required this.reportPending,
    required this.notify,
    required this.saveData,
  });

  final bool Function() isScheduleReady;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() remoteViewTransitionInProgress;
  final bool Function() remoteViewEnabled;
  final bool Function() hasSelectedScheduleUser;
  final String Function() currentDateKey;
  final String Function() scheduleUserCode;
  final Set<String> Function() pendingGiteeDates;
  final void Function(String dateKey) markGiteePending;
  final void Function(String dateKey) clearGiteePending;
  final void Function() setSyncDirty;
  final void Function(
    SyncModule module, {
    required int uploadCount,
    String? message,
    String source,
  }) reportPending;
  final void Function() notify;
  final void Function() saveData;
}

/// 待推送队列：日期集合、修订号与身份归属。
///
/// 这里只做「标记 / 清除 / 保留」三件事，不排定时器、不发请求；
/// 何时真正推送由 [GiteeSchedulePushCoordinator] 决定。
class SchedulePushQueue {
  SchedulePushQueue({required this.effects});

  final PushQueueEffects effects;

  final Set<String> pendingDates = {};
  final Map<String, int> revisions = {};
  final Map<String, Set<String>> owners = {};

  bool get hasPendingUpload => pendingDates.isNotEmpty;

  int get pendingUploadCount => <String>{
        ...pendingDates,
        ...effects.pendingGiteeDates(),
      }.length;

  bool get canMarkPending =>
      effects.isScheduleReady() &&
      !effects.overwriteJournalCleanupPending() &&
      !effects.overwriteInProgress() &&
      !effects.overwriteCleanupInProgress() &&
      !effects.remoteViewTransitionInProgress() &&
      !effects.remoteViewEnabled();

  /// 加入队列并递增修订号；被门禁挡下时返回 false。
  bool markPending(String dateKey) {
    if (!canMarkPending) return false;
    pendingDates.add(dateKey);
    revisions[dateKey] = (revisions[dateKey] ?? 0) + 1;
    effects.reportPending(
      SyncModule.schedule,
      uploadCount: pendingUploadCount,
      message: '有日程修改待上传',
      source: '日程页',
    );
    return true;
  }

  void retainPending(String dateKey) {
    pendingDates.add(dateKey);
    recordOwner(dateKey);
    effects.markGiteePending(dateKey);
    effects.setSyncDirty();
  }

  void markPendingWithoutScheduling(String dateKey) {
    // 归属必须先记：这一天可能已经在共享队列里（属于别的身份），
    // 但当前身份同样欠着它——比如远端文件被删时也要能自动重建。
    recordOwner(dateKey);
    // PendingSyncState.giteeDates 是不可变视图，必须走 markGitee。
    if (effects.pendingGiteeDates().contains(dateKey)) return;
    effects.markGiteePending(dateKey);
    effects.setSyncDirty();
  }

  /// 记下这个待同步日期属于哪个身份。
  void recordOwner(String dateKey) {
    if (!effects.hasSelectedScheduleUser()) return;
    final ownerSet = owners.putIfAbsent(dateKey, () => <String>{});
    if (!ownerSet.add(effects.scheduleUserCode())) return;
    effects.setSyncDirty();
  }

  ({bool removed, bool empty}) releaseOwner(
    String dateKey,
    String userCode,
  ) {
    final ownerSet = owners[dateKey];
    if (ownerSet == null) return (removed: false, empty: true);
    final removed = ownerSet.remove(userCode);
    if (ownerSet.isEmpty) owners.remove(dateKey);
    return (removed: removed, empty: ownerSet.isEmpty);
  }

  void clearPendingWithoutScheduling(
    String dateKey, {
    String? userCode,
  }) {
    final release = releaseOwner(dateKey, userCode ?? effects.scheduleUserCode());
    var changed = pendingDates.remove(dateKey) || release.removed;
    if (release.empty && effects.pendingGiteeDates().contains(dateKey)) {
      effects.clearGiteePending(dateKey);
      changed = true;
    }
    if (changed) effects.setSyncDirty();
  }

  /// 清除某天在 [userCode] 下的待推送状态；仍有其它身份欠着时保留在队列里。
  void clearPendingForDate([String? dateKey, String? userCode]) {
    if (!effects.isScheduleReady() ||
        effects.overwriteCleanupInProgress() ||
        effects.remoteViewTransitionInProgress() ||
        effects.remoteViewEnabled()) {
      return;
    }
    final key = dateKey ?? effects.currentDateKey();
    final release = releaseOwner(key, userCode ?? effects.scheduleUserCode());
    var changed = release.removed;
    if (release.empty && effects.pendingGiteeDates().contains(key)) {
      effects.clearGiteePending(key);
      changed = true;
    }
    if (!changed) return;
    effects.setSyncDirty();
    effects.notify();
    effects.saveData();
  }
}