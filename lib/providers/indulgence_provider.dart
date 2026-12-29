import '../models/daily_time_record.dart';
import '../models/diary_kind.dart';
import '../models/sync_center_state.dart';
import '../services/daily_record_local_store.dart';
import '../services/daily_record_sync_dependencies.dart';
import '../services/sync_status_coordinator.dart';
import 'daily_record_provider.dart';

class IndulgenceProvider extends DailyRecordProvider {
  static const folder = 'indulgence';

  IndulgenceProvider({
    super.clock,
    super.syncDependencies,
    super.statusCoordinator,
    super.autoSync,
    DailyRecordLocalStore? store,
  }) : super(
          module: SyncModule.indulgence,
          sharedOwner: DiaryKind.g,
          directory: folder,
          store:
              store ?? DailyRecordLocalStore(baseKey: 'indulgence_records_v1'),
        );

  factory IndulgenceProvider.production(SyncStatusCoordinator coordinator) =>
      IndulgenceProvider(
        statusCoordinator: coordinator,
        syncDependencies:
            DailyRecordSyncDependencies.production(directory: folder),
      );

  Future<void> markToday(DiaryKind kind) =>
      record(now, expectedKind: kind, replaceExisting: false);

  int last30Days(DateTime today) => recordsInRange(
        start: DateTime(today.year, today.month, today.day - 29),
        end: today,
      ).length;

  Map<String, List<DailyTimeRecord>> monthlyRecords(DateTime today) {
    final months = <String, List<DailyTimeRecord>>{};
    for (final record in recordsInRange(end: today)) {
      (months[record.dateKey.substring(0, 7)] ??= []).add(record);
    }
    return months;
  }
}
