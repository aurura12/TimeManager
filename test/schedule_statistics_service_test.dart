import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/schedule_statistics_service.dart';

TimeSlot _slot(String label) =>
    TimeSlot(hour: 7, minute10: 0, recorded: true, label: label);

ScheduleStatisticsService _service(Map<String, List<TimeSlot>> days) =>
    ScheduleStatisticsService(
      slotsOnDate: (key) => days[key] ?? const <TimeSlot>[],
      recordedDateKeys: () => days.keys,
      categories: () => const [],
      deletedRelations: () => const [],
    );

void main() {
  final days = <String, List<TimeSlot>>{
    '2026-12-06': [_slot('学习'), _slot('学习'), _slot('休息')],
    '2026-12-07': [_slot('阅读'), _slot('阅读'), _slot('学习')],
    '2026-12-08': [],
  };

  test('总时长与每日汇总按 10 分钟格子累加', () {
    final service = _service(days);

    final totals =
        service.totals(DateTime(2026, 12, 6), DateTime(2026, 12, 8));
    expect(totals['学习'], closeTo(0.5, 1e-9));
    expect(totals['休息'], closeTo(1 / 6, 1e-9));
    expect(totals['阅读'], closeTo(1 / 3, 1e-9));

    final daily = service.daily(DateTime(2026, 12, 6), DateTime(2026, 12, 8));
    expect(daily, hasLength(3));
    expect(daily.first.hours, closeTo(0.5, 1e-9));
    expect(daily.first.count, 2);
    expect(daily.last.hours, 0.0);
    expect(daily.last.count, 0);
  });

  test('连续块次数按同标签断开分段统计', () {
    final service = _service({
      '2026-12-06': [
        _slot('学习'),
        _slot('学习'),
        _slot('休息'),
        _slot('学习'),
      ],
    });

    expect(
      service.occurrenceCounts(DateTime(2026, 12, 6), DateTime(2026, 12, 6)),
      {'学习': 2, '休息': 1},
    );
  });

  test('范围外日期失效不影响范围缓存，范围内失效后重算', () {
    final service = _service(days);
    final start = DateTime(2026, 12, 6);
    final end = DateTime(2026, 12, 7);

    final original = service.daily(start, end);
    expect(service.daily(start, end), same(original));

    service.invalidate(dateKey: '2026-12-08');
    expect(service.daily(start, end), same(original));

    service.invalidate(dateKey: '2026-12-06');
    expect(service.daily(start, end), isNot(same(original)));
  });

  test('快照可恢复统计缓存', () {
    final service = _service(days);
    final start = DateTime(2026, 12, 6);
    final end = DateTime(2026, 12, 7);
    final cached = service.daily(start, end);

    final snapshot = service.capture();
    service.invalidate();
    expect(service.daily(start, end), isNot(same(cached)));

    service.restore(snapshot);
    expect(service.daily(start, end), same(cached));
  });
}
