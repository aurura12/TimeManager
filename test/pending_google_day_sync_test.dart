import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/time_slot.dart';
import 'package:time_manager/services/pending_google_day_sync.dart';
import 'package:time_manager/services/schedule_day_store.dart';

List<TimeSlot> _emptyDay() {
  return List.generate(
    144,
    (index) => TimeSlot(hour: index ~/ 6, minute10: index % 6),
  );
}

void main() {
  test('push uses the day list inserted by pull instead of a temporary list',
      () async {
    const dateKey = '2026-08-23';
    final days = ScheduleDayStore();
    final pulledSlots = _emptyDay();
    pulledSlots[42]
      ..recorded = true
      ..label = '工作';
    List<TimeSlot>? pushedSlots;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: true,
      pull: () async {
        days[dateKey] = pulledSlots;
        return true;
      },
      push: (slots) async {
        pushedSlots = slots;
        return true;
      },
    );

    expect(result.pushSucceeded, isTrue);
    expect(identical(pushedSlots, pulledSlots), isTrue);
  });

  test('calendar-only non-pending day does not trigger destructive push',
      () async {
    const dateKey = '2026-08-23';
    final days = ScheduleDayStore();
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: false,
      pull: () async {
        final slots = _emptyDay();
        slots[48]
          ..recorded = true
          ..label = '外部会议'
          ..isFromCalendar = true;
        days[dateKey] = slots;
        return true;
      },
      push: (_) async {
        pushCalls++;
        return true;
      },
    );

    expect(pushCalls, 0);
    expect(result.pushSucceeded, isNull);
  });

  test('explicitly pending empty day still pushes an intentional clear',
      () async {
    const dateKey = '2026-08-23';
    final days = ScheduleDayStore();
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: true,
      pull: () async => true,
      push: (slots) async {
        pushCalls++;
        expect(identical(slots, days[dateKey]), isTrue);
        return true;
      },
    );

    expect(pushCalls, 1);
    expect(result.pushSucceeded, isTrue);
  });

  test('failed pull does not push the stale local day', () async {
    const dateKey = '2026-08-23';
    final slots = _emptyDay();
    slots[42]
      ..recorded = true
      ..label = '本地修改';
    final days = ScheduleDayStore()..[dateKey] = slots;
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: true,
      pull: () async => false,
      push: (_) async {
        pushCalls++;
        return true;
      },
    );

    expect(result.pullSucceeded, isFalse);
    expect(result.pushSucceeded, isFalse);
    expect(pushCalls, 0);
  });

  test('tombstone authorizes push even when the date is not pending', () async {
    const dateKey = '2026-08-23';
    final slots = _emptyDay();
    slots[54].deletedAt = DateTime.fromMillisecondsSinceEpoch(1787443200123);
    final days = ScheduleDayStore()..[dateKey] = slots;
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: false,
      pull: () async => true,
      push: (_) async {
        pushCalls++;
        return true;
      },
    );

    expect(pushCalls, 1);
    expect(result.pushSucceeded, isTrue);
  });

  test('calendar tombstone does not authorize a non-pending Google push',
      () async {
    const dateKey = '2026-08-23';
    final slots = _emptyDay();
    slots[55]
      ..deletedAt = DateTime.fromMillisecondsSinceEpoch(1787443200123)
      ..isFromCalendar = true;
    final days = ScheduleDayStore()..[dateKey] = slots;
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: false,
      pull: () async => true,
      push: (_) async {
        pushCalls++;
        return true;
      },
    );

    expect(pushCalls, 0);
    expect(result.pushSucceeded, isNull);
  });

  test('pre-pull tombstone still authorizes push if pull replaces the slot',
      () async {
    const dateKey = '2026-08-23';
    final beforePull = _emptyDay();
    beforePull[60].deletedAt =
        DateTime.fromMillisecondsSinceEpoch(1787443200123);
    final afterPull = _emptyDay();
    afterPull[60]
      ..recorded = true
      ..label = '外部会议'
      ..isFromCalendar = true;
    final days = ScheduleDayStore()..[dateKey] = beforePull;
    List<TimeSlot>? pushedSlots;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: false,
      pull: () async {
        days[dateKey] = afterPull;
        return true;
      },
      push: (slots) async {
        pushedSlots = slots;
        return true;
      },
    );

    expect(result.pushSucceeded, isTrue);
    expect(identical(pushedSlots, afterPull), isTrue);
  });

  test('continuation guard prevents slot creation after pull invalidation',
      () async {
    const dateKey = '2026-08-23';
    final days = ScheduleDayStore();
    var canContinue = true;
    var pushCalls = 0;

    final result = await synchronizePendingGoogleDay(
      days: days,
      dateKey: dateKey,
      explicitlyPending: true,
      pull: () async {
        canContinue = false;
        return true;
      },
      canContinue: () => canContinue,
      push: (_) async {
        pushCalls++;
        return true;
      },
    );

    expect(result.pullSucceeded, isTrue);
    expect(result.pushSucceeded, isFalse);
    expect(pushCalls, 0);
    expect(days.isEmpty, isTrue);
  });
}
