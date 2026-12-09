import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/schedule_gitee_service.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

final _focus = Category(
  id: 'focus',
  name: '专注',
  color: const Color(0xFF9CB86A),
  updatedAt: 1,
);

String _dateKey(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

class _CountingPreferencesStore extends InMemorySharedPreferencesStore {
  // ignore: use_super_parameters
  _CountingPreferencesStore(Map<String, Object> data) : super.withData(data);

  final List<String> slotWriteKeys = [];
  final List<String> slotWrites = [];
  final List<String> completedSlotWrites = [];
  Completer<void>? slotWriteGate;
  Completer<void>? pendingWriteGate;
  bool pendingWriteStarted = false;
  int completedPendingWrites = 0;
  bool failNextSlotWrite = false;

  /// 指定键的写入直接失败，用于模拟分组写入中途出错。
  final Set<String> failKeys = <String>{};

  /// 所有尝试过的写入键（含失败），用于断言分组是否被中止。
  final List<String> writeAttempts = <String>[];

  void resetCounters() {
    slotWriteKeys.clear();
    slotWrites.clear();
    completedSlotWrites.clear();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writeAttempts.add(key);
    if (failKeys.any(key.endsWith)) return false;
    final isSlots = key.endsWith('daily_slots');
    if (isSlots) {
      slotWriteKeys.add(key);
      slotWrites.add(value as String);
      final gate = slotWriteGate;
      if (gate != null) await gate.future;
      if (failNextSlotWrite) {
        failNextSlotWrite = false;
        return false;
      }
    }
    final isPending = key.endsWith('pending_gitee_sync_dates');
    if (isPending && pendingWriteGate != null) {
      pendingWriteStarted = true;
      await pendingWriteGate!.future;
    }
    final result = await super.setValue(valueType, key, value);
    if (isSlots && result) completedSlotWrites.add(value as String);
    if (isPending && result) completedPendingWrites++;
    return result;
  }
}

class _CountingSlot extends TimeSlot {
  _CountingSlot()
      : super(
          hour: 8,
          minute10: 0,
          recorded: true,
          label: '原始',
          categoryId: 'focus',
        );

  int reads = 0;

  @override
  bool get recorded {
    reads++;
    return super.recorded;
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: '保存应在等待期限内完成');
}

Future<(TimeProvider, _CountingPreferencesStore)> _createProvider({
  bool mobile = false,
  Duration localSaveDebounce = const Duration(milliseconds: 250),
}) async {
  final today = _dateKey(DateTime.now());
  final slotsKey = mobile ? 'identity_g_daily_slots' : 'daily_slots';
  final categoriesKey = mobile ? 'identity_g_categories' : 'categories';
  final values = <String, Object>{
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: 'g',
    categoriesKey: [jsonEncode(_focus.toJson())],
    slotsKey: jsonEncode({
      '2020-01-01': [
        {'i': 0, 'l': '历史', 'cid': 'focus', 'c': 0xFF9CB86A, 'ts': 1},
      ],
      today: [
        {'i': 48, 'l': '原始', 'cid': 'focus', 'c': 0xFF9CB86A, 'ts': 1},
      ],
    }),
    if (mobile) 'identity_j_categories': [jsonEncode(_focus.toJson())],
    if (mobile)
      'identity_j_daily_slots': jsonEncode({
        today: [
          {'i': 60, 'l': '晶晶原始', 'cid': 'focus', 'c': 0xFF9CB86A, 'ts': 1},
        ],
      }),
  };
  SharedPreferences.setMockInitialValues(values);
  final store = _CountingPreferencesStore({
    for (final entry in values.entries) 'flutter.${entry.key}': entry.value,
  });
  SharedPreferencesStorePlatform.instance = store;
  final provider = TimeProvider(
    identityModePlatformOverride: mobile,
    googleCalendarSyncPlatformOverride: false,
    localSaveDebounce: localSaveDebounce,
    scheduleSyncDependencies: ScheduleSyncDependencies(
      loadToken: () async => null,
      listPaths: ({required token, required userCode}) async =>
          ScheduleGiteeListWithShaResult.error('offline'),
      pullDay: ({required token, required dateKey, required userCode}) async =>
          ScheduleGiteePullResult.error('offline'),
    ),
  );
  addTearDown(provider.dispose);
  await provider.waitForSyncReady();
  await provider.syncActions.onAppBackgrounded();
  await provider.syncActions.onAppResumed();
  store.resetCounters();
  return (provider, store);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorage =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUp(() {
    AppIdentityService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorage, (call) async => null);
  });

  tearDown(() {
    AppIdentityService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorage, null);
  });

  test('撤销重做深拷贝快照、更新统计与同步版本并保存删除墓碑', () async {
    final (provider, store) =
        await _createProvider(localSaveDebounce: const Duration(hours: 1));
    final date = provider.scheduleQuery.currentDate;
    expect(provider.scheduleQuery.canUndo, isFalse);
    expect(provider.scheduleQuery.canRedo, isFalse);
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    final editTime = provider.scheduleQuery.slots[49].modifiedAt!;
    expect(provider.scheduleQuery.canUndo, isTrue);
    expect(provider.statistics.getStatistics(date, date)['专注'], closeTo(1 / 6, 1e-9));
    provider.scheduleActions.undo();
    expect(provider.scheduleQuery.slots[49].recorded, isFalse);
    expect(provider.scheduleQuery.slots[49].deletedAt, isNotNull);
    expect(provider.statistics.getStatistics(date, date)['专注'] ?? 0, 0);
    expect(provider.scheduleQuery.canUndo, isFalse);
    expect(provider.scheduleQuery.canRedo, isTrue);
    await provider.syncActions.onAppBackgrounded();
    var entries =
        jsonDecode(store.completedSlotWrites.last)[_dateKey(date)] as List;
    expect(entries.firstWhere((entry) => entry['i'] == 49)['del'], isTrue);
    await provider.syncActions.onAppResumed();
    provider.scheduleActions.redo();
    expect(provider.scheduleQuery.slots[49].recorded, isTrue);
    expect(provider.scheduleQuery.slots[49].label, '专注');
    expect(provider.scheduleQuery.slots[49].deletedAt, isNull);
    expect(provider.scheduleQuery.slots[49].modifiedAt!.isBefore(editTime), isFalse);
    expect(provider.statistics.getStatistics(date, date)['专注'], closeTo(1 / 6, 1e-9));
    expect(provider.scheduleQuery.canRedo, isFalse);
    provider.scheduleActions.undo();
    provider.scheduleActions.redo();
    expect(provider.scheduleQuery.slots[49].label, '专注', reason: '后续编辑不能污染历史快照');
    await provider.syncActions.onAppBackgrounded();
    entries =
        jsonDecode(store.completedSlotWrites.last)[_dateKey(date)] as List;
    expect(entries.firstWhere((entry) => entry['i'] == 49)['l'], '专注');
  });

  test('重做以最后编辑的日期为准，新编辑截断重做，历史记录限制 20 步', () async {
    final (provider, _) =
        await _createProvider(localSaveDebounce: const Duration(hours: 1));
    final neighbor = provider.scheduleQuery.currentDate.add(const Duration(days: 1));
    provider.scheduleActions.assignCategoryToSlots({60}, _focus, date: neighbor);
    provider.scheduleActions.undo();
    expect(provider.scheduleQuery.slotsForDate(neighbor)[60].recorded, isFalse);
    provider.scheduleActions.redo();
    expect(provider.scheduleQuery.slotsForDate(neighbor)[60].recorded, isTrue);
    expect(provider.scheduleQuery.slots[60].recorded, isFalse);
    provider.scheduleActions.undo();
    provider.scheduleActions.assignCategoryToSlots({50}, _focus);
    expect(provider.scheduleQuery.canRedo, isFalse);
    for (var index = 70; index < 95; index++) {
      provider.scheduleActions.assignCategoryToSlots({index}, _focus);
    }
    var undoCount = 0;
    while (provider.scheduleQuery.canUndo) {
      provider.scheduleActions.undo();
      undoCount++;
    }
    expect(undoCount, 20);
    var redoCount = 0;
    while (provider.scheduleQuery.canRedo) {
      provider.scheduleActions.redo();
      redoCount++;
    }
    expect(redoCount, 20);
  });

  test('成功导入备份清空历史，不能重做导入前的编辑', () async {
    final (provider, _) =
        await _createProvider(localSaveDebounce: const Duration(hours: 1));
    final backup = provider.backupActions.exportBackupJson();
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    provider.scheduleActions.undo();
    expect(provider.scheduleQuery.canRedo, isTrue);
    await provider.backupActions.importBackupJson(backup);
    expect(provider.scheduleQuery.canUndo, isFalse);
    expect(provider.scheduleQuery.canRedo, isFalse);
    provider.scheduleActions.redo();
    expect(provider.scheduleQuery.slots[49].recorded, isFalse);
  });

  test('切换身份清空重做，不会恢复上一身份数据', () async {
    final (provider, _) = await _createProvider(
        mobile: true, localSaveDebounce: const Duration(hours: 1));
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    provider.scheduleActions.undo();
    expect(provider.scheduleQuery.canRedo, isTrue);
    await provider.identityActions.setScheduleUser(DiaryKind.j);
    expect(provider.scheduleQuery.canUndo, isFalse);
    expect(provider.scheduleQuery.canRedo, isFalse);
    provider.scheduleActions.redo();
    expect(provider.scheduleQuery.slots[49].recorded, isFalse);
    expect(provider.scheduleQuery.slots[60].label, '晶晶原始');
  });

  test('十次连续编辑合并成一次保存，历史日期保持不变', () async {
    final (provider, store) = await _createProvider();
    for (var index = 48; index < 58; index++) {
      provider.scheduleActions.assignCategoryToSlots({index}, _focus);
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(store.slotWrites, isEmpty);
    await _waitUntil(() => store.completedSlotWrites.isNotEmpty);
    expect(store.slotWrites, hasLength(1));
    final root = jsonDecode(store.completedSlotWrites.single) as Map;
    expect(root['2020-01-01'][0]['l'], '历史');
    expect(root[_dateKey(provider.scheduleQuery.currentDate)], hasLength(10));
  });

  test('切后台立即保存尚未到防抖时间的编辑与同步身份归属', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    expect(store.slotWrites, isEmpty);
    await provider.syncActions.onAppBackgrounded();
    expect(store.completedSlotWrites, hasLength(1));
    final prefs = await SharedPreferences.getInstance();
    final owners = jsonDecode(prefs.getString('pending_gitee_sync_owners')!);
    expect(owners[_dateKey(provider.scheduleQuery.currentDate)], ['g']);
    final root = jsonDecode(store.completedSlotWrites.single);
    expect(root[_dateKey(provider.scheduleQuery.currentDate)], hasLength(2));
  });

  test('保存进行中同一天的新编辑不会被旧保存清掉脏标记', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    final gate = Completer<void>();
    store.slotWriteGate = gate;
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, subLabel: '第一笔');
    // 这个需要直接落盘的设置同时刷新第一笔编辑，普通编辑仍使用长防抖。
    provider.categoryActions.setCategoryExpandState('focus', false);
    await _waitUntil(() => store.slotWrites.length == 1);
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, subLabel: '保存期间的新编辑');
    store.slotWriteGate = null;
    gate.complete();
    await _waitUntil(() => store.completedSlotWrites.length == 1);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(store.slotWrites, hasLength(1));
    await provider.syncActions.onAppBackgrounded();
    expect(store.completedSlotWrites, hasLength(2));
    final root = jsonDecode(store.completedSlotWrites.last);
    expect(root[_dateKey(provider.scheduleQuery.currentDate)].last['l'], '保存期间的新编辑');
  });

  test('保存失败保留脏日期，后续保存可以重试', () async {
    final (provider, store) = await _createProvider();
    store.failNextSlotWrite = true;
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    await _waitUntil(() => store.slotWrites.length == 1);
    expect(store.completedSlotWrites, isEmpty);
    await provider.syncActions.onAppBackgrounded();
    expect(store.completedSlotWrites, hasLength(1));
    final root = jsonDecode(store.completedSlotWrites.single);
    expect(root[_dateKey(provider.scheduleQuery.currentDate)], hasLength(2));
  });

  test('分类分组中途写入失败时保留脏标记，下一次补齐全部键', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    store.failKeys.add('categories');
    store.writeAttempts.clear();

    provider.addCategory(Category(
      id: 'new',
      name: '新分类',
      color: const Color(0xFF2196F3),
      updatedAt: 1,
    ));
    await provider.syncActions.onAppBackgrounded();

    // 首键失败后同组后续键不再尝试；脏标记保留，下一次会把整组重写。
    expect(store.writeAttempts.any((key) => key.endsWith('categories')), isTrue);
    expect(
      store.writeAttempts.any((key) => key.endsWith('deleted_categories')),
      isFalse,
    );

    store.writeAttempts.clear();
    store.failKeys.clear();
    await provider.syncActions.onAppBackgrounded();
    expect(store.writeAttempts.any((key) => key.endsWith('categories')), isTrue);
    expect(
      store.writeAttempts.any((key) => key.endsWith('deleted_categories')),
      isTrue,
    );
  });

  test('待同步队列落盘期间新增日期，下一次保存仍写出新增日期与身份归属', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    final gate = Completer<void>();
    store.pendingWriteGate = gate;
    final completedBefore = store.completedPendingWrites;
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    provider.categoryActions.setCategoryExpandState('focus', false);
    await _waitUntil(() => store.pendingWriteStarted);
    final otherDate = provider.scheduleQuery.currentDate.subtract(const Duration(days: 365));
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, date: otherDate);
    store.pendingWriteGate = null;
    gate.complete();
    await _waitUntil(() => store.completedPendingWrites > completedBefore);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await provider.syncActions.onAppBackgrounded();
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getStringList('pending_gitee_sync_dates'),
      containsAll([_dateKey(provider.scheduleQuery.currentDate), _dateKey(otherDate)]),
    );
    final owners = jsonDecode(prefs.getString('pending_gitee_sync_owners')!);
    expect(owners[_dateKey(otherDate)], ['g']);
    final root = jsonDecode(store.completedSlotWrites.last);
    expect(root[_dateKey(otherDate)].single['l'], '专注');
  });

  test('移动端切身份先保存旧身份编辑，另一身份的数据保持独立', () async {
    final (provider, store) = await _createProvider(
      mobile: true,
      localSaveDebounce: const Duration(hours: 1),
    );
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, subLabel: '乖乖新编辑');
    await provider.identityActions.setScheduleUser(DiaryKind.j);
    final prefs = await SharedPreferences.getInstance();
    final oldRoot = jsonDecode(prefs.getString('identity_g_daily_slots')!);
    final newRoot = jsonDecode(prefs.getString('identity_j_daily_slots')!);
    expect(oldRoot[_dateKey(provider.scheduleQuery.currentDate)].last['l'], '乖乖新编辑');
    expect(newRoot[_dateKey(provider.scheduleQuery.currentDate)].single['l'], '晶晶原始');
    expect(store.slotWriteKeys, ['flutter.identity_g_daily_slots']);
  });

  test('覆盖拉取失败后仍保存进入覆盖前等待中的编辑', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, subLabel: '覆盖前编辑');
    expect(await provider.overwriteAllSchedulesFromGitee(), isFalse);
    await _waitUntil(() => store.completedSlotWrites.isNotEmpty);
    final root = jsonDecode(store.completedSlotWrites.last);
    expect(root[_dateKey(provider.scheduleQuery.currentDate)].last['l'], '覆盖前编辑');
  });

  test('桌面切身份在等待普通编辑落盘时已锁定身份，覆盖拉取不能插入', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    final gate = Completer<void>();
    store.slotWriteGate = gate;
    provider.scheduleActions.assignCategoryToSlots({49}, _focus, subLabel: '切身份前编辑');
    final setter = provider.identityActions.setScheduleUser(DiaryKind.j);
    await _waitUntil(() => store.slotWrites.isNotEmpty);
    expect(await provider.overwriteAllSchedulesFromGitee(), isFalse);
    expect(provider.lastScheduleOverwriteFailure, contains('身份切换进行中'));
    final revision = provider.scheduleQuery.slotsRevision;
    provider.scheduleActions.assignCategoryToSlots({50}, _focus);
    expect(provider.scheduleQuery.slotsRevision, revision);
    store.slotWriteGate = null;
    gate.complete();
    await setter;
    expect(provider.settingsStatus.scheduleUser, DiaryKind.j);
    final root = jsonDecode(store.completedSlotWrites.single);
    expect(root[_dateKey(provider.scheduleQuery.currentDate)].last['l'], '切身份前编辑');
  });

  test('统计在内存编辑后立即更新，不等待防抖保存', () async {
    final (provider, store) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    final date = provider.scheduleQuery.currentDate;
    expect(provider.statistics.getStatistics(date, date)['原始'], closeTo(1 / 6, 1e-9));
    expect(provider.statistics.getEventOccurrenceCounts(date, date)['原始'], 1);
    provider.scheduleActions.assignCategoryToSlots({49}, _focus);
    expect(provider.statistics.getStatistics(date, date)['专注'], closeTo(1 / 6, 1e-9));
    expect(provider.statistics.getEventOccurrenceCounts(date, date)['专注'], 1);
    expect(store.slotWrites, isEmpty);
  });

  test('范围外日期的编辑与落盘保留已有统计及连续块缓存', () async {
    final (provider, _) = await _createProvider(
      localSaveDebounce: const Duration(hours: 1),
    );
    final date = provider.scheduleQuery.currentDate;
    final counted = _CountingSlot();
    provider.scheduleQuery.slotsForDate(date)[48] = counted;
    provider.statistics.getStatistics(date, date);
    provider.statistics.getEventOccurrenceCounts(date, date);
    expect(counted.reads, greaterThan(0));
    provider.scheduleActions.assignCategoryToSlots(
      {49},
      _focus,
      date: date.subtract(const Duration(days: 365)),
    );
    await provider.syncActions.onAppBackgrounded();
    counted.reads = 0;
    expect(provider.statistics.getStatistics(date, date)['原始'], closeTo(1 / 6, 1e-9));
    expect(provider.statistics.getEventOccurrenceCounts(date, date)['原始'], 1);
    expect(counted.reads, 0, reason: '范围外修改后应直接命中缓存，不重新访问槽位');
  });
}
