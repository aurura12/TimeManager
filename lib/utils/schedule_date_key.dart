// 日程日期键（yyyy-MM-dd）与宽松整数解析。
//
// 备份编解码和 TimeProvider 的持久化都要用：放在 utils 里，
// 让 services 层能直接用，而不必回头依赖 Provider。

/// 将日期 key 规范化为 yyyy-MM-dd 格式。
///
/// 兼容旧版本不补零的存储格式（如 "2024-7-24" → "2024-07-24"），
/// 避免升级后旧数据读取不到。
String normalizeScheduleDateKey(String key) {
  final parts = key.split('-');
  if (parts.length == 3) {
    final year = parts[0];
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (month != null && day != null) {
      final normalized =
          '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
      if (normalized != key) return normalized;
    }
  }
  return key;
}

/// 宽松解析：int、double、数字字符串都接受，其余返回 null。
int? parseLooseInt(dynamic value) {
  if (value is int) return value;
  if (value is double) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

/// 生成日程日期键（yyyy-MM-dd）。
String scheduleDateKeyOf(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// 解析日程日期键；兼容旧版本不补零的存储格式，失败返回 null。
DateTime? parseScheduleDateKey(String key) {
  final parts = key.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  return DateTime(year, month, day);
}
