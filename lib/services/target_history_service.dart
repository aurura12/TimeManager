import '../models/target.dart';
import '../models/time_slot.dart';
import '../utils/schedule_date_key.dart';
import '../utils/time_parsing.dart';

/// 目标历史：把每天连续命中的时间块合并成时间段，按日期倒序返回。
///
/// 只做展示用的聚合，读取能力通过构造参数注入；Provider 只负责把当前槽位与
/// 匹配规则传进来，不再自己维护格式化逻辑。
class TargetHistoryService {
  TargetHistoryService({
    required List<TimeSlot> Function(String dateKey) slotsOnDate,
    required Iterable<String> Function() recordedDateKeys,
    required bool Function(TimeSlot slot, Target target) slotMatchesTarget,
  })  : _slotsOnDate = slotsOnDate,
        _recordedDateKeys = recordedDateKeys,
        _slotMatchesTarget = slotMatchesTarget;

  final List<TimeSlot> Function(String dateKey) _slotsOnDate;
  final Iterable<String> Function() _recordedDateKeys;
  final bool Function(TimeSlot slot, Target target) _slotMatchesTarget;

  Map<String, List<String>> build(Target target) {
    final history = <String, List<String>>{};

    final validDates = _recordedDateKeys()
        .where((dateKey) => _slotsOnDate(dateKey)
            .any((slot) => _slotMatchesTarget(slot, target)))
        .toList()
      ..sort((a, b) {
        final dateA = parseScheduleDateKey(a);
        final dateB = parseScheduleDateKey(b);
        if (dateA == null || dateB == null) return 0;
        return dateB.compareTo(dateA);
      });

    for (final dateKey in validDates) {
      final daySlots = _slotsOnDate(dateKey);
      final ranges = <String>[];
      int? startIdx;
      int? endIdx;

      for (var i = 0; i < daySlots.length; i++) {
        if (_slotMatchesTarget(daySlots[i], target)) {
          startIdx ??= i;
          endIdx = i;
        } else if (startIdx != null) {
          ranges.add(formatSlotRange(startIdx, endIdx!));
          startIdx = null;
          endIdx = null;
        }
      }
      if (startIdx != null) {
        ranges.add(formatSlotRange(startIdx, endIdx!));
      }

      final date = parseScheduleDateKey(dateKey);
      if (ranges.isEmpty || date == null) continue;
      final formattedDate =
          '${date.year}.${date.month.toString().padLeft(2, '0')}.${date.day.toString().padLeft(2, '0')}';
      history[formattedDate] = ranges;
    }
    return history;
  }
}
