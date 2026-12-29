import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/contracts.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/screens/home_screen.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/utils/timeline_geometry.dart';
import 'package:time_manager/widgets/time_grid.dart';

class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?> attemptLightweightAuthentication(
    AttemptLightweightAuthenticationParameters params,
  ) async {
    return null;
  }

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
  ) async {
    return null;
  }

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
    ServerAuthorizationTokensForScopesParameters params,
  ) async {
    return null;
  }

  @override
  Future<void> clearAuthorizationToken(
      ClearAuthorizationTokenParams params) async {}

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

void _installPluginMocks() {
  SharedPreferences.setMockInitialValues({
    'categories': <String>[],
    'daily_slots': jsonEncode(<String, Object>{}),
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
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => '/tmp/time_manager_now_scroll_test',
  );
}

final _axisFinder = find.byKey(const ValueKey('home-time-axis'));

ScrollController _axis(WidgetTester tester) =>
    tester.widget<ListView>(_axisFinder).controller!;

double _expectedOffset(WidgetTester tester, DateTime now) {
  final position = _axis(tester).position;
  return timelineScrollOffsetForNow(
    layout: TimelineLayout.compact,
    minutesOfDay: minutesOfDayOf(now),
    rowExtent: AppSizes.gridRow,
    topPadding: AppSpacing.sm,
    viewportExtent: position.viewportDimension,
    maxScrollExtent: position.maxScrollExtent,
  );
}

Future<TimeProvider> _pumpHome(
  WidgetTester tester, {
  required DateTime Function() clock,
  Size? phoneSize,
  double density = 1,
}) async {
  _installPluginMocks();
  tester.view.physicalSize = phoneSize ?? const Size(1000, 800);
  tester.view.devicePixelRatio = density;
  addTearDown(tester.view.reset);

  final provider = TimeProvider();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<TimeProvider>.value(value: provider),
        ListenableProvider<ScheduleQuery>.value(value: provider.scheduleQuery),
        ListenableProvider<SyncStatusView>.value(value: provider.syncStatus),
        ListenableProvider<SettingsStatusView>.value(
            value: provider.settingsStatus),
        ListenableProvider<StatisticsQuery>.value(value: provider.statistics),
        ListenableProvider<EventHistoryQuery>.value(
            value: provider.eventHistory),
        ListenableProvider<ShellStatusView>.value(value: provider.shellStatus),
        ListenableProvider<TargetStatsQuery>.value(value: provider.targetStats),
        ListenableProvider<CategorySidebarView>.value(
            value: provider.categorySidebar),
        InheritedProvider<ScheduleActions>.value(
            value: provider.scheduleActions),
        InheritedProvider<CategoryActions>.value(
            value: provider.categoryActions),
        InheritedProvider<TemplateActions>.value(
            value: provider.templateActions),
        InheritedProvider<TargetActions>.value(value: provider.targetActions),
        InheritedProvider<SyncActions>.value(value: provider.syncActions),
        InheritedProvider<IdentityActions>.value(
            value: provider.identityActions),
        InheritedProvider<BackupActions>.value(value: provider.backupActions),
        Provider<TimeProviderSearchSource>.value(
          value: TimeProviderSearchSource(provider),
        ),
        ChangeNotifierProvider(create: (_) => DesktopLayoutProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: phoneSize == null
            ? HomeScreen(clock: clock, desktopLayoutOverride: true)
            : Padding(
                // 预留系统栏和主导航所占的高度。
                padding: const EdgeInsets.only(top: 32, bottom: 104),
                child: HomeScreen(clock: clock, desktopLayoutOverride: false),
              ),
      ),
    ),
  );
  for (var i = 0; i < 40 && !provider.shellStatus.isInitialLoadFinished; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 5));
  return provider;
}

DateTime _day(DateTime base, int delta) =>
    DateTime(base.year, base.month, base.day + delta);

