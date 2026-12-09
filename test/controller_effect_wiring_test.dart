import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/providers/time_provider.dart';

import 'support/memory_local_store.dart';

/// 门面把 ScheduleDomainEffects 的 26 个回调接到真实 Provider 方法，这一步
/// 只在 TimeProvider 构造函数里手写一次。controller 单测注入的都是 fake
/// effects，覆盖不到接线本身；架构守卫也只检查 import 方向。
///
/// 这里用真实 Provider + 注入 LocalStore，断言一次域操作同时产生「内存变化」
/// 和「落盘」。某个 effect 被接成空函数时，对应用例会失败。
Future<(TimeProvider, MemoryLocalStore)> _provider() async {
  SharedPreferences.setMockInitialValues({});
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

  final store = MemoryLocalStore();
  final provider = TimeProvider(
    localStore: store,
    googleCalendarSyncPlatformOverride: false,
    // 关掉自动落盘，用 retryLocalSave() 显式触发，断言才不受时序影响。
    localSaveDebounce: const Duration(hours: 1),
  );
  addTearDown(provider.dispose);

  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!provider.shellStatus.isInitialLoadFinished && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(provider.shellStatus.isInitialLoadFinished, isTrue);
  return (provider, store);
}

Category _category() => Category(
      id: 'work',
      name: '工作',
      color: const Color(0xFF2196F3),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('addCategory：markCategoriesChanged 与 scheduleSave 接到真实实现', () async {
    final (provider, store) = await _provider();
    final revision = provider.categorySidebar.categoriesRevision;

    provider.addCategory(_category());

    expect(provider.categorySidebar.categoriesRevision, greaterThan(revision),
        reason: 'markCategoriesChanged 若被接成空函数，分类侧栏不会刷新');
    expect(await provider.syncActions.retryLocalSave(), isTrue);
    expect(store.getStringList('categories'), isNotNull);
    expect(store.getStringList('categories')!.any((c) => c.contains('工作')),
        isTrue);
  });

  test('assignCategoryToSlots：标脏、待同步与落盘三个 effect 接到真实实现',
      () async {
    final (provider, store) = await _provider();
    final revision = provider.scheduleQuery.slotsRevision;

    provider.scheduleActions.assignCategoryToSlots(const {10}, _category());

    expect(provider.scheduleQuery.slotsRevision, greaterThan(revision),
        reason: 'markSlotsDirty 若被接成空函数，时间块网格不会刷新');
    expect(await provider.syncActions.retryLocalSave(), isTrue);
    expect(store.getString('daily_slots'), contains('工作'));
    expect(store.getStringList('pending_gitee_sync_dates'), isNotNull,
        reason: 'markPendingSync 若被接成空函数，改动不会被推到远端');
  });

  test('saveTemplateFromCurrentDay：currentSlots 与 markTemplatesChanged 接到真实实现',
      () async {
    final (provider, store) = await _provider();
    provider.scheduleActions.assignCategoryToSlots(const {12}, _category());

    expect(provider.templateActions.saveTemplateFromCurrentDay('我的模板'), isTrue,
        reason: 'currentSlots 若被接成空函数，取不到当天记录就存不出模板');
    expect(await provider.syncActions.retryLocalSave(), isTrue);
    expect(store.getString('schedule_templates'), contains('我的模板'));
  });

  test('addTarget：目标域的 scheduleSave 接到真实实现', () async {
    final (provider, store) = await _provider();
    provider.targetActions.addTarget(Target(
      id: 't1',
      name: '每天读书',
      type: TargetType.duration,
      color: const Color(0xFF9CB86A),
      period: '每天',
      durationHours: 1,
    ));

    expect(await provider.syncActions.retryLocalSave(), isTrue);
    expect(store.getStringList('targets')!.any((t) => t.contains('每天读书')),
        isTrue);
  });
}
