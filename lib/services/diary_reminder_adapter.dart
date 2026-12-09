import '../contracts/diary_reminder_port.dart';
import '../models/diary_reminder.dart';
import 'diary_reminder_service.dart';

/// 转发现有静态提醒服务；初始化去重与通知 id 仍由原服务持有。
class DiaryReminderAdapter implements DiaryReminderPort {
  const DiaryReminderAdapter();

  @override
  String get logSource => DiaryReminderService.logSource;

  @override
  Future<DiaryReminderStatus> initialize() => DiaryReminderService.initialize();

  @override
  Future<DiaryReminderStatus> loadStatus() => DiaryReminderService.loadStatus();

  @override
  Future<DiaryReminderStatus> saveSettings(DiaryReminderSettings next) =>
      DiaryReminderService.saveSettings(next);

  @override
  Future<DiaryReminderStatus> ensureScheduled({bool force = false}) =>
      DiaryReminderService.ensureScheduled(force: force);

  @override
  Future<DiaryReminderStatus> requestPermissions() =>
      DiaryReminderService.requestPermissions();

  @override
  Future<void> openSystemSettings() =>
      DiaryReminderService.openSystemSettings();

  @override
  Future<DiaryReminderStatus> sendTestNotification() =>
      DiaryReminderService.sendTestNotification();
}
