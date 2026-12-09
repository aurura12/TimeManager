import '../contracts/time_block_reminder_port.dart';
import '../models/time_block_reminder.dart';
import 'time_block_reminder_service.dart';

/// 转发现有静态提醒服务；debounce、串行队列与通知 id 去重保持不变。
class TimeBlockReminderAdapter implements TimeBlockReminderPort {
  const TimeBlockReminderAdapter();

  @override
  String get logSource => TimeBlockReminderService.logSource;

  @override
  Future<TimeBlockReminderStatus> initialize() =>
      TimeBlockReminderService.initialize();

  @override
  Future<TimeBlockReminderStatus> loadStatus() =>
      TimeBlockReminderService.loadStatus();

  @override
  Future<TimeBlockReminderStatus> saveSettings(TimeBlockReminderSettings next) =>
      TimeBlockReminderService.saveSettings(next);

  @override
  Future<TimeBlockReminderStatus> reconcile({
    bool force = false,
    TimeBlockReminderTrigger trigger = TimeBlockReminderTrigger.manual,
  }) =>
      TimeBlockReminderService.reconcile(force: force, trigger: trigger);

  @override
  Future<TimeBlockReminderStatus> requestPermissions() =>
      TimeBlockReminderService.requestPermissions();

  @override
  Future<void> openSystemSettings() =>
      TimeBlockReminderService.openSystemSettings();

  @override
  Future<TimeBlockReminderStatus> sendTestNotification() =>
      TimeBlockReminderService.sendTestNotification();
}
