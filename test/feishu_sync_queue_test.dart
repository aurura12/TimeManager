import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/feishu_calendar_sync_service.dart';
import 'package:time_manager/services/feishu_sync_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app_log_store.dart';

FeishuSyncQueue _buildQueue({
  DiaryKind? kind = DiaryKind.g,
  bool remoteView = false,
}) {
  final pusher = FeishuCalendarSyncService();
  addTearDown(pusher.dispose);
  final queue = FeishuSyncQueue(
    pusher: pusher,
    log: AppLogService(store: FakeAppLogStore()),
    currentKind: () => kind,
    slotsForDate: (dateKey) => <TimeSlot>[],
    isAlive: () => true,
    remoteViewEnabled: () => remoteView,
    onStateChanged: () {},
    debounce: const Duration(hours: 1),
    retryDelay: const Duration(hours: 1),
  );
  addTearDown(queue.dispose);
  return queue;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('没有选中身份时不入队', () async {
    final queue = _buildQueue(kind: null);
    queue.markPending('2026-12-07');
    expect(queue.hasPending, isFalse);
  });

  test('自动同步关闭后不再入队', () async {
    final queue = _buildQueue();
    await queue.setEnabled(false);
    queue.markPending('2026-12-07');
    expect(queue.hasPending, isFalse);
    expect(queue.autoSyncEnabled, isFalse);
  });

  test('开启时入队并保持待推', () async {
    final queue = _buildQueue();
    await queue.setEnabled(true);
    queue.markPending('2026-12-07', reason: '本地编辑');
    expect(queue.hasPending, isTrue);
    expect(queue.autoSyncEnabled, isTrue);
  });

  test('查看对方日程期间，远端合并不触发补推', () async {
    final queue = _buildQueue(remoteView: true);
    await queue.setEnabled(true);
    queue.markPendingAfterRemoteApply('2026-12-07');
    expect(queue.hasPending, isFalse);
  });

  test('切身份会清空待推与开关缓存', () async {
    final queue = _buildQueue();
    await queue.setEnabled(true);
    queue.markPending('2026-12-07');
    expect(queue.hasPending, isTrue);

    queue.resetForIdentityChange();
    expect(queue.hasPending, isFalse);
  });
}
