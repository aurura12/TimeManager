import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/on_this_day_entry.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/widgets/diary/diary_reader_anchor.dart';
import 'package:time_manager/widgets/diary/diary_reader_panel.dart';
import 'package:time_manager/widgets/diary_markdown.dart';
import 'package:time_manager/widgets/on_this_day_year_card.dart';

final String _longDiary = [
  '# 周末记录',
  '今天把之前没看完的书读完了，**心里很踏实**。晚上去散了步，风很舒服。',
  '明天想早点起来收拾房间，再把上周落下的计划补完。',
  for (var i = 1; i <= 8; i++) '第$i段：如果天气好的话，还想出门买点水果，顺便把路上看到的晚霞记下来。',
  '**明天继续加油**',
].join('\n\n');

OnThisDayEntry _entry({String? jingJing, String? guaiGuai}) {
  return OnThisDayEntry(year: 2025, totalMinutes: 0, activities: const [])
    ..diaryJingJing = jingJing
    ..diaryGuaiGuai = guaiGuai;
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Widget _page(Widget card, {double top = 16, double tail = 0}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, top, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [card, SizedBox(height: tail)],
        ),
      ),
    ),
  );
}

Future<TestGesture> _hover(WidgetTester tester, Finder target) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(2, 2));
  await tester.pump();
  await mouse.moveTo(tester.getCenter(target));
  await tester.pump();
  await tester.pump(DiaryReaderAnchor.hoverOpenDelay);
  await tester.pump();
  return mouse;
}

