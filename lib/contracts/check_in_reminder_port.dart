import '../models/check_in_goal.dart';
import '../models/check_in_reminder.dart';

/// 打卡目标提醒在界面上的能力：按目标读写设置、删除与跟随目标变更。
abstract interface class CheckInReminderPort {
  String get logSource;

  Future<CheckInReminderSettings> loadSettings(String goalId);

  Future<CheckInReminderResult> saveSettings(CheckInReminderSettings settings);

  Future<void> removeSettings(String goalId);

  Future<void> syncGoal(CheckInGoal goal);

  Future<Set<String>> reconcile({
    List<CheckInGoal>? allGoals,
    bool force = false,
  });
}
