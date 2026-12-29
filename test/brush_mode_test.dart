import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/providers/main_tab_provider.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/contracts/schedule_query.dart';
import 'package:time_manager/providers/time_provider.dart';

import 'support/contract_providers.dart';
import 'package:time_manager/screens/home_screen.dart';
import 'package:time_manager/screens/main_screen.dart';
import 'package:time_manager/services/on_this_day_service.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/utils/timeline_geometry.dart';
import 'package:time_manager/widgets/brush_mode_card.dart';
import 'package:time_manager/widgets/event_label_text.dart';
import 'package:time_manager/widgets/time_grid.dart';

/// 刷子模式（事件优先选择）的验收测试。
///
/// 测试跑在 macOS 上，`isDesktopPlatform` 为 true，所以 HomeScreen 走的是
/// Windows 三列（`_DayGrid`）分支：每个 `_DayGrid` 自己把触点换算成
/// 「日期 + 槽位索引」再上报父页面。安卓的单列路径（TimeGrid 自带
/// `_calculateIndex` 的那条）由文件末尾的 `TimeGrid 刷子手势层` 分组直接覆盖。
///
/// 三列语义：[_prevColumn] / [_todayColumn] / 第三列（明天）。
const int _prevColumn = 0;
const int _todayColumn = 1;

/// 测试用的 GoogleSignInPlatform fake：避免 TimeProvider 初始化时
/// GoogleCalendarService.restoreSignIn 抛 UnimplementedError。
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
      jsonEncode(
          Category(name: '运动', color: Colors.green, updatedAt: 100).toJson()),
    ];

void _installPluginMocks({Map<String, Object> prefs = const {}}) {
  SharedPreferences.setMockInitialValues({
    'desktop_layout_v1': '{"recordDays":3}',
    ...prefs,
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
    (call) async => '/tmp/time_manager_brush_test',
  );
}

/// 等 TimeProvider 本地数据加载完（未加载完时所有写操作都会被挡掉）。
Future<void> _pumpUntilReady(WidgetTester tester, TimeProvider provider) async {
  for (var i = 0; i < 40 && !provider.shellStatus.isInitialLoadFinished; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(provider.shellStatus.isInitialLoadFinished, isTrue,
      reason: 'TimeProvider 初始化未完成');
}

/// 把日程/分类的 Gitee 防抖定时器跑干净，避免测试结束时残留 pending timer。
Future<void> _drainPendingSync(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 5));
  await tester.pump();
}

Future<TimeProvider> _pumpHome(
  WidgetTester tester, {
  Size size = const Size(1000, 800),
  ThemeData? theme,
  Map<String, Object> prefs = const {},
}) async {
  _installPluginMocks(prefs: {
    'categories': _seedCategoriesJson(),
    ...prefs,
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final provider = TimeProvider();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<TimeProvider>.value(value: provider),
        ChangeNotifierProvider(create: (_) => DesktopLayoutProvider()),
      ],
      child: contractsFor(
        provider,
        child: MaterialApp(
          theme: theme ?? AppTheme.light(),
          // 固定到 00:10，让"滚到现在"落在顶部，测试里的 0/2/6 号槽位仍在视口内。
          home: HomeScreen(clock: () => DateTime(2026, 1, 1, 0, 10)),
        ),
      ),
    ),
  );
  await _pumpUntilReady(tester, provider);
  await tester.pump();
  await _drainPendingSync(tester);
  return provider;
}

/// 侧栏事件项 / 子事件项（都被包在 Slidable 里，用它把刷子卡片上的同名文字排除掉）
Finder _categoryItem(String name) => find.descendant(
      of: find.byType(Slidable),
      matching: find.text(name),
    );

Future<void> _tapCategory(WidgetTester tester, String name) async {
  await tester.tap(_categoryItem(name));
  await tester.pump();
}

Category _category(TimeProvider provider, String name) =>
    provider.scheduleQuery.categories.firstWhere((c) => c.name == name);

/// 按记录页的可见格换算屏幕坐标。
class _GridGeometry {
  const _GridGeometry(this.rect, this.columnWidth, this.scrollOffset);

  final Rect rect;
  final double columnWidth;
  final double scrollOffset;

  Offset centerOf(int index) {
    final cell = TimelineLayout.compact.cellForSlot(index);
    return Offset(
      rect.left +
          rect.width *
              (TimelineLayout.compact.columnForCell(cell) + 0.5) /
              (TimelineLayout.compact.rowForCell(cell) == 0
                  ? TimelineLayout.compact.foldedHours
                  : 6),
      rect.top +
          AppSpacing.sm +
          (TimelineLayout.compact.rowForCell(cell) + 0.5) * AppSizes.gridRow -
          scrollOffset,
    );
  }
}

_GridGeometry _gridGeometry(
  WidgetTester tester,
  TimeProvider provider,
  int column,
) {
  final grid = tester.widget<TimeGrid>(find.byType(TimeGrid).at(column));
  final rect = tester.getRect(find.byType(TimeGrid).at(column));
  final offset = grid.controller.hasClients ? grid.controller.offset : 0.0;
  return _GridGeometry(rect, rect.width / 6, offset);
}

Offset _visiblePoint(_GridGeometry geometry, int index) {
  final point = geometry.centerOf(index);
  expect(geometry.rect.contains(point), isTrue,
      reason: '触点 $point 落在网格 ${geometry.rect} 之外，测试的几何假设已失效');
  return point;
}

