import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/utils/schedule_view_dates.dart';

class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?> attemptLightweightAuthentication(
    AttemptLightweightAuthenticationParameters params,
  ) async =>
      null;

  @override
  bool supportsAuthenticate() => false;

  @override
  Future<AuthenticationResults> authenticate(AuthenticateParameters params) {
    throw UnimplementedError();
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
    ClientAuthorizationTokensForScopesParameters params,
  ) async =>
      null;

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
    ServerAuthorizationTokensForScopesParameters params,
  ) async =>
      null;

  @override
  Future<void> clearAuthorizationToken(
    ClearAuthorizationTokenParams params,
  ) async {}

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

/// 默认分类不再由 App 注入，测试需显式种入（偏好键 `categories`，
/// 值为每个分类 `toJson()` 后的字符串列表）。
List<String> _seedCategoriesJson() => [
      jsonEncode(Category(
        name: '学习',
        color: Colors.amber,
        subCategories: ['阅读', '编程'],
        updatedAt: 100,
      ).toJson()),
      jsonEncode(Category(
        name: '工作',
        color: Colors.blue,
        subCategories: ['会议', '文档'],
        updatedAt: 100,
      ).toJson()),
      jsonEncode(Category(name: '运动', color: Colors.green, updatedAt: 100)
          .toJson()),
    ];

