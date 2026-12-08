import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/sync_center_state.dart';
import 'package:time_manager/providers/controllers/diary_auto_push_scheduler.dart';
import 'package:time_manager/services/diary_auto_sync_service.dart';
import 'package:time_manager/services/sync_status_coordinator.dart';

class _FakeAutoSync extends DiaryAutoSyncService {
  _FakeAutoSync(this._results);

  final List<SyncOperationResult?> _results;
  int calls = 0;
  void Function()? onFlush;

  @override
  Future<SyncOperationResult?> flush({SyncStatusCoordinator? coordinator}) async {
    calls++;
    onFlush?.call();
    if (_results.isEmpty) return SyncOperationResult.success(message: 'done');
    return _results.removeAt(0);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  DiaryAutoPushScheduler build(
    DiaryAutoSyncService autoSync, {
    void Function()? onConflict,
    void Function()? onSynced,
  }) {
    return DiaryAutoPushScheduler(
      autoSync: autoSync,
      statusCoordinator: null,
      syncScope: () => 'g:gitee',
      contextKey: () => 'g_20261208',
      onConflictDetected: onConflict ?? () {},
      onSynced: onSynced ?? () {},
      delay: const Duration(hours: 1),
    );
  }

  test('没有脏标记时不发起上传', () async {
    final sync = _FakeAutoSync([]);
    final scheduler = build(sync);
    await scheduler.flush();
    expect(sync.calls, 0);
  });

  test('推送成功后清掉脏标记并通知页面', () async {
    final sync = _FakeAutoSync([]);
    var synced = 0;
    final scheduler = build(sync, onSynced: () => synced++);
    scheduler.markDirty();
    expect(scheduler.isDirty, isTrue);

    await scheduler.flush();

    expect(sync.calls, 1);
    expect(scheduler.isDirty, isFalse);
    expect(synced, 1);
  });

  test('冲突时不清脏标记，改为通知页面补拉', () async {
    final sync = _FakeAutoSync([
      SyncOperationResult.conflict('冲突', conflictCount: 1),
    ]);
    var conflicts = 0;
    var synced = 0;
    final scheduler = build(
      sync,
      onConflict: () => conflicts++,
      onSynced: () => synced++,
    );
    scheduler.markDirty();

    await scheduler.flush();

    expect(conflicts, 1);
    expect(synced, 0);
    expect(scheduler.isDirty, isTrue, reason: '冲突没解决前仍待上传');
  });

  test('推送期间又有新编辑时不算已同步', () async {
    final sync = _FakeAutoSync([]);
    var synced = 0;
    final scheduler = build(sync, onSynced: () => synced++);
    sync.onFlush = scheduler.markDirty;
    scheduler.markDirty();

    await scheduler.flush();

    expect(sync.calls, 1);
    expect(synced, 0);
    expect(scheduler.isDirty, isTrue);
    scheduler.cancelScheduled();
  });
}
