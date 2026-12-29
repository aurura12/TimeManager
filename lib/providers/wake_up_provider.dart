import 'daily_record_provider.dart';
import '../models/sync_center_state.dart';

class WakeUpProvider extends DailyRecordProvider {
  WakeUpProvider({
    super.store,
    super.clock,
    super.syncDependencies,
    super.statusCoordinator,
    super.autoSync,
    super.syncDebounce,
    super.autoRefreshInterval,
  }) : super(module: SyncModule.wakeUp, directory: 'wake_up');

  int? averageMinute(DateTime today) {
    final recent = recentRecords(today);
    if (recent.isEmpty) return null;
    return (recent.fold<int>(0, (sum, record) => sum + record.minuteOfDay) /
            recent.length)
        .round();
  }
}