String? _labelAt(TimeProvider provider, int index) =>
    provider.scheduleQuery.slots[index].label;

String? _categoryIdAt(TimeProvider provider, int index) =>
    provider.scheduleQuery.slots[index].categoryId;

/// 一次连续拖动：按下 → 逐格移动 → 松手
Future<void> _brushStroke(WidgetTester tester, List<Offset> points) async {
  final gesture = await tester.startGesture(points.first);
  for (final point in points.skip(1)) {
    await gesture.moveTo(point);
  }
  await gesture.up();
  await tester.pump();
}

/// 一次被取消的刷子手势：按下 → 移动 → PointerCancel。
Future<void> _cancelBrushStroke(
    WidgetTester tester, List<Offset> points) async {
  final gesture = await tester.startGesture(points.first);
  for (final point in points.skip(1)) {
    await gesture.moveTo(point);
  }
  await gesture.cancel();
  await tester.pump();
}

/// 普通模式下点一个格子（只选中，不写数据）。
///
/// 网格行同时挂了 onTapDown 和双击删除，tap 识别器要等双击超时才会结束竞争，
/// 所以这里必须把时钟推过 kDoubleTapTimeout。
Future<void> _selectCell(WidgetTester tester, Offset point) async {
  await tester.tapAt(point);
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('桌面记录默认一天，可切换为三天', (tester) async {
    await _pumpHome(tester, prefs: {'desktop_layout_v1': '{}'});
    expect(find.byType(TimeGrid), findsOneWidget);
    await tester.tap(find.byTooltip('记录页显示天数'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示 3 天'));
    await tester.pumpAndSettle();
    expect(find.byType(TimeGrid), findsNWidgets(3));
    await _drainPendingSync(tester);
  });

  testWidgets('展开凌晨后可记录单个十分钟格并再次收起', (tester) async {
    final provider = await _pumpHome(tester);
    await tester.tap(find.text('00–06'));
    await tester.pump();
    expect(find.text('01:00'), findsOneWidget);
    final rect = tester.getRect(find.byType(TimeGrid).at(_todayColumn));
    final point = Offset(rect.left + rect.width * 2.5 / 6,
        rect.top + AppSpacing.sm + AppSizes.gridRow / 2);
    await _selectCell(tester, point);
    await _tapCategory(tester, '学习');
    expect(_labelAt(provider, 2), '学习');
    expect(_labelAt(provider, 1), isNull);
    expect(_labelAt(provider, 3), isNull);
    await tester.tap(find.text('00:00'));
    await tester.pump();
    expect(find.text('00–06'), findsOneWidget);
    await _drainPendingSync(tester);
  });

  testWidgets('未来日程显示合并的未来事件并可定位', (tester) async {
    final provider = await _pumpHome(tester);
    final date = DateTime(2026, 1, 2);
    provider.scheduleActions.assignCategoryToSlots(
        {54, 55, 56}, _category(provider, '学习'),
        date: date);
    await tester.pump();
    await tester.tap(find.byTooltip('未来日程'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('09:00–09:30'), findsOneWidget);
    await tester.tap(find.text('09:00–09:30'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(provider.scheduleQuery.currentDate.year, 2026);
    expect(provider.scheduleQuery.currentDate.day, 2);
    await _drainPendingSync(tester);
  });

  testWidgets('凌晨同一事件合并为一个标签，点选仍只覆盖一小时', (tester) async {
    final provider = await _pumpHome(tester);
    final grid = find.byType(TimeGrid).at(_todayColumn);
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    provider.scheduleActions.assignCategoryToSlots(
        {for (var i = 0; i < 42; i++) i}, _category(provider, '工作'));
    await tester.pump();

    final labels = find.descendant(
      of: grid,
      matching: find.byType(EventLabelText),
    );
    expect(labels, findsOneWidget);
    expect(
        tester.widget<EventLabelText>(labels).detail, contains('00:00–07:00'));
    expect(tester.getCenter(labels).dx, closeTo(geometry.rect.center.dx, 1));
    await _selectCell(tester, _visiblePoint(geometry, 12));
    expect(find.textContaining('02:00-03:00'), findsOneWidget);
    expect(labels, findsOneWidget);
    for (var i = 11; i <= 18; i++) {
      expect(find.byKey(ValueKey('slot-mark-$i')),
          i >= 12 && i < 18 ? findsOneWidget : findsNothing);
    }
    await _tapCategory(tester, '运动');
    expect(tester.widgetList<EventLabelText>(labels).map((e) => e.text),
        ['工作', '运动', '工作']);
    await _drainPendingSync(tester);
  });

  testWidgets('凌晨跨整点的零散记录按实际时长合并，空白和 07:00 分开', (tester) async {
    final provider = await _pumpHome(tester);
    provider.scheduleActions.assignCategoryToSlots(
        {5, 6, 7, 40, 41, 42}, _category(provider, '学习'));
    await tester.pump();
    final labels = find.descendant(
      of: find.byType(TimeGrid).at(_todayColumn),
      matching: find.byType(EventLabelText),
    );
    expect(tester.widgetList<EventLabelText>(labels).map((e) => e.detail), [
      contains('00:50–01:20'),
      contains('06:40–07:00'),
      contains('07:00–07:10'),
    ]);
    await _drainPendingSync(tester);
  });

  testWidgets('记录页首行七个小时格，下一行从 07:00 开始', (tester) async {
    final provider = await _pumpHome(tester);
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    expect(find.text('00–06'), findsOneWidget);
    expect(find.text('05:00'), findsNothing);
    expect(
        tester.getCenter(find.text('07:00')).dy,
        closeTo(
            tester
                    .getCenter(find
                        .ancestor(
                            of: find.text('00–06'),
                            matching: find.byType(InkWell))
                        .first)
                    .dy +
                AppSizes.gridRow,
            0.5));
    final point = _visiblePoint(geometry, 36);
    await _selectCell(tester, point);
    expect(find.textContaining('06:00-07:00'), findsOneWidget);
    await _selectCell(tester, point);
    expect(find.textContaining('06:00-07:00'), findsNothing);
    await _selectCell(tester, point);
    await _tapCategory(tester, '学习');
    expect(_labelAt(provider, 35), isNull);
    for (var i = 36; i < 42; i++) {
      expect(_labelAt(provider, i), '学习');
    }
    expect(_labelAt(provider, 42), isNull);
    await _selectCell(tester, _visiblePoint(geometry, 42));
    expect(find.textContaining('07:00-07:10'), findsOneWidget);
    await _drainPendingSync(tester);
  });

  testWidgets('刷子经过凌晨格和普通格，一次撤销恢复整笔', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await _brushStroke(tester, [
      _visiblePoint(geometry, 36),
      _visiblePoint(geometry, 42),
    ]);
    for (var i = 36; i <= 42; i++) {
      expect(_labelAt(provider, i), '学习');
    }
    expect(_labelAt(provider, 43), isNull);
    provider.scheduleActions.undo();
    await tester.pump();
    for (var i = 36; i <= 42; i++) {
      expect(_labelAt(provider, i), isNull);
    }
    await _drainPendingSync(tester);
  });

  testWidgets('凌晨拖动边缘以小时为单位，双击只清除目标小时', (tester) async {
    final provider = await _pumpHome(tester);
    final date = provider.scheduleQuery.currentDate;
    final key = '${date.year}-${date.month}-${date.day}';
    provider.scheduleActions.assignCategoryToSlots(
        {24, 25, 26, 27, 28, 29}, _category(provider, '学习'));
    await tester.pump();
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    final handle = find.byKey(ValueKey('grid-resize-end-$key:4:24'));
    final gesture = await tester.startGesture(tester.getCenter(handle),
        kind: PointerDeviceKind.mouse);
    await gesture.moveBy(Offset(geometry.columnWidth, 0));
    await tester.pump();
    expect(_labelAt(provider, 30), isNull);
    await gesture.up();
    await tester.pump();
    expect(_labelAt(provider, 35), '学习');
    expect(_labelAt(provider, 36), isNull);

    final point = _visiblePoint(geometry, 30);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 400));
    expect(_labelAt(provider, 29), '学习');
    for (var i = 30; i < 36; i++) {
      expect(_labelAt(provider, i), isNull);
    }
    provider.scheduleActions.undo();
    await tester.pump();
    expect(_labelAt(provider, 30), '学习');
    expect(_labelAt(provider, 35), '学习');
    await _drainPendingSync(tester);
  });

  testWidgets('刷子只响应主键和起笔指针，撤销后重做按钮立即可用', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    final point = _visiblePoint(geometry, 54);
    for (final button in [kSecondaryMouseButton, kMiddleMouseButton]) {
      final mouse = await tester.startGesture(point,
          kind: PointerDeviceKind.mouse, buttons: button);
      await mouse.moveTo(_visiblePoint(geometry, 55));
      await mouse.up();
      await tester.pump();
      expect(provider.scheduleQuery.canUndo, isFalse);
      expect(_labelAt(provider, 54), isNull);
    }
    final first = await tester.startGesture(point);
    final other = await tester.startGesture(_visiblePoint(geometry, 57));
    await other.up();
    final previous = _gridGeometry(tester, provider, _prevColumn);
    final adjacent = await tester.startGesture(_visiblePoint(previous, 55));
    await adjacent.up();
    await tester.pump();
    expect(provider.scheduleQuery.canUndo, isFalse);
    await first.moveTo(_visiblePoint(geometry, 55));
    await first.up();
    await tester.pump();
    expect(_labelAt(provider, 54), '学习');
    expect(_labelAt(provider, 55), '学习');
    expect(_labelAt(provider, 57), isNull);
    await tester.tap(find.byIcon(Icons.undo));
    await tester.pump();
    expect(provider.scheduleQuery.canRedo, isTrue);
    expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo))
            .onPressed,
        isNull);
    expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.redo))
            .onPressed,
        isNotNull);
    await tester.tap(find.byIcon(Icons.redo));
    await tester.pump();
    expect(_labelAt(provider, 55), '学习');
    await _drainPendingSync(tester);
  });

  testWidgets('合并时间块只标记点中的一格，取消选区不修改原事件', (tester) async {
    final provider = await _pumpHome(tester);
    provider.scheduleActions.assignCategoryToSlots(
        {54, 55, 56, 57, 58, 59}, _category(provider, '工作'));
    await tester.pump();
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await _selectCell(tester, _visiblePoint(geometry, 56));
    expect(find.textContaining('09:20-09:30'), findsOneWidget);
    final marked = find.byKey(const ValueKey('slot-mark-56'));
    expect(tester.getSize(marked).width, closeTo(geometry.columnWidth, 1));
    expect(find.byKey(const ValueKey('slot-mark-55')), findsNothing);
    expect(find.byKey(const ValueKey('slot-mark-57')), findsNothing);
    await tester.tap(find.byTooltip('取消选择'));
    await tester.pump();
    expect(marked, findsNothing);
    expect(_labelAt(provider, 56), '工作');
    await _drainPendingSync(tester);
  });

  testWidgets('桌面缩窄时单日显示，恢复三日后选区与滚动保持', (tester) async {
    final provider = await _pumpHome(tester);
    final axis = tester
        .widget<ListView>(find.byKey(const ValueKey('home-time-axis')))
        .controller!;
    // 首行合并后内容高度减少，选用宽、窄窗口都能保留的偏移。
    final offset = axis.position.maxScrollExtent / 2;
    expect(offset, greaterThan(0));
    axis.jumpTo(offset);
    await tester.pump();
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await _selectCell(tester, _visiblePoint(geometry, 56));
    tester.view.physicalSize = const Size(560, 600);
    await tester.pump();
    expect(find.byType(TimeGrid), findsOneWidget);
    expect(tester.widget<TimeGrid>(find.byType(TimeGrid)).dragStartIndex, 56);
    expect(axis.offset, offset);
    final add = find.widgetWithText(OutlinedButton, '添加事件');
    expect(tester.getSize(add).width, greaterThan(80));
    expect(find.text('复制昨天'), findsOneWidget);
    tester.view.physicalSize = const Size(1000, 800);
    await tester.pump();
    expect(find.byType(TimeGrid), findsNWidgets(3));
    expect(axis.offset, offset);
    expect(
        tester
            .widget<TimeGrid>(find.byType(TimeGrid).at(_todayColumn))
            .dragStartIndex,
        56);
    await _drainPendingSync(tester);
  });

  testWidgets('子事件改名先校验并保留草稿，只有保存事件才更新历史', (tester) async {
    final provider = await _pumpHome(tester, size: const Size(1600, 900));
    final study = _category(provider, '学习');
    provider.scheduleActions.assignCategoryToSlots({0}, study, subLabel: '阅读');

    Future<void> openEditor() async {
      final mouse = await tester.startGesture(
        tester.getCenter(_categoryItem('学习')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑事件'));
      await tester.pumpAndSettle();
    }

    Future<void> renameDraft({bool verifyDuplicate = false}) async {
      final chip = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('阅读'),
      );
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      final nameField = find.byWidgetPredicate((widget) =>
          widget is TextField && widget.decoration?.labelText == '子事件名称');
      if (verifyDuplicate) {
        await tester.enterText(nameField, '编程');
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('子事件“编程”重复，请使用其他名称'), findsOneWidget);
      }
      await tester.enterText(nameField, '读书');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('读书'), findsOneWidget);
      expect(provider.scheduleQuery.slots[0].label, '阅读');
    }

    await openEditor();
    await renameDraft(verifyDuplicate: true);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(_category(provider, '学习').subCategories, contains('阅读'));
    expect(provider.scheduleQuery.slots[0].label, '阅读');

    await openEditor();
    await renameDraft();
    await tester.tap(find.text('保存修改'));
    await tester.pumpAndSettle();
    expect(_category(provider, '学习').subCategories, contains('读书'));
    expect(provider.scheduleQuery.slots[0].label, '读书');
    expect(tester.takeException(), isNull);
    await _drainPendingSync(tester);
  });

  testWidgets('拖宽事件栏可并排选择子事件，网格刷子与右键编辑仍然正确', (tester) async {
    final provider = await _pumpHome(tester, size: const Size(1600, 900));
    final panel = find.byKey(const ValueKey('category-panel'));
    expect(
        tester.getSize(panel).width, AppSizes.desktopCategoryPanelDefaultWidth);
    final handle = find.byKey(const ValueKey('category-panel-resize'));
    await tester.drag(handle, const Offset(-280, 0));
    await tester.pumpAndSettle();
    final layout =
        tester.element(find.byType(HomeScreen)).read<DesktopLayoutProvider>();
    expect(layout.categoryPanelWidth, greaterThan(320));
    expect(tester.getSize(panel).width, layout.categoryPanelWidth);
    final first = find.byKey(
        ValueKey('category-tile-${provider.scheduleQuery.categories[0].id}'));
    final second = find.byKey(
        ValueKey('category-tile-${provider.scheduleQuery.categories[1].id}'));
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
    provider.categoryActions
        .setCategoryExpandState(_category(provider, '学习').id, true);
    await tester.pump();
    // 桌面分类网格必须自带滚动视图：展开分组撑高后才能上下滚动。
    // 回归点：ReorderableWrap 一旦同时传 controller 与
    // ignorePrimaryScrollController，会退化成裸 Wrap、丢掉这里的滚动容器。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('category-panel')),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    await _tapCategory(tester, '阅读');
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await tester.tapAt(_visiblePoint(geometry, 54));
    await tester.pump();
    expect(_labelAt(provider, 54), '阅读');
    expect(_categoryIdAt(provider, 54), _category(provider, '学习').id);
    final eventCenter = tester.getCenter(_categoryItem('工作'));
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: eventCenter);
    await tester.pump();
    expect(find.byTooltip('编辑事件'), findsNothing);
    await hover.removePointer();

    final mouse = await tester.startGesture(eventCenter,
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('编辑事件'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final restored = DesktopLayoutProvider();
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.categoryPanelWidth, layout.categoryPanelWidth);
    expect(tester.takeException(), isNull);
    await _drainPendingSync(tester);
  });

  testWidgets('缩小窗口限制显示宽度但不覆盖偏好，方向键调宽不切换日期', (tester) async {
    final provider =
        await _pumpHome(tester, size: const Size(1400, 900), prefs: {
      DesktopLayoutProvider.storageKey:
          jsonEncode({'navigation': 'side', 'categoryWidth': 400}),
    });
    final layout =
        tester.element(find.byType(HomeScreen)).read<DesktopLayoutProvider>();
    final panel = find.byKey(const ValueKey('category-panel'));
    expect(tester.getSize(panel).width, 400);
    tester.view.physicalSize = const Size(850, 700);
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).width, lessThan(400));
    expect(layout.categoryPanelWidth, 400);
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).width, 400);
    final date = provider.scheduleQuery.currentDate;
    await tester.tap(find.byKey(const ValueKey('category-panel-resize')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(layout.categoryPanelWidth, 416);
    expect(provider.scheduleQuery.currentDate, date);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(
        layout.categoryPanelWidth, AppSizes.desktopCategoryPanelDefaultWidth);
    expect(tester.takeException(), isNull);
    await _drainPendingSync(tester);
  });

  testWidgets('并排事件支持鼠标跨列拖动排序', (tester) async {
    final provider =
        await _pumpHome(tester, size: const Size(1400, 900), prefs: {
      DesktopLayoutProvider.storageKey: jsonEncode({'categoryWidth': 360}),
    });
    final first = provider.scheduleQuery.categories.first;
    final second = provider.scheduleQuery.categories[1];
    final start = tester.getCenter(_categoryItem(first.name));
    final target = tester.getCenter(_categoryItem(second.name));
    final drag =
        await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(12, 0));
    await tester.pump();
    await drag.moveTo(target);
    await tester.pump(const Duration(milliseconds: 400));
    await drag.up();
    await tester.pumpAndSettle();
    expect(provider.scheduleQuery.categories[0].id, second.id);
    expect(provider.scheduleQuery.categories[1].id, first.id);
    expect(tester.takeException(), isNull);
    await _drainPendingSync(tester);
  });

  testWidgets('选中时间后调宽事件栏，仍分配到原来的日期和槽位', (tester) async {
    final provider = await _pumpHome(tester, size: const Size(1400, 900));
    final geometry = _gridGeometry(tester, provider, _prevColumn);
    await _selectCell(tester, _visiblePoint(geometry, 54));
    await tester.drag(find.byKey(const ValueKey('category-panel-resize')),
        const Offset(-220, 0));
    await tester.pumpAndSettle();
    await _tapCategory(tester, '工作');
    final yesterday =
        provider.scheduleQuery.currentDate.subtract(const Duration(days: 1));
    final slot = provider.scheduleQuery.slotsForDate(yesterday)[54];
    expect(slot.label, '工作');
    expect(slot.categoryId, _category(provider, '工作').id);
    expect(provider.scheduleQuery.slots[54].recorded, isFalse);
    expect(find.byType(BrushModeCard), findsNothing);
    expect(tester.takeException(), isNull);
    await _drainPendingSync(tester);
  });

  testWidgets('刷子卡片在窄侧栏中保持单行事件名和提示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 100,
            child: BrushModeCard(
              label: '研究生 · 小论文',
              onExit: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final label = tester.widget<Text>(find.text('研究生 · 小论文'));
    final hint = tester.widget<Text>(find.text('点击/拖动记录'));
    expect(label.maxLines, 1);
    expect(label.softWrap, isFalse);
    expect(label.overflow, TextOverflow.ellipsis);
    expect(hint.maxLines, 1);
    expect(hint.softWrap, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有选中时间时，点击一级事件只进入刷子模式', (tester) async {
    final provider = await _pumpHome(tester);
    final revision = provider.scheduleQuery.slotsRevision;

    await _tapCategory(tester, '学习');

    expect(find.byType(BrushModeCard), findsOneWidget);
    expect(find.text('刷子模式'), findsOneWidget);
    // 没有写入任何时间数据
    expect(provider.scheduleQuery.slotsRevision, revision);
    expect(
        provider.scheduleQuery.slots.every((slot) => !slot.recorded), isTrue);

    await _drainPendingSync(tester);
  });

  testWidgets('没有选中时间时，点击子事件只进入刷子模式', (tester) async {
    final provider = await _pumpHome(tester);
    provider.categoryActions
        .setCategoryExpandState(_category(provider, '学习').id, true);
    await tester.pump();
    final revision = provider.scheduleQuery.slotsRevision;

    await _tapCategory(tester, '阅读');

    expect(find.byType(BrushModeCard), findsOneWidget);
    expect(find.text('学习 · 阅读'), findsOneWidget);
    expect(provider.scheduleQuery.slotsRevision, revision);

    await _drainPendingSync(tester);
  });

  testWidgets('进入刷子模式后时间数据保持不变', (tester) async {
    final provider = await _pumpHome(tester);
    final revision = provider.scheduleQuery.slotsRevision;

    await _tapCategory(tester, '学习');

    expect(provider.scheduleQuery.slotsRevision, revision);
    expect(
        provider.scheduleQuery.slots.where((slot) => slot.recorded), isEmpty);
    // 刷子模式也不会改动待分配的选中范围（进入时就清掉了）
    expect(find.byType(BrushModeCard), findsOneWidget);

    await _drainPendingSync(tester);
  });

  testWidgets('点击一个格子后正确写入父事件', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);

    await tester.tapAt(_visiblePoint(geometry, 54));
    await tester.pump();

    expect(_labelAt(provider, 54), '学习');
    expect(_categoryIdAt(provider, 54), _category(provider, '学习').id);
    expect(_labelAt(provider, 55), isNull);
    // 单击只写一格，且刷子模式保持开着
    expect(find.byType(BrushModeCard), findsOneWidget);

    await _drainPendingSync(tester);
  });

  testWidgets('点击一个格子后正确写入子事件', (tester) async {
    final provider = await _pumpHome(tester);
    provider.categoryActions
        .setCategoryExpandState(_category(provider, '学习').id, true);
    await tester.pump();
    await _tapCategory(tester, '阅读');
    final geometry = _gridGeometry(tester, provider, _todayColumn);

    await tester.tapAt(_visiblePoint(geometry, 54));
    await tester.pump();

    expect(_labelAt(provider, 54), '阅读');
    expect(_categoryIdAt(provider, 54), _category(provider, '学习').id);

    await _drainPendingSync(tester);
  });

  testWidgets('拖动多个格子只产生一次 Provider 写入', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    final revision = provider.scheduleQuery.slotsRevision;

    await _brushStroke(tester, [
      _visiblePoint(geometry, 54),
      _visiblePoint(geometry, 55),
      _visiblePoint(geometry, 60),
    ]);

    // 一次拖动 = 一次 slotsRevision（= 一次序列化/落盘/同步），不是三格三次
    expect(provider.scheduleQuery.slotsRevision, revision + 1);
    for (final index in [54, 55, 60]) {
      expect(_labelAt(provider, index), '学习', reason: '第 $index 格没写上');
    }

    await _drainPendingSync(tester);
  });

  testWidgets('一次拖动只产生一条撤销记录', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);

    await _brushStroke(tester, [
      _visiblePoint(geometry, 54),
      _visiblePoint(geometry, 55),
      _visiblePoint(geometry, 60),
    ]);
    for (final index in [54, 55, 60]) {
      expect(_labelAt(provider, index), '学习');
    }

    provider.scheduleActions.undo();
    await tester.pump();

    for (final index in [54, 55, 60]) {
      expect(_labelAt(provider, index), isNull, reason: '一次撤销没退回第 $index 格');
    }

    await _drainPendingSync(tester);
  });

  testWidgets('桌面端取消刷子手势不会写入时间块', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    final revision = provider.scheduleQuery.slotsRevision;

    await _cancelBrushStroke(tester, [
      _visiblePoint(geometry, 54),
      _visiblePoint(geometry, 55),
    ]);

    expect(provider.scheduleQuery.slotsRevision, revision);
    expect(_labelAt(provider, 54), isNull);
    expect(_labelAt(provider, 55), isNull);
    // 取消的是当前笔画，不退出刷子模式。
    expect(find.byType(BrushModeCard), findsOneWidget);

    await _drainPendingSync(tester);
  });

  testWidgets('切换刷子事件不会修改已有时间', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final revision = provider.scheduleQuery.slotsRevision;

    await _tapCategory(tester, '工作');

    expect(provider.scheduleQuery.slotsRevision, revision);
    expect(find.byType(BrushModeCard), findsOneWidget);
    expect(
      find.descendant(
          of: find.byType(BrushModeCard), matching: find.text('工作')),
      findsOneWidget,
    );

    // 换过刷子之后写的应该是新事件
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await tester.tapAt(_visiblePoint(geometry, 54));
    await tester.pump();
    expect(_labelAt(provider, 54), '工作');

    await _drainPendingSync(tester);
  });

  testWidgets('点击退出后再次点击时间格恢复普通选择', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsOneWidget);

    await tester.tap(find.descendant(
        of: find.byType(BrushModeCard), matching: find.text('退出')));
    await tester.pump();
    expect(find.byType(BrushModeCard), findsNothing);

    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await _selectCell(tester, _visiblePoint(geometry, 54));
    // 退出后点格子只选中，不写入
    expect(_labelAt(provider, 54), isNull);
    expect(find.byType(BrushModeCard), findsNothing);

    // 再点事件 → 回到原来的「先选时间，再选事件」
    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsNothing);
    expect(_labelAt(provider, 54), '学习');

    await _drainPendingSync(tester);
  });

  testWidgets('Android 返回键可以退出刷子模式', (tester) async {
    await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.byType(BrushModeCard), findsNothing);
    // 只退出刷子模式，没有把页面弹掉
    expect(find.byType(HomeScreen), findsOneWidget);

    await _drainPendingSync(tester);
  });

  testWidgets('切换日期会退出刷子模式', (tester) async {
    await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_forward_ios));
    await tester.pump();

    expect(find.byType(BrushModeCard), findsNothing);

    await _drainPendingSync(tester);
  });

  testWidgets('后台回前台自动翻日会清掉旧日期的时间选择', (tester) async {
    final provider = await _pumpHome(tester);
    final oldDay = provider.scheduleQuery.currentDate;
    final newDay = DateTime(oldDay.year, oldDay.month, oldDay.day + 1);
    final geometry = _gridGeometry(tester, provider, _todayColumn);
    await _selectCell(tester, _visiblePoint(geometry, 54));

    // 与 MainScreen 回前台时一致，由 Provider 先推进日期。
    expect(
        provider.scheduleActions.advanceToTodayIfNeeded(now: newDay), isTrue);
    await tester.pump();
    await _tapCategory(tester, '学习');

    expect(provider.scheduleQuery.slotsForDate(oldDay)[54].label, isNull);
    expect(provider.scheduleQuery.slotsForDate(newDay)[54].label, isNull);
    expect(find.byType(BrushModeCard), findsOneWidget);
    await _drainPendingSync(tester);
  });

  testWidgets('Provider 自动翻日会退出刷子模式', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsOneWidget);

    final oldDay = provider.scheduleQuery.currentDate;
    expect(
      provider.scheduleActions.advanceToTodayIfNeeded(
        now: DateTime(oldDay.year, oldDay.month, oldDay.day + 1),
      ),
      isTrue,
    );
    await tester.pump();

    expect(find.byType(BrushModeCard), findsNothing);
    await _drainPendingSync(tester);
  });

  testWidgets('离开「记录」Tab 会退出刷子模式', (tester) async {
    // 预置「那年今日已弹过」标记，避免 MainScreen 拉起日记索引轮询
    _installPluginMocks(prefs: {
      'categories': _seedCategoriesJson(),
      'on_this_day_last_shown_date': OnThisDayService.dateKeyOf(DateTime.now()),
    });
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final provider = TimeProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<TimeProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => MainTabProvider()),
        ],
        child: contractsFor(
          provider,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const MainScreen(),
          ),
        ),
      ),
    );
    await _pumpUntilReady(tester, provider);
    await tester.pump(const Duration(milliseconds: 300));

    await _tapCategory(tester, '学习');
    expect(find.byType(BrushModeCard), findsOneWidget);

    await tester.tap(find.descendant(
        of: find.byType(NavigationBar), matching: find.text('日记')));
    await tester.pump();
    await tester.tap(find.descendant(
        of: find.byType(NavigationBar), matching: find.text('记录')));
    await tester.pump();

    // 回到「记录」页时刷子已经关了（IndexedStack 不会 dispose，靠 key 主动退出）
    expect(find.byType(BrushModeCard), findsNothing);

    await _drainPendingSync(tester);
  });

  testWidgets('旧的「先选时间，再选事件」逻辑仍然正常', (tester) async {
    final provider = await _pumpHome(tester);
    final geometry = _gridGeometry(tester, provider, _todayColumn);

    await _selectCell(tester, _visiblePoint(geometry, 54));

    await _tapCategory(tester, '学习');

    expect(find.byType(BrushModeCard), findsNothing);
    expect(_labelAt(provider, 54), '学习');

    await _drainPendingSync(tester);
  });

  testWidgets('Windows 三列记录使用正确的日期', (tester) async {
    final provider = await _pumpHome(tester);
    final today = provider.scheduleQuery.currentDate;
    final prevDate = today.subtract(const Duration(days: 1));
    final nextDate = today.add(const Duration(days: 1));

    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _prevColumn);

    await tester.tapAt(_visiblePoint(geometry, 54));
    await tester.pump();

    expect(provider.scheduleQuery.slotsForDate(prevDate)[54].label, '学习');
    // 不串写今天和明天
    expect(provider.scheduleQuery.slotsForDate(today)[54].label, isNull);
    expect(provider.scheduleQuery.slotsForDate(nextDate)[54].label, isNull);
    expect(_labelAt(provider, 54), isNull);

    await _drainPendingSync(tester);
  });

  testWidgets('刷子逐格移动只重建笔画所在的那一列', (tester) async {
    final provider = await _pumpHome(tester);
    await _tapCategory(tester, '学习');
    final geometry = _gridGeometry(tester, provider, _prevColumn);

    // 落笔这一格会让笔画列重建，先按下再取基准，只看「逐格移动」这一段。
    final gesture = await tester.startGesture(_visiblePoint(geometry, 54));
    await tester.pump();
    final before = tester.widgetList<TimeGrid>(find.byType(TimeGrid)).toList();
    expect(before, hasLength(3), reason: '桌面端应有三列网格');

    await gesture.moveTo(_visiblePoint(geometry, 55));
    await tester.pump();

    final after = tester.widgetList<TimeGrid>(find.byType(TimeGrid)).toList();
    // 重建会生成新的 TimeGrid 实例；另外两列的预览结果没变，应保持同一个对象。
    expect(identical(after[_prevColumn], before[_prevColumn]), isFalse);
    expect(identical(after[_todayColumn], before[_todayColumn]), isTrue,
        reason: '今天列不该跟着笔画重建');
    expect(identical(after[2], before[2]), isTrue, reason: '明天列不该跟着笔画重建');

    await gesture.up();
    await tester.pump();
    await _drainPendingSync(tester);
  });

  testWidgets('临时事件仍然要求先选时间', (tester) async {
    final provider = await _pumpHome(tester);
    final revision = provider.scheduleQuery.slotsRevision;

    await _tapCategory(tester, '临时');

    expect(find.byType(BrushModeCard), findsNothing);
    expect(find.text('请先在左侧网格中选择时间块'), findsOneWidget);
    expect(provider.scheduleQuery.slotsRevision, revision);

    await _drainPendingSync(tester);
  });

  group('TimeGrid 刷子手势层（安卓单列路径）', () {
    Future<TimeProvider> pumpGrid(
      WidgetTester tester, {
      required bool brushMode,
      required List<Offset> brushEvents,
      required List<Offset> selectionEvents,
      required VoidCallback onBrushUp,
      required VoidCallback onBrushCancel,
    }) async {
      _installPluginMocks();
      final provider = TimeProvider();
      final gridKey = GlobalKey();
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<TimeProvider>.value(value: provider),
            ListenableProvider<ScheduleQuery>.value(
                value: provider.scheduleQuery),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 400,
                child: TimeGrid(
                  gridKey: gridKey,
                  controller: scrollController,
                  dragStartIndex: null,
                  dragEndIndex: null,
                  brushMode: brushMode,
                  brushPreviewIndices:
                      brushMode ? const <int>{0, 1} : const <int>{},
                  onBrushPointerDown: brushMode
                      ? (position) => brushEvents.add(position)
                      : null,
                  onBrushPointerMove: brushMode
                      ? (position) => brushEvents.add(position)
                      : null,
                  onBrushPointerUp: brushMode ? onBrushUp : null,
                  onBrushPointerCancel: brushMode ? onBrushCancel : null,
                  onTapDown: (position) => selectionEvents.add(position),
                  onPanStart: (position) => selectionEvents.add(position),
                  onPanUpdate: (position) => selectionEvents.add(position),
                  onRemoveSlot: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntilReady(tester, provider);
      await tester.pump();
      return provider;
    }

    testWidgets('刷子模式下只上报指针事件，点选/拖选不再触发', (tester) async {
      final brushEvents = <Offset>[];
      final selectionEvents = <Offset>[];
      var brushUps = 0;
      await pumpGrid(
        tester,
        brushMode: true,
        brushEvents: brushEvents,
        selectionEvents: selectionEvents,
        onBrushUp: () => brushUps++,
        onBrushCancel: () {},
      );

      final center = tester.getCenter(find.byType(TimeGrid));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0, AppSizes.gridRow));
      await gesture.up();
      await tester.pump();

      expect(brushEvents, hasLength(2), reason: '应该收到 1 次 down + 1 次 move');
      expect(brushUps, 1);
      expect(selectionEvents, isEmpty, reason: '刷子模式下不能再走选中逻辑');
      expect(tester.takeException(), isNull);
      await _drainPendingSync(tester);
    });

    testWidgets('普通模式不改行为：仍是点选与拖选', (tester) async {
      final brushEvents = <Offset>[];
      final selectionEvents = <Offset>[];
      await pumpGrid(
        tester,
        brushMode: false,
        brushEvents: brushEvents,
        selectionEvents: selectionEvents,
        onBrushUp: () {},
        onBrushCancel: () {},
      );

      final center = tester.getCenter(find.byType(TimeGrid));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 400));
      expect(selectionEvents, hasLength(1), reason: '单击应该触发 onTapDown');
      expect(brushEvents, isEmpty);

      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0, AppSizes.gridRow));
      await gesture.up();
      await tester.pump();
      expect(selectionEvents.length, greaterThan(1),
          reason: '拖动应该触发 onPanStart/Update');
      expect(brushEvents, isEmpty, reason: '普通模式不安装刷子监听');
      expect(tester.takeException(), isNull);
      await _drainPendingSync(tester);
    });

    testWidgets('刷子模式取消指针只触发取消回调，不触发松手回调', (tester) async {
      final brushEvents = <Offset>[];
      final selectionEvents = <Offset>[];
      var brushUps = 0;
      var brushCancels = 0;
      await pumpGrid(
        tester,
        brushMode: true,
        brushEvents: brushEvents,
        selectionEvents: selectionEvents,
        onBrushUp: () => brushUps++,
        onBrushCancel: () => brushCancels++,
      );

      final center = tester.getCenter(find.byType(TimeGrid));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0, AppSizes.gridRow));
      await gesture.cancel();
      await tester.pump();

      expect(brushUps, 0);
      expect(brushCancels, 1);
      expect(brushEvents, hasLength(2), reason: '应该收到 1 次 down + 1 次 move');
      expect(selectionEvents, isEmpty);
      expect(tester.takeException(), isNull);
      await _drainPendingSync(tester);
    });
  });

  group('背景启用（界面半透明）', () {
    testWidgets('首页侧栏分类项在半透明表面下不抛断言', (tester) async {
      // 背景照片启用后 surfaces.card / subtle 带 alpha；侧栏分类块会把
      // 合成后的淡色调喂给 onColor，半透明底面会触发断言。跑一遍真实首页兜底。
      await _pumpHome(
        tester,
        theme: AppTheme.light(backgroundEnabled: true, surfaceOpacity: 0.5),
      );

      expect(find.byType(HomeScreen), findsOneWidget);
      expect(_categoryItem('学习'), findsWidgets);
      expect(tester.takeException(), isNull);
      await _drainPendingSync(tester);
    });
  });
}
