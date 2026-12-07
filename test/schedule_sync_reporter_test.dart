import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_sync_reporter.dart';

void main() {
  test('状态流只发给订阅者，订阅前不缓存', () async {
    final reporter = ScheduleSyncReporter(
      isAlive: () => true,
      onChanged: () {},
    );
    addTearDown(reporter.dispose);

    reporter.addStatus('before');
    final received = <String>[];
    final sub = reporter.statusStream.listen(received.add);
    reporter.addStatus('after');
    await Future<void>.delayed(Duration.zero);

    expect(received, ['after']);
    await sub.cancel();
  });

  test('日程专线与通用状态互不串台', () async {
    final reporter = ScheduleSyncReporter(
      isAlive: () => true,
      onChanged: () {},
    );
    addTearDown(reporter.dispose);

    final schedule = <String>[];
    final general = <String>[];
    final a = reporter.scheduleStatusStream.listen(schedule.add);
    final b = reporter.statusStream.listen(general.add);

    reporter.addScheduleStatus('SYNCING');
    reporter.addStatus('目标已同步');
    await Future<void>.delayed(Duration.zero);

    expect(schedule, ['SYNCING']);
    expect(general, ['目标已同步']);
    await a.cancel();
    await b.cancel();
  });

  test('进度从进行中到结束，会触发重绘', () {
    var repaints = 0;
    final reporter = ScheduleSyncReporter(
      isAlive: () => true,
      onChanged: () => repaints++,
    );
    addTearDown(reporter.dispose);

    reporter.startProgress('同步日程', total: 3);
    expect(reporter.progress?.completed, 0);
    expect(reporter.progress?.total, 3);
    expect(reporter.isProgressRunning, isTrue);

    reporter.finishProgress('完成', completed: 3, total: 3);
    expect(reporter.progress?.isFinished, isTrue);
    expect(reporter.isProgressRunning, isFalse);
    expect(repaints, 2);

    reporter.failProgress('失败');
    expect(reporter.progress?.isError, isTrue);
    expect(reporter.isProgressRunning, isFalse);
  });

  test('销毁后不再播报进度', () {
    var alive = true;
    final reporter = ScheduleSyncReporter(
      isAlive: () => alive,
      onChanged: () {},
    );
    alive = false;
    reporter.startProgress('同步');
    expect(reporter.progress, isNull);
    reporter.dispose();
  });

  test('重复开始时清理上一次的自动清除定时器', () {
    final reporter = ScheduleSyncReporter(
      isAlive: () => true,
      onChanged: () {},
    );
    addTearDown(reporter.dispose);

    reporter.startProgress('第一轮');
    reporter.finishProgress('第一轮完成', completed: 1, total: 1);
    reporter.startProgress('第二轮');

    expect(reporter.progress?.message, '第二轮');
    expect(reporter.isProgressRunning, isTrue);
  });
}
