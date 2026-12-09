import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/time_point_status.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/target_stats_service.dart';

const _categoryId = 'study';
const _label = '学习';

Target _target({
  TargetType type = TargetType.duration,
  String period = '每天',
  String compareType = '至少',
  String targetTime = '08:00',
  String startTime = '06:00',
  String endTime = '24:00',
  double durationHours = 5,
}) =>
    Target(
      id: 'target-1',
      name: _label,
      categoryId: _categoryId,
      type: type,
      color: const Color(0xFF2196F3),
      period: period,
      compareType: compareType,
      durationHours: durationHours,
      frequencyCount: 2,
      targetTime: targetTime,
      startTime: startTime,
      endTime: endTime,
    );

TimeSlot _slot(int hour, int minute10, {bool recorded = true, String? label}) =>
    TimeSlot(
      hour: hour,
      minute10: minute10,
      recorded: recorded,
      label: label ?? _label,
      categoryId: _categoryId,
    );

void main() {
  final date = DateTime(2026, 12, 8);
  final dateKey = '2026-12-08';

  TargetStatsService serviceFor(Map<String, List<TimeSlot>> days) =>
      TargetStatsService(
        slotsOnDate: (key) => days[key] ?? const <TimeSlot>[],
        recordedDateKeys: () => days.keys,
        slotMatchesTarget: (slot, target) =>
            slot.recorded && slot.label == target.name,
      );

  test('时长目标按匹配槽位累计分钟，未记录与不匹配的槽位不计入', () {
    final days = {
      dateKey: [
        _slot(7, 0),
        _slot(7, 1),
        _slot(7, 2, recorded: false),
        _slot(7, 3, label: 'Other'),
        _slot(8, 0),
      ],
    };
    final service = serviceFor(days);

    // 3 个匹配且已记录的 10 分钟槽位 = 0.5 小时
    expect(service.valueOnDate(_target(), date), closeTo(0.5, 1e-9));
  });

  test('次数目标按连续命中块计数，断开后重新计一块', () {
    final days = {
      dateKey: [
        _slot(7, 0),
        _slot(7, 1),
        _slot(7, 2, recorded: false),
        _slot(7, 3),
        _slot(7, 4),
        _slot(7, 5, label: 'Other'),
        _slot(8, 0),
      ],
    };
    final service = serviceFor(days);

    expect(
      service.valueOnDate(_target(type: TargetType.frequency), date),
      3,
    );
  });

  test('时间点取有效区间内首次命中，按比较条件判定准时/迟到', () {
    final lateDays = {
      dateKey: [
        _slot(6, 0, label: 'Other'),
        _slot(8, 1),
      ],
    };
    expect(
      serviceFor(lateDays).timePointStatus(
          _target(type: TargetType.timePoint, compareType: '之前'), date),
      TimePointStatus.late,
    );

    final onTimeDays = {
      dateKey: [
        _slot(7, 5),
        _slot(8, 1),
      ],
    };
    expect(
      serviceFor(onTimeDays).timePointStatus(
          _target(type: TargetType.timePoint, compareType: '之前'), date),
      TimePointStatus.onTime,
    );

    final outsideDays = {
      dateKey: [
        _slot(5, 0),
      ],
    };
    expect(
      serviceFor(outsideDays).timePointStatus(
          _target(type: TargetType.timePoint, compareType: '之前'), date),
      TimePointStatus.notDone,
    );
  });

  test('多日目标的日期格只报当天记录，不摊周期配额', () {
    final service = serviceFor({
      dateKey: [_slot(7, 0)],
    });
    final progress = service.dayProgress(_target(period: '每周'), date,
        now: DateTime(2026, 12, 8, 12));

    expect(progress.recordOnly, isTrue);
    expect(progress.hasRecords, isTrue);
    expect(progress.value, closeTo(10 / 60, 1e-9));
  });

  test('累计达标天数按每日格子口径统计', () {
    final service = serviceFor({
      '2026-12-06': [_slot(7, 0)],
      '2026-12-07': [_slot(7, 0)],
      '2026-12-08': [],
    });

    // 日目标按当天是否达标计数；把目标降到 10 分钟后两个有记录的日子都算达标
    expect(service.persistenceDays(_target(durationHours: 0.1)), 2);
    // 空的一天不算达标
    expect(service.persistenceDays(_target()), 0);
  });

  test('日期缓存命中后不重复读取，失效后重新计算', () {
    var reads = 0;
    final days = {
      dateKey: [_slot(7, 0)],
    };
    final service = TargetStatsService(
      slotsOnDate: (key) {
        reads++;
        return days[key] ?? const <TimeSlot>[];
      },
      recordedDateKeys: () => days.keys,
      slotMatchesTarget: (slot, target) => slot.recorded,
    );

    expect(service.valueOnDate(_target(), date), closeTo(10 / 60, 1e-9));
    expect(reads, 1);
    expect(service.valueOnDate(_target(), date), closeTo(10 / 60, 1e-9));
    expect(reads, 1);

    service.invalidateDate(dateKey);
    expect(service.valueOnDate(_target(), date), closeTo(10 / 60, 1e-9));
    expect(reads, 2);
  });

  group('活动统计', () {
    final goal = _target(durationHours: 0.1);

    String keyOf(DateTime date) =>
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

    Map<String, List<TimeSlot>> completedOn(List<DateTime> dates) => {
          for (final date in dates) keyOf(date): [_slot(7, 0)],
        };

    test('连续完成日合并成区间，单日不算，按天数倒序', () {
      final days = completedOn([
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 2),
        DateTime(2026, 12, 3),
        DateTime(2026, 12, 6),
        DateTime(2026, 12, 7),
        DateTime(2026, 11, 20),
      ]);
      final stats =
          serviceFor(days).activityStats(goal, now: DateTime(2026, 12, 8));

      expect(stats.streaks.map((s) => s.days).toList(), [3, 2]);
      expect(stats.streaks.first.startDate, DateTime(2026, 12, 1));
      expect(stats.streaks.first.endDate, DateTime(2026, 12, 3));
    });

    test('星期分布覆盖 7 天，最新记录月取最近有记录的月份', () {
      final days = completedOn([
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 7),
        DateTime(2026, 11, 30),
      ]);
      final stats =
          serviceFor(days).activityStats(goal, now: DateTime(2026, 12, 8));

      expect(stats.weekdayCounts.keys.toList()..sort(), [1, 2, 3, 4, 5, 6, 7]);
      expect(stats.weekdayCounts[DateTime.monday], 2);
      expect(stats.weekdayCounts[DateTime.tuesday], 1);
      expect(stats.latestRecordMonth, DateTime(2026, 12, 1));
    });

    test('频率矩阵按 12 个月 × 7 星期给出每月完成次数', () {
      final days = completedOn([
        DateTime(2026, 12, 7),
        DateTime(2026, 11, 30),
      ]);
      final stats =
          serviceFor(days).activityStats(goal, now: DateTime(2026, 12, 8));

      expect(stats.monthlyWeekdayCounts.length, 7);
      for (final row in stats.monthlyWeekdayCounts.values) {
        expect(row.length, 12);
      }
      // 最新月（索引 11）与上月（索引 10）各有一个周一
      expect(stats.monthlyWeekdayCounts[DateTime.monday]![11], 1);
      expect(stats.monthlyWeekdayCounts[DateTime.monday]![10], 1);
      expect(stats.monthlyWeekdayCounts[DateTime.tuesday]![11], 0);
    });

    test('自定义窗口与月份数只影响统计范围', () {
      final stats = serviceFor(completedOn([DateTime(2026, 12, 7)])).activityStats(
        goal,
        now: DateTime(2026, 12, 8),
        windowDays: 7,
        months: 3,
      );

      expect(
        stats.monthlyWeekdayCounts.values.every((row) => row.length == 3),
        isTrue,
      );
    });

    test('同一天内复用汇总结果，数据失效后重算', () {
      var reads = 0;
      final days = completedOn([DateTime(2026, 12, 7)]);
      final service = TargetStatsService(
        slotsOnDate: (key) {
          reads++;
          return days[key] ?? const <TimeSlot>[];
        },
        recordedDateKeys: () => days.keys,
        slotMatchesTarget: (slot, target) => slot.recorded,
      );

      final first = service.activityStats(goal, now: DateTime(2026, 12, 8));
      final readsAfterFirst = reads;
      final second = service.activityStats(goal, now: DateTime(2026, 12, 8));
      expect(identical(first, second), isTrue);
      expect(reads, readsAfterFirst);

      service.invalidate();
      final third = service.activityStats(goal, now: DateTime(2026, 12, 8));
      expect(identical(third, first), isFalse);
      expect(reads, greaterThan(readsAfterFirst));
    });
  });
}
