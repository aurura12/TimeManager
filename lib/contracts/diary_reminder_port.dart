import '../models/diary_reminder.dart';

/// 写日记提醒在界面上的能力：读状态、改设置、申请权限、发测试通知。
abstract interface class DiaryReminderPort {
  String get logSource;

  Future<DiaryReminderStatus> initialize();

  Future<DiaryReminderStatus> loadStatus();

  Future<DiaryReminderStatus> saveSettings(DiaryReminderSettings next);

  Future<DiaryReminderStatus> ensureScheduled({bool force = false});

  Future<DiaryReminderStatus> requestPermissions();

  Future<void> openSystemSettings();

  Future<DiaryReminderStatus> sendTestNotification();
}
