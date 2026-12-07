import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_overwrite_journal.dart';

void main() {
  test('v2 日志编解码保持 before/after 与缺失键语义', () {
    final journal = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.prepared,
      before: const SchedulePreferencesSnapshot({
        'daily_slots': '{"2026-01-01":[]}',
        'gone': null,
        'list': ['a', 'b'],
      }),
      after: const SchedulePreferencesSnapshot({
        'daily_slots': '{}',
      }),
    );

    final restored = ScheduleOverwriteJournal.fromEncoded(journal.encode());
    expect(restored, isNotNull);
    expect(restored!.phase, ScheduleOverwriteJournal.prepared);
    expect(restored.before.values['daily_slots'], '{"2026-01-01":[]}');
    expect(restored.before.values.containsKey('gone'), isTrue);
    expect(restored.before.values['gone'], isNull);
    expect(restored.before.values['list'], ['a', 'b']);
    expect(restored.after.values.keys, ['daily_slots']);
  });

  test('withPhase 只换阶段，不动快照', () {
    const before = SchedulePreferencesSnapshot({'k': 'v'});
    const after = SchedulePreferencesSnapshot({'k': 'w'});
    final committed = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.prepared,
      before: before,
      after: after,
    ).withPhase(ScheduleOverwriteJournal.committed);

    expect(committed.phase, ScheduleOverwriteJournal.committed);
    expect(committed.before.values['k'], 'v');
    expect(committed.after.values['k'], 'w');
  });

  test('旧版根级格式按 prepared 处理，前后快照相同', () {
    final legacy = jsonEncode({
      'daily_slots': {'present': true, 'value': 'x'},
      'absent': {'present': false},
    });

    final restored = ScheduleOverwriteJournal.fromEncoded(legacy);
    expect(restored, isNotNull);
    expect(restored!.phase, ScheduleOverwriteJournal.prepared);
    expect(restored.before.values['daily_slots'], 'x');
    expect(restored.after.values['daily_slots'], 'x');
    expect(restored.before.values.containsKey('absent'), isTrue);
  });

  test('坏 JSON 与非法阶段都返回 null', () {
    expect(ScheduleOverwriteJournal.fromEncoded('not json'), isNull);
    expect(
      ScheduleOverwriteJournal.fromEncoded(
        jsonEncode({
          'phase': 'weird',
          'before': {},
          'after': {},
        }),
      ),
      isNull,
    );
  });

  test('快照拒绝非法值类型', () {
    expect(
      SchedulePreferencesSnapshot.fromJournalMap({
        'k': {'present': true, 'value': 123},
      }),
      isNull,
    );
    expect(
      SchedulePreferencesSnapshot.fromJournalMap({
        'k': {'present': 'yes'},
      }),
      isNull,
    );
    expect(
      SchedulePreferencesSnapshot.fromJournalMap({
        'k': {
          'present': true,
          'value': [1, 2]
        },
      }),
      isNull,
    );
  });
}