void main() {
  for (final (model, size, density) in [
    ('小米 13', const Size(1080, 2400), 2.75),
    ('小米 13 大显示比例', const Size(1080, 2400), 3.0),
    ('荣耀 200', const Size(1200, 2664), 3.125),
    ('荣耀 200 大显示比例', const Size(1200, 2664), 3.25),
  ]) {
    testWidgets('$model 折叠时完整显示 06:00 至午夜，展开后可滚动', (tester) async {
      final today = DateTime.now();
      final provider = await _pumpHome(tester,
          clock: () => DateTime(today.year, today.month, today.day, 23, 30),
          phoneSize: size,
          density: density);
      final axis = _axis(tester);
      TimeGrid grid() => tester.widget<TimeGrid>(find.byType(TimeGrid));
      expect(axis.position.maxScrollExtent, closeTo(0, 0.001));
      expect(grid().controller.position.maxScrollExtent, closeTo(0, 0.001));
      expect(find.text('06:00').hitTestable(), findsOneWidget);
      expect(find.text('23:00').hitTestable(), findsOneWidget);
      final rect = tester.getRect(find.byType(TimeGrid));
      final height = grid().rowExtent;
      final marker = find.byKey(const ValueKey('current-time-marker'));
      expect(tester.getBottomLeft(marker).dy, closeTo(rect.bottom, 0.01));
      expect(grid().verticalPadding, 0);
      expect(rect.height, closeTo(19 * height, 0.001));
      expect(rect.bottom, closeTo(size.height / density - 104, 0.001));
      expect(tester.getCenter(find.text('23:00')).dy,
          closeTo(rect.bottom - height / 2, 0.5));
      final lastSlot =
          Offset(rect.right - rect.width / 12, rect.top + 18.5 * height);
      await tester.tapAt(lastSlot);
      await tester.pump(const Duration(milliseconds: 400));
      expect(grid().dragStartIndex, 143);
      await tester.tapAt(lastSlot);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('展开 00:00–06:00'));
      await tester.pumpAndSettle();
      expect(axis.position.maxScrollExtent, greaterThan(0));
      expect(grid().rowExtent, AppSizes.gridRow);
      expect(grid().verticalPadding, AppSpacing.sm);
      await tester.drag(_axisFinder, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(axis.offset, greaterThan(0));
      expect(grid().controller.offset, closeTo(axis.offset, 0.5));
      axis.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('收起 00:00–06:00'));
      await tester.pumpAndSettle();
      expect(axis.position.maxScrollExtent, closeTo(0, 0.001));
      expect(grid().rowExtent, height);

      const label = '检查早晚日程长标题';
      provider.scheduleActions.assignCategoryToSlots(
        {36, 138, 139, 140, 141, 142, 143},
        Category(name: label, color: Colors.blue),
      );
      await tester.pump();
      final events = find.descendant(
          of: find.byType(TimeGrid), matching: find.text(label));
      expect(events, findsNWidgets(2));
      expect(tester.getCenter(events.first).dy,
          closeTo(tester.getCenter(find.text('06:00')).dy, 1));
      expect(tester.getBottomLeft(events.last).dy, lessThan(rect.bottom));
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('首次打开滚到「现在」附近', (tester) async {
    final now = DateTime(2026, 10, 29, 15, 30);
    await _pumpHome(tester, clock: () => now);

    expect(_axis(tester).offset, closeTo(_expectedOffset(tester, now), 0.5));
    expect(_axis(tester).offset, greaterThan(0));
  });

  testWidgets('停在历史日期时保持用户滚动位置', (tester) async {
    final now = DateTime(2026, 10, 29, 15, 30);
    final provider = await _pumpHome(tester, clock: () => now);

    _axis(tester).jumpTo(0);
    await tester.pump();

    provider.scheduleActions.goToDate(_day(now, -1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(_axis(tester).offset, 0);
  });

  testWidgets('从别的日期切回今天会重新定位', (tester) async {
    final now = DateTime(2026, 10, 29, 15, 30);
    final provider = await _pumpHome(tester, clock: () => now);

    provider.scheduleActions.goToDate(_day(now, -1));
    await tester.pump();
    expect(provider.scheduleQuery.currentDate, _day(now, -1), reason: '应能切到昨天');
    _axis(tester).jumpTo(0);
    await tester.pump();

    provider.scheduleActions.goToDate(_day(now, 0));
    await tester.pump();
    expect(provider.scheduleQuery.currentDate, _day(now, 0), reason: '应能切回今天');
    // 定位动画在 post-frame 里启动，需要再走两帧才滚完。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(_axis(tester).offset, closeTo(_expectedOffset(tester, now), 1));
  });
}
