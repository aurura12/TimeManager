import '../models/time_block_reminder.dart';

/// 时间块提醒在界面上的能力：设置、重排、权限与测试通知。
abstract interface class TimeBlockReminderPort {
  String get logSource;

  Future<TimeBlockReminderStatus> initialize();

  Future<TimeBlockReminderStatus> loadStatus();

  Future<TimeBlockReminderStatus> saveSettings(TimeBlockReminderSettings next);

  Future<TimeBlockReminderStatus> reconcile({
    bool force = false,
    TimeBlockReminderTrigger trigger = TimeBlockReminderTrigger.manual,
  });

  Future<TimeBlockReminderStatus> requestPermissions();

  Future<void> openSystemSettings();

  Future<TimeBlockReminderStatus> sendTestNotification();
}
