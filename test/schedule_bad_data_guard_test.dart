import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/sync_center_state.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/schedule_gitee_service.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

/// 测试桩状态：可配置每日期远端内容 / notFound，并记录拉取与上传请求。
class _RemoteState {
  final Map<String, String> remoteContents = {}; // "userCode/dateKey" -> JSON
  final Set<String> notFound = {}; // "userCode/dateKey" -> 文件不存在
  final List<String> pullRequests = [];

  /// 模拟服务端拒绝写入（例如版本校验失败）。
  bool pushFails = false;
  final List<
      ({
        String userCode,
        String dateKey,
        String content,
        String? expectedSha,
        bool expectNotFound,
      })> uploads = [];
}

ScheduleSyncDependencies _fakeDependencies(
  _RemoteState state, {
  Map<String, String>? remoteFiles,
}) {
  return ScheduleSyncDependencies(
    loadToken: () async => 'fake-token',
    listPaths: ({required token, required userCode}) async {
      return ScheduleGiteeListWithShaResult.success(remoteFiles ?? const {});
    },
    pullDay: ({required token, required dateKey, required userCode}) async {
      state.pullRequests.add('$userCode/$dateKey');
      final key = '$userCode/$dateKey';
      if (state.notFound.contains(key)) {
        return ScheduleGiteePullResult.notFound();
      }
      final content = state.remoteContents[key];
      if (content != null) {
        return ScheduleGiteePullResult.success(content, 'sha-$key');
      }
      return ScheduleGiteePullResult.notFound();
    },
    pushDay: ({
      required token,
      required dateKey,
      required userCode,
      required content,
      required commitMessage,
      String? expectedSha,
      bool expectNotFound = false,
    }) async {
      state.uploads.add((
        userCode: userCode,
        dateKey: dateKey,
        content: content,
        expectedSha: expectedSha,
        expectNotFound: expectNotFound,
      ));
      return state.pushFails
          ? ScheduleGiteePushResult.error('远端已被其他设备修改，请重新同步')
          : ScheduleGiteePushResult.success(created: false);
    },
    pushGoogleDay: (slots, date) async => true,
    pullGoogleDay: (date) async => const [],
  );
}

