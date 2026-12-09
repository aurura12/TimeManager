import 'package:material_ui/material_ui.dart';
import 'support/contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/screens/add_check_in_goal_screen.dart';

void main() {
  testWidgets('预览会随输入和打卡要求即时更新', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(withTestPorts(
      const MaterialApp(home: AddCheckInGoalScreen()),
    ));
    await tester.pump();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '晨跑');
    await tester.enterText(fields.at(1), '每天出门跑步');
    await tester.tap(find.text('每周'));
    await tester.pump();

    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == '晨跑',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == '每天出门跑步',
      ),
      findsOneWidget,
    );
    expect(find.text('每周 1 次'), findsOneWidget);

    // 按标题定位而不是按位置：表单会继续加开关，位置索引一改就会点错控件
    await tester.tap(find.widgetWithText(SwitchListTile, '需要照片'));
    await tester.tap(find.widgetWithText(SwitchListTile, '记录位置'));
    await tester.pump();

    expect(find.text('照片可选'), findsOneWidget);
    expect(find.text('不记录位置'), findsOneWidget);
  });

  testWidgets('图标和主题色选项具有语义标签且触控区域至少 48 像素', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(withTestPorts(
      const MaterialApp(home: AddCheckInGoalScreen()),
    ));
    await tester.pump();

    final iconFinder = find.bySemanticsLabel('图标：跑步');
    final colorFinder = find.bySemanticsLabel('主题色：橙色');
    expect(iconFinder, findsOneWidget);
    expect(colorFinder, findsOneWidget);
    expect(tester.getSize(iconFinder), const Size(48, 48));
    expect(tester.getSize(colorFinder), const Size(48, 48));
  });

  testWidgets('点输入框以外的区域会收起键盘', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(withTestPorts(
      const MaterialApp(home: AddCheckInGoalScreen()),
    ));
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final focused = tester.binding.focusManager.primaryFocus;
    expect(focused, isNotNull);

    // 分区标题不在任何输入框的 TapRegion 内，点它应当失焦。
    await tester.tap(find.text('图标'));
    await tester.pump();

    expect(tester.binding.focusManager.primaryFocus, isNot(focused));
  });

  testWidgets('拖动表单列表会收起键盘', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(withTestPorts(
      const MaterialApp(home: AddCheckInGoalScreen()),
    ));
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final focused = tester.binding.focusManager.primaryFocus;
    expect(focused, isNotNull);

    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pump();

    expect(tester.binding.focusManager.primaryFocus, isNot(focused));
  });

  testWidgets('输入类弹窗点遮罩不会关闭，已输入内容保留', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(withTestPorts(
      const MaterialApp(home: AddCheckInGoalScreen()),
    ));
    await tester.pump();

    await tester.tap(find.widgetWithText(ChoiceChip, '自定义'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    final dialogField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogField, '30');
    await tester.pump();

    // 弹窗居中，左上角一定落在遮罩上。
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.widget<TextField>(dialogField).controller?.text, '30');
  });
}