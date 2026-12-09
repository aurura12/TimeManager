import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/on_this_day_entry.dart';
import 'package:time_manager/providers/controllers/on_this_day_auto_show_controller.dart';

class _Harness {
  _Harness() {
    controller = OnThisDayAutoShowController(
      now: () => now,
      isMounted: () => mounted,
      isShellReady: () => shellReady,
      isMainSurfaceActive: () => surfaceActive,
      autoShowEnabled: () => autoShow,
      isFullyIndexed: () => fullyIndexed,
      waitForDiaryIndex: () async {
        waitCalls++;
        final hook = onWait;
        if (hook != null) await hook();
      },
      collectEntries: (date) async {
        collectCalls++;
        collectedDates.add(date);
        return entries;
      },
    );
  }

  late final OnThisDayAutoShowController controller;
  DateTime now = DateTime(2026, 12, 9, 9);
  bool mounted = true;
  bool shellReady = true;
  bool surfaceActive = true;
  bool autoShow = true;
  bool fullyIndexed = true;
  int waitCalls = 0;
  int collectCalls = 0;
  final List<DateTime> collectedDates = [];
  List<OnThisDayEntry> entries = [];
  Future<void> Function()? onWait;
}

OnThisDayEntry _entry() {
  return OnThisDayEntry(year: 2025, totalMinutes: 30, activities: const []);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('主界面不可交互时直接跳过', () async {
    final h = _Harness()..surfaceActive = false;
    final result = await h.controller.evaluate();

    expect(result.shouldShow, isFalse);
    expect(result.skipReason, 'surface');
    expect(h.waitCalls, 0);
    expect(h.collectCalls, 0);
  });

  test('关闭自动弹出时直接跳过', () async {
    final h = _Harness()..autoShow = false;
    final result = await h.controller.evaluate();

    expect(result.skipReason, 'disabled');
    expect(h.collectCalls, 0);
  });

  test('数据未就绪时不收集', () async {
    final h = _Harness()..shellReady = false;
    final result = await h.controller.evaluate();

    expect(result.skipReason, 'notReady');
    expect(h.waitCalls, 0);
    expect(h.collectCalls, 0);
  });

  test('今天已经弹过（跨会话）时跳过', () async {
    SharedPreferences.setMockInitialValues({
      OnThisDayAutoShowController.lastShownDateKey: '2026-12-09',
    });
    final h = _Harness()..entries = [_entry()];
    final result = await h.controller.evaluate();

    expect(result.skipReason, 'shown');
    expect(h.waitCalls, 0);
    expect(h.collectCalls, 0);
  });

  test('本会话已弹过后不再重复收集', () async {
    final h = _Harness()..entries = [_entry()];

    final first = await h.controller.evaluate();
    final second = await h.controller.evaluate();

    expect(first.shouldShow, isTrue);
    expect(second.skipReason, 'shown');
    expect(h.collectCalls, 1);
  });

  test('索引就绪时缓存空结果', () async {
    final h = _Harness()..fullyIndexed = true;

    final first = await h.controller.evaluate();
    final second = await h.controller.evaluate();

    expect(first.skipReason, 'empty');
    expect(second.skipReason, 'empty');
    expect(h.collectCalls, 1);
  });

  test('索引未就绪时不缓存空结果', () async {
    final h = _Harness()..fullyIndexed = false;

    await h.controller.evaluate();
    await h.controller.evaluate();

    expect(h.collectCalls, 2);
  });

  test('有数据时返回展示信息，markShown 后新实例同日跳过', () async {
    final h = _Harness()..entries = [_entry()];

    final result = await h.controller.evaluate();
    expect(result.shouldShow, isTrue);
    expect(result.date, DateTime(2026, 12, 9, 9));
    expect(result.dateKey, '2026-12-09');
    expect(result.entries, hasLength(1));

    await h.controller.markShown(result.dateKey!);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(OnThisDayAutoShowController.lastShownDateKey),
      '2026-12-09',
    );

    final next = _Harness()..entries = [_entry()];
    final second = await next.controller.evaluate();
    expect(second.skipReason, 'shown');
    expect(next.collectCalls, 0);
  });

  test('跨午夜后允许再次弹出', () async {
    final h = _Harness()..entries = [_entry()];

    await h.controller.evaluate();
    h.now = DateTime(2026, 12, 10, 9);
    final nextDay = await h.controller.evaluate();

    expect(nextDay.shouldShow, isTrue);
    expect(nextDay.dateKey, '2026-12-10');
    expect(h.collectCalls, 2);
  });

  test('并发检查时第二次直接跳过', () async {
    final h = _Harness()..entries = [_entry()];
    final gate = Completer<void>();
    h.onWait = () => gate.future;

    final first = h.controller.evaluate();
    while (h.waitCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final second = await h.controller.evaluate();
    expect(second.skipReason, 'checking');

    gate.complete();
    expect((await first).shouldShow, isTrue);
  });

  test('等待索引后已卸载则不再收集', () async {
    final h = _Harness()..entries = [_entry()];
    h.onWait = () async => h.mounted = false;

    final result = await h.controller.evaluate();

    expect(result.skipReason, 'unmounted');
    expect(h.collectCalls, 0);
  });
}
