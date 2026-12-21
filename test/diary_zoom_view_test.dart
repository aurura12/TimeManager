import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/contracts/diary_reading_preferences.dart';
import 'package:time_manager/providers/controllers/diary_zoom_controller.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/widgets/diary/diary_zoom_view.dart';

class _FakeReadingPreferences implements DiaryReadingPreferences {
  @override
  Future<double?> loadZoom() async => null;

  @override
  Future<void> saveZoom(double zoom) async {}
}

Widget _host(
  DiaryZoomController controller, {
  String text = '放大我',
  bool long = false,
}) {
  final body = long ? List.filled(80, '可滚动正文').join('\n') : text;
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 320,
          height: 240,
          child: DiaryZoomView(
            controller: controller,
            padding: const EdgeInsets.all(12),
            child: Text(body, style: AppText.body),
          ),
        ),
      ),
    ),
  );
}

double _renderedBodyFontSize(WidgetTester tester) {
  final richText = tester.widget<RichText>(
    find
        .descendant(
          of: find.byType(DiaryZoomView),
          matching: find.byType(RichText),
        )
        .first,
  );
  return richText.textScaler.scale(AppText.body.fontSize!);
}

void main() {
  testWidgets('触控板 pinch 放大正文并显示比例小标，点击恢复 100%', (tester) async {
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(controller));

    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(const Offset(400, 300));
    await gesture.panZoomUpdate(const Offset(400, 300), scale: 1.5);
    await tester.pump();

    expect(controller.zoom, closeTo(1.5, 1e-6));
    expect(find.text('150%'), findsOneWidget);
    expect(
      _renderedBodyFontSize(tester),
      closeTo(AppText.body.fontSize! * 1.5, 0.01),
    );

    await gesture.panZoomEnd();
    await tester.pump();
    await tester.tap(find.text('150%'));
    await tester.pump();

    expect(controller.zoom, DiaryZoomController.defaultZoom);
    expect(find.text('150%'), findsNothing);
    expect(
      _renderedBodyFontSize(tester),
      closeTo(AppText.body.fontSize!, 0.01),
    );
  });

  testWidgets('触控板普通双指滚动不改缩放比例', (tester) async {
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(controller, long: true));

    final gesture =
        await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(const Offset(400, 300));
    await gesture.panZoomUpdate(
      const Offset(400, 300),
      pan: const Offset(0, -40),
    );
    await tester.pump();
    await gesture.panZoomEnd();
    await tester.pump();

    expect(controller.zoom, DiaryZoomController.defaultZoom);
    expect(find.text('100%'), findsNothing);
  });

  testWidgets('macOS：Cmd+滚轮缩放，普通滚轮仍滚动正文', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(controller, long: true));
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    final center = tester.getCenter(find.byType(DiaryZoomView));

    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 80),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(controller.zoom, DiaryZoomController.defaultZoom);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, -20),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    final zoomedIn = controller.zoom;
    expect(zoomedIn, greaterThan(1.0));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 20),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(controller.zoom, lessThan(zoomedIn));
  });

  testWidgets('Windows：Ctrl+滚轮缩放，Meta+滚轮不触发', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(controller));
    final center = tester.getCenter(find.byType(DiaryZoomView));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, -20),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(controller.zoom, DiaryZoomController.defaultZoom);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, -20),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(controller.zoom, greaterThan(1.0));
  });
}
