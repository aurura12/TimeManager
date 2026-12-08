import '../models/feishu_calendar_models.dart';
import '../models/sync_center_state.dart';

/// 同步与本地保存故障恢复的动作面。
///
/// 状态读取走 [SyncStatusView] 与 [ShellStatusView]，这里只有「触发」。
abstract interface class SyncActions {
  Future<SyncOperationResult?> synchronizeCalendar({bool delay = false});

  Future<bool> setGoogleCalendarSyncEnabled(bool enabled);

  Future<void> toggleRemoteScheduleView();

  Future<void> refreshFeishuAutoSyncFromStore();

  Future<void> setFeishuAutoSyncEnabled(bool enabled);

  Future<void> resumeFeishuSyncAfterAuth();

  Future<FeishuSyncSummary?> syncFeishuRecentDays({int days = 7});

  Future<FeishuSyncSummary?> syncFeishuAllRecordedDays();

  Future<void> onAppBackgrounded();

  Future<void> onAppResumed();

  Future<bool> retryLocalSave();
}
