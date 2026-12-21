import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/screens/diary_screen.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/diary_local_store.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/widgets/diary_markdown.dart';
import 'package:time_manager/utils/platform_features.dart';

import 'support/contracts.dart';

String _dateLabel(DateTime date) => DateFormat('yyyy年M月d日').format(date);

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
    (call) async => '/tmp/time_manager_diary_dual_view_test',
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

/// 先装好存储、身份和窗口尺寸，再写预置日记，最后进入页面。
Future<void> _prepare(
  WidgetTester tester, {
  required DiaryKind identity,
  Size size = const Size(1200, 800),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  _installPluginMocks();
  SharedPreferences.setMockInitialValues({
    AppIdentityService.modeKey: 'manual',
    AppIdentityService.legacyScheduleUserKey: identity.code,
  });
}

Future<void> _pumpDiary(WidgetTester tester, {required DateTime day}) async {
  await tester.pumpWidget(
    withTestPorts(
      MaterialApp(
        theme: AppTheme.light(),
        home: DiaryScreen(initialDate: day),
      ),
    ),
  );
  await _pumpUntil(tester, find.byIcon(Icons.chevron_left));
}

Future<void> _openDual(WidgetTester tester) async {
  await tester.tap(find.byTooltip('并排看'));
  await tester.pump();
  await _pumpUntil(tester, find.text('只读'));
}

Future<void> _pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps && finder.evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

double _centerX(WidgetTester tester, Finder finder) =>
    tester.getCenter(finder).dx;

void main() {
  setUp(AppIdentityService.resetForTesting);
  tearDown(AppIdentityService.resetForTesting);

  final day = DateTime(2026, 12, 19);

  testWidgets('手机窄窗没有并排入口', (tester) async {
    await _prepare(tester, identity: DiaryKind.g, size: const Size(390, 800));
    await _pumpDiary(tester, day: day);
    expect(find.byTooltip('并排看'), findsNothing);
    expect(find.text('只读'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('当前身份是乖乖：乖乖可编辑在左，晶晶只读在右', (tester) async {
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的草稿');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的日记');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('晶晶的日记', findRichText: true));

    expect(find.text('当前身份 · 可编辑'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('分栏'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('晶晶的日记', findRichText: true), findsOneWidget);

    final editorX = _centerX(tester, find.byType(TextField));
    final peerX = _centerX(tester, find.text('晶晶的日记', findRichText: true));
    expect(editorX, lessThan(600));
    expect(peerX, greaterThan(600));

    // 编辑框和只读预览的正文字号必须一致，不能一边 16 一边 14。
    final editorText = tester.widget<EditableText>(find.descendant(
      of: find.byType(TextField),
      matching: find.byType(EditableText),
    ));
    final previewText = tester.widget<Text>(find
        .descendant(
          of: find.byType(DiaryMarkdown),
          matching: find.byType(Text),
        )
        .first);
    expect(editorText.style.fontSize, previewText.style!.fontSize);
    expect(editorText.style.fontSize, AppText.body.fontSize);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('刚够并排宽度时两栏都能放下，不溢出', (tester) async {
    await _prepare(tester, identity: DiaryKind.g, size: const Size(880, 760));
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的草稿');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的日记');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('晶晶的日记', findRichText: true));

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('分栏'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('当前身份是晶晶：晶晶可编辑在右，乖乖只读在左', (tester) async {
    await _prepare(tester, identity: DiaryKind.j);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的日记');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的草稿');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('乖乖的日记', findRichText: true));

    expect(find.text('当前身份 · 可编辑'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    final editorX = _centerX(tester, find.byType(TextField));
    final peerX = _centerX(tester, find.text('乖乖的日记', findRichText: true));
    expect(editorX, greaterThan(600));
    expect(peerX, lessThan(600));

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('正在只读看对方时打开并排，先切回当前身份再左右并排', (tester) async {
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的草稿');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的日记');
    await _pumpDiary(tester, day: day);
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.text('晶晶'));
    await _pumpUntilGone(tester, find.byType(TextField));
    expect(find.byType(TextField), findsNothing);

    await _openDual(tester);
    await _pumpUntil(tester, find.text('晶晶的日记', findRichText: true));
    expect(find.byType(TextField), findsOneWidget);
    expect(_centerX(tester, find.byType(TextField)), lessThan(600));
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('分栏'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('并排时翻日，可编辑栏与只读栏一起换到同一天', (tester) async {
    final nextDay = day.add(const Duration(days: 1));
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶昨天写的');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, nextDay, '晶晶今天写的');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('晶晶昨天写的', findRichText: true));

    await tester.tap(find.byIcon(Icons.chevron_right));
    await _pumpUntil(tester, find.text(_dateLabel(nextDay)));
    await _pumpUntil(tester, find.text('晶晶今天写的', findRichText: true));

    expect(find.text('晶晶昨天写的', findRichText: true), findsNothing);
    expect(find.text('晶晶今天写的', findRichText: true), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('并排缩窄回单栏、拉宽恢复并排，草稿一直保留', (tester) async {
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '对方的日记');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('对方的日记', findRichText: true));

    await tester.enterText(find.byType(TextField), '写到一半的草稿');
    await tester.pump();

    tester.view.physicalSize = const Size(600, 700);
    await tester.pump();
    expect(find.text('只读'), findsNothing);
    expect(find.byTooltip('并排看'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '写到一半的草稿',
    );

    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    await _pumpUntil(tester, find.text('只读'));
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '写到一半的草稿',
    );
    expect(find.text('对方的日记', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);

  testWidgets('并排期间当前身份变了，可编辑栏跟着换人，旧身份变只读', (tester) async {
    await _prepare(tester, identity: DiaryKind.g);
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, day, '乖乖的日记');
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, day, '晶晶的日记');
    await _pumpDiary(tester, day: day);
    await _openDual(tester);
    await _pumpUntil(tester, find.text('晶晶的日记', findRichText: true));
    expect(_centerX(tester, find.byType(TextField)), lessThan(600));

    await AppIdentityService.setManualKind(DiaryKind.j);
    await tester.pump();
    await _pumpUntil(tester, find.byType(TextField));
    await _pumpUntil(tester, find.text('乖乖的日记', findRichText: true));

    expect(_centerX(tester, find.byType(TextField)), greaterThan(600));
    expect(find.text('只读'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('分栏'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !isDesktopPlatform);
}
