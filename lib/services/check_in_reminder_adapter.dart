import '../contracts/check_in_reminder_port.dart';
import '../models/check_in_goal.dart';
import '../models/check_in_reminder.dart';
import 'check_in_reminder_service.dart';

/// 转发现有静态提醒服务；按目标的 id 分配与指纹去重不变。
class CheckInReminderAdapter implements CheckInReminderPort {
  const CheckInReminderAdapter();

  @override
  String get logSource => CheckInReminderService.logSource;

  @override
  Future<CheckInReminderSettings> loadSettings(String goalId) =>
      CheckInReminderService.loadSettings(goalId);

  @override
  Future<CheckInReminderResult> saveSettings(CheckInReminderSettings settings) =>
      CheckInReminderService.saveSettings(settings);

  @override
  Future<void> removeSettings(String goalId) =>
      CheckInReminderService.removeSettings(goalId);

  @override
  Future<void> syncGoal(CheckInGoal goal) =>
      CheckInReminderService.syncGoal(goal);

  @override
  Future<Set<String>> reconcile({
    List<CheckInGoal>? allGoals,
    bool force = false,
  }) =>
      CheckInReminderService.reconcile(allGoals: allGoals, force: force);
}
