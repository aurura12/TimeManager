import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/sync_center_state.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/category_document_merge.dart';
import 'package:time_manager/services/backup_codec.dart';
import 'package:time_manager/services/category_gitee_service.dart';
import 'package:time_manager/services/category_sync_dependencies.dart';
import 'package:time_manager/services/schedule_gitee_service.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

class _CategoryRemoteState {
  final Map<String, String> contents = {};
  final List<String> pullRequests = [];
  final List<({String userCode, String? expectedSha, bool expectNotFound})>
      pushRequests = [];
  final List<String> pushedContents = [];
}

ScheduleSyncDependencies _offlineScheduleDependencies() {
  return ScheduleSyncDependencies(
    loadToken: () async => null,
    listPaths: ({required token, required userCode}) async {
      return ScheduleGiteeListWithShaResult.error('offline');
    },
    pullDay: ({required token, required dateKey, required userCode}) async {
      return ScheduleGiteePullResult.error('offline');
    },
  );
}

CategorySyncDependencies _categoryDependencies(_CategoryRemoteState state) {
  return CategorySyncDependencies(
    loadToken: () async => 'fake-token',
    pullCategories: ({required token, required userCode}) async {
      state.pullRequests.add(userCode);
      final content = state.contents[userCode];
      if (content == null) return CategoryGiteePullResult.notFound();
      return CategoryGiteePullResult.success(content, 'sha-$userCode');
    },
    pushCategories: ({
      required token,
      required userCode,
      required content,
      required commitMessage,
      String? expectedSha,
      bool expectNotFound = false,
    }) async {
      state.pushRequests.add((
        userCode: userCode,
        expectedSha: expectedSha,
        expectNotFound: expectNotFound,
      ));
      state.pushedContents.add(content);
      return CategoryGiteePushResult.success(created: false);
    },
  );
}

