import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/travel_record.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/screens/travel_screen.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/utils/travel_statistics.dart';

Future<DesktopLayoutProvider> _showStats(
  WidgetTester tester, {
  required List<String> locations,
  Size size = const Size(1193, 932),
  double textScale = 1,
  Brightness brightness = Brightness.light,
  bool wallpaper = false,
  bool desktop = true,
}) async {
  final stats = TravelStatistics([
    for (final (i, location) in locations.indexed)
      TravelRecord(
          date: DateTime(2026, 10, i + 1), location: location, event: ''),
  ]);
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final layout = DesktopLayoutProvider();
  await layout.ready;
  addTearDown(layout.dispose);
  await tester.pumpWidget(ChangeNotifierProvider.value(
      value: layout,
      child: MaterialApp(
        theme: AppTheme.themeFor(brightness, backgroundEnabled: wallpaper),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Padding(
            padding: AppSpacing.cardComfortable,
            child: TravelStatsView(stats: stats, desktop: desktop),
          ),
        ),
      )));
  await tester.pumpAndSettle();
  return layout;
}

Finder _handle(TravelStatsDimension dimension) =>
    find.byKey(ValueKey('travel-resize-${dimension.name}'));

Future<TestGesture> _drag(
    WidgetTester tester, TravelStatsDimension dimension, Offset delta) async {
  final grip = _handle(dimension);
  await tester.ensureVisible(grip);
  await tester.pumpAndSettle();
  final gesture = await tester.startGesture(
    tester.getCenter(grip),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveBy(delta);
  await tester.pump();
  return gesture;
}

Future<void> _reset(WidgetTester tester, TravelStatsDimension dimension) async {
  final point = tester.getCenter(_handle(dimension));
  await tester.tapAt(point, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(point, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
}

void main() {
  test('多地点、空地点与「其他」使用同一到访总数，月表仍按记录数统计', () {
    final stats = TravelStatistics([
      TravelRecord(
          date: DateTime(2026, 9, 1),
          location: '甲  乙 丙 丁 戊 己 庚 辛 壬',
          event: ''),
      TravelRecord(date: DateTime(2026, 9, 2), location: '甲', event: ''),
      TravelRecord(date: DateTime(2026, 10, 1), location: '  ', event: ''),
    ]);
    expect(stats.trips, 3);
    expect(stats.locationCount, 9);
    expect(stats.monthCounts.map((e) => e.key), ['2026-10', '2026-09']);
    expect(stats.monthCounts.map((e) => e.value), [1, 2]);
    expect(stats.locationsByMonth['2026-09'], hasLength(9));
    expect(stats.distribution.first, (name: '甲', count: 2, percent: 20.0));
    expect(stats.distribution.last, (name: '其他', count: 2, percent: 20.0));
    expect(stats.distribution.fold<double>(0, (sum, e) => sum + e.percent),
        closeTo(100, 0.001));
    expect(TravelStatistics([]).distribution, isEmpty);
  });

  testWidgets('手机保留双卡、图下图例与月度表，按到访总数标注圆环', (tester) async {
    final layout = await _showStats(tester,
        desktop: false,
        size: const Size(390, 844),
        locations: ['公园 书店', '公园', '美术馆']);
    await layout.setTravelStatsSize(TravelStatsDimension.overviewHeight, 280);
    await tester.pumpAndSettle();
    final pie = find.byType(PieChart);
    final chart = tester.getRect(pie);
    expect(chart.height, 220);
    expect(tester.getCenter(find.text('出行次数')).dy,
        tester.getCenter(find.text('到访地点')).dy);
    expect(tester.getRect(find.text('地点分布')).bottom, lessThan(chart.top));
    expect(tester.getRect(find.text('公园')).top, greaterThan(chart.bottom));
    expect(tester.getRect(find.text('月度统计')).top, greaterThan(chart.bottom));
    final titles =
        tester.widget<PieChart>(pie).data.sections.map((s) => s.title);
    expect(titles, ['50.0%', '25.0%', '25.0%']);
    for (final label in ['月份', '次数', '地点']) {
      final cell = tester.renderObject<RenderParagraph>(find.text(label));
      expect(cell.textAlign, label == '次数' ? TextAlign.end : TextAlign.start);
    }
    for (final dimension in TravelStatsDimension.values) {
      expect(_handle(dimension), findsNothing);
    }
  });

  testWidgets('取消拖动不落盘，最窄表格仍留出地点列', (tester) async {
    final layout = await _showStats(tester, locations: ['公园 书店', '美术馆']);
    const table = TravelStatsDimension.tableWidth;
    final grip = _handle(table);
    final original = tester.getCenter(grip);
    final drag = await _drag(tester, table, const Offset(-150, 0));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(layout.travelStatsSize(table), isNull);
    expect(tester.getCenter(grip), original);
    for (final dimension in [
      TravelStatsDimension.monthWidth,
      TravelStatsDimension.countWidth,
      table
    ]) {
      final gesture = await _drag(
          tester, dimension, Offset(dimension == table ? -1200 : 1200, 0));
      await gesture.up();
      await tester.pumpAndSettle();
    }
    expect(layout.travelStatsSize(table), AppSizes.travelMonthlyMinWidth);
    expect(tester.getSize(find.text('地点')).width, greaterThan(70));
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下拖动总览同步缩放圆环，松手保存，双击恢复紧凑布局', (tester) async {
    final layout = await _showStats(tester, locations: ['甲 乙 丙 丁 戊 己 庚 辛']);
    const height = TravelStatsDimension.overviewHeight;
    double cardHeight() => tester
        .getSize(find.byKey(const ValueKey('travel-stats-overview')))
        .height;
    double chartSize() => tester.getSize(find.byType(PieChart)).width;
    final original = cardHeight();
    final chart = chartSize();
    final grow = await _drag(tester, height, const Offset(0, 56));
    expect(cardHeight(), closeTo(original + 56, .5));
    expect(chartSize(), closeTo(chart + 56, .5));
    expect(layout.travelStatsSize(height), isNull);
    await grow.up();
    await tester.pumpAndSettle();
    expect(layout.travelStatsSize(height), closeTo(original + 56, .5));
    final shrink = await _drag(tester, height, const Offset(0, -120));
    await shrink.up();
    await tester.pumpAndSettle();
    expect(cardHeight(), lessThan(original));
    expect(chartSize(), lessThan(chart));
    expect(layout.travelStatsSize(height), AppSizes.travelOverviewMinHeight);
    await _reset(tester, height);
    expect(layout.travelStatsSize(height), isNull);
    expect(cardHeight(), original);
  });

  testWidgets('拖动月表右侧及表头分隔条，缩窗只限制显示，复位互不干扰', (tester) async {
    final layout = await _showStats(tester, locations: ['北京 西安', '杭州']);
    const table = TravelStatsDimension.tableWidth;
    const month = TravelStatsDimension.monthWidth;
    const count = TravelStatsDimension.countWidth;
    double width() => tester
        .getSize(find.byKey(const ValueKey('travel-monthly-table')))
        .width;
    final original = width();
    final resize = await _drag(tester, table, const Offset(-240, 0));
    expect(width(), closeTo(original - 240, .5));
    expect(layout.travelStatsSize(table), isNull);
    await resize.up();
    await tester.pumpAndSettle();
    final saved = width();
    expect(layout.travelStatsSize(table), saved);
    for (final column in [month, count]) {
      final originalX = tester.getCenter(_handle(column)).dx;
      final drag = await _drag(tester, column, const Offset(40, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getCenter(_handle(column)).dx, closeTo(originalX + 40, .5));
    }
    void expectCenteredColumns() {
      final tableFinder = find.byKey(const ValueKey('travel-monthly-table'));
      for (final (label, value) in [
        ('月份', '2026-10'),
        ('次数', '2'),
        ('地点', '北京、杭州、西安'),
      ]) {
        final heading = find.text(label);
        final cell =
            find.descendant(of: tableFinder, matching: find.text(value));
        for (final text in [heading, cell]) {
          expect(tester.renderObject<RenderParagraph>(text).textAlign,
              TextAlign.center);
        }
        expect(tester.getCenter(heading).dx, tester.getCenter(cell).dx);
      }
    }

    expectCenteredColumns();
    tester.view.physicalSize = const Size(360, 720);
    await tester.pumpAndSettle();
    expect(width(), lessThan(360));
    expectCenteredColumns();
    expect(layout.travelStatsSize(table), saved);
    tester.view.physicalSize = const Size(1193, 932);
    await tester.pumpAndSettle();
    expect(width(), saved);
    await _reset(tester, table);
    expect(width(), original);
    expect(layout.travelStatsSize(table), isNull);
    expect(layout.travelStatsSize(month), isNotNull);
    await _reset(tester, month);
    expect(layout.travelStatsSize(month), isNull);
    expect(layout.travelStatsSize(count), isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽窗口将概览、圆环、图例放在同一行，按到访次数显示占比', (tester) async {
    await _showStats(tester, locations: ['公园 书店', '公园', '美术馆']);
    final chart = tester.getRect(find.byType(PieChart));
    expect(chart.width, lessThanOrEqualTo(144));
    expect(chart.height, chart.width);
    expect(tester.getRect(find.text('出行次数')).right, lessThan(chart.left));
    expect(tester.getRect(find.text('公园')).left, greaterThan(chart.right));
    expect(tester.getTopLeft(find.text('月度统计')).dy, lessThan(330));
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text('25.0%'), findsNWidgets(2));
    expect(find.text('2 次'), findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    double radius() => tester
        .widget<PieChart>(find.byType(PieChart))
        .data
        .sections
        .first
        .radius;
    final idle = radius();
    await mouse.moveTo(tester.getCenter(find.text('公园')));
    await tester.pumpAndSettle();
    expect(radius(), greaterThan(idle));
    await mouse.moveTo(tester.getCenter(find.text('月度统计')));
    await tester.pumpAndSettle();
    expect(radius(), idle);
  });
  testWidgets('前七个地点和其他用不同颜色，缩窗、壁纸和大字下仍可读', (tester) async {
    await _showStats(tester,
        locations: ['一个名字很长很长的目的地 乙 丙 丁 戊 己 庚 辛 壬'],
        textScale: 1.6,
        brightness: Brightness.dark,
        wallpaper: true);
    for (final width in [1600.0, 1193.0, 800.0, 600.0, 360.0]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpAndSettle();
      final sections =
          tester.widget<PieChart>(find.byType(PieChart)).data.sections;
      expect(sections.map((s) => s.color).toSet(), hasLength(8));
      expect(sections.last.value, 2);
      expect(find.text('其他'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.ensureVisible(find.text('2026-10'));
    await tester.pumpAndSettle();
    expect(find.text('2026-10').hitTestable(), findsOneWidget);
  });
}