Future<TimeProvider> _createProvider({
  Duration? scheduleGiteeDebounce,
  Map<String, Object> initialPreferences = const {},
}) async {
  SharedPreferences.setMockInitialValues({
    'categories': _seedCategoriesJson(),
    ...initialPreferences,
  });
  GoogleSignInPlatform.instance = _FakeGoogleSignInPlatform();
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

  final provider = scheduleGiteeDebounce == null
      ? TimeProvider()
      : TimeProvider(scheduleGiteeDebounce: scheduleGiteeDebounce);
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  // 身份加载与本地数据加载是两段异步；等身份也完成再开始操作，
  // 否则前几个编辑会被 _allowScheduleMutation 静默丢弃。
  while (!provider.shellStatus.isSyncStateReady && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('desktop schedule view refreshes previous, current, and next dates', () {
    final dates = scheduleDatesForView(
      DateTime(2026, 8, 19, 15),
      desktop: true,
    );
    expect(dates, [
      DateTime(2026, 8, 18),
      DateTime(2026, 8, 19),
      DateTime(2026, 8, 20),
    ]);
  });

  test('editing an explicitly selected non-current date schedules Gitee sync',
      () async {
    final provider = await _createProvider(
      scheduleGiteeDebounce: Duration.zero,
    );
    addTearDown(provider.dispose);
    final messages = <String>[];
    final subscription = provider.syncStatus.scheduleGiteeSyncStream.listen(messages.add);
    addTearDown(subscription.cancel);

    final targetDate = provider.scheduleQuery.currentDate.subtract(const Duration(days: 1));
    provider.scheduleActions.assignCategoryToSlots(
      {0},
      Category(name: '测试', color: Colors.blue),
      date: targetDate,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(messages, contains('请先选择身份'));
  });

  test('undo restores the last edited non-current desktop date', () async {
    final provider = await _createProvider();
    addTearDown(provider.dispose);

    final targetDate = provider.scheduleQuery.currentDate.subtract(const Duration(days: 1));
    provider.scheduleActions.assignCategoryToSlots(
      {0},
      Category(name: '测试', color: Colors.blue),
      date: targetDate,
    );
    expect(provider.scheduleQuery.slotsForDate(targetDate)[0].recorded, isTrue);

    provider.scheduleActions.undo();

    expect(provider.scheduleQuery.slotsForDate(targetDate)[0].recorded, isFalse);
  });

  test('category reorder accepts the final destination index', () async {
    final provider = await _createProvider();
    addTearDown(provider.dispose);
    final originalNames =
        provider.scheduleQuery.categories.map((category) => category.name).toList();
    provider.categoryActions.reorderCategories(0, 2);

    expect(
      provider.scheduleQuery.categories.map((category) => category.name),
      [
        originalNames[1],
        originalNames[2],
        originalNames[0],
        ...originalNames.skip(3)
      ],
    );
  });

  test('target reorder accepts the final destination index', () async {
    final provider = await _createProvider();
    addTearDown(provider.dispose);
    for (final name in ['A', 'B', 'C', 'D']) {
      provider.targetActions.addTarget(Target(
        id: name,
        name: name,
        type: TargetType.duration,
        color: Colors.blue,
        period: '每天',
      ));
    }

    provider.targetActions.reorderTargets(0, 2);

    expect(provider.targetStats.targets.map((target) => target.name), ['B', 'C', 'A', 'D']);
  });

  test('edits to multiple desktop dates all trigger schedule sync attempts',
      () async {
    final provider = await _createProvider(
      scheduleGiteeDebounce: Duration.zero,
    );
    addTearDown(provider.dispose);
    final messages = <String>[];
    final subscription = provider.syncStatus.scheduleGiteeSyncStream.listen(messages.add);
    addTearDown(subscription.cancel);

    final previousDate = provider.scheduleQuery.currentDate.subtract(const Duration(days: 1));
    final nextDate = provider.scheduleQuery.currentDate.add(const Duration(days: 1));
    final category = Category(name: '测试', color: Colors.blue);
    provider.scheduleActions.assignCategoryToSlots({0}, category, date: previousDate);
    provider.scheduleActions.assignCategoryToSlots({1}, category, date: nextDate);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(messages.where((message) => message == '请先选择身份').length, 2);
  });

  test('deleting a slot writes a tombstone so it cannot resurrect', () async {
    final provider = await _createProvider(
      scheduleGiteeDebounce: Duration.zero,
    );
    addTearDown(provider.dispose);
    final date = provider.scheduleQuery.currentDate;
    final category = Category(name: '测试', color: Colors.blue);

    provider.scheduleActions.assignCategoryToSlots({3}, category);
    expect(provider.scheduleQuery.slotsForDate(date)[3].recorded, isTrue);
    expect(provider.scheduleQuery.slotsForDate(date)[3].deletedAt, isNull);

    provider.scheduleActions.removeEventFromSlot(3);
    expect(provider.scheduleQuery.slotsForDate(date)[3].recorded, isFalse);
    expect(provider.scheduleQuery.slotsForDate(date)[3].deletedAt, isNotNull);

    // 重新记录会清除墓碑
    provider.scheduleActions.assignCategoryToSlots({3}, category);
    expect(provider.scheduleQuery.slotsForDate(date)[3].recorded, isTrue);
    expect(provider.scheduleQuery.slotsForDate(date)[3].deletedAt, isNull);
  });

  test('deleting a Google import writes a calendar-scoped tombstone', () async {
    final now = DateTime.now();
    final dateKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final provider = await _createProvider(
      initialPreferences: {
        'daily_slots': json.encode({
          dateKey: [
            {
              'i': 6,
              'l': '外部会议',
              'fc': true,
              'eid': 'google-event-1',
              'ts': 1787443200123,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    final deletionCompleted = Completer<void>();
    void deletionListener() {
      if (!deletionCompleted.isCompleted &&
          provider.scheduleQuery.slotsForDate(now)[6].deletedAt != null) {
        deletionCompleted.complete();
      }
    }

    provider.addListener(deletionListener);
    addTearDown(() => provider.removeListener(deletionListener));

    provider.scheduleActions.removeEventFromSlot(6);

    final deletedSlot = provider.scheduleQuery.slotsForDate(now)[6];
    expect(deletedSlot.recorded, isFalse);
    expect(deletedSlot.deletedAt, isNotNull);
    expect(deletedSlot.isFromCalendar, isTrue);

    final dailySlots = provider.toBackupMap()['dailySlots'] as Map;
    final serializedSlots = dailySlots[dateKey] as List;
    final tombstone = serializedSlots.single as Map;
    expect(tombstone['del'], true);
    expect(tombstone['fc'], true);

    await deletionCompleted.future.timeout(const Duration(seconds: 5));
  });

  test('loading persisted slots restores modifiedAt for the next sync',
      () async {
    const dateKey = '2026-08-23';
    const modifiedAtMs = 1787443200123;
    final provider = await _createProvider(
      initialPreferences: {
        'daily_slots': json.encode({
          dateKey: [
            {
              'i': 3,
              'l': '测试',
              'c': 4280391411,
              'ts': modifiedAtMs,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    final loadedSlot = provider.scheduleQuery.getSlotsForDate(dateKey)![3];
    expect(loadedSlot.modifiedAt?.millisecondsSinceEpoch, modifiedAtMs);

    final dailySlots = provider.toBackupMap()['dailySlots'] as Map;
    final serializedSlots = dailySlots[dateKey] as List;
    final serializedSlot = serializedSlots.single as Map;
    expect(serializedSlot['ts'], modifiedAtMs);
  });

  test('loading a calendar-scoped tombstone restores its origin', () async {
    const dateKey = '2026-08-23';
    const deletedAtMs = 1787443200123;
    final provider = await _createProvider(
      initialPreferences: {
        'daily_slots': json.encode({
          dateKey: [
            {
              'i': 7,
              'del': true,
              'fc': true,
              'ts': deletedAtMs,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    final tombstone = provider.scheduleQuery.getSlotsForDate(dateKey)![7];
    expect(tombstone.recorded, isFalse);
    expect(tombstone.deletedAt?.millisecondsSinceEpoch, deletedAtMs);
    expect(tombstone.isFromCalendar, isTrue);
  });

  test('loading legacy slots without ts keeps modifiedAt unset', () async {
    const dateKey = '2026-08-22';
    final provider = await _createProvider(
      initialPreferences: {
        'daily_slots': json.encode({
          dateKey: [
            {
              'i': 4,
              'l': '旧数据',
              'c': 4283215696,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    expect(provider.scheduleQuery.getSlotsForDate(dateKey)![4].modifiedAt, isNull);
  });
}
