import 'target.dart';

/// 目标的唯一规则源。
///
/// 界面只负责把表单字段交给这里；导入/远端合并用 [normalize] 做非破坏性修正。
/// 规则集中在模型层，换一个入口（导入、合并、未来的控制器）也能复用同一套判断。
abstract final class TargetValidation {
  /// 聚合校验，顺序与旧界面一致。
  ///
  /// 注意：时间点的目标时间与区间文案不同，不要合并。
  static String? validate(Target target) {
    if (target.name.trim().isEmpty) return '请选择关联事件';

    if (target.type == TargetType.duration) {
      if (!_isPositiveNumber(target.durationHours)) {
        return '请输入大于 0 的时长';
      }
    } else if (target.type == TargetType.frequency) {
      if (!_isPositiveInteger(target.frequencyCount)) {
        return '请输入正整数次数';
      }
    } else {
      final timeError = validateTimePointTarget(target.targetTime);
      if (timeError != null) return timeError;
      final rangeError = validateTimeRange(target.startTime, target.endTime);
      if (rangeError != null) return rangeError;
    }

    if (target.type != TargetType.timePoint) {
      final periodError = validatePeriod(target.period);
      if (periodError != null) return periodError;
    }
    return null;
  }

  /// 时长输入（小时）。
  static String? validateDurationInput(String? raw) {
    return _isPositiveNumber(double.tryParse(raw?.trim() ?? ''))
        ? null
        : '请输入大于 0 的时长';
  }

  /// 次数输入（正整数）。
  static String? validateFrequencyInput(String? raw) {
    return _isPositiveInteger(int.tryParse(raw?.trim() ?? ''))
        ? null
        : '请输入正整数次数';
  }

  /// 周期天数输入（正整数）。
  static String? validatePeriodDaysInput(String? raw) {
    return _isPositiveInteger(int.tryParse(raw?.trim() ?? ''))
        ? null
        : '请输入正整数天数';
  }

  /// 单个时间输入；字段级文案。
  static String? validateTimeInput(String raw, {bool allowDayEnd = false}) {
    return parseTimeMinutes(raw, allowDayEnd: allowDayEnd) == null
        ? '请输入有效时间（HH:mm）'
        : null;
  }

  /// 时间点目标时间；聚合校验用的文案与字段级不同。
  static String? validateTimePointTarget(String raw) {
    return parseTimeMinutes(raw) == null ? '请输入有效的目标时间（HH:mm）' : null;
  }

  /// 起止时间区间。
  static String? validateTimeRange(String start, String end) {
    final startMinutes = parseTimeMinutes(start);
    final endMinutes = parseTimeMinutes(end, allowDayEnd: true);
    if (startMinutes == null ||
        endMinutes == null ||
        startMinutes >= endMinutes) {
      return '有效时间区间的结束时间必须晚于开始时间';
    }
    return null;
  }

  /// 周期字符串；空值/缺起止日期时报错，带天数的周期校验天数为正。
  static String? validatePeriod(String period) {
    final text = period.trim();
    if (text.isEmpty) return '请选择起止日期';

    final days = _periodDays(text);
    if (days != null && days <= 0) return '请输入正整数天数';

    if (text.contains('~')) {
      final parts = text.split('~');
      if (parts.length != 2 ||
          parts[0].trim().isEmpty ||
          parts[1].trim().isEmpty) {
        return '请选择起止日期';
      }
    }
    return null;
  }

  /// 把 "HH:mm" 转成当天分钟数；24:00 仅在 [allowDayEnd] 时合法。
  static int? parseTimeMinutes(String raw, {bool allowDayEnd = false}) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(raw.trim());
    if (match == null) return null;
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (allowDayEnd && hour == 24 && minute == 0) return 1440;
    if (hour > 23 || minute > 59) return null;
    return hour * 60 + minute;
  }

  /// 新目标 id：epoch 毫秒字符串，[TargetProgressCalculator] 依赖这个格式做周期锚点。
  static String newId(DateTime now) => now.millisecondsSinceEpoch.toString();

  /// 导入/远端合并时的非破坏性归一化：修值不删条目。
  static Target normalize(Target target) {
    final duration = target.durationHours;
    return target.copyWith(
      durationHours: duration.isFinite && duration >= 0 ? duration : 0.0,
      frequencyCount:
          target.frequencyCount < 0 ? 0 : target.frequencyCount,
      period: target.period.trim().isEmpty ? '每天' : target.period.trim(),
      targetTime: target.targetTime.trim(),
      startTime: target.startTime.trim(),
      endTime: target.endTime.trim(),
    );
  }

  /// 批量归一化，保持原有顺序。
  static List<Target> normalizeAll(Iterable<Target> targets) {
    return targets.map(normalize).toList(growable: false);
  }

  static bool _isPositiveNumber(double? value) {
    return value != null && value.isFinite && value > 0;
  }

  static bool _isPositiveInteger(int? value) {
    return value != null && value > 0;
  }

  static int? _periodDays(String period) {
    final every = RegExp(r'^每(\d+)天$').firstMatch(period);
    final within = RegExp(r'^(\d+)天内$').firstMatch(period);
    final match = every ?? within;
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }
}
