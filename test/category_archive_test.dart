import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/schedule_gitee_service.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';
import 'package:time_manager/theme/app_semantic_colors.dart';

final exam = Category(
  id: 'exam',
  name: '复试',
  color: AppSemanticColors.brand,
  subCategories: const ['复试简历'],
  updatedAt: 1,
);

final study = Category(
  id: 'study',
  name: '学习',
  color: AppSemanticColors.info,
  updatedAt: 1,
);

Future<TimeProvider> providerWith(List<Category> categories) async {
  SharedPreferences.setMockInitialValues({
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: 'j',
    'identity_j_categories': [
      for (final category in categories) jsonEncode(category.toJson()),
    ],
  });
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null);
  messenger.setMockMethodCallHandler(
      const MethodChannel('home_widget'), (call) async => null);
  final provider = TimeProvider(
    identityModePlatformOverride: true,
    googleCalendarSyncPlatformOverride: false,
    scheduleGiteeDebounce: const Duration(days: 1),
    localSaveDebounce: const Duration(days: 1),
    saveDataOverride: () async => true,
    scheduleSyncDependencies: ScheduleSyncDependencies(
      loadToken: () async => null,
      listPaths: ({required token, required userCode}) async =>
          ScheduleGiteeListWithShaResult.error('offline'),
      pullDay: ({required token, required dateKey, required userCode}) async =>
          ScheduleGiteePullResult.error('offline'),
    ),
  );
  await provider.waitForSyncReady();
  addTearDown(provider.dispose);
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(AppIdentityService.resetForTesting);
  tearDown(AppIdentityService.resetForTesting);

  test('归档后从首页列表消失，恢复后回到未归档区末尾', () async {
    final provider = await providerWith([study, exam]);

    expect(provider.categoryActions.setCategoryArchived(exam.id, true), isTrue);
    expect(provider.categorySidebar.activeCategories.map((category) => category.id),
        isNot(contains(exam.id)));
    expect(provider.categorySidebar.archivedCategories.map((category) => category.id),
        contains(exam.id));
    // 归档项固定在完整列表末尾，首页才能直接复用下标。
    expect(provider.scheduleQuery.categories.last.id, exam.id);

    expect(provider.categoryActions.setCategoryArchived(exam.id, false), isTrue);
    expect(provider.categorySidebar.activeCategories.map((category) => category.id),
        contains(exam.id));
    expect(provider.categorySidebar.archivedCategories, isEmpty);
    expect(provider.categorySidebar.activeCategories.last.id, exam.id);
  });

  test('归档事件的历史仍按原事件统计，不落进临时', () async {
    final provider = await providerWith([study, exam]);
    provider.scheduleActions.assignCategoryToSlots({0, 1, 2}, exam);
    provider.categoryActions.setCategoryArchived(exam.id, true);

    final now = DateTime.now();
    final stats = provider.statistics.getStatisticsWithTemporaryGrouped(
      DateTime(now.year, now.month, now.day),
      now,
    );

    expect(stats['复试'], closeTo(0.5, 1e-9));
    expect(stats.containsKey('临时'), isFalse);
  });

  test('临时分类不可归档', () async {
    final provider = await providerWith([study]);
    final temporary = provider.scheduleQuery.categories.firstWhere(
        (category) => category.name == TimeProvider.temporaryCategoryName);

    expect(provider.categoryActions.setCategoryArchived(temporary.id, true), isFalse);
    expect(
      provider.categorySidebar.activeCategories.any((category) => category.id == temporary.id),
      isTrue,
    );
  });

  test('新事件插在归档项之前', () async {
    final provider = await providerWith([study, exam]);
    provider.categoryActions.setCategoryArchived(exam.id, true);

    final added = Category(
      id: 'new',
      name: '新事件',
      color: AppSemanticColors.brand,
      updatedAt: 2,
    );
    expect(provider.addCategory(added), isTrue);

    expect(provider.categorySidebar.activeCategories.last.id, added.id);
    expect(provider.scheduleQuery.categories.last.id, exam.id);
  });

  test('排序不会把未归档事件挪进归档区', () async {
    final provider = await providerWith([study, exam]);
    provider.categoryActions.setCategoryArchived(exam.id, true);

    // 未归档前缀是「学习 + 临时」，任何排序都不应把归档项挪走。
    provider.categoryActions.reorderCategories(0, 99);
    expect(
      provider.categorySidebar.activeCategories.map((category) => category.id),
      contains(study.id),
    );
    expect(provider.scheduleQuery.categories.last.id, exam.id);
  });
}
