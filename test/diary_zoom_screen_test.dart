import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/providers/controllers/diary_zoom_controller.dart';
import 'package:time_manager/screens/diary_screen.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/diary_local_store.dart';
import 'package:time_manager/services/diary_reading_preferences_store.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/utils/platform_features.dart';
import 'package:time_manager/widgets/diary_markdown.dart';

import 'support/contracts.dart';

void _installPluginMocks() {
  SharedPreferences.setMockInitialValues({});
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => '/tmp/time_manager_diary_zoom_screen_test',
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('home_widget'),
    (call) async => null,
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _prepare(
  WidgetTester tester, {
  required DiaryKind identity,
  double? zoom,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 800);
  addTearDown(tester.view.reset);
  _installPluginMocks();
  SharedPreferences.setMockInitialValues({
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: identity.code,
    if (zoom != null) DiaryReadingPreferencesStore.zoomKey: zoom,
  });
}

Future<void> _pumpDiary(WidgetTester tester, DateTime day) async {
  await tester.pumpWidget(
    withTestPorts(
      MaterialApp(
        theme: AppTheme.light(),
        home: DiaryScreen(initialDate: day),
      ),
    ),
  );
  await _pumpUntil(tester, find.text('预览'));
}

void main() {
  setUp(AppIdentityService.resetForTesting);
  tearDown(AppIdentityService.resetForTesting);

  final day = DateTime(2026, 12, 19);

  testWidgets('预览读取本地缩放设置，编辑框字号不跟着缩放，点击小标写回 100%', (tester) async {
    await _prepare(tester, identity: DiaryKind.g, zoom: 1.5);
    await defaultDiaryLocalStore.saveDraftBody(
        DiaryKind.g, day, '# 标题\n\n正文内容');
    await _pumpDiary(tester, day);

    expect(find.text('150%'), findsNothing);
    await tester.tap(find.text('预览'));
    await tester.pump();
    await _pumpUntil(tester, find.byType(DiaryMarkdown));
    expect(find.text('150%'), findsOneWidget);

    final previewRichText = tester.widget<RichText>(
      find
          .descendant(
            of: find.byType(DiaryMarkdown),
            matching: find.byType(RichText),
          )
          .first,
    );
    expect(
      previewRichText.textScaler.scale(AppText.body.fontSize!),
      closeTo(AppText.body.fontSize! * 1.5, 0.01),
    );

    final editor = tester.element(
      find.descendant(
        of: find.byType(TextField, skipOffstage: false),
        matching: find.byType(EditableText, skipOffstage: false),
        skipOffstage: false,
      ),
    );
    expect(
      MediaQuery.textScalerOf(editor).scale(AppText.body.fontSize!),
      closeTo(AppText.body.fontSize!, 0.01),
    );

    await tester.tap(find.text('150%'));
    await tester.pump();
    expect(find.text('150%'), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getDouble(DiaryReadingPreferencesStore.zoomKey),
      DiaryZoomController.defaultZoom,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('并排看的只读栏支持触控板 pinch 缩放', (tester) async {
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的草稿');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的日记');
    await _pumpDiary(tester, day);

    await tester.tap(find.byTooltip('并排看'));
    await tester.pump();
    await _pumpUntil(tester, find.text('只读'));
    await _pumpUntil(tester, find.text('晶晶的日记', findRichText: true));

    final peerText = find.text('晶晶的日记', findRichText: true);
    final center = tester.getCenter(peerText);
    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(center);
    await gesture.panZoomUpdate(center, scale: 1.5);
    await tester.pump();
    await gesture.panZoomEnd();
    await tester.pump();

    expect(find.text('150%'), findsOneWidget);
    final peerRichText = tester.widget<RichText>(
      find.byWidgetPredicate((widget) =>
          widget is RichText && widget.text.toPlainText() == '晶晶的日记'),
    );
    expect(
      peerRichText.textScaler.scale(AppText.body.fontSize!),
      closeTo(AppText.body.fontSize! * 1.5, 0.01),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);
}