void main() {
  testWidgets('紧凑卡片点按摘要打开完整日记，关闭后留在原处', (tester) async {
    _setSurface(tester, const Size(360, 640));
    final entry = _entry(jingJing: _longDiary);
    final yearLabel = '${entry.year}年 · ${entry.yearsAgoLabel}';

    await tester.pumpWidget(
      _page(OnThisDayYearCard(entry: entry, compact: true)),
    );

    expect(find.byType(DiaryMarkdown), findsNothing);
    expect(find.textContaining('**'), findsNothing);
    expect(find.text('查看全文'), findsOneWidget);

    await tester.tap(find.text('查看全文'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(DiaryReaderPanel), findsOneWidget);
    expect(find.byType(DiaryMarkdown), findsOneWidget);
    expect(find.text('晶晶的日记'), findsOneWidget);
    expect(find.text('$yearLabel · 完整日记'), findsOneWidget);
    expect(find.textContaining('**'), findsNothing);
    expect(find.textContaining('明天继续加油', findRichText: true), findsOneWidget);

    final panelRect = tester.getRect(find.byType(DiaryReaderPanel));
    expect(panelRect.left, greaterThanOrEqualTo(0));
    expect(panelRect.right, lessThanOrEqualTo(360));
    expect(panelRect.top, greaterThanOrEqualTo(0));
    expect(panelRect.bottom, lessThanOrEqualTo(640));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(find.byType(DiaryReaderPanel), findsNothing);
    expect(find.text('查看全文'), findsOneWidget);
    expect(find.text(yearLabel), findsOneWidget);
  });

  testWidgets('鼠标悬停出浮窗，移入浮窗保持打开，移出后关闭', (tester) async {
    _setSurface(tester, const Size(800, 900));
    final entry = _entry(jingJing: _longDiary);
    await tester.pumpWidget(
      _page(OnThisDayYearCard(entry: entry, compact: true)),
    );

    final trigger = find.text('查看全文');
    final triggerCenter = tester.getCenter(trigger);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(2, 2));
    await tester.pump();
    await mouse.moveTo(triggerCenter);
    await tester.pump();
    await tester.pump(
      DiaryReaderAnchor.hoverOpenDelay - const Duration(milliseconds: 30),
    );
    expect(find.byType(DiaryReaderPanel), findsNothing);

    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsOneWidget);
    expect(find.byType(DiaryMarkdown), findsOneWidget);

    final panelRect = tester.getRect(find.byType(DiaryReaderPanel));
    expect(panelRect.left, greaterThanOrEqualTo(12));
    expect(panelRect.right, lessThanOrEqualTo(788));
    expect(panelRect.top, greaterThanOrEqualTo(12));
    expect(panelRect.bottom, lessThanOrEqualTo(888));
    expect(
      panelRect.top,
      greaterThanOrEqualTo(tester.getRect(trigger).bottom),
      reason: '空间足够时浮窗贴在摘要下方',
    );

    await mouse.moveTo(panelRect.center);
    await tester.pump();
    await tester.pump(
      DiaryReaderAnchor.hoverCloseDelay + const Duration(milliseconds: 40),
    );
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsOneWidget,
        reason: '指针在浮窗内时不能关闭');

    await mouse.moveTo(const Offset(10, 890));
    await tester.pump();
    await tester.pump(
      DiaryReaderAnchor.hoverCloseDelay + const Duration(milliseconds: 40),
    );
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsNothing);

    await mouse.removePointer();
    await tester.pump();
  });

  testWidgets('滚动外层列表时立即收起悬停浮窗', (tester) async {
    _setSurface(tester, const Size(800, 900));
    final entry = _entry(jingJing: _longDiary);
    await tester.pumpWidget(
      _page(OnThisDayYearCard(entry: entry, compact: true), tail: 1400),
    );

    final trigger = find.text('查看全文');
    final mouse = await _hover(tester, trigger);
    expect(find.byType(DiaryReaderPanel), findsOneWidget);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(trigger),
        scrollDelta: const Offset(0, 180),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsNothing);

    await tester.pumpAndSettle();
    await mouse.removePointer();
    await tester.pump();
  });

  testWidgets('短日记和纯文本很短的 Markdown 都不出现阅读入口', (tester) async {
    _setSurface(tester, const Size(800, 600));
    final markdownHeavy = List.filled(6, '[短日记](https://example.com/a)').join();
    final entry = _entry(
      guaiGuai: '今天很短。',
      jingJing: markdownHeavy,
    );
    await tester.pumpWidget(
      _page(OnThisDayYearCard(entry: entry, compact: true)),
    );

    expect(find.text('查看全文'), findsNothing);
    expect(find.text('今天很短。'), findsOneWidget);
    expect(find.text('短日记' * 6), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('今天很短。')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DiaryReaderPanel), findsNothing);
    await mouse.removePointer();

    await tester.tap(find.text('短日记' * 6));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('窄窗口下浮窗翻到上方且不出界，正文可独立滚动', (tester) async {
    _setSurface(tester, const Size(360, 640));
    final entry = _entry(jingJing: _longDiary);
    await tester.pumpWidget(
      _page(
        OnThisDayYearCard(entry: entry, compact: true),
        top: 430,
        tail: 800,
      ),
    );

    final trigger = find.text('查看全文');
    final triggerRect = tester.getRect(trigger);
    final mouse = await _hover(tester, trigger);
    expect(find.byType(DiaryReaderPanel), findsOneWidget);

    final panelRect = tester.getRect(find.byType(DiaryReaderPanel));
    expect(panelRect.left, greaterThanOrEqualTo(12));
    expect(panelRect.right, lessThanOrEqualTo(348));
    expect(panelRect.top, greaterThanOrEqualTo(12));
    expect(panelRect.bottom, lessThanOrEqualTo(628));
    expect(
      panelRect.bottom,
      lessThanOrEqualTo(triggerRect.top),
      reason: '下方空间不足时应翻到摘要上方',
    );

    final scrollable = find.descendant(
      of: find.byType(DiaryReaderPanel),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget);
    final scrollableState = tester.state<ScrollableState>(scrollable);
    final before = scrollableState.position.pixels;

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: panelRect.center,
        scrollDelta: const Offset(0, 220),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pumpAndSettle();

    expect(scrollableState.position.pixels, greaterThan(before));
    expect(find.byType(DiaryReaderPanel), findsOneWidget);
    expect(tester.takeException(), isNull);

    await mouse.removePointer();
    await tester.pump();
    await tester.pump(
      DiaryReaderAnchor.hoverCloseDelay + const Duration(milliseconds: 40),
    );
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsNothing);
  });

  testWidgets('摘要所在组件被移除时浮窗一并清理', (tester) async {
    _setSurface(tester, const Size(800, 900));
    final entry = _entry(jingJing: _longDiary);
    await tester.pumpWidget(
      _page(OnThisDayYearCard(entry: entry, compact: true)),
    );

    final mouse = await _hover(tester, find.text('查看全文'));
    expect(find.byType(DiaryReaderPanel), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
    );
    await tester.pump();
    expect(find.byType(DiaryReaderPanel), findsNothing);
    expect(tester.takeException(), isNull);

    await mouse.removePointer();
    await tester.pump();
  });
}
