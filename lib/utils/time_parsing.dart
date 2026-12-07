/// 把 "HH:mm" 解析成当天分钟数；空串或格式错误按 0 处理。
///
/// 目标的有效区间、时间点条件都用分钟数比较，解析规则必须各端一致。
int parseMinuteOfDay(String time) {
  if (time.isEmpty) return 0;
  final parts = time.split(':');
  if (parts.length < 2) return 0;
  final hour = int.tryParse(parts[0]);
  final minute = int.tryParse(parts[1]);
  if (hour == null || minute == null) return 0;
  return hour * 60 + minute;
}
