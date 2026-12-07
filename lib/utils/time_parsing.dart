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

/// 槽位下标区间 → "HH:mm~HH:mm"。
///
/// endIdx 是闭区间，结束时间取 endIdx + 1 个格子的开始时间；满格时显示 24:00。
String formatSlotRange(int startIdx, int endIdx) {
  final startH = startIdx ~/ 6;
  final startM = (startIdx % 6) * 10;
  final endTotalIdx = endIdx + 1;
  final endH = endTotalIdx ~/ 6;
  final endM = (endTotalIdx % 6) * 10;

  final startStr =
      '${startH.toString().padLeft(2, '0')}:${startM.toString().padLeft(2, '0')}';
  var endStr =
      '${endH.toString().padLeft(2, '0')}:${endM.toString().padLeft(2, '0')}';
  if (endH == 24 && endM == 0) endStr = '24:00';

  return '$startStr~$endStr';
}
