import '../contracts/sync_actions.dart';
import '../models/feishu_calendar_models.dart';
import '../models/sync_center_state.dart';
import '../services/schedule_persistence_service.dart';
import 'feishu_sync_coordinator.dart';
import 'google_calendar_sync_coordinator.dart';
import 'identity_coordinator.dart';
import 'remote_view_toggle_coordinator.dart';
import 'sync_coordinator.dart';

/// 同步动作面：只负责「触发同步/保存重试」，不持有任何状态。
///
/// 这些动作分散在日历、身份设置、远程视图、飞书、生命周期与本地保存六个
/// 协调器里；以前门面逐个转发，等于让它在实现十几个契约之外又多背一层
/// 无逻辑的表面。现在由这个类按契约组合，组合根只注册它。
class SyncActionsFacade implements SyncActions {
  SyncActionsFacade({
    required this.googleCalendarSync,
    required this.googleSettings,
    required this.remoteViewToggle,
    required this.feishu,
    required this.lifecycle,
    required this.localSave,
  });

  final GoogleCalendarSyncCoordinator googleCalendarSync;
  final GoogleSettingsCoordinator googleSettings;
  final RemoteViewToggleCoordinator remoteViewToggle;
  final FeishuSyncCoordinator feishu;
  final AppLifecycleSyncCoordinator lifecycle;
  final SchedulePersistenceService localSave;

  @override
  Future<SyncOperationResult?> synchronizeCalendar({bool delay = false}) =>
      googleCalendarSync.synchronizeCalendar(delay: delay);

  @override
  Future<bool> setGoogleCalendarSyncEnabled(bool enabled) =>
      googleSettings.setGoogleCalendarSyncEnabled(enabled);

  @override
  Future<void> toggleRemoteScheduleView() =>
      remoteViewToggle.toggleRemoteScheduleView();

  @override
  Future<void> refreshFeishuAutoSyncFromStore() => feishu.refreshFromStore();

  @override
  Future<void> setFeishuAutoSyncEnabled(bool enabled) =>
      feishu.setEnabled(enabled);

  @override
  Future<void> resumeFeishuSyncAfterAuth() => feishu.resumeAfterAuth();

  @override
  Future<FeishuSyncSummary?> syncFeishuRecentDays({int days = 7}) =>
      feishu.syncRecentDays(days: days);

  @override
  Future<FeishuSyncSummary?> syncFeishuAllRecordedDays() =>
      feishu.syncAllRecordedDays();

  @override
  Future<void> onAppBackgrounded() => lifecycle.onAppBackgrounded();

  @override
  Future<void> onAppResumed() => lifecycle.onAppResumed();

  @override
  Future<bool> retryLocalSave() => localSave.save();
}
