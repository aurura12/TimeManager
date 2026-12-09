import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:time_manager/models/global_search_result.dart';
import 'package:time_manager/screens/global_search_screen.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/unified_search_service.dart';
import 'package:time_manager/theme/app_theme.dart';

void _installPluginMocks() {
  SharedPreferences.setMockInitialValues({
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: 'j',
  });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(AppIdentityService.resetForTesting);
  tearDown(AppIdentityService.resetForTesting);

  testWidgets('全局搜索的相对区间跨午夜后按新的一天重算', (tester) async {
    _installPluginMocks();
    var clock = DateTime(2026, 9, 15, 23, 59, 59);
    final index = GlobalSearchIndex([
      GlobalSearchResult(
        type: GlobalSearchContentType.travel,
        date: DateTime(2026, 9, 14),
        title: '杭州西湖',
        summary: '地点：杭州西湖 · 事件：散步',
        details: '杭州西湖\n散步',
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: GlobalSearchScreen(
          searchService: UnifiedSearchService.fromIndex(index),
          clock: () => clock,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '西湖');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('杭州西湖'), findsOneWidget);

    clock = DateTime(2026, 9, 22, 0, 0, 5);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    // 「近 7 天」平移到新的一天后，旧结果不再命中
    expect(find.text('杭州西湖'), findsNothing);
  });
}
