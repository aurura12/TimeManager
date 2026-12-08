import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_save_coordinator.dart';

/// 保存调度从门面下沉后，防抖/串行/覆盖欠账/横幅都由纯服务完成。
/// 这里不构造 TimeProvider，直接验证协调器脱离状态层也能独立测试。
class _Harness {
  _Harness({
    this.debounce = const Duration(milliseconds: 20),
    Future<bool> Function()? override,
  }) {
    coordinator = ScheduleSaveCoordinator(
      debounce: debounce,
      isReady: () => ready,
      isPersistenceBlocked: () => blocked,
      isAppForeground: () => foreground,
      isOverwriteInProgress: () => overwriting,
      isDisposed: () => disposed,
      canContinueRemoteView: (epoch) => epoch == currentEpoch,
      prepareOverwrite: () async {
        prepareCalls++;
        return prepareResult;
      },
      shouldReportFailure: () => reportFailure,
      onFailureStateChanged: () => notifications++,
      onError: (error, _) => errors.add(error),
      saveDataOverride: override,
    );
  }

  final Duration debounce;
  late final ScheduleSaveCoordinator coordinator;

  bool ready = true;
  bool blocked = false;
  bool foreground = true;
  bool overwriting = false;
  bool disposed = false;
  int currentEpoch = 7;
  bool prepareResult = true;
  bool reportFailure = true;
  bool performResult = true;
  int prepareCalls = 0;
  int notifications = 0;
  final List<Object> errors = [];

  Future<bool> perform(int revision) async => performResult;
}

void main() {
  test('防抖合并多次编辑，只有最后一次触发落盘', () async {
    final h = _Harness();
    var saves = 0;
    Future<bool> saveData() async {
      saves++;
      return true;
    }

    h.coordinator.scheduleDataSave(saveData: saveData);
    h.coordinator.scheduleDataSave(saveData: saveData);
    h.coordinator.scheduleDataSave(saveData: saveData);
    expect(h.coordinator.hasPendingWork, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(saves, 1);
    expect(h.coordinator.hasPendingWork, isFalse);
  });

  test('后台编辑不防抖，且取消防抖会报告是否有欠账', () async {
    final h = _Harness(debounce: const Duration(hours: 1))
      ..foreground = false;
    expect(h.coordinator.cancelDebounce(), isFalse);

    var saves = 0;
    h.coordinator.scheduleDataSave(saveData: () async {
      saves++;
      return true;
    });
    expect(saves, 1, reason: '切后台时编辑要立即落盘');
    expect(h.coordinator.hasPendingWork, isFalse);

    h.foreground = true;
    h.coordinator.scheduleDataSave(saveData: () async => true);
    expect(h.coordinator.hasPendingWork, isTrue);
    expect(h.coordinator.cancelDebounce(), isTrue);
    expect(h.coordinator.hasPendingWork, isFalse);
  });

  test('覆盖期间的保存意图先记账，事务结束后只补一次', () async {
    final h = _Harness(debounce: const Duration(hours: 1))
      ..overwriting = true
      ..foreground = false;
    var saves = 0;
    h.coordinator.scheduleDataSave(saveData: () async {
      saves++;
      return true;
    });
    expect(saves, 0);

    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(),
        perform: h.perform,
      ),
      isFalse,
    );
    expect(h.prepareCalls, 0, reason: '覆盖中不重试 prepare');
    expect(h.coordinator.consumeDeferred(), isTrue);
    expect(h.coordinator.consumeDeferred(), isFalse);
  });

  test('串行化保存：前一个失败也不阻断后一个写入', () async {
    final h = _Harness();
    final started = Completer<void>();
    final release = Completer<void>();
    final order = <int>[];

    final first = h.coordinator.save(
      const ScheduleSaveRequest(),
      perform: (revision) async {
        order.add(1);
        started.complete();
        await release.future;
        return false;
      },
    );
    await started.future;
    final second = h.coordinator.save(
      const ScheduleSaveRequest(),
      perform: (revision) async {
        order.add(2);
        return true;
      },
    );

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(order, [1], reason: '第二个保存要等第一个结束');
    release.complete();
    expect(await first, isFalse);
    expect(await second, isTrue);
    expect(order, [1, 2]);
  });

  test('落盘失败置位横幅且只通知一次，成功后清除', () async {
    final h = _Harness()..performResult = false;
    final request = const ScheduleSaveRequest();

    expect(await h.coordinator.save(request, perform: h.perform), isFalse);
    expect(h.coordinator.hasFailure, isTrue);
    expect(h.coordinator.failureMessage, isNotNull);
    expect(h.notifications, 1);

    expect(await h.coordinator.save(request, perform: h.perform), isFalse);
    expect(h.notifications, 1, reason: '已是失败态时不再重复通知');

    h.performResult = true;
    expect(await h.coordinator.save(request, perform: h.perform), isTrue);
    expect(h.coordinator.hasFailure, isFalse);
    expect(h.coordinator.failureMessage, isNull);
    expect(h.notifications, 2);
    expect(h.errors, isEmpty);
  });

  test('既定状态导致的失败不打扰用户', () async {
    final h = _Harness()
      ..performResult = false
      ..reportFailure = false;

    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(),
        perform: h.perform,
      ),
      isFalse,
    );
    expect(h.coordinator.hasFailure, isFalse);
    expect(h.notifications, 0);
  });

  test('整包快照与远程视图切换绕过覆盖事务门', () async {
    final h = _Harness()..overwriting = true;

    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(hasSnapshot: true),
        perform: h.perform,
      ),
      isTrue,
    );
    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(
          isRemoteViewTransition: true,
          remoteViewTransitionEpoch: 7,
        ),
        perform: h.perform,
      ),
      isTrue,
    );
    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(
          isRemoteViewTransition: true,
          remoteViewTransitionEpoch: 6,
        ),
        perform: h.perform,
      ),
      isFalse,
      reason: 'epoch 过期的远程视图切换不能落盘',
    );
    expect(h.prepareCalls, 0);
    expect(h.coordinator.consumeDeferred(), isFalse);
  });

  test('请求版本号只认拍快照时的那一次', () async {
    final h = _Harness();
    final revisions = <int>[];
    Future<bool> perform(int revision) async {
      revisions.add(revision);
      return true;
    }

    await h.coordinator.save(const ScheduleSaveRequest(), perform: perform);
    final revision = revisions.single;
    expect(h.coordinator.isRequestCurrent(revision), isTrue);

    await h.coordinator.save(const ScheduleSaveRequest(), perform: perform);
    expect(h.coordinator.isRequestCurrent(revision), isFalse);
  });

  test('注入的落盘实现同样驱动横幅状态', () async {
    final h = _Harness(override: () async => false);

    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(),
        perform: h.perform,
      ),
      isFalse,
    );
    expect(h.coordinator.hasFailure, isTrue);
    expect(h.notifications, 1);
  });

  test('抛异常被转成的失败结果与 prepare 拒绝都不会留下串行链', () async {
    final h = _Harness()..prepareResult = false;

    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(),
        perform: h.perform,
      ),
      isFalse,
    );
    expect(h.coordinator.hasPendingWork, isFalse);

    h.prepareResult = true;
    expect(
      await h.coordinator.save(
        const ScheduleSaveRequest(),
        perform: (revision) async => throw StateError('disk full'),
      ),
      isFalse,
    );
    expect(h.errors, hasLength(1));
    expect(h.coordinator.hasPendingWork, isFalse);
  });
}
