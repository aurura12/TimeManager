import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/providers/feishu_sync_coordinator.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/feishu_calendar_sync_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';

FeishuSyncCoordinator _coordinator({DiaryKind? kind}) =>
    FeishuSyncCoordinator(
      effects: FeishuSyncEffects(
        currentKind: () => kind,
        currentDate: () => DateTime(2026, 1, 1),
        dateKeyOf: (date) =>
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
        generateInitialSlots: () => List<TimeSlot>.generate(144, (i) => TimeSlot(hour: i ~/ 6, minute10: i % 6)),
        isAlive: () => true,
        remoteViewEnabled: () => false,
        onStateChanged: () {},
      ),
      pusher: FeishuCalendarSyncService(),
      log: AppLogService(),
      days: ScheduleDayStore(),
      debounce: const Duration(hours: 1),
      retryDelay: const Duration(hours: 1),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('本地编辑入队后队列持有待推日期', () async {
    final coordinator = _coordinator(kind: DiaryKind.g);
    addTearDown(coordinator.dispose);
    await coordinator.setEnabled(true);

    coordinator.markPending('2026-01-01');

    expect(coordinator.queue.hasPending, isTrue);
  });

  test('未选择身份时不手动补同步', () async {
    final coordinator = _coordinator();

    expect(await coordinator.syncRecentDays(days: 3), isNull);
    expect(await coordinator.syncAllRecordedDays(), isNull);
  });
}
