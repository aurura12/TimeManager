import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/contracts/diary_reading_preferences.dart';
import 'package:time_manager/providers/controllers/diary_zoom_controller.dart';
import 'package:time_manager/utils/diary_zoom_modifier.dart';

class _FakeReadingPreferences implements DiaryReadingPreferences {
  _FakeReadingPreferences({this.stored});

  double? stored;
  final List<double> saves = [];

  @override
  Future<double?> loadZoom() async => stored;

  @override
  Future<void> saveZoom(double zoom) async {
    saves.add(zoom);
    stored = zoom;
  }
}

void main() {
  test('范围限制在 60%–200%，非法持久化值回退 100%', () async {
    final prefs = _FakeReadingPreferences(stored: 3.5);
    final controller = DiaryZoomController(preferences: prefs);
    await controller.load();
    expect(controller.zoom, DiaryZoomController.maxZoom);

    final invalid = _FakeReadingPreferences(stored: double.nan);
    final invalidController = DiaryZoomController(preferences: invalid);
    await invalidController.load();
    expect(invalidController.zoom, DiaryZoomController.defaultZoom);

    for (var i = 0; i < 100; i++) {
      controller.applyWheelDelta(-100);
    }
    expect(controller.zoom, DiaryZoomController.maxZoom);
    for (var i = 0; i < 100; i++) {
      controller.applyWheelDelta(100);
    }
    expect(controller.zoom, DiaryZoomController.minZoom);

    controller.dispose();
    invalidController.dispose();
  });

  test('滚轮向上放大、向下缩小', () {
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    controller.applyWheelDelta(-20);
    expect(controller.zoom, greaterThan(1.0));
    final zoomedIn = controller.zoom;
    controller.applyWheelDelta(20);
    expect(controller.zoom, lessThan(zoomedIn));
    controller.dispose();
  });

  test('pinch 以手势起点为基准，不被连续 update 累积放大', () {
    final controller =
        DiaryZoomController(preferences: _FakeReadingPreferences());
    controller.beginPinch();
    controller.updatePinch(1.5);
    expect(controller.zoom, closeTo(1.5, 1e-9));
    controller.updatePinch(1.5);
    expect(controller.zoom, closeTo(1.5, 1e-9));
    controller.updatePinch(1.0);
    expect(controller.zoom, closeTo(1.0, 1e-9));
    controller.endPinch();
    controller.dispose();
  });

  test('重置回到 100%，并防抖保存变更', () async {
    final prefs = _FakeReadingPreferences();
    final controller = DiaryZoomController(
      preferences: prefs,
      saveDebounce: const Duration(milliseconds: 20),
    );
    controller.applyWheelDelta(-20);
    final zoomed = controller.zoom;
    expect(prefs.saves, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(prefs.saves, [zoomed]);

    controller.reset();
    expect(controller.isDefault, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(prefs.saves.last, DiaryZoomController.defaultZoom);
    controller.dispose();
  });

  test('dispose 时立即落盘尚未保存的缩放比例', () {
    final prefs = _FakeReadingPreferences();
    final controller = DiaryZoomController(
      preferences: prefs,
      saveDebounce: const Duration(seconds: 10),
    );
    controller.applyWheelDelta(-20);
    final zoomed = controller.zoom;
    controller.dispose();
    expect(prefs.saves, [zoomed]);
  });

  test('快捷键修饰键：macOS 用 Cmd，Windows 用 Ctrl', () {
    expect(
      isDiaryZoomModifierPressed(
        platform: TargetPlatform.macOS,
        metaPressed: true,
        controlPressed: false,
      ),
      isTrue,
    );
    expect(
      isDiaryZoomModifierPressed(
        platform: TargetPlatform.macOS,
        metaPressed: false,
        controlPressed: true,
      ),
      isFalse,
    );
    expect(
      isDiaryZoomModifierPressed(
        platform: TargetPlatform.windows,
        metaPressed: false,
        controlPressed: true,
      ),
      isTrue,
    );
    expect(
      isDiaryZoomModifierPressed(
        platform: TargetPlatform.windows,
        metaPressed: true,
        controlPressed: false,
      ),
      isFalse,
    );
  });
}