Future<TimeProvider> _createProvider({
  Map<String, Object> initialPreferences = const {},
  _RemoteState? state,
  Duration debounce = const Duration(minutes: 5),
  Map<String, String>? remoteFiles,
}) async {
  SharedPreferences.setMockInitialValues(initialPreferences);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('home_widget'),
    (call) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  final provider = TimeProvider(
    scheduleGiteeDebounce: debounce,
    googleCalendarSyncPlatformOverride: false,
    googleCalendarSignedInOverride: false,
    scheduleSyncDependencies: _fakeDependencies(
      state ?? _RemoteState(),
      remoteFiles: remoteFiles,
    ),
  );
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!provider.shellStatus.isInitialLoadFinished && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  await provider.identityActions.setScheduleUser(DiaryKind.g);
  await Future<void>.delayed(const Duration(milliseconds: 100));
  return provider;
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

String _keyOf(DateTime date) {
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// 日程夹具里时间块的颜色：必须是不透明 ARGB（0xFF 开头），与 app 写出的
/// `c` 值一致，否则同一个槽位会被判成"内容不同"。
const int _kSlotColor = 0xFF9CB86A;

List<dynamic> _slotsOf(TimeProvider provider, String dateKey) {
  final map = provider.toBackupMap()['dailySlots'] as Map<String, dynamic>;
  return (map[dateKey] as List?) ?? const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('写出格式防御', () {
    test('toggleSlot 不能把空槽标记为已记录（不产生 l:null）', () async {
      final provider = await _createProvider();
      addTearDown(provider.dispose);
      final dateKey = _keyOf(provider.scheduleQuery.currentDate);

      provider.scheduleActions.toggleSlot(98);

      final slots = provider.scheduleQuery.getSlotsForDate(dateKey);
      expect(slots, isNotNull);
      expect(slots![98].recorded, isFalse); // 空槽不得被标记为已记录
      // 序列化结果不含任何槽位
      expect(_slotsOf(provider, dateKey), isEmpty);
    });

    test('本地旧 l:null 坏记录加载后迁移为墓碑（导出 del:true 而非 l:null）', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-06":[{"i":98,"l":null,"c":null,"ts":1788850893646}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      final entries = _slotsOf(provider, '2026-09-06');
      expect(entries.length, 1);
      expect(entries.single['i'], 98);
      expect(entries.single['del'], true);
      expect(entries.single['ts'], 1788850893646);
      // 不再存在任何 live 条目（空标签已被迁移成墓碑）
      expect(entries.where((e) => e['del'] != true), isEmpty);
    });

    test('删除槽后再编辑同一天其他槽位，墓碑保留为 del:true', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-06":[{"i":98,"l":"八股","c":1,"ts":1000},{"i":114,"l":"运动","c":2,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);
      final day = DateTime(2026, 9, 6);

      provider.scheduleActions.removeEventFromSlot(98, date: day);
      provider.scheduleActions.assignCategoryToSlots(
        {114},
        Category(name: '运动', color: Color(0xFF4A90E2)),
        date: day,
      );
      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, hasLength(1));
      final uploaded =
          json.decode(state.uploads.single.content) as Map<String, dynamic>;
      final slots = (uploaded['slots'] as List).cast<Map<String, dynamic>>();
      final tomb = slots.singleWhere((e) => e['i'] == 98);
      expect(tomb['del'], true);
      final live = slots.singleWhere((e) => e['i'] == 114);
      expect(live['del'], isNot(true));
      expect(live['l'], '运动');
      expect(
        slots.where((e) => e['del'] != true && e['l'] == null),
        isEmpty,
      );

      // 写回本地后仍为墓碑
      final localEntries = _slotsOf(provider, '2026-09-06');
      expect(localEntries.singleWhere((e) => e['i'] == 98)['del'], true);
    });

    test('模拟 9/8 场景：删除 16:20-16:40(98/99) 再新增其它时段，墓碑不变空标签', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-08":[{"i":98,"l":"八股","c":1,"ts":1000},{"i":99,"l":"八股","c":1,"ts":1000},{"i":60,"l":"工作","c":3,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);
      final day = DateTime(2026, 9, 8);

      provider.scheduleActions.removeEventFromSlot(98, date: day);
      provider.scheduleActions.removeEventFromSlot(99, date: day);
      // 同一天再编辑其它槽位 → 整日重序列化
      provider.scheduleActions.assignCategoryToSlots(
        {100},
        Category(name: '学习', color: Color(0xFF9CB86A)),
        date: day,
      );
      await provider.syncScheduleToGitee(dateKey: '2026-09-08');

      expect(state.uploads, hasLength(1));
      final uploaded =
          json.decode(state.uploads.single.content) as Map<String, dynamic>;
      final slots = (uploaded['slots'] as List).cast<Map<String, dynamic>>();
      for (final idx in const [98, 99]) {
        final tomb = slots.singleWhere((e) => e['i'] == idx);
        expect(tomb['del'], true, reason: '槽位 $idx 必须是删除墓碑');
        expect(tomb['l'], isNull);
      }
      expect(slots.singleWhere((e) => e['i'] == 100)['l'], '学习');
      expect(slots.where((e) => e['del'] != true && e['l'] == null), isEmpty);
    });
  });

  group('远端坏记录拒绝策略', () {
    test('单日拉取遇到远端 l:null：拒绝应用，本地保持不变', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":98,"l":"八股","c":1,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":2000,"slots":[{"i":98,"l":null,"c":null,"ts":1788850893646},{"i":114,"l":"新日程","ts":3000}]}';

      final ok = await provider.pullScheduleFromGitee(
        date: DateTime(2026, 9, 6),
      );

      expect(ok, isFalse);
      final slots = provider.scheduleQuery.getSlotsForDate('2026-09-06')!;
      expect(slots[98].recorded, isTrue);
      expect(slots[98].label, '八股');
      expect(slots[114].recorded, isFalse); // 坏文件中合法部分也不得部分应用
    });

    test('推送遇到远端 l:null：中止上传，待同步状态保留', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":98,"l":"八股","c":1,"ts":1000}]}',
          'pending_gitee_sync_dates': <String>['2026-09-06'],
        },
        state: state,
      );
      addTearDown(provider.dispose);
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":2000,"slots":[{"i":98,"l":null,"c":null,"ts":1788850893646}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, isEmpty);
      expect(provider.pendingGiteeSyncDates, contains('2026-09-06'));
    });

    test('全量拉取：坏日期被跳过且不应用，好日期正常应用', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        state: state,
        remoteFiles: {
          'schedule/g/2026-09-05.json': 'sha-05',
          'schedule/g/2026-09-06.json': 'sha-06',
        },
      );
      addTearDown(provider.dispose);
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":2000,"slots":[{"i":60,"l":"新日程","ts":3000}]}';
      // 09-05 远端是坏数据（l:null）
      state.remoteContents['g/2026-09-05'] =
          '{"updated_at":2000,"slots":[{"i":98,"l":null,"c":null,"ts":1}]}';

      await provider.pullAllSchedulesFromGitee();

      // 坏日期 09-05 未被应用（本地无该日）
      expect(provider.scheduleQuery.getSlotsForDate('2026-09-05'), isNull);
      // 好日期 09-06 已应用
      final applied = provider.scheduleQuery.getSlotsForDate('2026-09-06')!;
      expect(applied[60].recorded, isTrue);
      expect(applied[60].label, '新日程');
    });
  });

  group('身份与路径隔离', () {
    test('晶晶身份推送只写 schedule/j/', () async {
      final state = _RemoteState();
      final provider = await _createProvider(state: state);
      addTearDown(provider.dispose);

      await provider.identityActions.setScheduleUser(DiaryKind.j);
      // 身份切换完成后仍会异步刷新身份范围数据，等待这次刷新完成。
      await _waitUntil(() => !provider.hasScheduleSyncInFlight);
      expect(provider.settingsStatus.scheduleUser, DiaryKind.j);

      provider.scheduleActions.assignCategoryToSlots(
        {0},
        Category(name: '晶晶专属', color: Color(0xFF9CB86A)),
        date: DateTime(2026, 9, 6),
      );
      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads.single.userCode, DiaryKind.j.code);
      expect(state.uploads.single.dateKey, '2026-09-06');
    });

    test('晶晶身份拉取只读 schedule/j/', () async {
      final state = _RemoteState();
      final provider = await _createProvider(state: state);
      addTearDown(provider.dispose);

      await provider.identityActions.setScheduleUser(DiaryKind.j);
      state.remoteContents['j/2026-09-06'] =
          '{"updated_at":2000,"slots":[{"i":60,"l":"晶晶日程","ts":3000}]}';

      final ok = await provider.pullScheduleFromGitee(
        date: DateTime(2026, 9, 6),
      );

      expect(ok, isTrue);
      expect(state.pullRequests, contains('j/2026-09-06'));
      expect(state.pullRequests, isNot(contains('g/2026-09-06')));
      expect(provider.scheduleQuery.getSlotsForDate('2026-09-06')![60].label, '晶晶日程');
    });
  });

  group('推送版本保护（乐观并发）', () {
    test('远端已存在时，推送带上本次拉取得到的 sha', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":60,"l":"跑步","c":1,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":2000,"slots":[{"i":60,"l":"旧内容","ts":900}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, hasLength(1));
      expect(state.uploads.single.dateKey, '2026-09-06');
      expect(state.uploads.single.expectedSha, 'sha-g/2026-09-06');
      expect(state.uploads.single.expectNotFound, isFalse);
    });

    test('远端文件不存在时，推送标记 expectNotFound 且不带 sha', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-07":[{"i":60,"l":"跑步","c":1,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      // 不设置 remoteContents → pullDay 返回 notFound
      await provider.syncScheduleToGitee(dateKey: '2026-09-07');

      expect(state.uploads, hasLength(1));
      expect(state.uploads.single.expectedSha, isNull);
      expect(state.uploads.single.expectNotFound, isTrue);
    });

    test('推送被服务端拒绝时不会把远端内容应用到本地', () async {
      final state = _RemoteState()..pushFails = true;
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-08":[{"i":60,"l":"跑步","c":1,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      // 本地 60 槽必须上传，远端独有 114 槽（ts 更大）本会写回本地；
      // 但推送被拒后不应写回本地。
      state.remoteContents['g/2026-09-08'] =
          '{"updated_at":3000,"slots":[{"i":114,"l":"对方内容","ts":2000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-08');

      expect(state.uploads, hasLength(1));
      final slots = provider.scheduleQuery.getSlotsForDate('2026-09-08')!;
      expect(
        slots[60].label,
        '跑步',
        reason: '推送失败时本地不能被远端内容覆盖',
      );
      expect(slots[114].recorded, isFalse);
    });
  });

  group('内容未变化时不上传', () {
    test('只有 updated_at 不同：不上传、本地保留原内容', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-06":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      // 槽位内容与本地完全一致，仅文件级 updated_at 不同。
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":9999,"slots":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":1000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, isEmpty, reason: '内容一致时不应产生新提交');
      expect(provider.scheduleQuery.getSlotsForDate('2026-09-06')![60].label, '跑步');
      expect(provider.pendingGiteeSyncDates, isNot(contains('2026-09-06')));
    });

    test('字段顺序与槽位顺序不同不算变化：不上传', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-06":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":1000},{"i":114,"l":"阅读","ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":8888,"slots":[{"ts":1000,"l":"阅读","i":114},{"c":$_kSlotColor,"ts":1000,"i":60,"l":"跑步"}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, isEmpty);
    });

    test('旧本地条目无 ts 时保留远端元数据且不上传', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":60,"l":"远端元数据测试","c":1}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      // 两侧显示内容相同，但远端有本地旧数据没有的分类元数据，且双方都
      // 没有可靠的槽位修改时间。远端应作为同步基线，不应产生新提交。
      state.remoteContents['g/2026-09-06'] =
          '[{"i":60,"l":"远端元数据测试","c":1,"cid":"remote-category"}]';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, isEmpty);
      expect(
        provider.scheduleQuery.getSlotsForDate('2026-09-06')![60].categoryId,
        'remote-category',
      );
    });

    test('状态检查首次读取正文，后续仅比较远端文件 SHA', () async {
      final state = _RemoteState();
      final remoteFiles = <String, String>{
        'schedule/g/2026-09-06.json': 'sha-g/2026-09-06',
      };
      state.remoteContents['g/2026-09-06'] = '[{"i":60,"l":"状态检查缓存","c":1}]';
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":60,"l":"状态检查缓存","c":1}]}',
        },
        state: state,
        remoteFiles: remoteFiles,
      );
      addTearDown(provider.dispose);

      final first = await provider.checkScheduleSyncState();
      expect(first.status, SyncModuleStatus.success);
      expect(state.pullRequests, ['g/2026-09-06']);

      state.pullRequests.clear();
      final second = await provider.checkScheduleSyncState();
      expect(second.status, SyncModuleStatus.success);
      expect(state.pullRequests, isEmpty);

      remoteFiles['schedule/g/2026-09-06.json'] = 'sha-g/2026-09-06-v2';
      state.remoteContents['g/2026-09-06'] = '[{"i":60,"l":"状态检查缓存已更新","c":1}]';
      final third = await provider.checkScheduleSyncState();
      expect(third.status, SyncModuleStatus.success);
      expect(state.pullRequests, ['g/2026-09-06']);
    });

    test('日程内容变化：正常上传并携带新 updated_at', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":60,"l":"跑步","c":1,"ts":2000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":1000,"slots":[{"i":60,"l":"跑步","c":1,"ts":1000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, hasLength(1));
      final uploaded =
          json.decode(state.uploads.single.content) as Map<String, dynamic>;
      expect(uploaded['updated_at'], isA<int>());
      expect(uploaded['updated_at'], greaterThan(1000));
      expect((uploaded['slots'] as List).single['l'], '跑步');
    });

    test('远端有本地缺失的新内容：不上传但写回本地', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots': '{"2026-09-06":[{"i":60,"l":"跑步","c":1,"ts":1000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);

      // 远端是本地内容的超集（本地内容已在远端），合并结果 == 远端槽位。
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":5000,"slots":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":1000},{"i":114,"l":"对方新增","ts":4000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, isEmpty);
      final slots = provider.scheduleQuery.getSlotsForDate('2026-09-06')!;
      expect(slots[114].recorded, isTrue);
      expect(slots[114].label, '对方新增');
      expect(slots[60].label, '跑步');
    });

    test('清空日程：本地为空时仍上传空内容', () async {
      final state = _RemoteState();
      // 09-06 本地无任何记录（日程已清空），远端还留着旧内容。
      final provider = await _createProvider(state: state);
      addTearDown(provider.dispose);
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":1000,"slots":[{"i":60,"l":"跑步","c":1,"ts":1000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, hasLength(1), reason: '清空必须能推到远端');
      final uploaded =
          json.decode(state.uploads.single.content) as Map<String, dynamic>;
      expect(uploaded['slots'], isEmpty);
      expect(provider.scheduleQuery.getSlotsForDate('2026-09-06')?[60].recorded, isFalse);
    });

    test('同步成功后重复同步同一天：不再产生上传', () async {
      final state = _RemoteState();
      final provider = await _createProvider(
        initialPreferences: {
          'daily_slots':
              '{"2026-09-06":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":2000}]}',
        },
        state: state,
      );
      addTearDown(provider.dispose);
      state.remoteContents['g/2026-09-06'] =
          '{"updated_at":1000,"slots":[{"i":60,"l":"跑步","c":$_kSlotColor,"ts":1000}]}';

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');
      expect(state.uploads, hasLength(1), reason: '内容变化时需要上传');
      // 模拟服务端已落盘本次上传的内容
      state.remoteContents['g/2026-09-06'] = state.uploads.single.content;

      await provider.syncScheduleToGitee(dateKey: '2026-09-06');

      expect(state.uploads, hasLength(1), reason: '内容未变化时不应再上传');
    });
  });
}
