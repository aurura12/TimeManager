import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/global_search_result.dart';
import 'package:time_manager/models/on_this_day_entry.dart';
import 'package:time_manager/screens/global_search_detail_screen.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/utils/diary_markdown.dart';
import 'package:time_manager/widgets/diary_markdown.dart';
import 'package:time_manager/widgets/on_this_day_year_card.dart';

void main() {
  const body = '# 日记\n\n第一行\n第二行 **重要**\n\n- 读书\n- 散步\n\n> 晚上好';
  Widget page(Widget child) => MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      );

  testWidgets('段落内保留换行，标题、加粗、列表和引用有排版且可以选字', (tester) async {
    await tester.pumpWidget(page(const DiaryMarkdown(body)));
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.text('日记', findRichText: true), findsOneWidget);
    expect(find.text('晚上好', findRichText: true), findsOneWidget);
    expect(find.text('•'), findsNWidgets(2));
    final paragraph = tester.widget<Text>(
      find.text('第一行\n第二行 重要'),
    );
    final root = paragraph.textSpan! as TextSpan;
    expect(root.children!.last.style?.fontWeight, FontWeight.bold);
    expect(diaryPlainText(body), '日记 第一行 第二行 重要 读书 散步 晚上好');
  });

  testWidgets('嵌套列表、代码和表格可在窄屏阅读，不加载本地和远端图片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    const source = '1. 记录\n   - 子项\n\n'
        '    a < b && b > 0\n\n'
        '| 早 | 晚 |\n|---|---|\n| 读书 | 散步 |\n\n'
        '![海边](https://example.com/a.jpg) ![私有](file:///not-loaded.png)';
    await tester.pumpWidget(page(const DiaryMarkdown(source)));
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('海边', findRichText: true), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全局搜索的日记详情渲染正文且不重复显示摘要', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: GlobalSearchDetailScreen(
        result: GlobalSearchResult(
          date: DateTime(2026, 1, 1),
          type: GlobalSearchContentType.diary,
          title: '日记草稿',
          summary: '**摘要**',
          details: body,
        ),
      ),
    ));
    expect(find.byType(DiaryMarkdown), findsOneWidget);
    expect(find.text('**摘要**'), findsNothing);
    expect(find.text('晚上好', findRichText: true), findsOneWidget);
  });

  testWidgets('那年今日用纯文字摘要，点按后在阅读框中渲染全文', (tester) async {
    final entry = OnThisDayEntry(year: 2024, totalMinutes: 0, activities: [])
      ..diaryJingJing = '$body\n\n${'日常' * 45}';
    await tester.pumpWidget(page(OnThisDayYearCard(entry: entry)));
    expect(find.textContaining('**'), findsNothing);
    expect(find.byType(DiaryMarkdown), findsNothing);
    await tester.tap(find.text('查看全文'));
    await tester.pumpAndSettle();
    expect(find.byType(DiaryMarkdown), findsOneWidget);
    expect(find.text('晶晶的日记'), findsOneWidget);
    expect(find.text('收起'), findsNothing);
    expect(find.textContaining('**'), findsNothing);
  });
}