CategoryDocument _remoteDocument(String id, String name) {
  return CategoryDocument(
    updatedAt: 200,
    categories: [
      Category(
        id: id,
        name: name,
        color: Colors.blue,
        updatedAt: 200,
      ),
    ],
  );
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

Future<TimeProvider> _createProvider(
  _CategoryRemoteState state, {
  Map<String, Object> initialPreferences = const {},
}) async {
  SharedPreferences.setMockInitialValues({
    ...initialPreferences,
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: DiaryKind.g.code,
  });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  final provider = TimeProvider(
    identityModePlatformOverride: true,
    googleCalendarSyncPlatformOverride: false,
    scheduleSyncDependencies: _offlineScheduleDependencies(),
    categorySyncDependencies: _categoryDependencies(state),
  );
  await _waitUntil(() => provider.shellStatus.isInitialLoadFinished);
  await _waitUntil(() => state.pullRequests.isNotEmpty);
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(AppIdentityService.resetForTesting);

  tearDown(() {
    AppIdentityService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
  });

  test('收到远端子事件删除后在本机恢复删除关系，不把关系写入分类文档', () async {
    final old = Category(
      id: 'study',
      name: '学习',
      color: Colors.blue,
      subCategories: ['阅读', '英语'],
      updatedAt: 100,
    );
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      CategoryDocument(
        updatedAt: 200,
        categories: [
          old.copyWith(subCategories: ['英语'], updatedAt: 200)
        ],
      ),
      nowMs: 200,
    );
    final provider = await _createProvider(
      state,
      initialPreferences: {
        AppIdentityResolver.dataKey(DiaryKind.g, 'categories'): [
          jsonEncode(old.toJson()),
        ],
      },
    );
    addTearDown(provider.dispose);
    await _waitUntil(() => provider.scheduleQuery.categories.any((category) =>
        category.id == old.id && !category.subCategories.contains('阅读')));
    expect(
      provider.eventHistory.deletedEventRelations.any((relation) =>
          relation.categoryId == old.id &&
          relation.parentName == '学习' &&
          relation.eventName == '阅读'),
      isTrue,
    );
    expect(await provider.syncActions.retryLocalSave(), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getStringList(
          AppIdentityResolver.dataKey(DiaryKind.g, 'deleted_relations')),
      isNotEmpty,
    );
    expect(jsonDecode(state.contents['g']!)['deletedRelations'], isNull);
  });

  test('新设备仅有旧日程和远端当前分类时仍能识别已删除子事件', () async {
    final date = DateTime.now();
    final key = '${date.year}-${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      CategoryDocument(updatedAt: 200, categories: [
        Category(
          id: 'study',
          name: '学习',
          color: Colors.blue,
          subCategories: ['英语'],
          updatedAt: 200,
        ),
      ]),
      nowMs: 200,
    );
    final provider = await _createProvider(
      state,
      initialPreferences: {
        AppIdentityResolver.dataKey(DiaryKind.g, 'daily_slots'): jsonEncode({
          key: [
            {'i': 0, 'l': '阅读', 'cid': 'study', 'ts': 1},
          ],
        }),
      },
    );
    addTearDown(provider.dispose);
    await _waitUntil(
        () => provider.scheduleQuery.categories.any((item) => item.id == 'study'));
    expect(
        provider.statistics.getParentStatistics(date, date)['已删除'], closeTo(1 / 6, 1e-9));
    final history = provider.eventHistory.getEventHistory('已删除', 0);
    final item = history.values.expand((items) => items).single;
    expect(item.label, '阅读');
    expect(item.parentName, '学习');
  });

  test('回到前台时在冷却时间内不会重复拉取分类', () async {
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      _remoteDocument('g-remote', '远端分类'),
      nowMs: 200,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    expect(state.pullRequests, ['g']);
    expect(provider.scheduleQuery.categories.any((c) => c.name == '远端分类'), isTrue);

    await provider.syncActions.onAppResumed();
    expect(state.pullRequests, ['g']);
  });

  test('切换身份后强制拉取新身份的分类', () async {
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      _remoteDocument('g-remote', '乖乖分类'),
      nowMs: 200,
    );
    state.contents['j'] = encodeCategoryDocument(
      _remoteDocument('j-remote', '晶晶分类'),
      nowMs: 300,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    await provider.identityActions.setScheduleUser(DiaryKind.j);
    await _waitUntil(() => state.pullRequests.length >= 2);

    expect(state.pullRequests, ['g', 'j']);
    expect(provider.scheduleQuery.categories.any((c) => c.name == '晶晶分类'), isTrue);
  });

  test('手动同步会强制刷新分类', () async {
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      _remoteDocument('g-remote', '远端分类'),
      nowMs: 200,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    await provider.syncAll();

    await _waitUntil(() => state.pullRequests.length >= 2);
    expect(state.pullRequests, ['g', 'g']);
  });

  test('分类推送带上本次拉取得到的 sha（乐观并发）', () async {
    final state = _CategoryRemoteState();
    state.contents['g'] = encodeCategoryDocument(
      _remoteDocument('g-remote', '远端分类'),
      nowMs: 200,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    // 分类推送走 3 秒防抖，触发一次本地变更后等待它落地。
    provider.addCategory(Category(name: '本地新分类', color: Colors.green));
    await _waitUntil(() => state.pushRequests.isNotEmpty);

    expect(state.pushRequests.last.userCode, 'g');
    expect(state.pushRequests.last.expectedSha, 'sha-g');
    expect(state.pushRequests.last.expectNotFound, isFalse);
  });

  test('重试时远端已包含相同分类不会重复推送', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    provider.addCategory(Category(name: '本地分类', color: Colors.green));
    state.contents['g'] = encodeCategoryDocument(
      CategoryDocument(
        updatedAt: 999,
        categories: List<Category>.from(provider.scheduleQuery.categories),
      ),
      nowMs: 999,
    );

    final result = await provider.syncModuleForCenter(SyncModule.categories);

    expect(result.status, SyncModuleStatus.success);
    expect(result.message, '分类已确认与远端一致');
    expect(state.pushRequests, isEmpty);
  });

  test('远端分类仅格式不规范时，重试仍会推送规范化修复', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    // 先制造一个待上传状态，再让远端只存在名称首尾空白的格式问题。
    provider.addCategory(Category(name: '本地分类', color: Colors.green));
    final categories = provider.scheduleQuery.categories.toList(growable: false);
    final malformedCategories = [
      categories.first.copyWith(name: ' ${categories.first.name} '),
      ...categories.skip(1),
    ];
    state.contents['g'] = jsonEncode({
      'updated_at': 999,
      'categories':
          malformedCategories.map((category) => category.toJson()).toList(),
      'deletedCategories': const <String, int>{},
    });

    final result = await provider.syncModuleForCenter(SyncModule.categories);

    expect(result.status, SyncModuleStatus.success);
    expect(state.pushRequests, hasLength(1));
    expect(state.pushedContents, hasLength(1));
    final pushed = parseCategoryDocument(state.pushedContents.single);
    expect(
      pushed.categories
          .every((category) => category.name == category.name.trim()),
      isTrue,
    );
  });

  test('新增和重命名分类时阻止重复名称，并规范首尾空白', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    expect(
      provider.addCategory(
        Category(
          name: '  新分类  ',
          color: Colors.blue,
          subCategories: [' 子事件 '],
        ),
      ),
      isTrue,
    );
    final added = provider.scheduleQuery.categories.last;
    expect(added.name, '新分类');
    expect(added.subCategories, ['子事件']);

    expect(
      provider.addCategory(Category(name: '新分类', color: Colors.red)),
      isFalse,
    );
    expect(
      provider.scheduleQuery.categories.where((category) => category.name == '新分类'),
      hasLength(1),
    );

    expect(
      provider.addCategory(Category(name: '另一个分类', color: Colors.green)),
      isTrue,
    );
    final secondIndex = provider.scheduleQuery.categories
        .lastIndexWhere((category) => category.name == '另一个分类');
    final second = provider.scheduleQuery.categories[secondIndex];
    expect(
      provider.updateCategory(
        secondIndex,
        Category(id: second.id, name: ' 新分类 ', color: Colors.green),
      ),
      isFalse,
    );
    expect(provider.scheduleQuery.categories[secondIndex].name, '另一个分类');
  });

  test('同一分类内阻止重复子事件（包括可见和隐藏列表）', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    expect(
      provider.addCategory(
        Category(
          name: '父事件',
          color: Colors.blue,
          subCategories: ['会议'],
          hiddenSubCategories: [' 会议 '],
        ),
      ),
      isFalse,
    );
    expect(
        provider.scheduleQuery.categories.any((category) => category.name == '父事件'), isFalse);
  });

  test('启动加载会规范化存量同名分类并迁移时间块分类 ID', () async {
    final state = _CategoryRemoteState();
    final oldCategory = Category(
      id: 'old-category',
      name: ' 工作 ',
      color: Colors.blue,
      updatedAt: 100,
    );
    final newCategory = Category(
      id: 'new-category',
      name: '工作',
      color: Colors.red,
      updatedAt: 200,
    );
    final provider = await _createProvider(
      state,
      initialPreferences: {
        AppIdentityResolver.dataKey(DiaryKind.g, 'categories'): [
          jsonEncode(oldCategory.toJson()),
          jsonEncode(newCategory.toJson())
        ],
        AppIdentityResolver.dataKey(DiaryKind.g, 'daily_slots'): jsonEncode({
          '2026-09-06': [
            {
              'i': 0,
              'l': '工作',
              'cid': 'old-category',
              'c': Colors.blue.toARGB32(),
              'ts': 300,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    final workCategories =
        provider.scheduleQuery.categories.where((category) => category.name == '工作').toList();
    expect(workCategories, hasLength(1));
    expect(workCategories.single.id, 'new-category');
    expect(
        provider.scheduleQuery.getSlotsForDate('2026-09-06')![0].categoryId, 'new-category');
  });

  test('启动加载空 ID 同名分类时保留较新载荷和有效引用 ID', () async {
    final state = _CategoryRemoteState();
    final newerWithoutId = Category(
      id: '',
      name: '工作',
      color: Colors.red,
      updatedAt: 500,
    );
    final olderWithId = Category(
      id: 'local1',
      name: ' 工作 ',
      color: Colors.blue,
      updatedAt: 100,
    );
    final provider = await _createProvider(
      state,
      initialPreferences: {
        AppIdentityResolver.dataKey(DiaryKind.g, 'categories'): [
          jsonEncode(newerWithoutId.toJson()),
          jsonEncode(olderWithId.toJson()),
        ],
        AppIdentityResolver.dataKey(DiaryKind.g, 'daily_slots'): jsonEncode({
          '2026-09-06': [
            {
              'i': 0,
              'l': '工作',
              'cid': 'local1',
              'c': Colors.blue.toARGB32(),
              'ts': 300,
            },
          ],
        }),
      },
    );
    addTearDown(provider.dispose);

    final workCategories =
        provider.scheduleQuery.categories.where((category) => category.name == '工作').toList();
    expect(workCategories, hasLength(1));
    expect(workCategories.single.id, 'local1');
    expect(
      workCategories.single.color.toARGB32(),
      Colors.red.toARGB32(),
    );
    expect(
      provider.scheduleQuery.getSlotsForDate('2026-09-06')![0].categoryId,
      'local1',
    );
  });

  test('备份导入会合并同名分类并迁移时间块分类 ID', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    final backup = {
      'version': backupVersion,
      'categories': [
        Category(
          id: 'old-category',
          name: ' 工作 ',
          color: Colors.blue,
          updatedAt: 100,
        ).toJson(),
        Category(
          id: 'new-category',
          name: '工作',
          color: Colors.red,
          updatedAt: 200,
        ).toJson(),
      ],
      'dailySlots': {
        '2026-09-06': [
          {
            'i': 0,
            'l': '工作',
            'cid': 'old-category',
            'c': Colors.blue.toARGB32(),
            'ts': 300,
          },
        ],
      },
    };

    await provider.backupActions.importBackupJson(jsonEncode(backup));

    final workCategories =
        provider.scheduleQuery.categories.where((category) => category.name == '工作').toList();
    expect(workCategories, hasLength(1));
    expect(workCategories.single.id, 'new-category');
    expect(
        provider.scheduleQuery.getSlotsForDate('2026-09-06')![0].categoryId, 'new-category');
  });

  test('新装不再注入默认分类：本地只剩「临时」', () async {
    final state = _CategoryRemoteState();
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    expect(
      provider.scheduleQuery.categories.map((category) => category.name).toList(),
      ['临时'],
    );
    expect(state.pushRequests, isEmpty);
  });

  test('本地只有「临时」时采纳远端分类，绝不推送覆盖远端', () async {
    final state = _CategoryRemoteState();
    state.contents[DiaryKind.g.code] = encodeCategoryDocument(
      _remoteDocument('remote-1', '学习'),
      nowMs: 200,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    final names = provider.scheduleQuery.categories.map((category) => category.name).toList();
    // 远端真实分类被采纳，本机「临时」入口仍在
    expect(names, contains('学习'));
    expect(names, contains('临时'));
    // 本地没有可同步的真实分类，等待防抖窗口后也不应产生任何推送
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(state.pushRequests, isEmpty);
  });

  test('真实新增分类会推送，且推送内容不含「临时」', () async {
    final state = _CategoryRemoteState();
    state.contents[DiaryKind.g.code] = encodeCategoryDocument(
      _remoteDocument('remote-1', '学习'),
      nowMs: 200,
    );
    final provider = await _createProvider(state);
    addTearDown(provider.dispose);

    provider.addCategory(Category(name: '自定义', color: Colors.red));
    await _waitUntil(() => state.pushRequests.isNotEmpty);

    final pushed = parseCategoryDocument(state.pushedContents.last);
    final names = pushed.categories.map((category) => category.name).toList();
    expect(names, contains('自定义'));
    expect(names, contains('学习'));
    expect(names, isNot(contains('临时')));
  });

  test('被历史默认种子污染的设备会被远端治愈，且不再推送种子', () async {
    // 旧版新装留下的种子：学习[阅读,编程]/工作[会议,文档]/运动，updatedAt 完全相同
    const seedTs = 1791725249661;
    final seedPrefs = {
      AppIdentityResolver.dataKey(DiaryKind.g, 'categories'): [
        jsonEncode(Category(
          id: 'seed-study',
          name: '学习',
          color: Colors.amber,
          subCategories: ['阅读', '编程'],
          updatedAt: seedTs,
        ).toJson()),
        jsonEncode(Category(
          id: 'seed-work',
          name: '工作',
          color: Colors.blue,
          subCategories: ['会议', '文档'],
          updatedAt: seedTs,
        ).toJson()),
        jsonEncode(Category(
          id: 'seed-sport',
          name: '运动',
          color: Colors.green,
          updatedAt: seedTs,
        ).toJson()),
      ],
    };

    final state = _CategoryRemoteState();
    state.contents[DiaryKind.g.code] = encodeCategoryDocument(
      CategoryDocument(
        updatedAt: 100,
        categories: [
          Category(
            id: 'real-study',
            name: '学习',
            color: Colors.amber,
            subCategories: ['多邻国', '看书'],
            updatedAt: 100,
          ),
          Category(
            id: 'real-work',
            name: '工作',
            color: Colors.blue,
            subCategories: ['投简历', '面试'],
            updatedAt: 100,
          ),
        ],
      ),
      nowMs: 100,
    );

    final provider =
        await _createProvider(state, initialPreferences: seedPrefs);
    addTearDown(provider.dispose);

    final byName = {
      for (final category in provider.scheduleQuery.categories) category.name: category,
    };
    // 种子版的 学习/工作 被远端真实数据治愈
    expect(byName['学习']!.subCategories, ['多邻国', '看书']);
    expect(byName['工作']!.subCategories, ['投简历', '面试']);
    // 种子多出来的「运动」被清掉，本机「临时」入口保留
    expect(byName.containsKey('运动'), isFalse);
    expect(byName.containsKey('临时'), isTrue);
    // 不产生推送
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(state.pushRequests, isEmpty);
  });
}
