import 'dart:convert';

/// 覆盖事务涉及的一组偏好项快照。
///
/// 需要区分「键不存在」与「键存在但值为 null」：回滚时必须把原本不存在的
/// 键删掉，而不是写回 null。
class SchedulePreferencesSnapshot {
  const SchedulePreferencesSnapshot(this.values);

  final Map<String, Object?> values;

  Map<String, dynamic> toJournalMap() => {
        for (final entry in values.entries)
          entry.key: {
            'present': entry.value != null,
            if (entry.value != null) 'value': entry.value,
          },
      };

  static SchedulePreferencesSnapshot? fromJournalMap(dynamic raw) {
    try {
      if (raw is! Map) return null;
      final values = <String, Object?>{};
      for (final rawEntry in raw.entries) {
        final key = rawEntry.key;
        final entry = rawEntry.value;
        if (key is! String) return null;
        if (entry is! Map || entry['present'] is! bool) return null;
        final present = entry['present'] as bool;
        final value = entry['value'];
        if (present && value is! String && value is! List) return null;
        if (value is List && !value.every((item) => item is String)) {
          return null;
        }
        values[key] = present
            ? (value is List ? List<Object?>.from(value) : value)
            : null;
      }
      return SchedulePreferencesSnapshot(values);
    } catch (_) {
      return null;
    }
  }
}

/// 整份日程覆盖事务的日志。
///
/// 写入前先落盘 prepared（含覆盖前后两份偏好快照），提交成功后改写成
/// committed，再删除。启动时若读到 prepared 说明上次中途退出，必须回滚；
/// 读到 committed 则只需清理。
class ScheduleOverwriteJournal {
  const ScheduleOverwriteJournal({
    required this.phase,
    required this.before,
    required this.after,
  });

  static const prepared = 'prepared';
  static const committed = 'committed';

  final String phase;
  final SchedulePreferencesSnapshot before;
  final SchedulePreferencesSnapshot after;

  String encode() => jsonEncode({
        'version': 2,
        'phase': phase,
        'before': before.toJournalMap(),
        'after': after.toJournalMap(),
      });

  ScheduleOverwriteJournal withPhase(String nextPhase) {
    return ScheduleOverwriteJournal(
      phase: nextPhase,
      before: before,
      after: after,
    );
  }

  static ScheduleOverwriteJournal? fromEncoded(String encoded) {
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return null;
      final phase = decoded['phase'];
      if (phase is String &&
          (phase == prepared || phase == committed) &&
          decoded.containsKey('before') &&
          decoded.containsKey('after')) {
        final before = SchedulePreferencesSnapshot.fromJournalMap(
          decoded['before'],
        );
        final after = SchedulePreferencesSnapshot.fromJournalMap(
          decoded['after'],
        );
        if (before == null || after == null) return null;
        return ScheduleOverwriteJournal(
          phase: phase,
          before: before,
          after: after,
        );
      }

      // d240b77 wrote only the old values at the root. Treat such a log as a
      // prepared transaction so an upgrade still rolls back safely.
      final legacy = SchedulePreferencesSnapshot.fromJournalMap(decoded);
      if (legacy == null) return null;
      return ScheduleOverwriteJournal(
        phase: prepared,
        before: legacy,
        after: legacy,
      );
    } catch (_) {
      return null;
    }
  }
}
