import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/theme/app_tokens.dart';

import 'support/fake_main_tab_preferences_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('记录页默认一天，三天偏好独立持久化', () async {
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.recordDayCount, 1);
    await provider.setRecordDayCount(3);
    await provider.setNavigationLayout(DesktopNavigationLayout.side);
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.recordDayCount, 3);
    expect(restored.navigationLayout, DesktopNavigationLayout.side);
    await restored.setRecordDayCount(1);
    expect(() => restored.setRecordDayCount(2), throwsArgumentError);
  });

  test('两种导航共用事件栏默认宽度，重启与切身份保留偏好', () async {
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.navigationLayout, DesktopNavigationLayout.bottom);
    expect(
        provider.categoryPanelWidth, AppSizes.desktopCategoryPanelDefaultWidth);
    await provider.setNavigationLayout(DesktopNavigationLayout.side);
    expect(
        provider.categoryPanelWidth, AppSizes.desktopCategoryPanelDefaultWidth);
    await provider.setCategoryPanelWidth(380);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('schedule_user_kind', 'j');
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.navigationLayout, DesktopNavigationLayout.side);
    expect(restored.categoryPanelWidth, 380);
    expect(
        prefs.getKeys().where((key) => key.startsWith('identity_')), isEmpty);
    await provider.setNavigationLayout(DesktopNavigationLayout.bottom);
    expect(provider.categoryPanelWidth, 380);
    await provider.resetCategoryPanelWidth();
    expect(
        provider.categoryPanelWidth, AppSizes.desktopCategoryPanelDefaultWidth);
  });

  test('损坏或未知设置保持旧导航，有效宽度单独恢复并收敛到边界', () async {
    for (final raw in [
      '{broken',
      '[]',
      jsonEncode({'navigation': 'future'})
    ]) {
      SharedPreferences.setMockInitialValues(
          {DesktopLayoutProvider.storageKey: raw});
      final provider = DesktopLayoutProvider();
      await provider.ready;
      expect(provider.navigationLayout, DesktopNavigationLayout.bottom);
      expect(provider.categoryPanelWidth,
          AppSizes.desktopCategoryPanelDefaultWidth);
      provider.dispose();
    }
    SharedPreferences.setMockInitialValues({
      DesktopLayoutProvider.storageKey:
          jsonEncode({'navigation': 'side', 'categoryWidth': 10000}),
    });
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.navigationLayout, DesktopNavigationLayout.side);
    expect(provider.categoryPanelWidth, AppSizes.categoryPanelMaxWidth);
    expect(
        () => provider.setCategoryPanelWidth(double.nan), throwsArgumentError);
    expect(() => provider.setCategoryPanelWidth(double.infinity),
        throwsArgumentError);
    await provider.setCategoryPanelWidth(-10);
    expect(provider.categoryPanelWidth, AppSizes.categoryPanelMinWidth);
  });

  test('同时切导航和调宽不会相互覆盖', () async {
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await Future.wait([
      provider.setNavigationLayout(DesktopNavigationLayout.side),
      provider.setCategoryPanelWidth(320),
    ]);
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.navigationLayout, DesktopNavigationLayout.side);
    expect(restored.categoryPanelWidth, 320);
  });

  test('出行统计尺寸逐项保存、复位，与其它桌面布局写入互不覆盖', () async {
    const height = TravelStatsDimension.overviewHeight;
    const table = TravelStatsDimension.tableWidth;
    const month = TravelStatsDimension.monthWidth;
    SharedPreferences.setMockInitialValues({
      DesktopLayoutProvider.storageKey: jsonEncode({
        'travelStats': {
          'overviewHeight': 'bad',
          'monthWidth': -1,
          'tableWidth': 800
        },
      }),
    });
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.travelStatsSize(height), isNull);
    expect(provider.travelStatsSize(month), isNull);
    expect(provider.travelStatsSize(table), 800);
    expect(() => provider.setTravelStatsSize(table, double.nan),
        throwsArgumentError);
    await Future.wait([
      provider.setTravelStatsSize(height, 192),
      provider.setNavigationLayout(DesktopNavigationLayout.side),
      provider.setTravelStatsSize(month, 120),
      provider.setTravelStatsSize(table, null),
    ]);
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.travelStatsSize(height), 192);
    expect(restored.travelStatsSize(month), 120);
    expect(restored.travelStatsSize(table), isNull);
    expect(restored.navigationLayout, DesktopNavigationLayout.side);
  });

  test('写盘失败保持原布局，重建不读失败缓存，后续保存可恢复', () async {
    final originalStore = SharedPreferencesStorePlatform.instance;
    final store = FakeMainTabPreferencesStore(rejectWrites: true);
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() => SharedPreferencesStorePlatform.instance = originalStore);
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    await expectLater(
        provider.setNavigationLayout(DesktopNavigationLayout.side),
        throwsStateError);
    expect(provider.navigationLayout, DesktopNavigationLayout.bottom);
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.navigationLayout, DesktopNavigationLayout.bottom);
    const height = TravelStatsDimension.overviewHeight;
    await expectLater(
        provider.setTravelStatsSize(height, 190), throwsStateError);
    expect(provider.travelStatsSize(height), isNull);
    store.rejectWrites = false;
    await provider.setCategoryPanelWidth(300);
    await provider.setNavigationLayout(DesktopNavigationLayout.side);
    expect(provider.navigationLayout, DesktopNavigationLayout.side);
    expect(provider.categoryPanelWidth, 300);
  });

  test('打卡卡片顺序与大小默认值、重启恢复与重置', () async {
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    expect(provider.checkInOrder, isEmpty);
    expect(provider.checkInWidthFor('g1'), CheckInGoalCardWidth.half);
    expect(provider.checkInHeightFor('g1'), isNull);

    await provider.reorderCheckInGoals(['g2', 'g1']);
    await provider.setCheckInGoalWidth('g1', CheckInGoalCardWidth.full);
    await provider.setCheckInGoalHeight('g1', 260);
    expect(provider.checkInOrder, ['g2', 'g1']);
    expect(provider.checkInWidthFor('g1'), CheckInGoalCardWidth.full);
    expect(provider.checkInHeightFor('g1'), 260);

    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.checkInOrder, ['g2', 'g1']);
    expect(restored.checkInWidthFor('g1'), CheckInGoalCardWidth.full);
    expect(restored.checkInWidthFor('g2'), CheckInGoalCardWidth.half);
    expect(restored.checkInHeightFor('g1'), 260);
    expect(restored.checkInHeightFor('g2'), isNull);

    // 重置只清打卡布局，导航等其他设置保留。
    await restored.setNavigationLayout(DesktopNavigationLayout.side);
    await restored.resetCheckInGoalLayout();
    expect(restored.checkInOrder, isEmpty);
    expect(restored.checkInHeightFor('g1'), isNull);
    expect(restored.checkInWidthFor('g1'), CheckInGoalCardWidth.half);
    expect(restored.navigationLayout, DesktopNavigationLayout.side);
  });

  test('卡片高度收敛到边界，非有限值抛错，损坏字段不影响其他键', () async {
    final provider = DesktopLayoutProvider();
    addTearDown(provider.dispose);
    await provider.ready;
    await provider.setCheckInGoalHeight('low', 10);
    expect(
        provider.checkInHeightFor('low'), AppSizes.desktopCheckInGoalMinHeight);
    await provider.setCheckInGoalHeight('high', 9999);
    expect(provider.checkInHeightFor('high'),
        AppSizes.desktopCheckInGoalMaxHeight);
    expect(
      () => provider.setCheckInGoalHeight('bad', double.nan),
      throwsArgumentError,
    );
    await provider.setCheckInGoalHeight('low', null);
    expect(provider.checkInHeightFor('low'), isNull);

    SharedPreferences.setMockInitialValues({
      DesktopLayoutProvider.storageKey: jsonEncode({
        'navigation': 'side',
        'checkInOrder': ['a', 3, 'b'],
        'checkInWidth': {'a': 'full', 'b': 'future'},
        'checkInHeight': {'a': 9999, 'b': 'tall'},
      }),
    });
    final parsed = DesktopLayoutProvider();
    addTearDown(parsed.dispose);
    await parsed.ready;
    expect(parsed.navigationLayout, DesktopNavigationLayout.side);
    expect(parsed.checkInOrder, ['a', 'b']);
    expect(parsed.checkInWidthFor('a'), CheckInGoalCardWidth.full);
    expect(parsed.checkInWidthFor('b'), CheckInGoalCardWidth.half);
    expect(parsed.checkInHeightFor('a'), AppSizes.desktopCheckInGoalMaxHeight);
    expect(parsed.checkInHeightFor('b'), isNull);
  });
}
