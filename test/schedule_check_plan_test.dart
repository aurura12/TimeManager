import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_check_planner.dart';

ScheduleCheckPlan _plan({
  List<String>? inspectOrder,
  Map<String, ScheduleCheckDateResult>? inspected,
  Map<String, String>? previousPendingKinds,
  Set<String>? knownDates,
  Map<String, int>? revisionsAtStart,
  Map<String, int>? currentRevisions,
  Set<String>? stillPendingDates,
  Map<String, String>? remoteShaByDate,
  Set<String>? remoteDates,
}) {
  return planScheduleCheckOutcome(
    inspectOrder: inspectOrder ?? const [],
    inspected: inspected ?? const {},
    previousPendingKinds: previousPendingKinds ?? const {},
    knownDates: knownDates ?? const {},
    revisionsAtStart: revisionsAtStart ?? const {},
    currentRevisions: currentRevisions ?? const {},
    stillPendingDates: stillPendingDates ?? const {},
    remoteShaByDate: remoteShaByDate ?? const {},
    remoteDates: remoteDates ?? const {},
  );
}

void main() {
  const day = '2026-08-01';

  test('远端报错：记 error 并进入失败清单，不解除待推送', () {
    final plan = _plan(
      inspectOrder: [day],
      inspected: {
        day: const ScheduleCheckDateResult(error: '网络不可用'),
      },
      knownDates: {day},
    );

    expect(plan.pendingKinds[day], 'error');
    expect(plan.failures.single, contains('网络不可用'));
    expect(plan.pendingUploadDates, isEmpty);
    expect(plan.clearPendingDates, isEmpty);
  });

  test('检查期间本地又编辑过：改成欠推，不能清掉待推送', () {
    final plan = _plan(
      inspectOrder: [day],
      inspected: {day: const ScheduleCheckDateResult(pendingKind: 'download')},
      knownDates: {day},
      revisionsAtStart: {day: 1},
      currentRevisions: {day: 2},
    );

    expect(plan.pendingKinds[day], 'upload');
    expect(plan.pendingUploadDates, [day]);
    expect(plan.clearPendingDates, isEmpty);
  });

  test('远端更权威时给出待写回内容，并解除待推送', () {
    final plan = _plan(
      inspectOrder: [day],
      inspected: {
        day: const ScheduleCheckDateResult(
          remoteAuthoritativeEntries: [
            {'i': 1, 'l': '会议'},
          ],
          remoteSha: 'sha-new',
        ),
      },
      knownDates: {day},
      remoteDates: {day},
      remoteShaByDate: {day: 'sha-old'},
    );

    expect(plan.applyEntries.single.dateKey, day);
    expect(plan.applyEntries.single.entries.single['l'], '会议');
    expect(plan.clearPendingDates, [day]);
    expect(plan.remoteShaByDate[day], 'sha-new');
    expect(plan.localChanged, isTrue);
  });

  test('本地欠推（远端落后）时不写回本地内容', () {
    final plan = _plan(
      inspectOrder: [day],
      inspected: {day: const ScheduleCheckDateResult(pendingKind: 'upload')},
      knownDates: {day},
    );

    expect(plan.pendingKinds[day], 'upload');
    expect(plan.pendingUploadDates, [day]);
    expect(plan.applyEntries, isEmpty);
    expect(plan.localChanged, isFalse);
  });

  test('已一致：只解除待推送，SHA 不更新（远端没变）', () {
    final plan = _plan(
      inspectOrder: [day],
      inspected: {day: const ScheduleCheckDateResult()},
      knownDates: {day},
      remoteDates: {day},
      remoteShaByDate: {day: 'sha-same'},
    );

    expect(plan.clearPendingDates, [day]);
    expect(plan.remoteShaByDate[day], 'sha-same');
  });

  test('基线里已不存在的日期会被裁掉', () {
    final plan = _plan(
      previousPendingKinds: {'2025-01-01': 'upload', day: 'error'},
      knownDates: {day},
    );

    expect(plan.pendingKinds.containsKey('2025-01-01'), isFalse);
    expect(plan.pendingKinds[day], 'error');
  });

  test('检查期间新产生的待同步日期补记欠推，但不覆盖已有种类', () {
    final plan = _plan(
      previousPendingKinds: {day: 'error'},
      knownDates: {day, '2026-08-02'},
      stillPendingDates: {day, '2026-08-02'},
    );

    expect(plan.pendingKinds['2026-08-02'], 'upload');
    expect(plan.pendingKinds[day], 'error');
  });

  test('没有检查结果的日期被跳过，不影响其他结论', () {
    final plan = _plan(
      inspectOrder: ['2026-08-03', day],
      inspected: {day: const ScheduleCheckDateResult()},
      knownDates: {day},
    );

    expect(plan.clearPendingDates, [day]);
    expect(plan.pendingKinds.containsKey('2026-08-03'), isFalse);
  });

  group('inspectScheduleDates', () {
    test('按批次检查并把结果按日期归位', () async {
      final calls = <String>[];
      final outcome = await inspectScheduleDates(
        dateKeys: ['2026-09-01', '2026-09-02', '2026-09-03'],
        localEntriesByDate: {
          '2026-09-02': [
            {'i': 0, 'l': '本地'},
          ],
        },
        checkDate: (dateKey, entries) async {
          calls.add(dateKey);
          expect(entries, dateKey == '2026-09-02' ? isNotEmpty : isEmpty);
          return ScheduleCheckDateResult(remoteSha: 'sha-$dateKey');
        },
        batchSize: 2,
      );

      expect(outcome.cancelled, isFalse);
      expect(outcome.results.keys,
          containsAll(['2026-09-01', '2026-09-02', '2026-09-03']));
      expect(outcome.results['2026-09-03']!.remoteSha, 'sha-2026-09-03');
      expect(calls, ['2026-09-01', '2026-09-02', '2026-09-03']);
    });

    test('中途取消时保留已完成的结果并标记 cancelled', () async {
      var allowedBatches = 1;
      final outcome = await inspectScheduleDates(
        dateKeys: ['2026-09-01', '2026-09-02', '2026-09-03'],
        localEntriesByDate: const {},
        checkDate: (dateKey, entries) async =>
            ScheduleCheckDateResult(remoteSha: 'sha-$dateKey'),
        batchSize: 1,
        canContinue: () => allowedBatches-- > 0,
      );

      expect(outcome.cancelled, isTrue);
      expect(outcome.results.keys, ['2026-09-01']);
    });

    test('空日期列表直接返回空结果', () async {
      final outcome = await inspectScheduleDates(
        dateKeys: const [],
        localEntriesByDate: const {},
        checkDate: (dateKey, entries) async => const ScheduleCheckDateResult(),
      );
      expect(outcome.cancelled, isFalse);
      expect(outcome.results, isEmpty);
    });
  });
}
